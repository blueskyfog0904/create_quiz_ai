import { MARKET_DOWNLOAD_PERIOD_LABELS, type MarketDownloadPeriodLine } from '@/lib/market-download-period-view'
import { cn } from '@/lib/utils'

// 28번(계획 6-1·8-2 ⑥⑧): 받기 버튼 아래의 다운로드 기간 줄. 자료 보관함과 상품 상세가 같이 쓴다.
// 줄의 문장은 DB 값에 그 주문의 날짜를 채운 것이고(buildMarketDownloadPeriodLines), 여기서는 모양만 정한다.
// onInk: 상품 상세의 진한 블록(전체 패키지) 안에서는 대비가 맞는 글자색을 쓴다.
export function MarketDownloadPeriodLines({ lines, onInk = false, className }: {
  lines: MarketDownloadPeriodLine[]
  onInk?: boolean
  className?: string
}) {
  if (lines.length === 0) return null
  const baseText = onInk ? 'text-[color-mix(in_srgb,var(--studio-surface)_72%,transparent)]' : 'text-[var(--studio-muted)]'
  const lastDayText = onInk ? 'font-semibold text-[var(--studio-highlight)]' : 'font-semibold text-[var(--studio-highlight-text)]'

  return (
    <ul className={cn('space-y-0.5 text-xs leading-5', className)}>
      {lines.map((line) => (
        <li key={line.key} className={cn('break-keep', line.lastDay ? lastDayText : baseText)}>
          {line.lastDay ? (
            <span className="mr-1.5 inline-flex items-center rounded-full bg-[var(--studio-highlight)] px-2 py-0.5 text-[11px] font-semibold leading-4 text-[var(--studio-ink)]">
              {MARKET_DOWNLOAD_PERIOD_LABELS.lastDay}
            </span>
          ) : null}
          {line.fileLabels.length > 0 ? <span className="font-medium">{line.fileLabels.join(' · ')}: </span> : null}
          {line.kind === 'unlimited' && !onInk ? (
            <span className="inline-flex items-center rounded-full bg-[var(--studio-background)] px-2 py-0.5 text-[11px] font-semibold leading-4 text-[var(--studio-muted)]">
              {line.text}
            </span>
          ) : line.text}
        </li>
      ))}
    </ul>
  )
}

// 기간이 끝나 받을 수 없는 파일이 있을 때 붙이는 상태 이름표('환불 심사 중' 이름표 옆).
export function MarketDownloadExpiredBadge() {
  return (
    <span className="inline-flex items-center rounded-full bg-[var(--studio-background)] px-2.5 py-0.5 text-xs font-semibold text-[var(--studio-muted)]">
      {MARKET_DOWNLOAD_PERIOD_LABELS.expired}
    </span>
  )
}
