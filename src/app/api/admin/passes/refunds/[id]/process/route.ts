import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { marketPassAdminFailure, marketPassRefundResponse } from '@/lib/market-pass-admin-actions-server'
import { processMarketPassRefund } from '@/lib/market-pass-refund-processor'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ id: string }>
}

// 32번 7-2: 대표 [회원권 환불](회원 요청 처리). 대표만 — DB(admin_refund_market_pass)가 행위자를 다시 본다.
// 판정·작업 잡기 → 페이앱 전취소 → 성공 기록 → 확정/실패 기록은 처리기가 한다. 처음 완료면 회원에게 환불 완료 알림 1회.
const ProcessSchema = z.object({
  note: z.string().trim().max(500).optional(),
}).strict()

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('owner')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { id } = await params
  const parsed = ProcessSchema.safeParse(await request.json().catch(() => null))
  if (!parsed.success || !z.string().uuid().safeParse(id).success) {
    return NextResponse.json({ error: '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  try {
    const outcome = await processMarketPassRefund({
      kind: 'process',
      requestId: id,
      actorId: guard.access.userId,
      note: parsed.data.note || null,
      requestMeta: adminRequestMeta(request),
    })
    const response = await marketPassRefundResponse(outcome)
    return NextResponse.json(response.body, { status: response.status })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 환불')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
