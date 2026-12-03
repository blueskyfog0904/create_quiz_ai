import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { COUPON_REASON_MAX, couponAssigneeRpcArgs } from '@/lib/coupon-admin'
import { callCouponAdminRpc, couponAdminFailure, couponAssigneeSchema } from '@/lib/coupon-admin-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ id: string; distributionId: string }>
}

// 담당(배정) 바꾸기(계획 5-3-1 — 2026-12-03 대표 답 Q5). 그 배포의 실행자 본인(distribute)·manage·대표만 — 판정은 DB 함수가 한다.
// 사유는 선택(0~500자). 지금 판 번호를 함께 보내 동시에 바꾼 다른 관리자와 겹치면 REVISION_CONFLICT.
const AssigneeSchema = z.object({
  expectedRevision: z.number().int().min(0),
  assignee: couponAssigneeSchema,
  reason: z.string().trim().max(COUPON_REASON_MAX, `사유는 ${COUPON_REASON_MAX}자 이내로 적어 주세요.`).optional(),
})

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission(['coupons.distribute', 'coupons.manage'])
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { id, distributionId } = await params
  const body = await request.json().catch(() => null)
  const parsed = AssigneeSchema.safeParse(body)
  if (!parsed.success || !z.string().uuid().safeParse(id).success || !z.string().uuid().safeParse(distributionId).success) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  try {
    const result = await callCouponAdminRpc('set_coupon_distribution_assignee', {
      p_actor: guard.access.userId,
      p_distribution_id: distributionId,
      p_expected_revision: parsed.data.expectedRevision,
      ...couponAssigneeRpcArgs(parsed.data.assignee),
      p_reason: parsed.data.reason?.trim() ? parsed.data.reason.trim() : null,
      p_request_meta: adminRequestMeta(request),
    })
    return NextResponse.json({ success: true, already: result.already === true, revision: result.revision })
  } catch (error) {
    const failure = couponAdminFailure(error, '담당 바꾸기')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
