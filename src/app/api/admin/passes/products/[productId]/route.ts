import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { MARKET_PASS_ADMIN_REASON_MAX } from '@/lib/market-pass-admin'
import { callMarketPassAdminRpc, marketPassAdminFailure } from '@/lib/market-pass-admin-server'

export const dynamic = 'force-dynamic'

// 32번 11-2: 회원권 상품(과목 행) 고치기 — passes.manage. 가격 ≤ 가격 상한·기간 범위·판매 켜기(대상 자료 1개 이상)·판 번호 대조·
// 작업 기록(market_pass_product_update)·직원이 바꾸면 대표 알림은 모두 DB 함수 save_market_pass_product 가 한다(5-8).
// 과목 코드(workspaceSubject)는 바꿀 수 없어 받지 않는다.
const ParamsSchema = z.object({ productId: z.string().uuid() })
const BodySchema = z.object({
  expectedRevision: z.number().int().min(1),
  values: z.object({
    subjectLabel: z.string(),
    displayName: z.string(),
    price: z.number().int(),
    durationDays: z.number().int(),
    salesEnabled: z.boolean(),
    sortOrder: z.number().int(),
  }).partial().strict(),
  reason: z.string().trim().min(1, '변경 사유를 적어 주세요.').max(MARKET_PASS_ADMIN_REASON_MAX),
})

export async function PUT(request: Request, { params }: { params: Promise<{ productId: string }> }) {
  const guard = await requireAdminApiPermission('passes.manage')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const parsedParams = ParamsSchema.safeParse(await params)
  if (!parsedParams.success) {
    return NextResponse.json({ error: '상품을 찾지 못했습니다.' }, { status: 404 })
  }
  const body = await request.json().catch(() => null)
  const parsed = BodySchema.safeParse(body)
  if (!parsed.success) {
    return NextResponse.json({ error: parsed.error.issues[0]?.message || '상품 값이 올바르지 않습니다.' }, { status: 400 })
  }

  try {
    const result = await callMarketPassAdminRpc('save_market_pass_product', {
      p_actor: guard.access.userId,
      p_product_id: parsedParams.data.productId,
      p_expected_revision: parsed.data.expectedRevision,
      p_values: parsed.data.values,
      p_reason: parsed.data.reason,
      p_request_meta: adminRequestMeta(request),
    })
    return NextResponse.json({ success: true, productId: result.productId, revision: result.revision, already: result.already === true })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 상품 저장')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
