import type { Metadata } from 'next'
import { notFound } from 'next/navigation'
import { UpcomingPolicyNotice } from '@/components/legal/upcoming-policy-notice'
import { buildAuthRedirectPath } from '@/lib/auth-paths'
import { isMarketPassVisible, type MarketPassCatalog, type MarketPassStatus } from '@/lib/market-pass'
import { getMarketPassCatalog, getMarketPassStatus, readMarketPassContent } from '@/lib/market-pass-server'
import { createClient } from '@/lib/supabase/server'
import { buildPassMine } from './_components/pass-mine'
import { PassesView, type PassCardData, type PassHolding } from './_components/passes-view'

export const dynamic = 'force-dynamic'

// 32번 묶음 계획 10-2: 회원권 화면. 비로그인도 열린다(공개 상품 목록 get_market_pass_catalog), 로그인 회원은 본인 상태
// (get_market_pass_status — 판매를 끈 과목의 보유 상태도 '내 회원권' 줄로). openToMembers 가 거짓이면 일반 회원·비로그인에게는 '준비 중',
// 관리자 계정 판정은 상태의 canBuy 가 한다. 판매 안 함 과목은 카드로 보이지 않는다(D12).
export async function generateMetadata(): Promise<Metadata> {
  const content = await readMarketPassContent()
  return { title: content?.texts['passesPage.title'] }
}

function logReadFailure(what: string, error: unknown) {
  console.error(`[market-pass] 회원권 화면 ${what} 조회 실패`, error instanceof Error ? error.message : error)
  return null
}

export default async function PassesPage() {
  const supabase = await createClient()
  const {
    data: { user },
  } = await supabase.auth.getUser()

  const [content, status] = await Promise.all([
    readMarketPassContent(),
    user ? getMarketPassStatus(user.id).catch((error: unknown) => logReadFailure('상태', error)) : Promise.resolve(null),
  ])
  // 비로그인이거나 상태를 읽지 못했으면 공개 목록으로 그린다.
  const catalog: MarketPassCatalog | null = status
    ? null
    : await getMarketPassCatalog().catch((error: unknown) => logReadFailure('상품 목록', error))

  // '회원 공개' 꺼짐이면 이 화면이 없는 것처럼(404) — 관리자 계정·회원권 기록 있는 회원만 본다(마이페이지 메뉴와 같은 판정).
  // 둘 다 읽지 못했을 때만 아래 일반 실패 문구.
  if (status ? !isMarketPassVisible(status) : catalog ? !catalog.policy.openToMembers : false) {
    notFound()
  }

  const view = status ? fromStatus(status) : catalog ? fromCatalog(catalog) : null

  return (
    <PassesView
      content={content}
      policy={view?.policy ?? null}
      open={view?.open ?? false}
      loggedIn={Boolean(user)}
      cards={view?.cards ?? []}
      holdings={view?.holdings ?? []}
      loadFailed={!view}
      checkoutHref={(productId) => {
        const path = `/passes/checkout?productId=${encodeURIComponent(productId)}`
        return user ? path : buildAuthRedirectPath(path)
      }}
      upcomingNotice={<UpcomingPolicyNotice />}
    />
  )
}

function fromStatus(status: MarketPassStatus) {
  const subjects = status.subjects.map((subject) => ({ subject, mine: buildPassMine(subject, status.now) }))
  const cards: PassCardData[] = subjects
    .filter(({ subject }) => subject.salesEnabled)
    .map(({ subject, mine }) => ({
      productId: subject.productId,
      subjectLabel: subject.subjectLabel,
      displayName: subject.displayName,
      price: subject.price,
      durationDays: subject.durationDays,
      itemCount: subject.itemCount,
      mine,
    }))
  const holdings: PassHolding[] = subjects.flatMap(({ subject, mine }) => (
    mine ? [{ workspaceSubject: subject.workspaceSubject, subjectLabel: subject.subjectLabel, mine }] : []
  ))
  return { policy: status.policy, open: status.canBuy, cards, holdings }
}

function fromCatalog(catalog: MarketPassCatalog) {
  const cards: PassCardData[] = catalog.products
    .filter((product) => product.salesEnabled)
    .map((product) => ({
      productId: product.productId,
      subjectLabel: product.subjectLabel,
      displayName: product.displayName,
      price: product.price,
      durationDays: product.durationDays,
      itemCount: product.itemCount,
      mine: null,
    }))
  return { policy: catalog.policy, open: catalog.policy.openToMembers, cards, holdings: [] as PassHolding[] }
}
