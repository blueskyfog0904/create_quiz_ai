import Link from 'next/link'
import { Button } from '@/components/ui/button'
import { AdminPageHeader } from '@/components/admin/kit/admin-page-header'
import { hasAdminPermission } from '@/lib/admin-permissions'
import { requireAdminPagePermission } from '@/lib/admin-permissions-server'
import { readCouponPolicyState } from '@/lib/coupon-admin-server'
import { readCouponContentForAdmin } from '@/lib/coupon-server'
import { CouponContentCard, CouponPolicyCard } from './coupon-settings-client'

export const metadata = { title: '쿠폰 설정' }

// 30번 묶음(쿠폰) 7-2: 쿠폰 설정. 페이지는 coupons.view(읽기), 상한 카드 저장은 대표 또는 coupons.limits.manage
// (2026-12-03 대표 답 Q7 — 기존 크레딧 지급 기본 한도 카드의 canEdit 과 같은 방식), 회원 문구 카드 저장은 coupons.manage.
export default async function AdminCouponSettingsPage() {
  const access = await requireAdminPagePermission('coupons.view')
  const [policyState, content] = await Promise.all([
    readCouponPolicyState().catch((error: unknown) => {
      console.error('[admin-coupon-settings] 상한 설정을 읽지 못했습니다.', error)
      return null
    }),
    readCouponContentForAdmin(),
  ])

  return (
    <div className="space-y-6">
      <AdminPageHeader
        title="쿠폰 설정"
        description="쿠폰 상한·회원 입력 스위치와 회원 화면 문구를 봅니다. 바꾼 내용은 작업 기록에 남습니다."
        tools={(
          <Button asChild variant="brandOutline" className="min-h-11">
            <Link href="/admin/coupons">쿠폰 목록</Link>
          </Button>
        )}
      />
      <CouponPolicyCard
        policy={policyState?.policy ?? null}
        lastChange={policyState?.lastChange ?? null}
        canEdit={hasAdminPermission(access, 'coupons.limits.manage')}
        isOwner={hasAdminPermission(access, 'owner')}
      />
      <CouponContentCard content={content} canEdit={hasAdminPermission(access, 'coupons.manage')} />
    </div>
  )
}
