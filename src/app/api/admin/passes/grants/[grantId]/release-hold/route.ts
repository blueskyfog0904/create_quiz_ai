import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { callMarketPassAdminRpc, marketPassAdminFailure, marketPassAdminRejection } from '@/lib/market-pass-admin-actions-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ grantId: string }>
}

// 32번 5-6: 대표 [격리 해제](release_market_pass_hold — 대표만). 관리자 결제 확인 주문에 온 승인취소가 이 결제 것이 아님을 콘솔로
// 확인했을 때만(허용하는 경우는 DB 가 판정). 확인 내용은 사유로 남긴다.
const ReleaseSchema = z.object({
  reason: z.string().trim().min(1, '콘솔에서 확인한 내용을 적어 주세요.').max(500),
}).strict()

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('owner')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { grantId } = await params
  const parsed = ReleaseSchema.safeParse(await request.json().catch(() => null))
  if (!parsed.success || !z.string().uuid().safeParse(grantId).success) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  let result: Record<string, unknown>
  try {
    result = await callMarketPassAdminRpc('release_market_pass_hold', {
      p_actor: guard.access.userId,
      p_grant_id: grantId,
      p_reason: parsed.data.reason,
      p_request_meta: adminRequestMeta(request),
    })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 격리 해제')
    return NextResponse.json(failure.body, { status: failure.status })
  }

  const rejection = marketPassAdminRejection(result)
  if (rejection) return NextResponse.json(rejection.body, { status: rejection.status })
  return NextResponse.json({ success: true, grantStatus: typeof result.grant_status === 'string' ? result.grant_status : null })
}
