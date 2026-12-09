import { NextResponse } from 'next/server'
import { z } from 'zod'
import { reconcilePendingPayments } from '@/lib/payment-reconciliation-server'
import { reconcileMarketPassOrders } from '@/lib/market-pass-reconciliation-server'

export const dynamic = 'force-dynamic'
// 대사 리스(240초)보다 길게 둔다. 함수 제한으로 강제 종료된 run은 abandoned로 세어져 3회 연속이면 페이앱 판매가 꺼진다.
export const maxDuration = 300

const reconcileSchema = z.object({
  limit: z.number().int().min(1).max(50).optional().default(20),
}).strict()

function isAuthorized(request: Request) {
  const cronSecret = process.env.CRON_SECRET
  return Boolean(
    cronSecret &&
      request.headers.get('Authorization') === `Bearer ${cronSecret}`
  )
}

export async function POST(request: Request) {
  const startedAt = Date.now()
  if (!isAuthorized(request)) {
    return NextResponse.json({ error: 'Forbidden' }, { status: 403 })
  }

  const parsed = reconcileSchema.safeParse(
    await request.json().catch(() => ({}))
  )
  if (!parsed.success) {
    return NextResponse.json(
      { error: '재처리 요청이 올바르지 않습니다.' },
      { status: 400 }
    )
  }

  // 32번: 충전 대사가 실패한 회차에도 회원권 단계(미처리 취소 표식·부여 재시도·만료·환불 재처리 대기)가 돌게 finally 에서 부른다.
  // 회원권 단계는 예외를 던지지 않고 실패를 경보로만 남긴다 — 충전 예외는 그대로 다시 던져져 응답은 지금처럼 500 이 된다.
  // 응답 JSON 에는 회원권 결과를 넣지 않는다(계획 6-8).
  // 회원권 단계의 시간 예산 = 함수 제한(maxDuration)에서 여기까지(충전 단계 포함) 쓴 시간을 뺀 것. 다 쓰면 남은 건은 다음 회차로.
  let run: Awaited<ReturnType<typeof reconcilePendingPayments>>
  try {
    run = await reconcilePendingPayments(parsed.data.limit)
  } finally {
    await reconcileMarketPassOrders(parsed.data.limit, maxDuration * 1000 - (Date.now() - startedAt))
  }
  return NextResponse.json({
    success: true,
    acquired: run.acquired,
    runId: run.runId,
    backlog: run.backlog,
    processed: run.results.length,
    results: run.results,
  })
}
