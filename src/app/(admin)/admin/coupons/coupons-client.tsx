'use client'

import { useState } from 'react'
import Link from 'next/link'
import { useRouter } from 'next/navigation'
import { Plus } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { AdminDataTable, type AdminDataTableColumn } from '@/components/admin/kit/admin-data-table'
import { AdminFilterBar } from '@/components/admin/kit/admin-filter-bar'
import { AdminStatusBadge } from '@/components/admin/kit/admin-status-badge'
import { AdminTableState } from '@/components/admin/kit/admin-table-state'
import { StudioListPagination } from '@/components/design-system/studio-list-pagination'
import { ADMIN_UNAVAILABLE, formatCount, formatCredits, formatKstFull } from '@/lib/admin-format'
import { adminStatusTone } from '@/lib/admin-status-tone'
import { COUPON_KIND_LABELS, COUPON_KINDS, COUPON_STATUS_LABELS, COUPON_STATUSES, type CouponPolicy } from '@/lib/coupon-admin'
import type { CouponListResult, CouponListRow } from '@/lib/coupon-admin-server'
import { updateListQuery } from '@/lib/list-pagination'
import { CreateCouponDialog } from './create-coupon-dialog'

interface CouponsClientProps {
  // null: 목록을 읽지 못함
  list: CouponListResult | null
  canManage: boolean
  isOwner: boolean
  // 만들기 대화상자의 상한 표시(manage 일 때만 읽음). null 이면 설정 확인 필요.
  policy: CouponPolicy | null
}

const ALL = 'all'

function periodText(row: CouponListRow) {
  return `${formatKstFull(row.redeemStartsAt)} ~ ${row.redeemEndsAt ? formatKstFull(row.redeemEndsAt) : '종료일 없음'}`
}

// 목록·필터·쪽은 서버가 정한다(주소의 status·kind·page·pageSize — 쪽 크기 기본 20, 만든 시각 최신 먼저).
export function CouponsClient({ list, canManage, isOwner, policy }: CouponsClientProps) {
  const router = useRouter()
  const [createOpen, setCreateOpen] = useState(false)
  const status = list?.status ?? null
  const kind = list?.kind ?? null

  const buildHref = (changes: Record<string, string | number | null>) => {
    const query = updateListQuery(new URLSearchParams({
      ...(status ? { status } : {}),
      ...(kind ? { kind } : {}),
      page: String(list?.page ?? 1),
      pageSize: String(list?.pageSize ?? 20),
    }).toString(), changes)
    return query ? `/admin/coupons?${query}` : '/admin/coupons'
  }

  const columns: AdminDataTableColumn<CouponListRow>[] = [
    {
      key: 'name',
      header: '쿠폰 이름',
      cell: (row) => (
        <Link href={`/admin/coupons/${row.id}`} className="inline-flex min-h-11 items-center font-medium text-[var(--studio-primary)] underline-offset-2 hover:underline">
          {row.name}
        </Link>
      ),
    },
    { key: 'kind', header: '종류', cell: (row) => COUPON_KIND_LABELS[row.kind] },
    { key: 'credits', header: '1장 크레딧', numeric: true, cell: (row) => formatCredits(row.creditsPerRedemption) },
    { key: 'usage', header: '사용 / 최대', numeric: true, cell: (row) => `${formatCount(row.redeemedCount)} / ${formatCount(row.maxRedemptions)}` },
    { key: 'status', header: '상태', cell: (row) => <AdminStatusBadge label={COUPON_STATUS_LABELS[row.status]} tone={adminStatusTone('coupon', row.status)} /> },
    { key: 'period', header: '사용 기간', cell: (row) => <span className="whitespace-nowrap">{periodText(row)}</span> },
    { key: 'created', header: '만든 계정 · 시각', cell: (row) => <span className="whitespace-nowrap">{row.createdBy ?? '–'} · {formatKstFull(row.createdAt)}</span> },
  ]

  return (
    <div className="space-y-4">
      <AdminFilterBar
        filters={(
          <>
            <Select value={status ?? ALL} onValueChange={(value) => router.push(buildHref({ status: value === ALL ? null : value, page: 1 }))}>
              <SelectTrigger className="min-h-11 w-36" aria-label="상태"><SelectValue /></SelectTrigger>
              <SelectContent>
                <SelectItem value={ALL}>모든 상태</SelectItem>
                {COUPON_STATUSES.map((value) => <SelectItem key={value} value={value}>{COUPON_STATUS_LABELS[value]}</SelectItem>)}
              </SelectContent>
            </Select>
            <Select value={kind ?? ALL} onValueChange={(value) => router.push(buildHref({ kind: value === ALL ? null : value, page: 1 }))}>
              <SelectTrigger className="min-h-11 w-44" aria-label="종류"><SelectValue /></SelectTrigger>
              <SelectContent>
                <SelectItem value={ALL}>모든 종류</SelectItem>
                {COUPON_KINDS.map((value) => <SelectItem key={value} value={value}>{COUPON_KIND_LABELS[value]}</SelectItem>)}
              </SelectContent>
            </Select>
            {canManage ? (
              <Button type="button" variant="brand" className="min-h-11" onClick={() => setCreateOpen(true)}>
                <Plus aria-hidden="true" className="size-4" />
                쿠폰 만들기
              </Button>
            ) : null}
          </>
        )}
        resultCount={list ? list.totalCount : ADMIN_UNAVAILABLE}
        onReset={() => router.push('/admin/coupons')}
        resetDisabled={!status && !kind}
      />

      <AdminDataTable
        caption="쿠폰 목록"
        columns={columns}
        rows={list?.rows ?? []}
        getRowKey={(row) => row.id}
        minWidth={900}
        state={!list ? (
          <AdminTableState kind="error" message="쿠폰 목록을 읽지 못했습니다. 잠시 후 다시 시도해 주세요." onRetry={() => router.refresh()} />
        ) : list.rows.length === 0 ? (
          <AdminTableState kind="empty" message={status || kind ? '조건에 맞는 쿠폰이 없습니다.' : '아직 만든 쿠폰이 없습니다.'} />
        ) : undefined}
      />

      {list ? (
        <StudioListPagination
          page={list.page}
          pageSize={list.pageSize}
          totalCount={list.totalCount}
          onPageChange={(nextPage) => router.push(buildHref({ page: nextPage }))}
          onPageSizeChange={(nextSize) => router.push(buildHref({ pageSize: nextSize, page: 1 }))}
          getPageHref={(nextPage) => buildHref({ page: nextPage })}
        />
      ) : null}

      {canManage ? (
        <CreateCouponDialog open={createOpen} onOpenChange={setCreateOpen} policy={policy} isOwner={isOwner} />
      ) : null}
    </div>
  )
}
