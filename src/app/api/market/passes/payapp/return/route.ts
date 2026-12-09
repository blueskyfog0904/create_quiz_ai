import { NextResponse } from 'next/server'

export const dynamic = 'force-dynamic'

// 32번 묶음(연간 회원권) 계획 6-3: 회원권 결제창에서 브라우저가 GET 또는 POST 로 돌아온다. 받은 값은 믿지 않고 결과 화면으로만 보낸다.
// 형식 검사는 기존 복귀 route(src/app/api/payments/payapp/return/route.ts)와 같고, 회원권 주문번호 접두사(PAYAPP_PASS_)만 받는다.
const ORDER_ID_PATTERN = /^PAYAPP_PASS_[0-9A-Z_]{1,70}$/

function redirectToResult(request: Request) {
  const orderId = new URL(request.url).searchParams.get('orderId') ?? ''
  const resultUrl = new URL('/passes/result', request.url)

  if (ORDER_ID_PATTERN.test(orderId)) {
    resultUrl.searchParams.set('orderId', orderId)
  }

  return NextResponse.redirect(resultUrl, 303)
}

export const GET = redirectToResult
export const POST = redirectToResult
