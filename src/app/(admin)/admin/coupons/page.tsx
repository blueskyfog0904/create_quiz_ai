import Link from 'next/link'
import { Button } from '@/components/ui/button'
import { AdminPageHeader } from '@/components/admin/kit/admin-page-header'
import { AdminMenuName } from '@/components/layout/admin-menu-labels'
import { hasAdminPermission } from '@/lib/admin-permissions'
import { requireAdminPagePermission } from '@/lib/admin-permissions-server'
import { listCouponsForAdmin, readCouponPolicyState, type CouponListResult } from '@/lib/coupon-admin-server'
import { CouponsClient } from './coupons-client'

export const metadata = { title: '쿠폰' }

interface AdminCouponsPageProps {
  searchParams?: Promise<{ status?: string; kind?: string; page?: string; pageSize?: string }>
}

// 30번 묶음(쿠폰) 7-2: 쿠폰 목록·만들기. 페이지는 coupons.view, 만들기 버튼은 coupons.manage(최종 판정은 route·DB).
export default async function AdminCouponsPage({ searchParams }: AdminCouponsPageProps) {
  const access = await requireAdminPagePermission('coupons.view')
  const params = searchParams ? await searchParams : undefined
  const canManage = hasAdminPermission(access, 'coupons.manage')

  const [list, policyState] = await Promise.all([
    listCouponsForAdmin({ status: params?.status, kind: params?.kind, page: params?.page, pageSize: params?.pageSize })
      .catch((error: unknown): CouponListResult | null => {
        console.error('[admin-coupons] 목록을 읽지 못했습니다.', error)
        return null
      }),
    canManage ? readCouponPolicyState() : Promise.resolve(null),
  ])

  return (
    <div>
      <AdminPageHeader
        title={<AdminMenuName href="/admin/coupons" fallback="쿠폰" />}
        description="번호를 넣으면 크레딧을 주는 쿠폰을 만들고, 1회용 번호의 배포·사용·회수를 관리합니다. 쿠폰 크레딧은 현금 환불·매출에 들어가지 않습니다."
        tools={(
          <Button asChild variant="brandOutline" className="min-h-11">
            <Link href="/admin/coupons/settings">쿠폰 설정(상한·문구)</Link>
          </Button>
        )}
      />
      <CouponsClient
        list={list}
        canManage={canManage}
        isOwner={hasAdminPermission(access, 'owner')}
        policy={policyState?.policy ?? null}
      />
    </div>
  )
}
