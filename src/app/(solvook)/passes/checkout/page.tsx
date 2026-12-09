import type { Metadata } from 'next'
import { redirect } from 'next/navigation'
import { buildAuthRedirectPath } from '@/lib/auth-paths'
import { buildMarketPassCheckoutNotice, listMarketPassPaymentMethods } from '@/lib/market-pass-checkout-server'
import { getMarketPassStatus, marketPassDb, readMarketPassContent, readMarketPassPolicy } from '@/lib/market-pass-server'
import { createClient } from '@/lib/supabase/server'
import { PassCheckoutClient, type PassCheckoutNotice } from './_components/pass-checkout-client'

export const dynamic = 'force-dynamic'

// 32번 묶음 계획 10-3: 회원권 결제 화면 /passes/checkout?productId=. 미들웨어 보호 경로가 아니므로 이 서버 코드가 로그인을 확인한다(10-1).
// 고지는 DB 가 만든 정본(build_market_pass_checkout_notice)을 그대로 보이고, 그 지문을 주문 route 에 돌려보낸다.
// 살 수 없는 상품(판매 안 함·공개 전 일반 회원 — 상태의 purchasable)이면 회원권 화면으로 돌려보낸다.
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

export async function generateMetadata(): Promise<Metadata> {
  const content = await readMarketPassContent()
  return { title: content?.texts['passesPage.title'], robots: { index: false } }
}

function logReadFailure(what: string, error: unknown) {
  console.error(`[market-pass] 결제 화면 ${what} 조회 실패`, error instanceof Error ? error.message : error)
  return null
}

export default async function PassCheckoutPage({
  searchParams,
}: {
  searchParams: Promise<{ productId?: string | string[] }>
}) {
  const { productId } = await searchParams
  if (typeof productId !== 'string' || !UUID_PATTERN.test(productId)) {
    redirect('/passes')
  }

  const supabase = await createClient()
  const {
    data: { user },
  } = await supabase.auth.getUser()
  if (!user) {
    redirect(buildAuthRedirectPath(`/passes/checkout?productId=${productId}`))
  }

  const [content, status, policy] = await Promise.all([
    readMarketPassContent(),
    getMarketPassStatus(user.id).catch((error: unknown) => logReadFailure('상태', error)),
    readMarketPassPolicy(),
  ])
  const subject = status?.subjects.find((candidate) => candidate.productId === productId) ?? null
  if (!subject?.purchasable) {
    redirect('/passes')
  }

  const db = marketPassDb()
  const [noticeResult, paymentMethods, profileResult] = await Promise.all([
    buildMarketPassCheckoutNotice(db, productId).catch((error: unknown) => logReadFailure('고지', error)),
    policy ? listMarketPassPaymentMethods(db, policy.value.allowedPaymentMethods) : Promise.resolve([]),
    supabase.from('profiles').select('phone').eq('id', user.id).maybeSingle(),
  ])
  const notice: PassCheckoutNotice | null = noticeResult?.ok
    ? { text: noticeResult.notice.text, sha256: noticeResult.notice.sha256, price: noticeResult.notice.price }
    : null

  return (
    <PassCheckoutClient
      userId={user.id}
      product={{
        productId: subject.productId,
        subjectLabel: subject.subjectLabel,
        displayName: subject.displayName,
        durationDays: subject.durationDays,
      }}
      initialNotice={notice}
      noticeErrorCode={noticeResult && !noticeResult.ok ? noticeResult.code : null}
      paymentMethods={paymentMethods}
      profilePhone={profileResult.data?.phone ?? null}
      content={content}
    />
  )
}
