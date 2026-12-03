import { NextResponse } from 'next/server'
import type { SupabaseClient } from '@supabase/supabase-js'
import { z } from 'zod'
import { createClient } from '@/lib/supabase/server'
import { createAdminClient } from '@/lib/supabase/bypass'
import { checkMemberConsentForApi, consentBlockResponse } from '@/lib/consent-guard-server'
import { COUPON_CONTENT_SETTING_KEY, parseCouponContent } from '@/lib/coupon-content'
import {
  COUPON_REDEEM_GENERAL_ERROR,
  describeCouponRedeemResult,
  parseCouponRedeemResult,
} from '@/lib/coupon-redeem'
import { formatKstDateTime } from '@/lib/kst-date-format'

export const dynamic = 'force-dynamic'

// 30번 묶음(쿠폰) 7-1: 회원 쿠폰 받기. 판정·지급·실패 횟수 제한은 모두 DB 받기 함수가 잠금 아래에서 한다.
// 업무상 실패(번호 없음·사용됨·한도 등)는 DB 가 결과 값으로 돌려준다 — 429 대신 200 + ok:false(화면 처리 단순).
// 정규화(공백·하이픈·대소문자)는 DB 가 최종으로 한다 — 여기서는 길이만 본다.
const RedeemBodySchema = z.object({
  code: z.string().min(1).max(40),
  requestKey: z.string().uuid(),
}).strict()

function failure(status: number, message: string, code: string | null = null) {
  return NextResponse.json({ ok: false, code, message, credits: null, expiresAt: null, newBalance: null }, { status })
}

export async function POST(request: Request) {
  const supabase = await createClient()
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) {
    return failure(401, '로그인이 필요합니다.', 'UNAUTHORIZED')
  }

  // 필수 약관 동의·관리자 ID·이용 정지(쓰기) 확인 — 인증 직후, 받기 전. 막히면 다른 회원 돈 route 와 같은 응답 모양.
  const consentBlock = await checkMemberConsentForApi(supabase as unknown as SupabaseClient, user)
  if (consentBlock) {
    return consentBlockResponse(consentBlock, 'plain')
  }

  const parsed = RedeemBodySchema.safeParse(await request.json().catch(() => null))
  if (!parsed.success) {
    return failure(400, COUPON_REDEEM_GENERAL_ERROR, 'INVALID_INPUT')
  }

  // 1) DB 결과를 먼저 확정한다(회원 id 는 세션 값 — 요청 값으로 받지 않는다). 요청 메타는 DB 가 저장하지 않으므로 넘기지 않는다.
  const { data, error } = await (createAdminClient() as unknown as SupabaseClient).rpc('redeem_coupon', {
    p_user_id: user.id,
    p_code: parsed.data.code,
    p_request_key: parsed.data.requestKey,
    p_request_meta: null,
  })
  // 내부 오류(잠금 시간 초과 — 회수 회차가 쿠폰 행을 잡은 동안 등, 5회차 minor)는 일반 안내. 같은 요청 키로 다시 누르면
  // 이미 받은 수령은 그대로 돌려받는다(두 번 지급되지 않음).
  if (error) {
    console.error('[coupon redeem] 받기 실패', { code: error.code })
    return failure(500, COUPON_REDEEM_GENERAL_ERROR, 'INTERNAL_ERROR')
  }
  const result = parseCouponRedeemResult(data)
  if (!result) {
    console.error('[coupon redeem] 받기 결과 모양이 다름')
    return failure(500, COUPON_REDEEM_GENERAL_ERROR, 'INTERNAL_ERROR')
  }

  // 2) 문구는 나중에 붙인다. 못 읽어도 성공이면 ok + 숫자(화면이 숫자로 보인다), 실패면 일반 안내.
  const content = await supabase.from('system_settings').select('value').eq('key', COUPON_CONTENT_SETTING_KEY).maybeSingle()
    .then(({ data: setting, error: settingError }) => {
      if (settingError) {
        console.error('[coupon redeem] 쿠폰 문구 조회 실패', { code: settingError.code })
        return null
      }
      return parseCouponContent(setting?.value ?? null)
    }, (settingError: unknown) => {
      console.error('[coupon redeem] 쿠폰 문구 조회 실패', settingError)
      return null
    })
  const response = describeCouponRedeemResult(result, content, formatKstDateTime)
  return NextResponse.json({
    ...response,
    message: response.message ?? (response.ok ? null : COUPON_REDEEM_GENERAL_ERROR),
  })
}
