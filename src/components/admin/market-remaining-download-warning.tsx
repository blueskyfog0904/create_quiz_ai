import Link from 'next/link'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { formatMarketRefundLastDay } from '@/lib/market-refund-rules'
import type { MarketBundleOtherOrderCoverage } from '@/lib/market-refunds'

// 28번(계획 15절 1 — 1단계 대응): 패키지 주문의 일부 환불을 승인하기 전에 보이는 경고. 환불 승인 창과 예외 환불 창이 같이 쓴다.
// 환불하지 않고 남기는 자료의 다운로드 권한이 그 회원의 다른 주문에 걸려 있으면, 일부 환불 뒤에도 패키지 주문의 권한은 새로 만들어지지 않는다.
// 그 다른 주문의 다운로드 기한이 이미 끝났거나 이 주문보다 먼저 끝나면 회원이 남긴 자료를 받지 못하게 된다.
// 경고만 한다 — 승인을 막지 않고, 관리자가 그 주문의 [기한 다시 열기](주문 조회 › 마켓 구매)로 이어 가게 한다.
export function MarketRemainingDownloadWarning({ warnings }: { warnings: MarketBundleOtherOrderCoverage[] }) {
  if (warnings.length === 0) return null
  return (
    <AdminNotice kind="warning" title="환불 뒤 남는 자료 가운데 회원이 받지 못하게 되는 것이 있습니다">
      <p>
        아래 자료의 다운로드 권한은 이 회원의 다른 주문에 걸려 있고, 그 주문의 다운로드 기한이 이미 끝났거나 이 주문보다 먼저 끝납니다.
        환불은 그대로 처리할 수 있습니다. 회원이 남긴 자료를 계속 받게 하려면 그 주문의 기한을 다시 열어 주세요.
      </p>
      <ul className="mt-2 list-disc space-y-1 pl-5">
        {warnings.map((warning) => (
          <li key={`${warning.subproductId}:${warning.otherOrderId}`}>
            <span className="font-medium">{warning.title}</span>
            {' — '}
            주문 <span className="font-mono text-xs">{warning.otherOrderId.slice(0, 8)}</span>
            {warning.otherOrderExpiresAt
              ? ` · ${formatMarketRefundLastDay(warning.otherOrderExpiresAt)}${warning.expired ? '(기한 끝남)' : '(먼저 끝남)'}`
              : ''}
            {' · '}
            <Link
              href={`/admin/orders?tab=market&q=${warning.otherOrderId}`}
              target="_blank"
              rel="noreferrer"
              className="font-semibold underline underline-offset-2"
            >
              주문 조회에서 기한 다시 열기
            </Link>
          </li>
        ))}
      </ul>
    </AdminNotice>
  )
}
