import Link from 'next/link'
import type { MarketPurchasePolicyView } from '@/lib/market-purchase-policy'
import type { MarketPurchaseInfo } from '@/lib/market-purchase-info'
import { formatMarketDownloadPeriodBadge, MARKET_DOWNLOAD_PERIOD_LABELS } from '@/lib/market-download-period-view'
import { cn } from '@/lib/utils'

interface MarketPurchaseInfoSectionProps {
  policy: MarketPurchasePolicyView | null
  info: MarketPurchaseInfo
}

// 상품 상세 "구매 전 확인"(이용 기간·이용 범위·청약철회 제한 고지). 문구는 모두 DB 값.
// 공급자 정보는 하단 정보(footer)에, 파일 형식은 아래 자료 선택에 있어 여기서는 보이지 않는다.
// 고지 설정을 읽지 못하면(policy null) 블록째 숨긴다(구매 버튼은 확인창에서 막힘).
// 28번(계획 8-2 ①): 다운로드 기간이 시행 중이면(설정에 두 일수가 있음) 그 줄을 첫 줄에 강조해 보인다 — 줄 이름 '다운로드 기간',
// 줄 머리에 지금 값의 배지, 줄 전체에 강조 바탕. 시행 전에는 지금 모습(줄 이름 '이용 기간') 그대로다.
// 채울 숫자가 없어 서버가 비워 내려 준 글(빈 글자)은 그 줄을 숨긴다(중괄호를 그대로 보이지 않는다).
export function MarketPurchaseInfoSection({ policy, info }: MarketPurchaseInfoSectionProps) {
  const rows: { label: string; content: React.ReactNode; emphasis?: boolean }[] = []

  if (policy) {
    if (policy.downloadPeriodNotice) {
      rows.push(policy.downloadPeriod
        ? {
          label: MARKET_DOWNLOAD_PERIOD_LABELS.rowName,
          emphasis: true,
          content: (
            <>
              <p className="mb-1">
                <span className="inline-flex items-center rounded-full bg-[var(--studio-primary)] px-2.5 py-0.5 text-xs font-semibold text-[var(--studio-surface)]">
                  {formatMarketDownloadPeriodBadge(policy.downloadPeriod)}
                </span>
              </p>
              <p className="break-keep font-medium text-[var(--studio-ink)]">{policy.downloadPeriodNotice}</p>
            </>
          ),
        }
        : { label: '이용 기간', content: <p className="break-keep">{policy.downloadPeriodNotice}</p> })
    }
    if (policy.usageScopeNotice) rows.push({
      label: '이용 범위',
      content: (
        <p className="break-keep">
          {policy.usageScopeNotice}
          {info.termsLink ? (
            <>
              {' '}
              <Link href={info.termsLink.href} className="font-semibold text-[var(--studio-ink)] underline underline-offset-2">
                {info.termsLink.label}
              </Link>
            </>
          ) : null}
        </p>
      ),
    })
    if (policy.detailRefundNotice) rows.push({
      label: '환불',
      content: (
        <p className="break-keep">
          {policy.detailRefundNotice}
          {info.refundPolicyLink ? (
            <>
              {' '}
              <Link href={info.refundPolicyLink.href} className="font-semibold text-[var(--studio-ink)] underline underline-offset-2">
                {info.refundPolicyLink.label}
              </Link>
            </>
          ) : null}
        </p>
      ),
    })
  }

  if (rows.length === 0) {
    return null
  }

  return (
    <section
      aria-labelledby="market-purchase-info-heading"
      className="rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)] p-6 sm:p-8"
    >
      <h2 id="market-purchase-info-heading" className="text-xl font-bold text-[var(--studio-ink)]">
        구매 전 확인
      </h2>
      <dl className="mt-5 space-y-4 border-t border-[var(--studio-border)] pt-5 text-sm leading-6">
        {rows.map((row) => (
          <div
            key={row.label}
            className={cn(
              'flex flex-col gap-1 sm:flex-row sm:gap-6',
              row.emphasis && '-mx-3 rounded-[var(--studio-radius-control)] bg-[var(--studio-primary-soft)] px-3 py-3'
            )}
          >
            <dt className={cn('shrink-0 sm:min-w-[72px]', row.emphasis ? 'font-bold text-[var(--studio-primary)]' : 'text-[var(--studio-muted)]')}>{row.label}</dt>
            <dd className="min-w-0 text-[var(--studio-text)]">{row.content}</dd>
          </div>
        ))}
      </dl>
    </section>
  )
}
