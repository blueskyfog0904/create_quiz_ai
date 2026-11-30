// 28번 묶음(계획 docs/plan-bundle28-download-period.md 6-3): 관리자 [기한 다시 열기] 창의 날짜 셈(순수 — 요청·DB 없음).
// 주문의 기한은 '받을 수 있는 마지막 날의 다음 날 00:00 한국 시간'이다(market-refund-rules.ts 의 마감 식과 같은 경계).
// 최종 판정(새 기한이 지금 기한과 지금 시각보다 뒤인지, 직원 한도)은 DB 함수 admin_extend_market_download 가 한다.
const KST_OFFSET_MS = 9 * 60 * 60 * 1000
const DAY_MS = 24 * 60 * 60 * 1000

// 기한 → 받을 수 있는 마지막 날(한국 날짜 YYYY-MM-DD)
export function marketDownloadLastDayOf(deadline: string | Date): string {
  return new Date(new Date(deadline).getTime() - 1 + KST_OFFSET_MS).toISOString().slice(0, 10)
}

// 마지막 날(한국 날짜 YYYY-MM-DD) → 기한(그 날 24:00 한국 시간)
export function marketDownloadDeadlineOfLastDay(day: string): Date {
  return new Date(new Date(`${day}T00:00:00+09:00`).getTime() + DAY_MS)
}

// 고를 수 있는 가장 이른 마지막 날: 지금 기한의 다음 날과 오늘(한국 날짜) 중 늦은 날.
export function minMarketDownloadExtensionLastDay(expiresAt: string | Date, now: Date): string {
  const dayAfterCurrent = marketDownloadLastDayOf(new Date(new Date(expiresAt).getTime() + DAY_MS))
  const today = new Date(now.getTime() + KST_OFFSET_MS).toISOString().slice(0, 10)
  return dayAfterCurrent > today ? dayAfterCurrent : today
}

// 지금 기한에서 고른 날까지 늘어나는 날 수
export function marketDownloadExtensionAddedDays(expiresAt: string | Date, newLastDay: string): number {
  return Math.round((marketDownloadDeadlineOfLastDay(newLastDay).getTime() - new Date(expiresAt).getTime()) / DAY_MS)
}
