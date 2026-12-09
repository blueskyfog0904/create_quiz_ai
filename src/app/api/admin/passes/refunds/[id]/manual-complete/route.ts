import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { MARKET_PASS_CONSOLE_RESULTS, MARKET_PASS_EXTERNAL_METHODS } from '@/lib/market-pass-admin-actions'
import {
  callMarketPassAdminRpc,
  marketPassAdminFailure,
  marketPassAdminRejection,
  notifyMarketPassRefundCompletedOnce,
} from '@/lib/market-pass-admin-actions-server'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ id: string }>
}

// 32번 7-2·7-3: 대표 [수동 완료](complete_manual_market_pass_refund — 대표만). 콘솔 결과 '취소됨/취소 안 됨' 필수,
// 방법·금액 규칙은 DB 가 본다(이중 환불 방지). 처음 완료(transitioned)면 회원에게 환불 완료 알림 1회.
const ManualCompleteSchema = z.object({
  externalMethod: z.enum(MARKET_PASS_EXTERNAL_METHODS),
  consoleResult: z.enum(MARKET_PASS_CONSOLE_RESULTS),
  amount: z.number().int().positive(),
  note: z.string().trim().min(1, '처리 메모를 적어 주세요.').max(1000),
}).strict()

export async function POST(request: Request, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('owner')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { id } = await params
  const parsed = ManualCompleteSchema.safeParse(await request.json().catch(() => null))
  if (!parsed.success || !z.string().uuid().safeParse(id).success) {
    return NextResponse.json({ error: parsed.error?.issues[0]?.message || '입력 내용이 올바르지 않습니다.' }, { status: 400 })
  }

  let result: Record<string, unknown>
  try {
    result = await callMarketPassAdminRpc('complete_manual_market_pass_refund', {
      p_actor: guard.access.userId,
      p_request_id: id,
      p_external_method: parsed.data.externalMethod,
      p_amount: parsed.data.amount,
      p_note: parsed.data.note,
      p_console_result: parsed.data.consoleResult,
    })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 환불 수동 완료')
    return NextResponse.json(failure.body, { status: failure.status })
  }

  const rejection = marketPassAdminRejection(result)
  if (rejection) return NextResponse.json(rejection.body, { status: rejection.status })

  if (result.transitioned !== true) {
    return NextResponse.json({ success: true, message: '이미 완료된 환불이에요.' })
  }
  const failed = await notifyMarketPassRefundCompletedOnce({
    userId: typeof result.user_id === 'string' ? result.user_id : null,
    subjectLabel: typeof result.subject_label === 'string' ? result.subject_label : null,
    amount: typeof result.amount === 'number' ? result.amount : null,
  })
  return NextResponse.json({ success: true, message: '수동 환불 완료를 기록했어요.', notificationFailed: failed })
}
