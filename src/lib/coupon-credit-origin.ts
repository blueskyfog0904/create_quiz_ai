// 30번 묶음(쿠폰) 6-6: 탈퇴한 결제 회원 자료 주문의 현금 정산 양식 — 주문 크레딧을 계통별(유상·쿠폰·그 밖의 무상·확인 불가)로 나눈 값의 해석과 판정.
// 값은 서버가 DB 계통 나눔 함수(서비스 키)로 읽어 주문 환불 문맥에 싣고, 양식(클라이언트)이 이 모듈로 해석한다. 의존성 없이 둔다.
// 계통(DB 가 정함): paid = 뿌리 충전 구매, coupon = 뿌리 쿠폰, otherFree = 그 밖의 무상(관리자 지급·보너스·옛 미상 분류,
//   재지급 연결이 없는 환불 재지급 원천 — 5회차 minor), unknown = 원천 id 가 없거나 원천 행이 없는 몫(+ 계통에 못 나눈 차이).
// 판정은 쓴 몫(consumed)이 아니라 아직 환불되지 않은 몫(remaining)으로 한다 — 자료 환불은 나중에 쓴 충전분부터 되돌리므로
// 부분 환불 뒤 남은 몫은 쿠폰일 때가 많다(4회차 지적).

export const CREDIT_ORIGIN_BUCKETS = ['paid', 'coupon', 'otherFree', 'unknown'] as const
export type CreditOriginBucket = (typeof CREDIT_ORIGIN_BUCKETS)[number]

// 관리자 화면 이름표(내부 운영 용어 — 코드 관례, 6-2 마지막 문단)
export const CREDIT_ORIGIN_BUCKET_LABELS: Record<CreditOriginBucket, string> = {
  paid: '유상(충전)',
  coupon: '쿠폰 계통',
  otherFree: '그 밖의 무상',
  unknown: '확인 불가',
}

export interface CreditOriginAmounts {
  consumed: number
  refunded: number
  remaining: number
}

export type MarketOrderCreditOrigin = Record<CreditOriginBucket, CreditOriginAmounts> & {
  chargedCredits: number
  committedCredits: number
  // 같은 주문에 앞서 남긴 현금 정산 기록
  priorCashRefunds: { count: number; amountWon: number }
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function count(value: unknown): number | null {
  return typeof value === 'number' && Number.isInteger(value) && value >= 0 ? value : null
}

// 하나라도 모양이 틀리면 null(부분만 쓰지 않는다) — 양식은 '출처를 확인하지 못함'으로 보고 확인 칸을 필수로 한다(안전 쪽).
export function parseMarketOrderCreditOrigin(raw: unknown): MarketOrderCreditOrigin | null {
  if (!isRecord(raw)) return null
  const buckets = {} as Record<CreditOriginBucket, CreditOriginAmounts>
  for (const bucket of CREDIT_ORIGIN_BUCKETS) {
    const amounts = raw[bucket]
    if (!isRecord(amounts)) return null
    const consumed = count(amounts.consumed)
    const refunded = count(amounts.refunded)
    const remaining = count(amounts.remaining)
    if (consumed === null || refunded === null || remaining === null) return null
    buckets[bucket] = { consumed, refunded, remaining }
  }
  const chargedCredits = count(raw.chargedCredits)
  const committedCredits = count(raw.committedCredits)
  const prior = raw.priorCashRefunds
  const priorCount = isRecord(prior) ? count(prior.count) : null
  const priorWon = isRecord(prior) ? count(prior.amountWon) : null
  if (chargedCredits === null || committedCredits === null || priorCount === null || priorWon === null) return null
  return { ...buckets, chargedCredits, committedCredits, priorCashRefunds: { count: priorCount, amountWon: priorWon } }
}

export interface WithdrawnCashRefundOriginCheck {
  // 계통 나눔을 읽지 못함(경고 + 확인 칸 필수)
  originUnknown: boolean
  // 남은 몫에 쿠폰·그 밖의 무상·확인 불가가 1 이상이거나 출처를 모름 → '쿠폰·무상 몫은 뺐습니다' 확인 칸을 체크해야 기록 버튼이 켜진다
  confirmRequired: boolean
  // 남은 몫에 유상(충전)이 없음 → '남은 몫에 유상(충전) 크레딧이 없어요' 경고(출처를 알 때만)
  noPaidRemaining: boolean
  // 같은 주문에 앞선 현금 정산 기록(없으면 null)
  priorCashRefund: { count: number; amountWon: number } | null
}

export function checkWithdrawnCashRefundOrigin(origin: MarketOrderCreditOrigin | null): WithdrawnCashRefundOriginCheck {
  if (!origin) return { originUnknown: true, confirmRequired: true, noPaidRemaining: false, priorCashRefund: null }
  const freeRemaining = origin.coupon.remaining + origin.otherFree.remaining + origin.unknown.remaining
  return {
    originUnknown: false,
    confirmRequired: freeRemaining >= 1,
    noPaidRemaining: origin.paid.remaining === 0,
    priorCashRefund: origin.priorCashRefunds.count > 0 ? origin.priorCashRefunds : null,
  }
}

// 현금 정산 기록 details 에 넣는 계통 스냅샷(나중에 확인할 수 있게 — 6-6 3). 기록 route 의 details 값이 글자·숫자·참거짓만 받으므로
// 계통별 {consumed, refunded, remaining} 을 JSON 글자로 넣는다(1,000자 안 — 숫자 12개). 출처를 모르면 null.
export function buildCreditOriginSnapshot(origin: MarketOrderCreditOrigin | null): string | null {
  if (!origin) return null
  return JSON.stringify(Object.fromEntries(CREDIT_ORIGIN_BUCKETS.map((bucket) => [bucket, origin[bucket]])))
}
