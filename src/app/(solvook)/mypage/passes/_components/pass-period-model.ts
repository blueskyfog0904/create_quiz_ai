// 32번 묶음 10-5·7-1: 마이페이지 회원권 화면의 기간 카드 규칙(순수 — 화면과 시험이 같이 쓴다).
// 판정은 DB 한 곳(get_market_pass_status)이다: [환불 요청]은 canRequestRefund, [요청 취소]는 canWithdrawRequest 가 참일 때만 보인다
// (화면이 기한·받은 수를 따로 계산하지 않는다). 글은 모두 DB 문구(market_pass_content)이고 없으면 그 줄을 비운다.
import { formatKstDateTime } from '@/lib/kst-date-format'
import { formatMarketDownloadLastDay } from '@/lib/market-download-period'
import type { MarketPassStatusGrant, MarketPassStatusLabelKey, MarketPassStatusSubject } from '@/lib/market-pass'
import { fillMarketPassText, type MarketPassContent, type MarketPassContentTextPath, type MarketPassContentValues } from '@/lib/market-pass-content'

// 기간 상태 이름표 키: 이용 중(active)은 시각으로 다음 기간·만료를 나눈다. 그 밖은 기간 상태 그대로.
export function passGrantStatusLabelKey(grant: Pick<MarketPassStatusGrant, 'status' | 'isFuture' | 'isExpired'>): MarketPassStatusLabelKey {
  if (grant.status !== 'active') return grant.status
  if (grant.isFuture) return 'next'
  if (grant.isExpired) return 'expired'
  return 'active'
}

export function passText(content: MarketPassContent | null, path: MarketPassContentTextPath, values: MarketPassContentValues = {}): string | null {
  const template = content?.texts[path]
  return template ? fillMarketPassText(template, values) : null
}

export interface PassPeriodView {
  grantId: string
  statusLabel: string | null
  startsAt: string
  endsAt: string
  refundInfo: string | null
  requestedText: string | null
  rejectedText: string | null
  canRequestRefund: boolean
  // [요청 취소]를 보일 때만 요청 id
  withdrawRequestId: string | null
  refundConfirmText: string | null
  withdrawConfirmText: string | null
}

export function buildPassPeriodView(
  grant: MarketPassStatusGrant,
  subject: Pick<MarketPassStatusSubject, 'subjectLabel'>,
  content: MarketPassContent | null
): PassPeriodView {
  const values: MarketPassContentValues = {
    '{과목}': subject.subjectLabel,
    '{시작일}': formatKstDateTime(grant.startsAt),
    '{만료일}': formatKstDateTime(grant.endsAt),
    '{기간}': grant.durationDays,
    '{가격}': grant.amount,
    '{받은수}': grant.refund.downloadCount,
  }
  if (grant.refund.deadline) values['{환불기한}'] = formatMarketDownloadLastDay(grant.refund.deadline)
  const open = grant.openRequest
  if (open) values['{요청시각}'] = formatKstDateTime(open.requestedAt)
  // 거절 안내는 그 뒤에 다시 요청하지 않았고(열린 요청 없음) 거절 뒤 요청 취소도 없을 때만
  const rejected = grant.lastRejected
  const showRejected = Boolean(rejected) && !open
    && !(grant.lastWithdrawnAt && rejected && new Date(grant.lastWithdrawnAt).getTime() > new Date(rejected.rejectedAt).getTime())

  return {
    grantId: grant.grantId,
    statusLabel: passText(content, `common.statusLabels.${passGrantStatusLabelKey(grant)}`),
    startsAt: values['{시작일}'] as string,
    endsAt: values['{만료일}'] as string,
    refundInfo: grant.refund.deadline && grant.status !== 'refunded' && grant.status !== 'revoked'
      ? passText(content, 'mypage.periodRefundInfo', values)
      : null,
    requestedText: open?.origin === 'member_request' ? passText(content, 'mypage.refundRequested', values) : null,
    rejectedText: showRejected && rejected ? passText(content, 'mypage.refundRequestRejected', { ...values, '{사유}': rejected.reason }) : null,
    canRequestRefund: grant.refund.canRequestRefund === true,
    withdrawRequestId: open?.canWithdrawRequest === true ? open.requestId : null,
    refundConfirmText: passText(content, 'mypage.refundConfirm', values),
    withdrawConfirmText: passText(content, 'mypage.refundWithdrawConfirm', values),
  }
}

// [환불 요청] 확인 창: 창을 열 때 멱등키를 하나 만든다. 같은 창에서 확인을 두 번 눌러도(재시도 포함) 같은 키를 보내고,
// 창을 닫았다 다시 열면(요청 취소 뒤 다시 요청 포함) 새 키를 만든다.
export interface PassRefundDialogState {
  grantId: string
  requestKey: string
}

export function openPassRefundDialog(grantId: string, makeKey: () => string = () => crypto.randomUUID()): PassRefundDialogState {
  return { grantId, requestKey: makeKey() }
}
