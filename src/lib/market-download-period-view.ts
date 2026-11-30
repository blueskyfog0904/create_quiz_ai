// 28번 묶음(계획 docs/plan-bundle28-download-period.md 6-1·8-2 ⑥⑧): 자료 보관함·상품 상세가 같이 쓰는 다운로드 기간 표시 규칙(순수 — 요청·DB 없음).
// 주문별 날짜와 '다운로드 기간 종료'는 설정 값과 관계없이 주문에 찍힌 기한만 보고 그린다(끄기 뒤에도 서버가 계속 막는다).
// '기간 제한 없음' 이름표는 설정에 두 일수가 있을 때만(시행 전에는 지금 모습 그대로) 보인다.
import { formatMarketDownloadLastDay, isMarketDownloadLastDay } from '@/lib/market-download-period'
import { fillMarketDownloadDate } from '@/lib/market-purchase-policy'
import { formatMarketRefundLastDay } from '@/lib/market-refund-rules'

// 코드에 두는 짧은 이름표(계획 6-1·Q5 기본값 — '환불 심사 중 (다운로드 제한)'과 같은 상태 이름표). 문장은 모두 DB 값이다.
export const MARKET_DOWNLOAD_PERIOD_LABELS = {
  rowName: '다운로드 기간',
  lastDay: '오늘까지',
  expired: '다운로드 기간 종료',
  unlimited: '기간 제한 없음',
} as const

// 상품 상세 '구매 전 확인' 전용 배지(지금 설정 값). 이미 산 주문을 보이는 화면에는 쓰지 않는다 — 그 주문의 날짜를 보인다.
export function formatMarketDownloadPeriodBadge(period: { downloadHoldDays: number; downloadAfterDays: number }): string {
  return `보관 ${period.downloadHoldDays}일·받은 뒤 ${period.downloadAfterDays}일`
}

export interface MarketDownloadPeriodFile {
  downloadExpiresAt?: string | null
  downloadStarted?: boolean
  downloadExpired?: boolean
  pendingRefundBlocked?: boolean
}

// 지금 받을 수 없는 파일(환불 심사 중이거나 다운로드 기간 종료). 버튼을 막고, 중복 PDF 정리에서는 '받을 수 없는 쪽'으로 본다.
export function isMarketDownloadFileBlocked(file: MarketDownloadPeriodFile): boolean {
  return Boolean(file.pendingRefundBlocked || file.downloadExpired)
}

// 자료 보관함의 받기 버튼 목록(받은 뒤 알림도 이 목록으로 '아직 받지 않은 파일'을 센다 — market-download-reminders-server.ts).
// 문제(PDF)의 PDF와 문제(HWP)에 포함된 PDF는 동일 내용이므로, 전자가 있으면 후자를 숨긴다.
// categorySlug가 null이면(매핑 실패) 숨기지 않는 방향으로만 퇴화한다(fail-safe).
// 단, 전자가 모두 받을 수 없고(환불 심사 중·다운로드 기간 종료) 후자 중 받을 수 있는 것이 있으면 반대로 전자를 숨긴다(받을 수 있는 쪽을 남긴다).
export function dedupeQuestionPdfFiles<T extends MarketDownloadPeriodFile & { categorySlug: string | null; fileTypeCode: string }>(files: T[]): T[] {
  const isPdfOf = (file: T, slug: string) => (
    file.categorySlug === slug && file.fileTypeCode.toLowerCase() === 'pdf'
  )
  const questionPdfPdfs = files.filter((file) => isPdfOf(file, 'question_pdf'))
  if (questionPdfPdfs.length === 0) return files
  const hiddenSlug = questionPdfPdfs.every((file) => isMarketDownloadFileBlocked(file)) &&
    files.some((file) => isPdfOf(file, 'question_hwp') && !isMarketDownloadFileBlocked(file))
    ? 'question_pdf'
    : 'question_hwp'
  return files.filter((file) => !isPdfOf(file, hiddenSlug))
}

export interface MarketDownloadPeriodLine {
  key: string
  // hold = 받기 전(보관 기한), redownload = 받은 뒤(다시 받는 기한), unlimited = 기한 없는 주문
  kind: 'hold' | 'redownload' | 'unlimited'
  // 날짜를 채운 DB 문장. 문장이 없으면(키가 비었거나 깨짐) 줄 이름 + 날짜 — 날짜 자체는 숨기지 않는다. 기한 없는 주문은 '기간 제한 없음'.
  text: string
  // 오늘이 받을 수 있는 마지막 날('오늘까지' 강조)
  lastDay: boolean
  // 파일마다 기한이 달라 줄이 여러 개일 때만: 이 줄에 해당하는 버튼 이름
  fileLabels: string[]
}

// 한 줄(보관함의 상품 줄, 상품 상세의 자료 줄)에 보이는 받을 수 있는 파일들의 기한 줄. 이른 기한이 먼저, 기한 없는 주문이 마지막이다.
// 받을 수 없는 파일(환불 심사 중·기간 종료)은 줄을 만들지 않는다(그쪽은 상태 이름표가 알린다).
export function buildMarketDownloadPeriodLines(
  files: Array<MarketDownloadPeriodFile & { label: string }>,
  texts: { libraryHoldDeadlineNotice: string | null; libraryRedownloadDeadlineNotice: string | null } | null,
  options: { showUnlimited: boolean; now?: Date }
): MarketDownloadPeriodLine[] {
  const groups = new Map<string, { kind: MarketDownloadPeriodLine['kind']; expiresAt: string | null; labels: string[] }>()
  for (const file of files) {
    if (isMarketDownloadFileBlocked(file)) continue
    const expiresAt = file.downloadExpiresAt ?? null
    if (!expiresAt && !options.showUnlimited) continue
    const kind = !expiresAt ? 'unlimited' : file.downloadStarted ? 'redownload' : 'hold'
    const key = `${kind}:${expiresAt ?? ''}`
    const group = groups.get(key) ?? { kind, expiresAt, labels: [] }
    if (file.label && !group.labels.includes(file.label)) group.labels.push(file.label)
    groups.set(key, group)
  }
  const ordered = Array.from(groups.entries()).sort(([, a], [, b]) => {
    if (a.expiresAt === null || b.expiresAt === null) return a.expiresAt === null ? 1 : -1
    return new Date(a.expiresAt).getTime() - new Date(b.expiresAt).getTime()
  })
  return ordered.map(([key, group]) => {
    const sentence = group.kind === 'hold' ? texts?.libraryHoldDeadlineNotice : texts?.libraryRedownloadDeadlineNotice
    return {
      key,
      kind: group.kind,
      text: group.expiresAt === null
        ? MARKET_DOWNLOAD_PERIOD_LABELS.unlimited
        : sentence
          ? fillMarketDownloadDate(sentence, formatMarketDownloadLastDay(group.expiresAt))
          : `${MARKET_DOWNLOAD_PERIOD_LABELS.rowName} ${formatMarketRefundLastDay(group.expiresAt)}`,
      lastDay: isMarketDownloadLastDay(group.expiresAt, options.now),
      fileLabels: ordered.length > 1 ? group.labels : [],
    }
  })
}

// 구매 완료 창(8-2 ⑤): 방금 산 주문들 가운데 기한이 있는 주문의 가장 이른 두 날짜(받을 수 있는 마지막 기한·환불 신청 마감).
// 한 번의 결제로 생긴 주문은 같은 시각·같은 동의 값이라 날짜가 같다. 기한 있는 주문이 없으면(시행 전) null — 창은 지금 모습 그대로다.
export function pickMarketPurchaseCompleteDeadlines(
  orders: Array<{ downloadExpiresAt?: string | null; refundDeadline?: string | null }>
): { downloadExpiresAt: string; refundDeadline: string | null } | null {
  const withPeriod = orders.filter((order): order is { downloadExpiresAt: string; refundDeadline?: string | null } => typeof order.downloadExpiresAt === 'string')
  if (withPeriod.length === 0) return null
  const earliest = (values: string[]) => values.reduce((min, value) => (new Date(value).getTime() < new Date(min).getTime() ? value : min))
  const refundDeadlines = withPeriod.flatMap((order) => (typeof order.refundDeadline === 'string' ? [order.refundDeadline] : []))
  return {
    downloadExpiresAt: earliest(withPeriod.map((order) => order.downloadExpiresAt)),
    refundDeadline: refundDeadlines.length > 0 ? earliest(refundDeadlines) : null,
  }
}
