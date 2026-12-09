'use client'

import { useState } from 'react'
import { useRouter } from 'next/navigation'
import { AdminDataTable, type AdminDataTableColumn } from '@/components/admin/kit/admin-data-table'
import { AdminFilterBar } from '@/components/admin/kit/admin-filter-bar'
import { AdminStatusBadge } from '@/components/admin/kit/admin-status-badge'
import { AdminTableState } from '@/components/admin/kit/admin-table-state'
import { Button } from '@/components/ui/button'
import { Checkbox } from '@/components/ui/checkbox'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { ADMIN_UNAVAILABLE, formatCount, formatKstFull, formatWon } from '@/lib/admin-format'
import { PAYMENT_ORDER_STATUS_LABELS, labelOf } from '@/lib/admin-orders'
import type { MarketPassAdminGrant, MarketPassAdminList, MarketPassAdminRequestHistory } from '@/lib/market-pass'
import {
  MARKET_PASS_ADMIN_EMAIL_SEARCH_MAX,
  MARKET_PASS_GRANT_STATUSES,
  MARKET_PASS_GRANT_STATUS_ADMIN_LABELS,
  MARKET_PASS_GRANT_STATUS_TONES,
} from '@/lib/market-pass-admin'
import type { MarketPassAdminFilters, MarketPassReminderRow } from '@/lib/market-pass-admin-server'

interface PassListTabProps {
  // null: 목록을 읽지 못함
  data: MarketPassAdminList | null
  filters: MarketPassAdminFilters
  // 이메일로 찾았을 때 그 회원의 알림 기록(null: 읽지 못함)
  reminders: MarketPassReminderRow[] | null
}

const ALL = 'all'

// 11-5 탭 '회원권 목록': 회원 이메일·과목·상태로 찾기(주소 email·subject·status — 서버가 다시 읽음), '대기 중인 결제 기간 있음'은 화면 필터.
// 기간 행(시작·끝·상태·다운로드 수·지금 기준 환불 가능 여부와 코드), 주문(주문번호·mul_no·금액·상태), 요청 이력, 알림 기록. 버튼은 없다(돈 처리는 '환불' 탭).
export function PassListTab({ data, filters, reminders }: PassListTabProps) {
  const router = useRouter()
  const [email, setEmail] = useState(filters.email ?? '')
  const [waitingOnly, setWaitingOnly] = useState(false)
  const subjects = data?.products ?? []
  const subjectLabel = (code: string) => subjects.find((product) => product.workspaceSubject === code)?.subjectLabel ?? code

  const go = (changes: Partial<Record<'email' | 'subject' | 'status', string | null>>) => {
    const next = {
      email: filters.email,
      subject: filters.workspaceSubject,
      status: filters.grantStatus as string | null,
      ...changes,
    }
    const query = new URLSearchParams({ tab: 'list' })
    for (const [key, value] of Object.entries(next)) if (value) query.set(key, value)
    router.push(`/admin/passes?${query.toString()}`)
  }

  const grants = (data?.grants ?? []).filter((grant) => !waitingOnly || grant.waitingBehindHold)

  const grantColumns: AdminDataTableColumn<MarketPassAdminGrant>[] = [
    { key: 'email', header: '회원', pii: true, cell: (row) => <span className="break-all">{row.email ?? '–'}</span> },
    { key: 'subject', header: '과목', cell: (row) => subjectLabel(row.workspaceSubject) },
    {
      key: 'status',
      header: '상태',
      cell: (row) => (
        <div className="space-y-1">
          <AdminStatusBadge label={MARKET_PASS_GRANT_STATUS_ADMIN_LABELS[row.status] ?? row.status} tone={MARKET_PASS_GRANT_STATUS_TONES[row.status] ?? 'neutral'} />
          {row.waitingBehindHold ? <p className="text-xs text-[var(--admin-tone-warning-text)]">결제한 다음 기간이 앞 기간 처리를 기다리는 중</p> : null}
          {row.statusReason ? <p className="text-xs text-[var(--studio-muted)]">{row.statusReason}</p> : null}
        </div>
      ),
    },
    { key: 'period', header: '기간', cell: (row) => <span className="whitespace-nowrap">{formatKstFull(row.startsAt)} ~ {formatKstFull(row.endsAt)}</span> },
    { key: 'downloads', header: '받은 자료', numeric: true, cell: (row) => formatCount(row.downloadCount, '건') },
    {
      key: 'refundNow',
      header: '지금 환불 가능',
      cell: (row) => (
        <span className="whitespace-nowrap">
          {row.refundNow.eligible ? '가능' : '불가'}
          {row.refundNow.code ? <span className="block font-mono text-xs text-[var(--studio-muted)]">{row.refundNow.code}</span> : null}
          {row.refundNow.deadline ? <span className="block text-xs text-[var(--studio-muted)]">기한 {formatKstFull(row.refundNow.deadline)}</span> : null}
        </span>
      ),
    },
    {
      key: 'order',
      header: '주문',
      cell: (row) => (
        <span className="text-xs">
          <span className="block font-mono">{row.orderId}</span>
          <span className="block text-[var(--studio-muted)]">mul_no {row.mulNo ?? '–'} · {labelOf(PAYMENT_ORDER_STATUS_LABELS, row.orderStatus)}</span>
        </span>
      ),
    },
    { key: 'amount', header: '금액', numeric: true, cell: (row) => formatWon(row.amount) },
    { key: 'paidAt', header: '결제 시각', cell: (row) => <span className="whitespace-nowrap">{formatKstFull(row.paidAt)}</span> },
  ]

  const historyColumns: AdminDataTableColumn<MarketPassAdminRequestHistory>[] = [
    { key: 'origin', header: '경위 · 상태', cell: (row) => <span className="font-mono text-xs">{row.origin} · {row.status}</span> },
    { key: 'requestedAt', header: '요청 시각(기한 판정 기준)', cell: (row) => <span className="whitespace-nowrap">{formatKstFull(row.requestedAt)}</span> },
    { key: 'withdrawnAt', header: '철회', cell: (row) => <span className="whitespace-nowrap">{formatKstFull(row.withdrawnAt)}</span> },
    {
      key: 'rejected',
      header: '거절',
      cell: (row) => (row.rejectedAt ? (
        <span className="text-xs">
          <span className="block whitespace-nowrap">{formatKstFull(row.rejectedAt)}</span>
          {row.rejectEligible ? <AdminStatusBadge label="조건 충족 거절" tone="danger" /> : null}
          {row.rejectMemberReason ? <span className="block">회원에게 보인 사유: {row.rejectMemberReason}</span> : null}
        </span>
      ) : '–'),
    },
    {
      key: 'completed',
      header: '완료',
      cell: (row) => (
        <span className="text-xs">
          <span className="block whitespace-nowrap">{formatKstFull(row.completedAt)}</span>
          {row.externalMethod ? <span className="block font-mono">{row.externalMethod}{row.consoleResult ? ` · ${row.consoleResult}` : ''}</span> : null}
        </span>
      ),
    },
    { key: 'grant', header: '기간 id', cell: (row) => <span className="font-mono text-xs">{row.grantId}</span> },
  ]

  const reminderColumns: AdminDataTableColumn<MarketPassReminderRow>[] = [
    { key: 'subject', header: '과목', cell: (row) => subjectLabel(row.workspaceSubject) },
    { key: 'expiresAt', header: '만료 시각', cell: (row) => <span className="whitespace-nowrap">{formatKstFull(row.expiresAt)}</span> },
    { key: 'daysBefore', header: '며칠 전', numeric: true, cell: (row) => formatCount(row.daysBefore, '일') },
    { key: 'site', header: '사이트 알림', cell: (row) => (row.siteSkipped ? '건너뜀' : row.siteSentAt ? formatKstFull(row.siteSentAt) : '보내기 전') },
    { key: 'email', header: '이메일', cell: (row) => (row.emailSentAt ? formatKstFull(row.emailSentAt) : row.emailAttempts > 0 ? `보내지 못함(시도 ${formatCount(row.emailAttempts, '회')})` : '보내기 전') },
  ]

  return (
    <div className="space-y-4">
      <AdminFilterBar
        search={(
          <form
            className="flex flex-wrap items-center gap-2"
            onSubmit={(event) => {
              event.preventDefault()
              go({ email: email.trim() || null })
            }}
          >
            <Input
              aria-label="회원 이메일"
              placeholder="회원 이메일(일부)"
              value={email}
              maxLength={MARKET_PASS_ADMIN_EMAIL_SEARCH_MAX}
              onChange={(event) => setEmail(event.target.value)}
              className="min-h-11 w-56"
            />
            <Button type="submit" variant="adminTable" className="min-h-11">찾기</Button>
          </form>
        )}
        filters={(
          <>
            <Select value={filters.workspaceSubject ?? ALL} onValueChange={(value) => go({ subject: value === ALL ? null : value })}>
              <SelectTrigger className="min-h-11 w-36" aria-label="과목"><SelectValue /></SelectTrigger>
              <SelectContent>
                <SelectItem value={ALL}>모든 과목</SelectItem>
                {subjects.map((product) => <SelectItem key={product.workspaceSubject} value={product.workspaceSubject}>{product.subjectLabel}</SelectItem>)}
              </SelectContent>
            </Select>
            <Select value={filters.grantStatus ?? ALL} onValueChange={(value) => go({ status: value === ALL ? null : value })}>
              <SelectTrigger className="min-h-11 w-44" aria-label="상태"><SelectValue /></SelectTrigger>
              <SelectContent>
                <SelectItem value={ALL}>모든 상태</SelectItem>
                {MARKET_PASS_GRANT_STATUSES.map((value) => <SelectItem key={value} value={value}>{MARKET_PASS_GRANT_STATUS_ADMIN_LABELS[value]}</SelectItem>)}
              </SelectContent>
            </Select>
            <div className="flex min-h-11 items-center gap-2">
              <Checkbox id="pass-list-waiting" checked={waitingOnly} onCheckedChange={(checked) => setWaitingOnly(checked === true)} />
              <Label htmlFor="pass-list-waiting" className="font-normal">대기 중인 결제 기간 있음</Label>
            </div>
          </>
        )}
        resultCount={data ? grants.length : ADMIN_UNAVAILABLE}
        onReset={() => {
          setEmail('')
          setWaitingOnly(false)
          router.push('/admin/passes?tab=list')
        }}
        resetDisabled={!filters.email && !filters.workspaceSubject && !filters.grantStatus && !waitingOnly}
      />

      <AdminDataTable
        caption="회원권 기간"
        columns={grantColumns}
        rows={grants}
        getRowKey={(row) => row.grantId}
        minWidth={960}
        state={!data ? (
          <AdminTableState kind="error" message="회원권 목록을 읽지 못했습니다." onRetry={() => router.refresh()} />
        ) : grants.length === 0 ? (
          <AdminTableState kind="empty" message="조건에 맞는 회원권 기간이 없습니다." />
        ) : undefined}
      />

      {filters.email ? (
        <>
          <h3 className="text-base font-semibold text-[var(--studio-ink)]">환불 요청 이력(찾은 회원)</h3>
          <AdminDataTable
            caption="환불 요청 이력"
            columns={historyColumns}
            rows={data?.requestHistory ?? []}
            getRowKey={(row) => row.requestId}
            minWidth={900}
            dense
            state={data && data.requestHistory.length === 0 ? <AdminTableState kind="empty" message="환불 요청 이력이 없습니다." /> : undefined}
          />
          <h3 className="text-base font-semibold text-[var(--studio-ink)]">만료 알림 기록(찾은 회원)</h3>
          <AdminDataTable
            caption="만료 알림 기록"
            columns={reminderColumns}
            rows={reminders ?? []}
            getRowKey={(row) => row.id}
            dense
            state={reminders === null ? (
              <AdminTableState kind="error" message="알림 기록을 읽지 못했습니다." />
            ) : reminders.length === 0 ? (
              <AdminTableState kind="empty" message="보낸 만료 알림이 없습니다." />
            ) : undefined}
          />
        </>
      ) : (
        <p className="text-xs text-[var(--studio-muted)]">환불 요청 이력·만료 알림 기록은 회원 이메일로 찾으면 함께 보입니다.</p>
      )}
    </div>
  )
}
