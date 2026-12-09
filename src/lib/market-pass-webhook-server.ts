import 'server-only'

import type { SupabaseClient } from '@supabase/supabase-js'
import type { PayAppFeedback } from '@/lib/payapp-server'
import { MARKET_PASS_ALERT_SUFFIX, MARKET_PASS_ORDER_ID_PREFIX } from '@/lib/market-pass'
import { notifyMarketPassRefundCompleted } from '@/lib/market-pass-server'

// 32번 묶음(연간 회원권) 코드 2차: 페이앱 통보 처리기(payapp-webhook-server.ts)와 회원권 대사가 같이 쓰는 회원권 RPC·결과 이름.
// 함수 이름·인자·결과 이름은 supabase/migrations/20270102101000_market_pass_core.sql(M2)의 원문을 따른다.
// 새 함수 타입은 src/types/supabase.ts 를 다시 만들기 전이라 타입 없는 클라이언트로 부른다(30번 쿠폰 관례).

// apply_market_pass_feedback · process_market_pass_cancellation · retry_market_pass_fulfillment 가 돌려주는 키(쓰는 것만).
export interface MarketPassFeedbackResult {
  ok?: boolean
  result?: string
  reason?: string
  // 처리한 표식('cancel'·'partial_cancel'). 처리할 표식이 없으면 DB 가 NULL 을 싣는다.
  marker?: string
  already_recorded?: boolean
  // DB 가 경보를 직접 남긴 결과(회원을 찾는 키가 일부러 빠져 있다 — 계획 6-4 약속 ①).
  alert_recorded?: boolean
  // 취소 계열 통보가 관리자 결제 확인 주문(A)에 붙어 기록됨(계획 5-2 B1 — 처리기는 그대로 A 를 처리한다, 약속 ③).
  reference_mismatch?: boolean
  payment_order_id?: string
  order_id?: string
  user_id?: string
  transitioned?: boolean
  subject_label?: string | null
  amount?: number
  fulfillment_error_state?: string | null
  paid_amount_conflict?: boolean
  pay_type_mismatch?: boolean
  partial_cancel_amount_mismatch?: boolean
  partial_cancel_amount?: number | null
}

// 5-2 결과 표의 '완료' 줄(apply_market_pass_feedback). ignored·order_not_found 는 넣지 않는다(경보 분기),
// cancel_marker_recorded 는 취소 처리를 부른 뒤 닫는다.
export const MARKET_PASS_FEEDBACK_COMPLETED_RESULTS: ReadonlySet<string> = new Set([
  'request_recorded',
  'fulfilled',
  'recorded_pending',
  'already_fulfilled',
  'cancelled_before_fulfillment',
  'withdrawn_member_hold',
  'closed_order_feedback',
  'expired',
  'unchanged',
  'recorded',
])

// 5-3 결과 이름(process_market_pass_cancellation). 처리 중 예외의 대체 경로(cancel_handling_failed)도 완료로 닫는다.
// 경보는 DB 함수가 같은 거래에 남긴다(문구 끝 고정 — 11-7). 처리기는 환불 완료 회원 알림만 보낸다.
export const MARKET_PASS_CANCELLATION_RESULTS: ReadonlySet<string> = new Set([
  'already_refunded',
  'double_refund_suspected',
  'cancelled_before_fulfillment',
  'already_quarantined',
  'refund_finalized',
  'external_cancel_quarantined',
  'partial_cancel_after_cancel',
  'partial_cancel_unpaid',
  'partial_cancel_quarantined',
  'nothing_to_process',
  'cancel_handling_failed',
])

// 사이트 회원권 결제창은 늘 이 접두사의 주문번호(var1)를 보낸다(계획 6-2·6-9).
export function isMarketPassOrderId(orderId: string | null | undefined): boolean {
  return typeof orderId === 'string' && orderId.startsWith(MARKET_PASS_ORDER_ID_PREFIX)
}

// 코드가 남기는 회원권 경보 문구 끝(DB market_pass_record_alert 와 같은 모양 — 11-7).
export function withMarketPassAlertSuffix(message: string): string {
  return `${message} ${MARKET_PASS_ALERT_SUFFIX}`
}

// 충전 apply_payapp_feedback 과 같은 인자. 찾지 못하면 어떤 표에도 쓰지 않고 order_not_found 를 돌려준다(M2 원문).
export function applyMarketPassFeedback(admin: SupabaseClient, feedback: PayAppFeedback) {
  return admin.rpc('apply_market_pass_feedback', {
    p_userid: feedback.userId,
    p_mul_no: feedback.mulNo,
    p_orig_mul_no: feedback.origMulNo,
    p_order_id: feedback.orderId,
    p_pay_state: feedback.payState,
    p_price: feedback.price,
    p_orig_price: feedback.origPrice,
    p_pay_type: feedback.payType,
    p_pay_date: feedback.payDate,
    p_canceldate: feedback.cancelDate,
  })
}

// 한 번에 표식 하나(승인취소 우선)를 처리한다. 재시도 계열 오류(40001·40P01·55P03)는 DB 가 다시 던진다.
export function processMarketPassCancellation(admin: SupabaseClient, orderUuid: string) {
  return admin.rpc('process_market_pass_cancellation', { p_order_uuid: orderUuid })
}

// 한국 날짜(YYYY-MM-DD) — 같은 종류의 알림 실패 경보를 하루 한 건으로 모은다(통보 처리기와 같은 키).
function kstDate(now = new Date()) {
  return new Date(now.getTime() + 9 * 60 * 60 * 1000).toISOString().slice(0, 10)
}

// 취소 처리 결과가 refund_finalized 이고 finalize 가 이번 호출에서 처음 완료로 바꿨을 때만(transitioned) 환불 완료 알림을 보낸다
// (계획 5-3 끝 — 받는 쪽 한 곳만 보낸다: 통보 처리기 또는 회원권 대사). 알림 실패는 처리 결과를 바꾸지 않고 흔적 경보 1건만 남긴다.
export async function notifyMarketPassRefundFinalized(admin: SupabaseClient, result: MarketPassFeedbackResult): Promise<void> {
  if (result.result !== 'refund_finalized' || result.transitioned !== true) return

  const kind = 'marketPassRefundCompleted'
  let reason: string | null = null
  if (!result.user_id || typeof result.subject_label !== 'string' || typeof result.amount !== 'number') {
    reason = 'render_failed'
  } else {
    const sent = await notifyMarketPassRefundCompleted({
      userId: result.user_id,
      subjectLabel: result.subject_label,
      amount: result.amount,
    })
    if (!sent.sent && sent.reason !== 'disabled') reason = sent.reason
  }
  if (!reason) return

  // details 에 회원 id·글자는 넣지 않는다. 주문 id 는 related_payment_order_id 로 둔다(경보 묶음 키·탈퇴 진행 판정에 걸리지 않게).
  try {
    const { error } = await admin.rpc('record_payment_alert', {
      p_code: 'MEMBER_NOTIFICATION_FAILED',
      p_severity: 'warning',
      p_message: '결제·환불 결과 회원 알림을 보내지 못했습니다(처리 결과는 그대로). 관리자 \'알림\' 화면의 문구를 확인하세요.',
      p_details: {
        dedupe_key: `member_notification_failed:${kind}:${kstDate()}`,
        kind,
        reason,
        related_payment_order_id: result.payment_order_id ?? null,
      },
    })
    if (error) console.error('[market-pass] 알림 실패 경보 기록 실패', { errorCode: error.code })
  } catch {
    // 실패 흔적 기록이 실패해도 처리 결과와 무관하다.
  }
}
