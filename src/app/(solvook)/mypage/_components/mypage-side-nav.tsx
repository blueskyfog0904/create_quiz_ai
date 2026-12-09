'use client'

import Link from 'next/link'
import { usePathname } from 'next/navigation'
import { MEMBER_RESTRICTION_PAGE_PATH } from '@/lib/member-suspension'

// 마이페이지 메뉴: PC는 왼쪽 세로 목록(비슷한 메뉴끼리 묶음 상자), 모바일은 위쪽 가로 스크롤 목록.
// 메뉴 오른쪽(모바일은 이름 뒤)에 이모지를 붙인다. 이모지는 꾸밈이라 화면 낭독에서는 뺀다.
interface MenuItem {
  href: string
  label: string
  emoji: string
}

const PASSES_MENU_HREF = '/mypage/passes'

const MENU_GROUPS: readonly { label: string; items: readonly MenuItem[] }[] = [
  {
    label: '내 자료',
    items: [
      { href: '/mypage', label: '마이페이지 홈', emoji: '🏠' },
      { href: '/library', label: '자료 보관함', emoji: '📚' },
    ],
  },
  {
    label: '결제',
    items: [
      { href: '/mypage/credits', label: '크레딧 관리', emoji: '🪙' },
      { href: '/mypage/payments', label: '결제 내역', emoji: '🧾' },
      // 32번 연간 회원권(계획 10-1 — 메뉴 이름표는 코드 고정, D13 예외)
      { href: PASSES_MENU_HREF, label: '회원권', emoji: '🎫' },
    ],
  },
  {
    label: '도움',
    items: [
      { href: '/mypage/support', label: '고객지원', emoji: '🎧' },
      { href: '/mypage/notifications', label: '알림', emoji: '🔔' },
    ],
  },
  {
    label: '계정',
    items: [
      { href: '/mypage/profile', label: '내정보 관리', emoji: '👤' },
      { href: '/mypage/consents', label: '선택 동의 관리', emoji: '✅' },
      { href: '/mypage/withdraw', label: '회원 탈퇴', emoji: '🚪' },
    ],
  },
]

function isActive(pathname: string, href: string) {
  return href === '/mypage' ? pathname === '/mypage' : pathname === href || pathname.startsWith(`${href}/`)
}

// 12번: 이용 제한 안내 화면 메뉴는 정지 중일 때만(탈퇴 앞에 둔다). 이름은 정책 문구(안내 화면 제목)로 받는다.
// 32번: 회원권 메뉴는 showPasses 일 때만(회원 공개 꺼짐이면 관리자 계정·회원권 기록 있는 회원만 — isMarketPassVisible).
export function MypageSideNav({ restrictionLabel = null, showPasses = false }: { restrictionLabel?: string | null; showPasses?: boolean }) {
  const pathname = usePathname()
  const baseGroups = showPasses
    ? MENU_GROUPS
    : MENU_GROUPS.map((group) => ({ ...group, items: group.items.filter((item) => item.href !== PASSES_MENU_HREF) }))
  const groups = restrictionLabel
    ? baseGroups.map((group, index) => (index === baseGroups.length - 1
      ? { ...group, items: [...group.items.slice(0, -1), { href: MEMBER_RESTRICTION_PAGE_PATH, label: restrictionLabel, emoji: '⚠️' }, ...group.items.slice(-1)] }
      : group))
    : baseGroups

  return (
    <nav aria-label="마이페이지 메뉴" className="mb-6 lg:mb-0">
      {/* 모바일: 묶음 없이 한 줄 가로 스크롤 */}
      <ul className="-mx-4 flex gap-1 overflow-x-auto border-b border-[var(--studio-border)] px-4 lg:hidden">
        {groups.flatMap((group) => group.items).map((item) => {
          const active = isActive(pathname, item.href)
          return (
            <li key={item.href} className="shrink-0">
              <Link
                href={item.href}
                aria-current={active ? 'page' : undefined}
                className={`flex min-h-11 items-center gap-1.5 whitespace-nowrap border-b-2 px-3 text-sm outline-none transition-colors focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)] ${active
                  ? 'border-[var(--studio-primary)] font-bold text-[var(--studio-primary)]'
                  : 'border-transparent font-medium text-[var(--studio-muted)] hover:text-[var(--studio-ink)]'
                  }`}
              >
                {item.label}
                <span aria-hidden="true">{item.emoji}</span>
              </Link>
            </li>
          )
        })}
      </ul>

      {/* PC: 묶음 상자 */}
      <div className="hidden lg:block">
        <p className="px-1 text-lg font-bold text-[var(--studio-ink)]">마이페이지</p>
        {groups.map((group) => (
          <section key={group.label} aria-label={group.label}>
            <p aria-hidden="true" className="mb-1 mt-3 px-2.5 text-[11px] font-bold tracking-wide text-[var(--studio-muted)]">{group.label}</p>
            <ul className="flex flex-col gap-0.5 rounded-[10px] border border-[var(--studio-border)] bg-[var(--studio-surface)] p-1">
              {group.items.map((item) => {
                const active = isActive(pathname, item.href)
                return (
                  <li key={item.href}>
                    <Link
                      href={item.href}
                      aria-current={active ? 'page' : undefined}
                      className={`flex min-h-10 items-center justify-between gap-2 rounded-lg px-2.5 text-sm outline-none transition-colors focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)] ${active
                        ? 'bg-[var(--studio-primary-soft)] font-bold text-[var(--studio-primary)]'
                        : 'font-medium text-[var(--studio-muted)] hover:bg-[var(--studio-background)] hover:text-[var(--studio-ink)]'
                        }`}
                    >
                      <span className="min-w-0 break-keep">{item.label}</span>
                      <span aria-hidden="true" className="shrink-0 text-base leading-none">{item.emoji}</span>
                    </Link>
                  </li>
                )
              })}
            </ul>
          </section>
        ))}
      </div>
    </nav>
  )
}
