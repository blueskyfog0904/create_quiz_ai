'use client'

import { useState } from 'react'
import { useRouter } from 'next/navigation'
import { toast } from 'sonner'
import { useAdminConfirm } from '@/components/admin/kit/admin-confirm-dialog'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { AdminSaveBar, countChangedFields } from '@/components/admin/kit/admin-save-bar'
import { Button } from '@/components/ui/button'
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Switch } from '@/components/ui/switch'
import { Textarea } from '@/components/ui/textarea'
import { formatCount, formatWon } from '@/lib/admin-format'
import type { MarketPassPolicy } from '@/lib/market-pass'
import { MARKET_PASS_ADMIN_REASON_MAX, parseReminderDaysInput } from '@/lib/market-pass-admin'

const CARD_CLASS = 'rounded-[var(--studio-radius-card)] border-[var(--studio-border)] shadow-none'

interface PassSettingsTabProps {
  // null: 설정이 없거나 형식이 틀림
  policy: MarketPassPolicy | null
  canManage: boolean
  isOwner: boolean
  // 발송 키·발신 주소 환경변수가 있는지(이메일 켜기 가능 표시)
  emailConfigured: boolean
}

type PolicyDraft = {
  dailyDownloadLimit: string
  reminderDaysBefore: string
  maxPriceWon: string
  openToMembers: boolean
  emailEnabled: boolean
}

const draftOf = (policy: MarketPassPolicy): PolicyDraft => ({
  dailyDownloadLimit: String(policy.dailyDownloadLimit),
  reminderDaysBefore: policy.reminderDaysBefore.join(', '),
  maxPriceWon: String(policy.maxPriceWon),
  openToMembers: policy.openToMembers,
  emailEnabled: policy.emailEnabled,
})

const toInteger = (text: string): number | null => (/^\d+$/.test(text.trim()) ? Number(text.trim()) : null)

// 11-3 탭 '설정'(market_pass_policy). 하루 상한·알림 일수는 passes.manage, 가격 상한·회원 공개·이메일 켜기는 대표만(입력도 대표에게만 보인다 —
// DB 도 PASS_POLICY_OWNER_ONLY 로 거절). 환불 일수는 읽기 전용(약관 개정과 함께). 가격 상한을 올리면 결제 한도 확인 창을 거친다.
export function PassSettingsTab({ policy, canManage, isOwner, emailConfigured }: PassSettingsTabProps) {
  const router = useRouter()
  const { ask, dialog } = useAdminConfirm()
  const [editing, setEditing] = useState(false)
  const [draft, setDraft] = useState<PolicyDraft | null>(null)
  const [reason, setReason] = useState('')
  const [saving, setSaving] = useState(false)
  const [saveError, setSaveError] = useState<string | null>(null)

  if (!policy) {
    return (
      <Card className={CARD_CLASS}>
        <CardHeader className="pb-2"><CardTitle className="text-base">회원권 설정</CardTitle></CardHeader>
        <CardContent>
          <AdminNotice kind="error" title="설정을 읽지 못했습니다">
            설정이 없거나 형식이 틀립니다. 이 상태에서는 회원권 주문·다운로드가 멈춥니다. 개발 담당자에게 알려 주세요.
          </AdminNotice>
        </CardContent>
      </Card>
    )
  }

  const base = draftOf(policy)
  const current = draft ?? base
  const dailyDownloadLimit = toInteger(current.dailyDownloadLimit)
  const reminderDays = parseReminderDaysInput(current.reminderDaysBefore)
  const maxPriceWon = toInteger(current.maxPriceWon)
  const problems: string[] = []
  if (editing) {
    if (dailyDownloadLimit === null) problems.push('하루 상한은 정수로 적어 주세요.')
    if (reminderDays === null) problems.push('알림 일수는 정수를 쉼표로 나눠 적어 주세요(비우면 알림 없음).')
    if (isOwner && maxPriceWon === null) problems.push('가격 상한은 원 단위 정수로 적어 주세요.')
  }

  const save = async () => {
    if (problems.length > 0 || dailyDownloadLimit === null || reminderDays === null) {
      toast.error(problems[0] ?? '설정 값을 확인해 주세요.')
      return
    }
    if (!reason.trim()) {
      toast.error('변경 사유를 적어 주세요.')
      return
    }
    // 대표가 가격 상한을 올릴 때: 결제 한도 확인(계획 5-8 — DB 도 확인 없이는 PASS_POLICY_PROVIDER_LIMIT_UNCONFIRMED)
    const raisingMax = isOwner && maxPriceWon !== null && maxPriceWon > policy.maxPriceWon
    if (raisingMax) {
      const ok = await ask({
        title: '가격 상한 올리기',
        description: '페이앱·카드사 결제 한도를 확인하지 않았으면 결제가 실패할 수 있어요. 페이앱·카드사 결제 한도를 확인했나요?',
        impacts: [
          { label: '지금 상한', value: formatWon(policy.maxPriceWon) },
          { label: '새 상한', value: formatWon(maxPriceWon), emphasis: true },
        ],
        confirmLabel: '한도를 확인했어요',
      })
      if (!ok) return
    }
    setSaving(true)
    setSaveError(null)
    try {
      const value = isOwner
        ? { dailyDownloadLimit, reminderDaysBefore: reminderDays, maxPriceWon, openToMembers: current.openToMembers, emailEnabled: current.emailEnabled }
        : { dailyDownloadLimit, reminderDaysBefore: reminderDays }
      const response = await fetch('/api/admin/passes/policy', {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ expectedVersion: policy.version, value, reason: reason.trim(), confirmProviderLimit: raisingMax }),
      })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) throw new Error(result?.error ?? '설정을 저장하지 못했습니다.')
      toast.success(result.already ? '바뀐 값이 없습니다.' : '회원권 설정을 저장했습니다.')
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

  const ownerSwitch = (key: 'openToMembers' | 'emailEnabled', label: string, note: string, disabled = false) => (
    <div className="flex min-h-11 items-center gap-3">
      <Switch
        id={`pass-policy-${key}`}
        checked={current[key]}
        disabled={!editing || disabled}
        onCheckedChange={(checked) => setDraft({ ...current, [key]: checked })}
      />
      <Label htmlFor={`pass-policy-${key}`} className="block font-normal">
        {label} {current[key] ? '켜짐' : '꺼짐'}
        <span className="block text-xs text-[var(--studio-muted)]">{note}</span>
      </Label>
    </div>
  )

  return (
    <Card className={CARD_CLASS}>
      <CardHeader className="pb-2"><CardTitle className="text-base">회원권 설정 <span className="text-xs font-normal text-[var(--studio-muted)]">(판 {formatCount(policy.version)})</span></CardTitle></CardHeader>
      <CardContent className="space-y-4 text-sm">
        <dl className="grid gap-3 sm:grid-cols-2">
          <div className="space-y-1">
            <dt><Label htmlFor="pass-policy-daily" className="font-normal text-[var(--studio-muted)]">하루 다운로드 상한(과목마다 따로, 개)</Label></dt>
            <dd>
              {editing ? (
                <Input id="pass-policy-daily" inputMode="numeric" value={current.dailyDownloadLimit} onChange={(event) => setDraft({ ...current, dailyDownloadLimit: event.target.value })} className="min-h-11" />
              ) : <strong>{formatCount(policy.dailyDownloadLimit, '개')}</strong>}
            </dd>
          </div>
          <div className="space-y-1">
            <dt><Label htmlFor="pass-policy-reminders" className="font-normal text-[var(--studio-muted)]">만료 알림(끝나기 며칠 전, 쉼표로 나눔)</Label></dt>
            <dd>
              {editing ? (
                <Input id="pass-policy-reminders" value={current.reminderDaysBefore} onChange={(event) => setDraft({ ...current, reminderDaysBefore: event.target.value })} className="min-h-11" />
              ) : <strong>{policy.reminderDaysBefore.length > 0 ? policy.reminderDaysBefore.map((day) => formatCount(day, '일 전')).join(', ') : '알림 없음'}</strong>}
            </dd>
          </div>
          <div className="space-y-1">
            <dt><Label htmlFor="pass-policy-max" className="font-normal text-[var(--studio-muted)]">가격 상한(대표만 바꿈)</Label></dt>
            <dd>
              {editing && isOwner ? (
                <Input id="pass-policy-max" inputMode="numeric" value={current.maxPriceWon} onChange={(event) => setDraft({ ...current, maxPriceWon: event.target.value })} className="min-h-11" />
              ) : <strong>{formatWon(policy.maxPriceWon)}</strong>}
            </dd>
          </div>
          <div className="space-y-1">
            <dt className="text-[var(--studio-muted)]">환불 일수(읽기 전용)</dt>
            <dd><strong>{formatCount(policy.refundDays, '일')}</strong> <span className="text-xs text-[var(--studio-muted)]">— 약관 개정과 함께 바꿉니다.</span></dd>
          </div>
        </dl>

        {isOwner ? (
          <div className="space-y-2">
            {ownerSwitch('openToMembers', '회원 공개', '끄면 일반 회원에게 회원권 화면·마이페이지 메뉴가 보이지 않고, 관리자 계정만 보고 주문할 수 있습니다(시험 기간). 켜기는 대표만 합니다. 헤더 메뉴 링크는 회원 헤더 상단 메뉴 설정에서 따로 추가합니다.')}
            {ownerSwitch(
              'emailEnabled',
              '만료 알림 이메일',
              emailConfigured
                ? '개인정보처리방침 개정 시행 뒤에만 켜요. 켜기는 대표만 합니다.'
                : '발송 키(환경변수)가 없어 켤 수 없습니다. 개인정보처리방침 개정 시행 뒤에만 켜요.',
              !emailConfigured && !policy.emailEnabled,
            )}
          </div>
        ) : (
          <p className="text-xs text-[var(--studio-muted)]">
            회원 공개 {policy.openToMembers ? '켜짐' : '꺼짐'} · 만료 알림 이메일 {policy.emailEnabled ? '켜짐' : '꺼짐'} — 가격 상한·회원 공개·이메일 켜기는 대표만 바꿉니다.
          </p>
        )}

        {editing ? (
          <div className="space-y-3">
            {problems.length > 0 ? (
              <ul className="list-disc space-y-0.5 pl-5 text-xs text-[var(--admin-tone-danger-text)]" aria-live="polite">
                {problems.map((problem) => <li key={problem}>{problem}</li>)}
              </ul>
            ) : null}
            <div className="space-y-1.5">
              <Label htmlFor="pass-policy-reason">변경 사유(작업 기록에 남음)</Label>
              <Textarea id="pass-policy-reason" value={reason} maxLength={MARKET_PASS_ADMIN_REASON_MAX} rows={2} onChange={(event) => setReason(event.target.value)} />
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
              applyNote="저장하면 다음 주문·다운로드·알림부터 적용됩니다."
              onSave={() => void save()}
              saveDisabled={saving || problems.length > 0 || !reason.trim()}
            />
          </div>
        ) : canManage ? (
          <Button type="button" variant="adminTable" className="min-h-11" onClick={() => { setDraft(base); setEditing(true) }}>변경</Button>
        ) : (
          <p className="text-xs text-[var(--studio-muted)]">설정을 바꾸려면 &lsquo;회원권 상품·설정·문구 변경&rsquo; 권한이 있어야 합니다.</p>
        )}
        {dialog}
      </CardContent>
    </Card>
  )
}
