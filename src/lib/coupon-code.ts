// 30번 묶음(쿠폰) 3-9: 쿠폰 번호 형식 규칙. 화면(클라이언트)에서도 쓰므로 의존성 없이 둔다.
// 정규화 규칙은 DB 의 번호 정규화 함수(계획 5-0 도우미)와 같아야 한다(같은 예시 표 tests/helpers/coupon-code-examples.mjs 로 둘 다 확인).
// 이 파일은 DB 적용 전에 배포되는 코드 1차라 새 DB 객체 이름을 적지 않는다(계약 시험).
//   ① 공백(스페이스·탭·줄바꿈·NBSP·전각 공백)과 하이픈 모양 글자(-, ‐ ‑ ‒ – —, −, －)를 지운다
//   ② ASCII 소문자 a~z 만 대문자로 바꾼다(그 밖의 글자는 그대로 두어 ③에서 걸린다)
//   ③ 헷갈리는 글자(0·O·1·I·L·U)를 뺀 30자로 된 정확히 12자인지 본다. 아니면 null(형식 오류)

export const COUPON_CODE_ALPHABET = '23456789ABCDEFGHJKMNPQRSTVWXYZ'
export const COUPON_CODE_LENGTH = 12
// 표시·끝자리 힌트 단위(XXXX-XXXX-XXXX)
const GROUP_SIZE = 4

const REMOVABLE_PATTERN = /[ \t\r\n 　\-‐‑‒–—−－]/g
const VALID_PATTERN = new RegExp(`^[${COUPON_CODE_ALPHABET}]{${COUPON_CODE_LENGTH}}$`)

function stripAndUpper(input: string): string {
  return input.replace(REMOVABLE_PATTERN, '').replace(/[a-z]/g, (letter) => letter.toUpperCase())
}

// 입력 → 저장 형식(12자, 하이픈 없음). 형식이 틀리면 null.
export function normalizeCouponCode(input: string): string | null {
  const value = stripAndUpper(input)
  return VALID_PATTERN.test(value) ? value : null
}

function groupByFour(value: string): string {
  return value.match(new RegExp(`.{1,${GROUP_SIZE}}`, 'g'))?.join('-') ?? ''
}

// 저장 형식 → 보여 주는 형식(XXXX-XXXX-XXXX). 형식이 틀린 값은 그대로 돌려준다.
export function formatCouponCode(code: string): string {
  const normalized = normalizeCouponCode(code)
  return normalized ? groupByFour(normalized) : code
}

// 회원 입력 칸 보정(입력하면서 XXXX-XXXX-XXXX 모양). 글자를 버리거나 자르지 않는다 — 최종 판정은 서버 정규화.
export function formatCouponCodeInput(input: string): string {
  return groupByFour(stripAndUpper(input))
}

// 번호 끝 4자리(사용 기록·번호 목록·작업 기록의 힌트). 형식이 틀리면 null.
export function couponCodeHint(code: string): string | null {
  const normalized = normalizeCouponCode(code)
  return normalized ? normalized.slice(-GROUP_SIZE) : null
}

// 가린 표시(끝 4자리만 보임): ••••-••••-WXYZ. 형식이 틀리면 전부 가린다.
export function maskCouponCode(code: string): string {
  const hint = couponCodeHint(code)
  const hidden = '•'.repeat(GROUP_SIZE)
  return [hidden, hidden, hint ?? hidden].join('-')
}
