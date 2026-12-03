'use client'

import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { COUPON_ASSIGNEE_NAME_MAX, couponAssigneeNameProblem, type CouponAssigneeInput } from '@/lib/coupon-admin'
import type { CouponAssigneeOption } from '@/lib/coupon-admin-server'

// 담당(배정) 입력 칸(가져가기·담당 바꾸기 대화상자 공통 — 2026-12-03 대표 답 Q5, 계획 7-2).
// 세 가지 중 하나: 지정 안 함 / 관리자 계정(활성 관리자 로그인 ID 목록) / 이름 직접 입력(1~40자, 개인정보 금지 안내).
export type CouponAssigneeMode = 'none' | 'admin' | 'name'

export interface CouponAssigneeDraft {
  mode: CouponAssigneeMode
  adminId: string
  name: string
}

export const EMPTY_ASSIGNEE_DRAFT: CouponAssigneeDraft = { mode: 'none', adminId: '', name: '' }

// 입력 → route 값. 고르지 않았거나 이름이 틀리면 problem 을 돌려준다.
export function readAssigneeDraft(draft: CouponAssigneeDraft): { value: CouponAssigneeInput; problem: string | null } {
  if (draft.mode === 'admin') {
    return draft.adminId ? { value: { type: 'admin', adminId: draft.adminId }, problem: null } : { value: null, problem: '담당 관리자 계정을 골라 주세요.' }
  }
  if (draft.mode === 'name') {
    const problem = couponAssigneeNameProblem(draft.name)
    return problem ? { value: null, problem } : { value: { type: 'name', name: draft.name.trim() }, problem: null }
  }
  return { value: null, problem: null }
}

interface CouponAssigneeFieldsProps {
  idPrefix: string
  draft: CouponAssigneeDraft
  onChange: (draft: CouponAssigneeDraft) => void
  // null: 목록을 읽지 못함(계정 선택을 막고 이름 입력·지정 안 함만)
  options: CouponAssigneeOption[] | null
  disabled?: boolean
}

export function CouponAssigneeFields({ idPrefix, draft, onChange, options, disabled }: CouponAssigneeFieldsProps) {
  const nameProblem = draft.mode === 'name' && draft.name ? couponAssigneeNameProblem(draft.name) : null
  return (
    <fieldset className="space-y-2" disabled={disabled}>
      <legend className="text-sm font-medium">담당(배정) <span className="text-xs font-normal text-[var(--studio-muted)]">— 선택</span></legend>
      <RadioGroup
        value={draft.mode}
        onValueChange={(value) => onChange({ ...draft, mode: value as CouponAssigneeMode })}
        className="grid gap-1 sm:grid-cols-3"
      >
        {([
          ['none', '지정 안 함'],
          ['admin', '관리자 계정'],
          ['name', '이름 직접 입력'],
        ] as const).map(([value, label]) => (
          <Label key={value} htmlFor={`${idPrefix}-assignee-${value}`} className="flex min-h-11 cursor-pointer items-center gap-2 font-normal">
            <RadioGroupItem id={`${idPrefix}-assignee-${value}`} value={value} disabled={value === 'admin' && !options} />
            {label}
          </Label>
        ))}
      </RadioGroup>

      {draft.mode === 'admin' ? (
        options && options.length > 0 ? (
          <Select value={draft.adminId} onValueChange={(adminId) => onChange({ ...draft, adminId })}>
            <SelectTrigger className="min-h-11 w-full" aria-label="담당 관리자 계정"><SelectValue placeholder="관리자 계정 고르기" /></SelectTrigger>
            <SelectContent>
              {options.map((option) => <SelectItem key={option.id} value={option.id}>{option.login}</SelectItem>)}
            </SelectContent>
          </Select>
        ) : (
          <p className="text-xs text-[var(--admin-tone-danger-text)]">관리자 계정 목록을 읽지 못했습니다. 이름 직접 입력이나 지정 안 함을 골라 주세요.</p>
        )
      ) : null}

      {draft.mode === 'name' ? (
        <div className="space-y-1">
          <Input
            id={`${idPrefix}-assignee-name`}
            aria-label="담당 이름"
            value={draft.name}
            maxLength={COUPON_ASSIGNEE_NAME_MAX}
            onChange={(event) => onChange({ ...draft, name: event.target.value })}
            className="min-h-11"
            aria-invalid={Boolean(nameProblem)}
            aria-describedby={`${idPrefix}-assignee-name-help`}
          />
          <p id={`${idPrefix}-assignee-name-help`} className="text-xs text-[var(--studio-muted)]">
            이름·별칭만 적어 주세요 — 전화번호·계좌 같은 개인정보는 적지 마세요. ({draft.name.trim().length}/{COUPON_ASSIGNEE_NAME_MAX}자)
          </p>
          {nameProblem ? <p className="text-xs text-[var(--admin-tone-danger-text)]">{nameProblem}</p> : null}
        </div>
      ) : null}

      <p className="text-xs text-[var(--studio-muted)]">담당은 표시용이에요 — 번호를 다시 볼 수 있는 사람은 가져간 계정뿐이에요.</p>
    </fieldset>
  )
}
