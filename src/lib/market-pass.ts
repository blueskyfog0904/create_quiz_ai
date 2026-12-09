// 32번 묶음(과목별 연간 회원권) 코드 2차의 공용 규칙(순수 — 서버·화면·시험이 같이 쓴다. 의존성 없이 둔다).
// 기준: supabase/migrations/20270102101000_market_pass_core.sql(M2)·20270102102000_market_pass_payment_hooks.sql(M3)의
// 함수 이름·반환 키·오류 코드. 새 함수 타입은 src/types/supabase.ts 를 다시 만들기 전이라(DB 가 운영에 아직 없음)
// 서버는 타입 없는 클라이언트로 부르고, 반환 JSON 은 아래 손 타입으로 좁힌다(30번 쿠폰 관례).
// 회원에게 보이는 글은 여기 두지 않는다(DB market_pass_content — src/lib/market-pass-content.ts).

// ── 주문번호(계획 6-2) ──────────────────────────────────────────────────────────────────────────────
// PAYAPP_PASS_<시각36진 대문자>_<UUID 32자 대문자>(약 53자). 기존 복귀 정규식 ^PAYAPP_[0-9A-Z_]{1,80}$ 에도 맞는다.
export const MARKET_PASS_ORDER_ID_PREFIX = 'PAYAPP_PASS_'

export function buildMarketPassOrderId(): string {
  const timestamp = Date.now().toString(36).toUpperCase()
  const entropy = crypto.randomUUID().replaceAll('-', '').toUpperCase()
  return `${MARKET_PASS_ORDER_ID_PREFIX}${timestamp}_${entropy}`
}

// ── 경보 문구 끝말(계획 11-7) ────────────────────────────────────────────────────────────────────────
// 경보 트리거의 관리자 알림 링크가 /admin/refunds 로 고정이라, 회원권 경보 문구는 이 끝말로 끝낸다(M2·M3 와 같은 글자).
export const MARKET_PASS_ALERT_SUFFIX = '— 관리자 > 회원권(/admin/passes)에서 대표가 처리'

// ── 다운로드 막힘 코드(계획 8-1 — 303 이동 뒤 안내 띠, 문구 키 passBlock.<code>) ─────────────────────────────
export const PASS_BLOCK_CODES = ['PASS_DAILY_LIMIT', 'PASS_ITEM_EXCLUDED', 'PASS_ON_HOLD', 'PASS_ITEM_NOT_AVAILABLE'] as const
export type PassBlockCode = (typeof PASS_BLOCK_CODES)[number]

export function isPassBlockCode(value: unknown): value is PassBlockCode {
  return typeof value === 'string' && (PASS_BLOCK_CODES as readonly string[]).includes(value)
}

// ── 회원 route 가 돌려주는 오류 코드(문구 키와 같은 집합 — 계획 4-5) ─────────────────────────────────────────
// 결제 주문 route(checkout.errors.<code>). 6판: prepare_market_pass_order 의 {ok:false} 코드 전부를 포함한다.
// 동의 문구가 바뀐 409(PASS_NOTICE_CHANGED)는 오류 목록이 아니라 checkout.noticeChanged 문구를 쓴다.
export const MARKET_PASS_CHECKOUT_ERROR_CODES = [
  'PASS_PRICE_CHANGED',
  'PASS_SALES_CLOSED',
  'PASS_ATTEMPT_PAYLOAD_CONFLICT',
  'PASS_NOT_OPEN',
  'PHONE_INVALID',
  'PAYMENTS_NOT_READY',
  'MEMBER_SUSPENDED',
  'MEMBER_WITHDRAWN',
  'PAYMENT_SALES_OFF',
  'PASS_CONTENT_MISSING',
  'PAYAPP_REQUEST_FAILED',
  'PASS_PRODUCT_NOT_FOUND',
  'PASS_PRICE_ABOVE_MAX',
  'PASS_ACK_MISMATCH',
  'PASS_PAYMENT_METHOD_UNAVAILABLE',
  'PAYMENT_MERCHANT_MISMATCH',
] as const
export type MarketPassCheckoutErrorCode = (typeof MARKET_PASS_CHECKOUT_ERROR_CODES)[number]
export const MARKET_PASS_NOTICE_CHANGED_CODE = 'PASS_NOTICE_CHANGED'

// 회원 [환불 요청](request_market_pass_refund 반환 코드 — M2 11-2, mypage.refundRequestErrors.<code>)
export const MARKET_PASS_REFUND_REQUEST_ERROR_CODES = [
  'PASS_REFUND_GRANT_NOT_FOUND',
  'PASS_REFUND_NOT_COMPLETED',
  'PASS_REFUND_PROVIDER_UNVERIFIED',
  'PASS_REFUND_PROVIDER_CANCELLED',
  'PASS_REFUND_ALREADY_OPEN',
  'PASS_REFUND_NOT_ACTIVE',
  'PASS_REFUND_DOWNLOADED',
  'PASS_REFUND_PERIOD_ENDED',
  'PASS_REFUND_KEY_CONFLICT',
] as const
export type MarketPassRefundRequestErrorCode = (typeof MARKET_PASS_REFUND_REQUEST_ERROR_CODES)[number]

// 회원 [요청 취소](withdraw_market_pass_refund_request 반환 코드 — M2 11-4, mypage.refundWithdrawErrors.<code>)
export const MARKET_PASS_WITHDRAW_ERROR_CODES = [
  'PASS_REFUND_WITHDRAW_NOT_FOUND',
  'PASS_REFUND_WITHDRAW_NOT_PENDING',
  'PASS_REFUND_WITHDRAW_CANCEL_PENDING',
] as const
export type MarketPassWithdrawErrorCode = (typeof MARKET_PASS_WITHDRAW_ERROR_CODES)[number]

// ── 기간 상태 이름표 키(common.statusLabels.<키> — 회원권 화면·마이페이지·상세 공용) ─────────────────────────
// active·refund_pending·held·refunded·revoked 는 market_pass_grants.status, next·expired 는 시각으로 정하는 표시 상태.
export const MARKET_PASS_STATUS_LABEL_KEYS = ['active', 'next', 'refund_pending', 'held', 'refunded', 'revoked', 'expired'] as const
export type MarketPassStatusLabelKey = (typeof MARKET_PASS_STATUS_LABEL_KEYS)[number]

export type MarketPassGrantStatus = 'active' | 'refund_pending' | 'held' | 'refunded' | 'revoked'

// ── 설정(system_settings 'market_pass_policy' — M2 market_pass_policy_valid 와 같은 8개 키·범위) ────────────────
export const MARKET_PASS_POLICY_SETTING_KEY = 'market_pass_policy'

export interface MarketPassPolicy {
  version: number
  dailyDownloadLimit: number
  refundDays: number
  reminderDaysBefore: number[]
  maxPriceWon: number
  allowedPaymentMethods: string[]
  openToMembers: boolean
  emailEnabled: boolean
}

const MARKET_PASS_POLICY_KEYS = ['allowedPaymentMethods', 'dailyDownloadLimit', 'emailEnabled', 'maxPriceWon', 'openToMembers', 'refundDays', 'reminderDaysBefore', 'version']

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}
const isIntIn = (value: unknown, min: number, max: number): value is number =>
  typeof value === 'number' && Number.isInteger(value) && value >= min && value <= max

// DB 값 → 정책. DB 검사와 같은 규칙에 하나라도 어긋나면 null(DB 도 그 값으로는 주문·다운로드를 받지 않는다 — PASS_POLICY_INVALID).
export function parseMarketPassPolicy(value: unknown): MarketPassPolicy | null {
  if (!isPlainObject(value)) return null
  const keys = Object.keys(value).sort()
  if (keys.length !== MARKET_PASS_POLICY_KEYS.length || keys.some((key, index) => key !== MARKET_PASS_POLICY_KEYS[index])) return null
  if (!isIntIn(value.version, 1, 999_999_999) || !isIntIn(value.dailyDownloadLimit, 1, 1000)
    || !isIntIn(value.refundDays, 0, 3650) || !isIntIn(value.maxPriceWon, 1000, 10_000_000)) return null
  if (typeof value.openToMembers !== 'boolean' || typeof value.emailEnabled !== 'boolean') return null
  const days = value.reminderDaysBefore
  if (!Array.isArray(days) || days.length > 5 || !days.every((day) => isIntIn(day, 1, 365)) || new Set(days).size !== days.length) return null
  const methods = value.allowedPaymentMethods
  if (!Array.isArray(methods) || methods.length < 1 || methods.length > 10
    || !methods.every((method) => typeof method === 'string' && /^[a-z][a-z0-9_]{0,39}$/.test(method))
    || new Set(methods).size !== methods.length) return null
  return {
    version: value.version,
    dailyDownloadLimit: value.dailyDownloadLimit,
    refundDays: value.refundDays,
    reminderDaysBefore: [...days] as number[],
    maxPriceWon: value.maxPriceWon,
    allowedPaymentMethods: [...methods] as string[],
    openToMembers: value.openToMembers,
    emailEnabled: value.emailEnabled,
  }
}

// ── 읽기 함수 반환 모양(손 타입 — 시각은 ISO 문자열) ───────────────────────────────────────────────────────
// 판정 함수 get_market_pass_refund_eligibility(M2 11-1)의 반환
export interface MarketPassRefundEligibility {
  eligible: boolean
  code: string | null
  deadline: string | null
  downloadCount: number
  adminConfirmedOnly: boolean
}

// get_market_pass_catalog()(M2 10-2 — 비로그인 /passes)
export interface MarketPassCatalogProduct {
  workspaceSubject: string
  subjectLabel: string
  displayName: string
  price: number
  durationDays: number
  salesEnabled: boolean
  sortOrder: number
  productId: string
  itemCount: number
}

export interface MarketPassCatalog {
  policy: { dailyDownloadLimit: number; refundDays: number; openToMembers: boolean }
  products: MarketPassCatalogProduct[]
}

// get_market_pass_status(p_user_id)(M2 10-3 — 회원권 화면·마이페이지·상품 상세)
export interface MarketPassStatusGrant {
  grantId: string
  orderUuid: string
  orderId: string
  status: MarketPassGrantStatus
  startsAt: string
  endsAt: string
  durationDays: number
  paidAt: string | null
  amount: number
  isCurrent: boolean
  isFuture: boolean
  isExpired: boolean
  refund: { deadline: string | null; downloadCount: number; canRequestRefund: boolean; code: string | null }
  openRequest: { requestId: string; origin: string; status: string; requestedAt: string; canWithdrawRequest: boolean } | null
  lastRejected: { requestId: string; rejectedAt: string; reason: string } | null
  lastWithdrawnAt: string | null
}

export interface MarketPassStatusSubject {
  workspaceSubject: string
  subjectLabel: string
  displayName: string
  productId: string
  price: number
  durationDays: number
  salesEnabled: boolean
  purchasable: boolean
  itemCount: number
  hasActivePass: boolean
  current: { grantId: string; startsAt: string; endsAt: string } | null
  chainEndsAt: string | null
  onHold: boolean
  todayCount: number
  dailyLimit: number
  grants: MarketPassStatusGrant[]
}

export interface MarketPassStatus {
  ok: true
  now: string
  canBuy: boolean
  policy: { dailyDownloadLimit: number; refundDays: number; openToMembers: boolean }
  subjects: MarketPassStatusSubject[]
}

// 회원 화면(마이페이지 메뉴·/passes·/mypage/passes)에 회원권을 보일지. 설정 '회원 공개'(openToMembers)가 꺼져 있으면
// 관리자 계정(canBuy — DB 가 판정)과 회원권 기록이 있는 회원에게만 보인다. 상태를 읽지 못하면(null) 감춘다.
export function isMarketPassVisible(status: MarketPassStatus | null): boolean {
  if (!status) return false
  return status.canBuy || status.subjects.some((subject) => subject.grants.length > 0)
}

// list_market_pass_admin(p_filters)(M3 4 — 관리자 회원권 화면)
export interface MarketPassAdminProduct {
  productId: string
  workspaceSubject: string
  subjectLabel: string
  displayName: string
  price: number
  durationDays: number
  salesEnabled: boolean
  sortOrder: number
  revision: number
  updatedAt: string
  itemCount: number
  salesWithoutItems: boolean
}

export interface MarketPassAdminRefundRequest {
  requestId: string
  userId: string
  email: string | null
  workspaceSubject: string
  amount: number
  orderId: string
  paidAt: string | null
  requestedAt: string
  deadlineAt: string | null
  grantId: string
  grantStartsAt: string
  grantEndsAt: string
  adminConfirmedOnly: boolean
  eligibility: MarketPassRefundEligibility
  waitingAlertOpen: boolean
}

export interface MarketPassAdminOpenRefundJob {
  requestId: string
  userId: string
  email: string | null
  origin: string
  status: string
  failureCode: string | null
  amount: number
  providerPartialCancelAmount: number | null
  requestedAt: string | null
  processedAt: string | null
  lastAttemptAt: string | null
  providerCancelSucceededAt: string | null
  orderId: string
  orderUuid: string
  mulNo: string | null
  grantId: string
  grantStatus: MarketPassGrantStatus
  workspaceSubject: string
  cancelMarker: boolean
  partialCancelMarker: boolean
  referenceMismatchOrderId: string | null
}

export interface MarketPassAdminManualReviewOrder {
  orderUuid: string
  orderId: string
  userId: string
  email: string | null
  workspaceSubject: string
  amount: number
  failureCode: string | null
  reason: string | null
  mulNo: string | null
  observedPaidAmount: number | null
  paidFeedbackAt: string | null
  paidAmount: number | null
  adminPaidConfirmedAt: string | null
  hasGrant: boolean
  cancelMarker: boolean
  partialCancelMarker: boolean
  referenceMismatchOrderId: string | null
  paymentAttachedToOtherOrder: boolean
  withdrawnHold: boolean
  memberWithdrawn: boolean
  updatedAt: string
}

export interface MarketPassAdminCancelRequestUnconfirmed {
  orderUuid: string
  orderId: string
  mulNo: string | null
  closedMethod: string
  closedAt: string
  alertOpen: boolean
}

export interface MarketPassAdminGrant {
  grantId: string
  userId: string
  email: string | null
  workspaceSubject: string
  status: MarketPassGrantStatus
  statusReason: string | null
  startsAt: string
  endsAt: string
  durationDays: number
  orderUuid: string
  orderId: string
  orderStatus: string
  mulNo: string | null
  amount: number
  paidAt: string | null
  downloadCount: number
  refundNow: MarketPassRefundEligibility
  waitingBehindHold: boolean
}

export interface MarketPassAdminRequestHistory {
  requestId: string
  grantId: string
  origin: string
  status: string
  requestedAt: string | null
  withdrawnAt: string | null
  rejectedAt: string | null
  rejectEligible: boolean | null
  rejectMemberReason: string | null
  completedAt: string | null
  externalMethod: string | null
  consoleResult: string | null
  processedBy: string | null
  resolvedBy: string | null
}

export interface MarketPassAdminList {
  products: MarketPassAdminProduct[]
  refundRequests: MarketPassAdminRefundRequest[]
  openRefundJobs: MarketPassAdminOpenRefundJob[]
  manualReviewOrders: MarketPassAdminManualReviewOrder[]
  cancelRequestUnconfirmed: MarketPassAdminCancelRequestUnconfirmed[]
  grants: MarketPassAdminGrant[]
  requestHistory: MarketPassAdminRequestHistory[]
}
