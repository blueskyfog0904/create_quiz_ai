'use client'

import { useEffect, useState } from 'react'
import { useRouter } from 'next/navigation'
import { toast } from 'sonner'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Button } from '@/components/ui/button'
import { Checkbox } from '@/components/ui/checkbox'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group'
import { Textarea } from '@/components/ui/textarea'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { formatCount, formatCredits } from '@/lib/admin-format'
import { COUPON_KIND_LABELS, COUPON_NAME_MAX, COUPON_REASON_MAX, couponCreateTotal, type CouponKind, type CouponPolicy } from '@/lib/coupon-admin'

interface CreateCouponDialogProps {
  open: boolean
  onOpenChange: (open: boolean) => void
  // 상한 표시(최종 판정은 DB). null 이면 설정 확인 필요 — 만들기를 막는다.
  policy: CouponPolicy | null
  isOwner: boolean
}

const toNumber = (value: string) => (value.trim() === '' ? NaN : Number(value))
// <input type="datetime-local"> 값(브라우저 시간대) → 시간대가 붙은 ISO 글. 비면 null.
const toIso = (value: string) => (value ? new Date(value).toISOString() : null)

// 쿠폰 만들기(계획 7-2). 입력 중 '총 지급량 = 1장 × 최대'와 상한을 함께 보이고 넘으면 버튼을 막는다. 최종 판정은 DB 함수(create_coupon).
export function CreateCouponDialog({ open, onOpenChange, policy, isOwner }: CreateCouponDialogProps) {
  const router = useRouter()
  const [kind, setKind] = useState<CouponKind>('shared')
  const [name, setName] = useState('')
  const [credits, setCredits] = useState('')
  const [count, setCount] = useState('')
  const [validityDays, setValidityDays] = useState('')
  const [onePerMember, setOnePerMember] = useState(true)
  const [startsAt, setStartsAt] = useState('')
  const [endsAt, setEndsAt] = useState('')
  const [reason, setReason] = useState('')
  const [submitting, setSubmitting] = useState(false)
  // 대화상자를 열 때 만든 키를 닫힐 때까지 재사용한다(응답 유실 뒤 다시 눌러도 한 번만 — 관리자 지급 대화상자와 같음).
  const [idempotencyKey, setIdempotencyKey] = useState('')

  useEffect(() => {
    if (!open) return
    setIdempotencyKey(crypto.randomUUID())
    setKind('shared')
    setName('')
    setCredits('')
    setCount('')
    setValidityDays('')
    setOnePerMember(true)
    setStartsAt('')
    setEndsAt('')
    setReason('')
  }, [open])

  const creditsValue = toNumber(credits)
  const countValue = toNumber(count)
  const validityValue = validityDays.trim() === '' ? null : toNumber(validityDays)
  const total = couponCreateTotal(creditsValue, countValue)

  const problems: string[] = []
  if (!name.trim()) problems.push('쿠폰 이름을 적어 주세요.')
  if (!Number.isInteger(creditsValue) || creditsValue < 1) problems.push('1장 크레딧을 1 이상의 정수로 적어 주세요.')
  if (!Number.isInteger(countValue) || countValue < 1) problems.push(kind === 'shared' ? '최대 인원을 1 이상의 정수로 적어 주세요.' : '번호 개수를 1 이상의 정수로 적어 주세요.')
  if (validityValue !== null && (!Number.isInteger(validityValue) || validityValue < 1)) problems.push('유효일수는 1 이상의 정수로 적어 주세요(비우면 기본값).')
  if (policy) {
    if (creditsValue > policy.maxCreditsPerRedemption) problems.push(`1장 크레딧 상한은 ${formatCredits(policy.maxCreditsPerRedemption)}입니다.`)
    if (total > policy.maxTotalCreditsPerCoupon) problems.push(`총 지급량 상한은 ${formatCredits(policy.maxTotalCreditsPerCoupon)}입니다.`)
    if (validityValue !== null && validityValue > policy.maxValidityDays) problems.push(`유효일수 상한은 ${formatCount(policy.maxValidityDays, '일')}입니다.`)
    if (kind === 'single_use' && countValue > policy.maxCodesPerBatch) problems.push(`한 번에 만드는 번호 상한은 ${formatCount(policy.maxCodesPerBatch, '개')}입니다.`)
  }
  if (startsAt && endsAt && new Date(endsAt) <= new Date(startsAt)) problems.push('사용 종료 시각은 시작 시각보다 뒤여야 합니다.')
  if (!reason.trim()) problems.push('사유를 적어 주세요.')
  const blocked = !policy || problems.length > 0 || submitting

  const submit = async () => {
    if (blocked) return
    setSubmitting(true)
    try {
      const response = await fetch('/api/admin/coupons', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          kind,
          name: name.trim(),
          credits: creditsValue,
          maxRedemptions: kind === 'shared' ? countValue : null,
          codeCount: kind === 'single_use' ? countValue : null,
          validityDays: validityValue,
          onePerMember: kind === 'shared' ? true : onePerMember,
          redeemStartsAt: toIso(startsAt),
          redeemEndsAt: toIso(endsAt),
          reason: reason.trim(),
          idempotencyKey,
        }),
      })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) throw new Error(result?.error ?? '쿠폰을 만들지 못했습니다.')
      toast.success(result.already ? '이미 만든 쿠폰입니다. 상세 화면으로 이동합니다.' : '쿠폰을 만들었습니다.')
      setIdempotencyKey(crypto.randomUUID())
      onOpenChange(false)
      router.push(`/admin/coupons/${result.couponId}`)
    } catch (error) {
      toast.error(error instanceof Error ? error.message : '쿠폰을 만들지 못했습니다.')
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <Dialog open={open} onOpenChange={(next) => (!submitting ? onOpenChange(next) : undefined)}>
      <DialogContent className="max-h-[calc(100dvh-2rem)] max-w-[calc(100vw-2rem)] overflow-y-auto sm:max-w-[560px]">
        <DialogHeader>
          <DialogTitle>쿠폰 만들기</DialogTitle>
          <DialogDescription>
            만든 뒤에는 이름·기간·인원·크레딧을 고칠 수 없습니다. 바꿔야 하면 새 쿠폰을 만들고 옛 쿠폰은 종료하세요.
          </DialogDescription>
        </DialogHeader>

        {!policy ? (
          <AdminNotice kind="error" title="쿠폰 상한 설정을 읽지 못했습니다">
            쿠폰 설정 화면에서 상한 값을 확인한 뒤 다시 시도해 주세요.
          </AdminNotice>
        ) : null}

        <div className="space-y-4 text-sm">
          <fieldset className="space-y-2">
            <legend className="font-medium">종류</legend>
            <RadioGroup value={kind} onValueChange={(value) => setKind(value as CouponKind)} className="grid gap-2 sm:grid-cols-2">
              {(['shared', 'single_use'] as const).map((value) => (
                <Label key={value} htmlFor={`coupon-kind-${value}`} className="flex min-h-11 cursor-pointer items-start gap-2 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-3 font-normal">
                  <RadioGroupItem id={`coupon-kind-${value}`} value={value} className="mt-0.5" />
                  <span>
                    <span className="block font-medium">{COUPON_KIND_LABELS[value]}</span>
                    <span className="block text-xs text-[var(--studio-muted)]">
                      {value === 'shared' ? '번호 하나를 정한 인원까지 — 회원 1명당 1번' : "번호 여러 개 — 번호마다 1번, '가져가기'를 눌러야 쓸 수 있어요"}
                    </span>
                  </span>
                </Label>
              ))}
            </RadioGroup>
          </fieldset>

          <div className="space-y-1.5">
            <Label htmlFor="coupon-name">쿠폰 이름 <span className="text-xs font-normal text-[var(--studio-muted)]">(회원에게 보이는 이름)</span></Label>
            <Input id="coupon-name" value={name} maxLength={COUPON_NAME_MAX} onChange={(event) => setName(event.target.value)} className="min-h-11" />
          </div>

          <div className="grid gap-3 sm:grid-cols-2">
            <div className="space-y-1.5">
              <Label htmlFor="coupon-credits">1장 크레딧</Label>
              <Input id="coupon-credits" type="number" inputMode="numeric" min={1} step={1} value={credits} onChange={(event) => setCredits(event.target.value)} className="min-h-11" />
              {policy ? <p className="text-xs text-[var(--studio-muted)]">상한 {formatCredits(policy.maxCreditsPerRedemption)}</p> : null}
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="coupon-count">{kind === 'shared' ? '최대 인원(명)' : '번호 개수(개)'}</Label>
              <Input id="coupon-count" type="number" inputMode="numeric" min={1} step={1} value={count} onChange={(event) => setCount(event.target.value)} className="min-h-11" />
              {policy && kind === 'single_use' ? <p className="text-xs text-[var(--studio-muted)]">한 번에 최대 {formatCount(policy.maxCodesPerBatch, '개')}</p> : null}
            </div>
          </div>

          <p className="rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] bg-[var(--studio-background)] px-3 py-2" aria-live="polite">
            총 지급량 = 1장 × {kind === 'shared' ? '최대 인원' : '번호 개수'} = <strong>{formatCredits(Number.isFinite(total) ? total : 0)}</strong>
            {policy ? <> · 상한 {formatCredits(policy.maxTotalCreditsPerCoupon)}</> : null}
            {!isOwner && kind === 'shared' && policy ? (
              <span className="mt-1 block text-xs text-[var(--studio-muted)]">
                직원이 만든 공용 쿠폰의 총 지급량은 오늘 직원 내보내기 총량({formatCredits(policy.staffDailyTotalCredits)})에 들어갑니다.
              </span>
            ) : null}
          </p>

          {kind === 'single_use' ? (
            <div className="space-y-1">
              <div className="flex min-h-11 items-center gap-2">
                <Checkbox
                  id="coupon-one-per-member"
                  checked={onePerMember}
                  disabled={!isOwner}
                  onCheckedChange={(checked) => setOnePerMember(checked === true)}
                />
                <Label htmlFor="coupon-one-per-member" className="font-normal">회원 1명당 이 쿠폰 번호는 1개만 쓸 수 있음</Label>
              </div>
              {!isOwner ? (
                <p className="text-xs text-[var(--studio-muted)]">이 칸을 끄는 것은 대표 관리자만 할 수 있습니다(한 계정에 번호를 몰아 쓰는 일을 막기 위해).</p>
              ) : null}
            </div>
          ) : null}

          <div className="space-y-1.5">
            <Label htmlFor="coupon-validity">받은 크레딧 유효일수(일)</Label>
            <Input id="coupon-validity" type="number" inputMode="numeric" min={1} step={1} value={validityDays} placeholder={policy ? String(policy.defaultValidityDays) : ''} onChange={(event) => setValidityDays(event.target.value)} className="min-h-11" />
            {policy ? (
              <p className="text-xs text-[var(--studio-muted)]">비우면 기본 {formatCount(policy.defaultValidityDays, '일')} · 최대 {formatCount(policy.maxValidityDays, '일')}. 유효기간이 짧은 크레딧부터 쓰입니다.</p>
            ) : null}
          </div>

          <div className="grid gap-3 sm:grid-cols-2">
            <div className="space-y-1.5">
              <Label htmlFor="coupon-starts">사용 시작(비우면 지금)</Label>
              <Input id="coupon-starts" type="datetime-local" value={startsAt} onChange={(event) => setStartsAt(event.target.value)} className="min-h-11" />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="coupon-ends">사용 종료(비우면 종료일 없음)</Label>
              <Input id="coupon-ends" type="datetime-local" value={endsAt} onChange={(event) => setEndsAt(event.target.value)} className="min-h-11" />
            </div>
          </div>

          <div className="space-y-1.5">
            <Label htmlFor="coupon-reason">사유(작업 기록에 남음)</Label>
            <Textarea id="coupon-reason" value={reason} maxLength={COUPON_REASON_MAX} onChange={(event) => setReason(event.target.value)} rows={2} />
          </div>

          {problems.length > 0 && (name || credits || count || reason) ? (
            <ul className="list-disc space-y-0.5 pl-5 text-xs text-[var(--admin-tone-danger-text)]" aria-live="polite">
              {problems.map((problem) => <li key={problem}>{problem}</li>)}
            </ul>
          ) : null}
        </div>

        <DialogFooter className="gap-2">
          <Button type="button" variant="brandOutline" className="min-h-11" onClick={() => onOpenChange(false)} disabled={submitting}>취소</Button>
          <Button type="button" variant="brand" className="min-h-11" onClick={() => void submit()} disabled={blocked}>
            {submitting ? '만드는 중…' : '쿠폰 만들기'}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
