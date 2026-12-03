// 30번 묶음(쿠폰) 4-4·7-4: 쿠폰 회원 화면 문구(system_settings 'coupon_content')의 규칙. 문구 자체는 DB 에만 있다(코드에 기본 문구 없음).
// 값 모양: { revision, member: {...}, ledger: {...}, admin: {...}, errors: {...} } — 키 목록은 아래 COUPON_CONTENT_KEYS 하나가 기준이고,
// DB 문구 저장 함수(계획 5-9)·마이그레이션 INSERT 값·관리자 편집 화면이 같은 목록·같은 검사를 쓴다(tests/bundle30-coupon-content.test.mjs).
// 이 파일은 DB 적용 전에 배포되는 코드 1차라 새 DB 객체 이름을 적지 않는다(계약 시험).
// 키가 없거나(DB 적용 전) 형식이 틀리면 해석은 null — 화면은 쿠폰 입력 칸을 숨기고 내역 이름표는 기존 공통 단어로 보인다(정상 경로).
// 화면(클라이언트)에서도 쓰므로 의존성 없이 둔다.

export const COUPON_CONTENT_SETTING_KEY = 'coupon_content'

// 회원 받기 결과 코드(DB 가 돌려주는 값 — RAISE 아님). 코드마다 errors 문구가 하나씩 있다.
// COUPON_MEMBER_WITHDRAWAL_PENDING: 탈퇴 요청 처리 중인 회원(5회차 minor — 문구를 따로 두려고 NOT_ELIGIBLE 에서 나눔, 구현 기록).
export const COUPON_REDEEM_RESULT_CODES = [
  'COUPON_DISABLED',
  'COUPON_RATE_LIMITED',
  'COUPON_CODE_FORMAT',
  'COUPON_CODE_INVALID',
  'COUPON_CODE_USED',
  'COUPON_UNAVAILABLE',
  'COUPON_EXHAUSTED',
  'COUPON_ALREADY_REDEEMED',
  'COUPON_MEMBER_NOT_ELIGIBLE',
  'COUPON_MEMBER_WITHDRAWAL_PENDING',
  'COUPON_REQUEST_CONFLICT',
] as const
export type CouponRedeemResultCode = (typeof COUPON_REDEEM_RESULT_CODES)[number]

export const COUPON_CONTENT_KEYS = {
  member: [
    'cardTitle',
    'cardDescription',
    'inputLabel',
    'inputPlaceholder',
    'submitLabel',
    'success',
    'sourceLabel',
    'filterLabel',
    'revokedSourceLabel',
    'revokedBadge',
    'refundBlocked',
  ],
  ledger: ['grantDescription', 'revokeDescription'],
  admin: ['withdrawnCashRefundNotice', 'withdrawnCashRefundConfirm', 'withdrawnCashRefundOriginUnknown'],
  errors: COUPON_REDEEM_RESULT_CODES,
} as const

export type CouponContentGroup = keyof typeof COUPON_CONTENT_KEYS
export const COUPON_CONTENT_GROUPS = Object.keys(COUPON_CONTENT_KEYS) as CouponContentGroup[]

export type CouponContent = { revision: number } & {
  [G in CouponContentGroup]: Record<(typeof COUPON_CONTENT_KEYS)[G][number], string>
}

// 자리표시. 코드가 치환하고, 키마다 허용된 것만 받는다(없는 키는 자리표시를 쓰지 못함).
export type CouponContentPlaceholder = '{쿠폰이름}' | '{크레딧}' | '{만료일}' | '{분}'

// '묶음.키' → 허용 자리표시
export const COUPON_CONTENT_ALLOWED_PLACEHOLDERS: Readonly<Record<string, readonly CouponContentPlaceholder[]>> = {
  'member.success': ['{쿠폰이름}', '{크레딧}', '{만료일}'],
  'ledger.grantDescription': ['{크레딧}'],
  'ledger.revokeDescription': ['{크레딧}'],
  'errors.COUPON_RATE_LIMITED': ['{분}'],
}

// 한 문구의 글자 수 상한(앞뒤 공백 뺀 길이). 줄바꿈·제어 문자는 받지 않는다(한 줄 문구).
export const COUPON_CONTENT_MAX_LENGTH = 300

const CONTROL_CHARACTER = /[\u0000-\u001f\u007f]/
const PLACEHOLDER_TOKEN = /\{[^{}]*\}/g

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function sameKeys(actual: string[], expected: readonly string[]): boolean {
  return actual.length === expected.length && expected.every((key) => actual.includes(key))
}

// 값 검사. 틀린 곳을 '묶음.키: 이유' 로 모두 돌려준다(빈 배열 = 통과).
export function validateCouponContent(value: unknown): string[] {
  const problems: string[] = []
  if (!isPlainObject(value)) return ['값이 객체가 아님']
  if (!sameKeys(Object.keys(value), ['revision', ...COUPON_CONTENT_GROUPS])) problems.push('맨 위 키가 revision·member·ledger·admin·errors 와 다름')
  if (!Number.isInteger(value.revision) || (value.revision as number) < 1) problems.push('revision: 1 이상의 정수가 아님')

  for (const group of COUPON_CONTENT_GROUPS) {
    const texts = value[group]
    const expected: readonly string[] = COUPON_CONTENT_KEYS[group]
    if (!isPlainObject(texts)) {
      problems.push(`${group}: 객체가 아님`)
      continue
    }
    for (const key of Object.keys(texts)) {
      if (!expected.includes(key)) problems.push(`${group}.${key}: 없는 키`)
    }
    for (const key of expected) {
      const path = `${group}.${key}`
      const text = texts[key]
      if (typeof text !== 'string' || text.trim() === '') {
        problems.push(`${path}: 비어 있음`)
        continue
      }
      if (text.trim().length > COUPON_CONTENT_MAX_LENGTH) problems.push(`${path}: ${COUPON_CONTENT_MAX_LENGTH}자 넘음`)
      if (CONTROL_CHARACTER.test(text)) problems.push(`${path}: 줄바꿈·제어 문자`)
      const allowed = COUPON_CONTENT_ALLOWED_PLACEHOLDERS[path] ?? []
      for (const token of text.match(PLACEHOLDER_TOKEN) ?? []) {
        if (!(allowed as readonly string[]).includes(token)) problems.push(`${path}: 쓸 수 없는 자리표시 ${token}`)
      }
    }
  }
  return problems
}

// DB 값 → 문구. 하나라도 틀리면 null(부분만 쓰지 않는다 — 저장 함수가 같은 검사로 막으므로 정상이면 늘 통과).
export function parseCouponContent(value: unknown): CouponContent | null {
  if (validateCouponContent(value).length > 0) return null
  const raw = value as Record<string, Record<string, string>> & { revision: number }
  const content = { revision: raw.revision } as CouponContent
  for (const group of COUPON_CONTENT_GROUPS) {
    const texts: Record<string, string> = {}
    for (const key of COUPON_CONTENT_KEYS[group]) texts[key] = raw[group][key].trim()
    ;(content as Record<string, unknown>)[group] = texts
  }
  return content
}

// 자리표시 치환(같은 자리표시가 여러 번 있어도 모두).
export function fillCouponText(template: string, values: Partial<Record<CouponContentPlaceholder, string>>): string {
  let text = template
  for (const [token, replacement] of Object.entries(values)) {
    if (replacement !== undefined) text = text.split(token).join(replacement)
  }
  return text
}

// 내역 이름표에 쓰는 회원 문구만 고른다(credit-source-display·credit-transaction-display 의 인자 모양). 문구가 없으면 null.
export function pickCouponLedgerTexts(content: CouponContent | null) {
  if (!content) return null
  return {
    sourceLabel: content.member.sourceLabel,
    revokedSourceLabel: content.member.revokedSourceLabel,
    grantDescription: content.ledger.grantDescription,
    revokeDescription: content.ledger.revokeDescription,
  }
}
