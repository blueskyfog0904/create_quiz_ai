import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { marketPassAdminFailure, marketPassRefundResponse } from '@/lib/market-pass-admin-actions-server'
import { processMarketPassRefund } from '@/lib/market-pass-refund-processor'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ id: string }>
}

// 32번 7-2: 대표 [재처리](재처리 대기 작업만 — retry_market_pass_refund). 취소 성공 기록이 있으면 페이앱에 다시 보내지 않고 확정만.
// 처리기가 페이앱 전취소 → 성공 기록 → 확정/실패 기록을 한다. 처음 완료면 회원에게 환불 완료 알림 1회.
export async function POST(_request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('owner')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { id } = await params
  if (!z.string().uuid().safeParse(id).success) {
    return NextResponse.json({ error: '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  try {
    const outcome = await processMarketPassRefund({ kind: 'retry', requestId: id, actorId: guard.access.userId })
    const response = await marketPassRefundResponse(outcome)
    return NextResponse.json(response.body, { status: response.status })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 환불 재처리')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
