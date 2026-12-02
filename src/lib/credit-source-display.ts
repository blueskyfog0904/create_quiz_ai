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

export type AdminGrantCategory = 'compensation' | 'event' | 'refund' | 'other'

export interface CreditSourceDisplayInput {
  status: 'active' | 'pending_refund' | 'refunded'
  plan: CreditSourcePlanInfo | null
  sourceCategory: CreditSourceCategory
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

export function getCreditSourceCategoryLabel(source: CreditSourceDisplayInput): string {
  const baseLabel = source.plan?.name ?? getNonPlanSourceLabel(source.sourceCategory)

  if ((source.plan?.name || source.sourceCategory === 'plan_purchase') && source.status === 'refunded') {
    return `${baseLabel} / 환불`
  }

  return baseLabel
}
