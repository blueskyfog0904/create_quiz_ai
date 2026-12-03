import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { callCouponAdminRpc, couponAdminFailure } from '@/lib/coupon-admin-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ id: string }>
}

const NO_STORE = { 'Cache-Control': 'no-store' }

// 회수 확인 대화상자의 미리보기(계획 5-10 preview_coupon_revoke — 잠그지 않는 읽기, 작업 기록 없음).
// 실제 회수량은 회수 함수가 잠근 뒤 다시 계산한다(그 사이 구매가 있으면 달라질 수 있어 화면에 '예상'이라고 적는다).
export async function GET(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('coupons.manage')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { id } = await params
  const redemptionId = new URL(request.url).searchParams.get('redemptionId')
  if (!z.string().uuid().safeParse(id).success || (redemptionId !== null && !z.string().uuid().safeParse(redemptionId).success)) {
    return NextResponse.json({ error: '입력 내용이 올바르지 않습니다.' }, { status: 400, headers: NO_STORE })
  }

  try {
    const result = await callCouponAdminRpc('preview_coupon_revoke', {
      p_actor: guard.access.userId,
      p_coupon_id: id,
      p_redemption_id: redemptionId,
    })
    const number = (key: string) => {
      const value = Number(result[key])
      return Number.isFinite(value) ? value : 0
    }
    return NextResponse.json({
      success: true,
      preview: {
        redemptions: number('redemptions'),
        credits: number('credits'),
        recoverable: number('recoverable'),
        recoverableReissued: number('recoverableReissued'),
        expired: number('expired'),
        unrecoverable: number('unrecoverable'),
        batchSize: number('batchSize'),
        rounds: number('rounds'),
      },
    }, { headers: NO_STORE })
  } catch (error) {
    const failure = couponAdminFailure(error, '회수 미리보기')
    return NextResponse.json(failure.body, { status: failure.status, headers: NO_STORE })
  }
}
