import type { ReactNode } from 'react'
import Link from 'next/link'
import { StudioContainer, StudioPageHeader } from '@/components/design-system'
import { Button } from '@/components/ui/button'
import { fillMarketPassText, type MarketPassContent, type MarketPassContentTextPath, type MarketPassContentValues } from '@/lib/market-pass-content'
import { formatKstDateTime } from '@/lib/kst-date-format'
import type { PassMine } from './pass-mine'

// 32번 묶음 10-2: 회원권 화면(/passes). 글은 모두 DB(market_pass_content.passesPage.* 등) — 키가 비었으면 그 글만 빠진다.
// 숫자(가격·기간·하루 상한·환불 일수·자료 수)는 DB 상품·설정 값이고, 단위·문장은 문구의 자리표시가 가진다.

export interface PassCardData {
  productId: string
  subjectLabel: string
  displayName: string
  price: number
  durationDays: number
  itemCount: number
  mine: PassMine | null
}

export interface PassHolding {
  workspaceSubject: string
  subjectLabel: string
  mine: PassMine
}

interface PassesViewProps {
  content: MarketPassContent | null
  policy: { dailyDownloadLimit: number; refundDays: number } | null
  // 카드를 보일지: 로그인 회원은 상태의 canBuy(관리자 계정 판정 포함), 비로그인은 설정 openToMembers
  open: boolean
  loggedIn: boolean
  cards: PassCardData[]
  holdings: PassHolding[]
  loadFailed: boolean
  checkoutHref: (productId: string) => string
  upcomingNotice: ReactNode
}

function textsOf(content: MarketPassContent | null) {
  const text = (path: MarketPassContentTextPath) => content?.texts[path] ?? null
  const fill = (path: MarketPassContentTextPath, values: MarketPassContentValues) => {
    const template = text(path)
    return template ? fillMarketPassText(template, values) : null
  }
  return { text, fill }
}

function mineLines(content: MarketPassContent | null, subjectLabel: string, mine: PassMine): string[] {
  const { text, fill } = textsOf(content)
  const lines: Array<string | null> = []
  if (mine.activeEndsAt) {
    lines.push(fill('passesPage.myStatusActive', { '{과목}': subjectLabel, '{만료일}': formatKstDateTime(mine.activeEndsAt) }))
  }
  if (mine.heldStatus) {
    lines.push(text(`common.statusLabels.${mine.heldStatus}`))
  }
  if (mine.nextStartsAt) {
    lines.push(fill(mine.waiting ? 'passesPage.myStatusNextWaiting' : 'passesPage.myStatusNext', {
      '{과목}': subjectLabel,
      '{다음시작일}': formatKstDateTime(mine.nextStartsAt),
    }))
  }
  return lines.filter((line): line is string => Boolean(line))
}

function PassCard({ card, content, policy, loggedIn, checkoutHref }: {
  card: PassCardData
  content: MarketPassContent | null
  policy: PassesViewProps['policy']
  loggedIn: boolean
  checkoutHref: PassesViewProps['checkoutHref']
}) {
  const { text, fill } = textsOf(content)
  const values: MarketPassContentValues = {
    '{과목}': card.subjectLabel,
    '{가격}': card.price,
    '{기간}': card.durationDays,
    ...(policy ? { '{하루상한}': policy.dailyDownloadLimit, '{환불기간}': policy.refundDays } : {}),
  }
  const details = [
    fill('passesPage.cardPriceLabel', values),
    fill('passesPage.cardDurationLabel', values),
    fill('passesPage.cardDailyLimitLabel', values),
    fill('passesPage.cardRefundSummary', values),
  ].filter((line): line is string => Boolean(line))
  const itemCountLabel = fill('passesPage.cardItemCountLabel', values)
  const extending = Boolean(card.mine?.extendFrom)
  const buttonLabel = text(extending ? 'passesPage.extendButton' : 'passesPage.buyButton')
  const extendNotice = card.mine?.extendFrom
    ? fill('passesPage.extendNotice', { ...values, '{만료일}': formatKstDateTime(card.mine.extendFrom) })
    : null
  const mine = card.mine ? mineLines(content, card.subjectLabel, card.mine) : []
  const loginRequired = loggedIn ? null : text('checkout.loginRequired')

  return (
    <article className="flex min-w-0 flex-col rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)] p-6">
      <p className="text-sm font-semibold text-[var(--studio-primary)]">{card.subjectLabel}</p>
      <h2 className="mt-1 break-keep text-xl font-black tracking-[-0.02em] text-[var(--studio-ink)]">{card.displayName}</h2>
      {details.length > 0 || itemCountLabel ? (
        <ul className="mt-4 space-y-1.5 break-keep text-sm leading-6 text-[var(--studio-text)]">
          {details.map((line) => <li key={line}>{line}</li>)}
          {itemCountLabel ? (
            <li>
              {itemCountLabel} <span className="font-bold tabular-nums text-[var(--studio-ink)]">{card.itemCount.toLocaleString('ko-KR')}</span>
            </li>
          ) : null}
        </ul>
      ) : null}
      {mine.length > 0 ? (
        <ul className="mt-4 space-y-1 rounded-[var(--studio-radius-control)] bg-[var(--studio-primary-soft)] px-4 py-3 break-keep text-sm font-semibold text-[var(--studio-ink)]">
          {mine.map((line) => <li key={line}>{line}</li>)}
        </ul>
      ) : null}
      <div className="mt-auto pt-5">
        {buttonLabel ? (
          <Button asChild variant="brand" className="w-full">
            <Link href={checkoutHref(card.productId)}>{buttonLabel}</Link>
          </Button>
        ) : null}
        {extendNotice ? <p className="mt-2 break-keep text-xs leading-5 text-[var(--studio-muted)]">{extendNotice}</p> : null}
        {loginRequired ? <p className="mt-2 break-keep text-xs leading-5 text-[var(--studio-muted)]">{loginRequired}</p> : null}
      </div>
    </article>
  )
}

export function PassesView({ content, policy, open, loggedIn, cards, holdings, loadFailed, checkoutHref, upcomingNotice }: PassesViewProps) {
  const { text, fill } = textsOf(content)
  const policyValues: MarketPassContentValues = policy ? { '{하루상한}': policy.dailyDownloadLimit, '{환불기간}': policy.refundDays } : {}
  const holdingsTitle = text('mypage.cardTitle')
  const scopeDescription = text('passesPage.scopeDescription')
  const refundNotice = fill('passesPage.refundNotice', policyValues)
  const cautions = (content?.lists['passesPage.cautions'] ?? []).map((line) => fillMarketPassText(line, policyValues))
  const showCards = !loadFailed && open && cards.length > 0
  const emptyText = loadFailed
    ? text('common.genericError')
    : !open
      ? text('passesPage.comingSoon')
      : text('passesPage.noProducts')

  return (
    <>
      <StudioPageHeader title={text('passesPage.title') ?? ''} description={text('passesPage.intro') ?? undefined} />
      <StudioContainer className="flex flex-col gap-8 py-8 sm:py-10">
        {upcomingNotice}

        {holdings.length > 0 ? (
          <section className="rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)] p-5">
            {holdingsTitle ? (
              <h2 className="text-base font-bold text-[var(--studio-ink)]">
                <Link href="/mypage/passes" className="underline-offset-4 hover:underline focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)]">
                  {holdingsTitle}
                </Link>
              </h2>
            ) : null}
            <ul className="mt-2 space-y-1.5 break-keep text-sm leading-6 text-[var(--studio-text)]">
              {holdings.flatMap((holding) => mineLines(content, holding.subjectLabel, holding.mine).map((line) => (
                <li key={`${holding.workspaceSubject}:${line}`}>{line}</li>
              )))}
            </ul>
          </section>
        ) : null}

        {showCards && scopeDescription ? (
          <p className="break-keep text-sm leading-6 text-[var(--studio-muted)]">{scopeDescription}</p>
        ) : null}

        {showCards ? (
          <div className="grid min-w-0 gap-5 md:grid-cols-2 xl:grid-cols-3">
            {cards.map((card) => (
              <PassCard key={card.productId} card={card} content={content} policy={policy} loggedIn={loggedIn} checkoutHref={checkoutHref} />
            ))}
          </div>
        ) : emptyText ? (
          <p className="rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)] px-5 py-12 text-center break-keep text-base font-semibold text-[var(--studio-text)]">
            {emptyText}
          </p>
        ) : null}

        {refundNotice ? (
          <section className="rounded-[var(--studio-radius-card)] border-2 border-[var(--studio-primary)] bg-[var(--studio-surface)] p-5 sm:p-6">
            <p className="whitespace-pre-line break-keep text-base font-bold leading-7 text-[var(--studio-ink)]">{refundNotice}</p>
          </section>
        ) : null}

        {cautions.length > 0 ? (
          <ul className="list-disc space-y-1.5 break-keep pl-5 text-sm leading-6 text-[var(--studio-muted)]">
            {cautions.map((line) => <li key={line}>{line}</li>)}
          </ul>
        ) : null}
      </StudioContainer>
    </>
  )
}
