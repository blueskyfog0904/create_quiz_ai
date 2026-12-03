'use client'

import { useCallback, useEffect, useReducer, useRef, useState, type Dispatch } from 'react'
import { Turnstile } from '@marsidev/react-turnstile'
import { cn } from '@/lib/utils'
import {
  TURNSTILE_INITIAL_STATE,
  TURNSTILE_MESSAGES,
  TURNSTILE_WATCHDOG_MS,
  captchaFailureMessage,
  isTurnstileSubmitBlocked,
  turnstileReducer,
  type TurnstileEvent,
  type TurnstileStatus,
} from '@/lib/turnstile'

// 31번: 공개 사이트 키. 빌드 때 브라우저 번들에 박히도록 반드시 이 리터럴로 읽는다(동적으로 읽으면 운영에서 위젯이 안 뜬다).
// 값이 없으면 위젯·제출 막기 모두 없음 — 캡챠를 쓰지 않던 때와 똑같이 동작한다.
// 앞뒤 공백·줄바꿈이 섞여 들어가도(환경 변수 입력 실수) 키가 깨지지 않게 다듬는다.
const TURNSTILE_SITE_KEY = (process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY ?? '').trim()

export type TurnstileGate = {
  enabled: boolean
  status: TurnstileStatus
  token: string | null
  // 확인 중(pending)에만 참. 위젯이 실패하면 거짓(fail-open — 판정은 Supabase).
  submitBlocked: boolean
  // 토큰은 한 번만 쓸 수 있다 — 제출(또는 확인 단추) 결과와 상관없이 처리 함수의 finally 에서 부른다.
  reset: () => void
  // 서버가 캡챠 실패를 돌려줬을 때 보일 문구(위젯이 failed 면 차단 환경 안내)
  failureMessage: (statusAtSubmit?: TurnstileStatus) => string
  attempt: number
  // 스크립트 로드 실패(새로 고침 전에는 회복되지 않음 — '다시 시도' 대신 새로 고침 안내)
  scriptFailed: boolean
  dispatch: Dispatch<TurnstileEvent>
}

// active: 위젯을 지금 화면에 그리는지. 비밀번호 변경처럼 단계를 연 뒤에만 그리는 화면은 그 단계가 열려 있을 때만 참으로 넘긴다
// (닫혀 있는 동안 감시 타이머가 돌아 failed 가 되지 않게, 열릴 때 새 회차로 시작).
export function useTurnstileGate(active = true): TurnstileGate {
  const enabled = TURNSTILE_SITE_KEY !== ''
  const [state, dispatch] = useReducer(turnstileReducer, TURNSTILE_INITIAL_STATE)

  // 감시 타이머: 위젯이 아예 뜨지 않으면(스크립트 차단·장애) failed 로 바꿔 버튼을 켠다.
  useEffect(() => {
    if (!enabled || !active || !state.watchdogActive) return
    const attempt = state.attempt
    const timer = setTimeout(() => dispatch({ type: 'watchdog-timeout', attempt }), TURNSTILE_WATCHDOG_MS)
    return () => clearTimeout(timer)
  }, [enabled, active, state.watchdogActive, state.attempt])

  // 닫혀 있다가 열리면 새 회차로(이전 토큰·상태를 버림)
  const wasActive = useRef(active)
  useEffect(() => {
    if (active && !wasActive.current) dispatch({ type: 'reset' })
    wasActive.current = active
  }, [active])

  const reset = useCallback(() => dispatch({ type: 'reset' }), [])
  const failureMessage = useCallback(
    (statusAtSubmit?: TurnstileStatus) => captchaFailureMessage(statusAtSubmit ?? state.status),
    [state.status]
  )

  return {
    enabled,
    status: state.status,
    token: enabled ? state.token : null,
    submitBlocked: isTurnstileSubmitBlocked(enabled && active, state.status),
    reset,
    failureMessage,
    attempt: state.attempt,
    scriptFailed: state.scriptFailed,
    dispatch,
  }
}

// 위젯과 상태 안내. reset·만료 때 attempt 가 바뀌면 위젯을 새로 그려 새 토큰을 받는다.
// 폼 안에 두면 숨은 입력(cf-turnstile-response)도 생기지만, 보내는 값은 handler 가 state 토큰으로 덮어쓴다.
export function TurnstileField({ gate, className }: { gate: TurnstileGate; className?: string }) {
  if (!gate.enabled) return null
  return <TurnstileWidget gate={gate} className={className} />
}

// Cloudflare 의 한 줄 모양(flexible)은 칸 폭에 꽉 차지만 최소 폭이 300px 이다.
// 칸이 그보다 좁은 화면(휴대폰 320px 의 카드 안 약 230~240px)에서만 작은 상자(compact)로 — 넘치지 않게.
const TURNSTILE_FLEXIBLE_MIN_WIDTH = 300
type TurnstileWidgetSize = 'flexible' | 'compact'

function TurnstileWidget({ gate, className }: { gate: TurnstileGate; className?: string }) {
  const { dispatch } = gate
  // 칸이 처음 그려질 때 한 번 폭을 재서 고른다(창 크기를 바꿀 때마다 다시 그리면 토큰을 새로 받아야 해서 한 번만).
  const [size, setSize] = useState<TurnstileWidgetSize | null>(null)
  const measureContainer = useCallback((element: HTMLDivElement | null) => {
    if (!element) return
    const width = element.clientWidth
    setSize((current) => current ?? (width >= TURNSTILE_FLEXIBLE_MIN_WIDTH ? 'flexible' : 'compact'))
  }, [])

  return (
    <div ref={measureContainer} className={cn('grid w-full gap-1.5', className)}>
      {size && <Turnstile
        key={gate.attempt}
        siteKey={TURNSTILE_SITE_KEY}
        className="w-full"
        options={{ appearance: 'interaction-only', size, language: 'ko' }}
        scriptOptions={{ onError: () => dispatch({ type: 'script-error' }) }}
        onSuccess={(token) => dispatch({ type: 'success', token })}
        onExpire={() => dispatch({ type: 'expire' })}
        onTimeout={() => dispatch({ type: 'expire' })}
        onError={() => dispatch({ type: 'error' })}
        onUnsupported={() => dispatch({ type: 'unsupported' })}
        onBeforeInteractive={() => dispatch({ type: 'before-interactive' })}
      />}
      {gate.status === 'pending' && (
        <p role="status" className="text-xs text-gray-500">{TURNSTILE_MESSAGES.checking}</p>
      )}
      {gate.status === 'failed' && (
        <div role="alert" className="flex flex-wrap items-center gap-x-2 gap-y-1 break-keep text-xs text-gray-600">
          <span>{gate.scriptFailed ? TURNSTILE_MESSAGES.scriptBlocked : TURNSTILE_MESSAGES.loadFailed}</span>
          {!gate.scriptFailed && (
            <button type="button" onClick={gate.reset} className="font-medium underline underline-offset-4">
              {TURNSTILE_MESSAGES.retry}
            </button>
          )}
        </div>
      )}
    </div>
  )
}
