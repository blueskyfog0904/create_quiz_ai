import type { Json } from '@/types/supabase'

// 자료 구매 고지·환불 기간(계획 docs/plan-bundle7-purchase-notice.md). 값은 DB(system_settings)에만 둔다.
// 지문(noticeSha256)은 서버만 계산한다(market-purchase-policy-server.ts) — DB 함수 record_purchase_notice_ack 와 같은 규칙.
export const MARKET_PURCHASE_POLICY_SETTING_KEY = 'market_purchase_policy'
export const MARKET_REFUND_DAYS_PLACEHOLDER = '{자료환불기간}'
export const MARKET_REFUND_DAYS_MAX = 3650
// 28번(계획 docs/plan-bundle28-download-period.md 2-1·8-1): 다운로드 기간 두 일수의 자리표시. 값은 DB 키 downloadHoldDays·downloadAfterDays.
export const MARKET_DOWNLOAD_HOLD_DAYS_PLACEHOLDER = '{자료보관기간}'
export const MARKET_DOWNLOAD_AFTER_DAYS_PLACEHOLDER = '{자료다운로드기간}'
// 날짜 문장 키 3개에만 쓰는 자리. 화면이 그 주문의 날짜('N월 N일(한국 시간)')로 채운다.
export const MARKET_DOWNLOAD_DATE_PLACEHOLDER = '{날짜}'

export const MARKET_PURCHASE_POLICY_TEXT_KEYS = [
  'checkboxLabel',
  'confirmNotice',
  'usageScopeNotice',
  'downloadPeriodNotice',
  'detailRefundNotice',
  'refundExpiredReason',
  'purchaseCompleteNotice',
  'partialRefundConfirmNotice',
] as const

export type MarketPurchasePolicyTextKey = (typeof MARKET_PURCHASE_POLICY_TEXT_KEYS)[number]
export type MarketPurchasePolicyTexts = Record<MarketPurchasePolicyTextKey, string>

export interface MarketPurchasePolicy extends MarketPurchasePolicyTexts {
  version: number
  refundDays: number
}

// 화면에 내려 주는 값: 문구는 모두 채운 문장, 지문은 서버가 계산한 값.
export interface MarketPurchasePolicyView extends MarketPurchasePolicyTexts {
  refundDays: number
  noticeSha256: string
  // 28번: 지금 설정의 두 일수(상품 상세 '구매 전 확인' 배지용). 두 키가 없거나(시행 전·끄기) 값이 틀리면 null.
  // 이미 산 주문에는 쓰지 않는다 — 주문별 날짜는 파일마다 내려 주는 downloadExpiresAt 을 쓴다.
  downloadPeriod: MarketDownloadPeriodDays | null
  // 28번: 새 문구 8개(채우기 전 원문 — 기간 자리표시가 없는 글이다). 없거나 규칙을 어긴 키만 null 이고 화면은 그 문장만 숨긴다.
  // 날짜 문장 3개는 fillMarketDownloadDate 로 {날짜} 를 채워 쓴다.
  downloadPeriodTexts: MarketPurchaseExtraTexts
}

// 409 PURCHASE_NOTICE_CHANGED 의 details 와 같은 모양(구매 확인창이 쓰는 부분).
export interface MarketPurchaseNotice {
  checkboxLabel: string
  confirmNotice: string
  noticeSha256: string
  refundDays: number
}

export const MARKET_PURCHASE_POLICY_TEXT_LIMITS: Record<MarketPurchasePolicyTextKey, number> = {
  checkboxLabel: 300,
  confirmNotice: 1000,
  usageScopeNotice: 500,
  downloadPeriodNotice: 500,
  detailRefundNotice: 1000,
  refundExpiredReason: 200,
  purchaseCompleteNotice: 300,
  partialRefundConfirmNotice: 800,
}

// 환불 기간을 문장에 넣어야 하는 문구(기간을 숫자로 적지 못하게 한다).
export const MARKET_PURCHASE_POLICY_PLACEHOLDER_REQUIRED: readonly MarketPurchasePolicyTextKey[] = [
  'checkboxLabel',
  'detailRefundNotice',
  'refundExpiredReason',
]

export const MARKET_PURCHASE_POLICY_TEXT_LABELS: Record<MarketPurchasePolicyTextKey, string> = {
  checkboxLabel: '구매 확인 체크 문구',
  confirmNotice: '구매 확인창 고지',
  usageScopeNotice: '이용 범위',
  downloadPeriodNotice: '이용 기간·다운로드',
  detailRefundNotice: '상품 상세 환불 안내',
  refundExpiredReason: '환불 기간 지남 안내',
  purchaseCompleteNotice: '상품 상세 담기 버튼 아래 안내',
  partialRefundConfirmNotice: '받지 않은 자료 환불 확인',
}

export function isPositiveRefundDays(value: unknown): value is number {
  return typeof value === 'number' && Number.isInteger(value) && value > 0 && value <= MARKET_REFUND_DAYS_MAX
}

// DB 값 해석. 하나라도 형식이 틀리면 null(구매는 막고 "잠시 후 다시 시도"). 문구는 고치지 않는다(지문이 DB 와 같아야 함).
export function parseMarketPurchasePolicy(input: Json | null | undefined): MarketPurchasePolicy | null {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return null
  const value = input as Record<string, unknown>
  if (!isPositiveRefundDays(value.refundDays)) return null
  const texts = {} as MarketPurchasePolicyTexts
  for (const key of MARKET_PURCHASE_POLICY_TEXT_KEYS) {
    const text = value[key]
    if (typeof text !== 'string' || text.trim() === '') return null
    texts[key] = text
  }
  return {
    version: typeof value.version === 'number' ? value.version : 1,
    refundDays: value.refundDays,
    ...texts,
  }
}

// 28번 2-1: 다운로드 기간 두 일수 읽기. 두 키가 모두 없으면 'none'(시행 전·끄기 = 기간 제한 없음),
// 둘 다 1~3650 정수면 'on', 그 밖(하나만 있음·글자 "7"·7.5·0·3651·null)은 'invalid'(구매만 닫는다).
// parseMarketPurchasePolicy 에는 넣지 않는다 — 환불 신청·승인·거부가 같은 해석을 쓰므로 이 값이 깨져도 환불은 멈추지 않아야 한다(8-1).
// 같은 규칙을 checkout-consent.ts(2판 묶음)와 DB 함수(record_purchase_notice_ack·build_checkout_consent_v2)가 다시 한다.
export interface MarketDownloadPeriodDays {
  downloadHoldDays: number
  downloadAfterDays: number
}

export type MarketDownloadPeriodSetting =
  | { status: 'none' }
  | ({ status: 'on' } & MarketDownloadPeriodDays)
  | { status: 'invalid' }

export function readMarketDownloadPeriodSetting(input: unknown): MarketDownloadPeriodSetting {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return { status: 'invalid' }
  const value = input as Record<string, unknown>
  const hasHold = Object.hasOwn(value, 'downloadHoldDays')
  const hasAfter = Object.hasOwn(value, 'downloadAfterDays')
  if (!hasHold && !hasAfter) return { status: 'none' }
  if (!isPositiveRefundDays(value.downloadHoldDays) || !isPositiveRefundDays(value.downloadAfterDays)) return { status: 'invalid' }
  return { status: 'on', downloadHoldDays: value.downloadHoldDays, downloadAfterDays: value.downloadAfterDays }
}

export function toMarketDownloadPeriodDays(setting: MarketDownloadPeriodSetting): MarketDownloadPeriodDays | null {
  return setting.status === 'on' ? { downloadHoldDays: setting.downloadHoldDays, downloadAfterDays: setting.downloadAfterDays } : null
}

// 새 자리표시 두 개를 쓸 수 있는 글(8-1). 그 밖의 글에서는 저장을 거부한다:
// refundExpiredReason 은 환불 판정이 환불 기간만으로 채우고, partialRefundConfirmNotice·usageScopeNotice 는 이미 산 주문에도 보이는 글이다.
export const MARKET_DOWNLOAD_PLACEHOLDER_ALLOWED: readonly MarketPurchasePolicyTextKey[] = [
  'downloadPeriodNotice',
  'purchaseCompleteNotice',
  'checkboxLabel',
  'confirmNotice',
  'detailRefundNotice',
]

// 두 일수가 있으면 두 자리표시가 모두 있어야 하는 글: 상세·세부 항목의 다운로드 기간 글, 1판 동의 원문(체크 문구).
export const MARKET_DOWNLOAD_PLACEHOLDER_REQUIRED: readonly MarketPurchasePolicyTextKey[] = ['downloadPeriodNotice', 'checkboxLabel']

export function hasMarketDownloadPlaceholder(text: string): boolean {
  return text.includes(MARKET_DOWNLOAD_HOLD_DAYS_PLACEHOLDER) || text.includes(MARKET_DOWNLOAD_AFTER_DAYS_PLACEHOLDER)
}

// {자료환불기간} 을 모두 바꾼다(DB 함수의 replace 와 같은 결과).
export function fillMarketRefundDays(text: string, refundDays: number): string {
  return text.split(MARKET_REFUND_DAYS_PLACEHOLDER).join(String(refundDays))
}

// 28번 8-1: 자리표시 셋을 한 곳에서 채운다. 두 일수가 없으면(null) 환불 기간만 채운다(DB 함수의 replace 와 같은 결과).
export interface MarketPolicyPlaceholderValues {
  refundDays: number
  downloadHoldDays: number | null
  downloadAfterDays: number | null
}

export function fillMarketPolicyPlaceholders(text: string, values: MarketPolicyPlaceholderValues): string {
  let filled = fillMarketRefundDays(text, values.refundDays)
  if (values.downloadHoldDays !== null && values.downloadAfterDays !== null) {
    filled = filled
      .split(MARKET_DOWNLOAD_HOLD_DAYS_PLACEHOLDER).join(String(values.downloadHoldDays))
      .split(MARKET_DOWNLOAD_AFTER_DAYS_PLACEHOLDER).join(String(values.downloadAfterDays))
  }
  return filled
}

// period: 지금 설정의 두 일수(없으면 null). 넘기지 않으면 환불 기간만 채운다(28번 전과 같은 결과).
export function fillMarketPurchasePolicyTexts(policy: MarketPurchasePolicy, period: MarketDownloadPeriodDays | null = null): MarketPurchasePolicyTexts {
  const filled = {} as MarketPurchasePolicyTexts
  for (const key of MARKET_PURCHASE_POLICY_TEXT_KEYS) {
    filled[key] = fillMarketPolicyPlaceholders(policy[key], {
      refundDays: policy.refundDays,
      downloadHoldDays: period?.downloadHoldDays ?? null,
      downloadAfterDays: period?.downloadAfterDays ?? null,
    })
  }
  return filled
}

// 28번 9-2: 1판(펼친 고지) 동의 원문 두 글. 구매를 닫아야 하면 null — DB record_purchase_notice_ack 의 1판 갈래와 같은 규칙.
//   · 두 일수 값이 틀리거나 하나만 있음
//   · 두 일수가 있는데 체크 문구에 두 자리표시가 모두 있지 않음(본 글 = 기록된 글)
//   · 두 일수가 없는데 두 글에 새 자리표시가 있음(채울 숫자가 없음)
export function buildMarketPurchaseNoticeTexts(policy: MarketPurchasePolicy, setting: MarketDownloadPeriodSetting): Pick<MarketPurchasePolicyTexts, 'checkboxLabel' | 'confirmNotice'> | null {
  if (setting.status === 'invalid') return null
  if (setting.status === 'on') {
    if (!policy.checkboxLabel.includes(MARKET_DOWNLOAD_HOLD_DAYS_PLACEHOLDER) || !policy.checkboxLabel.includes(MARKET_DOWNLOAD_AFTER_DAYS_PLACEHOLDER)) return null
  } else if (hasMarketDownloadPlaceholder(policy.checkboxLabel) || hasMarketDownloadPlaceholder(policy.confirmNotice)) {
    return null
  }
  const period = toMarketDownloadPeriodDays(setting)
  const values: MarketPolicyPlaceholderValues = {
    refundDays: policy.refundDays,
    downloadHoldDays: period?.downloadHoldDays ?? null,
    downloadAfterDays: period?.downloadAfterDays ?? null,
  }
  return {
    checkboxLabel: fillMarketPolicyPlaceholders(policy.checkboxLabel, values),
    confirmNotice: fillMarketPolicyPlaceholders(policy.confirmNotice, values),
  }
}

// 28번 8-1: 새 문구 8개. parseMarketPurchasePolicy 의 필수 키 8개와 따로 읽는다(없거나 깨지면 그 키만 null — 환불·다운로드로 번지지 않는다).
// 앞의 7개는 시행 스크립트가 두 일수와 함께 넣고, cartAlreadyOwnedNotice 는 두 일수와 관계없이 쓴다(준비 스크립트).
// 모두 이미 산 주문에 보이는 글이라 기간 자리표시를 쓰지 않는다. 날짜 문장 3개에는 {날짜} 자리가 꼭 한 번 있다.
export const MARKET_DOWNLOAD_PERIOD_TEXT_KEYS = [
  'purchaseCompleteDialogNotice',
  'libraryDownloadPeriodNotice',
  'downloadExpiredNotice',
  'firstDownloadConfirmNotice',
  'libraryHoldDeadlineNotice',
  'libraryRedownloadDeadlineNotice',
  'firstDownloadDeadlineNotice',
] as const
export const MARKET_DOWNLOAD_DATE_TEXT_KEYS = ['libraryHoldDeadlineNotice', 'libraryRedownloadDeadlineNotice', 'firstDownloadDeadlineNotice'] as const
export const MARKET_CART_ALREADY_OWNED_NOTICE_KEY = 'cartAlreadyOwnedNotice'
export const MARKET_PURCHASE_EXTRA_TEXT_KEYS = [...MARKET_DOWNLOAD_PERIOD_TEXT_KEYS, MARKET_CART_ALREADY_OWNED_NOTICE_KEY] as const

export type MarketPurchaseExtraTextKey = (typeof MARKET_PURCHASE_EXTRA_TEXT_KEYS)[number]
export type MarketPurchaseExtraTexts = Record<MarketPurchaseExtraTextKey, string | null>

export const MARKET_PURCHASE_EXTRA_TEXT_LIMITS: Record<MarketPurchaseExtraTextKey, number> = {
  purchaseCompleteDialogNotice: 300,
  libraryDownloadPeriodNotice: 300,
  downloadExpiredNotice: 200,
  firstDownloadConfirmNotice: 300,
  libraryHoldDeadlineNotice: 100,
  libraryRedownloadDeadlineNotice: 100,
  firstDownloadDeadlineNotice: 100,
  cartAlreadyOwnedNotice: 100,
}

export const MARKET_PURCHASE_EXTRA_TEXT_LABELS: Record<MarketPurchaseExtraTextKey, string> = {
  purchaseCompleteDialogNotice: '구매 완료 창 다운로드 기간 안내',
  libraryDownloadPeriodNotice: '자료 보관함 다운로드 기간 안내',
  downloadExpiredNotice: '다운로드 기간 종료 안내',
  firstDownloadConfirmNotice: '처음 받기 확인 안내',
  libraryHoldDeadlineNotice: '받기 전 날짜 문장',
  libraryRedownloadDeadlineNotice: '받은 뒤 날짜 문장',
  firstDownloadDeadlineNotice: '처음 받기 확인 날짜 문장',
  cartAlreadyOwnedNotice: '장바구니 이미 구매한 자료 안내',
}

function isMarketDownloadDateTextKey(key: MarketPurchaseExtraTextKey): boolean {
  return (MARKET_DOWNLOAD_DATE_TEXT_KEYS as readonly string[]).includes(key)
}

// 새 문구 한 칸 검사. 문제가 없으면 null. 날짜 문장은 {날짜} 가 꼭 한 번, 그 밖의 글은 중괄호 없음.
export function checkMarketPurchaseExtraText(key: MarketPurchaseExtraTextKey, text: unknown): string | null {
  const label = MARKET_PURCHASE_EXTRA_TEXT_LABELS[key]
  if (typeof text !== 'string' || text.trim() === '') return `${label}을(를) 입력해 주세요.`
  if (text.length > MARKET_PURCHASE_EXTRA_TEXT_LIMITS[key]) {
    return `${label}은(는) ${MARKET_PURCHASE_EXTRA_TEXT_LIMITS[key]}자 이하로 입력해 주세요.`
  }
  if (isMarketDownloadDateTextKey(key)) {
    const pieces = text.split(MARKET_DOWNLOAD_DATE_PLACEHOLDER)
    if (pieces.length !== 2) return `${label}에는 날짜 자리 ${MARKET_DOWNLOAD_DATE_PLACEHOLDER}을(를) 한 번만 넣어 주세요.`
    if (/[{}]/.test(pieces.join(''))) return `${label}에는 ${MARKET_DOWNLOAD_DATE_PLACEHOLDER} 외의 중괄호를 쓸 수 없습니다.`
  } else if (/[{}]/.test(text)) {
    return `${label}에는 중괄호를 쓸 수 없습니다(이미 구매한 자료에 보이는 글이라 기간 자리표시를 쓰지 않습니다).`
  }
  return null
}

// 저장된 원본에서 새 문구를 읽는다. 없거나 규칙을 어긴 키는 null(그 문장만 숨김).
export function readMarketPurchaseExtraTexts(input: unknown): MarketPurchaseExtraTexts {
  const value = input && typeof input === 'object' && !Array.isArray(input) ? input as Record<string, unknown> : {}
  const texts = {} as MarketPurchaseExtraTexts
  for (const key of MARKET_PURCHASE_EXTRA_TEXT_KEYS) {
    const text = value[key]
    texts[key] = checkMarketPurchaseExtraText(key, text) === null ? text as string : null
  }
  return texts
}

// 날짜 문장의 {날짜} 를 채운다. dateLabel 은 'N월 N일(한국 시간)' 꼴(market-download-period.ts 의 formatMarketDownloadLastDay).
export function fillMarketDownloadDate(text: string, dateLabel: string): string {
  return text.split(MARKET_DOWNLOAD_DATE_PLACEHOLDER).join(dateLabel)
}

// 지문 대상 문장(채운 체크 문구 + 줄바꿈 + 채운 고지 본문).
export function buildMarketPurchaseNoticeText(checkboxLabel: string, confirmNotice: string): string {
  return `${checkboxLabel}\n${confirmNotice}`
}

// 저장 전 정리: 줄바꿈 CRLF→LF, 앞뒤 공백 제거.
export function normalizeMarketPurchasePolicyText(value: string): string {
  return value.replace(/\r\n?/g, '\n').trim()
}

// 관리자 저장 검사. 문제가 없으면 null.
// period: 지금 설정의 두 일수(없으면 null). 두 일수가 있을 때만 새 자리표시를 쓸 수 있고(정해진 글에서만),
// 그때는 새 자리표시를 쓸 수 있는 글 전부에 '기간을 숫자로 직접 적지 않기' 검사를 건다(28번 8-1).
export function validateMarketPurchasePolicyTexts(texts: MarketPurchasePolicyTexts, period: MarketDownloadPeriodDays | null = null): string | null {
  for (const key of MARKET_PURCHASE_POLICY_TEXT_KEYS) {
    const label = MARKET_PURCHASE_POLICY_TEXT_LABELS[key]
    const text = texts[key]
    if (!text) return `${label}을(를) 입력해 주세요.`
    if (text.length > MARKET_PURCHASE_POLICY_TEXT_LIMITS[key]) {
      return `${label}은(는) ${MARKET_PURCHASE_POLICY_TEXT_LIMITS[key]}자 이하로 입력해 주세요.`
    }
    const downloadAllowed = period !== null && MARKET_DOWNLOAD_PLACEHOLDER_ALLOWED.includes(key)
    if (!downloadAllowed && hasMarketDownloadPlaceholder(text)) {
      return period === null
        ? `${label}에는 다운로드 기간 자리표시를 쓸 수 없습니다(다운로드 기간이 아직 시행 전입니다).`
        : `${label}에는 다운로드 기간 자리표시를 쓸 수 없습니다.`
    }
    const rest = text.split(MARKET_REFUND_DAYS_PLACEHOLDER).join('')
      .split(MARKET_DOWNLOAD_HOLD_DAYS_PLACEHOLDER).join('')
      .split(MARKET_DOWNLOAD_AFTER_DAYS_PLACEHOLDER).join('')
    if (/[{}]/.test(rest)) {
      return downloadAllowed
        ? `${label}에는 정해진 자리표시 외의 중괄호를 쓸 수 없습니다.`
        : `${label}에는 ${MARKET_REFUND_DAYS_PLACEHOLDER} 외의 중괄호를 쓸 수 없습니다.`
    }
  }
  for (const key of MARKET_PURCHASE_POLICY_PLACEHOLDER_REQUIRED) {
    const label = MARKET_PURCHASE_POLICY_TEXT_LABELS[key]
    if (!texts[key].includes(MARKET_REFUND_DAYS_PLACEHOLDER)) {
      return `${label}에는 환불 기간 자리 ${MARKET_REFUND_DAYS_PLACEHOLDER}을(를) 넣어 주세요.`
    }
    if (/\d\s*일/.test(texts[key])) {
      return `${label}에는 기간을 숫자로 적지 말고 ${MARKET_REFUND_DAYS_PLACEHOLDER}을(를) 써 주세요.`
    }
  }
  if (period !== null) {
    for (const key of MARKET_DOWNLOAD_PLACEHOLDER_REQUIRED) {
      const label = MARKET_PURCHASE_POLICY_TEXT_LABELS[key]
      if (!texts[key].includes(MARKET_DOWNLOAD_HOLD_DAYS_PLACEHOLDER) || !texts[key].includes(MARKET_DOWNLOAD_AFTER_DAYS_PLACEHOLDER)) {
        return `${label}에는 보관 일수 자리 ${MARKET_DOWNLOAD_HOLD_DAYS_PLACEHOLDER}와 받은 뒤 일수 자리 ${MARKET_DOWNLOAD_AFTER_DAYS_PLACEHOLDER}을(를) 모두 넣어 주세요.`
      }
    }
    for (const key of MARKET_DOWNLOAD_PLACEHOLDER_ALLOWED) {
      if (/\d\s*일/.test(texts[key])) {
        return `${MARKET_PURCHASE_POLICY_TEXT_LABELS[key]}에는 기간을 숫자로 적지 말고 자리표시를 써 주세요.`
      }
    }
  }
  return null
}

// 28번 2-2: 관리자 화면의 두 일수 저장 검사. 문제가 없으면 null. 보관 일수는 환불 기간보다 짧을 수 없다(2-1).
export function validateMarketDownloadPeriodDays(days: { downloadHoldDays: unknown; downloadAfterDays: unknown }, refundDays: number): string | null {
  if (!isPositiveRefundDays(days.downloadHoldDays)) return `보관 일수는 1~${MARKET_REFUND_DAYS_MAX} 사이의 정수로 입력해 주세요.`
  if (!isPositiveRefundDays(days.downloadAfterDays)) return `받은 뒤 일수는 1~${MARKET_REFUND_DAYS_MAX} 사이의 정수로 입력해 주세요.`
  if (days.downloadHoldDays < refundDays) return `보관 일수는 환불 기간(${refundDays}일)보다 짧을 수 없습니다.`
  return null
}

// 409 details·장바구니 응답 등 바깥에서 받은 고지 값 검사(형식이 틀리면 null → 확인창 닫고 새로고침).
export function parseMarketPurchaseNotice(input: unknown): MarketPurchaseNotice | null {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return null
  const value = input as Record<string, unknown>
  if (typeof value.checkboxLabel !== 'string' || value.checkboxLabel.trim() === '') return null
  if (typeof value.confirmNotice !== 'string' || value.confirmNotice.trim() === '') return null
  if (typeof value.noticeSha256 !== 'string' || !/^[0-9a-f]{64}$/.test(value.noticeSha256)) return null
  if (!isPositiveRefundDays(value.refundDays)) return null
  return {
    checkboxLabel: value.checkboxLabel,
    confirmNotice: value.confirmNotice,
    noticeSha256: value.noticeSha256,
    refundDays: value.refundDays,
  }
}
