import Link from 'next/link'
import { notFound } from 'next/navigation'
import { Button } from '@/components/ui/button'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { AdminPageHeader } from '@/components/admin/kit/admin-page-header'
import { hasAdminPermission } from '@/lib/admin-permissions'
import { requireAdminPagePermission } from '@/lib/admin-permissions-server'
import { recordMemberAccess } from '@/lib/admin-member-access-log-server'
import { resolveCouponDetailTab } from '@/lib/coupon-admin'
import {
  listCouponAssigneeOptions,
  listCouponCodesForAdmin,
  listCouponDistributionsForAdmin,
  listCouponRedemptionsForAdmin,
  listCouponRevocationsForAdmin,
  readCouponDetailForAdmin,
  readCouponPolicyState,
  readCouponRevokeBacklog,
  type CouponDetail,
} from '@/lib/coupon-admin-server'
import { CouponDetailClient, type CouponTabData } from './coupon-detail-client'

export const metadata = { title: '쿠폰 상세' }

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

interface AdminCouponDetailPageProps {
  params: Promise<{ id: string }>
  searchParams?: Promise<Record<string, string | undefined>>
}

const failed = (where: string) => (error: unknown) => {
  console.error(`[admin-coupon-detail] ${where}을 읽지 못했습니다.`, error)
  return null
}

// 30번 묶음(쿠폰) 7-2: 쿠폰 상세(요약·번호·사용·배포·회수·위험 영역). 페이지는 coupons.view, 버튼은 권한별로 숨기고 최종 판정은 route·DB.
// 탭 자료는 열린 탭 하나만 읽는다(주소 ?tab=). 사용 기록 탭은 회원 이메일을 보이기 전에 열람 기록(coupons.redemptions)을 남긴다.
export default async function AdminCouponDetailPage({ params, searchParams }: AdminCouponDetailPageProps) {
  const access = await requireAdminPagePermission('coupons.view')
  const { id } = await params
  const query = searchParams ? await searchParams : undefined
  if (!UUID.test(id)) notFound()

  let detail: CouponDetail | null
  try {
    detail = await readCouponDetailForAdmin(access.userId, id)
  } catch (error) {
    console.error('[admin-coupon-detail] 쿠폰 상세를 읽지 못했습니다.', error)
    return (
      <div>
        <AdminPageHeader title="쿠폰 상세" />
        <AdminNotice kind="error" title="쿠폰을 읽지 못했습니다">잠시 후 새로고침해 주세요.</AdminNotice>
      </div>
    )
  }
  if (!detail) notFound()

  const canDistribute = hasAdminPermission(access, 'coupons.distribute')
  const canManage = hasAdminPermission(access, 'coupons.manage')
  const isOwner = hasAdminPermission(access, 'owner')
  const tab = resolveCouponDetailTab(query?.tab, detail.kind)

  let tabData: CouponTabData
  if (tab === 'codes') {
    tabData = { tab, result: await listCouponCodesForAdmin(access.userId, id, { status: query?.status, hint: query?.hint, page: query?.page, pageSize: query?.pageSize }).catch(failed('번호 목록')) }
  } else if (tab === 'distributions') {
    tabData = { tab, result: await listCouponDistributionsForAdmin(access.userId, id, { page: query?.page, pageSize: query?.pageSize }).catch(failed('배포 기록')) }
  } else if (tab === 'revocations') {
    tabData = { tab, result: await listCouponRevocationsForAdmin(id).catch(failed('회수 기록')) }
  } else {
    const result = await listCouponRedemptionsForAdmin(id, { page: query?.page, pageSize: query?.pageSize, taker: query?.taker, assignee: query?.assignee }).catch(failed('사용 기록'))
    // 13번 8절: 회원 이메일의 열람을 먼저 기록한다. 남기지 못하면 이메일을 가린다(탈퇴 회원은 대상 아님).
    const logged = result
      ? await recordMemberAccess({
        access,
        screen: 'coupons.redemptions',
        memberIds: result.rows.filter((row) => row.email).map((row) => row.userId),
        fields: ['email'],
        context: { coupon_id: id, page: result.page, count: result.rows.length },
      })
      : true
    tabData = {
      tab,
      result: result && !logged ? { ...result, rows: result.rows.map((row) => ({ ...row, email: null })) } : result,
      emailHidden: !logged,
    }
  }

  // 담당 선택 목록은 가져가기·담당 바꾸기를 할 수 있을 때만 넘긴다(관리자 계정의 id·로그인 ID 만 — 5-10).
  const assigneeOptions = detail.kind === 'single_use' && (canDistribute || canManage)
    ? await listCouponAssigneeOptions().catch(failed('관리자 계정 목록'))
    : null
  // 상한 표시(가져가기 개수·번호 더 만들기 개수). 읽지 못하면 표시만 빠지고 DB 가 판정한다.
  const policy = detail.kind === 'single_use' && (canDistribute || canManage)
    ? (await readCouponPolicyState().catch(failed('상한 설정')))?.policy ?? null
    : null
  // 여러 회차 회수가 끝나지 않았으면 재개를 막는다(5회차 minor).
  const revokeBacklog = canManage ? await readCouponRevokeBacklog(id) : 0

  return (
    <div>
      <AdminPageHeader
        title={detail.name}
        description="쿠폰 이름은 회원 화면(받기 성공 문구)에도 보입니다."
        tools={(
          <Button asChild variant="brandOutline" className="min-h-11">
            <Link href="/admin/coupons">쿠폰 목록</Link>
          </Button>
        )}
      />
      <CouponDetailClient
        detail={detail}
        tabData={tabData}
        viewerId={access.userId}
        canDistribute={canDistribute}
        canManage={canManage}
        isOwner={isOwner}
        assigneeOptions={assigneeOptions}
        maxTake={policy?.maxTakePerAction ?? null}
        maxBatch={policy?.maxCodesPerBatch ?? null}
        revokeBacklog={revokeBacklog}
      />
    </div>
  )
}
