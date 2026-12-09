'use client'

import type { MarketPassAdminList } from '@/lib/market-pass'
import { MoneyGrants } from './money-grants'
import { MoneyOrders } from './money-orders'
import { MoneyRefundJobs } from './money-refund-jobs'
import { MoneyRefundRequests } from './money-refund-requests'

export interface PassMoneyPanelProps {
  data: MarketPassAdminList
  // isOwner: 대표만 버튼(환불 처리·거절·재처리·수동 완료·회수·격리 해제 등), canManage: passes.manage(주문 수동 확인)
  viewer: { isOwner: boolean; canManage: boolean }
}

// 32번 묶음(연간 회원권) 7-2·11-5: 대표 돈 처리·주문 수동 확인 구역. 버튼은 권한별로 가리고(대표 전용은 대표에게만),
// route 가드와 DB 함수(market_pass_actor_allowed)가 다시 판정한다.
export function PassMoneyPanel({ data, viewer }: PassMoneyPanelProps) {
  return (
    <div className="space-y-8">
      <MoneyRefundRequests rows={data.refundRequests} products={data.products} isOwner={viewer.isOwner} />
      <MoneyRefundJobs rows={data.openRefundJobs} products={data.products} isOwner={viewer.isOwner} />
      <MoneyOrders orders={data.manualReviewOrders} cancelRequests={data.cancelRequestUnconfirmed} products={data.products} viewer={viewer} />
      {viewer.isOwner ? <MoneyGrants rows={data.grants} products={data.products} /> : null}
    </div>
  )
}
