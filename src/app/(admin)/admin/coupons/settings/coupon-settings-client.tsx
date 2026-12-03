'use client'

import { useState } from 'react'
import { useRouter } from 'next/navigation'
import { toast } from 'sonner'
import { Button } from '@/components/ui/button'
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Switch } from '@/components/ui/switch'
import { Textarea } from '@/components/ui/textarea'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { AdminSaveBar, countChangedFields } from '@/components/admin/kit/admin-save-bar'
import { formatCount, formatKstFull } from '@/lib/admin-format'
import {
  COUPON_POLICY_LABELS,
  COUPON_POLICY_NUMBER_KEYS,
  COUPON_REASON_MAX,
  validateCouponPolicyInput,
  type CouponPolicy,
  type CouponPolicyNumberKey,
} from '@/lib/coupon-admin'
import {
  COUPON_CONTENT_ALLOWED_PLACEHOLDERS,
  COUPON_CONTENT_GROUPS,
  COUPON_CONTENT_KEYS,
  COUPON_CONTENT_MAX_LENGTH,
  fillCouponText,
  validateCouponContent,
  type CouponContent,
  type CouponContentGroup,
} from '@/lib/coupon-content'

const CARD_CLASS = 'rounded-[var(--studio-radius-card)] border-[var(--studio-border)] shadow-none'

type PolicyDraft = Record<CouponPolicyNumberKey | 'redeemEnabled', string>

function draftOf(policy: CouponPolicy): PolicyDraft {
  const draft = { redeemEnabled: policy.redeemEnabled ? 'true' : 'false' } as PolicyDraft
  for (const key of COUPON_POLICY_NUMBER_KEYS) draft[key] = String(policy[key])
  return draft
}

interface CouponPolicyCardProps {
  policy: CouponPolicy | null
  lastChange: { login: string | null; at: string } | null
  // 대표 또는 coupons.limits.manage(2026-12-03 대표 답 Q7). 그 밖은 읽기 전용.
  canEdit: boolean
  isOwner: boolean
}

// 상한·회원 입력 스위치(coupon_policy). 저장은 사유 필수·판 번호 대조. 직원이 저장하면 DB 가 같은 거래에서 대표에게 알린다(5-9).
export function CouponPolicyCard({ policy, lastChange, canEdit, isOwner }: CouponPolicyCardProps) {
  const router = useRouter()
  const [editing, setEditing] = useState(false)
  const [draft, setDraft] = useState<PolicyDraft | null>(null)
  const [reason, setReason] = useState('')
  const [saving, setSaving] = useState(false)
  const [saveError, setSaveError] = useState<string | null>(null)

  if (!policy) {
    return (
      <Card className={CARD_CLASS}>
        <CardHeader className="pb-2"><CardTitle className="text-base">쿠폰 상한·회원 입력</CardTitle></CardHeader>
        <CardContent>
          <AdminNotice kind="error" title="상한 설정을 읽지 못했습니다">
            설정이 없거나 형식이 틀립니다. 이 상태에서는 쿠폰 만들기·가져가기·회원 받기가 멈추고, 중지·회수는 그대로 됩니다. 개발 담당자에게 알려 주세요.
          </AdminNotice>
        </CardContent>
      </Card>
    )
  }

  const base = draftOf(policy)
  const current = draft ?? base
  const numbers = Object.fromEntries(COUPON_POLICY_NUMBER_KEYS.map((key) => [key, Number(current[key])])) as Record<CouponPolicyNumberKey, number>
  const problems = editing ? validateCouponPolicyInput(numbers) : []

  const save = async () => {
    if (problems.length > 0) {
      toast.error(problems[0])
      return
    }
    if (!reason.trim()) {
      toast.error('변경 사유를 적어 주세요.')
      return
    }
    setSaving(true)
    setSaveError(null)
    try {
      const response = await fetch('/api/admin/coupons/policy', {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ expectedVersion: policy.version, value: { ...numbers, redeemEnabled: current.redeemEnabled === 'true' }, reason: reason.trim() }),
      })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) throw new Error(result?.error ?? '설정을 저장하지 못했습니다.')
      toast.success(result.already ? '바뀐 값이 없습니다.' : '쿠폰 상한 설정을 저장했습니다.')
      setEditing(false)
      setDraft(null)
      setReason('')
      router.refresh()
    } catch (error) {
      const message = error instanceof Error ? error.message : '설정을 저장하지 못했습니다.'
      toast.error(message)
      setSaveError(message)
    } finally {
      setSaving(false)
    }
  }

  return (
    <Card className={CARD_CLASS}>
      <CardHeader className="pb-2"><CardTitle className="text-base">쿠폰 상한·회원 입력</CardTitle></CardHeader>
      <CardContent className="space-y-4 text-sm">
        <AdminNotice kind="info">
          &lsquo;최대 유효일수 + 충전 환불 일수 + 1&rsquo; 은 365보다 작아야 합니다. 충전 환불 일수를 늘리기 전에 이 값을 먼저 낮추세요.
          깨지면 새 쿠폰 만들기·가져가기·받기가 멈추고, 중지·회수는 그대로 돼요.
        </AdminNotice>

        <div className="flex min-h-11 items-center gap-3">
          <Switch
            id="coupon-redeem-enabled"
            checked={current.redeemEnabled === 'true'}
            disabled={!editing}
            onCheckedChange={(checked) => setDraft({ ...current, redeemEnabled: checked ? 'true' : 'false' })}
          />
          <Label htmlFor="coupon-redeem-enabled" className="block font-normal">
            회원 쿠폰 입력 {current.redeemEnabled === 'true' ? '켜짐' : '꺼짐'}
            <span className="block text-xs text-[var(--studio-muted)]">끄면 모든 회원이 바로 쿠폰을 넣지 못합니다(유출 때 전체 중지). 출시 전 켜기는 대표가 합니다.</span>
          </Label>
        </div>

        <dl className="grid gap-3 sm:grid-cols-2">
          {COUPON_POLICY_NUMBER_KEYS.map((key) => (
            <div key={key} className="space-y-1">
              <dt><Label htmlFor={`coupon-policy-${key}`} className="font-normal text-[var(--studio-muted)]">{COUPON_POLICY_LABELS[key].label} ({COUPON_POLICY_LABELS[key].unit})</Label></dt>
              <dd>
                {editing ? (
                  <Input
                    id={`coupon-policy-${key}`}
                    type="number"
                    inputMode="numeric"
                    min={1}
                    step={1}
                    value={current[key]}
                    onChange={(event) => setDraft({ ...current, [key]: event.target.value })}
                    className="min-h-11"
                  />
                ) : (
                  <strong>{formatCount(policy[key])}</strong>
                )}
              </dd>
            </div>
          ))}
        </dl>

        {editing ? (
          <div className="space-y-3">
            {problems.length > 0 ? (
              <ul className="list-disc space-y-0.5 pl-5 text-xs text-[var(--admin-tone-danger-text)]" aria-live="polite">
                {problems.map((problem) => <li key={problem}>{problem}</li>)}
              </ul>
            ) : null}
            <div className="space-y-1.5">
              <Label htmlFor="coupon-policy-reason">변경 사유(작업 기록에 남음)</Label>
              <Textarea id="coupon-policy-reason" value={reason} maxLength={COUPON_REASON_MAX} rows={2} onChange={(event) => setReason(event.target.value)} />
            </div>
            {!isOwner ? <AdminNotice kind="warning">저장하면 대표에게 알림이 가요(바꾼 값·사유가 함께 갑니다).</AdminNotice> : null}
            <div className="flex flex-wrap items-center gap-2">
              <Button type="button" variant="brandOutline" className="min-h-11" onClick={() => { setEditing(false); setDraft(null); setReason(''); setSaveError(null) }} disabled={saving}>취소</Button>
            </div>
            <AdminSaveBar
              variant="inline"
              dirtyCount={countChangedFields(current, base)}
              status={saving ? 'saving' : saveError ? 'error' : 'idle'}
              errorMessage={saveError}
              applyNote="저장하면 다음 만들기·가져가기·받기부터 적용됩니다."
              onSave={() => void save()}
              saveDisabled={saving || problems.length > 0 || !reason.trim()}
            />
          </div>
        ) : canEdit ? (
          <Button type="button" variant="adminTable" className="min-h-11" onClick={() => { setDraft(base); setEditing(true) }}>변경</Button>
        ) : (
          <p className="text-xs text-[var(--studio-muted)]">상한을 바꾸려면 대표 관리자이거나 &lsquo;쿠폰 상한 설정 변경&rsquo; 권한이 있어야 합니다.</p>
        )}

        <p className="text-xs text-[var(--studio-muted)]">
          마지막 변경: {lastChange ? `${lastChange.login ?? '–'} · ${formatKstFull(lastChange.at)}` : '없음'} · 직원 하루 내보내기 총량은 한국 시간 0시~24시, 직원 한 명이 공용 쿠폰을 만들거나 번호를 가져간 크레딧 합입니다(대표는 제한 없음).
        </p>
      </CardContent>
    </Card>
  )
}

const GROUP_LABELS: Record<CouponContentGroup, string> = {
  member: '회원 화면',
  ledger: '크레딧 내역 설명',
  admin: '관리자 안내(탈퇴 회원 현금 정산 양식)',
  errors: '회원 쿠폰 등록 실패 안내',
}

const PREVIEW_VALUES = { '{쿠폰이름}': '신규 가입', '{크레딧}': '3,000', '{만료일}': '2026-12-31', '{분}': '15' } as const

interface CouponContentCardProps {
  content: CouponContent | null
  // coupons.manage(Q7 확정 — 문구 편집 권한은 계획 그대로)
  canEdit: boolean
}

// 회원 화면 문구(coupon_content, 초안 — 대표가 클라이언트와 정해 여기서 고친다). 판 번호로 동시 저장을 막는다.
export function CouponContentCard({ content, canEdit }: CouponContentCardProps) {
  const router = useRouter()
  const [draft, setDraft] = useState<CouponContent | null>(content)
  const [saving, setSaving] = useState(false)
  const [saveError, setSaveError] = useState<string | null>(null)

  if (!content || !draft) {
    return (
      <Card className={CARD_CLASS}>
        <CardHeader className="pb-2"><CardTitle className="text-base">회원 화면 문구</CardTitle></CardHeader>
        <CardContent>
          <AdminNotice kind="error" title="문구를 읽지 못했습니다">문구가 없거나 형식이 틀립니다. 이 상태에서는 회원 화면의 쿠폰 등록 칸이 숨겨집니다.</AdminNotice>
        </CardContent>
      </Card>
    )
  }

  const flat = (value: CouponContent) => Object.fromEntries(COUPON_CONTENT_GROUPS.flatMap((group) => COUPON_CONTENT_KEYS[group].map((key) => [`${group}.${key}`, (value[group] as Record<string, string>)[key]])))
  const problems = validateCouponContent(draft)
  const setText = (group: CouponContentGroup, key: string, text: string) => {
    setDraft({ ...draft, [group]: { ...(draft[group] as Record<string, string>), [key]: text } } as CouponContent)
  }

  const save = async () => {
    if (problems.length > 0) {
      toast.error(`문구를 확인해 주세요: ${problems[0]}`)
      return
    }
    setSaving(true)
    setSaveError(null)
    try {
      const { revision, ...value } = draft
      const response = await fetch('/api/admin/coupons/content', {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ expectedRevision: revision, value }),
      })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) throw new Error(result?.error ?? '문구를 저장하지 못했습니다.')
      toast.success('회원 화면 문구를 저장했습니다.')
      router.refresh()
    } catch (error) {
      const message = error instanceof Error ? error.message : '문구를 저장하지 못했습니다.'
      toast.error(message)
      setSaveError(message)
    } finally {
      setSaving(false)
    }
  }

  return (
    <Card className={CARD_CLASS}>
      <CardHeader className="pb-2"><CardTitle className="text-base">회원 화면 문구 <span className="text-xs font-normal text-[var(--studio-muted)]">(판 {formatCount(content.revision)})</span></CardTitle></CardHeader>
      <CardContent className="space-y-5 text-sm">
        <p className="text-xs text-[var(--studio-muted)]">
          문구는 초안입니다. {'{쿠폰이름}'}·{'{크레딧}'}·{'{만료일}'}·{'{분}'} 자리표시는 정해진 문구에만 쓸 수 있고, 한 줄 {formatCount(COUPON_CONTENT_MAX_LENGTH, '자')} 이내입니다.
        </p>
        {COUPON_CONTENT_GROUPS.map((group) => (
          <fieldset key={group} className="min-w-0 space-y-3">
            <legend className="font-semibold">{GROUP_LABELS[group]}</legend>
            {COUPON_CONTENT_KEYS[group].map((key) => {
              const path = `${group}.${key}`
              const text = (draft[group] as Record<string, string>)[key]
              const allowed = COUPON_CONTENT_ALLOWED_PLACEHOLDERS[path] ?? []
              return (
                <div key={path} className="space-y-1">
                  <Label htmlFor={`coupon-content-${path}`} className="block break-all font-normal text-[var(--studio-muted)]">
                    {path}{allowed.length > 0 ? ` — 자리표시 ${allowed.join(' ')}` : ''}
                  </Label>
                  <Textarea
                    id={`coupon-content-${path}`}
                    value={text}
                    rows={2}
                    readOnly={!canEdit}
                    onChange={(event) => setText(group, key, event.target.value.replace(/\n/g, ' '))}
                  />
                  {allowed.length > 0 ? <p className="text-xs text-[var(--studio-muted)]">미리보기: {fillCouponText(text, PREVIEW_VALUES)}</p> : null}
                </div>
              )
            })}
          </fieldset>
        ))}
        {canEdit ? (
          <>
            {problems.length > 0 ? (
              <ul className="list-disc space-y-0.5 pl-5 text-xs text-[var(--admin-tone-danger-text)]" aria-live="polite">
                {problems.slice(0, 5).map((problem) => <li key={problem}>{problem}</li>)}
              </ul>
            ) : null}
            <AdminSaveBar
              variant="inline"
              dirtyCount={countChangedFields(flat(draft), flat(content))}
              status={saving ? 'saving' : saveError ? 'error' : 'idle'}
              errorMessage={saveError}
              applyNote="저장하면 회원 화면에 바로 보입니다. 다른 관리자가 먼저 저장했으면 새로고침 뒤 다시 고쳐 주세요."
              onSave={() => void save()}
              saveDisabled={saving || problems.length > 0}
            />
          </>
        ) : (
          <p className="text-xs text-[var(--studio-muted)]">문구를 고치려면 &lsquo;쿠폰 발급·관리&rsquo; 권한이 있어야 합니다.</p>
        )}
      </CardContent>
    </Card>
  )
}
