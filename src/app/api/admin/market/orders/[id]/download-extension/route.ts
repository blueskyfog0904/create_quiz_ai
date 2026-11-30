import { NextRequest, NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { createAdminClient } from '@/lib/supabase/bypass'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ id: string }>
}

// 28번 6-3: 관리자 [기한 다시 열기]. 주문의 다운로드 기한(download_expires_at)만 고른 날의 24:00(한국 시간)으로 늦춘다.
// 권한은 refunds.market(예외 환불과 같은 권한). 본인 주문·직원 한도·낙관적 잠금·기한 없는 주문 거절은 DB 함수
// admin_extend_market_download 가 잠금 아래에서 판정하고(최종 판정) 작업 기록(market_download_extend)도 같은 거래에서 남긴다.
const BodySchema = z.object({
  // 화면이 본 지금 기한(낙관적 잠금 — 그사이 바뀌었으면 DB 가 거절한다)
  expectedExpiresAt: z.string().datetime({ offset: true }),
  // 받을 수 있는 마지막 날(한국 날짜)
  newLastDay: z.string().regex(/^\d{4}-\d{2}-\d{2}$/, '날짜를 골라 주세요.'),
  reason: z.string().trim().min(5, '사유를 5자 이상 적어 주세요.').max(1000),
  supportTicketId: z.string().uuid().nullable(),
}).strict()

// DB 함수가 jsonb code 로 거절했을 때의 안내(모르는 code 는 일반 안내). code 이름은 마이그레이션 20261228100000 의 함수 본문과 같다.
const RULE_MESSAGES: Record<string, string> = {
  FORBIDDEN: '마켓 환불 권한이 없습니다.',
  SELF_TARGET: '본인 계정의 주문은 처리할 수 없습니다.',
  NOT_FOUND: '주문을 찾을 수 없습니다.',
  NOT_ELIGIBLE: '구매 완료 상태인 주문만 기한을 다시 열 수 있습니다.',
  NO_DOWNLOAD_PERIOD: '다운로드 기한이 없는 주문입니다(기간 제한 없이 받을 수 있습니다).',
  EXPIRES_CHANGED: '그사이 이 주문의 기한이 바뀌었습니다. 새로고침한 뒤 다시 확인해 주세요.',
  NEW_DAY_INVALID: '새 기한은 지금 기한과 오늘보다 뒤여야 합니다.',
  LIMIT_EXCEEDED: '이 계정이 한 번에 늘릴 수 있는 기간을 넘습니다. 더 늦춰야 하면 대표에게 요청해 주세요.',
  TICKET_INVALID: '이 회원의 1:1 문의를 연결해 주세요.',
  INPUT_INVALID: '입력이 올바르지 않습니다(사유는 5자 이상).',
}

export async function POST(request: NextRequest, { params }: RouteContext) {
  const guard = await requireAdminApiPermission('refunds.market')
  if ('error' in guard) return NextResponse.json({ success: false, error: guard.error }, { status: guard.status })
  const { id } = await params
  const parsed = BodySchema.safeParse(await request.json().catch(() => null))
  if (!parsed.success || !z.string().uuid().safeParse(id).success) {
    return NextResponse.json({ success: false, error: parsed.success ? '주문을 찾을 수 없습니다.' : parsed.error.issues[0]?.message ?? '요청이 올바르지 않습니다.' }, { status: 400 })
  }
  const body = parsed.data
  // 생성된 타입은 함수 인자를 모두 값 있는 것으로 적지만, 문의 id 는 비워 보낼 수 있다(SQL 함수가 NULL 을 받는다).
  const { data, error } = await createAdminClient().rpc('admin_extend_market_download', {
    p_admin_id: guard.access.userId,
    p_order_id: id,
    p_expected_expires_at: body.expectedExpiresAt,
    p_new_last_day: body.newLastDay,
    p_reason: body.reason,
    p_support_ticket_id: body.supportTicketId as string,
  })
  if (error) {
    console.error('[admin-market-download-extension] 기한 다시 열기에 실패했습니다.', { code: error.code, message: error.message })
    return NextResponse.json({ success: false, error: '기한을 다시 열지 못했습니다. 잠시 후 다시 시도해 주세요.' }, { status: 500 })
  }
  const result = data && typeof data === 'object' && !Array.isArray(data) ? data as Record<string, unknown> : {}
  if (result.ok !== true) {
    const code = typeof result.code === 'string' ? result.code : 'UNKNOWN'
    // details: EXPIRES_CHANGED·NEW_DAY_INVALID 는 { expires_at }(지금 기한), LIMIT_EXCEEDED 는 { max_last_day }(이 계정이 고를 수 있는 가장 늦은 날)
    return NextResponse.json({
      success: false,
      error: RULE_MESSAGES[code] ?? '기한을 다시 열지 못했습니다.',
      code,
      details: result.details ?? null,
    }, { status: code === 'FORBIDDEN' || code === 'SELF_TARGET' ? 403 : code === 'NOT_FOUND' ? 404 : code === 'INPUT_INVALID' ? 400 : 409 })
  }
  return NextResponse.json({
    success: true,
    data: {
      orderId: id,
      // 늦추기 전·뒤 기한과, 이미 처음 받은 주문인지(받지 않은 주문이면 회원이 처음 받을 때 '받은 날 + 받은 뒤 일수'로 다시 찍힌다)
      expiresBefore: typeof result.expires_before === 'string' ? result.expires_before : null,
      downloadExpiresAt: typeof result.expires_after === 'string' ? result.expires_after : null,
      started: result.started === true,
    },
    message: '다운로드 기한을 다시 열었습니다.',
  })
}
