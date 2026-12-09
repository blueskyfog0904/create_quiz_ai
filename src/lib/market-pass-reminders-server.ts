import 'server-only'

import { isAdminAccountEmail } from '@/lib/admin-accounts-shared'
import { formatKstDateTime } from '@/lib/kst-date-format'
import { fillMarketPassText, type MarketPassContent, type MarketPassContentValues } from '@/lib/market-pass-content'
import { marketPassDb, readMarketPassContent } from '@/lib/market-pass-server'
import { isMemberNotificationEnabled, MEMBER_NOTIFICATION_KINDS } from '@/lib/member-notifications'
import { getMemberNotificationTexts, sendMemberNotification } from '@/lib/member-notifications-server'
import { isTransactionalEmailConfigured, sendTransactionalEmail } from '@/lib/transactional-email-server'

// 32번 묶음(연간 회원권) 9절: 만료 전 알림(예약 실행 route /api/cron/market/pass-reminders 가 부른다 — M5 가 {"limit": N} 로 부름).
// 고르기·중복 방지는 DB 가 한다: claim_market_pass_reminders 가 (회원, 과목, 만료 시각, 며칠 전)마다 한 번만 잡아 돌려주고,
// 보낸 결과는 mark_market_pass_reminder 로 적는다(사이트·메일 따로 — 메일만 실패하면 메일만 다시, 메일 3번 실패면 DB 가 관리자 알림).
// 사이트 알림은 공용 sendMemberNotification('marketPassExpiring') 하나다(문구·켜기는 DB member_notification_texts).
// 메일은 정책 emailEnabled(DB 가 잡을 때 읽어 sendEmail 로 넘김)와 사이트 알림 종류의 enabled 가 둘 다 켜져야 보낸다(9-2).
// 메일 설정(Resend 키·발신 주소)이 없거나 메일 문구(email.*)가 없으면 메일은 보내지 않고 기록만 남긴다(사이트 알림은 보냄).
// 회원 id·이메일은 응답과 로그에 싣지 않는다(건수와 오류 코드만).

const REMINDER_KIND = 'marketPassExpiring' as const
// 알림과 메일이 가리키는 곳은 같은 화면(알림 종류 사양의 링크 — /mypage/passes)
const REMINDER_LINK_PATH = MEMBER_NOTIFICATION_KINDS[REMINDER_KIND].link

export interface ClaimedMarketPassReminder {
  id: string
  userId: string
  workspaceSubject: string
  expiresAt: string
  daysBefore: number
  sendSite: boolean
  sendEmail: boolean
}

export interface MarketPassReminderRunResult {
  // texts_unavailable: 알림 문구가 없음 / idle: 만료 알림 종류가 꺼졌거나 값에 없음(잡지 않음) / done: 고를 것이 더 없음 / partial: 시간이 다 돼 남김
  status: 'texts_unavailable' | 'idle' | 'done' | 'partial'
  rounds: number
  siteSent: number
  siteFailed: number
  emailSent: number
  emailFailed: number
  // 메일 설정·문구가 없어 건너뛴 수(실패 횟수로 세지 않는다 — 다음 실행이 다시 잡는다)
  emailSkipped: number
}

const isPlainObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

// claim_market_pass_reminders 반환 → 잡은 줄. 모양이 다르면 예외(route 가 500 으로 알린다).
export function parseClaimedMarketPassReminders(data: unknown): { emailEnabled: boolean; rows: ClaimedMarketPassReminder[] } {
  if (!isPlainObject(data) || data.ok !== true || !Array.isArray(data.rows)) throw new Error('claim_market_pass_reminders 응답 모양이 다름')
  const rows = data.rows.map((row) => {
    if (!isPlainObject(row) || typeof row.id !== 'string' || typeof row.userId !== 'string' || typeof row.workspaceSubject !== 'string'
      || typeof row.expiresAt !== 'string' || typeof row.daysBefore !== 'number') {
      throw new Error('claim_market_pass_reminders 줄 모양이 다름')
    }
    return {
      id: row.id,
      userId: row.userId,
      workspaceSubject: row.workspaceSubject,
      expiresAt: row.expiresAt,
      daysBefore: row.daysBefore,
      sendSite: row.sendSite === true,
      sendEmail: row.sendEmail === true,
    }
  })
  return { emailEnabled: data.emailEnabled === true, rows }
}

// 메일을 보낼 줄인가: 정책 emailEnabled·그 줄의 메일 차례·사이트 알림 종류 enabled 가 모두 참이어야 한다(9-2 — 한쪽만 끄는 운영 실수 방지).
export function shouldSendMarketPassReminderEmail(input: { policyEmailEnabled: boolean; rowSendEmail: boolean; notificationEnabled: boolean }): boolean {
  return input.policyEmailEnabled && input.rowSendEmail && input.notificationEnabled
}

// 메일 글(발신 이름·제목·본문 틀 — market_pass_content.email.*). 셋 중 하나라도 없으면 null(메일 건너뜀).
export function buildMarketPassReminderEmailTexts(content: MarketPassContent | null, values: MarketPassContentValues): { fromName: string; subject: string; bodyText: string } | null {
  const fromName = content?.texts['email.fromName']
  const subject = content?.texts['email.subject']
  const bodyText = content?.texts['email.bodyText']
  if (!fromName || !subject || !bodyText) return null
  return {
    fromName: fillMarketPassText(fromName, values),
    subject: fillMarketPassText(subject, values),
    bodyText: fillMarketPassText(bodyText, values),
  }
}

async function markReminder(id: string, channel: 'site' | 'email', ok: boolean, errorCode: string | null) {
  const { error } = await marketPassDb().rpc('mark_market_pass_reminder', { p_id: id, p_channel: channel, p_ok: ok, p_error: errorCode })
  if (error) console.error('[market-pass-reminders] 보낸 결과를 적지 못했습니다.', { channel, errorCode: error.code ?? null })
}

async function readSubjectLabels(): Promise<Map<string, string>> {
  const { data, error } = await marketPassDb().from('market_pass_products').select('workspace_subject, subject_label')
  if (error) throw new Error(`market_pass_products 읽기 실패: ${error.code ?? ''}`)
  return new Map(((data ?? []) as Array<{ workspace_subject: string; subject_label: string }>).map((row) => [row.workspace_subject, row.subject_label]))
}

// 받는 주소(profiles.email). 탈퇴·관리자 계정·주소 없음은 보내지 않는다(DB 고르기도 빼지만 다시 잡힌 줄을 위해 한 번 더 본다).
async function readRecipientEmail(userId: string): Promise<string | null> {
  const { data, error } = await marketPassDb().from('profiles').select('email, withdrawn_at, is_admin').eq('id', userId).maybeSingle()
  if (error) throw new Error(`profiles 읽기 실패: ${error.code ?? ''}`)
  const row = data as { email: string | null; withdrawn_at: string | null; is_admin: boolean | null } | null
  const email = row?.email?.trim()
  if (!row || row.withdrawn_at || row.is_admin === true || !email || isAdminAccountEmail(email)) return null
  return email
}

export async function sendMarketPassReminders(input: { limit: number; deadlineAt: number }): Promise<MarketPassReminderRunResult> {
  const result: MarketPassReminderRunResult = { status: 'done', rounds: 0, siteSent: 0, siteFailed: 0, emailSent: 0, emailFailed: 0, emailSkipped: 0 }
  const texts = await getMemberNotificationTexts()
  if (!texts) return { ...result, status: 'texts_unavailable' }
  // 종류가 꺼졌으면 잡지 않는다(잡으면 보내지 못한 줄이 30분마다 다시 잡힌다). 꺼져 있으면 메일도 보내지 않는다.
  const notificationEnabled = isMemberNotificationEnabled(REMINDER_KIND, texts)
  if (!notificationEnabled) return { ...result, status: 'idle' }

  const [content, labels] = await Promise.all([readMarketPassContent(), readSubjectLabels()])
  const emailConfigured = isTransactionalEmailConfigured()
  let emailSkipLogged = false

  while (Date.now() < input.deadlineAt) {
    result.rounds += 1
    const { data, error } = await marketPassDb().rpc('claim_market_pass_reminders', { p_limit: input.limit })
    if (error) throw new Error(`claim_market_pass_reminders 실패: ${error.code ?? ''}`)
    const claimed = parseClaimedMarketPassReminders(data)

    for (const row of claimed.rows) {
      // 남은 줄은 잡힌 채로 두면 30분 뒤 다음 실행이 다시 잡는다
      if (Date.now() >= input.deadlineAt) return { ...result, status: 'partial' }
      const subjectLabel = labels.get(row.workspaceSubject)
      if (!subjectLabel) {
        console.error('[market-pass-reminders] 과목 이름을 찾지 못해 보내지 않았습니다.')
        if (row.sendSite) result.siteFailed += 1
        continue
      }
      const expiresText = formatKstDateTime(row.expiresAt)

      if (row.sendSite) {
        const sent = await sendMemberNotification({
          kind: REMINDER_KIND,
          userId: row.userId,
          values: { '{과목}': subjectLabel, '{기한}': expiresText, '{남은일수}': row.daysBefore },
        })
        if (!sent.sent) {
          // 적지 않으면 30분 뒤 다시 잡힌다. 사이트 알림을 못 보낸 줄은 메일도 그때 같이 보낸다.
          result.siteFailed += 1
          continue
        }
        result.siteSent += 1
        await markReminder(row.id, 'site', true, null)
      }

      if (!shouldSendMarketPassReminderEmail({ policyEmailEnabled: claimed.emailEnabled, rowSendEmail: row.sendEmail, notificationEnabled })) continue
      const emailTexts = buildMarketPassReminderEmailTexts(content, { '{과목}': subjectLabel, '{만료일}': expiresText, '{남은일수}': row.daysBefore })
      if (!emailConfigured || !emailTexts) {
        result.emailSkipped += 1
        if (!emailSkipLogged) {
          console.error('[market-pass-reminders] 메일 설정 또는 메일 문구가 없어 메일을 보내지 않았습니다.', { configured: emailConfigured, texts: Boolean(emailTexts) })
          emailSkipLogged = true
        }
        continue
      }
      const to = await readRecipientEmail(row.userId)
      if (!to) {
        result.emailFailed += 1
        await markReminder(row.id, 'email', false, 'RECIPIENT_UNAVAILABLE')
        continue
      }
      const mail = await sendTransactionalEmail({ to, ...emailTexts, linkPath: REMINDER_LINK_PATH })
      if (mail.sent) {
        result.emailSent += 1
        await markReminder(row.id, 'email', true, null)
      } else if (mail.reason === 'not_configured') {
        result.emailSkipped += 1
      } else {
        result.emailFailed += 1
        await markReminder(row.id, 'email', false, `RESEND_${mail.reason.toUpperCase()}${mail.status ? `_${mail.status}` : ''}`)
      }
    }

    if (claimed.rows.length < input.limit) return result
  }
  return { ...result, status: 'partial' }
}
