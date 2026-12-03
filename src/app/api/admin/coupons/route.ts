import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { ADMIN_PERMISSION_LIMIT_MAX } from '@/lib/admin-permissions'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { COUPON_NAME_MAX, COUPON_REASON_MAX } from '@/lib/coupon-admin'
import { callCouponAdminRpc, couponAdminFailure } from '@/lib/coupon-admin-server'

export const dynamic = 'force-dynamic'

const datetime = z.string().datetime({ offset: true })

// 쿠폰 만들기(계획 5-1). 상한(1장·총량·유효일수·번호 수)·직원 하루 총량·'회원당 1번'을 끈 쿠폰은 대표만 — 모두 DB 함수가 다시 판정한다.
const CreateSchema = z.object({
  kind: z.enum(['shared', 'single_use']),
  name: z.string().trim().min(1, '쿠폰 이름을 적어 주세요.').max(COUPON_NAME_MAX, `쿠폰 이름은 ${COUPON_NAME_MAX}자 이내로 적어 주세요.`),
  credits: z.number().int().min(1).max(ADMIN_PERMISSION_LIMIT_MAX),
  // 공용: 최대 인원(N명) / 1회용: 번호 개수
  maxRedemptions: z.number().int().min(1).max(ADMIN_PERMISSION_LIMIT_MAX).nullable(),
  codeCount: z.number().int().min(1).max(ADMIN_PERMISSION_LIMIT_MAX).nullable(),
  // 비우면 설정의 기본 유효일수
  validityDays: z.number().int().min(1).max(300).nullable(),
  onePerMember: z.boolean(),
  redeemStartsAt: datetime.nullable(),
  redeemEndsAt: datetime.nullable(),
  reason: z.string().trim().min(1, '사유를 적어 주세요.').max(COUPON_REASON_MAX, `사유는 ${COUPON_REASON_MAX}자 이내로 적어 주세요.`),
  // 대화상자를 열 때 만든 키(재전송·더블클릭에도 한 번만 — 관리자 지급 대화상자와 같은 방식)
  idempotencyKey: z.string().uuid(),
}).superRefine((value, context) => {
  if (value.kind === 'shared' && (value.maxRedemptions === null || value.codeCount !== null || !value.onePerMember)) {
    context.addIssue({ code: 'custom', message: '공용 번호는 최대 인원을 정하고, 회원당 1번만 받을 수 있습니다.' })
  }
  if (value.kind === 'single_use' && (value.codeCount === null || value.maxRedemptions !== null)) {
    context.addIssue({ code: 'custom', message: '1회용 번호 묶음은 번호 개수를 정해 주세요.' })
  }
  if (value.redeemStartsAt && value.redeemEndsAt && Date.parse(value.redeemEndsAt) <= Date.parse(value.redeemStartsAt)) {
    context.addIssue({ code: 'custom', message: '사용 종료 시각은 시작 시각보다 뒤여야 합니다.' })
  }
})

export async function POST(request: Request) {
  const guard = await requireAdminApiPermission('coupons.manage')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const body = await request.json().catch(() => null)
  const parsed = CreateSchema.safeParse(body)
  if (!parsed.success) {
    return NextResponse.json({ error: parsed.error.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }
  const input = parsed.data

  try {
    const result = await callCouponAdminRpc('create_coupon', {
      p_actor: guard.access.userId,
      p_kind: input.kind,
      p_name: input.name,
      p_credits: input.credits,
      p_max_redemptions: input.kind === 'shared' ? input.maxRedemptions : null,
      p_code_count: input.kind === 'single_use' ? input.codeCount : null,
      p_validity_days: input.validityDays,
      p_one_per_member: input.onePerMember,
      p_redeem_starts_at: input.redeemStartsAt,
      p_redeem_ends_at: input.redeemEndsAt,
      p_reason: input.reason,
      p_operation_key: `coupon_create:${input.idempotencyKey}`,
      p_request_meta: adminRequestMeta(request),
    })
    return NextResponse.json({ success: true, couponId: result.coupon_id, already: result.already === true })
  } catch (error) {
    const failure = couponAdminFailure(error, '쿠폰 만들기')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
