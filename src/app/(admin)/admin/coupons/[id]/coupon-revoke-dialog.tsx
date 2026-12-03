'use client'

import { useEffect, useState } from 'react'
import { useRouter } from 'next/navigation'
import { toast } from 'sonner'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Button } from '@/components/ui/button'
import { Label } from '@/components/ui/label'
import { Textarea } from '@/components/ui/textarea'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { formatCount, formatCredits } from '@/lib/admin-format'
import { COUPON_REASON_MAX } from '@/lib/coupon-admin'

export interface CouponRevokeTarget {
  // null = 쿠폰 전체(중지 상태에서만), 아니면 그 지급 1건
  redemptionId: string | null
  label: string
}

interface RevokePreview {
  redemptions: number
  credits: number
  recoverable: number
  recoverableReissued: number
  expired: number
  unrecoverable: number
  batchSize: number
  rounds: number
}

interface CouponRevokeDialogProps {
  couponId: string
  target: CouponRevokeTarget | null
  onClose: () => void
}

// 지급분 회수 확인(계획 7-2·5-8). 열 때 미리보기(preview_coupon_revoke — 잠그지 않는 예상 값)를 읽고, 사유는 회원 알림에 그대로 보인다는 안내를 둔다.
// 한 번에 coupon_policy.revokeBatchSize 건씩 — 남으면 '남은 N건 — 다시 누르세요'(멱등 키는 회차마다 새로).
export function CouponRevokeDialog({ couponId, target, onClose }: CouponRevokeDialogProps) {
  const router = useRouter()
  const [preview, setPreview] = useState<RevokePreview | null>(null)
  const [previewError, setPreviewError] = useState<string | null>(null)
  const [reason, setReason] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [remaining, setRemaining] = useState<number | null>(null)

  useEffect(() => {
    if (!target) return
    let cancelled = false
    setPreview(null)
    setPreviewError(null)
    setReason('')
    setRemaining(null)
    const query = target.redemptionId ? `?redemptionId=${encodeURIComponent(target.redemptionId)}` : ''
    fetch(`/api/admin/coupons/${couponId}/revoke/preview${query}`, { cache: 'no-store' })
      .then(async (response) => {
        const result = await response.json().catch(() => null)
        if (cancelled) return
        if (!response.ok || !result?.success) setPreviewError(result?.error ?? '회수 예상 값을 읽지 못했습니다.')
        else setPreview(result.preview)
      })
      .catch(() => {
        if (!cancelled) setPreviewError('회수 예상 값을 읽지 못했습니다.')
      })
    return () => {
      cancelled = true
    }
  }, [couponId, target])

  const submit = async () => {
    if (!target || !reason.trim() || submitting) return
    setSubmitting(true)
    try {
      const response = await fetch(`/api/admin/coupons/${couponId}/revoke`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ redemptionId: target.redemptionId, reason: reason.trim(), idempotencyKey: crypto.randomUUID() }),
      })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) throw new Error(result?.error ?? '회수하지 못했습니다.')
      const summary = `회수 ${formatCredits(result.revoked)} · 회수 못 함(사용·소멸) ${formatCredits(result.unrecoverable)} · 만료 ${formatCredits(result.expired)}`
      if (result.notificationFailed > 0) toast.warning(`회원 ${formatCount(result.notificationFailed, '명')}에게 회수 알림을 보내지 못했습니다. 회수는 끝났습니다.`)
      if (result.partial) {
        setRemaining(result.remaining)
        toast.success(`${summary}. 남은 ${formatCount(result.remaining, '건')} — 다시 누르세요.`)
      } else {
        toast.success(`${summary}.`)
        onClose()
      }
      router.refresh()
    } catch (error) {
      toast.error(error instanceof Error ? error.message : '회수하지 못했습니다.')
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <Dialog open={target !== null} onOpenChange={(next) => (!next && !submitting ? onClose() : undefined)}>
      <DialogContent className="max-h-[calc(100dvh-2rem)] max-w-[calc(100vw-2rem)] overflow-y-auto sm:max-w-[520px]">
        <DialogHeader>
          <DialogTitle>지급분 회수 — {target?.label}</DialogTitle>
          <DialogDescription>
            아직 안 쓴 쿠폰 크레딧과 그 쿠폰으로 산 자료를 환불받아 다시 받은 크레딧까지 회수합니다. 이미 쓰거나 소멸한 몫은 회수할 수 없고, 회수는 되돌릴 수 없습니다.
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-3 text-sm">
          {previewError ? <AdminNotice kind="error">{previewError}</AdminNotice> : null}
          {!preview && !previewError ? <p className="text-[var(--studio-muted)]" role="status">회수 예상 값을 읽는 중…</p> : null}
          {preview ? (
            <dl className="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-3">
              <dt className="text-[var(--studio-muted)]">대상 지급</dt><dd>{formatCount(preview.redemptions, '건')} · {formatCredits(preview.credits)}</dd>
              <dt className="text-[var(--studio-muted)]">회수 예상</dt><dd><strong>{formatCredits(preview.recoverable)}</strong> (자료 환불 재지급분 {formatCredits(preview.recoverableReissued)} 포함)</dd>
              <dt className="text-[var(--studio-muted)]">회수 못 함</dt><dd>이미 쓰거나 소멸한 {formatCredits(preview.unrecoverable)} · 만료 {formatCredits(preview.expired)}</dd>
              {preview.rounds > 1 ? (
                <><dt className="text-[var(--studio-muted)]">회차</dt><dd>한 번에 {formatCount(preview.batchSize, '건')}씩 — {formatCount(preview.rounds, '번')} 눌러야 끝나요</dd></>
              ) : null}
            </dl>
          ) : null}
          <p className="text-xs text-[var(--studio-muted)]">예상 값이에요 — 그 사이 회원이 자료를 사면 실제 회수량이 달라질 수 있어요.</p>
          <AdminNotice kind="warning">
            회수하는 몇 초 동안 대상 회원의 자료 구매·충전 반영이 잠깐 기다려요 — 결제가 한가한 때 누르세요.
          </AdminNotice>
          {remaining !== null && remaining > 0 ? (
            <AdminNotice kind="warning" title={`남은 ${formatCount(remaining, '건')} — 다시 누르세요`}>
              회수가 끝날 때까지 쿠폰을 재개하지 마세요.
            </AdminNotice>
          ) : null}
          <div className="space-y-1.5">
            <Label htmlFor="coupon-revoke-reason">회수 사유</Label>
            <Textarea id="coupon-revoke-reason" value={reason} maxLength={COUPON_REASON_MAX} rows={2} onChange={(event) => setReason(event.target.value)} aria-describedby="coupon-revoke-reason-help" />
            <p id="coupon-revoke-reason-help" className="text-xs text-[var(--admin-tone-warning-text)]">
              적은 사유는 회원 알림에 그대로 보여요 — 내부 판단(예: 유출 의심)은 쓰지 마세요.
            </p>
          </div>
          <p className="text-xs text-[var(--studio-muted)]">
            회수 뒤 그 회원에게 MARKET_REFUND_SHORTFALL·CREDIT_REFUND_SOURCE_SKIPPED 결제 경보가 생기면 사유 &lsquo;회수된 쿠폰 크레딧&rsquo;으로 해소해 주세요(해소하지 않으면 그 회원이 탈퇴할 수 없어요).
          </p>
        </div>
        <DialogFooter className="gap-2">
          <Button type="button" variant="brandOutline" className="min-h-11" onClick={onClose} disabled={submitting}>닫기</Button>
          <Button type="button" variant="adminDanger" className="min-h-11" onClick={() => void submit()} disabled={!reason.trim() || submitting || (!preview && !previewError)}>
            {submitting ? '회수하는 중…' : remaining ? '남은 건 이어서 회수' : '회수'}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
