'use client'

import { useEffect, useState } from 'react'
import { toast } from 'sonner'
import { Button } from '@/components/ui/button'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Input } from '@/components/ui/input'
import { Textarea } from '@/components/ui/textarea'
import { useAdminConfirm } from '@/components/admin/kit/admin-confirm-dialog'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { formatMarketRefundLastDay } from '@/lib/market-refund-rules'
import {
  marketDownloadDeadlineOfLastDay,
  marketDownloadExtensionAddedDays,
  minMarketDownloadExtensionLastDay,
} from '@/lib/admin-market-download-extension'
import type { AdminMarketOrder } from '@/lib/admin-orders-server'
import { formatDateTime } from './orders-client'

// 28번(계획 6-3): 관리자 [기한 다시 열기]. 주문의 다운로드 기한만 고른 날의 24시(한국 시간)로 늦춘다.
// 권한(refunds.market)·본인 주문·직원 한도·낙관적 잠금·기한 없는 주문 거절은 DB 함수가 최종 판정한다 — 화면은 보여 주고 한 번 더 확인받는다.
// 늦춘 기한은 이 화면으로 되돌릴 수 없으므로(DB 가 앞당기기를 막는다) 저장 전에 지금 기한 → 새 기한을 한 번 더 보인다.

const SELECT_CLASS = 'w-full rounded-[var(--studio-radius-control)] border border-[var(--studio-control-border)] bg-[var(--studio-surface)] px-3 py-2'

export interface MarketDownloadExtensionTarget {
  order: AdminMarketOrder
  // 고를 수 있는 가장 이른 날(지금 기한의 다음 날과 오늘 중 늦은 날 — 창을 연 때 계산)
  minLastDay: string
}

// 창을 열 때 부른다(시각을 읽으므로 그리는 중이 아니라 버튼 처리에서 계산한다). 기한 없는 주문은 대상이 아니다.
export function buildMarketDownloadExtensionTarget(order: AdminMarketOrder): MarketDownloadExtensionTarget | null {
  const expiresAt = order.downloadPeriod.expiresAt
  if (!expiresAt) return null
  return { order, minLastDay: minMarketDownloadExtensionLastDay(expiresAt, new Date()) }
}

interface MarketDownloadExtensionDialogProps {
  target: MarketDownloadExtensionTarget | null
  onClose: () => void
  onDone: () => void
}

export function MarketDownloadExtensionDialog({ target, onClose, onDone }: MarketDownloadExtensionDialogProps) {
  const [newLastDay, setNewLastDay] = useState('')
  const [reason, setReason] = useState('')
  const [ticketId, setTicketId] = useState('')
  // 연결할 1:1 문의(선택): 예외 환불 창과 같은 조회로 그 회원의 문의 목록을 읽는다. 읽지 못하면 고르는 칸만 숨긴다.
  const [tickets, setTickets] = useState<Array<{ id: string; subject: string; createdAt: string }>>([])
  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState<string | null>(null)
  // DB 가 알려 준 이 계정의 한도(가장 늦게 고를 수 있는 날)
  const [maxLastDay, setMaxLastDay] = useState<string | null>(null)
  const { ask, dialog: confirmDialog } = useAdminConfirm()

  const orderId = target?.order.id ?? null
  useEffect(() => {
    if (!orderId) return
    let cancelled = false
    setNewLastDay('')
    setReason('')
    setTicketId('')
    setTickets([])
    setError(null)
    setMaxLastDay(null)
    fetch(`/api/admin/market/orders/${orderId}/exception-refund`)
      .then((response) => response.json().then((result) => ({ response, result })))
      .then(({ response, result }) => {
        if (cancelled || !response.ok || !result?.success || !Array.isArray(result.data?.tickets)) return
        setTickets((result.data.tickets as Array<{ id: string; subject: string; createdAt: string }>)
          .map((ticket) => ({ id: ticket.id, subject: ticket.subject, createdAt: ticket.createdAt })))
      })
      .catch(() => undefined)
    return () => { cancelled = true }
  }, [orderId])

  const period = target?.order.downloadPeriod ?? null
  const started = Boolean(period?.firstAt)
  // 대표가 아닌 계정이 한 번에 늘릴 수 있는 폭(그 주문에 고정된 값): 받은 주문이면 받은 뒤 일수, 받지 않은 주문이면 보관 일수
  const staffLimitDays = started ? period?.afterDays : period?.holdDays
  const ready = Boolean(target && newLastDay && newLastDay >= target.minLastDay && reason.trim().length >= 5)

  const submit = async () => {
    if (!target || !period?.expiresAt || !ready || submitting) return
    const addedDays = marketDownloadExtensionAddedDays(period.expiresAt, newLastDay)
    const confirmed = await ask({
      title: '다운로드 기한을 다시 열까요?',
      description: '늦춘 기한은 이 화면으로 되돌릴 수 없습니다. 날짜를 다시 확인해 주세요.',
      impacts: [
        { label: '지금 기한', value: formatMarketRefundLastDay(period.expiresAt) },
        { label: '새 기한', value: formatMarketRefundLastDay(marketDownloadDeadlineOfLastDay(newLastDay)), emphasis: true },
        { label: '늘어나는 기간', value: `${addedDays}일`, emphasis: true },
      ],
      confirmLabel: '기한 다시 열기',
    })
    if (!confirmed) return
    setSubmitting(true)
    setError(null)
    try {
      const response = await fetch(`/api/admin/market/orders/${target.order.id}/download-extension`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          expectedExpiresAt: period.expiresAt,
          newLastDay,
          reason: reason.trim(),
          supportTicketId: ticketId || null,
        }),
      })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) {
        // 한도를 넘으면 DB 가 이 계정이 고를 수 있는 가장 늦은 날을 알려 준다.
        const max = result?.code === 'LIMIT_EXCEEDED' && typeof result.details?.max_last_day === 'string' ? result.details.max_last_day : null
        if (max) setMaxLastDay(max)
        throw new Error(result?.error ?? '기한을 다시 열지 못했습니다.')
      }
      toast.success(result.message ?? '다운로드 기한을 다시 열었습니다.')
      onDone()
    } catch (submitError) {
      const message = submitError instanceof Error ? submitError.message : '기한을 다시 열지 못했습니다.'
      setError(message)
      toast.error(message)
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <Dialog open={target !== null} onOpenChange={(open) => !open && !submitting && onClose()}>
      <DialogContent className="max-h-[calc(100dvh-2rem)] overflow-y-auto sm:max-w-lg">
        <DialogHeader>
          <DialogTitle>기한 다시 열기</DialogTitle>
          <DialogDescription>
            이 주문의 다운로드 기한을 고른 날의 24시(한국 시간)까지로 늦춥니다. 늦추기만 할 수 있고, 저장한 뒤에는 되돌릴 수 없습니다.
          </DialogDescription>
        </DialogHeader>

        {target && period?.expiresAt ? (
          <div className="space-y-4 text-sm">
            <p>
              <strong>{target.order.item?.title ?? '-'}</strong> · 지금 기한 {formatMarketRefundLastDay(period.expiresAt)}
              {period.expired ? ' (끝남)' : ''} · {started ? '받은 주문' : '아직 받지 않은 주문'}
            </p>
            <AdminNotice kind="info">
              {started
                ? '고른 날까지 다시 받을 수 있습니다.'
                : `아직 받지 않은 주문입니다. 고른 날까지 처음 받을 수 있고, 회원이 처음 받으면 그날부터 ${period.afterDays ?? '-'}일 동안 다시 받을 수 있습니다(고른 날보다 일찍 끝날 수 있습니다). 환불 기간은 늘어나지 않으며, 받으면 단순 변심 환불 대상에서 빠집니다.`}
            </AdminNotice>

            <label className="block">
              <span className="font-medium text-[var(--studio-ink)]">받을 수 있는 마지막 날(한국 날짜)</span>
              <Input
                type="date"
                value={newLastDay}
                min={target.minLastDay}
                max={maxLastDay ?? undefined}
                onChange={(event) => setNewLastDay(event.target.value)}
              />
              <span className="mt-1 block text-xs text-[var(--studio-muted)]">
                지금 기한과 오늘보다 뒤의 날을 고릅니다.
                {typeof staffLimitDays === 'number' ? ` 대표가 아닌 계정은 한 번에 오늘부터 ${staffLimitDays}일 뒤까지 고를 수 있습니다.` : ''}
                {maxLastDay ? ` 이 계정이 고를 수 있는 가장 늦은 날은 ${formatMarketRefundLastDay(marketDownloadDeadlineOfLastDay(maxLastDay))}입니다.` : ''}
              </span>
            </label>

            {tickets.length > 0 ? (
              <label className="block">
                <span className="font-medium text-[var(--studio-ink)]">1:1 문의(선택)</span>
                <select className={SELECT_CLASS} value={ticketId} onChange={(event) => setTicketId(event.target.value)}>
                  <option value="">연결 안 함</option>
                  {tickets.map((ticket) => (
                    <option key={ticket.id} value={ticket.id}>{ticket.subject} · {formatDateTime(ticket.createdAt)}</option>
                  ))}
                </select>
              </label>
            ) : null}

            <label className="block">
              <span className="font-medium text-[var(--studio-ink)]">사유(필수, 5자 이상 — 작업 기록에 남음)</span>
              <Textarea data-admin-pii="" value={reason} onChange={(event) => setReason(event.target.value)} rows={3} maxLength={1000} />
            </label>

            {error ? <AdminNotice kind="error">{error}</AdminNotice> : null}
          </div>
        ) : null}

        <DialogFooter className="justify-center gap-2">
          <Button variant="brandOutline" onClick={onClose} disabled={submitting}>취소</Button>
          <Button variant="brand" onClick={() => void submit()} disabled={submitting || !ready}>
            {submitting ? '처리 중...' : '저장'}
          </Button>
        </DialogFooter>
        {confirmDialog}
      </DialogContent>
    </Dialog>
  )
}
