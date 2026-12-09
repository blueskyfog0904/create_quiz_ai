import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { MARKET_PASS_CONSOLE_RESULTS, MARKET_PASS_EXTERNAL_METHODS, MARKET_PASS_REVIEW_ACTIONS } from '@/lib/market-pass-admin-actions'
import { callMarketPassAdminRpc, marketPassAdminFailure, marketPassAdminRejection } from '@/lib/market-pass-admin-actions-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ orderUuid: string }>
}

// 32번 5-2·11-5: 주문 수동 확인(resolve_market_pass_order_review — passes.manage). 대표 전용 동작(통보 없는 결제 확인·
// 표식 없는 주문의 취소 처리·탈퇴 회원 주문)은 DB 가 거절하고, 직원이 하면 DB 가 같은 거래에서 대표에게 알린다.
// 통보 없는 주문의 결제 확인(mul_no 입력)은 'var1 대조' 확인란이 필수이고 작업 기록(p_request_meta)에 남긴다(Q37).
const ReviewSchema = z.object({
  action: z.enum(MARKET_PASS_REVIEW_ACTIONS),
  note: z.string().trim().min(1, '사유를 적어 주세요.').max(500),
  mulNo: z.string().trim().regex(/^[0-9]{1,40}$/, 'mul_no 는 숫자만 적어 주세요.').optional(),
  paidAt: z.string().datetime({ offset: true }).optional(),
  externalMethod: z.enum(MARKET_PASS_EXTERNAL_METHODS).optional(),
  consoleResult: z.enum(MARKET_PASS_CONSOLE_RESULTS).optional(),
  var1Confirmed: z.boolean().optional(),
}).strict()

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('passes.manage')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { orderUuid } = await params
  const parsed = ReviewSchema.safeParse(await request.json().catch(() => null))
  if (!parsed.success || !z.string().uuid().safeParse(orderUuid).success) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }
  const input = parsed.data
  if (input.action === 'paid_confirmed' && input.mulNo && input.var1Confirmed !== true) {
    return NextResponse.json({ error: '페이앱 콘솔에서 이 결제의 주문번호(var1)가 이 주문과 같은지 확인해 주세요.' }, { status: 400 })
  }

  let result: Record<string, unknown>
  try {
    result = await callMarketPassAdminRpc('resolve_market_pass_order_review', {
      p_actor: guard.access.userId,
      p_order_uuid: orderUuid,
      p_action: input.action,
      p_note: input.note,
      p_mul_no: input.mulNo ?? null,
      p_paid_at: input.paidAt ?? null,
      p_external_method: input.externalMethod ?? null,
      p_console_result: input.consoleResult ?? null,
      p_request_meta: { ...adminRequestMeta(request), var1_confirmed: input.var1Confirmed ?? null },
    })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 주문 수동 확인')
    return NextResponse.json(failure.body, { status: failure.status })
  }

  const rejection = marketPassAdminRejection(result)
  if (rejection) return NextResponse.json(rejection.body, { status: rejection.status })
  return NextResponse.json({ success: true, afterStatus: typeof result.after_status === 'string' ? result.after_status : null })
}
