import { NextResponse } from 'next/server'
import { z } from 'zod'
import { createClient } from '@/lib/supabase/server'
import { MARKET_PASS_WITHDRAW_ERROR_CODES } from '@/lib/market-pass'
import { marketPassDb } from '@/lib/market-pass-server'

export const dynamic = 'force-dynamic'

// 32번 묶음 7-1(8판 Q36 a): 회원 [요청 취소] — 대표가 처리하기 전(requested)일 때만 거둔다. DB 함수 withdraw_market_pass_refund_request 하나만 부른다.
// 본문 없음. 회원 id 는 로그인 세션에서만 넣는다. 응답: 성공 200, 없음·남의 요청 404 + code, 처리 중·취소 표식 409 + code
// (문구 키 mypage.refundWithdrawErrors.<code>), 로그인 없음 401, requestId 형식 오류 400. 그 밖의 실패는 code 없이 500.
type RouteContext = {
  params: Promise<{ requestId: string }>
}

const RequestIdSchema = z.string().uuid()

const isWithdrawErrorCode = (code: unknown): code is (typeof MARKET_PASS_WITHDRAW_ERROR_CODES)[number] =>
  typeof code === 'string' && (MARKET_PASS_WITHDRAW_ERROR_CODES as readonly string[]).includes(code)

export async function POST(_request: Request, { params }: RouteContext) {
  const supabase = await createClient()
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) {
    return NextResponse.json({ success: false }, { status: 401 })
  }

  const { requestId } = await params
  const parsed = RequestIdSchema.safeParse(requestId)
  if (!parsed.success) {
    return NextResponse.json({ success: false }, { status: 400 })
  }

  const { data, error } = await marketPassDb().rpc('withdraw_market_pass_refund_request', {
    p_user_id: user.id,
    p_request_id: parsed.data,
  })
  if (error) {
    console.error('[market-pass-refund-withdraw] 요청을 취소하지 못했습니다.', { errorCode: error.code ?? null })
    return NextResponse.json({ success: false }, { status: 500 })
  }

  const result = (data ?? {}) as { ok?: unknown; code?: unknown; request_id?: unknown; status?: unknown; can_request_again?: unknown; deadline?: unknown }
  if (result.ok === true) {
    return NextResponse.json({
      success: true,
      requestId: result.request_id,
      status: result.status,
      canRequestAgain: result.can_request_again === true,
      deadline: typeof result.deadline === 'string' ? result.deadline : null,
    })
  }
  if (isWithdrawErrorCode(result.code)) {
    const status = result.code === 'PASS_REFUND_WITHDRAW_NOT_FOUND' ? 404 : 409
    return NextResponse.json({ success: false, code: result.code }, { status })
  }
  console.error('[market-pass-refund-withdraw] 알 수 없는 응답입니다.', { code: typeof result.code === 'string' ? result.code : null })
  return NextResponse.json({ success: false }, { status: 500 })
}
