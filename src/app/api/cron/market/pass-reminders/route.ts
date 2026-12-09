import { NextResponse } from 'next/server'
import { z } from 'zod'
import { sendMarketPassReminders } from '@/lib/market-pass-reminders-server'

export const dynamic = 'force-dynamic'
// 예약 실행 쪽 대기 시간은 55초다. 그 안에 끝내려고 보내기는 RUN_BUDGET_MS 까지만 하고 남은 줄은 다음 실행이 다시 잡는다.
export const maxDuration = 60
const RUN_BUDGET_MS = 40_000

// 32번 묶음 9-4: 회원권 만료 전 알림(pg_cron 'market-pass-expiry-reminder' 가 부른다 — 실행 시각은 예약 실행 마이그레이션 M5 의 데이터).
// 한 번에 고르는 수(limit)는 예약 실행이 보낸다(코드에 기본값을 두지 않는다). 며칠 전인지·알림 글·켜기·메일 켜기는 DB 값이다.
const ReminderRequestSchema = z.object({
  limit: z.number().int().min(1).max(500),
// 모르는 키는 거절한다.
}).strict()

// 28번 다운로드 기한 알림 route 와 같은 비밀값 확인(Bearer CRON_SECRET — vault payment_reconcile_cron_secret 과 같은 값)
function isAuthorized(request: Request) {
  const cronSecret = process.env.CRON_SECRET
  const authorization = request.headers.get('Authorization')

  return Boolean(cronSecret && authorization === `Bearer ${cronSecret}`)
}

export async function POST(request: Request) {
  if (!isAuthorized(request)) {
    return NextResponse.json({ success: false, error: { code: 'FORBIDDEN', message: '알림 작업 권한이 없습니다.' } }, { status: 403 })
  }

  try {
    const body = await request.json().catch(() => ({}))
    const parsed = ReminderRequestSchema.safeParse(body)

    if (!parsed.success) {
      return NextResponse.json({
        success: false,
        error: { code: 'INVALID_INPUT', message: parsed.error.issues[0]?.message || '입력이 올바르지 않습니다.' },
      }, { status: 400 })
    }

    const result = await sendMarketPassReminders({ limit: parsed.data.limit, deadlineAt: Date.now() + RUN_BUDGET_MS })
    return NextResponse.json({ success: true, data: result })
  } catch (error) {
    return NextResponse.json({
      success: false,
      error: {
        code: 'INTERNAL_SERVER_ERROR',
        message: error instanceof Error ? error.message : '회원권 만료 알림 보내기에 실패했습니다.',
      },
    }, { status: 500 })
  }
}
