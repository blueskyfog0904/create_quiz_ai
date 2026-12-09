import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { MARKET_PASS_EXTERNAL_METHODS } from '@/lib/market-pass-admin-actions'
import { callMarketPassAdminRpc, marketPassAdminFailure, marketPassAdminRejection } from '@/lib/market-pass-admin-actions-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ orderUuid: string }>
}

// 32번 5-2: 대표 [탈퇴 보류 닫기](close_withdrawn_member_market_pass_order — 대표만, 방법별 상태 가드는 DB). 같은 작업 키면 멱등.
const CloseSchema = z.object({
  externalMethod: z.enum(MARKET_PASS_EXTERNAL_METHODS),
  note: z.string().trim().min(1, '처리 메모를 적어 주세요.').max(1000),
  operationKey: z.string().uuid(),
}).strict()

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('owner')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { orderUuid } = await params
  const parsed = CloseSchema.safeParse(await request.json().catch(() => null))
  if (!parsed.success || !z.string().uuid().safeParse(orderUuid).success) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  let result: Record<string, unknown>
  try {
    result = await callMarketPassAdminRpc('close_withdrawn_member_market_pass_order', {
      p_actor: guard.access.userId,
      p_order_uuid: orderUuid,
      p_external_method: parsed.data.externalMethod,
      p_note: parsed.data.note,
      p_operation_key: parsed.data.operationKey,
    })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 탈퇴 보류 닫기')
    return NextResponse.json(failure.body, { status: failure.status })
  }

  const rejection = marketPassAdminRejection(result)
  if (rejection) return NextResponse.json(rejection.body, { status: rejection.status })
  return NextResponse.json({ success: true, replay: result.replay === true })
}
