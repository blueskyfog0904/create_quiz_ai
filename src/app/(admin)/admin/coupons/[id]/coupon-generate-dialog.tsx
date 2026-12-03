'use client'

import { useEffect, useState } from 'react'
import { useRouter } from 'next/navigation'
import { toast } from 'sonner'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Textarea } from '@/components/ui/textarea'
import { formatCount } from '@/lib/admin-format'
import { COUPON_REASON_MAX } from '@/lib/coupon-admin'

interface CouponGenerateDialogProps {
  open: boolean
  onOpenChange: (open: boolean) => void
  couponId: string
  // 한 번에 만드는 번호 상한(설정). null 이면 표시만 생략(DB 가 판정).
  maxBatch: number | null
}

// 1회용 번호 더 만들기(계획 5-2·7-2). 번호 원문은 보이지 않는다 — 쓰려면 '가져가기'.
export function CouponGenerateDialog({ open, onOpenChange, couponId, maxBatch }: CouponGenerateDialogProps) {
  const router = useRouter()
  const [count, setCount] = useState('')
  const [reason, setReason] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [idempotencyKey, setIdempotencyKey] = useState('')

  useEffect(() => {
    if (!open) return
    setIdempotencyKey(crypto.randomUUID())
    setCount('')
    setReason('')
  }, [open])

  const countValue = Number(count)
  const invalid = !Number.isInteger(countValue) || countValue < 1 || (maxBatch !== null && countValue > maxBatch) || !reason.trim()

  const submit = async () => {
    if (invalid || submitting) return
    setSubmitting(true)
    try {
      const response = await fetch(`/api/admin/coupons/${couponId}/codes`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ count: countValue, reason: reason.trim(), idempotencyKey }),
      })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) throw new Error(result?.error ?? '번호를 만들지 못했습니다.')
      toast.success(`번호 ${formatCount(Number(result.count), '개')}를 더 만들었습니다(미배포).`)
      setIdempotencyKey(crypto.randomUUID())
      onOpenChange(false)
      router.refresh()
    } catch (error) {
      toast.error(error instanceof Error ? error.message : '번호를 만들지 못했습니다.')
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <Dialog open={open} onOpenChange={(next) => (!submitting ? onOpenChange(next) : undefined)}>
      <DialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-[440px]">
        <DialogHeader>
          <DialogTitle>번호 더 만들기</DialogTitle>
          <DialogDescription>새 번호는 &lsquo;미배포&rsquo;로 만들어집니다. 쿠폰 1개 총 지급량 상한 안에서만 만들 수 있어요(폐기한 번호는 빠짐).</DialogDescription>
        </DialogHeader>
        <div className="space-y-4 text-sm">
          <div className="space-y-1.5">
            <Label htmlFor="coupon-generate-count">개수</Label>
            <Input id="coupon-generate-count" type="number" inputMode="numeric" min={1} step={1} value={count} onChange={(event) => setCount(event.target.value)} className="min-h-11" />
            {maxBatch !== null ? <p className="text-xs text-[var(--studio-muted)]">한 번에 최대 {formatCount(maxBatch, '개')}</p> : null}
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="coupon-generate-reason">사유(작업 기록에 남음)</Label>
            <Textarea id="coupon-generate-reason" value={reason} maxLength={COUPON_REASON_MAX} rows={2} onChange={(event) => setReason(event.target.value)} />
          </div>
        </div>
        <DialogFooter className="gap-2">
          <Button type="button" variant="brandOutline" className="min-h-11" onClick={() => onOpenChange(false)} disabled={submitting}>취소</Button>
          <Button type="button" variant="brand" className="min-h-11" onClick={() => void submit()} disabled={invalid || submitting}>
            {submitting ? '만드는 중…' : '번호 만들기'}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
