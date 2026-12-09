import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { marketPassAdminCodeMessage } from '@/lib/market-pass-admin-actions'
import { callMarketPassAdminRpc, marketPassAdminFailure, marketPassAdminRejection } from '@/lib/market-pass-admin-actions-server'
import { notificationFailed, sendMemberNotification } from '@/lib/member-notifications-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ id: string }>
}

// 32번 7-2: 대표 [거절](reject_market_pass_refund_request — 대표만, requested 요청만). 콘솔 '취소 안 됨' 확인 필수.
// 다시 판정이 참(조건이 맞는 요청)이면 DB 가 PASS_REFUND_REJECT_ACK_REQUIRED 를 돌려주고, 화면이 법 위반 소지 경고를 확인받은 뒤에만
// eligibleAcknowledged=true 로 다시 부른다. 처음 거절(transitioned)일 때만 회원 알림 marketPassRefundRejected 를 1회 보낸다.
const RejectSchema = z.object({
  memberReason: z.string().trim().min(1, '회원에게 보일 거절 사유를 적어 주세요.').max(300),
  ownerNote: z.string().trim().max(500).optional(),
  providerNotCancelledConfirmed: z.boolean(),
  eligibleAcknowledged: z.boolean(),
}).strict()

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('owner')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { id } = await params
  const parsed = RejectSchema.safeParse(await request.json().catch(() => null))
  if (!parsed.success || !z.string().uuid().safeParse(id).success) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  let result: Record<string, unknown>
  try {
    result = await callMarketPassAdminRpc('reject_market_pass_refund_request', {
      p_actor: guard.access.userId,
      p_request_id: id,
      p_member_reason: parsed.data.memberReason,
      p_owner_note: parsed.data.ownerNote || null,
      p_provider_not_cancelled_confirmed: parsed.data.providerNotCancelledConfirmed,
      p_eligible_acknowledged: parsed.data.eligibleAcknowledged,
      p_request_meta: adminRequestMeta(request),
    })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 환불 요청 거절')
    return NextResponse.json(failure.body, { status: failure.status })
  }

  if (result.ok !== true && result.code === 'PASS_REFUND_REJECT_ACK_REQUIRED') {
    return NextResponse.json({
      error: marketPassAdminCodeMessage('PASS_REFUND_REJECT_ACK_REQUIRED'),
      code: 'PASS_REFUND_REJECT_ACK_REQUIRED',
      eligible: true,
      deadline: typeof result.deadline === 'string' ? result.deadline : null,
      downloadCount: typeof result.downloadCount === 'number' ? result.downloadCount : null,
    }, { status: 409 })
  }
  const rejection = marketPassAdminRejection(result)
  if (rejection) return NextResponse.json(rejection.body, { status: rejection.status })

  // 같은 요청을 다시 거절(replay)하면 알림을 다시 보내지 않는다. 알림의 사유는 DB 가 저장한(다듬은) 글 그대로.
  if (result.transitioned !== true) {
    return NextResponse.json({ success: true, replay: true, message: '이미 거절된 요청이에요.' })
  }
  const userId = typeof result.user_id === 'string' ? result.user_id : null
  const failed = userId
    ? notificationFailed(await sendMemberNotification({
      kind: 'marketPassRefundRejected',
      userId,
      values: {
        '{과목}': typeof result.subject_label === 'string' ? result.subject_label : '',
        '{사유}': typeof result.reason === 'string' ? result.reason : parsed.data.memberReason,
      },
    }))
    : true
  return NextResponse.json({
    success: true,
    message: '환불 요청을 거절했어요. 그 기간은 다시 이용 중이에요.',
    eligible: result.eligible === true,
    notificationFailed: failed,
  })
}
