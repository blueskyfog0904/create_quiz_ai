import { NextRequest, NextResponse } from 'next/server'
import { AdminAccountError, grantAdminOwner } from '@/lib/admin-accounts-server'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'

export const dynamic = 'force-dynamic'

// 일반 관리자를 대표로 지정한다. 대표 관리자만 할 수 있다(2026-12-05 대표 요청).
// 작업 기록은 DB 함수가 같은 트랜잭션으로 남긴다.
export async function POST(
  _request: NextRequest,
  { params }: { params: Promise<{ userId: string }> }
) {
  const guard = await requireAdminApiPermission('owner')
  if ('error' in guard) {
    return NextResponse.json({ error: guard.error }, { status: guard.status })
  }

  const { userId } = await params

  try {
    await grantAdminOwner({ actorId: guard.access.userId, userId })
    return NextResponse.json({ success: true })
  } catch (error) {
    if (error instanceof AdminAccountError) {
      return NextResponse.json({ error: error.message }, { status: error.status })
    }
    return NextResponse.json({ error: '대표로 지정하지 못했습니다. 잠시 후 다시 시도해 주세요.' }, { status: 500 })
  }
}
