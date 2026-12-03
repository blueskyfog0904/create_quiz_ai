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

// 일시 중지·재개·종료(계획 5-7). 대표가 마지막으로 멈춘 쿠폰은 대표만 재개(Q19 — DB 함수가 판정). 설정 값을 읽지 않는 유출 대응 도구다.
const StatusSchema = z.object({
  action: z.enum(['pause', 'resume', 'end']),
  reason: z.string().trim().min(1, '사유를 적어 주세요.').max(COUPON_REASON_MAX),
})

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('coupons.manage')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { id } = await params
  const body = await request.json().catch(() => null)
  const parsed = StatusSchema.safeParse(body)
  if (!parsed.success || !z.string().uuid().safeParse(id).success) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  try {
    const result = await callCouponAdminRpc('set_coupon_status', {
      p_actor: guard.access.userId,
      p_coupon_id: id,
      p_action: parsed.data.action,
      p_reason: parsed.data.reason,
      p_request_meta: adminRequestMeta(request),
    })
    return NextResponse.json({ success: true, status: result.status, already: result.already === true })
  } catch (error) {
    const failure = couponAdminFailure(error, '쿠폰 상태 바꾸기')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
