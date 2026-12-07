'use server'

import { revalidatePath } from 'next/cache'

import { createClient } from '@/lib/supabase/server'
import { ACCOUNT_BLOCKED_LOGIN_ERROR, AUTH_USER_BANNED_CODE, MEMBER_SUSPENSION_FALLBACK_TEXTS } from '@/lib/member-suspension'
import { getMemberSuspensionPolicyCached } from '@/lib/member-suspension-policy-server'
import { TURNSTILE_MESSAGES, TURNSTILE_RESPONSE_FIELD, isCaptchaError, readCaptchaToken } from '@/lib/turnstile'

// 2026-12-07 대표 결정: 이메일 일반가입(signup)은 없앴다(무작위 가입 방지). 이메일 로그인·비밀번호 찾기는 그대로 둔다. 가입은 카카오만.

// 31번: 캡챠 실패 응답(계정 판정보다 캡챠를 먼저 보므로 계정이 있는지와 무관하다). 화면은 captchaFailed 를 보고 위젯 상태에 맞는 문구로 바꾼다.
const CAPTCHA_FAILED_RESULT = { success: false as const, captchaFailed: true as const, error: TURNSTILE_MESSAGES.verifyFailed }

// 12번 5-3: 로그인 차단 안내 문구(정책 texts.loginBlocked, 읽지 못하면 코드 대체 문구). 로그인 화면이 카카오 콜백(?error=account_blocked) 때도 부른다.
export async function getAccountBlockedNotice() {
  const policy = await getMemberSuspensionPolicyCached()
  return policy?.texts.loginBlocked ?? MEMBER_SUSPENSION_FALLBACK_TEXTS.loginBlocked
}

export async function login(formData: FormData) {
  console.log('--------------------------------------------------')
  console.log('[Login Action] Started')

  const supabase = await createClient()

  const email = formData.get('email') as string
  const password = formData.get('password') as string
  // 31번: 캡챠 토큰(없으면 넘기지 않는다 — Supabase 캡챠가 꺼져 있으면 그대로 통과)
  const captchaToken = readCaptchaToken(formData.get(TURNSTILE_RESPONSE_FIELD))

  // 이메일 등 개인정보는 로그에 남기지 않는다
  console.log('[Login Action] Attempting login')

  const { data, error } = await supabase.auth.signInWithPassword({
    email,
    password,
    ...(captchaToken ? { options: { captchaToken } } : {}),
  })

  if (error) {
    console.error('[Login Action] Supabase Error:', error.message)

    if (isCaptchaError(error)) {
      return CAPTCHA_FAILED_RESULT
    }

    // 12번: 로그인 차단(인증 서버 오류 코드 user_banned). 영어 원문을 비교하거나 보이지 않는다.
    if (error.code === AUTH_USER_BANNED_CODE) {
      return { success: false, code: ACCOUNT_BLOCKED_LOGIN_ERROR, error: await getAccountBlockedNotice() }
    }

    // Check if the error is due to unconfirmed email
    if (error.message === 'Email not confirmed') {
      return {
        success: false,
        error: '이메일 인증이 완료되지 않았습니다. 이메일을 확인하여 인증 링크를 클릭해주세요.',
        needConfirmation: true
      }
    }

    return { success: false, error: error.message }
  }

  if (data.session) {
    console.log('[Login Action] Success - Session created, User ID:', data.user?.id)
    revalidatePath('/', 'layout')
    return { success: true }
  } else {
    console.warn('[Login Action] No session returned')
    return { success: false, error: '세션을 생성할 수 없습니다.' }
  }
}
