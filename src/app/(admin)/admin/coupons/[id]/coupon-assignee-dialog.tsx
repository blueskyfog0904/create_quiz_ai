'use client'

import { useEffect, useState } from 'react'
import { useRouter } from 'next/navigation'
import { toast } from 'sonner'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Button } from '@/components/ui/button'
import { Label } from '@/components/ui/label'
import { Textarea } from '@/components/ui/textarea'
import { COUPON_REASON_MAX } from '@/lib/coupon-admin'
import type { CouponAssigneeOption, CouponDistributionRow } from '@/lib/coupon-admin-server'
import { CouponAssigneeFields, EMPTY_ASSIGNEE_DRAFT, readAssigneeDraft, type CouponAssigneeDraft } from './coupon-assignee-fields'

interface CouponAssigneeDialogProps {
  couponId: string
  // 바꿀 배포(닫혀 있으면 null)
  distribution: CouponDistributionRow | null
  onClose: () => void
  assigneeOptions: CouponAssigneeOption[] | null
}

function draftOf(distribution: CouponDistributionRow | null): CouponAssigneeDraft {
  if (distribution?.assigneeAdminId) return { mode: 'admin', adminId: distribution.assigneeAdminId, name: '' }
  if (distribution?.assigneeName) return { mode: 'name', adminId: '', name: distribution.assigneeName }
  return EMPTY_ASSIGNEE_DRAFT
}

// [담당 바꾸기](계획 7-2·5-3-1): 지금 판 번호를 함께 보내고, 다른 관리자가 먼저 바꿨으면(REVISION_CONFLICT) 안내 뒤 목록을 다시 읽는다.
// 사유는 선택. 바꿀 수 있는지는 DB 가 다시 판정한다(실행자 본인·manage·대표).
export function CouponAssigneeDialog({ couponId, distribution, onClose, assigneeOptions }: CouponAssigneeDialogProps) {
  const router = useRouter()
  const [draft, setDraft] = useState<CouponAssigneeDraft>(EMPTY_ASSIGNEE_DRAFT)
  const [reason, setReason] = useState('')
  const [submitting, setSubmitting] = useState(false)

  useEffect(() => {
    setDraft(draftOf(distribution))
    setReason('')
  }, [distribution])

  const read = readAssigneeDraft(draft)

  const submit = async () => {
    if (!distribution || read.problem || submitting) return
    setSubmitting(true)
    try {
      const response = await fetch(`/api/admin/coupons/${couponId}/distributions/${distribution.id}/assignee`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ expectedRevision: distribution.assignmentRevision, assignee: read.value, reason: reason.trim() || undefined }),
      })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) {
        if (result?.code === 'COUPON_ASSIGNMENT_REVISION_CONFLICT') {
          toast.error(result.error)
          onClose()
          router.refresh()
          return
        }
        throw new Error(result?.error ?? '담당을 바꾸지 못했습니다.')
      }
      toast.success(result.already ? '이미 같은 담당입니다.' : '담당을 바꿨습니다. 이전 값은 배정 이력에 남습니다.')
      onClose()
      router.refresh()
    } catch (error) {
      toast.error(error instanceof Error ? error.message : '담당을 바꾸지 못했습니다.')
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <Dialog open={distribution !== null} onOpenChange={(next) => (!next && !submitting ? onClose() : undefined)}>
      <DialogContent className="max-h-[calc(100dvh-2rem)] max-w-[calc(100vw-2rem)] overflow-y-auto sm:max-w-[480px]">
        <DialogHeader>
          <DialogTitle>담당 바꾸기</DialogTitle>
          <DialogDescription>가져간 계정(로그인 ID)은 바뀌지 않습니다. 바꾼 기록과 이전 값은 배정 이력·작업 기록에 남습니다.</DialogDescription>
        </DialogHeader>
        <div className="space-y-4 text-sm">
          <CouponAssigneeFields idPrefix="coupon-assign" draft={draft} onChange={setDraft} options={assigneeOptions} disabled={submitting} />
          <div className="space-y-1.5">
            <Label htmlFor="coupon-assign-reason">사유(선택)</Label>
            <Textarea id="coupon-assign-reason" value={reason} maxLength={COUPON_REASON_MAX} rows={2} onChange={(event) => setReason(event.target.value)} />
          </div>
          {read.problem && draft.mode !== 'none' ? <p className="text-xs text-[var(--admin-tone-danger-text)]">{read.problem}</p> : null}
        </div>
        <DialogFooter className="gap-2">
          <Button type="button" variant="brandOutline" className="min-h-11" onClick={onClose} disabled={submitting}>취소</Button>
          <Button type="button" variant="brand" className="min-h-11" onClick={() => void submit()} disabled={Boolean(read.problem) || submitting}>
            {submitting ? '저장 중…' : '담당 저장'}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
