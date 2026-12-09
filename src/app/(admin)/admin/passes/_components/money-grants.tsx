'use client'

import { useState } from 'react'
import { useRouter } from 'next/navigation'
import { AdminDataTable, type AdminDataTableColumn } from '@/components/admin/kit/admin-data-table'
import { useAdminConfirm } from '@/components/admin/kit/admin-confirm-dialog'
import { AdminStatusBadge } from '@/components/admin/kit/admin-status-badge'
import { AdminTableState } from '@/components/admin/kit/admin-table-state'
import { Button } from '@/components/ui/button'
import { formatCount, formatKstFull, formatWon } from '@/lib/admin-format'
import { MARKET_PASS_GRANT_STATUS_ADMIN_LABELS, MARKET_PASS_GRANT_STATUS_TONES } from '@/lib/market-pass-admin'
import { marketPassAdminCodeMessage } from '@/lib/market-pass-admin-actions'
import type { MarketPassAdminGrant, MarketPassAdminProduct } from '@/lib/market-pass'
import { MoneySection, postMoneyAction, reportMoneyResult, subjectLabelOf } from './money-shared'

interface MoneyGrantsProps {
  rows: MarketPassAdminGrant[]
  products: MarketPassAdminProduct[]
}

// 5-6·11-5: 대표 기간 조정 — [회수](이용 중 기간, 돈은 돌려주지 않음)·[격리 해제](격리된 기간 — 관리자 결제 확인 주문의 잘못된 취소만).
// 대표에게만 그린다(부르는 쪽이 대표일 때만 이 구역을 넣는다 — 서버도 대표만).
export function MoneyGrants({ rows, products }: MoneyGrantsProps) {
  const router = useRouter()
  const { ask, askReason, dialog } = useAdminConfirm()
  const [busyId, setBusyId] = useState<string | null>(null)
  const targets = rows.filter((row) => row.status === 'active' || row.status === 'held')

  const run = async (row: MarketPassAdminGrant, path: string, body: Record<string, unknown>, successText: string) => {
    setBusyId(row.grantId)
    try {
      reportMoneyResult(await postMoneyAction(path, body), successText)
      router.refresh()
    } finally {
      setBusyId(null)
    }
  }

  const revoke = async (row: MarketPassAdminGrant) => {
    // 환불 대상 기간이면 경고를 먼저 확인받은 뒤에만 회수 사유를 묻는다(확인 사실은 작업 기록에 남는다)
    const eligible = row.refundNow.eligible
    if (eligible) {
      const ok = await ask({
        title: '환불 대상 기간이에요',
        description: '이 기간은 환불 대상이에요 — 회수하면 회원의 환불권이 사라져요. 그래도 회수할까요?',
        confirmLabel: '경고 확인',
        danger: true,
      })
      if (!ok) return
    }
    const reason = await askReason({
      title: '회원권 회수',
      description: '이용 중인 기간을 회수해요. 돈은 돌려주지 않아요(환불은 회원 요청의 대표 처리로). 뒤에 이어 붙은 기간은 앞당겨져요.',
      impacts: [
        { label: '회원', value: row.email ?? '-' },
        { label: '과목', value: subjectLabelOf(products, row.workspaceSubject) },
        { label: '기간', value: `${formatKstFull(row.startsAt)} ~ ${formatKstFull(row.endsAt)}` },
        { label: '결제 금액', value: formatWon(row.amount), emphasis: true },
      ],
      reasonLabel: '회수 사유',
      confirmLabel: '회수',
      danger: true,
    })
    if (reason === null) return
    await run(row, `/api/admin/passes/grants/${row.grantId}/revoke`, { reason, refundWarningAcknowledged: eligible }, '기간을 회수했어요.')
  }

  const releaseHold = async (row: MarketPassAdminGrant) => {
    const reason = await askReason({
      title: '격리 해제',
      description: '관리자 결제 확인 주문에 온 승인취소가 이 결제의 것이 아님을 페이앱 콘솔에서 확인했을 때만 해제해요. 해제한 주문을 나중에 환불하면 늘 대표가 콘솔 대조 뒤 수동 완료로 닫아요.',
      impacts: [
        { label: '주문번호', value: row.orderId },
        { label: 'mul_no', value: row.mulNo ?? '-' },
        { label: '기간', value: `${formatKstFull(row.startsAt)} ~ ${formatKstFull(row.endsAt)}` },
      ],
      reasonLabel: '콘솔에서 확인한 내용',
      confirmLabel: '격리 해제',
      danger: true,
    })
    if (reason === null) return
    await run(row, `/api/admin/passes/grants/${row.grantId}/release-hold`, { reason }, '격리를 해제했어요.')
  }

  const columns: AdminDataTableColumn<MarketPassAdminGrant>[] = [
    { key: 'email', header: '회원', pii: true, cell: (row) => row.email ?? '-' },
    { key: 'subject', header: '과목', cell: (row) => subjectLabelOf(products, row.workspaceSubject) },
    { key: 'period', header: '기간', cell: (row) => `${formatKstFull(row.startsAt)} ~ ${formatKstFull(row.endsAt)}` },
    { key: 'status', header: '상태', cell: (row) => <AdminStatusBadge label={MARKET_PASS_GRANT_STATUS_ADMIN_LABELS[row.status] ?? row.status} tone={MARKET_PASS_GRANT_STATUS_TONES[row.status] ?? 'neutral'} /> },
    { key: 'downloads', header: '받은 자료', numeric: true, cell: (row) => formatCount(row.downloadCount, '개') },
    {
      key: 'refundNow',
      header: '지금 환불 판정',
      cell: (row) => (row.refundNow.eligible ? '환불 대상' : marketPassAdminCodeMessage(row.refundNow.code)),
    },
    {
      key: 'actions',
      header: '처리',
      cell: (row) => (
        <Button type="button" variant="adminTable" size="sm" disabled={busyId !== null} onClick={() => void (row.status === 'active' ? revoke(row) : releaseHold(row))}>
          {busyId === row.grantId ? '처리하는 중…' : row.status === 'active' ? '회수' : '격리 해제'}
        </Button>
      ),
    },
  ]

  return (
    <MoneySection title="기간 조정(대표)" description="지금 목록 조건에 맞는 이용 중·격리 기간이에요.">
      <AdminDataTable
        caption="회원권 기간 조정"
        columns={columns}
        rows={targets}
        getRowKey={(row) => row.grantId}
        minWidth={960}
        state={targets.length === 0 ? <AdminTableState kind="empty" message="조정할 기간이 없어요." /> : undefined}
      />
      {dialog}
    </MoneySection>
  )
}
