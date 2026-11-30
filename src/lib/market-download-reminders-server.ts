import 'server-only'

import type { SupabaseClient } from '@supabase/supabase-js'
import { createAdminClient } from '@/lib/supabase/bypass'
import { formatMarketDownloadLastDay } from '@/lib/market-download-period'
import {
  isMemberNotificationEnabled,
  MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS,
  type MemberNotificationOptionalKind,
} from '@/lib/member-notifications'
import { getMemberNotificationTexts, sendMemberNotification } from '@/lib/member-notifications-server'

// 28번 묶음 11절: 다운로드 기한이 끝나기 전 알림(예약 실행 route 가 부른다).
// 누구에게 보낼지는 DB 가 정한다 — market_download_reminder_candidates 가 고르고(며칠 전인지·받은 자료 판정·환불 심사 중 제외),
// claim_market_download_reminders 가 '이 기한은 알렸다'로 잡은 주문에만 보낸다(같은 기한에 두 번 보내지 않는다. 두 실행이 겹쳐도 한쪽만 잡는다).
// 보내기는 공용 함수 sendMemberNotification 하나다(문구·켜기는 DB member_notification_texts — 없거나 꺼져 있으면 보내지 않는다).
// 넣지 못한 알림은 잡은 것을 풀어(release_market_download_reminders) 다음 실행이 다시 고르게 한다.
// 회원 id·주문 id 는 응답과 로그에 싣지 않는다(건수만).

export interface MarketDownloadReminderCandidate {
  order_id: string
  user_id: string
  kind: string
  expires_at: string
}

export interface MarketDownloadReminderGroup {
  userId: string
  kind: MemberNotificationOptionalKind
  expiresAt: string
  orderIds: string[]
}

export interface MarketDownloadReminderRunResult {
  // idle: 보낼 수 있는 종류가 없음(문구가 없거나 둘 다 꺼짐 — 시행 전·끄기 뒤) / done: 고를 것이 더 없음 / partial: 남기고 끝남(시간·실패)
  status: 'texts_unavailable' | 'idle' | 'done' | 'partial'
  rounds: number
  notified: number
  orders: number
  failed: number
}

const db = () => createAdminClient() as unknown as SupabaseClient

const isReminderKind = (kind: string): kind is MemberNotificationOptionalKind =>
  (MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS as readonly string[]).includes(kind)

// 한 회원의 같은 종류·같은 기한 주문은 알림 하나로 묶는다(한 번에 여러 자료를 결제하면 주문이 여러 건이라 알림이 쏟아진다).
// 고르기 함수가 (기한, 회원, 종류) 순으로 주므로 묶음은 이어진 줄이다. 줄이 상한까지 찼으면 마지막 묶음은 잘렸을 수 있어 다음 차례로 넘긴다
// (묶음이 하나뿐이면 그대로 보낸다 — 넘기면 끝나지 않는다).
export function groupMarketDownloadReminderCandidates(rows: readonly MarketDownloadReminderCandidate[], limit: number): MarketDownloadReminderGroup[] {
  const groups: MarketDownloadReminderGroup[] = []
  for (const row of rows) {
    if (!isReminderKind(row.kind)) continue
    const last = groups[groups.length - 1]
    if (last && last.userId === row.user_id && last.kind === row.kind && last.expiresAt === row.expires_at) last.orderIds.push(row.order_id)
    else groups.push({ userId: row.user_id, kind: row.kind, expiresAt: row.expires_at, orderIds: [row.order_id] })
  }
  if (rows.length >= limit && groups.length > 1) groups.pop()
  return groups
}

export async function sendMarketDownloadReminders(input: { limit: number; deadlineAt: number }): Promise<MarketDownloadReminderRunResult> {
  const result: MarketDownloadReminderRunResult = { status: 'done', rounds: 0, notified: 0, orders: 0, failed: 0 }
  const texts = await getMemberNotificationTexts()
  if (!texts) return { ...result, status: 'texts_unavailable' }
  // 문구가 있고 켜진 종류만 고른다(꺼 둔 종류의 주문은 잡지 않는다 — 다시 켜면 기한이 남은 주문부터 보낸다)
  const kinds = MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS.filter((kind) => isMemberNotificationEnabled(kind, texts))
  if (kinds.length === 0) return { ...result, status: 'idle' }

  while (Date.now() < input.deadlineAt) {
    result.rounds += 1
    const { data, error } = await db().rpc('market_download_reminder_candidates', { p_kinds: kinds, p_limit: input.limit })
    if (error) throw new Error(`market_download_reminder_candidates 실패: ${error.code ?? ''}`)
    const rows = (data ?? []) as MarketDownloadReminderCandidate[]
    const groups = groupMarketDownloadReminderCandidates(rows, input.limit)
    let failedInRound = 0
    for (const group of groups) {
      if (Date.now() >= input.deadlineAt) return { ...result, status: 'partial' }
      const claim = await db().rpc('claim_market_download_reminders', { p_order_ids: group.orderIds, p_kind: group.kind, p_expires_at: group.expiresAt })
      if (claim.error) throw new Error(`claim_market_download_reminders 실패: ${claim.error.code ?? ''}`)
      const claimed = (claim.data ?? []) as string[]
      // 고른 뒤 기한이 바뀌었거나(처음 받음·연장) 다른 실행이 먼저 잡았다
      if (claimed.length === 0) continue
      const sent = await sendMemberNotification({
        kind: group.kind,
        userId: group.userId,
        values: { '{기한}': formatMarketDownloadLastDay(group.expiresAt), '{건수}': claimed.length },
      })
      if (sent.sent) {
        result.notified += 1
        result.orders += claimed.length
        continue
      }
      // 보내지 못했다(문구를 채우지 못함·넣기 실패·그사이 꺼짐): 잡은 것을 풀어 다음 실행이 다시 고르게 한다
      failedInRound += 1
      const release = await db().rpc('release_market_download_reminders', { p_order_ids: claimed, p_expires_at: group.expiresAt })
      if (release.error) console.error('[market-download-reminders] 잡은 주문을 풀지 못했습니다.', { errorCode: release.error.code ?? null })
    }
    result.failed += failedInRound
    // 실패가 있으면 같은 주문을 이번 실행에서 다시 고르지 않는다(다음 실행으로)
    if (failedInRound > 0) return { ...result, status: 'partial' }
    if (rows.length < input.limit) return result
  }
  return { ...result, status: 'partial' }
}
