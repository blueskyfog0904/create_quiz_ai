import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { COUPON_REASON_MAX } from '@/lib/coupon-admin'
import { callCouponAdminRpc, couponAdminFailure } from '@/lib/coupon-admin-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ id: string }>
}

// 1회용 번호 더 만들기(계획 5-2). 번호 원문은 돌려주지 않는다(가져가기로만). 상한은 DB 함수가 본다.
const GenerateSchema = z.object({
  count: z.number().int().min(1).max(5000),
  reason: z.string().trim().min(1, '사유를 적어 주세요.').max(COUPON_REASON_MAX),
  idempotencyKey: z.string().uuid(),
})

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('coupons.manage')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { id } = await params
  const body = await request.json().catch(() => null)
  const parsed = GenerateSchema.safeParse(body)
  if (!parsed.success || !z.string().uuid().safeParse(id).success) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  try {
    const result = await callCouponAdminRpc('generate_coupon_codes', {
      p_actor: guard.access.userId,
      p_coupon_id: id,
      p_count: parsed.data.count,
      p_reason: parsed.data.reason,
      p_operation_key: `coupon_codes:${parsed.data.idempotencyKey}`,
      p_request_meta: adminRequestMeta(request),
    })
    return NextResponse.json({ success: true, count: result.count, already: result.already === true })
  } catch (error) {
    const failure = couponAdminFailure(error, '번호 더 만들기')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
