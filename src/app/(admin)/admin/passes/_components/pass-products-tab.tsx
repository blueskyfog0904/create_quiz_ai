'use client'

import { useState } from 'react'
import { useRouter } from 'next/navigation'
import { Plus } from 'lucide-react'
import { toast } from 'sonner'
import { AdminDataTable, type AdminDataTableColumn } from '@/components/admin/kit/admin-data-table'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { AdminSaveBar } from '@/components/admin/kit/admin-save-bar'
import { AdminStatusBadge } from '@/components/admin/kit/admin-status-badge'
import { AdminTableState } from '@/components/admin/kit/admin-table-state'
import { Button } from '@/components/ui/button'
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Switch } from '@/components/ui/switch'
import { Textarea } from '@/components/ui/textarea'
import { formatCount, formatKstFull, formatWon } from '@/lib/admin-format'
import type { MarketPassAdminProduct, MarketPassPolicy } from '@/lib/market-pass'
import { MARKET_PASS_ADMIN_REASON_MAX } from '@/lib/market-pass-admin'

const CARD_CLASS = 'rounded-[var(--studio-radius-card)] border-[var(--studio-border)] shadow-none'

interface PassProductsTabProps {
  // null: 목록을 읽지 못함
  products: MarketPassAdminProduct[] | null
  // 과목별 '회원권 제외' 자료 수(null: 읽지 못함)
  excludedCounts: Record<string, number> | null
  policy: MarketPassPolicy | null
  canManage: boolean
}

type ProductDraft = {
  workspaceSubject: string
  subjectLabel: string
  displayName: string
  price: string
  durationDays: string
  salesEnabled: boolean
  sortOrder: string
}

const draftOf = (product: MarketPassAdminProduct): ProductDraft => ({
  workspaceSubject: product.workspaceSubject,
  subjectLabel: product.subjectLabel,
  displayName: product.displayName,
  price: String(product.price),
  durationDays: String(product.durationDays),
  salesEnabled: product.salesEnabled,
  sortOrder: String(product.sortOrder),
})

const EMPTY_DRAFT: ProductDraft = { workspaceSubject: '', subjectLabel: '', displayName: '', price: '', durationDays: '', salesEnabled: false, sortOrder: '' }

const toInteger = (text: string): number | null => (/^-?\d+$/.test(text.trim()) ? Number(text.trim()) : null)

// 11-2 탭 '상품'(과목별). 저장은 save_market_pass_product(판 번호·작업 기록·직원 변경 시 대표 알림) — 범위 검사는 DB 가 한다.
export function PassProductsTab({ products, excludedCounts, policy, canManage }: PassProductsTabProps) {
  // 편집 중인 상품 id, 또는 'new'(새 과목 행)
  const [editing, setEditing] = useState<string | null>(null)
  const editingProduct = products?.find((product) => product.productId === editing) ?? null

  const columns: AdminDataTableColumn<MarketPassAdminProduct>[] = [
    { key: 'subject', header: '과목 코드', cell: (row) => <span className="font-mono text-xs">{row.workspaceSubject}</span> },
    { key: 'label', header: '과목 이름', cell: (row) => row.subjectLabel },
    { key: 'name', header: '표시 이름', cell: (row) => row.displayName },
    { key: 'price', header: '가격', numeric: true, cell: (row) => formatWon(row.price) },
    { key: 'days', header: '기간', numeric: true, cell: (row) => formatCount(row.durationDays, '일') },
    {
      key: 'sales',
      header: '판매',
      cell: (row) => (
        <div className="flex flex-wrap items-center gap-1">
          <AdminStatusBadge label={row.salesEnabled ? '판매 중' : '판매 안 함'} tone={row.salesEnabled ? 'success' : 'neutral'} />
          {row.salesWithoutItems ? <AdminStatusBadge label="판매 중 · 대상 0개" tone="danger" /> : null}
        </div>
      ),
    },
    {
      key: 'items',
      header: '대상 / 제외 자료',
      numeric: true,
      cell: (row) => `${formatCount(row.itemCount, '개')} / ${excludedCounts ? formatCount(excludedCounts[row.workspaceSubject] ?? 0, '개') : '확인 불가'}`,
    },
    { key: 'updated', header: '마지막 변경', cell: (row) => <span className="whitespace-nowrap">{formatKstFull(row.updatedAt)} · 판 {formatCount(row.revision)}</span> },
    ...(canManage
      ? [{
          key: 'edit',
          header: '편집',
          cell: (row: MarketPassAdminProduct) => (
            <Button type="button" variant="adminTable" onClick={() => setEditing(row.productId)} disabled={editing !== null}>편집</Button>
          ),
        }]
      : []),
  ]

  return (
    <div className="space-y-4">
      <AdminNotice kind="info">
        대상 자료는 그 과목의 공개·판매 중 자료 가운데 &lsquo;회원권 제외&rsquo;가 아닌 것입니다(상품 편집 화면에서 제외 체크). 대상 자료가 0개면 판매를 켤 수 없고,
        판매 중에 0개가 되면 판매는 그대로 두고 &lsquo;판매 중 · 대상 0개&rsquo;로 표시합니다.
      </AdminNotice>
      {policy ? <p className="text-sm text-[var(--studio-muted)]">가격 상한: <strong>{formatWon(policy.maxPriceWon)}</strong>(대표가 &lsquo;설정&rsquo; 탭에서 바꿉니다)</p> : null}

      <AdminDataTable
        caption="회원권 상품(과목별)"
        columns={columns}
        rows={products ?? []}
        getRowKey={(row) => row.productId}
        minWidth={900}
        state={!products ? (
          <AdminTableState kind="error" message="회원권 상품을 읽지 못했습니다." />
        ) : products.length === 0 ? (
          <AdminTableState kind="empty" message="아직 회원권 상품이 없습니다." />
        ) : undefined}
      />

      {canManage && editing === null ? (
        <Button type="button" variant="brandOutline" className="min-h-11" onClick={() => setEditing('new')}>
          <Plus aria-hidden="true" className="size-4" />
          새 과목 행 추가
        </Button>
      ) : null}

      {canManage && editing === 'new' ? (
        <ProductForm key="new" product={null} policy={policy} onClose={() => setEditing(null)} />
      ) : null}
      {canManage && editingProduct ? (
        <ProductForm key={editingProduct.productId} product={editingProduct} policy={policy} onClose={() => setEditing(null)} />
      ) : null}
    </div>
  )
}

interface ProductFormProps {
  // null: 새 과목 행
  product: MarketPassAdminProduct | null
  policy: MarketPassPolicy | null
  onClose: () => void
}

function ProductForm({ product, policy, onClose }: ProductFormProps) {
  const router = useRouter()
  const base = product ? draftOf(product) : EMPTY_DRAFT
  const [draft, setDraft] = useState<ProductDraft>(base)
  const [reason, setReason] = useState('')
  const [saving, setSaving] = useState(false)
  const [saveError, setSaveError] = useState<string | null>(null)
  const isNew = product === null

  const price = toInteger(draft.price)
  const durationDays = toInteger(draft.durationDays)
  const sortOrder = draft.sortOrder.trim() === '' ? null : toInteger(draft.sortOrder)
  const problems: string[] = []
  if (isNew && !draft.workspaceSubject.trim()) problems.push('과목 코드를 적어 주세요.')
  if (!draft.subjectLabel.trim()) problems.push('과목 이름을 적어 주세요.')
  if (!draft.displayName.trim()) problems.push('표시 이름을 적어 주세요.')
  if (price === null) problems.push('가격은 원 단위 정수로 적어 주세요.')
  if (durationDays === null) problems.push('기간은 일 단위 정수로 적어 주세요.')
  if (draft.sortOrder.trim() !== '' && sortOrder === null) problems.push('정렬 순서는 정수로 적어 주세요.')
  if (policy && price !== null && price > policy.maxPriceWon) problems.push(`가격이 가격 상한(${formatWon(policy.maxPriceWon)})보다 큽니다.`)
  // 판매 켜기는 대상 자료가 1개 이상일 때만(새 과목 행은 0개 — DB 도 PASS_PRODUCT_NO_ITEMS 로 거절)
  const salesBlocked = draft.salesEnabled && !(product?.salesEnabled) && (product?.itemCount ?? 0) === 0
  if (salesBlocked) problems.push('대상 자료가 0개라 판매를 켤 수 없습니다.')

  const changedKeys = (Object.keys(base) as (keyof ProductDraft)[]).filter((key) => draft[key] !== base[key])

  const save = async () => {
    if (problems.length > 0) {
      toast.error(problems[0])
      return
    }
    if (!reason.trim()) {
      toast.error('사유를 적어 주세요.')
      return
    }
    setSaving(true)
    setSaveError(null)
    try {
      const values = {
        subjectLabel: draft.subjectLabel.trim(),
        displayName: draft.displayName.trim(),
        price,
        durationDays,
        salesEnabled: draft.salesEnabled,
        ...(sortOrder === null ? {} : { sortOrder }),
      }
      const response = isNew
        ? await fetch('/api/admin/passes/products', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ values: { workspaceSubject: draft.workspaceSubject.trim(), ...values }, reason: reason.trim() }),
          })
        : await fetch(`/api/admin/passes/products/${product.productId}`, {
            method: 'PUT',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ expectedRevision: product.revision, values, reason: reason.trim() }),
          })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) throw new Error(result?.error ?? '상품을 저장하지 못했습니다.')
      toast.success(result.already ? '바뀐 값이 없습니다.' : isNew ? '새 과목 행을 추가했습니다.' : '상품을 저장했습니다.')
      onClose()
      router.refresh()
    } catch (error) {
      const message = error instanceof Error ? error.message : '상품을 저장하지 못했습니다.'
      toast.error(message)
      setSaveError(message)
    } finally {
      setSaving(false)
    }
  }

  const field = (key: 'subjectLabel' | 'displayName' | 'price' | 'durationDays' | 'sortOrder', label: string, numeric = false) => (
    <div className="space-y-1">
      <Label htmlFor={`pass-product-${key}`} className="font-normal text-[var(--studio-muted)]">{label}</Label>
      <Input
        id={`pass-product-${key}`}
        value={draft[key]}
        inputMode={numeric ? 'numeric' : undefined}
        onChange={(event) => setDraft({ ...draft, [key]: event.target.value })}
        className="min-h-11"
      />
    </div>
  )

  return (
    <Card className={CARD_CLASS}>
      <CardHeader className="pb-2">
        <CardTitle className="text-base">{isNew ? '새 과목 행 추가' : `상품 편집 — ${product.subjectLabel}(${product.workspaceSubject})`}</CardTitle>
      </CardHeader>
      <CardContent className="space-y-4 text-sm">
        {isNew ? (
          <AdminNotice kind="warning">
            새 과목 자료를 팔려면 사이트 과목 확장이 먼저 필요해요. 과목 코드는 자료의 과목 코드(workspace_subject)와 같아야 하고, 만든 뒤에는 바꿀 수 없습니다.
            대상 자료가 0개인 동안에는 판매를 켤 수 없습니다.
          </AdminNotice>
        ) : null}
        <div className="grid gap-3 sm:grid-cols-2">
          {isNew ? (
            <div className="space-y-1">
              <Label htmlFor="pass-product-workspaceSubject" className="font-normal text-[var(--studio-muted)]">과목 코드(영문 소문자로 시작)</Label>
              <Input
                id="pass-product-workspaceSubject"
                value={draft.workspaceSubject}
                onChange={(event) => setDraft({ ...draft, workspaceSubject: event.target.value })}
                className="min-h-11 font-mono"
              />
            </div>
          ) : null}
          {field('subjectLabel', '과목 이름')}
          {field('displayName', '표시 이름')}
          {field('price', `가격(원)${policy ? ` — 상한 ${formatWon(policy.maxPriceWon)}` : ''}`, true)}
          {field('durationDays', '기간(일)', true)}
          {field('sortOrder', '정렬 순서', true)}
        </div>
        <div className="flex min-h-11 items-center gap-3">
          <Switch
            id="pass-product-sales"
            checked={draft.salesEnabled}
            onCheckedChange={(checked) => setDraft({ ...draft, salesEnabled: checked })}
          />
          <Label htmlFor="pass-product-sales" className="block font-normal">
            판매 {draft.salesEnabled ? '켜짐' : '꺼짐'}
            <span className="block text-xs text-[var(--studio-muted)]">켜면 회원권 화면에서 이 과목을 살 수 있습니다(회원 공개 설정이 꺼져 있으면 관리자 계정만).</span>
          </Label>
        </div>
        {problems.length > 0 ? (
          <ul className="list-disc space-y-0.5 pl-5 text-xs text-[var(--admin-tone-danger-text)]" aria-live="polite">
            {problems.map((problem) => <li key={problem}>{problem}</li>)}
          </ul>
        ) : null}
        <div className="space-y-1.5">
          <Label htmlFor="pass-product-reason">사유(작업 기록에 남음)</Label>
          <Textarea id="pass-product-reason" value={reason} maxLength={MARKET_PASS_ADMIN_REASON_MAX} rows={2} onChange={(event) => setReason(event.target.value)} />
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <Button type="button" variant="brandOutline" className="min-h-11" onClick={onClose} disabled={saving}>취소</Button>
        </div>
        <AdminSaveBar
          variant="inline"
          dirtyCount={changedKeys.length}
          status={saving ? 'saving' : saveError ? 'error' : 'idle'}
          errorMessage={saveError}
          applyNote="저장하면 회원권 화면·다음 주문부터 적용됩니다. 직원이 저장하면 대표에게 알림이 갑니다."
          onSave={() => void save()}
          saveDisabled={saving || problems.length > 0 || !reason.trim() || changedKeys.length === 0}
        />
      </CardContent>
    </Card>
  )
}
