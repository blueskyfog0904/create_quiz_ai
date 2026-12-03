import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { validateCouponContent } from '@/lib/coupon-content'
import { callCouponAdminRpc, couponAdminFailure } from '@/lib/coupon-admin-server'

export const dynamic = 'force-dynamic'

// 쿠폰 회원 화면 문구(coupon_content) 저장 — 편집 권한은 계획 그대로 coupons.manage(Q7 확정). 판 번호 대조·검사·작업 기록은 DB 함수(5-9).
// 문구는 대표가 클라이언트와 정해 이 화면에서 고친다(초안 — 7-4). 코드는 키 목록·검사 규칙만 둔다.
const ContentSchema = z.object({
  expectedRevision: z.number().int().min(1),
  value: z.record(z.string(), z.unknown()),
})

export async function PUT(request: Request) {
  const guard = await requireAdminApiPermission('coupons.manage')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const body = await request.json().catch(() => null)
  const parsed = ContentSchema.safeParse(body)
  if (!parsed.success) {
    return NextResponse.json({ error: '문구 내용이 올바르지 않습니다.' }, { status: 400 })
  }
  // 판 번호는 함수가 +1 해서 넣는다 — 보낸 값의 revision 은 지금 판 번호로 맞춰 같은 검사를 거친다.
  const value = { ...parsed.data.value, revision: parsed.data.expectedRevision }
  const problems = validateCouponContent(value)
  if (problems.length > 0) {
    return NextResponse.json({ error: `문구를 확인해 주세요: ${problems[0]}` }, { status: 400 })
  }

  try {
    const result = await callCouponAdminRpc('save_coupon_content', {
      p_actor: guard.access.userId,
      p_expected_revision: parsed.data.expectedRevision,
      p_value: value,
      p_request_meta: adminRequestMeta(request),
    })
    return NextResponse.json({ success: true, revision: result.revision })
  } catch (error) {
    const failure = couponAdminFailure(error, '쿠폰 문구 저장')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
