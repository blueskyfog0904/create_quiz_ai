// 문제마켓 파일 다운로드가 되는지/왜 안 되는지를 DB에서 읽은 값만으로 판정한다(DB 조회 없음).
// 관리자 '주문 조회 › 마켓 구매'의 진단용이다. 사유의 한글 이름은 admin-orders.ts(MARKET_DOWNLOAD_BLOCK_REASON_LABELS)에 있다.
//
// 회원 다운로드 route(src/app/api/market/items/[itemId]/download/route.ts의 GET → handleMarketV2Download)의 판정 순서 그대로다:
// [0] 정지   — 12번: 그 회원이 '다운로드도 막기'를 고른 정지 중이면 안내 화면으로 303(MEMBER_SUSPENDED). 정지 정보를 넘길 때만 본다.
// [1] 상품   — market-items-server.ts getActiveMarketSubproductFileForDownload: 없음·삭제·비활성·(공개/숨김 아님) → 404
// [2] 파일   — 같은 함수의 market_subproduct_files 조회(is_active = true, deleted_at is null) → 404
// [3] 구성   — 같은 함수: 구성 없음·비활성·삭제, 파일 유형 없음 → 404
// [4] 권한   — 회원이 그 상품에 가진 사용 가능 권한 중 파일을 덮는 것이 없으면 403
// [5] 선택   — 덮는 권한 중 주문 정보가 있고 그 주문이 환불 심사 중이 아니며 다운로드 기한이 남은 것을 정해진 순서로 고른다. 없으면
//              환불 심사 중인 것이 있을 때 403(PENDING_REFUND), 기한이 지난 것이 있을 때 자료 보관함으로 303(DOWNLOAD_PERIOD_EXPIRED — 28번),
//              아니면 500(INVALID_ENTITLEMENT)
// [6] 회원권 — 32번 8-1: [5]에서 막혔는데 그 이유가 주문 정보 없음(500)이 아니면 route 는 회원권 함수(reserve_market_pass_download)를 부른다.
//              회원권 재료(pass)를 넘길 때만 그 결과를 passOutcome 으로 알린다(downloadable·reason 은 개별 권한 판정 그대로 둔다).
//              downloadable(회원권으로 302) · daily_limit·excluded·on_hold(상세로 303) · item_not_available(회원권 화면으로 303) · none(지금 응답 그대로)
// [4]·[5]의 권한 범위·순서·선택은 route와 같은 함수(market-purchase.ts)를 쓴다. [1]~[3]은 route 쪽 조회에 섞여 있어 여기에 옮겨 적었고,
// 전체가 route와 같은 결과를 내는지는 tests/market-download-diagnosis.test.mjs 가 실제 route를 돌려 대조한다.
// 이 뒤의 서명 URL 발급 실패(저장소에 파일이 없는 경우 등)는 DB 값으로 알 수 없어 진단하지 않는다.

import type { MARKET_DOWNLOAD_BLOCK_REASON_LABELS } from '@/lib/admin-orders'
import {
  findMarketSubproductFileV2Entitlement,
  getMarketSubproductFileDownloadBlock,
  isMarketSubproductFileCoveredByV2Entitlement,
  listMarketSubproductFileV2Entitlements,
} from '@/lib/market-purchase'

export type MarketDownloadBlockReason = keyof typeof MARKET_DOWNLOAD_BLOCK_REASON_LABELS

export interface MarketDownloadDiagnosis {
  downloadable: boolean
  // 다운로드할 수 있으면 null
  reason: MarketDownloadBlockReason | null
  // 받을 수 있을 때 route가 쓰는 권한의 주문 id(다운로드 기록도 이 주문에 남는다). 받을 수 없으면 null
  entitlementOrderId: string | null
  // [6] 회원권 재료를 넘겼고 route 가 회원권 함수를 부르는 경우에만 있다
  passOutcome?: MarketPassDownloadOutcome
}

export type MarketPassDownloadOutcome = 'downloadable' | 'daily_limit' | 'excluded' | 'on_hold' | 'item_not_available' | 'none'

// 회원권 함수(reserve_market_pass_download)가 보는 DB 값(그 회원·그 상품 과목 기준)
export interface MarketPassDiagnosisInput {
  // 지금을 덮는 active 기간(starts_at <= 지금 < ends_at)이 있음
  hasActiveGrant: boolean
  // 지금을 덮는 refund_pending·held 기간이 있음
  hasOnHoldGrant: boolean
  // 그 active 기간 주문의 취소 표식(취소 통보 기록 뒤 처리 전·부분취소 통보)
  cancelMarker: boolean
  // 상품의 '회원권 제외'(market_items.pass_excluded)
  itemPassExcluded: boolean
  // 오늘(KST) 이 과목에서 회원권으로 받은 자료 id(기록 표 pass_file — 같은 자료는 한 번)
  todayItemIds: string[]
  // 설정 dailyDownloadLimit
  dailyLimit: number
}

export interface MarketDownloadDiagnosisInput {
  itemId: string
  item: { status: string; is_active: boolean; deleted_at: string | null } | null
  file: { id: string; subproduct_id: string; is_active: boolean; deleted_at: string | null } | null
  subproduct: { is_active: boolean; deleted_at: string | null } | null
  fileTypeExists: boolean
  // 그 회원이 이 상품에 가진 권한 — 주문과 무관하게 사용 가능한 것 전부(route가 보는 재료).
  // 회수된 권한을 함께 넘기면 권한이 없는 이유(환불·회수)를 구분해 준다.
  entitlements: Array<{
    id: string
    item_id: string
    scope: string
    subproduct_id: string | null
    file_id: string | null
    status: string
    source_order_id: string | null
    // 28번: 출처 주문의 다운로드 기한(주문 열 download_expires_at). 없으면 기한 없는 주문.
    download_expires_at?: string | null
  }>
  // 심사 중(pending)인 환불 요청이 있는 주문 id
  pendingRefundOrderIds: string[]
  // 28번: 기한 판정 기준 시각. 넘기지 않으면 지금.
  now?: Date
  // 12번: 그 회원의 활성 정지(member_active_suspension). 넘기지 않으면(또는 null) 정지 없음으로 본다.
  memberSuspension?: { blocksDownload: boolean } | null
  // 32번: 회원권 재료. 넘기지 않으면(또는 null) 회원권 판정([6])을 하지 않는다(지금 결과 그대로).
  pass?: MarketPassDiagnosisInput | null
}

const blocked = (reason: MarketDownloadBlockReason): MarketDownloadDiagnosis => ({ downloadable: false, reason, entitlementOrderId: null })

// [6] reserve_market_pass_download 와 같은 순서: 공개 상품 → 제외 → 기간(없으면 확인 중인지) → 취소 표식 → 하루 상한(오늘 받은 자료면 통과).
// 실패 코드를 route 의 응답 갈래로 옮긴다(PASS_ITEM_NOT_AVAILABLE·PASS_ITEM_EXCLUDED 는 기간이 없으면 지금 응답 그대로).
function diagnoseMarketPassDownload(itemId: string, itemStatus: string, pass: MarketPassDiagnosisInput): MarketPassDownloadOutcome {
  if (itemStatus !== 'published') return pass.hasActiveGrant ? 'item_not_available' : 'none'
  if (pass.itemPassExcluded) return pass.hasActiveGrant ? 'excluded' : 'none'
  if (!pass.hasActiveGrant) return pass.hasOnHoldGrant ? 'on_hold' : 'none'
  if (pass.cancelMarker) return 'on_hold'
  const today = new Set(pass.todayItemIds)
  if (!today.has(itemId) && today.size >= pass.dailyLimit) return 'daily_limit'
  return 'downloadable'
}

const withPass = (diagnosis: MarketDownloadDiagnosis, input: MarketDownloadDiagnosisInput, itemStatus: string): MarketDownloadDiagnosis => (
  input.pass ? { ...diagnosis, passOutcome: diagnoseMarketPassDownload(input.itemId, itemStatus, input.pass) } : diagnosis
)

export function diagnoseMarketFileDownload(input: MarketDownloadDiagnosisInput): MarketDownloadDiagnosis {
  const { item, file, subproduct } = input

  // [0] 회원 단위 정지는 파일 판정보다 먼저다(route 가 인증 직후 본다).
  if (input.memberSuspension?.blocksDownload) return blocked('member_suspended')

  // [1] 숨김(hidden)은 새 노출·구매만 막는다. 이미 산 사람은 계속 내려받는다.
  if (!item) return blocked('item_missing')
  if (item.deleted_at !== null) return blocked('item_deleted')
  if (item.is_active === false) return blocked('item_inactive')
  if (item.status !== 'published' && item.status !== 'hidden') return blocked('item_unpublished')

  // [2]
  if (!file) return blocked('file_missing')
  if (file.deleted_at !== null) return blocked('file_deleted')
  if (file.is_active !== true) return blocked('file_inactive')

  // [3]
  if (!subproduct) return blocked('subproduct_missing')
  if (subproduct.is_active === false) return blocked('subproduct_inactive')
  if (subproduct.deleted_at !== null) return blocked('subproduct_deleted')
  if (!input.fileTypeExists) return blocked('file_type_missing')

  // [4]
  const target = { itemId: input.itemId, subproductId: file.subproduct_id, fileId: file.id }
  const covering = listMarketSubproductFileV2Entitlements(target, input.entitlements)
  if (covering.length === 0) {
    // 회원에게는 모두 "구매 후 다운로드" 403이다. 관리자가 원인을 알 수 있게, 범위는 맞지만 회수된 권한을 구분한다.
    const withdrawn = input.entitlements.filter((entitlement) => (
      isMarketSubproductFileCoveredByV2Entitlement(target, { ...entitlement, status: null })
    ))
    if (withdrawn.some((entitlement) => entitlement.status === 'refunded')) return withPass(blocked('entitlement_refunded'), input, item.status)
    if (withdrawn.some((entitlement) => entitlement.status === 'revoked')) return withPass(blocked('entitlement_revoked'), input, item.status)
    return withPass(blocked('no_entitlement'), input, item.status)
  }

  // [5]
  const entitlement = findMarketSubproductFileV2Entitlement(target, covering, input.pendingRefundOrderIds, input.now)
  if (!entitlement) {
    // route 와 같은 함수로 이유를 가른다: 환불 심사 중 → 다운로드 기간 종료 → 주문 정보 없음.
    const block = getMarketSubproductFileDownloadBlock(target, covering, input.pendingRefundOrderIds, input.now)
    // [6] 주문 정보 없음은 회원권으로 넘기지 않는다(route 와 같음)
    if (block === 'pending_refund') return withPass(blocked('pending_refund'), input, item.status)
    if (block === 'period_expired') return withPass(blocked('download_period_expired'), input, item.status)
    return blocked('entitlement_order_missing')
  }

  return { downloadable: true, reason: null, entitlementOrderId: entitlement.source_order_id ?? null }
}
