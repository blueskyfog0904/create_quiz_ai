import type { Metadata } from 'next'
import { redirect } from 'next/navigation'
import { connection } from 'next/server'
import { buildAuthRedirectPath } from '@/lib/auth-paths'
import { getMarketCartView, type MarketCartView } from '@/lib/market-cart-server'
import { listMarketPassCoveredItemIds } from '@/lib/market-items-server'
import { getMarketPassStatus, readMarketPassContent } from '@/lib/market-pass-server'
import { getRequestAuthUserId } from '@/lib/request-auth'
import { UpcomingPolicyNotice } from '@/components/legal/upcoming-policy-notice'
import { CheckoutConsentPreviewBand } from '@/components/checkout/checkout-consent-preview-band'
import { CartView } from './_components/cart-view'

export const metadata: Metadata = {
  title: '장바구니',
  description: '담아 둔 문제마켓 자료를 확인하고 크레딧으로 한 번에 구매하는 장바구니',
}

// 32번 8-5: 회원권이 유효한 과목의 대상 자료 줄에 "회원권으로 받을 수 있는 자료예요"(DB cart.passCoveredNotice)를 보인다.
// 결제(checkout_market_selection)는 바꾸지 않는다 — 안내만. 회원권 값을 읽지 못하면 안내 없이 지금 장바구니 그대로.
async function readPassCoveredLines(userId: string, view: MarketCartView): Promise<{ itemIds: string[]; notice: string } | null> {
  try {
    const itemIds = view.items.map((item) => item.itemId).filter((itemId): itemId is string => Boolean(itemId))
    if (itemIds.length === 0) return null
    const [status, content] = await Promise.all([getMarketPassStatus(userId), readMarketPassContent()])
    const notice = content?.texts['cart.passCoveredNotice']
    const subjects = status.subjects.filter((subject) => subject.hasActivePass).map((subject) => subject.workspaceSubject)
    if (!notice || subjects.length === 0) return null
    return { itemIds: await listMarketPassCoveredItemIds(itemIds, subjects), notice }
  } catch (error) {
    console.error('[cart] 회원권 안내 읽기 실패', error instanceof Error ? error.message : error)
    return null
  }
}

export default async function CartPage() {
  await connection()

  const userId = await getRequestAuthUserId()
  if (!userId) {
    redirect(buildAuthRedirectPath('/cart'))
  }

  const view = await getMarketCartView(userId)
  const passCovered = await readPassCoveredLines(userId, view)

  // 11번 10-1: 개발 스위치가 켜졌을 때만 띠(보통 흐름 — 스크롤하면 사라짐). 첫 값과 다시 읽기가 같은 읽기 함수를 쓴다.
  return (
    <>
      <CheckoutConsentPreviewBand preview={view.consentPreview} />
      <CartView initialView={view} upcomingNotice={<UpcomingPolicyNotice />} passCovered={passCovered} />
    </>
  )
}
