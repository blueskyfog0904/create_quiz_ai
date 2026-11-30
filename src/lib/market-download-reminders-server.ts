import 'server-only'

import type { SupabaseClient } from '@supabase/supabase-js'
import { createAdminClient } from '@/lib/supabase/bypass'
import { formatMarketDownloadLastDay } from '@/lib/market-download-period'
import { dedupeQuestionPdfFiles, isMarketDownloadFileBlocked } from '@/lib/market-download-period-view'
import {
  getActiveMarketSubproductFileForDownload,
  listMarketSubproductDownloadFilesForUser,
  listMarketV2EntitlementsForItem,
  type MarketSubproductDownloadFile,
} from '@/lib/market-items-server'
import { isMarketSubproductFileCoveredByV2Entitlement, type MarketV2EntitlementLike } from '@/lib/market-purchase'
import {
  isMemberNotificationEnabled,
  MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS,
  type MemberNotificationOptionalKind,
} from '@/lib/member-notifications'
import { getMemberNotificationTexts, sendMemberNotification } from '@/lib/member-notifications-server'
import { readAllQueryRows } from '@/lib/read-all-query-rows'
import { isWorkspaceSubject } from '@/lib/workspace-subject'

// 28번 묶음 11절: 다운로드 기한이 끝나기 전 알림(예약 실행 route 가 부른다).
// 고르기는 DB 가 한다 — market_download_reminder_candidates 가 기한으로 고르고(며칠 전인지·환불 심사 중 제외),
// 받은 뒤 주문은 여기서 '아직 받지 않은 파일이 남았는가'를 자료 보관함과 같은 규칙으로 걸러 낸 뒤(대표: "이미 파일을 다 받았다면 알림은 없어도 돼" — 계획 11-4),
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

// 받은 뒤 알림의 판정(계획 11-4): 그 주문으로 지금 받을 수 있는 파일 가운데 회원이 한 번도 받지 않은 파일. 하나라도 있으면 보낸다.
// files 는 자료 보관함·상품 상세가 받기 버튼을 그리는 목록(listMarketSubproductDownloadFilesForUser — 그 회원의 그 상품 권리 전부로 만든다)이고,
// 화면이 숨기는 같은 문제 PDF(dedupeQuestionPdfFiles)와 지금 받을 수 없는 파일(환불 심사 중·기간 종료)은 세지 않는다.
// 이 주문의 살아 있는 권리가 덮는 파일만 센다(환불된 자료·권리 없는 파일은 빠진다). 다른 주문도 같은 파일을 덮으면 그 주문에서도 센다(애매하면 보내는 쪽).
// '받음'은 회원 단위다 — 같은 파일을 다른 주문의 권리로 받았어도 받은 것이다.
export function listUnreceivedMarketReminderFiles<T extends MarketSubproductDownloadFile>(input: {
  files: T[]
  orderEntitlements: MarketV2EntitlementLike[]
  receivedFileIds: ReadonlySet<string>
}): T[] {
  return dedupeQuestionPdfFiles(input.files).filter((file) => (
    !isMarketDownloadFileBlocked(file)
    && !input.receivedFileIds.has(file.id)
    && input.orderEntitlements.some((entitlement) => isMarketSubproductFileCoveredByV2Entitlement(
      { itemId: file.itemId, subproductId: file.subproductId, fileId: file.id }, entitlement
    ))
  ))
}

// 받은 뒤 주문 가운데 아직 받지 않은 파일이 남은 주문만 돌려준다(순서 그대로). 화면 목록은 다운로드 route 가 거절하는 파일(상품 삭제·비활성,
// 자료 비활성·삭제 등)도 그리므로, 남은 파일마다 route 와 같은 함수(getActiveMarketSubproductFileForDownload)로 지금 내려가는지 확인한다.
export async function filterMarketDownloadOrdersWithUnreceivedFiles(orderIds: string[]): Promise<string[]> {
  const { data, error } = await db().from('market_purchase_orders').select('id, user_id, item_id, workspace_subject').in('id', orderIds)
  if (error) throw new Error(`market_purchase_orders 읽기 실패: ${error.code ?? ''}`)
  const kept = new Set<string>()
  for (const order of (data ?? []) as Array<{ id: string; user_id: string; item_id: string; workspace_subject: string }>) {
    const subject = isWorkspaceSubject(order.workspace_subject) ? order.workspace_subject : undefined
    const [files, entitlements] = await Promise.all([
      listMarketSubproductDownloadFilesForUser(order.user_id, order.item_id, subject),
      listMarketV2EntitlementsForItem(order.user_id, order.item_id, subject),
    ])
    const orderEntitlements = entitlements.filter((entitlement) => entitlement.source_order_id === order.id)
    const candidates = listUnreceivedMarketReminderFiles({ files, orderEntitlements, receivedFileIds: new Set() })
    if (candidates.length === 0) continue
    // 같은 파일을 여러 번 받으면 기록이 여러 줄이다 — 한 번에 돌려주는 줄 수 한도에 잘리지 않게 끝까지 나눠 읽는다
    const received = await readAllQueryRows<{ subproduct_file_id: string | null }>((from, to) => db().from('market_download_events').select('subproduct_file_id')
      .eq('user_id', order.user_id).in('subproduct_file_id', candidates.map((file) => file.id))
      .order('id').range(from, to)
      .then(({ data, error }) => ({ data, error: error && { message: `market_download_events 읽기 실패: ${error.code ?? ''}` } })))
    const receivedFileIds = new Set(received.flatMap((row) => (row.subproduct_file_id ? [row.subproduct_file_id] : [])))
    for (const file of candidates) {
      if (receivedFileIds.has(file.id)) continue
      if (await getActiveMarketSubproductFileForDownload(file.itemId, file.id, subject)) {
        kept.add(order.id)
        break
      }
    }
  }
  return orderIds.filter((orderId) => kept.has(orderId))
}

export async function sendMarketDownloadReminders(input: { limit: number; deadlineAt: number }): Promise<MarketDownloadReminderRunResult> {
  const result: MarketDownloadReminderRunResult = { status: 'done', rounds: 0, notified: 0, orders: 0, failed: 0 }
  const texts = await getMemberNotificationTexts()
  if (!texts) return { ...result, status: 'texts_unavailable' }
  // 문구가 있고 켜진 종류만 고른다(꺼 둔 종류의 주문은 잡지 않는다 — 다시 켜면 기한이 남은 주문부터 보낸다)
  const kinds = MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS.filter((kind) => isMemberNotificationEnabled(kind, texts))
  if (kinds.length === 0) return { ...result, status: 'idle' }

  // 이번 실행에서 '다 받음'으로 판정한 받은 뒤 주문(알린 기한은 적지 않는다 — 다음 실행이 다시 판정한다). 고르기 함수에 넘겨 다시 고르지 않게 한다.
  const skipOrderIds: string[] = []
  while (Date.now() < input.deadlineAt) {
    result.rounds += 1
    const { data, error } = await db().rpc('market_download_reminder_candidates', { p_kinds: kinds, p_limit: input.limit, p_skip_order_ids: [...skipOrderIds] })
    if (error) throw new Error(`market_download_reminder_candidates 실패: ${error.code ?? ''}`)
    const rows = (data ?? []) as MarketDownloadReminderCandidate[]
    const groups = groupMarketDownloadReminderCandidates(rows, input.limit)
    let failedInRound = 0
    for (const group of groups) {
      if (Date.now() >= input.deadlineAt) return { ...result, status: 'partial' }
      let orderIds = group.orderIds
      if (group.kind === 'marketDownloadAfterExpiring') {
        const unreceived = await filterMarketDownloadOrdersWithUnreceivedFiles(orderIds)
        skipOrderIds.push(...orderIds.filter((orderId) => !unreceived.includes(orderId)))
        // 다 받은 주문에는 보내지 않는다
        if (unreceived.length === 0) continue
        orderIds = unreceived
      }
      const claim = await db().rpc('claim_market_download_reminders', { p_order_ids: orderIds, p_kind: group.kind, p_expires_at: group.expiresAt })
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
