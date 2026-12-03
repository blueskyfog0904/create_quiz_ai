import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { callCouponAdminRpc, couponAdminFailure } from '@/lib/coupon-admin-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ id: string }>
}

// 내가 가져간(아직 안 쓴) 번호 다시 보기(계획 5-5). 대표도 자기가 가져간 번호만(Q17), 담당으로 배정된 관리자도 남의 번호는 못 본다(3-7 4-1).
// 매번 작업 기록(coupon_codes_reveal)은 DB 함수가 남긴다. 원문이 나가므로 no-store.
const RevealSchema = z.object({
  distributionId: z.string().uuid().nullable().optional(),
})

const NO_STORE = { 'Cache-Control': 'no-store' }

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('coupons.distribute')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { id } = await params
  const body = await request.json().catch(() => null)
  const parsed = RevealSchema.safeParse(body ?? {})
  if (!parsed.success || !z.string().uuid().safeParse(id).success) {
    return NextResponse.json({ error: '입력 내용이 올바르지 않습니다.' }, { status: 400, headers: NO_STORE })
  }

  try {
    const result = await callCouponAdminRpc('reveal_taken_coupon_codes', {
      p_actor: guard.access.userId,
      p_coupon_id: id,
      p_distribution_id: parsed.data.distributionId ?? null,
      p_request_meta: adminRequestMeta(request),
    })
    const codes = Array.isArray(result.codes)
      ? result.codes.flatMap((item: unknown) => {
        const code = item as { id?: unknown; code?: unknown; distributionId?: unknown; distributedAt?: unknown } | null
        return typeof code?.id === 'string' && typeof code.code === 'string'
          ? [{ id: code.id, code: code.code, distributionId: typeof code.distributionId === 'string' ? code.distributionId : null, distributedAt: typeof code.distributedAt === 'string' ? code.distributedAt : null }]
          : []
      })
      : []
    return NextResponse.json({ success: true, codes }, { headers: NO_STORE })
  } catch (error) {
    const failure = couponAdminFailure(error, '번호 다시 보기')
    return NextResponse.json(failure.body, { status: failure.status, headers: NO_STORE })
  }
}
