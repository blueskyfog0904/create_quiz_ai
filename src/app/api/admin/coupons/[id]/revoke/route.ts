import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { COUPON_REASON_MAX } from '@/lib/coupon-admin'
import { callCouponAdminRpc, couponAdminFailure } from '@/lib/coupon-admin-server'
import { reportCreditBalanceAfterMutation } from '@/lib/credits'
import { notificationFailed, sendMemberNotification } from '@/lib/member-notifications-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ id: string }>
}

// 지급분 회수(계획 5-8): 쿠폰 전체(중지 상태에서만 — DB 가 판정) 또는 지급 1건. 남은 쿠폰 크레딧과 자료 환불 재지급분까지 회수한다.
// 한 번에 coupon_policy.revokeBatchSize 건씩 — 남으면 partial·remaining 을 돌려주고 화면이 같은 버튼을 다시 누르게 한다(멱등 키는 회차마다 새로).
// 커밋 뒤: 회원별 회수량으로 creditRevoked 알림(Q6, {사유} 는 관리자가 적은 글 그대로 — 화면 안내)과 잔액 점검. 둘 다 실패해도 회수는 유지.
const RevokeSchema = z.object({
  redemptionId: z.string().uuid().nullable(),
  reason: z.string().trim().min(1, '회수 사유를 적어 주세요.').max(COUPON_REASON_MAX),
  idempotencyKey: z.string().uuid(),
})

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('coupons.manage')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { id } = await params
  const body = await request.json().catch(() => null)
  const parsed = RevokeSchema.safeParse(body)
  if (!parsed.success || !z.string().uuid().safeParse(id).success) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  let result: Record<string, unknown>
  try {
    result = await callCouponAdminRpc('revoke_coupon_credits', {
      p_actor: guard.access.userId,
      p_coupon_id: id,
      p_redemption_id: parsed.data.redemptionId,
      p_reason: parsed.data.reason,
      p_operation_key: `coupon_revoke:${parsed.data.idempotencyKey}`,
      p_request_meta: adminRequestMeta(request),
    })
  } catch (error) {
    const failure = couponAdminFailure(error, '쿠폰 회수')
    return NextResponse.json(failure.body, { status: failure.status })
  }

  const affected = (Array.isArray(result.affected) ? result.affected : []).flatMap((item: unknown) => {
    const row = item as { userId?: unknown; revoked?: unknown } | null
    const revoked = Number(row?.revoked)
    return typeof row?.userId === 'string' && Number.isFinite(revoked) && revoked > 0 ? [{ userId: row.userId, revoked }] : []
  })
  const already = result.already === true

  // 같은 키의 재요청(already)이면 알림·점검을 다시 하지 않는다(첫 요청이 이미 했다).
  let failedNotifications = 0
  if (!already) {
    for (const member of affected) {
      if (notificationFailed(await sendMemberNotification({
        kind: 'creditRevoked',
        userId: member.userId,
        values: { '{수량}': member.revoked, '{사유}': parsed.data.reason },
      }))) failedNotifications += 1
      await reportCreditBalanceAfterMutation(member.userId, 'Coupon revoke')
    }
  }

  return NextResponse.json({
    success: true,
    already,
    revoked: Number(result.revoked ?? 0),
    unrecoverable: Number(result.unrecoverable ?? 0),
    expired: Number(result.expired ?? 0),
    redemptions: Number(result.redemptions ?? 0),
    partial: result.partial === true,
    remaining: Number(result.remaining ?? 0),
    members: affected.length,
    notificationFailed: failedNotifications,
  })
}
