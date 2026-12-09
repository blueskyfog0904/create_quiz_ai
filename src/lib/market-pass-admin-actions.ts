// 32번 묶음(연간 회원권) 7-2·11-5: 대표 돈 처리·주문 수동 확인·기간 조정의 관리자 화면 규칙(순수 — 화면과 route 가 같이 쓴다).
// 회원에게 보이는 글이 아니라 관리자 화면 문구라 코드에 둔다(계획 7-2 '관리자 화면 문구 — 코드'). 판정·거절은 DB 함수가 한다.

export const MARKET_PASS_ADMIN_GENERAL_ERROR = '처리하지 못했습니다. 화면을 새로고침해 지금 상태를 확인한 뒤 다시 시도해 주세요.'

// DB 함수(M2)가 돌려주는 코드 → 관리자 안내. 목록에 없는 코드는 일반 안내와 코드를 함께 보인다.
const MARKET_PASS_ADMIN_CODE_MESSAGES: Record<string, string> = {
  // 환불 판정(get_market_pass_refund_eligibility)
  PASS_REFUND_GRANT_NOT_FOUND: '기간을 찾지 못했어요.',
  PASS_REFUND_NOT_COMPLETED: '결제가 완료된 주문이 아니에요.',
  PASS_REFUND_PROVIDER_UNVERIFIED: '결제 사실이 확인되지 않은 주문이에요.',
  PASS_REFUND_PROVIDER_CANCELLED: '페이앱 취소 통보를 처리하는 중이에요.',
  PASS_REFUND_ALREADY_OPEN: '이 기간에 이미 열린 환불 작업이 있어요.',
  PASS_REFUND_REQUEST_NOT_PENDING: '처리 대기 중인 요청이 아니에요(회원이 취소했거나 이미 처리됐어요).',
  PASS_REFUND_NOT_ACTIVE: '환불할 수 있는 기간 상태가 아니에요.',
  PASS_REFUND_DOWNLOADED: '이 기간에 받은 자료가 있어요.',
  PASS_REFUND_PERIOD_ENDED: '환불 기한이 지났어요.',
  // 대표 처리·거절·재처리·수동 완료
  PASS_REFUND_INPUT_INVALID: '입력한 내용이 올바르지 않아요.',
  PASS_REFUND_OWNER_ONLY: '대표만 할 수 있어요.',
  PASS_REFUND_NOTE_PII: '메모에 개인정보로 보이는 글이 있어요. 지우고 다시 시도해 주세요.',
  PASS_REFUND_REQUEST_INVALID: '회원 환불 요청을 찾지 못했어요.',
  PASS_REFUND_REJECT_REASON_INVALID: '회원에게 보일 거절 사유를 300자 이내로 적어 주세요.',
  PASS_REFUND_REJECT_REASON_PII: '거절 사유에 개인정보로 보이는 글이 있어요. 지우고 다시 거절해 주세요.',
  PASS_REFUND_REJECT_CONSOLE_UNCONFIRMED: '페이앱 콘솔에서 이 결제가 취소되지 않았음을 확인해 주세요.',
  PASS_REFUND_REJECT_CANCEL_PENDING: '페이앱 취소 통보를 처리하는 중이라 거절할 수 없어요.',
  PASS_REFUND_REJECT_ACK_REQUIRED: '환불 조건을 충족하는 요청이에요. 경고를 확인한 뒤에만 거절할 수 있어요.',
  PASS_REFUND_RETRY_NOT_PENDING: '재처리 대기 중인 작업이 아니에요.',
  PASS_REFUND_RECHECK_FAILED: '다시 확인이 맞지 않아 수동 확인으로 보냈어요. 페이앱 콘솔을 확인한 뒤 [수동 완료]로 닫아 주세요.',
  PASS_REFUND_RETRY_PENDING: '결과를 모르는 작업이에요. 콘솔에서 이미 취소됐으면 ‘취소됨 + 콘솔 취소’로, 아니면 먼저 [재처리]해 주세요.',
  PASS_REFUND_MANUAL_NOT_ALLOWED: '수동 완료할 수 있는 작업 상태가 아니에요.',
  PASS_REFUND_AMOUNT_MISMATCH: '금액이 주문 금액과 달라요.',
  PASS_REFUND_CANCEL_IN_FLIGHT: '페이앱 취소가 진행 중일 수 있어요. 10분 뒤 콘솔을 다시 확인하세요.',
  PASS_REFUND_ALREADY_PROVIDER_CANCELLED: '이미 페이앱에서 취소된 기록이 있어요. ‘취소됨 + 콘솔 취소’로만 닫을 수 있어요(이중 환불 방지).',
  PASS_REFUND_METHOD_MISMATCH: '콘솔 결과와 처리 방법이 맞지 않아요.',
  PASS_REFUND_CANCEL_PENDING: '아직 처리되지 않은 부분취소 통보가 있어요. 통보 처리 뒤에 닫아 주세요.',
  PASS_REFUND_GRANT_STATE_INVALID: '기간·주문 상태가 바뀌었어요. 새로고침해 주세요.',
  PASS_REFUND_GRANT_STATE_CHANGED: '기간 상태가 바뀌었어요. 새로고침해 주세요.',
  // 주문 수동 확인(resolve_market_pass_order_review)
  PASS_REVIEW_INPUT_INVALID: '입력한 내용이 올바르지 않아요(사유·mul_no·결제 시각·방법을 확인해 주세요).',
  PASS_REVIEW_FORBIDDEN: '주문 수동 확인 권한이 없어요.',
  PASS_REVIEW_ORDER_NOT_FOUND: '주문을 찾지 못했어요.',
  PASS_REVIEW_NOT_PENDING: '수동 확인 대기 중인 주문이 아니에요.',
  PASS_REVIEW_ORDER_CLOSED: '이미 닫힌 주문이에요.',
  PASS_REVIEW_MEMBER_WITHDRAWN: '탈퇴 회원 주문이에요. 대표 [탈퇴 보류 닫기]로 닫아 주세요.',
  PASS_REVIEW_MEMBER_WITHDRAWN_OWNER_ONLY: '탈퇴 회원 주문은 대표만 처리할 수 있어요.',
  PASS_REVIEW_HAS_GRANT: '기간이 있는 주문이에요. 환불 탭의 대표 처리로 닫아 주세요.',
  PASS_REVIEW_ACTION_NOT_ALLOWED: '이 주문 사유에는 쓸 수 없는 동작이에요.',
  PASS_REVIEW_PROVIDER_CANCELLED: '취소·부분취소 표식이 있는 주문이에요.',
  PASS_REVIEW_AMOUNT_MISMATCH: '확인된 결제 금액이 주문 금액과 달라요.',
  PASS_REVIEW_PAID_CONFIRM_OWNER_ONLY: '통보로 확인되지 않은 결제는 대표만 결제 확인할 수 있어요.',
  PASS_REVIEW_MUL_NO_MISMATCH: '주문에 이미 다른 mul_no 가 있어요.',
  PASS_REVIEW_MUL_NO_DUPLICATED: '다른 주문·결제에서 이미 쓴 mul_no 예요.',
  PASS_REVIEW_MUL_NO_FOREIGN: '사이트 밖 판매로 기록된 mul_no 예요.',
  PASS_REVIEW_PAID_AT_INVALID: '결제 시각은 주문을 만든 뒤·지금 이전이어야 해요.',
  PASS_REVIEW_PAYMENT_EVIDENCE: '결제·취소 기록이 있는 주문이라 미결제로 확인할 수 없어요.',
  PASS_REVIEW_CANCEL_OWNER_ONLY: '이 주문의 취소 처리는 대표만 할 수 있어요.',
  PASS_REVIEW_REFERENCE_MISMATCH_CANCELLED: '다른 주문에 잘못 붙은 채 취소된 결제예요. ‘취소됨 + 콘솔 취소’로만 닫을 수 있어요.',
  PASS_REVIEW_METHOD_MISMATCH: '콘솔 결과와 처리 방법이 맞지 않아요.',
  PASS_REVIEW_CANCEL_PENDING: '아직 처리되지 않은 취소 통보가 있어요. 통보 처리 뒤에 닫아 주세요.',
  // 탈퇴 보류 닫기
  PASS_HELD_ORDER_INPUT_INVALID: '입력한 내용이 올바르지 않아요.',
  PASS_HELD_ORDER_OWNER_ONLY: '대표만 할 수 있어요.',
  PASS_HELD_ORDER_INVALID: '탈퇴 보류 주문이 아니에요.',
  PASS_HELD_ORDER_CANCEL_PENDING: '취소 통보가 아직 처리되지 않았어요.',
  PASS_HELD_ORDER_STATE_INVALID: '이 방법으로 닫을 수 있는 주문 상태가 아니에요.',
  // 취소 요청 확인
  PASS_CANCEL_CONFIRM_INPUT_INVALID: '콘솔 확인 메모를 500자 이내로 적어 주세요.',
  PASS_CANCEL_CONFIRM_OWNER_ONLY: '대표만 할 수 있어요.',
  PASS_CANCEL_CONFIRM_NOT_APPLICABLE: '확인 기록을 남길 대상이 아니에요(이미 확인했거나 취소 통보가 왔어요).',
  // 회수·격리 해제
  PASS_REVOKE_INPUT_INVALID: '회수 사유를 500자 이내로 적어 주세요.',
  PASS_REVOKE_OWNER_ONLY: '대표만 할 수 있어요.',
  PASS_REVOKE_GRANT_NOT_FOUND: '기간을 찾지 못했어요.',
  PASS_REVOKE_PROVIDER_CANCELLED: '취소·부분취소 표식이 있는 기간이에요. 환불 탭의 [수동 완료]로 닫아 주세요.',
  PASS_REVOKE_REQUEST_OPEN: '열린 환불 작업이 있는 기간이에요. 대표 처리·[거절]로 끝내 주세요.',
  PASS_REVOKE_NOT_ACTIVE: '이용 중인 기간만 회수할 수 있어요.',
  PASS_HOLD_RELEASE_INPUT_INVALID: '확인 내용을 500자 이내로 적어 주세요.',
  PASS_HOLD_RELEASE_OWNER_ONLY: '대표만 할 수 있어요.',
  PASS_HOLD_RELEASE_NOT_ALLOWED: '격리 해제할 수 있는 경우가 아니에요(관리자 결제 확인 주문의 잘못된 취소만 해제해요).',
  PASS_HOLD_RELEASE_REFERENCE_MISMATCH: '다른 주문의 결제가 잘못 붙은 채 취소된 주문이라 해제할 수 없어요. [수동 완료]로 닫아 주세요.',
}

export function marketPassAdminCodeMessage(code: string | null | undefined): string {
  if (code && Object.hasOwn(MARKET_PASS_ADMIN_CODE_MESSAGES, code)) return MARKET_PASS_ADMIN_CODE_MESSAGES[code]
  return code ? `${MARKET_PASS_ADMIN_GENERAL_ERROR} (${code})` : MARKET_PASS_ADMIN_GENERAL_ERROR
}

// route 응답 상태: 권한 403, 입력 400, 그 밖(상태가 맞지 않음) 409.
export function marketPassAdminCodeStatus(code: string | null | undefined): 400 | 403 | 409 {
  if (!code) return 409
  if (/_OWNER_ONLY$|^PASS_REVIEW_FORBIDDEN$/.test(code)) return 403
  if (/_INPUT_INVALID$|_PII$|^PASS_REFUND_REJECT_REASON_INVALID$/.test(code)) return 400
  return 409
}

// ── 화면 이름표 ────────────────────────────────────────────────────────────────────────────────────────
export const MARKET_PASS_REFUND_JOB_STATUS_LABELS: Record<string, string> = {
  requested: '요청 접수',
  processing: '처리 중',
  retryable_failed: '재처리 대기',
  manual_required: '수동 확인 필요',
  completed: '완료',
  withdrawn: '회원이 취소',
  rejected: '거절',
  dismissed: '해제',
}

export const MARKET_PASS_REFUND_ORIGIN_LABELS: Record<string, string> = {
  member_request: '회원 요청',
  external_cancel: '외부 취소',
  partial_cancel: '부분취소',
}

export const MARKET_PASS_EXTERNAL_METHODS = ['provider_admin_cancel', 'payapp_cancel_request', 'bank_transfer'] as const
export type MarketPassExternalMethod = (typeof MARKET_PASS_EXTERNAL_METHODS)[number]
export const MARKET_PASS_EXTERNAL_METHOD_LABELS: Record<MarketPassExternalMethod, string> = {
  provider_admin_cancel: '페이앱 콘솔에서 취소',
  payapp_cancel_request: '페이앱에 취소 요청',
  bank_transfer: '계좌이체로 돌려줌',
}

export const MARKET_PASS_CONSOLE_RESULTS = ['cancelled', 'not_cancelled'] as const
export type MarketPassConsoleResult = (typeof MARKET_PASS_CONSOLE_RESULTS)[number]
export const MARKET_PASS_CONSOLE_RESULT_LABELS: Record<MarketPassConsoleResult, string> = {
  cancelled: '콘솔에서 취소됨',
  not_cancelled: '콘솔에서 취소 안 됨',
}

// 콘솔 결과별로 고를 수 있는 방법(5-5 수동 완료·5-2 cancel_handled 와 같은 규칙 — DB 가 다시 본다).
// 취소 표식·취소 성공 기록이 있거나 재처리 대기 작업이면 '취소됨 + 콘솔 취소'만.
export function marketPassAllowedMethods(consoleResult: MarketPassConsoleResult): readonly MarketPassExternalMethod[] {
  return consoleResult === 'cancelled' ? ['provider_admin_cancel'] : ['bank_transfer', 'payapp_cancel_request']
}

export const MARKET_PASS_REVIEW_ACTIONS = ['paid_confirmed', 'unpaid_confirmed', 'cancel_handled'] as const
export type MarketPassReviewAction = (typeof MARKET_PASS_REVIEW_ACTIONS)[number]
export const MARKET_PASS_REVIEW_ACTION_LABELS: Record<MarketPassReviewAction, string> = {
  paid_confirmed: '결제 확인(기간 부여)',
  unpaid_confirmed: '미결제 확인',
  cancel_handled: '취소 처리(돌려준 주문 닫기)',
}

// 동작별 실패 코드 허용 목록(resolve_market_pass_order_review 와 같은 목록 — 버튼을 보일지 정할 때만 쓰고, 판정은 DB 가 한다).
const REVIEW_ACTION_FAILURE_CODES: Record<MarketPassReviewAction, readonly string[]> = {
  paid_confirmed: ['PAYAPP_FEEDBACK_MISMATCH', 'PASS_MUL_NO_DUPLICATED', 'PAYAPP_READY_CANCEL_FAILED', 'PASS_FULFILLMENT_RETRY_EXHAUSTED', 'PASS_FULFILLMENT_NOT_RETRYABLE'],
  unpaid_confirmed: ['PAYAPP_READY_CANCEL_FAILED', 'PAYAPP_FEEDBACK_MISMATCH', 'PASS_MUL_NO_DUPLICATED'],
  cancel_handled: ['PAYAPP_FEEDBACK_MISMATCH', 'PASS_MUL_NO_DUPLICATED', 'PAYAPP_PARTIAL_CANCEL', 'PAYAPP_READY_CANCEL_FAILED',
    'PASS_FULFILLMENT_RETRY_EXHAUSTED', 'PASS_FULFILLMENT_NOT_RETRYABLE', 'PAYAPP_CANCEL_HANDLING_FAILED'],
}

export interface MarketPassReviewOrderFacts {
  failureCode: string | null
  paidFeedbackAt: string | null
  adminPaidConfirmedAt: string | null
  observedPaidAmount: number | null
  hasGrant: boolean
  cancelMarker: boolean
  partialCancelMarker: boolean
  withdrawnHold: boolean
  memberWithdrawn: boolean
}

// 이 계정에게 보일 수동 확인 동작(11-5 — 직원: 통보로 확인된 결제 확인·미결제 확인·승인취소 표식 있는 주문의 취소 처리, 그 밖은 대표만).
// 탈퇴 보류 주문·기간이 있는 주문에는 수동 확인 버튼이 없다(대표 [탈퇴 보류 닫기]·환불 경로).
export function marketPassReviewActionsFor(order: MarketPassReviewOrderFacts, viewer: { isOwner: boolean; canManage: boolean }): MarketPassReviewAction[] {
  if (!viewer.canManage || order.withdrawnHold || order.hasGrant || !order.failureCode) return []
  const allowed = (action: MarketPassReviewAction) => REVIEW_ACTION_FAILURE_CODES[action].includes(order.failureCode as string)
  const actions: MarketPassReviewAction[] = []
  if (allowed('paid_confirmed') && !order.memberWithdrawn && !order.cancelMarker && !order.partialCancelMarker
      && (order.paidFeedbackAt !== null || viewer.isOwner)) {
    actions.push('paid_confirmed')
  }
  if (allowed('unpaid_confirmed') && (viewer.isOwner || !order.memberWithdrawn) && order.paidFeedbackAt === null && order.adminPaidConfirmedAt === null
      && order.observedPaidAmount === null && !order.cancelMarker && !order.partialCancelMarker) {
    actions.push('unpaid_confirmed')
  }
  if (allowed('cancel_handled') && (viewer.isOwner || (order.cancelMarker && !order.memberWithdrawn))) {
    actions.push('cancel_handled')
  }
  return actions
}
