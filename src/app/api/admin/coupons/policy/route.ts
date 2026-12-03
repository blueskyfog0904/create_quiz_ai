import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { COUPON_POLICY_NUMBER_KEYS, COUPON_REASON_MAX, validateCouponPolicyInput } from '@/lib/coupon-admin'
import { callCouponAdminRpc, couponAdminFailure } from '@/lib/coupon-admin-server'

export const dynamic = 'force-dynamic'

const positiveInteger = z.number().int().min(1).max(2147483647)

// 쿠폰 상한·회원 입력 스위치(coupon_policy) 저장 — 2026-12-03 대표 답 Q7: 대표, 또는 대표가 coupons.limits.manage 를 준 관리자
// (가드는 기존 credits.limits.manage route 와 같은 꼴 — 대표는 늘 통과, DB 함수 set_coupon_policy 가 다시 판정).
// 판 번호 대조·사유 필수·작업 기록(전/후)·직원이 바꾸면 같은 거래에서 대표 알림(admin_events) — 모두 DB 함수가 한다(5-9).
const PolicySchema = z.object({
  expectedVersion: z.number().int().min(1),
  value: z.object({
    redeemEnabled: z.boolean(),
    ...Object.fromEntries(COUPON_POLICY_NUMBER_KEYS.map((key) => [key, positiveInteger])),
  }).strict(),
  reason: z.string().trim().min(1, '변경 사유를 적어 주세요.').max(COUPON_REASON_MAX),
})

export async function PUT(request: Request) {
  const guard = await requireAdminApiPermission('coupons.limits.manage')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const body = await request.json().catch(() => null)
  const parsed = PolicySchema.safeParse(body)
  if (!parsed.success) {
    return NextResponse.json({ error: parsed.error.issues[0]?.message || '설정 값이 올바르지 않습니다.' }, { status: 400 })
  }
  const value = parsed.data.value as Record<(typeof COUPON_POLICY_NUMBER_KEYS)[number], number> & { redeemEnabled: boolean }
  const problems = validateCouponPolicyInput(value)
  if (problems.length > 0) {
    return NextResponse.json({ error: problems[0] }, { status: 400 })
  }

  try {
    const result = await callCouponAdminRpc('set_coupon_policy', {
      p_actor: guard.access.userId,
      p_expected_version: parsed.data.expectedVersion,
      p_value: value,
      p_reason: parsed.data.reason,
      p_request_meta: adminRequestMeta(request),
    })
    return NextResponse.json({ success: true, version: result.version, already: result.already === true })
  } catch (error) {
    const failure = couponAdminFailure(error, '쿠폰 상한 설정 저장')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
