import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { callMarketPassAdminRpc, marketPassAdminFailure, marketPassAdminRejection } from '@/lib/market-pass-admin-actions-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ orderUuid: string }>
}

// 32번 5-6: 대표 [취소 요청 확인](confirm_market_pass_cancel_request — 대표만). 콘솔 확인 메모 필수. 돈·기간·주문 상태는 바꾸지 않는다.
const ConfirmSchema = z.object({
  note: z.string().trim().min(1, '콘솔에서 확인한 내용을 적어 주세요.').max(500),
}).strict()

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('owner')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { orderUuid } = await params
  const parsed = ConfirmSchema.safeParse(await request.json().catch(() => null))
  if (!parsed.success || !z.string().uuid().safeParse(orderUuid).success) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  let result: Record<string, unknown>
  try {
    result = await callMarketPassAdminRpc('confirm_market_pass_cancel_request', {
      p_actor: guard.access.userId,
      p_order_uuid: orderUuid,
      p_note: parsed.data.note,
      p_request_meta: adminRequestMeta(request),
    })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 취소 요청 확인')
    return NextResponse.json(failure.body, { status: failure.status })
  }

  const rejection = marketPassAdminRejection(result)
  if (rejection) return NextResponse.json(rejection.body, { status: rejection.status })
  return NextResponse.json({ success: true })
}
