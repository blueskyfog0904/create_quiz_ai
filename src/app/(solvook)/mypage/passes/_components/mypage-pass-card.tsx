import Link from 'next/link'
import { formatKstDateTime } from '@/lib/kst-date-format'
import type { MarketPassStatus, MarketPassStatusSubject } from '@/lib/market-pass'
import type { MarketPassContent } from '@/lib/market-pass-content'
import { passGrantStatusLabelKey, passText } from './pass-period-model'

// 32번 묶음 10-5: 마이페이지 홈 '회원권' 카드 — 과목별 상태·만료일·오늘 N/상한. 회원권이 없으면 카드를 감추고 판매 중이면 링크 한 줄.
// 글은 DB 문구(market_pass_content)다. 상태 판정은 get_market_pass_status 값을 그대로 쓴다.

function liveGrants(subject: MarketPassStatusSubject) {
  return subject.grants.filter((grant) => !grant.isExpired && (grant.status === 'active' || grant.status === 'refund_pending' || grant.status === 'held'))
}

function subjectLine(subject: MarketPassStatusSubject, content: MarketPassContent | null): { status: string | null; detail: string | null; today: string | null } {
  const grants = liveGrants(subject)
  const now = grants.find((grant) => !grant.isFuture)
  const values = { '{과목}': subject.subjectLabel }
  if (subject.hasActivePass && subject.chainEndsAt) {
    return {
      status: passText(content, 'common.statusLabels.active'),
      detail: passText(content, 'passesPage.myStatusActive', { ...values, '{만료일}': formatKstDateTime(subject.chainEndsAt) }),
      today: passText(content, 'itemDetail.todayCountLabel', { ...values, '{오늘수}': subject.todayCount, '{하루상한}': subject.dailyLimit }),
    }
  }
  if (now) {
    // 환불 요청 처리 중·확인 중
    return { status: passText(content, `common.statusLabels.${passGrantStatusLabelKey(now)}`), detail: null, today: null }
  }
  const next = grants.find((grant) => grant.isFuture)
  return {
    status: passText(content, 'common.statusLabels.next'),
    detail: next ? passText(content, 'passesPage.myStatusNext', { ...values, '{다음시작일}': formatKstDateTime(next.startsAt), '{시작일}': formatKstDateTime(next.startsAt) }) : null,
    today: null,
  }
}

export function MypagePassCard({ status, content, className }: { status: MarketPassStatus; content: MarketPassContent | null; className: string }) {
  const owned = status.subjects.filter((subject) => liveGrants(subject).length > 0)
  const title = passText(content, 'mypage.cardTitle')

  if (owned.length === 0) {
    const emptyText = passText(content, 'mypage.cardEmpty')
    if (!emptyText || !status.subjects.some((subject) => subject.purchasable)) return null
    return (
      <Link
        href="/passes"
        className={`${className} flex min-h-11 items-center justify-between gap-3 outline-none transition-colors hover:border-[var(--studio-primary-border)] focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)]`}
      >
        {title ? <span className="text-sm font-bold text-[var(--studio-ink)] break-keep">{title}</span> : null}
        <span className="text-sm text-[var(--studio-muted)] break-keep">{emptyText} →</span>
      </Link>
    )
  }

  return (
    <Link
      href="/mypage/passes"
      className={`${className} block outline-none transition-colors hover:border-[var(--studio-primary-border)] focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)]`}
    >
      {title ? <span className="text-sm font-bold text-[var(--studio-ink)] break-keep">{title}</span> : null}
      <ul className="mt-3 space-y-2">
        {owned.map((subject) => {
          const line = subjectLine(subject, content)
          return (
            <li key={subject.workspaceSubject} className="text-sm text-[var(--studio-text)] break-keep">
              <span className="font-semibold text-[var(--studio-ink)]">{subject.subjectLabel}</span>
              {line.status ? <span className="ml-2 inline-flex items-center rounded-full bg-[var(--studio-primary-soft)] px-2 py-0.5 text-xs font-semibold text-[var(--studio-primary)]">{line.status}</span> : null}
              {line.detail ? <span className="mt-0.5 block">{line.detail}</span> : null}
              {line.today ? <span className="mt-0.5 block text-xs text-[var(--studio-muted)]">{line.today}</span> : null}
            </li>
          )
        })}
      </ul>
    </Link>
  )
}
