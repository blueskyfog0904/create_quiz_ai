import type { Metadata } from 'next'
import { Suspense } from 'react'
import { redirect } from 'next/navigation'
import { connection } from 'next/server'
import { getRequestAuthUserId } from '@/lib/request-auth'
import { createClient } from '@/lib/supabase/server'
import { filterRealPaidPlanPurchases, type PaymentHistoryRecord } from '@/lib/payment-history'
import type { SupabaseClient } from '@supabase/supabase-js'
import type { Database } from '@/types/supabase'
import { PaymentsView, type MarketPassPaymentLine } from './_components/payments-view'
import { readAllQueryRows } from '@/lib/read-all-query-rows'
import { loadPaymentChargeDetails } from '@/lib/mypage-payment-details-server'
import { fillMarketPassText } from '@/lib/market-pass-content'
import { marketPassDb, readMarketPassContent } from '@/lib/market-pass-server'

export const metadata: Metadata = {
  title: '결제 내역',
  description: '충전 상품 결제 및 환불 기록을 확인합니다.',
}

type SafePaymentHistory =
  Database['public']['Functions']['get_my_payment_history']['Returns'][number]

// 32번 get_my_market_pass_payments() 반환 줄(M3 — 본인 것만, auth.uid()). 타입 재생성 전이라 손 타입(30번 쿠폰 관례).
interface MarketPassPaymentRow {
  id: string
  order_id: string
  product_name: string
  workspace_subject: string
  amount: number
  status: string
  paid_at: string | null
  refunded_amount: number
  refunded_at: string | null
}

// 회원권 결제 줄(계획 10-5): 세션 클라이언트로 본인 것만 읽는다. 함수가 없거나(DB 적용 전) 읽지 못하면 충전 내역만 보인다.
// 줄 이름은 문구 mypage.paymentsLineLabel('연간 회원권 · {과목}' — 과목 이름은 상품 행), 문구가 없으면 결제 당시 상품명.
async function loadMarketPassPaymentLines(supabase: Awaited<ReturnType<typeof createClient>>): Promise<MarketPassPaymentLine[]> {
  const { data, error } = await (supabase as unknown as SupabaseClient).rpc('get_my_market_pass_payments')
  if (error) {
    console.error('[mypage/payments] 회원권 결제 내역을 읽지 못했습니다.', { errorCode: error.code ?? null })
    return []
  }
  const rows = ((data ?? []) as MarketPassPaymentRow[]).filter((row) => row.paid_at)
  if (rows.length === 0) return []
  const [content, products] = await Promise.all([
    readMarketPassContent(),
    marketPassDb().from('market_pass_products').select('workspace_subject, subject_label'),
  ])
  const labels = new Map(((products.data ?? []) as Array<{ workspace_subject: string; subject_label: string }>)
    .map((product) => [product.workspace_subject, product.subject_label]))
  const lineLabel = content?.texts['mypage.paymentsLineLabel']
  return rows.map((row) => {
    const subjectLabel = labels.get(row.workspace_subject)
    return {
      id: row.id,
      orderId: row.order_id,
      label: lineLabel && subjectLabel ? fillMarketPassText(lineLabel, { '{과목}': subjectLabel }) : row.product_name,
      amount: row.amount,
      status: row.status,
      created_at: row.paid_at as string,
      refundedAmount: row.refunded_amount,
    }
  })
}

export default async function MypagePaymentsPage() {
  await connection()
  const userId = await getRequestAuthUserId()
  if (!userId) {
    redirect(`/login?next=${encodeURIComponent('/mypage/payments')}`)
  }

  const supabase = await createClient()
  const payments = await readAllQueryRows<SafePaymentHistory>((from, to) => supabase.rpc('get_my_payment_history')
    .order('created_at', { ascending: false }).order('id').range(from, to))

  const paymentRecords = (payments ?? []).map(
    ({ plan_name, ...payment }: SafePaymentHistory) => ({
      ...payment,
      pricing_plans: plan_name ? { name: plan_name } : null,
    })
  ) as PaymentHistoryRecord[]
  const formattedPayments = filterRealPaidPlanPurchases(paymentRecords)
  // 결제 전 확인 동의 문구·환불 마감(본인 것만, 서버 키). 실패하면 상세 칸만 빠진다.
  const details = await loadPaymentChargeDetails(userId, formattedPayments.map((payment) => payment.id))
  const passPayments = await loadMarketPassPaymentLines(supabase)

  return (
    <Suspense fallback={null}>
      <PaymentsView payments={formattedPayments} details={details} passPayments={passPayments} />
    </Suspense>
  )
}
