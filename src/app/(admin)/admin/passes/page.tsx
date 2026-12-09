import { AdminPageHeader } from '@/components/admin/kit/admin-page-header'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { AdminMenuName } from '@/components/layout/admin-menu-labels'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { hasAdminPermission } from '@/lib/admin-permissions'
import { requireAdminPagePermission } from '@/lib/admin-permissions-server'
import type { MarketPassAdminList } from '@/lib/market-pass'
import { MARKET_PASS_ADMIN_TABS, MARKET_PASS_ADMIN_TAB_LABELS, isMarketPassAdminTab } from '@/lib/market-pass-admin'
import {
  isMarketPassEmailConfigured,
  listMarketPassAdmin,
  normalizeMarketPassAdminFilters,
  readMarketPassExcludedCounts,
  readMarketPassReminders,
  type MarketPassReminderRow,
} from '@/lib/market-pass-admin-server'
import { readMarketPassContent, readMarketPassPolicy } from '@/lib/market-pass-server'
import { PassContentTab } from './_components/pass-content-tab'
import { PassListTab } from './_components/pass-list-tab'
import { PassMoneyPanel } from './_components/pass-money-panel'
import { PassProductsTab } from './_components/pass-products-tab'
import { PassSettingsTab } from './_components/pass-settings-tab'

export const metadata = { title: '회원권' }

interface AdminPassesPageProps {
  searchParams?: Promise<{ tab?: string; email?: string; subject?: string; status?: string }>
}

// 32번 묶음(연간 회원권) 11절: 관리자 회원권 화면. 페이지는 passes.view(orders.view·members.view 함께 필요).
// 바꾸기 버튼은 passes.manage 에게만, 대표 전용 값(가격 상한·회원 공개·이메일 켜기·이메일 문구)은 대표에게만 입력을 보인다.
// 최종 판정은 route(passes.manage)와 DB 함수(대표 전용 값 거절)가 다시 한다. 돈 처리 구역은 PassMoneyPanel(코드 2차 P6).
export default async function AdminPassesPage({ searchParams }: AdminPassesPageProps) {
  const access = await requireAdminPagePermission('passes.view')
  const params = searchParams ? await searchParams : undefined
  const isOwner = hasAdminPermission(access, 'owner')
  const canManage = hasAdminPermission(access, 'passes.manage')
  const tab = isMarketPassAdminTab(params?.tab) ? params.tab : 'products'
  const filters = normalizeMarketPassAdminFilters({ email: params?.email, subject: params?.subject, status: params?.status })

  const [data, policy, content, excludedCounts] = await Promise.all([
    listMarketPassAdmin(filters).catch((error: unknown): MarketPassAdminList | null => {
      console.error('[admin-passes] 목록을 읽지 못했습니다.', error instanceof Error ? error.message : error)
      return null
    }),
    readMarketPassPolicy(),
    readMarketPassContent(),
    readMarketPassExcludedCounts().catch((error: unknown): Record<string, number> | null => {
      console.error('[admin-passes] 제외 자료 수를 읽지 못했습니다.', error instanceof Error ? error.message : error)
      return null
    }),
  ])

  // 회원별 알림 기록은 이메일로 찾았을 때만(찾은 기간의 회원)
  let reminders: MarketPassReminderRow[] | null = []
  if (filters.email && data) {
    const userIds = [...new Set(data.grants.map((grant) => grant.userId))]
    reminders = await readMarketPassReminders(userIds).catch((error: unknown) => {
      console.error('[admin-passes] 알림 기록을 읽지 못했습니다.', error instanceof Error ? error.message : error)
      return null
    })
  }

  return (
    <div className="space-y-6">
      <AdminPageHeader
        title={<AdminMenuName href="/admin/passes" fallback="회원권" />}
        description="과목별 연간 회원권의 상품·설정·회원 문구와 회원별 기간·결제·환불을 봅니다. 바꾼 내용은 작업 기록에 남고, 직원이 바꾸면 대표에게 알림이 갑니다."
      />
      {!data ? (
        <AdminNotice kind="error" title="회원권 목록을 읽지 못했습니다">
          상품·회원권 목록·환불 구역을 그릴 수 없습니다. 잠시 후 다시 시도해 주세요. 계속되면 개발 담당자에게 알려 주세요.
        </AdminNotice>
      ) : null}

      <Tabs defaultValue={tab}>
        <TabsList className="flex h-auto flex-wrap">
          {MARKET_PASS_ADMIN_TABS.map((value) => (
            <TabsTrigger key={value} value={value}>{MARKET_PASS_ADMIN_TAB_LABELS[value]}</TabsTrigger>
          ))}
        </TabsList>
        <TabsContent value="products" className="mt-4">
          <PassProductsTab products={data?.products ?? null} excludedCounts={excludedCounts} policy={policy?.value ?? null} canManage={canManage} />
        </TabsContent>
        <TabsContent value="settings" className="mt-4">
          <PassSettingsTab policy={policy?.value ?? null} canManage={canManage} isOwner={isOwner} emailConfigured={isMarketPassEmailConfigured()} />
        </TabsContent>
        <TabsContent value="content" className="mt-4">
          <PassContentTab
            content={content}
            canManage={canManage}
            isOwner={isOwner}
            previewProduct={data?.products[0] ?? null}
            policy={policy?.value ?? null}
          />
        </TabsContent>
        <TabsContent value="list" className="mt-4">
          <PassListTab data={data} filters={filters} reminders={reminders} />
        </TabsContent>
        <TabsContent value="refunds" className="mt-4">
          {data ? <PassMoneyPanel data={data} viewer={{ isOwner, canManage }} /> : null}
        </TabsContent>
      </Tabs>
    </div>
  )
}
