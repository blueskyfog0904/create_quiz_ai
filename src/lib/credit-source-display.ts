interface CreditSourcePlanInfo {
  name: string
  price: number
}

export type CreditSourceCategory =
  | 'plan_purchase'
  | 'admin_grant'
  | 'system_refund'
  | 'bonus'
  | 'legacy_unknown'
  // 30번 묶음: 쿠폰으로 받은 크레딧(현금 환불·매출과 분리, 반드시 유효기간 있음)
  | 'coupon'

export type AdminGrantCategory = 'compensation' | 'event' | 'refund' | 'other'

export interface CreditSourceDisplayInput {
  status: 'active' | 'pending_refund' | 'refunded'
  plan: CreditSourcePlanInfo | null
  sourceCategory: CreditSourceCategory
}

// 회원에게 보이는 쿠폰 이름표(DB coupon_content.member). 못 읽으면 null → 기존 공통 단어('기타 지급')로 보인다.
export interface CouponSourceLabels {
  sourceLabel: string
  revokedSourceLabel: string
}

function getNonPlanSourceLabel(sourceCategory: CreditSourceCategory): string {
  switch (sourceCategory) {
    // 충전으로 생긴 크레딧인데 요금제를 읽지 못한 경우: 판매가 꺼진 요금제는 회원 권한으로 읽을 수 없다(pricing_plans 의 RLS 가 판매 중인 것만 보여 준다).
    case 'plan_purchase':
      return '충전 상품 구매'
    case 'admin_grant':
      return '관리자 지급'
    case 'system_refund':
      return '환불'
    case 'bonus':
      return '보너스'
    default:
      return '기타 지급'
  }
}

export function resolveAdminGrantSourceCategory(category: AdminGrantCategory): CreditSourceCategory {
  switch (category) {
    case 'event':
      return 'bonus'
    case 'refund':
      return 'system_refund'
    default:
      return 'admin_grant'
  }
}

// 회수된 쿠폰 크레딧인지(상태 배지를 '환불 완료'가 아니라 '회수됨'으로). originCategory 는 재지급 연결을 따라간 맨 위 원천의 분류 —
// 쿠폰 계통 재지급(system_refund) 원천도 회수되면 refunded 가 된다. 화면 데이터에 없으면(조회 실패·옛 데이터) 분류만 본다.
export function isRevokedCouponSource(source: {
  status: string
  sourceCategory: string
  originCategory?: string | null
}): boolean {
  return source.status === 'refunded' && (source.sourceCategory === 'coupon' || source.originCategory === 'coupon')
}

export function getCreditSourceCategoryLabel(
  source: CreditSourceDisplayInput,
  couponLabels?: CouponSourceLabels | null
): string {
  // 쿠폰 원천은 '충전'·'환불'로 보이면 안 된다. refunded 는 회수(현금 환불 아님).
  if (source.sourceCategory === 'coupon') {
    if (source.status === 'refunded') {
      return couponLabels?.revokedSourceLabel ?? `${getNonPlanSourceLabel(source.sourceCategory)} / 회수`
    }
    return couponLabels?.sourceLabel ?? getNonPlanSourceLabel(source.sourceCategory)
  }

  const baseLabel = source.plan?.name ?? getNonPlanSourceLabel(source.sourceCategory)

  if ((source.plan?.name || source.sourceCategory === 'plan_purchase') && source.status === 'refunded') {
    return `${baseLabel} / 환불`
  }

  return baseLabel
}
