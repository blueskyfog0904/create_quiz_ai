'use client'

import { useState, type FormEvent, type ReactNode } from 'react'
import Link from 'next/link'
import { useRouter } from 'next/navigation'
import { toast } from 'sonner'
import { Copy } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card'
import { Checkbox } from '@/components/ui/checkbox'
import { Input } from '@/components/ui/input'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { AdminDataTable, type AdminDataTableColumn } from '@/components/admin/kit/admin-data-table'
import { useAdminConfirm } from '@/components/admin/kit/admin-confirm-dialog'
import { AdminFilterBar } from '@/components/admin/kit/admin-filter-bar'
import { AdminMetricCard, AdminMetricGrid } from '@/components/admin/kit/admin-metric-card'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { AdminStatusBadge } from '@/components/admin/kit/admin-status-badge'
import { AdminTableState } from '@/components/admin/kit/admin-table-state'
import { StudioListPagination } from '@/components/design-system/studio-list-pagination'
import { ADMIN_EMPTY_TEXT, formatCount, formatCredits, formatKstFull } from '@/lib/admin-format'
import { adminStatusTone } from '@/lib/admin-status-tone'
import {
  COUPON_CODE_STATUS_LABELS,
  COUPON_CODE_STATUSES,
  COUPON_DETAIL_TAB_LABELS,
  COUPON_KIND_LABELS,
  COUPON_REVOCATION_LIST_LIMIT,
  COUPON_STATUS_LABELS,
  canChangeCouponAssignee,
  couponDetailTabs,
  type CouponDetailTab,
} from '@/lib/coupon-admin'
import type {
  CouponAssigneeOption,
  CouponCodeRow,
  CouponDetail,
  CouponDistributionRow,
  CouponPageResult,
  CouponRedemptionFilters,
  CouponRedemptionRow,
  CouponRevocationRow,
} from '@/lib/coupon-admin-server'
import { updateListQuery } from '@/lib/list-pagination'
import { CouponAssigneeDialog } from './coupon-assignee-dialog'
import { CouponGenerateDialog } from './coupon-generate-dialog'
import { CouponRevokeDialog, type CouponRevokeTarget } from './coupon-revoke-dialog'
import { CouponCodesResultDialog, CouponTakeDialog, revealCouponCodes, type RevealedCouponCode } from './coupon-take-dialog'

// 탭 자료(열린 탭 하나만 서버가 읽는다). result 가 null 이면 그 탭을 읽지 못함.
export type CouponTabData =
  | { tab: 'codes'; result: (CouponPageResult<CouponCodeRow> & { status: string | null; hint: string }) | null }
  | { tab: 'redemptions'; result: (CouponPageResult<CouponRedemptionRow> & { filters: CouponRedemptionFilters; taker: string; assignee: string }) | null; emailHidden: boolean }
  | { tab: 'distributions'; result: CouponPageResult<CouponDistributionRow> | null }
  | { tab: 'revocations'; result: CouponRevocationRow[] | null }

interface CouponDetailClientProps {
  detail: CouponDetail
  tabData: CouponTabData
  viewerId: string
  canDistribute: boolean
  canManage: boolean
  isOwner: boolean
  assigneeOptions: CouponAssigneeOption[] | null
  maxTake: number | null
  maxBatch: number | null
  // 마지막 '쿠폰 전체' 회수가 끝나지 않은 지급 건 수(0 = 없음, null = 확인 불가)
  revokeBacklog: number | null
}

const ALL = 'all'
const LINK_CLASS = 'text-[var(--studio-primary)] underline-offset-2 hover:underline'
const maskHint = (hint: string) => `••••-••••-${hint}`
const orEmpty = (value: string | null | undefined) => value || ADMIN_EMPTY_TEXT

export function CouponDetailClient({
  detail,
  tabData,
  viewerId,
  canDistribute,
  canManage,
  isOwner,
  assigneeOptions,
  maxTake,
  maxBatch,
  revokeBacklog,
}: CouponDetailClientProps) {
  const router = useRouter()
  const { askReason, dialog } = useAdminConfirm()
  const [takeOpen, setTakeOpen] = useState(false)
  const [generateOpen, setGenerateOpen] = useState(false)
  const [revealed, setRevealed] = useState<{ title: string; codes: RevealedCouponCode[] } | null>(null)
  const [assigneeTarget, setAssigneeTarget] = useState<CouponDistributionRow | null>(null)
  const [revokeTarget, setRevokeTarget] = useState<CouponRevokeTarget | null>(null)
  const [selected, setSelected] = useState<string[]>([])
  const [hint, setHint] = useState(tabData.tab === 'codes' ? tabData.result?.hint ?? '' : '')
  const [busy, setBusy] = useState(false)

  const single = detail.kind === 'single_use'
  const periodEnded = detail.redeemEndsAt !== null && new Date(detail.redeemEndsAt).getTime() <= Date.now()
  const canTakeNow = detail.status === 'active' && !periodEnded

  // 탭을 바꾸면 그 탭 기본값으로. 탭 안의 필터·쪽은 서버가 정한 값(아는 키만)으로 주소를 다시 만든다.
  const tabHref = (tab: CouponDetailTab) => (tab === couponDetailTabs(detail.kind)[0] ? `/admin/coupons/${detail.id}` : `/admin/coupons/${detail.id}?tab=${tab}`)
  const currentQuery = (): Record<string, string> => {
    const base: Record<string, string> = { tab: tabData.tab }
    if (tabData.tab === 'revocations' || !tabData.result) return base
    const result = tabData.result
    Object.assign(base, { page: String(result.page), pageSize: String(result.pageSize) })
    if (tabData.tab === 'codes' && tabData.result) {
      if (tabData.result.status) base.status = tabData.result.status
      if (tabData.result.hint) base.hint = tabData.result.hint
    }
    if (tabData.tab === 'redemptions' && tabData.result) {
      if (tabData.result.taker) base.taker = tabData.result.taker
      if (tabData.result.assignee) base.assignee = tabData.result.assignee
    }
    return base
  }
  const buildHref = (changes: Record<string, string | number | null>) => {
    const next = updateListQuery(new URLSearchParams(currentQuery()).toString(), changes)
    return `/admin/coupons/${detail.id}${next ? `?${next}` : ''}`
  }

  const revealMine = async () => {
    setBusy(true)
    try {
      setRevealed({ title: '내가 가져간 번호(아직 안 쓴 것)', codes: await revealCouponCodes(detail.id, null) })
    } catch (error) {
      toast.error(error instanceof Error ? error.message : '번호를 다시 보지 못했습니다.')
    } finally {
      setBusy(false)
    }
  }

  const cancelSelected = async () => {
    const reason = await askReason({
      title: `선택한 번호 ${formatCount(selected.length, '개')} 배포 취소`,
      description: '취소한 번호는 폐기되어 다시 쓸 수도, 다시 배포할 수도 없어요. 다른 관리자가 가져간 번호는 쿠폰 발급·관리 권한이 있어야 취소됩니다.',
      reasonLabel: '사유',
      confirmLabel: '배포 취소(폐기)',
      danger: true,
    })
    if (!reason) return
    setBusy(true)
    try {
      const response = await fetch(`/api/admin/coupons/${detail.id}/codes/cancel`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ codeIds: selected, reason }),
      })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) throw new Error(result?.error ?? '배포 취소하지 못했습니다.')
      toast.success(`번호 ${formatCount(Number(result.voided), '개')}를 폐기했습니다.`)
      setSelected([])
      router.refresh()
    } catch (error) {
      toast.error(error instanceof Error ? error.message : '배포 취소하지 못했습니다.')
    } finally {
      setBusy(false)
    }
  }

  const changeStatus = async (action: 'pause' | 'resume' | 'end') => {
    const titles = { pause: '쿠폰 일시 중지', resume: '쿠폰 재개', end: '쿠폰 종료' } as const
    const descriptions = {
      pause: '중지하면 회원이 이 쿠폰 번호를 넣어도 받지 못합니다. 다시 재개할 수 있어요.',
      resume: '재개하면 회원이 다시 이 쿠폰을 받을 수 있습니다.',
      end: '종료는 되돌릴 수 없습니다. 회원이 더 받지 못하고, 번호 가져가기·더 만들기도 막힙니다. 이미 받은 크레딧은 그대로입니다(필요하면 먼저 회수).',
    } as const
    const reason = await askReason({
      title: titles[action],
      description: descriptions[action],
      reasonLabel: '사유(작업 기록에 남음)',
      confirmLabel: titles[action],
      danger: action !== 'resume',
    })
    if (!reason) return
    setBusy(true)
    try {
      const response = await fetch(`/api/admin/coupons/${detail.id}/status`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ action, reason }),
      })
      const result = await response.json().catch(() => null)
      if (!response.ok || !result?.success) throw new Error(result?.error ?? '상태를 바꾸지 못했습니다.')
      toast.success(`${titles[action]}: 처리했습니다.`)
      router.refresh()
    } catch (error) {
      toast.error(error instanceof Error ? error.message : '상태를 바꾸지 못했습니다.')
    } finally {
      setBusy(false)
    }
  }

  const copyShared = async () => {
    if (!detail.sharedCode) return
    try {
      await navigator.clipboard.writeText(detail.sharedCode)
      toast.success('공용 번호를 복사했습니다.')
    } catch {
      toast.error('복사하지 못했습니다. 번호를 직접 선택해 복사해 주세요.')
    }
  }

  // ---------------------------------------------------------------------------------------------------------
  // 요약
  // ---------------------------------------------------------------------------------------------------------
  const ownerStopped = detail.status === 'paused' && detail.statusChangedByOwner && !isOwner
  const backlogBlocksResume = revokeBacklog !== null && revokeBacklog > 0
  const summary = (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center gap-2 text-sm">
        <AdminStatusBadge label={COUPON_STATUS_LABELS[detail.status]} tone={adminStatusTone('coupon', detail.status)} />
        <span>{COUPON_KIND_LABELS[detail.kind]}</span>
        <span aria-hidden="true">·</span>
        <span>1장 {formatCredits(detail.creditsPerRedemption)}</span>
        <span aria-hidden="true">·</span>
        <span>받은 뒤 {formatCount(detail.validityDays, '일')} 동안 사용</span>
        {single ? <><span aria-hidden="true">·</span><span>{detail.onePerMember ? '회원당 1개' : '회원당 여러 개 허용'}</span></> : null}
      </div>
      <p className="text-sm text-[var(--studio-muted)]">
        사용 기간 {formatKstFull(detail.redeemStartsAt)} ~ {detail.redeemEndsAt ? formatKstFull(detail.redeemEndsAt) : '종료일 없음'} · 만든 계정 {orEmpty(detail.createdBy)} · {formatKstFull(detail.createdAt)}
      </p>

      <AdminMetricGrid>
        <AdminMetricCard title="지급 수 / 최대" value={`${formatCount(detail.redeemedCount)} / ${formatCount(detail.maxRedemptions)}`} />
        <AdminMetricCard title="지급 크레딧" value={formatCredits(detail.redeemedCredits)} help="회원 탈퇴 뒤에는 판매 보고서 숫자와 다를 수 있어요(탈퇴한 비결제 회원의 원장은 지워짐)." />
        <AdminMetricCard title="회수 크레딧" value={formatCredits(detail.revokedCredits)} />
        {single ? (
          <AdminMetricCard
            title="번호"
            value={`${formatCount(detail.codeCounts.available)} 미배포`}
            sub={`배포 ${formatCount(detail.codeCounts.distributed)} · 사용 ${formatCount(detail.codeCounts.redeemed)} · 폐기 ${formatCount(detail.codeCounts.void)}`}
          />
        ) : null}
      </AdminMetricGrid>

      {detail.notDistributedAttempts > 0 ? (
        <AdminNotice kind="warning" title={`미배포 번호 입력 시도 ${formatCount(detail.notDistributedAttempts, '건')}`}>
          아직 아무도 가져가지 않은 번호가 회원 화면에 입력됐어요. 번호가 새어 나갔거나 대입 시도일 수 있어요 — 필요하면 쿠폰을 일시 중지하고 사용 기록을 확인하세요.
        </AdminNotice>
      ) : null}
      {detail.recentFailures > 0 ? (
        <AdminNotice kind="info">최근 24시간 이 쿠폰 번호로 실패한 입력 {formatCount(detail.recentFailures, '건')}.</AdminNotice>
      ) : null}

      {detail.kind === 'shared' && detail.sharedCode ? (
        <Card className="rounded-[var(--studio-radius-card)] border-[var(--studio-border)] shadow-none">
          <CardContent className="flex flex-wrap items-center gap-3 py-4">
            <span className="text-sm text-[var(--studio-muted)]">공용 번호</span>
            <span className="select-all font-mono text-lg font-semibold tabular-nums">{detail.sharedCode}</span>
            <Button type="button" variant="brandOutline" className="min-h-11" onClick={() => void copyShared()}>
              <Copy aria-hidden="true" className="size-4" />
              복사
            </Button>
          </CardContent>
        </Card>
      ) : null}
    </div>
  )

  // ---------------------------------------------------------------------------------------------------------
  // 탭
  // ---------------------------------------------------------------------------------------------------------
  const tabs = (
    <nav aria-label="쿠폰 상세 탭" className="flex flex-wrap gap-1 border-b border-[var(--studio-border)]">
      {couponDetailTabs(detail.kind).map((tab) => (
        <Link
          key={tab}
          href={tabHref(tab)}
          aria-current={tabData.tab === tab ? 'page' : undefined}
          className={`inline-flex min-h-11 items-center border-b-2 px-3 text-sm ${tabData.tab === tab ? 'border-[var(--studio-primary)] font-semibold text-[var(--studio-ink)]' : 'border-transparent text-[var(--studio-muted)] hover:text-[var(--studio-ink)]'}`}
        >
          {COUPON_DETAIL_TAB_LABELS[tab]}
        </Link>
      ))}
    </nav>
  )

  const pagination = (result: { page: number; pageSize: number; totalCount: number }) => (
    <StudioListPagination
      page={result.page}
      pageSize={result.pageSize}
      totalCount={result.totalCount}
      onPageChange={(nextPage) => router.push(buildHref({ page: nextPage }))}
      onPageSizeChange={(nextSize) => router.push(buildHref({ pageSize: nextSize, page: 1 }))}
      getPageHref={(nextPage) => buildHref({ page: nextPage })}
    />
  )
  const loadError = (what: string) => <AdminTableState kind="error" message={`${what}을 읽지 못했습니다.`} onRetry={() => router.refresh()} />

  let tabBody: ReactNode = null
  if (tabData.tab === 'codes') {
    const result = tabData.result
    const selectable = canDistribute || canManage
    const rows = result?.rows ?? []
    const toggle = (codeId: string, checked: boolean) => setSelected((current) => (checked ? [...new Set([...current, codeId])] : current.filter((value) => value !== codeId)))
    const columns: AdminDataTableColumn<CouponCodeRow>[] = [
      ...(selectable ? [{
        key: 'select',
        header: <span className="sr-only">선택</span>,
        cell: (row: CouponCodeRow) => (row.status === 'distributed' ? (
          <span className="inline-flex min-h-11 min-w-11 items-center justify-center">
            <Checkbox aria-label={`번호 ${row.codeHint} 선택`} checked={selected.includes(row.id)} onCheckedChange={(checked) => toggle(row.id, checked === true)} />
          </span>
        ) : null),
      }] : []),
      { key: 'code', header: '번호', cell: (row) => <span className="font-mono tabular-nums">{maskHint(row.codeHint)}</span> },
      { key: 'status', header: '상태', cell: (row) => <AdminStatusBadge label={COUPON_CODE_STATUS_LABELS[row.status]} tone={adminStatusTone('couponCode', row.status)} /> },
      { key: 'assignee', header: '담당(배정)', cell: (row) => orEmpty(row.assignee) },
      { key: 'taker', header: '가져간 계정(로그인 ID)', cell: (row) => orEmpty(row.distributedBy) },
      { key: 'takenAt', header: '가져간 시각', cell: (row) => <span className="whitespace-nowrap">{formatKstFull(row.distributedAt)}</span> },
      { key: 'note', header: '배포 메모', cell: (row) => <span className="break-keep">{orEmpty(row.note)}</span> },
      { key: 'redeemedAt', header: '사용 시각', cell: (row) => <span className="whitespace-nowrap">{formatKstFull(row.redeemedAt)}</span> },
      { key: 'void', header: '폐기 사유', cell: (row) => <span className="break-keep">{orEmpty(row.voidReason)}</span> },
    ]
    const searchHint = (event: FormEvent<HTMLFormElement>) => {
      event.preventDefault()
      router.push(buildHref({ hint: hint.trim() || null, page: 1 }))
    }
    tabBody = (
      <div className="space-y-4">
        <div className="flex flex-wrap gap-2">
          {canDistribute ? (
            <>
              <Button type="button" variant="brand" className="min-h-11" onClick={() => setTakeOpen(true)} disabled={!canTakeNow || detail.codeCounts.available === 0}>번호 가져가기</Button>
              <Button type="button" variant="brandOutline" className="min-h-11" onClick={() => void revealMine()} disabled={busy}>내 번호 다시 보기</Button>
            </>
          ) : null}
          {selectable ? (
            <Button type="button" variant="adminDanger" className="min-h-11" onClick={() => void cancelSelected()} disabled={selected.length === 0 || busy}>
              선택한 번호 배포 취소{selected.length > 0 ? `(${formatCount(selected.length)})` : ''}
            </Button>
          ) : null}
          {canManage ? (
            <Button type="button" variant="brandOutline" className="min-h-11" onClick={() => setGenerateOpen(true)} disabled={detail.status === 'ended'}>번호 더 만들기</Button>
          ) : null}
        </div>
        {canDistribute && !canTakeNow ? (
          <p className="text-xs text-[var(--studio-muted)]">진행 중이고 사용 기간이 남은 쿠폰만 번호를 가져갈 수 있어요.</p>
        ) : null}
        <AdminFilterBar
          search={(
            <form onSubmit={searchHint} className="flex gap-2">
              <Input aria-label="번호 끝 4자리" placeholder="번호 끝 4자리(CS)" value={hint} maxLength={9} onChange={(event) => setHint(event.target.value)} className="min-h-11 w-44" />
              <Button type="submit" variant="adminTable" className="min-h-11">찾기</Button>
            </form>
          )}
          filters={(
            <Select value={result?.status ?? ALL} onValueChange={(value) => router.push(buildHref({ status: value === ALL ? null : value, page: 1 }))}>
              <SelectTrigger className="min-h-11 w-36" aria-label="번호 상태"><SelectValue /></SelectTrigger>
              <SelectContent>
                <SelectItem value={ALL}>모든 상태</SelectItem>
                {COUPON_CODE_STATUSES.filter((value) => value !== 'shared').map((value) => <SelectItem key={value} value={value}>{COUPON_CODE_STATUS_LABELS[value]}</SelectItem>)}
              </SelectContent>
            </Select>
          )}
          resultCount={result ? result.totalCount : undefined}
          onReset={() => router.push(buildHref({ status: null, hint: null, page: null }))}
          resetDisabled={!result?.status && !result?.hint}
        />
        <AdminDataTable
          caption="쿠폰 번호 목록"
          columns={columns}
          rows={rows}
          getRowKey={(row) => row.id}
          minWidth={960}
          state={!result ? loadError('번호 목록') : rows.length === 0 ? <AdminTableState kind="empty" message="조건에 맞는 번호가 없습니다." /> : undefined}
        />
        {result ? pagination(result) : null}
      </div>
    )
  } else if (tabData.tab === 'redemptions') {
    const result = tabData.result
    const rows = result?.rows ?? []
    const columns: AdminDataTableColumn<CouponRedemptionRow>[] = [
      {
        key: 'member',
        header: '회원',
        pii: true,
        cell: (row) => (row.withdrawn
          ? <span className="text-[var(--studio-muted)]">탈퇴 회원</span>
          : row.userId ? (
            <Link href={`/admin/users/${row.userId}`} className={`inline-flex min-h-11 items-center ${LINK_CLASS}`}>
              {row.email ?? (tabData.emailHidden ? '이메일 가림(열람 기록 실패)' : '회원 상세')}
            </Link>
          ) : ADMIN_EMPTY_TEXT),
      },
      { key: 'redeemedAt', header: '받은 시각', cell: (row) => <span className="whitespace-nowrap">{formatKstFull(row.redeemedAt)}</span> },
      { key: 'credits', header: '크레딧', numeric: true, cell: (row) => formatCredits(row.credits) },
      { key: 'expires', header: '만료', cell: (row) => <span className="whitespace-nowrap">{formatKstFull(row.expiresAt)}</span> },
      { key: 'revoked', header: '회수', cell: (row) => (row.revokedAt ? <span className="whitespace-nowrap">회수됨 {formatCredits(row.revokedCredits)}</span> : ADMIN_EMPTY_TEXT) },
      { key: 'hint', header: '번호 끝 4자리', cell: (row) => <span className="font-mono">{row.codeHint}</span> },
      ...(single ? [
        { key: 'assignee', header: '담당(배정)', cell: (row: CouponRedemptionRow) => orEmpty(row.assignee) },
        { key: 'taker', header: '가져간 계정(로그인 ID)', cell: (row: CouponRedemptionRow) => orEmpty(row.taker) },
        { key: 'note', header: '배포 메모', cell: (row: CouponRedemptionRow) => <span className="break-keep">{orEmpty(row.note)}</span> },
        { key: 'takenAt', header: '가져간 시각', cell: (row: CouponRedemptionRow) => <span className="whitespace-nowrap">{formatKstFull(row.distributedAt)}</span> },
      ] : []),
      ...(canManage ? [{
        key: 'action',
        header: '작업',
        cell: (row: CouponRedemptionRow) => (!row.revokedAt ? (
          <Button type="button" variant="adminTable" size="sm" className="min-h-11" onClick={() => setRevokeTarget({ redemptionId: row.id, label: `이 회원만(끝 4자리 ${row.codeHint})` })}>
            이 회원만 회수
          </Button>
        ) : null),
      }] : []),
    ]
    tabBody = (
      <div className="space-y-4">
        {tabData.emailHidden ? <AdminNotice kind="warning">회원 정보 열람 기록을 남기지 못해 이메일을 가렸습니다.</AdminNotice> : null}
        {single && result ? (
          <AdminFilterBar
            filters={(
              <>
                <Select value={result.taker || ALL} onValueChange={(value) => router.push(buildHref({ taker: value === ALL ? null : value, page: 1 }))}>
                  <SelectTrigger className="min-h-11 w-48" aria-label="가져간 계정"><SelectValue /></SelectTrigger>
                  <SelectContent>
                    <SelectItem value={ALL}>모든 가져간 계정</SelectItem>
                    {result.filters.takers.map((value) => <SelectItem key={value} value={value}>{value}</SelectItem>)}
                  </SelectContent>
                </Select>
                <Select value={result.assignee || ALL} onValueChange={(value) => router.push(buildHref({ assignee: value === ALL ? null : value, page: 1 }))}>
                  <SelectTrigger className="min-h-11 w-48" aria-label="담당"><SelectValue /></SelectTrigger>
                  <SelectContent>
                    <SelectItem value={ALL}>모든 담당</SelectItem>
                    {result.filters.assignees.map((value) => <SelectItem key={value} value={value}>{value}</SelectItem>)}
                  </SelectContent>
                </Select>
              </>
            )}
            resultCount={result.totalCount}
            onReset={() => router.push(buildHref({ taker: null, assignee: null, page: null }))}
            resetDisabled={!result.taker && !result.assignee}
          />
        ) : null}
        <AdminDataTable
          caption="쿠폰 사용 기록"
          columns={columns}
          rows={rows}
          getRowKey={(row) => row.id}
          minWidth={960}
          state={!result ? loadError('사용 기록') : rows.length === 0 ? <AdminTableState kind="empty" message="아직 이 쿠폰을 받은 회원이 없습니다." /> : undefined}
        />
        {result ? pagination(result) : null}
      </div>
    )
  } else if (tabData.tab === 'distributions') {
    const result = tabData.result
    const rows = result?.rows ?? []
    const columns: AdminDataTableColumn<CouponDistributionRow>[] = [
      { key: 'createdAt', header: '가져간 시각', cell: (row) => <span className="whitespace-nowrap">{formatKstFull(row.createdAt)}</span> },
      { key: 'assignee', header: '담당(배정)', cell: (row) => orEmpty(row.assignee) },
      { key: 'taker', header: '가져간 계정(로그인 ID)', cell: (row) => orEmpty(row.actorLogin) },
      { key: 'count', header: '개수', numeric: true, cell: (row) => formatCount(row.count) },
      { key: 'note', header: '배포 메모', cell: (row) => <span className="break-keep">{row.note}</span> },
      { key: 'usage', header: '사용 / 폐기 / 남은', numeric: true, cell: (row) => `${formatCount(row.redeemed)} / ${formatCount(row.voided)} / ${formatCount(row.remaining)}` },
      {
        key: 'history',
        header: '배정 이력',
        cell: (row) => (row.history.length === 0 ? ADMIN_EMPTY_TEXT : (
          <details>
            <summary className="inline-flex min-h-11 cursor-pointer items-center">이력 {formatCount(row.history.length, '건')}</summary>
            <ul className="mt-1 space-y-1 text-xs">
              {row.history.map((item) => (
                <li key={item.revision} className="break-keep">
                  {formatKstFull(item.changedAt)} · {orEmpty(item.changedBy)} · {item.before ?? '미지정'} → {item.after ?? '미지정'}{item.reason ? ` · 사유: ${item.reason}` : ''}
                </li>
              ))}
            </ul>
          </details>
        )),
      },
      {
        key: 'action',
        header: '작업',
        cell: (row) => (canChangeCouponAssignee({ actorId: row.actorId, viewerId, canDistribute, canManage }) ? (
          <Button type="button" variant="adminTable" size="sm" className="min-h-11" onClick={() => setAssigneeTarget(row)}>담당 바꾸기</Button>
        ) : null),
      },
    ]
    tabBody = (
      <div className="space-y-4">
        <AdminDataTable
          caption="쿠폰 배포 기록"
          columns={columns}
          rows={rows}
          getRowKey={(row) => row.id}
          minWidth={960}
          state={!result ? loadError('배포 기록') : rows.length === 0 ? <AdminTableState kind="empty" message="아직 아무도 번호를 가져가지 않았습니다." /> : undefined}
        />
        {result ? pagination(result) : null}
      </div>
    )
  } else {
    const rows = tabData.result ?? []
    const columns: AdminDataTableColumn<CouponRevocationRow>[] = [
      { key: 'createdAt', header: '시각', cell: (row) => <span className="whitespace-nowrap">{formatKstFull(row.createdAt)}</span> },
      { key: 'scope', header: '범위', cell: (row) => (row.scope === 'coupon' ? '쿠폰 전체' : '지급 1건') },
      { key: 'actor', header: '실행 계정', cell: (row) => orEmpty(row.actor) },
      { key: 'redemptions', header: '처리 건수', numeric: true, cell: (row) => formatCount(row.redemptions) },
      { key: 'revoked', header: '회수', numeric: true, cell: (row) => formatCredits(row.revoked) },
      { key: 'unrecoverable', header: '사용·소멸(회수 못 함)', numeric: true, cell: (row) => formatCredits(row.unrecoverable) },
      { key: 'expired', header: '만료', numeric: true, cell: (row) => formatCredits(row.expired) },
      { key: 'remaining', header: '그때 남은 건', numeric: true, cell: (row) => formatCount(row.remaining) },
      { key: 'reason', header: '사유', cell: (row) => <span className="break-keep">{row.reason}</span> },
    ]
    tabBody = (
      <div className="space-y-2">
        <AdminDataTable
          caption="쿠폰 회수 기록"
          columns={columns}
          rows={rows}
          getRowKey={(row) => row.id}
          minWidth={960}
          state={!tabData.result ? loadError('회수 기록') : rows.length === 0 ? <AdminTableState kind="empty" message="회수한 기록이 없습니다." /> : undefined}
        />
        <p className="text-xs text-[var(--studio-muted)]">최근 {formatCount(COUPON_REVOCATION_LIST_LIMIT, '건')}까지 보입니다.</p>
      </div>
    )
  }

  // ---------------------------------------------------------------------------------------------------------
  // 위험 영역(분리된 카드 — 계획 7-2·5-7)
  // ---------------------------------------------------------------------------------------------------------
  const dangerZone = canManage ? (
    <Card className="rounded-[var(--studio-radius-card)] border-[var(--admin-tone-danger-border)] shadow-none">
      <CardHeader className="pb-2">
        <CardTitle className="text-base">위험 영역</CardTitle>
      </CardHeader>
      <CardContent className="space-y-3 text-sm">
        <p className="text-[var(--studio-muted)]">
          마지막 중지·종료: {detail.statusChangedAt ? `${orEmpty(detail.statusChangedBy)} · ${formatKstFull(detail.statusChangedAt)} · ${orEmpty(detail.statusReason)}` : '없음'}
        </p>
        <p className="text-xs text-[var(--studio-muted)]">유출 대응 순서: ① 일시 중지(또는 쿠폰 설정에서 회원 입력 끄기) → ② 사용 기록 확인 → ③ 지급분 회수 → ④ 종료.</p>
        {backlogBlocksResume ? (
          <AdminNotice kind="warning" title={`회수가 끝나지 않았어요 — 남은 ${formatCount(revokeBacklog, '건')}`}>
            [지급분 회수]를 다시 눌러 남은 건을 회수한 뒤 재개하세요. 회수 중에는 재개를 막습니다.
          </AdminNotice>
        ) : null}
        {revokeBacklog === null ? <AdminNotice kind="info">회수 진행 상태를 확인하지 못했습니다. 재개 전에 회수 기록 탭을 확인하세요.</AdminNotice> : null}
        <div className="flex flex-wrap gap-2">
          {detail.status === 'active' ? (
            <Button type="button" variant="adminDanger" className="min-h-11" onClick={() => void changeStatus('pause')} disabled={busy}>일시 중지</Button>
          ) : null}
          {detail.status === 'paused' ? (
            ownerStopped ? (
              <p className="flex min-h-11 items-center text-[var(--admin-tone-warning-text)]">대표가 중지한 쿠폰 — 재개는 대표만 할 수 있어요.</p>
            ) : (
              <Button type="button" variant="brandOutline" className="min-h-11" onClick={() => void changeStatus('resume')} disabled={busy || backlogBlocksResume}>재개</Button>
            )
          ) : null}
          {detail.status !== 'ended' ? (
            <Button type="button" variant="adminDanger" className="min-h-11" onClick={() => void changeStatus('end')} disabled={busy}>종료(되돌릴 수 없음)</Button>
          ) : null}
          <Button
            type="button"
            variant="adminDanger"
            className="min-h-11"
            onClick={() => setRevokeTarget({ redemptionId: null, label: '쿠폰 전체' })}
            disabled={detail.status === 'active' || busy}
          >
            지급분 회수(쿠폰 전체)
          </Button>
        </div>
        {detail.status === 'active' ? <p className="text-xs text-[var(--studio-muted)]">쿠폰 전체 회수는 먼저 일시 중지한 뒤 할 수 있어요(회수 중 새로 받는 회원이 생기지 않게).</p> : null}
      </CardContent>
    </Card>
  ) : null

  return (
    <div className="space-y-6">
      {summary}
      <div className="space-y-4">
        {tabs}
        {tabBody}
      </div>
      {dangerZone}

      {canDistribute && single ? (
        <CouponTakeDialog
          open={takeOpen}
          onOpenChange={setTakeOpen}
          couponId={detail.id}
          redeemStartsAt={detail.redeemStartsAt}
          availableCount={detail.codeCounts.available}
          maxTake={maxTake}
          assigneeOptions={assigneeOptions}
          onTaken={(codes) => {
            setRevealed({ title: `가져간 번호 ${formatCount(codes.length, '개')}`, codes })
            router.refresh()
          }}
        />
      ) : null}
      {canManage && single ? <CouponGenerateDialog open={generateOpen} onOpenChange={setGenerateOpen} couponId={detail.id} maxBatch={maxBatch} /> : null}
      <CouponCodesResultDialog
        open={revealed !== null}
        onOpenChange={(open) => (!open ? setRevealed(null) : undefined)}
        title={revealed?.title ?? ''}
        couponName={detail.name}
        codes={revealed?.codes ?? []}
      />
      <CouponAssigneeDialog couponId={detail.id} distribution={assigneeTarget} onClose={() => setAssigneeTarget(null)} assigneeOptions={assigneeOptions} />
      {canManage ? <CouponRevokeDialog couponId={detail.id} target={revokeTarget} onClose={() => setRevokeTarget(null)} /> : null}
      {dialog}
    </div>
  )
}
