import { NextRequest, NextResponse } from 'next/server'
import { requireAdminApiPermission } from '@/lib/admin-permissions-server'
import { listMarketRefundRemainingDownloadWarnings, listMarketRefundRequestsForAdmin } from '@/lib/market-refunds'
import { DEFAULT_WORKSPACE_SUBJECT, type WorkspaceSubject } from '@/lib/workspace-subject'
import { markWithdrawnRows } from '@/lib/withdrawn-member-redaction-server'

export const dynamic = 'force-dynamic'

// 마켓 환불 승인·거부 권한(refunds.market)을 공용 가드로 확인한다.
async function requireAdmin() {
  const guard = await requireAdminApiPermission('refunds.market')
  if ('error' in guard) return { error: guard.error, status: guard.status } as const
  return { user: { id: guard.access.userId } } as const
}

function normalizeWorkspaceSubject(value?: string | null): WorkspaceSubject {
  return value === 'korean' ? 'korean' : DEFAULT_WORKSPACE_SUBJECT
}

export async function GET(request: NextRequest) {
  const adminCheck = await requireAdmin()
  if ('error' in adminCheck) {
    return NextResponse.json({ success: false, error: adminCheck.error }, { status: adminCheck.status })
  }

  const status = request.nextUrl.searchParams.get('status') || 'pending'
  const workspaceSubject = normalizeWorkspaceSubject(request.nextUrl.searchParams.get('subject'))
  const requests = await listMarketRefundRequestsForAdmin({ workspaceSubject, status })
  // 10번: 서버 키로 읽으므로 탈퇴 회원의 환불 사유·메모는 코드가 가린다.
  const visible = await markWithdrawnRows(requests, (row) => row.user_id, (row) => ({ ...row, reason: null, admin_note: null }))

  // 28번 15절 1: 대기 중인 일부 환불(부분·대상 지정 예외)을 승인하면 남는 자료 가운데 다른 주문의 권한에 기대게 되는 것이 있고
  // 그 주문의 다운로드 기한이 이미 끝났거나 먼저 끝나면 경고를 붙인다(읽기 조회뿐 — 승인을 막지 않는다). 읽지 못하면 null.
  const withWarnings = await Promise.all(visible.map(async (row) => {
    const targets = row.refund_subproduct_ids ?? []
    if (row.status !== 'pending' || !row.order_id || targets.length === 0) return { ...row, remainingDownloadWarnings: [] }
    try {
      return { ...row, remainingDownloadWarnings: await listMarketRefundRemainingDownloadWarnings({ orderId: row.order_id, refundSubproductIds: targets }) }
    } catch (error) {
      console.error('[admin-market-refunds] 남는 자료의 다운로드 기한을 읽지 못했습니다.', { message: error instanceof Error ? error.message : String(error) })
      return { ...row, remainingDownloadWarnings: null }
    }
  }))

  return NextResponse.json({
    success: true,
    data: withWarnings,
  })
}
