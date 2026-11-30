import type { WorkspaceSubject } from '@/lib/workspace-subject'
import { findCompletedMarketPurchase } from '@/lib/market-items-server'
import { isMarketDownloadPeriodOpen } from '@/lib/market-download-period'

export type MarketPaidAssetKind = 'pdf' | 'hwp' | 'zip'
export type MarketAssetKind = 'sample' | MarketPaidAssetKind

export interface MarketV2SubproductFileTarget {
  itemId: string
  subproductId: string
  fileId: string
}

export interface MarketV2EntitlementLike {
  id?: string
  item_id: string
  scope: string
  subproduct_id: string | null
  file_id: string | null
  source_order_id?: string | null
  status?: string | null
  // 28번: 출처 주문(market_purchase_orders)의 다운로드 기한·처음 받은 시각·받은 뒤 일수. 주문 열을 그대로 옮긴 값이고,
  // 기한이 없으면(null·없음) 기한 없는 주문이다(시행 전 구매).
  download_expires_at?: string | null
  download_first_at?: string | null
  download_after_days?: number | null
}

export function getMarketPurchaseKindsToCheck(assetKind: MarketPaidAssetKind): MarketPaidAssetKind[] {
  if (assetKind === 'zip') return ['zip']
  return [assetKind]
}

export function isMarketAssetCoveredByPurchaseKind(
  downloadAssetKind: MarketPaidAssetKind,
  purchasedAssetKind: MarketPaidAssetKind
) {
  return downloadAssetKind === purchasedAssetKind
}

export function isMarketSubproductFileCoveredByV2Entitlement(
  target: MarketV2SubproductFileTarget,
  entitlement: MarketV2EntitlementLike
) {
  if (entitlement.status && entitlement.status !== 'active') {
    return false
  }

  if (entitlement.item_id !== target.itemId) {
    return false
  }

  if (entitlement.scope === 'item') {
    return true
  }

  if (entitlement.scope === 'subproduct') {
    return entitlement.subproduct_id === target.subproductId
  }

  if (entitlement.scope === 'file') {
    return entitlement.file_id === target.fileId
  }

  return false
}

const V2_ENTITLEMENT_SCOPE_ORDER = ['file', 'subproduct', 'item']

// 파일을 덮는 사용 가능 권한 전부를 다운로드에 쓸 순서로 돌려준다(DB가 돌려준 순서에 기대지 않는다).
// 그 파일에 더 좁게 걸린 권한(파일 > 구성 > 상품 전체)이 먼저고, 같은 범위면 권한 id 순이다.
export function listMarketSubproductFileV2Entitlements<T extends MarketV2EntitlementLike>(
  target: MarketV2SubproductFileTarget,
  entitlements: T[]
) {
  return entitlements
    .filter((entitlement) => isMarketSubproductFileCoveredByV2Entitlement(target, entitlement))
    .sort((left, right) => (
      V2_ENTITLEMENT_SCOPE_ORDER.indexOf(left.scope) - V2_ENTITLEMENT_SCOPE_ORDER.indexOf(right.scope) ||
      (left.id ?? '').localeCompare(right.id ?? '')
    ))
}

// 다운로드에 쓸 권한: 파일을 덮는 권한 중 주문 정보가 있고 그 주문이 환불 심사 중이 아니며 다운로드 기한이 남은(또는 기한이 없는) 첫 권한. 없으면 null.
// pendingRefundOrderIds는 환불 요청이 심사 중(pending)이면서 이 파일을 막는 주문 id다(부분 환불은 대상 자료만 막는다 — 파일마다 만든다).
// 28번 5절: 다운로드 route·상품 상세·자료 보관함·관리자 진단이 모두 이 함수로 고른다(버튼은 살아 있는데 누르면 거절되는 일이 없게).
export function findMarketSubproductFileV2Entitlement<T extends MarketV2EntitlementLike>(
  target: MarketV2SubproductFileTarget,
  entitlements: T[],
  pendingRefundOrderIds: string[],
  now: Date = new Date()
) {
  return listMarketSubproductFileV2Entitlements(target, entitlements).find((entitlement) => (
    entitlement.source_order_id && !pendingRefundOrderIds.includes(entitlement.source_order_id)
    && isMarketDownloadPeriodOpen(entitlement.download_expires_at, now)
  )) ?? null
}

// 받을 권한이 없을 때의 이유(받을 수 있으면 null). 우선순위: 권한 없음 → 환불 심사 중 → 다운로드 기간 종료 → 주문 정보 없음.
// 심사 중이면서 기한도 지난 권한만 남은 경우에도 '환불 심사 중'이 먼저다(심사가 거부로 끝나면 기한이 다시 열릴 수 있다 — 계획 5절).
export type MarketFileDownloadBlock = 'no_entitlement' | 'pending_refund' | 'period_expired' | 'order_missing'

export function getMarketSubproductFileDownloadBlock<T extends MarketV2EntitlementLike>(
  target: MarketV2SubproductFileTarget,
  entitlements: T[],
  pendingRefundOrderIds: string[],
  now: Date = new Date()
): MarketFileDownloadBlock | null {
  const covering = listMarketSubproductFileV2Entitlements(target, entitlements)
  if (findMarketSubproductFileV2Entitlement(target, covering, pendingRefundOrderIds, now)) return null
  if (covering.length === 0) return 'no_entitlement'
  if (covering.some((entitlement) => entitlement.source_order_id && pendingRefundOrderIds.includes(entitlement.source_order_id))) return 'pending_refund'
  if (covering.some((entitlement) => entitlement.source_order_id && !isMarketDownloadPeriodOpen(entitlement.download_expires_at, now))) return 'period_expired'
  return 'order_missing'
}

// 상품 상세·자료 보관함이 파일마다 내려 주는 다섯 값(계획 5절 #3·#4). 판정은 위 두 함수(= 다운로드 route)와 같다.
export interface MarketSubproductFileDownloadView {
  // 받기가 붙을 권한의 주문 기한(기한 없으면 null). 받을 수 있는 권한이 없으면 덮는 권한 중 가장 늦은 기한.
  downloadExpiresAt: string | null
  // 그 주문이 이미 처음 받은 주문인지(주문 열 download_first_at 있음)
  downloadStarted: boolean
  // 덮는 권한이 모두 기한이 지났고, 그 가운데 이 파일을 막는 환불 심사 중 주문이 없음
  downloadExpired: boolean
  // 받을 수 있는 권한이 없고 기간 종료도 아님(환불 심사 중인 주문의 권한뿐인 경우 — 지금 뜻 그대로)
  pendingRefundBlocked: boolean
  // 그 주문에 고정된 받은 뒤 일수(기간 없는 주문이면 null) — '지금 받으면 N월 N일까지' 날짜 계산용
  downloadAfterDays: number | null
}

export function describeMarketSubproductFileDownload<T extends MarketV2EntitlementLike>(
  target: MarketV2SubproductFileTarget,
  entitlements: T[],
  pendingRefundOrderIds: string[],
  now: Date = new Date()
): MarketSubproductFileDownloadView {
  const covering = listMarketSubproductFileV2Entitlements(target, entitlements)
  const entitlement = findMarketSubproductFileV2Entitlement(target, covering, pendingRefundOrderIds, now)
  if (entitlement) {
    return {
      downloadExpiresAt: entitlement.download_expires_at ?? null,
      downloadStarted: Boolean(entitlement.download_first_at),
      downloadExpired: false,
      pendingRefundBlocked: false,
      downloadAfterDays: entitlement.download_after_days ?? null,
    }
  }
  const latest = covering
    .filter((candidate) => Boolean(candidate.download_expires_at))
    .sort((left, right) => new Date(right.download_expires_at as string).getTime() - new Date(left.download_expires_at as string).getTime())[0] ?? null
  const downloadExpired = getMarketSubproductFileDownloadBlock(target, covering, pendingRefundOrderIds, now) === 'period_expired'
  return {
    downloadExpiresAt: latest?.download_expires_at ?? null,
    downloadStarted: Boolean(latest?.download_first_at),
    downloadExpired,
    pendingRefundBlocked: !downloadExpired,
    downloadAfterDays: latest?.download_after_days ?? null,
  }
}

export function normalizeMarketBundleSelections<T extends { itemId: string; assetKind: MarketPaidAssetKind }>(
  selections: T[]
) {
  const deduped = new Map<string, T>()

  for (const selection of selections) {
    deduped.set(`${selection.itemId}:${selection.assetKind}`, selection)
  }

  return Array.from(deduped.values())
}

export function isMarketV2PurchaseEnabled() {
  return process.env.MARKET_V2_PURCHASE_ENABLED !== 'false'
}

export async function ensureUserDoesNotOwnMarketAsset(
  userId: string,
  itemId: string,
  assetKind: MarketPaidAssetKind,
  workspaceSubject?: WorkspaceSubject
) {
  const purchaseKindsToCheck = getMarketPurchaseKindsToCheck(assetKind)
  const purchases = await Promise.all(
    purchaseKindsToCheck.map((purchaseKind) => findCompletedMarketPurchase(userId, itemId, purchaseKind, workspaceSubject))
  )
  const purchase = purchases.find((candidate) => (
    candidate && isMarketAssetCoveredByPurchaseKind(assetKind, candidate.asset_kind as MarketPaidAssetKind)
  ))
  if (purchase) {
    throw new Error('이미 구매한 파일입니다.')
  }
}
