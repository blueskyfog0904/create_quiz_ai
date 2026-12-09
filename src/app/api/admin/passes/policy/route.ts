import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { MARKET_PASS_ADMIN_REASON_MAX } from '@/lib/market-pass-admin'
import { callMarketPassAdminRpc, marketPassAdminFailure } from '@/lib/market-pass-admin-server'

export const dynamic = 'force-dynamic'

// 32번 11-3: 회원권 설정(market_pass_policy) 저장 — passes.manage. 대표만 바꾸는 값(회원 공개 켜기·이메일 켜기·가격 상한)은
// DB 함수 save_market_pass_policy 가 PASS_POLICY_OWNER_ONLY 로 거절하고, 가격 상한을 올릴 때는 한도 확인(confirmProviderLimit)이 필요하다.
// 환불 일수·결제수단은 이 route 로 받지 않는다(환불 일수는 약관 개정과 함께 스크립트로). 범위 검사·판 번호·작업 기록·대표 알림은 DB 함수가 한다.
const BodySchema = z.object({
  expectedVersion: z.number().int().min(1),
  value: z.object({
    dailyDownloadLimit: z.number().int(),
    reminderDaysBefore: z.array(z.number().int()),
    emailEnabled: z.boolean(),
    openToMembers: z.boolean(),
    maxPriceWon: z.number().int(),
  }).partial().strict().refine((value) => Object.keys(value).length > 0, '바꿀 값이 없습니다.'),
  reason: z.string().trim().min(1, '변경 사유를 적어 주세요.').max(MARKET_PASS_ADMIN_REASON_MAX),
  confirmProviderLimit: z.boolean().optional(),
})

export async function PUT(request: Request) {
  const guard = await requireAdminApiPermission('passes.manage')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const body = await request.json().catch(() => null)
  const parsed = BodySchema.safeParse(body)
  if (!parsed.success) {
    return NextResponse.json({ error: parsed.error.issues[0]?.message || '설정 값이 올바르지 않습니다.' }, { status: 400 })
  }

  try {
    const result = await callMarketPassAdminRpc('save_market_pass_policy', {
      p_actor: guard.access.userId,
      p_expected_version: parsed.data.expectedVersion,
      p_values: parsed.data.value,
      p_reason: parsed.data.reason,
      p_request_meta: adminRequestMeta(request),
      p_confirm_provider_limit: parsed.data.confirmProviderLimit === true,
    })
    return NextResponse.json({ success: true, version: result.version, already: result.already === true })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 설정 저장')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
