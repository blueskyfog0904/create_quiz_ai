'use client'

import { useState } from 'react'
import Link from 'next/link'
import { useRouter } from 'next/navigation'
import { toast } from 'sonner'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { AdminSaveBar, countChangedFields } from '@/components/admin/kit/admin-save-bar'
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card'
import { Label } from '@/components/ui/label'
import { Textarea } from '@/components/ui/textarea'
import { formatCount } from '@/lib/admin-format'
import type { MarketPassAdminProduct, MarketPassPolicy } from '@/lib/market-pass'
import {
  MARKET_PASS_CONTENT_EMAIL_GROUP,
  MARKET_PASS_CONTENT_GROUP_ADMIN_LABELS,
  isMarketPassContentListPath,
} from '@/lib/market-pass-admin'
import {
  MARKET_PASS_CONTENT_GROUPS,
  MARKET_PASS_CONTENT_KEYS,
  MARKET_PASS_CONTENT_PLACEHOLDERS,
  fillMarketPassText,
  type MarketPassContent,
  type MarketPassContentListPath,
  type MarketPassContentTextPath,
  type MarketPassContentValues,
} from '@/lib/market-pass-content'

const CARD_CLASS = 'rounded-[var(--studio-radius-card)] border-[var(--studio-border)] shadow-none'

interface PassContentTabProps {
  // null: 문구가 없거나 형식이 틀림(편집 불가)
  content: MarketPassContent | null
  canManage: boolean
  // email.* 저장은 대표만(DB 도 PASS_CONTENT_EMAIL_OWNER_ONLY)
  isOwner: boolean
  // 미리보기 값(첫 상품·설정 — 화면 코드에 예시 값을 두지 않는다)
  previewProduct: MarketPassAdminProduct | null
  policy: MarketPassPolicy | null
}

const pathsOf = (group: (typeof MARKET_PASS_CONTENT_GROUPS)[number]) =>
  (MARKET_PASS_CONTENT_KEYS[group] as readonly string[]).map((key) => `${group}.${key}`)

// 문구 값 → 편집 칸(목록 칸은 한 줄에 하나)
function draftOf(content: MarketPassContent): Record<string, string> {
  const draft: Record<string, string> = {}
  for (const group of MARKET_PASS_CONTENT_GROUPS) {
    for (const path of pathsOf(group)) {
      draft[path] = isMarketPassContentListPath(path)
        ? (content.lists[path as MarketPassContentListPath] ?? []).join('\n')
        : content.texts[path as MarketPassContentTextPath] ?? ''
    }
  }
  return draft
}

// 11-4 탭 '회원 문구'(market_pass_content — 초안, 대표가 클라이언트와 정해 여기서 고친다). 판 번호로 동시 저장을 막는다.
export function PassContentTab({ content, canManage, isOwner, previewProduct, policy }: PassContentTabProps) {
  const router = useRouter()
  const [draft, setDraft] = useState<Record<string, string> | null>(() => (content ? draftOf(content) : null))
  const [saving, setSaving] = useState(false)
  const [saveError, setSaveError] = useState<string | null>(null)

  if (!content || !draft) {
    return (
      <Card className={CARD_CLASS}>
        <CardHeader className="pb-2"><CardTitle className="text-base">회원 문구</CardTitle></CardHeader>
        <CardContent>
          <AdminNotice kind="error" title="문구를 읽지 못했습니다">문구가 없거나 형식이 틀립니다. 이 상태에서는 회원 화면의 회원권 글이 비어 보입니다. 개발 담당자에게 알려 주세요.</AdminNotice>
        </CardContent>
      </Card>
    )
  }

  const base = draftOf(content)
  const previewValues: MarketPassContentValues = {
    ...(previewProduct ? { '{과목}': previewProduct.subjectLabel, '{가격}': previewProduct.price, '{기간}': previewProduct.durationDays } : {}),
    ...(policy ? { '{하루상한}': policy.dailyDownloadLimit, '{환불기간}': policy.refundDays } : {}),
  }
  const editableGroup = (group: string) => canManage && (group !== MARKET_PASS_CONTENT_EMAIL_GROUP || isOwner)

  const save = async () => {
    setSaving(true)
    setSaveError(null)
    try {
      const texts: Record<string, string> = {}
      const lists: Record<string, string[]> = {}
      for (const group of MARKET_PASS_CONTENT_GROUPS) {
        // 대표가 아니면 email 묶음은 보내지 않는다(route 가 지금 저장된 값을 그대로 넣는다)
        if (!editableGroup(group)) continue
        for (const path of pathsOf(group)) {
          if (isMarketPassContentListPath(path)) lists[path] = draft[path].split('\n')
          else texts[path] = draft[path]
        }
      }
      const response = await fetch('/api/admin/passes/content', {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ expectedVersion: content.version, texts, lists }),
      })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) throw new Error(result?.error ?? '문구를 저장하지 못했습니다.')
      toast.success(result.already ? '바뀐 문구가 없습니다.' : '회원 문구를 저장했습니다.')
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
      <CardHeader className="pb-2"><CardTitle className="text-base">회원 문구 <span className="text-xs font-normal text-[var(--studio-muted)]">(판 {formatCount(content.version)})</span></CardTitle></CardHeader>
      <CardContent className="space-y-5 text-sm">
        <AdminNotice kind="info">
          문구는 초안입니다. 과목 이름은 글자로 쓰지 말고 {'{과목}'}으로 쓰세요(한 문구를 모든 과목이 같이 씁니다). 자리표시: {MARKET_PASS_CONTENT_PLACEHOLDERS.join(' ')}.
          목록 칸(주의 사항·결제 전 고지 항목)은 한 줄에 하나씩 적습니다. 비운 칸은 회원 화면에 글 없이 보입니다.
          만료·환불 사이트 알림 문구는 <Link href="/admin/notifications" className="underline underline-offset-2">알림 화면</Link>에서 고칩니다.
        </AdminNotice>
        {MARKET_PASS_CONTENT_GROUPS.map((group) => (
          <details key={group} className="min-w-0 rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] p-3">
            <summary className="cursor-pointer font-semibold">{MARKET_PASS_CONTENT_GROUP_ADMIN_LABELS[group]}</summary>
            <div className="mt-3 space-y-3">
              {group === MARKET_PASS_CONTENT_EMAIL_GROUP && !isOwner ? (
                <p className="text-xs text-[var(--studio-muted)]">이메일 문구는 대표만 바꿀 수 있습니다(읽기 전용).</p>
              ) : null}
              {pathsOf(group).map((path) => {
                const value = draft[path]
                const list = isMarketPassContentListPath(path)
                return (
                  <div key={path} className="space-y-1">
                    <Label htmlFor={`pass-content-${path}`} className="block break-all font-normal text-[var(--studio-muted)]">
                      {path}{list ? ' (한 줄에 하나)' : ''}
                    </Label>
                    <Textarea
                      id={`pass-content-${path}`}
                      value={value}
                      rows={list ? 4 : 2}
                      readOnly={!editableGroup(group)}
                      onChange={(event) => setDraft({ ...draft, [path]: list ? event.target.value : event.target.value.replace(/\n/g, ' ') })}
                    />
                    {value.includes('{') ? (
                      <p className="whitespace-pre-line text-xs text-[var(--studio-muted)]">미리보기: {fillMarketPassText(value, previewValues)}</p>
                    ) : null}
                  </div>
                )
              })}
            </div>
          </details>
        ))}
        {canManage ? (
          <>
            {!isOwner ? <AdminNotice kind="warning">저장하면 대표에게 알림이 가요(바꾼 묶음 이름이 함께 갑니다).</AdminNotice> : null}
            <AdminSaveBar
              variant="inline"
              dirtyCount={countChangedFields(draft, base)}
              status={saving ? 'saving' : saveError ? 'error' : 'idle'}
              errorMessage={saveError}
              applyNote="저장하면 회원 화면에 바로 보입니다. 다른 관리자가 먼저 저장했으면 새로고침 뒤 다시 고쳐 주세요."
              onSave={() => void save()}
              saveDisabled={saving || countChangedFields(draft, base) === 0}
            />
          </>
        ) : (
          <p className="text-xs text-[var(--studio-muted)]">문구를 고치려면 &lsquo;회원권 상품·설정·문구 변경&rsquo; 권한이 있어야 합니다.</p>
        )}
      </CardContent>
    </Card>
  )
}
