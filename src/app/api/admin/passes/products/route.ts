import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { MARKET_PASS_ADMIN_REASON_MAX } from '@/lib/market-pass-admin'
import { callMarketPassAdminRpc, marketPassAdminFailure } from '@/lib/market-pass-admin-server'

export const dynamic = 'force-dynamic'

// 32번 11-2: 새 과목 행 추가 — passes.manage. save_market_pass_product 는 p_product_id 가 NULL 이면 새 행을 만든다(M2 14-1).
// 과목 코드 형식·중복(PASS_PRODUCT_SUBJECT_EXISTS)·가격 상한·판매 켜기(대상 자료 1개 이상)·작업 기록·직원이면 대표 알림은 DB 함수가 한다.
// 새 과목 자료를 팔려면 사이트 과목 확장이 먼저다(계획 3-1) — 화면이 안내한다.
const BodySchema = z.object({
  values: z.object({
    workspaceSubject: z.string().trim(),
    subjectLabel: z.string(),
    displayName: z.string(),
    price: z.number().int(),
    durationDays: z.number().int(),
    salesEnabled: z.boolean().optional(),
    sortOrder: z.number().int().optional(),
  }).strict(),
  reason: z.string().trim().min(1, '사유를 적어 주세요.').max(MARKET_PASS_ADMIN_REASON_MAX),
})

export async function POST(request: Request) {
  const guard = await requireAdminApiPermission('passes.manage')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const body = await request.json().catch(() => null)
  const parsed = BodySchema.safeParse(body)
  if (!parsed.success) {
    return NextResponse.json({ error: parsed.error.issues[0]?.message || '상품 값이 올바르지 않습니다.' }, { status: 400 })
  }

  try {
    const result = await callMarketPassAdminRpc('save_market_pass_product', {
      p_actor: guard.access.userId,
      p_product_id: null,
      p_expected_revision: null,
      p_values: parsed.data.values,
      p_reason: parsed.data.reason,
      p_request_meta: adminRequestMeta(request),
    })
    return NextResponse.json({ success: true, productId: result.productId, revision: result.revision })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 과목 행 추가')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
