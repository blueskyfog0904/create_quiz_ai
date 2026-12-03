import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { COUPON_NOTE_MAX, couponAssigneeRpcArgs } from '@/lib/coupon-admin'
import { callCouponAdminRpc, couponAdminFailure, couponAssigneeSchema } from '@/lib/coupon-admin-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ id: string }>
}

// 1회용 번호 가져가기(배포, 계획 5-3·3-7). 가져간 계정은 로그인 계정으로 자동 기록(고칠 수 없음), 담당(배정)은 선택(2026-12-03 대표 답 Q5).
// 번호 원문은 이 응답에서만 나간다(no-store). 같은 키로 다시 보내면 원문 없이 already·distributionId 만 — 화면이 '다시 보기'로 이어 부른다.
const TakeSchema = z.object({
  count: z.number().int().min(1).max(5000),
  note: z.string().trim().min(1, '받는 사람·용도 메모를 적어 주세요.').max(COUPON_NOTE_MAX, `메모는 ${COUPON_NOTE_MAX}자 이내로 적어 주세요.`)
    .regex(/^[^\u0000-\u001f\u007f]*$/, '메모에 줄바꿈을 넣을 수 없습니다.'),
  assignee: couponAssigneeSchema,
  idempotencyKey: z.string().uuid(),
})

const NO_STORE = { 'Cache-Control': 'no-store' }

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('coupons.distribute')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { id } = await params
  const body = await request.json().catch(() => null)
  const parsed = TakeSchema.safeParse(body)
  if (!parsed.success || !z.string().uuid().safeParse(id).success) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400, headers: NO_STORE })
  }

  try {
    const result = await callCouponAdminRpc('take_coupon_codes', {
      p_actor: guard.access.userId,
      p_coupon_id: id,
      p_count: parsed.data.count,
      p_note: parsed.data.note,
      ...couponAssigneeRpcArgs(parsed.data.assignee),
      p_operation_key: `coupon_take:${parsed.data.idempotencyKey}`,
      p_request_meta: adminRequestMeta(request),
    })
    const codes = Array.isArray(result.codes)
      ? result.codes.flatMap((item: unknown) => {
        const code = item as { id?: unknown; code?: unknown } | null
        return typeof code?.id === 'string' && typeof code.code === 'string' ? [{ id: code.id, code: code.code }] : []
      })
      : []
    return NextResponse.json(
      { success: true, already: result.already === true, distributionId: result.distribution_id, count: result.count, codes },
      { headers: NO_STORE }
    )
  } catch (error) {
    const failure = couponAdminFailure(error, '번호 가져가기')
    return NextResponse.json(failure.body, { status: failure.status, headers: NO_STORE })
  }
}
