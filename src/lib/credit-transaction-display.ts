import type { CreditSourceCategory } from '@/lib/credit-source-display'

interface CreditTransactionSourceInfo {
  source_category: CreditSourceCategory
}

export interface CreditTransactionDisplayInput {
  type: string
  amount: number
  description: string
  source?: CreditTransactionSourceInfo | null
  // 30번: 쿠폰 받기 'coupon_redemption'·쿠폰 회수 'coupon_revoke' 등(credit_transactions.resource_type)
  resource_type?: string | null
}

// 회원에게 보이는 쿠폰 거래 글(DB coupon_content). 못 읽으면 null → 기존 공통 단어('지급')로 보인다.
// 자리표시 {크레딧} 은 여기서 채운다(이 파일은 화면·시험이 그대로 불러 쓰므로 다른 모듈을 불러오지 않는다).
export interface CouponLedgerTexts {
  sourceLabel: string
  grantDescription: string
  revokeDescription: string
}

function fillCredits(template: string, amount: number): string {
  return template.split('{크레딧}').join(Math.abs(amount).toLocaleString())
}

function getPurchaseLabel(sourceCategory?: CreditSourceCategory | null, coupon?: CouponLedgerTexts | null): string {
  switch (sourceCategory) {
    // 쿠폰 지급은 '충전'으로 떨어지면 안 된다.
    case 'coupon':
      return coupon?.sourceLabel ?? '지급'
    case 'admin_grant':
    case 'bonus':
      return '지급'
    case 'system_refund':
      return '환불'
    case 'plan_purchase':
    default:
      return '충전'
  }
}

function formatPurchaseDescription(
  description: string,
  amount: number,
  sourceCategory?: CreditSourceCategory | null,
  coupon?: CouponLedgerTexts | null
): string {
  const creditsText = `크레딧 ${amount.toLocaleString()}개`

  switch (sourceCategory) {
    case 'coupon':
      return coupon ? fillCredits(coupon.grantDescription, amount) : `${creditsText} 지급`
    case 'admin_grant':
    case 'bonus':
      return `${creditsText} 지급`
    case 'system_refund':
      return `${creditsText} 환불`
    case 'plan_purchase':
    default:
      return `${creditsText} 충전`
  }
}

function formatConsumeDescription(description: string): string {
  if (description.includes('문제마켓')) {
    return description
  }

  return description.replace(/구매$/, '사용')
}

export function getCreditTransactionTypeLabel(
  transaction: CreditTransactionDisplayInput,
  coupon?: CouponLedgerTexts | null
): string {
  if (transaction.type === 'purchase') {
    return getPurchaseLabel(transaction.source?.source_category, coupon)
  }

  if (transaction.type === 'admin_grant') {
    return '지급'
  }

  if (transaction.type === 'consume') {
    return '사용'
  }

  if (transaction.type === 'refund') {
    // 관리자 지급분에서 빠진 음수 기록은 관리자 회수(20261118150000). 쿠폰 회수(30번)도 '회수'(현금 환불 아님).
    const category = transaction.source?.source_category
    if (transaction.amount < 0 && (category === 'admin_grant' || category === 'bonus' || category === 'system_refund' || category === 'coupon'
      || transaction.resource_type === 'coupon_revoke')) {
      return '회수'
    }
    return '환불'
  }

  // 회원 탈퇴 때 남은 크레딧 소멸(10번 묶음). 사용이 아니다.
  if (transaction.type === 'withdrawal_forfeit') {
    return '탈퇴로 소멸'
  }

  return transaction.type
}

export function getCreditTransactionDescription(
  transaction: CreditTransactionDisplayInput,
  coupon?: CouponLedgerTexts | null
): string {
  if (transaction.type === 'purchase') {
    return formatPurchaseDescription(
      transaction.description,
      transaction.amount,
      transaction.source?.source_category,
      coupon
    )
  }

  // 쿠폰 회수 행(쿠폰 계통 재지급 원천의 회수 포함 — 분류가 아니라 resource_type 으로 본다). 문구가 없으면 저장된 설명 그대로.
  if (transaction.type === 'refund' && transaction.amount < 0 && transaction.resource_type === 'coupon_revoke' && coupon) {
    return fillCredits(coupon.revokeDescription, transaction.amount)
  }

  if (transaction.type === 'consume') {
    return formatConsumeDescription(transaction.description)
  }

  if (transaction.type === 'admin_grant') {
    return `크레딧 ${transaction.amount.toLocaleString()}개 지급`
  }

  return transaction.description
}

// 회원 거래 표 배지 색 묶음. 기존 거래는 이름표 글자로, 쿠폰 받기·회수(30번)는 거래 종류(resource_type)로 정한다 —
// 쿠폰 이름표는 DB 문구라 대표가 고치면 글자 비교로는 회색 기본 배지가 되기 때문이다.
export function getCreditTransactionBadgeTone(
  transaction: Pick<CreditTransactionDisplayInput, 'resource_type'>,
  label: string
): 'grant' | 'recovery' | 'neutral' {
  if (transaction.resource_type === 'coupon_redemption') return 'grant'
  if (transaction.resource_type === 'coupon_revoke') return 'recovery'
  if (label === '충전' || label === '지급') return 'grant'
  if (label === '환불' || label === '회수') return 'recovery'
  return 'neutral'
}
