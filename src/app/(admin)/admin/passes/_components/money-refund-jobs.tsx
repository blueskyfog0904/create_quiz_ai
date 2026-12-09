'use client'

import { useState } from 'react'
import { useRouter } from 'next/navigation'
import { AdminDataTable, type AdminDataTableColumn } from '@/components/admin/kit/admin-data-table'
import { useAdminConfirm } from '@/components/admin/kit/admin-confirm-dialog'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { AdminStatusBadge } from '@/components/admin/kit/admin-status-badge'
import { AdminTableState } from '@/components/admin/kit/admin-table-state'
import { Button } from '@/components/ui/button'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Label } from '@/components/ui/label'
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group'
import { Textarea } from '@/components/ui/textarea'
import { formatKstFull, formatWon } from '@/lib/admin-format'
import {
  MARKET_PASS_CONSOLE_RESULT_LABELS,
  MARKET_PASS_CONSOLE_RESULTS,
  MARKET_PASS_EXTERNAL_METHOD_LABELS,
  MARKET_PASS_REFUND_JOB_STATUS_LABELS,
  MARKET_PASS_REFUND_ORIGIN_LABELS,
  marketPassAllowedMethods,
  type MarketPassConsoleResult,
  type MarketPassExternalMethod,
} from '@/lib/market-pass-admin-actions'
import type { MarketPassAdminOpenRefundJob, MarketPassAdminProduct } from '@/lib/market-pass'
import { elapsedSince, MoneySection, postMoneyAction, reportMoneyResult, subjectLabelOf } from './money-shared'

const MANUAL_NOTE_MAX = 1000

interface MoneyRefundJobsProps {
  rows: MarketPassAdminOpenRefundJob[]
  products: MarketPassAdminProduct[]
  isOwner: boolean
}

// 7-2·7-3·11-5: 그 밖 열린 환불 작업(처리 중·재처리 대기·수동 확인 필요). [재처리]·[수동 완료]는 대표에게만 보인다(서버도 대표만).
export function MoneyRefundJobs({ rows, products, isOwner }: MoneyRefundJobsProps) {
  const router = useRouter()
  const { ask, dialog } = useAdminConfirm()
  const [busyId, setBusyId] = useState<string | null>(null)
  const [manualTarget, setManualTarget] = useState<MarketPassAdminOpenRefundJob | null>(null)

  const retry = async (row: MarketPassAdminOpenRefundJob) => {
    const finalizeOnly = row.providerCancelSucceededAt !== null
    const ok = await ask({
      title: finalizeOnly ? '확정만 다시' : '재처리',
      description: finalizeOnly
        ? '페이앱 취소 성공 기록이 있어 페이앱에 다시 보내지 않고 환불 확정만 다시 해요.'
        : '페이앱 콘솔에서 이 결제가 아직 취소되지 않았는지 먼저 확인하세요. 확인하면 카드 결제 취소를 다시 보내요.',
      impacts: [
        { label: '주문번호', value: row.orderId },
        { label: 'mul_no', value: row.mulNo ?? '-' },
        { label: '금액', value: formatWon(row.amount), emphasis: true },
      ],
      confirmLabel: finalizeOnly ? '확정만 다시' : '재처리',
      danger: !finalizeOnly,
    })
    if (!ok) return
    setBusyId(row.requestId)
    try {
      const result = await postMoneyAction(`/api/admin/passes/refunds/${row.requestId}/retry`)
      reportMoneyResult(result, '재처리했어요.')
      router.refresh()
    } finally {
      setBusyId(null)
    }
  }

  const columns: AdminDataTableColumn<MarketPassAdminOpenRefundJob>[] = [
    { key: 'email', header: '회원', pii: true, cell: (row) => row.email ?? '-' },
    { key: 'subject', header: '과목', cell: (row) => subjectLabelOf(products, row.workspaceSubject) },
    { key: 'origin', header: '종류', cell: (row) => MARKET_PASS_REFUND_ORIGIN_LABELS[row.origin] ?? row.origin },
    {
      key: 'status',
      header: '상태',
      cell: (row) => (
        <div className="space-y-1">
          <AdminStatusBadge label={MARKET_PASS_REFUND_JOB_STATUS_LABELS[row.status] ?? row.status} tone={row.status === 'processing' ? 'info' : 'warning'} />
          {row.failureCode ? <div className="font-mono text-xs text-[var(--studio-muted)]">{row.failureCode}</div> : null}
          {row.providerCancelSucceededAt ? <div className="text-xs text-[var(--studio-muted)]">페이앱 취소 성공 기록 있음</div> : null}
        </div>
      ),
    },
    { key: 'amount', header: '금액', numeric: true, cell: (row) => formatWon(row.amount) },
    { key: 'order', header: '주문', cell: (row) => <div className="space-y-0.5"><div>{row.orderId}</div><div className="text-xs text-[var(--studio-muted)]">mul_no {row.mulNo ?? '-'}</div></div> },
    {
      key: 'times',
      header: '요청·시도',
      cell: (row) => (
        <div className="space-y-0.5 text-xs">
          <div>요청 {formatKstFull(row.requestedAt)}</div>
          <div suppressHydrationWarning>마지막 시도 {row.lastAttemptAt ? elapsedSince(row.lastAttemptAt) : '-'}</div>
        </div>
      ),
    },
    {
      key: 'markers',
      header: '표식',
      cell: (row) => (
        <div className="flex flex-wrap gap-1">
          {row.cancelMarker ? <AdminStatusBadge label="승인취소 통보" tone="warning" /> : null}
          {row.partialCancelMarker ? <AdminStatusBadge label="부분취소 통보" tone="warning" /> : null}
          {row.referenceMismatchOrderId ? <AdminStatusBadge label="다른 주문 결제가 붙음" tone="danger" /> : null}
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
          {row.status === 'retryable_failed' && row.origin === 'member_request' ? (
            <Button type="button" variant="adminTable" size="sm" disabled={busyId !== null} onClick={() => void retry(row)}>
              {busyId === row.requestId ? '처리하는 중…' : row.providerCancelSucceededAt ? '확정만 다시' : '재처리'}
            </Button>
          ) : null}
          {row.status === 'manual_required' || row.status === 'retryable_failed' ? (
            <Button type="button" variant="adminTable" size="sm" disabled={busyId !== null} onClick={() => setManualTarget(row)}>수동 완료</Button>
          ) : null}
        </div>
      ),
    })
  }

  return (
    <MoneySection title="열린 환불 작업" description="처리 중·재처리 대기·수동 확인 필요 작업이에요. 결과를 모를 때는 자동으로 다시 취소하지 않아요 — 콘솔을 확인한 뒤 누르세요.">
      <AdminDataTable
        caption="회원권 열린 환불 작업"
        columns={columns}
        rows={rows}
        getRowKey={(row) => row.requestId}
        minWidth={960}
        state={rows.length === 0 ? <AdminTableState kind="empty" message="열린 환불 작업이 없어요." /> : undefined}
      />
      {dialog}
      {isOwner ? (
        <MoneyManualCompleteDialog key={manualTarget?.requestId ?? 'closed'} target={manualTarget} onClose={() => setManualTarget(null)} />
      ) : null}
    </MoneySection>
  )
}

// 대표 [수동 완료]: 콘솔 결과 '취소됨/취소 안 됨' 선택 필수. 취소 표식·취소 성공 기록이 있거나 재처리 대기 작업이면 '취소됨 + 콘솔 취소'만(5-5).
function MoneyManualCompleteDialog({ target, onClose }: { target: MarketPassAdminOpenRefundJob | null; onClose: () => void }) {
  const router = useRouter()
  const cancelledOnly = target !== null && (target.cancelMarker || target.providerCancelSucceededAt !== null || target.status === 'retryable_failed')
  const [consoleResult, setConsoleResult] = useState<MarketPassConsoleResult | null>(cancelledOnly ? 'cancelled' : null)
  const [method, setMethod] = useState<MarketPassExternalMethod | null>(cancelledOnly ? 'provider_admin_cancel' : null)
  const [note, setNote] = useState('')
  const [submitting, setSubmitting] = useState(false)

  const methods = consoleResult ? marketPassAllowedMethods(consoleResult) : []
  const canSubmit = target !== null && consoleResult !== null && method !== null && methods.includes(method) && note.trim().length > 0 && !submitting

  const submit = async () => {
    if (!target || !canSubmit || !consoleResult || !method) return
    setSubmitting(true)
    try {
      const result = await postMoneyAction(`/api/admin/passes/refunds/${target.requestId}/manual-complete`, {
        externalMethod: method,
        consoleResult,
        amount: target.amount,
        note: note.trim(),
      })
      if (reportMoneyResult(result, '수동 환불 완료를 기록했어요.')) {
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
          <DialogTitle>수동 완료 — {target?.orderId}</DialogTitle>
          <DialogDescription>
            페이앱 콘솔에서 이 결제의 취소 여부를 먼저 확인하세요. 완료하면 기간은 환불됨으로, 주문은 환불로 닫혀요. 금액은 주문 금액 {target ? formatWon(target.amount) : ''} 그대로예요.
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-4 text-sm">
          {cancelledOnly ? (
            <AdminNotice kind="warning">페이앱에서 취소된 기록이 있거나 결과를 모르는 작업이라 &lsquo;콘솔에서 취소됨 + 콘솔에서 취소&rsquo;로만 닫을 수 있어요(이중 환불 방지).</AdminNotice>
          ) : null}
          {target?.origin === 'partial_cancel' ? (
            <AdminNotice kind="info">부분취소 작업이에요. 메모에 페이앱 부분취소분과 따로 돌려준 금액을 적어 주세요.</AdminNotice>
          ) : null}
          <fieldset className="space-y-2">
            <legend className="text-sm font-medium">콘솔 결과</legend>
            <RadioGroup
              value={consoleResult ?? ''}
              onValueChange={(value) => {
                const next = value as MarketPassConsoleResult
                setConsoleResult(next)
                const allowed = marketPassAllowedMethods(next)
                setMethod(allowed.length === 1 ? allowed[0] : null)
              }}
              className="grid gap-2 sm:grid-cols-2"
            >
              {MARKET_PASS_CONSOLE_RESULTS.map((value) => (
                <Label key={value} htmlFor={`pass-manual-console-${value}`} className="flex min-h-11 cursor-pointer items-center gap-2 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-3 font-normal">
                  <RadioGroupItem id={`pass-manual-console-${value}`} value={value} disabled={cancelledOnly && value !== 'cancelled'} />
                  {MARKET_PASS_CONSOLE_RESULT_LABELS[value]}
                </Label>
              ))}
            </RadioGroup>
          </fieldset>
          {consoleResult ? (
            <fieldset className="space-y-2">
              <legend className="text-sm font-medium">처리 방법</legend>
              <RadioGroup value={method ?? ''} onValueChange={(value) => setMethod(value as MarketPassExternalMethod)} className="grid gap-2">
                {methods.map((value) => (
                  <Label key={value} htmlFor={`pass-manual-method-${value}`} className="flex min-h-11 cursor-pointer items-center gap-2 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-3 font-normal">
                    <RadioGroupItem id={`pass-manual-method-${value}`} value={value} />
                    {MARKET_PASS_EXTERNAL_METHOD_LABELS[value]}
                  </Label>
                ))}
              </RadioGroup>
            </fieldset>
          ) : null}
          <div className="space-y-1.5">
            <Label htmlFor="pass-manual-note">처리 메모</Label>
            <Textarea id="pass-manual-note" value={note} maxLength={MANUAL_NOTE_MAX} rows={3} onChange={(event) => setNote(event.target.value)} />
          </div>
        </div>
        <DialogFooter className="gap-2">
          <Button type="button" variant="brandOutline" className="min-h-11" onClick={onClose} disabled={submitting}>닫기</Button>
          <Button type="button" variant="adminDanger" className="min-h-11" onClick={() => void submit()} disabled={!canSubmit}>
            {submitting ? '기록하는 중…' : '수동 완료'}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
