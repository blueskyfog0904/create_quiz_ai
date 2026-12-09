import { NextResponse } from 'next/server'
import { z } from 'zod'
import { createClient } from '@/lib/supabase/server'
import { MARKET_PASS_REFUND_REQUEST_ERROR_CODES } from '@/lib/market-pass'
import { marketPassDb } from '@/lib/market-pass-server'

export const dynamic = 'force-dynamic'

// 32번 묶음 7-1: 회원 [환불 요청] — 접수만 한다(페이앱 취소·환불 확정은 대표 처리에서만). DB 함수 request_market_pass_refund 하나만 부른다.
// 회원 id 는 로그인 세션에서만 넣는다(본문의 userId 등 모르는 키는 버린다). 필수 약관 동의·정지는 보지 않는다(환불은 소비자 권리 — 판정은 DB).
// requestKey 는 화면이 확인 창을 열 때 만든 멱등키다(같은 창에서 두 번 눌러도 같은 요청).
// 응답: 성공 200, 판정 거짓 409 + code(문구 키 mypage.refundRequestErrors.<code>), 로그인 없음 401, 형식 오류 400. 그 밖의 실패는 code 없이 500(화면은 common.genericError).
const BodySchema = z.object({
  grantId: z.string().uuid(),
  requestKey: z.string().uuid(),
})

const isRefundRequestErrorCode = (code: unknown): code is (typeof MARKET_PASS_REFUND_REQUEST_ERROR_CODES)[number] =>
  typeof code === 'string' && (MARKET_PASS_REFUND_REQUEST_ERROR_CODES as readonly string[]).includes(code)

export async function POST(request: Request) {
  const supabase = await createClient()
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) {
    return NextResponse.json({ success: false }, { status: 401 })
  }

  const parsed = BodySchema.safeParse(await request.json().catch(() => null))
  if (!parsed.success) {
    return NextResponse.json({ success: false }, { status: 400 })
  }

  const { data, error } = await marketPassDb().rpc('request_market_pass_refund', {
    p_user_id: user.id,
    p_grant_id: parsed.data.grantId,
    p_request_key: parsed.data.requestKey,
  })
  if (error) {
    console.error('[market-pass-refund-request] 요청을 접수하지 못했습니다.', { errorCode: error.code ?? null })
    return NextResponse.json({ success: false }, { status: 500 })
  }

  const result = (data ?? {}) as { ok?: unknown; code?: unknown; request_id?: unknown; requested_at?: unknown; status?: unknown }
  if (result.ok === true) {
    return NextResponse.json({ success: true, requestId: result.request_id, requestedAt: result.requested_at, status: result.status })
  }
  if (isRefundRequestErrorCode(result.code)) {
    return NextResponse.json({ success: false, code: result.code }, { status: 409 })
  }
  console.error('[market-pass-refund-request] 알 수 없는 응답입니다.', { code: typeof result.code === 'string' ? result.code : null })
  return NextResponse.json({ success: false }, { status: 500 })
}
