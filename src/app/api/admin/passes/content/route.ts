import { NextResponse } from 'next/server'
import { z } from 'zod'
import { hasAdminPermission } from '@/lib/admin-permissions'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { adminRequestMeta } from '@/lib/admin-request-meta'
import { buildMarketPassContentValue } from '@/lib/market-pass-admin'
import { callMarketPassAdminRpc, marketPassAdminFailure, readMarketPassContentEmailGroup } from '@/lib/market-pass-admin-server'

export const dynamic = 'force-dynamic'

// 32번 11-4: 회원 문구(market_pass_content) 저장 — passes.manage. 값 전체를 바꾸는 함수라 편집 칸(MARKET_PASS_CONTENT_KEYS)으로
// 중첩 값을 다시 만들어 보낸다. 판 번호(expectedVersion)로 동시 저장을 막고(PASS_CONTENT_VERSION_CONFLICT), email.* 이 바뀌면 대표만
// (PASS_CONTENT_EMAIL_OWNER_ONLY)·개인정보 모양 검사·작업 기록·직원이면 대표 알림은 DB 함수 save_market_pass_content 가 한다(5-8).
// 대표가 아니면 email 묶음은 지금 저장된 값을 그대로 다시 넣는다(직원이 다른 칸을 고칠 때 email 이 바뀐 것으로 보이지 않게).
const BodySchema = z.object({
  expectedVersion: z.number().int().min(1),
  texts: z.record(z.string(), z.string()),
  lists: z.record(z.string(), z.array(z.string())),
})

export async function PUT(request: Request) {
  const guard = await requireAdminApiPermission('passes.manage')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const body = await request.json().catch(() => null)
  const parsed = BodySchema.safeParse(body)
  if (!parsed.success) {
    return NextResponse.json({ error: '문구 내용이 올바르지 않습니다.' }, { status: 400 })
  }
  const built = buildMarketPassContentValue({ texts: parsed.data.texts, lists: parsed.data.lists })
  if (!built.ok) {
    return NextResponse.json({ error: built.error }, { status: 400 })
  }
  const value = built.value

  try {
    if (!hasAdminPermission(guard.access, 'owner')) {
      const currentEmail = await readMarketPassContentEmailGroup()
      if (currentEmail === undefined) delete value.email
      else value.email = currentEmail
    }
    const result = await callMarketPassAdminRpc('save_market_pass_content', {
      p_actor: guard.access.userId,
      p_expected_version: parsed.data.expectedVersion,
      p_value: value,
      p_request_meta: adminRequestMeta(request),
    })
    return NextResponse.json({ success: true, version: result.version, already: result.already === true })
  } catch (error) {
    const failure = marketPassAdminFailure(error, '회원권 문구 저장')
    return NextResponse.json(failure.body, { status: failure.status })
  }
}
