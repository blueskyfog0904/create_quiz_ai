'use client'

import { useEffect, useState } from 'react'
import { toast } from 'sonner'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Textarea } from '@/components/ui/textarea'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { formatCount, formatKstFull } from '@/lib/admin-format'
import { COUPON_NOTE_MAX } from '@/lib/coupon-admin'
import type { CouponAssigneeOption } from '@/lib/coupon-admin-server'
import { CouponAssigneeFields, EMPTY_ASSIGNEE_DRAFT, readAssigneeDraft, type CouponAssigneeDraft } from './coupon-assignee-fields'

export interface RevealedCouponCode {
  id: string
  code: string
}

// 내가 가져간 번호 다시 보기(작업 기록 coupon_codes_reveal 은 DB 가 남긴다). distributionId 를 주면 그 배포 안에서만.
export async function revealCouponCodes(couponId: string, distributionId: string | null): Promise<RevealedCouponCode[]> {
  const response = await fetch(`/api/admin/coupons/${couponId}/codes/reveal`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ distributionId }),
    cache: 'no-store',
  })
  const result = await response.json().catch(() => null)
  if (!response.ok || !result?.success) throw new Error(result?.error ?? '번호를 다시 보지 못했습니다.')
  return Array.isArray(result.codes) ? result.codes : []
}

interface CouponCodesResultDialogProps {
  open: boolean
  onOpenChange: (open: boolean) => void
  title: string
  couponName: string
  codes: RevealedCouponCode[]
}

// 번호 원문 결과 창(가져가기·다시 보기). [모두 복사]·[CSV 받기](브라우저에서 만듦, 서버에 저장하지 않음 — 계획 3-7 3).
export function CouponCodesResultDialog({ open, onOpenChange, title, couponName, codes }: CouponCodesResultDialogProps) {
  const copyAll = async () => {
    try {
      await navigator.clipboard.writeText(codes.map((item) => item.code).join('\n'))
      toast.success(`번호 ${formatCount(codes.length, '개')}를 복사했습니다.`)
    } catch {
      toast.error('복사하지 못했습니다. 번호를 직접 선택해 복사해 주세요.')
    }
  }
  const downloadCsv = () => {
    const csv = `﻿쿠폰,번호\n${codes.map((item) => `"${couponName.replace(/"/g, '""')}",${item.code}`).join('\n')}\n`
    const url = URL.createObjectURL(new Blob([csv], { type: 'text/csv;charset=utf-8' }))
    const link = document.createElement('a')
    link.href = url
    link.download = `coupon-codes-${codes.length}.csv`
    link.click()
    URL.revokeObjectURL(url)
  }
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-h-[calc(100dvh-2rem)] max-w-[calc(100vw-2rem)] overflow-y-auto sm:max-w-[480px]">
        <DialogHeader>
          <DialogTitle>{title}</DialogTitle>
          <DialogDescription>이 창을 닫으면 &lsquo;내 번호 다시 보기&rsquo;로만 다시 볼 수 있어요. 다른 사람에게 같은 번호를 다시 건네지 마세요.</DialogDescription>
        </DialogHeader>
        {codes.length === 0 ? (
          <AdminNotice kind="info">다시 볼 수 있는 번호가 없습니다(내가 가져간 번호 중 아직 안 쓴 것만 보입니다).</AdminNotice>
        ) : (
          <ol className="max-h-72 space-y-1 overflow-y-auto rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-3 font-mono text-sm tabular-nums" aria-label="번호 목록">
            {codes.map((item) => <li key={item.id} className="select-all">{item.code}</li>)}
          </ol>
        )}
        <DialogFooter className="gap-2">
          <Button type="button" variant="brandOutline" className="min-h-11" onClick={() => void copyAll()} disabled={codes.length === 0}>모두 복사</Button>
          <Button type="button" variant="brandOutline" className="min-h-11" onClick={downloadCsv} disabled={codes.length === 0}>CSV 받기</Button>
          <Button type="button" variant="brand" className="min-h-11" onClick={() => onOpenChange(false)}>닫기</Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}

interface CouponTakeDialogProps {
  open: boolean
  onOpenChange: (open: boolean) => void
  couponId: string
  redeemStartsAt: string
  availableCount: number
  // 한 번에 가져가는 번호 상한(설정). null 이면 표시만 생략(DB 가 판정).
  maxTake: number | null
  assigneeOptions: CouponAssigneeOption[] | null
  onTaken: (codes: RevealedCouponCode[]) => void
}

// 번호 가져가기(계획 7-2). 메모 필수(개인정보 금지 안내), 담당은 선택. 같은 키 재요청이면 원문 없이 already → '다시 보기'로 이어 부른다(5-3 2).
export function CouponTakeDialog({ open, onOpenChange, couponId, redeemStartsAt, availableCount, maxTake, assigneeOptions, onTaken }: CouponTakeDialogProps) {
  const [count, setCount] = useState('1')
  const [note, setNote] = useState('')
  const [assignee, setAssignee] = useState<CouponAssigneeDraft>(EMPTY_ASSIGNEE_DRAFT)
  const [submitting, setSubmitting] = useState(false)
  const [idempotencyKey, setIdempotencyKey] = useState('')

  useEffect(() => {
    if (!open) return
    setIdempotencyKey(crypto.randomUUID())
    setCount('1')
    setNote('')
    setAssignee(EMPTY_ASSIGNEE_DRAFT)
  }, [open])

  const countValue = Number(count)
  const assigneeRead = readAssigneeDraft(assignee)
  const problems: string[] = []
  if (!Number.isInteger(countValue) || countValue < 1) problems.push('개수를 1 이상의 정수로 적어 주세요.')
  else if (maxTake !== null && countValue > maxTake) problems.push(`한 번에 ${formatCount(maxTake, '개')}까지 가져갈 수 있습니다.`)
  else if (countValue > availableCount) problems.push(`남은 미배포 번호는 ${formatCount(availableCount, '개')}입니다.`)
  if (!note.trim()) problems.push('받는 사람·용도 메모를 적어 주세요.')
  if (assigneeRead.problem) problems.push(assigneeRead.problem)
  const startsLater = new Date(redeemStartsAt).getTime() > Date.now()

  const submit = async () => {
    if (problems.length > 0 || submitting) return
    setSubmitting(true)
    try {
      const response = await fetch(`/api/admin/coupons/${couponId}/take`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ count: countValue, note: note.trim(), assignee: assigneeRead.value, idempotencyKey }),
        cache: 'no-store',
      })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) throw new Error(result?.error ?? '번호를 가져가지 못했습니다.')
      // 응답을 못 받은 재시도(already)면 원문이 없다 — 그 배포의 번호를 '다시 보기'로 불러 보인다(작업 기록 남음).
      const codes: RevealedCouponCode[] = result.already ? await revealCouponCodes(couponId, result.distributionId ?? null) : result.codes ?? []
      setIdempotencyKey(crypto.randomUUID())
      onOpenChange(false)
      onTaken(codes)
    } catch (error) {
      toast.error(error instanceof Error ? error.message : '번호를 가져가지 못했습니다.')
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <Dialog open={open} onOpenChange={(next) => (!submitting ? onOpenChange(next) : undefined)}>
      <DialogContent className="max-h-[calc(100dvh-2rem)] max-w-[calc(100vw-2rem)] overflow-y-auto sm:max-w-[520px]">
        <DialogHeader>
          <DialogTitle>번호 가져가기</DialogTitle>
          <DialogDescription>
            아직 아무도 가져가지 않은 번호만 내 계정으로 가져옵니다. 가져간 계정(로그인 ID)과 시각은 자동으로 남고 고칠 수 없습니다.
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-4 text-sm">
          {startsLater ? <AdminNotice kind="info">사용 시작: {formatKstFull(redeemStartsAt)} — 그 전에는 회원이 넣어도 쓸 수 없어요.</AdminNotice> : null}
          <div className="space-y-1.5">
            <Label htmlFor="coupon-take-count">개수</Label>
            <Input id="coupon-take-count" type="number" inputMode="numeric" min={1} step={1} value={count} onChange={(event) => setCount(event.target.value)} className="min-h-11" />
            <p className="text-xs text-[var(--studio-muted)]">
              남은 미배포 {formatCount(availableCount, '개')}{maxTake !== null ? ` · 한 번에 최대 ${formatCount(maxTake, '개')}` : ''}. 직원은 오늘 내보내기 총량 안에서만 가져갈 수 있어요.
            </p>
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="coupon-take-note">받는 사람·용도 메모</Label>
            <Textarea id="coupon-take-note" value={note} maxLength={COUPON_NOTE_MAX} rows={2} onChange={(event) => setNote(event.target.value)} />
            <p className="text-xs text-[var(--studio-muted)]">예: 11월 설명회 참석자용. 계좌·전화 같은 개인정보는 적지 마세요. ({note.trim().length}/{COUPON_NOTE_MAX}자)</p>
          </div>
          <CouponAssigneeFields idPrefix="coupon-take" draft={assignee} onChange={setAssignee} options={assigneeOptions} disabled={submitting} />
          {problems.length > 0 && note ? (
            <ul className="list-disc space-y-0.5 pl-5 text-xs text-[var(--admin-tone-danger-text)]" aria-live="polite">
              {problems.map((problem) => <li key={problem}>{problem}</li>)}
            </ul>
          ) : null}
        </div>
        <DialogFooter className="gap-2">
          <Button type="button" variant="brandOutline" className="min-h-11" onClick={() => onOpenChange(false)} disabled={submitting}>취소</Button>
          <Button type="button" variant="brand" className="min-h-11" onClick={() => void submit()} disabled={problems.length > 0 || submitting}>
            {submitting ? '가져오는 중…' : '가져가기'}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
