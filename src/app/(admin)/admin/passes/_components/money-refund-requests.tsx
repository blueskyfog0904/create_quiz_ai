'use client'

import { useState } from 'react'
import { useRouter } from 'next/navigation'
import { AdminDataTable, type AdminDataTableColumn } from '@/components/admin/kit/admin-data-table'
import { useAdminConfirm } from '@/components/admin/kit/admin-confirm-dialog'
import { AdminStatusBadge } from '@/components/admin/kit/admin-status-badge'
import { AdminTableState } from '@/components/admin/kit/admin-table-state'
import { Button } from '@/components/ui/button'
import { Checkbox } from '@/components/ui/checkbox'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Label } from '@/components/ui/label'
import { Textarea } from '@/components/ui/textarea'
import { formatCount, formatKstFull, formatWon } from '@/lib/admin-format'
import { marketPassAdminCodeMessage } from '@/lib/market-pass-admin-actions'
import type { MarketPassAdminProduct, MarketPassAdminRefundRequest } from '@/lib/market-pass'
import { elapsedSince, MoneySection, postMoneyAction, reportMoneyResult, subjectLabelOf } from './money-shared'

const MEMBER_REASON_MAX = 300
const OWNER_NOTE_MAX = 500

interface MoneyRefundRequestsProps {
  rows: MarketPassAdminRefundRequest[]
  products: MarketPassAdminProduct[]
  isOwner: boolean
}

// 7-2·11-5: 회원 환불 요청 목록(requested — 요청 시각 순, 지금 다시 판정한 결과). [회원권 환불]·[거절]은 대표에게만 보인다(서버도 대표만).
export function MoneyRefundRequests({ rows, products, isOwner }: MoneyRefundRequestsProps) {
  const router = useRouter()
  const { askReason, dialog } = useAdminConfirm()
  const [busyId, setBusyId] = useState<string | null>(null)
  const [rejectTarget, setRejectTarget] = useState<MarketPassAdminRefundRequest | null>(null)

  const processRefund = async (row: MarketPassAdminRefundRequest) => {
    const note = await askReason({
      title: '회원권 환불',
      description: '확인하면 카드 결제 취소를 보내요. 되돌릴 수 없어요(페이앱 취소가 실패하면 계좌이체로라도 돌려줘야 해요).',
      impacts: [
        { label: '과목', value: subjectLabelOf(products, row.workspaceSubject) },
        { label: '기간', value: `${formatKstFull(row.grantStartsAt)} ~ ${formatKstFull(row.grantEndsAt)}` },
        { label: '결제일(승인 시각)', value: formatKstFull(row.paidAt) },
        { label: '결제 금액', value: formatWon(row.amount), emphasis: true },
        { label: '주문번호', value: row.orderId },
        { label: '요청 시각(기한 판정 기준)', value: formatKstFull(row.requestedAt) },
        { label: '기한', value: formatKstFull(row.eligibility.deadline ?? row.deadlineAt) },
        { label: '이 기간 받은 자료', value: formatCount(row.eligibility.downloadCount, '개') },
      ],
      reasonLabel: '메모(선택 — 회원에게 안 보여요)',
      reasonRequired: false,
      confirmLabel: '회원권 환불',
      danger: true,
    })
    if (note === null) return
    setBusyId(row.requestId)
    try {
      const result = await postMoneyAction(`/api/admin/passes/refunds/${row.requestId}/process`, note ? { note } : {})
      reportMoneyResult(result, '회원권 환불을 처리했어요.')
      router.refresh()
    } finally {
      setBusyId(null)
    }
  }

  const columns: AdminDataTableColumn<MarketPassAdminRefundRequest>[] = [
    { key: 'email', header: '회원', pii: true, cell: (row) => row.email ?? '-' },
    { key: 'subject', header: '과목', cell: (row) => subjectLabelOf(products, row.workspaceSubject) },
    { key: 'amount', header: '금액', numeric: true, cell: (row) => formatWon(row.amount) },
    { key: 'paidAt', header: '결제일', cell: (row) => formatKstFull(row.paidAt) },
    {
      key: 'requestedAt',
      header: '요청 시각',
      cell: (row) => (
        <div className="space-y-1">
          <div>{formatKstFull(row.requestedAt)}</div>
          <div className="text-xs text-[var(--studio-muted)]" suppressHydrationWarning>{elapsedSince(row.requestedAt)}</div>
          {row.waitingAlertOpen ? <AdminStatusBadge label="오래 기다리는 요청" tone="warning" /> : null}
        </div>
      ),
    },
    {
      key: 'eligibility',
      header: '지금 다시 판정',
      cell: (row) => (
        <div className="space-y-1">
          {row.eligibility.eligible
            ? <AdminStatusBadge label="환불 조건 충족" tone="success" />
            : <AdminStatusBadge label={marketPassAdminCodeMessage(row.eligibility.code)} tone="danger" />}
          {row.adminConfirmedOnly ? <div className="text-xs text-[var(--studio-muted)]">관리자 결제 확인 주문 — 자동 취소 없이 수동 확인으로 가요</div> : null}
        </div>
      ),
    },
  ]
  if (isOwner) {
    columns.push({
      key: 'actions',
      header: '처리',
      cell: (row) => (
        <div className="flex flex-wrap gap-2">
          <Button type="button" variant="adminDanger" size="sm" disabled={busyId !== null} onClick={() => void processRefund(row)}>
            {busyId === row.requestId ? '처리하는 중…' : '회원권 환불'}
          </Button>
          <Button type="button" variant="adminTable" size="sm" disabled={busyId !== null} onClick={() => setRejectTarget(row)}>거절</Button>
        </div>
      ),
    })
  }

  return (
    <MoneySection title="회원 환불 요청" description="요청 시각 순이에요. 처리 전에는 회원이 [요청 취소]로 되돌릴 수 있어요.">
      <AdminDataTable
        caption="회원권 환불 요청"
        columns={columns}
        rows={rows}
        getRowKey={(row) => row.requestId}
        minWidth={960}
        state={rows.length === 0 ? <AdminTableState kind="empty" message="처리할 환불 요청이 없어요." /> : undefined}
      />
      {dialog}
      {isOwner ? (
        <MoneyRejectDialog
          key={rejectTarget?.requestId ?? 'closed'}
          target={rejectTarget}
          subjectLabel={rejectTarget ? subjectLabelOf(products, rejectTarget.workspaceSubject) : ''}
          onClose={() => setRejectTarget(null)}
        />
      ) : null}
    </MoneySection>
  )
}

interface MoneyRejectDialogProps {
  target: MarketPassAdminRefundRequest | null
  subjectLabel: string
  onClose: () => void
}

// 대표 [거절](8판 Q36 b): 회원에게 보일 사유(필수)·대표 메모(선택)·콘솔 '취소 안 됨' 확인란(필수 — 체크 전에는 버튼이 꺼져 있다).
// 서버가 PASS_REFUND_REJECT_ACK_REQUIRED(조건이 맞는 요청)를 돌려주면 법 위반 소지 경고를 확인받은 뒤에만 eligibleAcknowledged=true 로 다시 보낸다.
function MoneyRejectDialog({ target, subjectLabel, onClose }: MoneyRejectDialogProps) {
  const router = useRouter()
  const { ask, dialog } = useAdminConfirm()
  const [memberReason, setMemberReason] = useState('')
  const [ownerNote, setOwnerNote] = useState('')
  const [consoleConfirmed, setConsoleConfirmed] = useState(false)
  const [submitting, setSubmitting] = useState(false)

  const canSubmit = target !== null && memberReason.trim().length > 0 && consoleConfirmed && !submitting

  const submit = async () => {
    if (!target || !canSubmit) return
    setSubmitting(true)
    try {
      const path = `/api/admin/passes/refunds/${target.requestId}/reject`
      const body = {
        memberReason: memberReason.trim(),
        ...(ownerNote.trim() ? { ownerNote: ownerNote.trim() } : {}),
        providerNotCancelledConfirmed: consoleConfirmed,
        eligibleAcknowledged: false,
      }
      let result = await postMoneyAction(path, body)
      if (!result.ok && result.data?.code === 'PASS_REFUND_REJECT_ACK_REQUIRED') {
        const deadline = typeof result.data.deadline === 'string' ? formatKstFull(result.data.deadline) : '-'
        const downloads = typeof result.data.downloadCount === 'number' ? formatCount(result.data.downloadCount, '개') : '-'
        const acknowledged = await ask({
          title: '조건이 맞는 요청을 거절할까요?',
          description: `이 요청은 환불 조건(기한 ${deadline}까지 + 받은 자료 ${downloads})을 충족해요. 조건이 맞는 요청을 거절하면 전자상거래법상 청약철회 방해로 법 위반 소지가 있어요(법률 확인 항목). 그래도 거절할까요?`,
          confirmLabel: '그래도 거절',
          danger: true,
        })
        if (!acknowledged) return
        result = await postMoneyAction(path, { ...body, eligibleAcknowledged: true })
      }
      if (reportMoneyResult(result, '환불 요청을 거절했어요.')) {
        onClose()
        router.refresh()
      }
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <Dialog open={target !== null} onOpenChange={(next) => (!next && !submitting ? onClose() : undefined)}>
      <DialogContent className="max-h-[calc(100dvh-2rem)] max-w-[calc(100vw-2rem)] overflow-y-auto sm:max-w-[520px]">
        <DialogHeader>
          <DialogTitle>환불 요청 거절 — {subjectLabel}</DialogTitle>
          <DialogDescription>
            거절하면 그 기간은 다시 &lsquo;이용 중&rsquo;이 되고, 회원에게 거절 알림이 가요. 거절은 되돌릴 수 없어요.
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-4 text-sm">
          <div className="space-y-1.5">
            <Label htmlFor="pass-reject-member-reason">회원에게 보일 사유</Label>
            <Textarea
              id="pass-reject-member-reason"
              value={memberReason}
              maxLength={MEMBER_REASON_MAX}
              rows={3}
              data-admin-pii=""
              onChange={(event) => setMemberReason(event.target.value)}
              aria-describedby="pass-reject-member-reason-help"
            />
            <p id="pass-reject-member-reason-help" className="text-xs text-[var(--admin-tone-warning-text)]">
              회원에게 알림으로 그대로 보여요. 개인정보·계좌번호는 적지 마세요. ({memberReason.trim().length}/{MEMBER_REASON_MAX})
            </p>
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="pass-reject-owner-note">대표 메모(선택 — 회원에게 안 보여요)</Label>
            <Textarea id="pass-reject-owner-note" value={ownerNote} maxLength={OWNER_NOTE_MAX} rows={2} onChange={(event) => setOwnerNote(event.target.value)} />
          </div>
          <label className="flex items-start gap-2 text-sm text-[var(--studio-text)]">
            <Checkbox checked={consoleConfirmed} onCheckedChange={(checked) => setConsoleConfirmed(checked === true)} className="mt-0.5" />
            페이앱 콘솔에서 이 결제가 취소되지 않았음을 확인했어요.
          </label>
        </div>
        <DialogFooter className="gap-2">
          <Button type="button" variant="brandOutline" className="min-h-11" onClick={onClose} disabled={submitting}>닫기</Button>
          <Button type="button" variant="adminDanger" className="min-h-11" onClick={() => void submit()} disabled={!canSubmit}>
            {submitting ? '거절하는 중…' : '거절'}
          </Button>
        </DialogFooter>
        {dialog}
      </DialogContent>
    </Dialog>
  )
}
