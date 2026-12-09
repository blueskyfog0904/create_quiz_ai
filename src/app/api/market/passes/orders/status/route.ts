import { NextResponse } from 'next/server'
import { publicPayAppStatus } from '@/lib/payapp-order-status'
import { createClient } from '@/lib/supabase/server'
import { marketPassDb } from '@/lib/market-pass-server'

export const dynamic = 'force-dynamic'

// 32번 묶음(연간 회원권) 계획 6-3: 결과 화면(/passes/result)이 폴링하는 본인 주문 상태. 공개 상태 5개는 충전과 같은 이름이다.
// DB 함수가 없는 읽기라 서비스 키로 표를 직접 SELECT 한다(설계 D4 — 쓰기 없음). 회원 문구는 싣지 않는다(화면이 result.* 문구로 그림).

const responseHeaders = {
  'Cache-Control': 'no-store',
}

// DB 주문번호 CHECK(market_pass_orders.order_id)와 같은 형식
const ORDER_ID_PATTERN = /^PAYAPP_PASS_[0-9A-Z_]{1,70}$/

function invalidResponse(status: number) {
  return NextResponse.json({ status: 'invalid' }, { status, headers: responseHeaders })
}

export async function GET(request: Request) {
  const supabase = await createClient()
  const {
    data: { user },
  } = await supabase.auth.getUser()

  if (!user) {
    return invalidResponse(401)
  }

  const orderId = new URL(request.url).searchParams.get('orderId') ?? ''
  if (!ORDER_ID_PATTERN.test(orderId)) {
    return invalidResponse(404)
  }

  const db = marketPassDb()
  const { data: orderData, error } = await db
    .from('market_pass_orders')
    .select('order_id, status, workspace_subject, product_id, grant_id')
    .eq('order_id', orderId)
    .eq('user_id', user.id)
    .maybeSingle()
  const order = orderData as { order_id: string; status: string; workspace_subject: string; product_id: string; grant_id: string | null } | null

  if (error || !order) {
    return invalidResponse(404)
  }

  const publicStatus = publicPayAppStatus(order.status)

  const { data: productData } = await db
    .from('market_pass_products')
    .select('subject_label')
    .eq('id', order.product_id)
    .maybeSingle()
  const subjectLabel = (productData as { subject_label?: string } | null)?.subject_label ?? null

  // 완료면 이 결제로 생긴 기간의 끝(이어 붙였으면 이어진 끝 — 새 기간은 살아 있는 기간의 가장 늦은 끝부터 시작한다).
  let endsAt: string | null = null
  if (publicStatus === 'completed' && order.grant_id) {
    const { data: grantData } = await db
      .from('market_pass_grants')
      .select('ends_at')
      .eq('id', order.grant_id)
      .eq('user_id', user.id)
      .maybeSingle()
    endsAt = (grantData as { ends_at?: string } | null)?.ends_at ?? null
  }

  return NextResponse.json(
    {
      status: publicStatus,
      orderId: order.order_id,
      workspaceSubject: order.workspace_subject,
      subjectLabel,
      endsAt,
    },
    { headers: responseHeaders }
  )
}
