// 30번 묶음(쿠폰) 7-1·7-3: 회원 쿠폰 받기의 규칙 — 회원 입력 스위치 판정, DB 받기 결과 해석, 안내 문구 고르기.
// 문구는 DB(coupon_content)에만 있다. 화면·route 가 같이 쓰므로 의존성 없이 둔다(문구 규칙 모듈만).
// route 는 DB 결과를 먼저 확정하고 문구는 나중에 붙인다 — 문구를 못 읽어도 성공이면 ok 와 숫자를 돌려준다(7-1).
import { COUPON_REDEEM_RESULT_CODES, fillCouponText, type CouponContent, type CouponRedeemResultCode } from '@/lib/coupon-content'

// 쿠폰 상한·회원 입력 스위치 설정 키(system_settings). 로그인 회원 누구나 읽는 설정이라 비밀값은 없다(4-4).
export const COUPON_POLICY_SETTING_KEY = 'coupon_policy'

// 받기 요청이 실패했는데 DB 문구를 쓸 수 없을 때(로그인·입력 형식·잠금 시간 초과 같은 내부 오류·문구 못 읽음)의 일반 안내.
// 다른 회원 route 의 일반 오류 안내와 같은 공통 문장이다(쿠폰 고유 문구는 모두 DB coupon_content).
export const COUPON_REDEEM_GENERAL_ERROR = '쿠폰을 등록하지 못했습니다. 잠시 후 다시 시도해 주세요.'

// 회원 입력 스위치(coupon_policy.redeemEnabled). 정확히 true 일 때만 켬 — 키가 없거나(DB 적용 전) 값이 이상하면 끔(카드를 그리지 않음).
export function isCouponRedeemEnabled(policy: unknown): boolean {
  return typeof policy === 'object' && policy !== null && !Array.isArray(policy)
    && (policy as Record<string, unknown>).redeemEnabled === true
}

export type CouponRedeemRpcResult =
  | {
    ok: true
    // 같은 요청 키 재전송(이미 처리된 수령). revoked 면 그 사이 회수됨.
    already: boolean
    revoked: boolean
    couponName: string
    credits: number | null
    expiresAt: string | null
    newBalance: number | null
  }
  | {
    ok: false
    // 모르는 코드면 null(일반 오류 안내)
    code: CouponRedeemResultCode | null
    retryAfterMinutes: number | null
  }

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function numberOrNull(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) ? value : null
}

// DB 받기 함수(jsonb) 결과 → 화면용. ok 가 참/거짓이 아니면 null(일반 오류 — 지급 여부를 알 수 없으므로 '다시 시도'를 안내하면
// 같은 요청 키 재전송이 이미 받은 수령을 그대로 돌려준다).
export function parseCouponRedeemResult(raw: unknown): CouponRedeemRpcResult | null {
  if (!isRecord(raw)) return null
  if (raw.ok === true) {
    return {
      ok: true,
      already: raw.already === true,
      revoked: raw.revoked === true,
      couponName: typeof raw.couponName === 'string' ? raw.couponName : '',
      credits: numberOrNull(raw.credits),
      expiresAt: typeof raw.expiresAt === 'string' ? raw.expiresAt : null,
      newBalance: numberOrNull(raw.newBalance),
    }
  }
  if (raw.ok === false) {
    const code = (COUPON_REDEEM_RESULT_CODES as readonly unknown[]).includes(raw.code) ? raw.code as CouponRedeemResultCode : null
    return { ok: false, code, retryAfterMinutes: numberOrNull(raw.retryAfterMinutes) }
  }
  return null
}

export interface CouponRedeemResponse {
  ok: boolean
  code: CouponRedeemResultCode | null
  // DB 문구로 만든 안내. 문구를 못 읽었으면 null — 성공은 화면이 숫자로, 실패는 route 가 일반 오류 안내로 채운다.
  message: string | null
  credits: number | null
  expiresAt: string | null
  newBalance: number | null
}

// 결과 + 문구 → 응답. 같은 요청 재전송인데 그 사이 회수됐으면 성공 문구 대신 '이미 받은 쿠폰이에요'(5-6 3 — 회수 전 숫자를 성공처럼 보이지 않게).
export function describeCouponRedeemResult(
  result: CouponRedeemRpcResult,
  content: CouponContent | null,
  formatExpiresAt: (value: string) => string,
): CouponRedeemResponse {
  if (result.ok && result.revoked) {
    return {
      ok: false,
      code: 'COUPON_ALREADY_REDEEMED',
      message: content?.errors.COUPON_ALREADY_REDEEMED ?? null,
      credits: null,
      expiresAt: null,
      newBalance: result.newBalance,
    }
  }
  if (result.ok) {
    return {
      ok: true,
      code: null,
      message: content ? fillCouponText(content.member.success, {
        '{쿠폰이름}': result.couponName,
        '{크레딧}': result.credits === null ? '' : result.credits.toLocaleString('ko-KR'),
        '{만료일}': result.expiresAt ? formatExpiresAt(result.expiresAt) : '',
      }) : null,
      credits: result.credits,
      expiresAt: result.expiresAt,
      newBalance: result.newBalance,
    }
  }
  const template = result.code && content ? content.errors[result.code] : null
  return {
    ok: false,
    code: result.code,
    message: template ? fillCouponText(template, { '{분}': String(result.retryAfterMinutes ?? 1) }) : null,
    credits: null,
    expiresAt: null,
    newBalance: null,
  }
}
