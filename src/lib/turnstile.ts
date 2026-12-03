// 31번 묶음: Cloudflare Turnstile(Supabase Auth 내장 캡챠) 공통 규칙. 화면·서버 액션·route 가 함께 쓰므로 의존 없는 순수 함수만 둔다.
// 토큰 검증은 Supabase 가 비밀키로 한다 — 여기서는 토큰을 읽어 넘기고, 위젯 상태와 캡챠 실패 판정만 정한다(계획 docs/plan-bundle31-turnstile.md 3절).

// 위젯이 폼 안에 넣는 숨은 입력 이름(라이브러리 기본값). 화면 handler 는 state 토큰으로 이 값을 덮어쓴다(3-2).
export const TURNSTILE_RESPONSE_FIELD = 'cf-turnstile-response'
export const TURNSTILE_TOKEN_MAX_LENGTH = 2048
// 위젯이 아예 뜨지 않는 경우(스크립트 차단·장애)를 잡는 감시 시간. 이 안에 토큰도 상호작용 상자도 없으면 failed(fail-open).
export const TURNSTILE_WATCHDOG_MS = 15_000

export const TURNSTILE_MESSAGES = {
  checking: '보안 확인 중…',
  loadFailed: '보안 확인을 불러오지 못했습니다. 그대로 계속할 수 있지만, 막히면 새로 고침하거나 다른 브라우저로 시도해 주세요.',
  scriptBlocked: '보안 확인을 불러오지 못했습니다. 그대로 계속할 수 있지만, 막히면 페이지를 새로 고침하거나 광고 차단을 끄고 다시 시도해 주세요.',
  blockedEnvironment: '보안 확인을 불러올 수 없는 환경입니다. 광고 차단을 끄거나 다른 브라우저로 다시 시도해 주세요.',
  verifyFailed: '보안 확인에 실패했습니다. 잠시 뒤 다시 시도해 주세요.',
  retry: '다시 시도',
} as const

export type TurnstileStatus = 'pending' | 'ready' | 'failed'

export type TurnstileState = {
  status: TurnstileStatus
  token: string | null
  // 감시 타이머가 돌고 있는지(상호작용 상자가 떴거나 토큰·실패가 오면 멈춘다)
  watchdogActive: boolean
  // reset·만료 때 하나씩 늘린다 — 지난 회차의 타이머가 새 회차를 failed 로 만들지 않게
  attempt: number
  // 스크립트(api.js) 로드가 실패했는지. 라이브러리는 한 번 실패하면 다시 불러오지 않으므로 새로 고침 전에는 회복되지 않는다.
  scriptFailed: boolean
}

export type TurnstileEvent =
  | { type: 'success'; token: string }
  | { type: 'expire' }
  | { type: 'reset' }
  | { type: 'error' }
  | { type: 'unsupported' }
  | { type: 'script-error' }
  | { type: 'before-interactive' }
  | { type: 'watchdog-timeout'; attempt: number }

export const TURNSTILE_INITIAL_STATE: TurnstileState = { status: 'pending', token: null, watchdogActive: true, attempt: 0, scriptFailed: false }

// 상태 전환(검증 2회차 minor 1):
// - success 는 어느 상태에서든 ready(failed 뒤 자동 재시도로 토큰이 늦게 와도 회복)
// - reset·expire 는 pending 으로, 감시 타이머 다시 시작(스크립트 로드가 실패한 뒤에는 failed 그대로 — 매번 15초씩 버튼이 꺼지지 않게)
// - 위젯 오류·미지원·스크립트 로드 실패·감시 시간 초과는 failed(버튼을 켠다 — fail-open)
// - 상호작용 상자가 뜨면(before-interactive) 감시 타이머만 멈춘다(사람이 푸는 중에 failed 가 되지 않게)
export function turnstileReducer(state: TurnstileState, event: TurnstileEvent): TurnstileState {
  switch (event.type) {
    case 'success':
      return { ...state, status: 'ready', token: event.token, watchdogActive: false }
    case 'expire':
    case 'reset':
      if (state.scriptFailed) return { ...state, status: 'failed', token: null, watchdogActive: false, attempt: state.attempt + 1 }
      return { ...state, status: 'pending', token: null, watchdogActive: true, attempt: state.attempt + 1 }
    case 'script-error':
      return { ...state, status: 'failed', token: null, watchdogActive: false, scriptFailed: true }
    case 'error':
    case 'unsupported':
      return { ...state, status: 'failed', token: null, watchdogActive: false }
    case 'before-interactive':
      return { ...state, watchdogActive: false }
    case 'watchdog-timeout':
      if (!state.watchdogActive || event.attempt !== state.attempt || state.status !== 'pending') return state
      return { ...state, status: 'failed', token: null, watchdogActive: false }
    default:
      return state
  }
}

// 캡챠를 쓰는 화면(사이트 키가 있음)에서 확인 중에만 제출을 막는다. failed 면 막지 않는다(fail-open — 판정은 Supabase).
export function isTurnstileSubmitBlocked(enabled: boolean, status: TurnstileStatus): boolean {
  return enabled && status === 'pending'
}

// 폼·요청 본문에서 받은 토큰. 문자열이 아니거나 비었거나 너무 길면 넘기지 않는다(판정은 Supabase — 캡챠가 꺼져 있으면 토큰 없이도 통과).
export function readCaptchaToken(value: unknown): string | undefined {
  if (typeof value !== 'string') return undefined
  const token = value.trim()
  if (token === '' || token.length > TURNSTILE_TOKEN_MAX_LENGTH) return undefined
  return token
}

type AuthErrorLike = { code?: string | null; message?: string | null } | null | undefined

// Supabase Auth 의 캡챠 실패: 400 error_code captcha_failed('captcha protection: request disallowed …'),
// 검증 과정 자체가 실패하면 500 'captcha verification process failed'.
export function isCaptchaError(error: AuthErrorLike): boolean {
  if (!error) return false
  if (error.code === 'captcha_failed') return true
  return typeof error.message === 'string' && /captcha/i.test(error.message)
}

// 캡챠 실패를 받았을 때 보일 문구 — 위젯이 failed(차단 환경)면 기다려도 해결되지 않으므로 다른 안내.
export function captchaFailureMessage(status: TurnstileStatus | null | undefined): string {
  return status === 'failed' ? TURNSTILE_MESSAGES.blockedEnvironment : TURNSTILE_MESSAGES.verifyFailed
}
