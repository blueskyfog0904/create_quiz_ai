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

// 배포 취소 = 그 번호 폐기(계획 5-4). 내 번호는 distribute·manage, 남의 번호는 manage·대표만 — 판정은 DB 함수가 한다(4-5 표).
const CancelSchema = z.object({
  codeIds: z.array(z.string().uuid()).min(1).max(5000),
  reason: z.string().trim().min(1, '사유를 적어 주세요.').max(COUPON_REASON_MAX),
})

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission(['coupons.distribute', 'coupons.manage'])
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { id } = await params
  const body = await request.json().catch(() => null)
  const parsed = CancelSchema.safeParse(body)
  if (!parsed.success || !z.string().uuid().safeParse(id).success || new Set(parsed.data.codeIds).size !== parsed.data.codeIds.length) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  try {
    const result = await callCouponAdminRpc('cancel_coupon_code_distribution', {
      p_actor: guard.access.userId,
      p_code_ids: parsed.data.codeIds,
      p_reason: parsed.data.reason,
      p_request_meta: adminRequestMeta(request),
    })
    return NextResponse.json({ success: true, voided: result.voided, skipped: result.skipped, already: result.already === true })
  } catch (error) {
    const failure = couponAdminFailure(error, '배포 취소')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
