import type { Metadata } from 'next'
import { redirect } from 'next/navigation'
import { StudioContainer } from '@/components/design-system'
import { buildAuthRedirectPath } from '@/lib/auth-paths'
import { readMarketPassContent } from '@/lib/market-pass-server'
import { createClient } from '@/lib/supabase/server'
import { PassResultClient } from './_components/pass-result-client'

export const dynamic = 'force-dynamic'

// 32번 묶음 계획 6-3: 회원권 결제 결과. 복귀 route 가 303 으로 보내는 곳이다. 미들웨어 보호 경로가 아니므로 이 서버 코드가 로그인을 확인한다(10-1).
// 결과는 화면이 본인 주문 상태 route 를 폴링해 그린다(글은 market_pass_content.result.*).
const ORDER_ID_PATTERN = /^PAYAPP_PASS_[0-9A-Z_]{1,70}$/

export async function generateMetadata(): Promise<Metadata> {
  const content = await readMarketPassContent()
  return { title: content?.texts['passesPage.title'], robots: { index: false } }
}

export default async function PassResultPage({
  searchParams,
}: {
  searchParams: Promise<{ orderId?: string | string[] }>
}) {
  const { orderId } = await searchParams
  const validOrderId = typeof orderId === 'string' && ORDER_ID_PATTERN.test(orderId) ? orderId : ''

  const supabase = await createClient()
  const {
    data: { user },
  } = await supabase.auth.getUser()
  if (!user) {
    redirect(buildAuthRedirectPath(validOrderId ? `/passes/result?orderId=${validOrderId}` : '/passes'))
  }

  const content = await readMarketPassContent()

  return (
    <StudioContainer className="py-10 sm:py-16">
      <div className="mx-auto min-w-0 max-w-lg">
        <PassResultClient orderId={validOrderId} content={content} />
      </div>
    </StudioContainer>
  )
}
