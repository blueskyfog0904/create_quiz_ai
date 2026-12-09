import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { callMarketPassAdminRpc, marketPassAdminFailure, marketPassAdminRejection } from '@/lib/market-pass-admin-actions-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ grantId: string }>
}

// 32번 5-6: 대표 [회수](admin_revoke_market_pass — 대표만, Q31). 돈은 돌려주지 않는다. 화면이 환불 대상 경고를 보였으면
// 그 확인 사실을 작업 기록(p_request_meta)에 남긴다.
const RevokeSchema = z.object({
  reason: z.string().trim().min(1, '회수 사유를 적어 주세요.').max(500),
  refundWarningAcknowledged: z.boolean(),
}).strict()

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('owner')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { grantId } = await params
  const parsed = RevokeSchema.safeParse(await request.json().catch(() => null))
  if (!parsed.success || !z.string().uuid().safeParse(grantId).success) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  let result: Record<string, unknown>
  try {
    result = await callMarketPassAdminRpc('admin_revoke_market_pass', {
      p_actor: guard.access.userId,
      p_grant_id: grantId,
      p_reason: parsed.data.reason,
      p_request_meta: { ...adminRequestMeta(request), refund_warning_acknowledged: parsed.data.refundWarningAcknowledged },
    })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 회수')
    return NextResponse.json(failure.body, { status: failure.status })
  }

  const rejection = marketPassAdminRejection(result)
  if (rejection) return NextResponse.json(rejection.body, { status: rejection.status })
  return NextResponse.json({ success: true })
}
