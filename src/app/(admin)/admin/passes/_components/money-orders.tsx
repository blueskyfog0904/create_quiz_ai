'use client'

import { useState } from 'react'
import { useRouter } from 'next/navigation'
import { AdminDataTable, type AdminDataTableColumn } from '@/components/admin/kit/admin-data-table'
import { useAdminConfirm } from '@/components/admin/kit/admin-confirm-dialog'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { AdminStatusBadge } from '@/components/admin/kit/admin-status-badge'
import { AdminTableState } from '@/components/admin/kit/admin-table-state'
import { Button } from '@/components/ui/button'
import { Checkbox } from '@/components/ui/checkbox'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group'
import { Textarea } from '@/components/ui/textarea'
import { formatKstFull, formatWon } from '@/lib/admin-format'
import {
  MARKET_PASS_CONSOLE_RESULT_LABELS,
  MARKET_PASS_CONSOLE_RESULTS,
  MARKET_PASS_EXTERNAL_METHOD_LABELS,
  MARKET_PASS_EXTERNAL_METHODS,
  MARKET_PASS_REVIEW_ACTION_LABELS,
  marketPassAllowedMethods,
  marketPassReviewActionsFor,
  type MarketPassConsoleResult,
  type MarketPassExternalMethod,
  type MarketPassReviewAction,
} from '@/lib/market-pass-admin-actions'
import type { MarketPassAdminCancelRequestUnconfirmed, MarketPassAdminManualReviewOrder, MarketPassAdminProduct } from '@/lib/market-pass'
import { elapsedSince, MoneySection, postMoneyAction, reportMoneyResult, subjectLabelOf } from './money-shared'

const REVIEW_NOTE_MAX = 500
const CLOSE_NOTE_MAX = 1000

interface MoneyOrdersProps {
  orders: MarketPassAdminManualReviewOrder[]
  cancelRequests: MarketPassAdminCancelRequestUnconfirmed[]
  products: MarketPassAdminProduct[]
  viewer: { isOwner: boolean; canManage: boolean }
}

// 5-2·5-6·11-5: 주문 수동 확인(passes.manage — 대표 전용 동작은 대표에게만 버튼), 탈퇴 보류 닫기·취소 요청 확인(대표만).
export function MoneyOrders({ orders, cancelRequests, products, viewer }: MoneyOrdersProps) {
  const router = useRouter()
  const { askReason, dialog } = useAdminConfirm()
  const [reviewTarget, setReviewTarget] = useState<MarketPassAdminManualReviewOrder | null>(null)
  const [closeTarget, setCloseTarget] = useState<MarketPassAdminManualReviewOrder | null>(null)
  const [busyId, setBusyId] = useState<string | null>(null)

  const confirmCancelRequest = async (row: MarketPassAdminCancelRequestUnconfirmed) => {
    const note = await askReason({
      title: '취소 요청 확인',
      description: '페이앱 콘솔에서 이 결제가 실제로 취소됐는지(또는 취소가 안 돼 계좌로 다시 돌려줬는지) 확인한 내용을 남겨요. 돈·기간·주문 상태는 바뀌지 않아요.',
      impacts: [
        { label: '주문번호', value: row.orderId },
        { label: 'mul_no', value: row.mulNo ?? '-' },
        { label: '닫은 방법', value: MARKET_PASS_EXTERNAL_METHOD_LABELS[row.closedMethod as MarketPassExternalMethod] ?? row.closedMethod },
        { label: '닫은 시각', value: formatKstFull(row.closedAt) },
      ],
      reasonLabel: '콘솔 확인 메모(예: 콘솔 취소 완료 확인 ○월 ○일)',
      confirmLabel: '확인 기록',
    })
    if (note === null) return
    setBusyId(row.orderUuid)
    try {
      const result = await postMoneyAction(`/api/admin/passes/orders/${row.orderUuid}/cancel-request-confirm`, { note })
      reportMoneyResult(result, '취소 요청 확인을 기록했어요.')
      router.refresh()
    } finally {
      setBusyId(null)
    }
  }

  const orderColumns: AdminDataTableColumn<MarketPassAdminManualReviewOrder>[] = [
    { key: 'email', header: '회원', pii: true, cell: (row) => row.email ?? '-' },
    { key: 'subject', header: '과목', cell: (row) => subjectLabelOf(products, row.workspaceSubject) },
    { key: 'order', header: '주문', cell: (row) => <div className="space-y-0.5"><div>{row.orderId}</div><div className="text-xs text-[var(--studio-muted)]">mul_no {row.mulNo ?? '-'}</div></div> },
    { key: 'amount', header: '금액', numeric: true, cell: (row) => formatWon(row.amount) },
    {
      key: 'reason',
      header: '사유',
      cell: (row) => (
        <div className="space-y-0.5">
          <div className="font-mono text-xs">{row.failureCode ?? '-'}</div>
          {row.reason ? <div className="text-xs text-[var(--studio-muted)]">{row.reason}</div> : null}
        </div>
      ),
    },
    {
      key: 'payment',
      header: '결제 기록',
      cell: (row) => (
        <div className="space-y-0.5 text-xs">
          <div>{row.paidFeedbackAt ? `통보 결제완료 ${formatWon(row.paidAmount)}` : '통보 결제완료 없음'}</div>
          {row.observedPaidAmount !== null ? <div>관측 금액 {formatWon(row.observedPaidAmount)}</div> : null}
          {row.adminPaidConfirmedAt ? <div>관리자 결제 확인 {formatKstFull(row.adminPaidConfirmedAt)}</div> : null}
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
          {row.withdrawnHold ? <AdminStatusBadge label="탈퇴 보류" tone="danger" /> : null}
          {row.memberWithdrawn && !row.withdrawnHold ? <AdminStatusBadge label="탈퇴 회원" tone="danger" /> : null}
          {row.referenceMismatchOrderId ? <AdminStatusBadge label="다른 주문 결제가 붙음" tone="danger" /> : null}
          {row.paymentAttachedToOtherOrder ? <AdminStatusBadge label="결제가 다른 주문에 붙음" tone="danger" /> : null}
        </div>
      ),
    },
  ]
  if (viewer.canManage) {
    orderColumns.push({
      key: 'actions',
      header: '처리',
      cell: (row) => {
        const actions = marketPassReviewActionsFor(row, viewer)
        return (
          <div className="flex flex-wrap gap-2">
            {actions.length > 0 ? (
              <Button type="button" variant="adminTable" size="sm" onClick={() => setReviewTarget(row)}>수동 확인</Button>
            ) : null}
            {viewer.isOwner && row.withdrawnHold ? (
              <Button type="button" variant="adminTable" size="sm" onClick={() => setCloseTarget(row)}>탈퇴 보류 닫기</Button>
            ) : null}
          </div>
        )
      },
    })
  }

  const cancelColumns: AdminDataTableColumn<MarketPassAdminCancelRequestUnconfirmed>[] = [
    { key: 'order', header: '주문', cell: (row) => <div className="space-y-0.5"><div>{row.orderId}</div><div className="text-xs text-[var(--studio-muted)]">mul_no {row.mulNo ?? '-'}</div></div> },
    { key: 'method', header: '닫은 방법', cell: (row) => MARKET_PASS_EXTERNAL_METHOD_LABELS[row.closedMethod as MarketPassExternalMethod] ?? row.closedMethod },
    {
      key: 'closedAt',
      header: '닫은 시각',
      cell: (row) => (
        <div className="space-y-0.5">
          <div>{formatKstFull(row.closedAt)}</div>
          <div className="text-xs text-[var(--studio-muted)]" suppressHydrationWarning>{elapsedSince(row.closedAt)}</div>
        </div>
      ),
    },
    { key: 'alert', header: '경보', cell: (row) => (row.alertOpen ? <AdminStatusBadge label="확인 경보 열림" tone="warning" /> : '-') },
  ]
  if (viewer.isOwner) {
    cancelColumns.push({
      key: 'actions',
      header: '처리',
      cell: (row) => (
        <Button type="button" variant="adminTable" size="sm" disabled={busyId !== null} onClick={() => void confirmCancelRequest(row)}>
          {busyId === row.orderUuid ? '기록하는 중…' : '취소 요청 확인'}
        </Button>
      ),
    })
  }

  return (
    <div className="space-y-6">
      <MoneySection
        title="주문 수동 확인"
        description="수동 확인이 필요한 주문이에요. 탈퇴 보류 주문은 대표 [탈퇴 보류 닫기]로만 닫아요 — 회원 상세의 보류 목록에는 나오지 않아요."
      >
        <AdminDataTable
          caption="회원권 수동 확인 주문"
          columns={orderColumns}
          rows={orders}
          getRowKey={(row) => row.orderUuid}
          minWidth={960}
          state={orders.length === 0 ? <AdminTableState kind="empty" message="수동 확인할 주문이 없어요." /> : undefined}
        />
      </MoneySection>
      <MoneySection title="취소 요청 확인 대상" description="'페이앱 취소 요청'·'콘솔 취소'로 닫았는데 승인취소 통보가 없는 주문이에요. 콘솔에서 확인한 뒤 기록을 남겨요.">
        <AdminDataTable
          caption="회원권 취소 요청 확인 대상"
          columns={cancelColumns}
          rows={cancelRequests}
          getRowKey={(row) => row.orderUuid}
          minWidth={720}
          state={cancelRequests.length === 0 ? <AdminTableState kind="empty" message="확인할 주문이 없어요." /> : undefined}
        />
      </MoneySection>
      {dialog}
      {viewer.canManage ? (
        <MoneyReviewDialog key={reviewTarget?.orderUuid ?? 'closed'} target={reviewTarget} viewer={viewer} onClose={() => setReviewTarget(null)} />
      ) : null}
      {viewer.isOwner ? (
        <MoneyWithdrawnCloseDialog key={closeTarget?.orderUuid ?? 'closed'} target={closeTarget} onClose={() => setCloseTarget(null)} />
      ) : null}
    </div>
  )
}

// 주문 수동 확인 창. 통보 없는 주문의 결제 확인(대표만)은 mul_no·결제 시각과 'var1 대조' 확인란이 필수다(Q37).
// 직원의 취소 처리는 승인취소 표식이 있는 주문만 — 콘솔 결과 '취소됨' + 콘솔 취소로 고정해 보인다.
function MoneyReviewDialog({ target, viewer, onClose }: { target: MarketPassAdminManualReviewOrder | null; viewer: { isOwner: boolean; canManage: boolean }; onClose: () => void }) {
  const router = useRouter()
  const actions = target ? marketPassReviewActionsFor(target, viewer) : []
  const cancelledFixed = target !== null && (target.cancelMarker || target.paymentAttachedToOtherOrder || !viewer.isOwner)
  const [action, setAction] = useState<MarketPassReviewAction | null>(actions.length === 1 ? actions[0] : null)
  const [note, setNote] = useState('')
  const [mulNo, setMulNo] = useState(target?.mulNo ?? '')
  const [paidAt, setPaidAt] = useState('')
  const [var1Confirmed, setVar1Confirmed] = useState(false)
  const [consoleResult, setConsoleResult] = useState<MarketPassConsoleResult | null>(cancelledFixed ? 'cancelled' : null)
  const [method, setMethod] = useState<MarketPassExternalMethod | null>(cancelledFixed ? 'provider_admin_cancel' : null)
  const [submitting, setSubmitting] = useState(false)

  const adminInputPath = action === 'paid_confirmed' && target !== null && target.paidFeedbackAt === null
  const methods = consoleResult ? marketPassAllowedMethods(consoleResult) : []
  const canSubmit = target !== null && action !== null && note.trim().length > 0 && !submitting
    && (!adminInputPath || (/^[0-9]{1,40}$/.test(mulNo.trim()) && paidAt !== '' && var1Confirmed))
    && (action !== 'cancel_handled' || (consoleResult !== null && method !== null && methods.includes(method)))

  const submit = async () => {
    if (!target || !action || !canSubmit) return
    setSubmitting(true)
    try {
      const result = await postMoneyAction(`/api/admin/passes/orders/${target.orderUuid}/review`, {
        action,
        note: note.trim(),
        ...(adminInputPath ? { mulNo: mulNo.trim(), paidAt: new Date(paidAt).toISOString(), var1Confirmed } : {}),
        ...(action === 'cancel_handled' && consoleResult && method ? { consoleResult, externalMethod: method } : {}),
      })
      if (reportMoneyResult(result, '주문 수동 확인을 기록했어요.')) {
        onClose()
        router.refresh()
      }
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <Dialog open={target !== null} onOpenChange={(next) => (!next && !submitting ? onClose() : undefined)}>
      <DialogContent className="max-h-[calc(100dvh-2rem)] max-w-[calc(100vw-2rem)] overflow-y-auto sm:max-w-[560px]">
        <DialogHeader>
          <DialogTitle>주문 수동 확인 — {target?.orderId}</DialogTitle>
          <DialogDescription>
            {target ? `${formatWon(target.amount)} · 사유 ${target.failureCode ?? '-'}` : null}
            {target?.observedPaidAmount !== null && target?.observedPaidAmount !== undefined ? ` · 관측 금액 ${formatWon(target.observedPaidAmount)}` : null}
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-4 text-sm">
          {!viewer.isOwner ? <AdminNotice kind="info">직원이 처리하면 대표에게 알림이 가요.</AdminNotice> : null}
          <fieldset className="space-y-2">
            <legend className="text-sm font-medium">동작</legend>
            <RadioGroup value={action ?? ''} onValueChange={(value) => setAction(value as MarketPassReviewAction)} className="grid gap-2">
              {actions.map((value) => (
                <Label key={value} htmlFor={`pass-review-${value}`} className="flex min-h-11 cursor-pointer items-center gap-2 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-3 font-normal">
                  <RadioGroupItem id={`pass-review-${value}`} value={value} />
                  {MARKET_PASS_REVIEW_ACTION_LABELS[value]}
                </Label>
              ))}
            </RadioGroup>
          </fieldset>
          {adminInputPath ? (
            <div className="space-y-3 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-3">
              <AdminNotice kind="warning">통보로 확인되지 않은 결제예요. 페이앱 콘솔에서 결제번호(mul_no)·결제 시각·주문번호(var1)를 대조한 뒤 넣어 주세요.</AdminNotice>
              <div className="space-y-1.5">
                <Label htmlFor="pass-review-mul-no">mul_no</Label>
                <Input id="pass-review-mul-no" value={mulNo} inputMode="numeric" maxLength={40} onChange={(event) => setMulNo(event.target.value)} className="min-h-11" />
              </div>
              <div className="space-y-1.5">
                <Label htmlFor="pass-review-paid-at">결제 시각(한국 시간)</Label>
                <Input id="pass-review-paid-at" type="datetime-local" value={paidAt} onChange={(event) => setPaidAt(event.target.value)} className="min-h-11" />
              </div>
              <label className="flex items-start gap-2 text-sm text-[var(--studio-text)]">
                <Checkbox checked={var1Confirmed} onCheckedChange={(checked) => setVar1Confirmed(checked === true)} className="mt-0.5" />
                페이앱 콘솔에서 이 결제의 주문번호(var1)가 이 주문({target?.orderId})과 같음을 확인했어요.
              </label>
            </div>
          ) : null}
          {action === 'cancel_handled' ? (
            <div className="space-y-3">
              {cancelledFixed ? <AdminNotice kind="info">&lsquo;콘솔에서 취소됨 + 콘솔에서 취소&rsquo;로만 닫을 수 있어요.</AdminNotice> : null}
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
                    <Label key={value} htmlFor={`pass-review-console-${value}`} className="flex min-h-11 cursor-pointer items-center gap-2 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-3 font-normal">
                      <RadioGroupItem id={`pass-review-console-${value}`} value={value} disabled={cancelledFixed && value !== 'cancelled'} />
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
                      <Label key={value} htmlFor={`pass-review-method-${value}`} className="flex min-h-11 cursor-pointer items-center gap-2 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-3 font-normal">
                        <RadioGroupItem id={`pass-review-method-${value}`} value={value} />
                        {MARKET_PASS_EXTERNAL_METHOD_LABELS[value]}
                      </Label>
                    ))}
                  </RadioGroup>
                </fieldset>
              ) : null}
            </div>
          ) : null}
          <div className="space-y-1.5">
            <Label htmlFor="pass-review-note">사유</Label>
            <Textarea id="pass-review-note" value={note} maxLength={REVIEW_NOTE_MAX} rows={2} onChange={(event) => setNote(event.target.value)} />
          </div>
        </div>
        <DialogFooter className="gap-2">
          <Button type="button" variant="brandOutline" className="min-h-11" onClick={onClose} disabled={submitting}>닫기</Button>
          <Button type="button" variant="brand" className="min-h-11" onClick={() => void submit()} disabled={!canSubmit}>
            {submitting ? '기록하는 중…' : '확인'}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}

// 대표 [탈퇴 보류 닫기]: 방법별 상태 가드는 DB 가 본다. 같은 창에서 다시 눌러도 작업 키가 같아 한 번만 닫힌다.
function MoneyWithdrawnCloseDialog({ target, onClose }: { target: MarketPassAdminManualReviewOrder | null; onClose: () => void }) {
  const router = useRouter()
  const [method, setMethod] = useState<MarketPassExternalMethod | null>(null)
  const [note, setNote] = useState('')
  const [operationKey] = useState(() => crypto.randomUUID())
  const [submitting, setSubmitting] = useState(false)
  const canSubmit = target !== null && method !== null && note.trim().length > 0 && !submitting

  const submit = async () => {
    if (!target || !method || !canSubmit) return
    setSubmitting(true)
    try {
      const result = await postMoneyAction(`/api/admin/passes/orders/${target.orderUuid}/withdrawn-close`, { externalMethod: method, note: note.trim(), operationKey })
      if (reportMoneyResult(result, '탈퇴 보류 주문을 닫았어요.')) {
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
          <DialogTitle>탈퇴 보류 닫기 — {target?.orderId}</DialogTitle>
          <DialogDescription>
            탈퇴한 회원의 늦은 결제 주문을 닫아요. 승인취소로 이미 돈이 돌아간 주문은 계좌이체로 닫을 수 없어요(이중 환불 방지).
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-4 text-sm">
          <fieldset className="space-y-2">
            <legend className="text-sm font-medium">돌려준 방법</legend>
            <RadioGroup value={method ?? ''} onValueChange={(value) => setMethod(value as MarketPassExternalMethod)} className="grid gap-2">
              {MARKET_PASS_EXTERNAL_METHODS.map((value) => (
                <Label key={value} htmlFor={`pass-close-method-${value}`} className="flex min-h-11 cursor-pointer items-center gap-2 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-3 font-normal">
                  <RadioGroupItem id={`pass-close-method-${value}`} value={value} />
                  {MARKET_PASS_EXTERNAL_METHOD_LABELS[value]}
                </Label>
              ))}
            </RadioGroup>
          </fieldset>
          <div className="space-y-1.5">
            <Label htmlFor="pass-close-note">처리 메모</Label>
            <Textarea id="pass-close-note" value={note} maxLength={CLOSE_NOTE_MAX} rows={3} onChange={(event) => setNote(event.target.value)} />
          </div>
        </div>
        <DialogFooter className="gap-2">
          <Button type="button" variant="brandOutline" className="min-h-11" onClick={onClose} disabled={submitting}>닫기</Button>
          <Button type="button" variant="adminDanger" className="min-h-11" onClick={() => void submit()} disabled={!canSubmit}>
            {submitting ? '닫는 중…' : '탈퇴 보류 닫기'}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
