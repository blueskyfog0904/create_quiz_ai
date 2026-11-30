// 28번 묶음(계획 docs/plan-bundle28-download-period.md 1-4·5절·6-1·8-2): 주문의 다운로드 기한을 다루는 순수 함수(요청·DB 없음).
// 화면·서버가 같이 쓴다. 기한은 주문 열 market_purchase_orders.download_expires_at 이고(없으면 기한 없음) 판정은 '지금 < 기한'이다.
// 날짜 셈법은 환불 마감과 같은 식을 쓴다(기준일의 다음 날부터 N일째 되는 날 24:00 한국 시간 — market-refund-rules.ts, DB market_refund_deadline).
import { formatMarketRefundLastDay, marketRefundDeadline } from '@/lib/market-refund-rules'

const DAY_MS = 24 * 60 * 60 * 1000

// 기한이 남았는가. 기한이 없으면(시행 전 구매·끄기 뒤 구매) 늘 받을 수 있다.
export function isMarketDownloadPeriodOpen(expiresAt: string | Date | null | undefined, now: Date = new Date()): boolean {
  if (!expiresAt) return true
  return now.getTime() < new Date(expiresAt).getTime()
}

// 오늘이 받을 수 있는 마지막 날인가(한국 날짜). 기한은 늘 마지막 날의 다음 날 00:00 한국 시간이라 '남은 시간이 하루 이하'와 같다.
export function isMarketDownloadLastDay(expiresAt: string | Date | null | undefined, now: Date = new Date()): boolean {
  if (!expiresAt) return false
  const left = new Date(expiresAt).getTime() - now.getTime()
  return left > 0 && left <= DAY_MS
}

// 날짜 문장의 {날짜} 자리에 넣는 글: 'N월 N일(한국 시간)'. 뒤의 '까지'는 DB 문장이 가진다(환불 칸의 '…까지' 표시에서 끝말만 뗀다).
export function formatMarketDownloadLastDay(expiresAt: string | Date): string {
  return formatMarketRefundLastDay(expiresAt).replace(/까지$/, '')
}

// 지금 처음 받으면 찍히는 기한: 받은 날의 다음 날부터 downloadAfterDays 일째 되는 날 24:00 한국 시간.
// DB 트리거(다운로드 기록 AFTER INSERT)가 market_refund_deadline(기록 시각, download_after_days) 로 찍는 값과 같은 식이다.
// downloadAfterDays 는 설정의 지금 값이 아니라 그 주문에 고정된 값을 넘긴다(파일마다 내려 주는 downloadAfterDays).
export function marketFirstDownloadDeadline(downloadAfterDays: number, now: Date = new Date()): Date {
  return marketRefundDeadline(now, downloadAfterDays)
}

// 처음 받기 확인 창(8-2 ⑭)을 띄울 파일인가: 받기가 붙을 주문이 기간이 있는 주문이고 아직 처음 받기 전이며, 지금 받을 수 있는 파일.
export function needsFirstDownloadConfirm(file: {
  downloadStarted?: boolean
  downloadAfterDays?: number | null
  downloadExpired?: boolean
  pendingRefundBlocked?: boolean
}): boolean {
  return !file.downloadExpired && !file.pendingRefundBlocked && !file.downloadStarted
    && typeof file.downloadAfterDays === 'number'
}

// 기한이 끝난 뒤 받기를 누르면 다운로드 route 가 자료 보관함으로 303 이동시키며 붙이는 표시(?download=expired).
// 자료 보관함 화면은 이 값이 있을 때 안내 띠(DB 문구 downloadExpiredNotice)를 보인다.
export const MARKET_DOWNLOAD_EXPIRED_QUERY_KEY = 'download'
export const MARKET_DOWNLOAD_EXPIRED_QUERY_VALUE = 'expired'
