import 'server-only'

import { createHash } from 'node:crypto'
import type { SupabaseClient } from '@supabase/supabase-js'
import {
  PayAppError,
  verifyPayAppFeedback,
  type PayAppFeedback,
} from '@/lib/payapp-server'
import type { createPaymentAdminClient } from '@/lib/payment-orders-server'
import { sendMemberNotification, type MemberNotificationRequest } from '@/lib/member-notifications-server'
import {
  applyMarketPassFeedback,
  isMarketPassOrderId,
  MARKET_PASS_CANCELLATION_RESULTS,
  MARKET_PASS_FEEDBACK_COMPLETED_RESULTS,
  notifyMarketPassRefundFinalized,
  processMarketPassCancellation,
  withMarketPassAlertSuffix,
  type MarketPassFeedbackResult,
} from '@/lib/market-pass-webhook-server'
import type { Database, Json } from '@/types/supabase'

type PaymentAdminClient = ReturnType<typeof createPaymentAdminClient>
type ApplyFeedbackArgs = Database['public']['Functions']['apply_payapp_feedback']['Args']

export interface PayAppWebhookReply {
  body: 'SUCCESS' | 'FAIL'
  status: number
}

export interface PayAppRpcResult {
  result?: string
  reason?: string
  payment_order_id?: string
  order_id?: string
  user_id?: string
  marker?: string
  outcome?: string
  already_recorded?: boolean
  fulfillment_error_state?: string | null
  pay_type_mismatch?: boolean
  paid_amount_conflict?: boolean
  partial_cancel_amount_mismatch?: boolean
  partial_cancel_amount?: number | null
  actual_refund_amount?: number | null
}

export interface Alert {
  code: string
  severity: 'warning' | 'critical'
  message: string
  details: Record<string, Json | undefined>
  notifyAdmins?: boolean
}

// 16번: 회원 알림은 글 대신 종류(kind)·회원 id 만 담는다. 문구는 공용 보내기 함수가 DB 에서 읽는다.
// paymentOrderId 는 알림 실패 흔적(경보)에만 쓴다(회원 id·글자는 경보에 남기지 않는다).
export interface FollowUps {
  alerts: Alert[]
  userNotification?: MemberNotificationRequest & { paymentOrderId?: string | null }
}

// 한국 날짜(YYYY-MM-DD) — 같은 종류의 알림 실패 경보를 하루 한 건으로 모은다.
function kstDate(now = new Date()) {
  return new Date(now.getTime() + 9 * 60 * 60 * 1000).toISOString().slice(0, 10)
}

const SUCCESS: PayAppWebhookReply = { body: 'SUCCESS', status: 200 }
const RETRY: PayAppWebhookReply = { body: 'FAIL', status: 503 }

// 지급·취소 처리 결과 중 이벤트를 완료로 닫고 SUCCESS를 응답하는 것들.
// recorded_pending은 결제완료 기록은 남았고 지급만 실패한 것이다. 대사가 다시 지급한다(5.5.2).
// withdrawn_member_hold는 탈퇴 회원의 늦은 결제라 지급하지 않고 보류한 것이다(10번). 경보·보관함 기록은 DB가 남기고, 회원 알림은 없다.
const COMPLETED_FEEDBACK_RESULTS = new Set([
  'fulfilled',
  'recorded_pending',
  'already_fulfilled',
  'cancelled_before_fulfillment',
  'request_recorded',
  'expired',
  'unchanged',
  'recorded',
  'withdrawn_member_hold',
])

function eventDetails(feedback: PayAppFeedback, result?: PayAppRpcResult) {
  return {
    mul_no: feedback.mulNo,
    orig_mul_no: feedback.origMulNo,
    pay_state: feedback.payState,
    order_id: result?.order_id ?? feedback.orderId,
    payment_order_id: result?.payment_order_id,
  }
}

async function markEvent(
  admin: PaymentAdminClient,
  transmissionId: string,
  status: 'completed' | 'ignored' | 'failed',
  errorCode: string | null = null
) {
  await admin
    .from('payment_webhook_events')
    .update({
      processing_status: status,
      last_error_code: errorCode,
      processed_at: new Date().toISOString(),
    })
    .eq('transmission_id', transmissionId)
    // 늦게 끝난 쪽이 completed를 되돌리지 않게 한다.
    .neq('processing_status', 'completed')
}

// 경보·알림은 결제 트랜잭션 밖에서 남기고, 실패해도 응답을 바꾸지 않는다.
export async function runFollowUps(admin: PaymentAdminClient, followUps: FollowUps) {
  for (const alert of followUps.alerts) {
    try {
      const { error } = await admin.rpc('record_payment_alert', {
        p_code: alert.code,
        p_severity: alert.severity,
        p_message: alert.message,
        p_details: alert.details as Json,
      })
      // 관리자 알림은 이 경보 기록에서만 나온다. 기록이 안 되면 흔적을 남긴다.
      if (error) {
        console.error('[PayappWebhook] Alert record failed', { alertCode: alert.code, errorCode: error.code })
      }
    } catch {
      // 경보 기록 실패는 결제 처리 결과와 무관하다.
    }
  }

  if (followUps.userNotification) {
    const { paymentOrderId, ...request } = followUps.userNotification
    // 사용자 알림 실패는 결제 처리 결과와 무관하다(공용 함수는 예외를 던지지 않는다).
    const result = await sendMemberNotification(request)
    // 화면이 없는 경로(웹훅·대사)의 실패 흔적: 꺼 둔 종류가 아니면 경보 1건(같은 종류는 한국 날짜로 하루 한 건). 이 기록이 실패해도 무시한다.
    // details 에 회원 id·글자는 넣지 않는다. 주문 id 는 related_payment_order_id 로 둔다(payment_order_id 로 두면 경보 묶음 키·탈퇴 진행 판정에 걸린다).
    if (!result.sent && result.reason !== 'disabled') {
      try {
        await admin.rpc('record_payment_alert', {
          p_code: 'MEMBER_NOTIFICATION_FAILED',
          p_severity: 'warning',
          p_message: '결제·환불 결과 회원 알림을 보내지 못했습니다(처리 결과는 그대로). 관리자 \'알림\' 화면의 문구를 확인하세요.',
          p_details: {
            dedupe_key: `member_notification_failed:${request.kind}:${kstDate()}`,
            kind: request.kind,
            reason: result.reason,
            related_payment_order_id: paymentOrderId ?? null,
          } as Json,
        })
      } catch {
        // 실패 흔적 기록이 실패해도 결제 처리 결과와 무관하다.
      }
    }
  }
}

function feedbackFollowUps(feedback: PayAppFeedback, result: PayAppRpcResult): FollowUps {
  const details = eventDetails(feedback, result)
  const alerts: Alert[] = []

  if (result.pay_type_mismatch) {
    alerts.push({
      code: 'PAYAPP_PAY_TYPE_MISMATCH',
      severity: 'warning',
      message: '선택한 결제수단과 실제 결제수단이 다릅니다.',
      details: { ...details, pay_type: feedback.payType },
      notifyAdmins: true,
    })
  }
  if (result.paid_amount_conflict) {
    alerts.push({
      code: 'PAYAPP_PAID_AMOUNT_CONFLICT',
      severity: 'critical',
      message: '같은 결제에 다른 결제완료 금액이 통보되었습니다.',
      details: { ...details, price: feedback.price },
      notifyAdmins: true,
    })
  }

  const userNotification = result.result === 'fulfilled' && result.user_id
    ? { kind: 'chargeCompleted' as const, userId: result.user_id, paymentOrderId: result.payment_order_id ?? null }
    : undefined

  return { alerts, userNotification }
}

// 표식 기록 결과로 정해지는 경보. 취소 처리가 실패해도 남도록 처리 전에 만든다.
function markerAlerts(
  feedback: PayAppFeedback,
  marker: PayAppRpcResult,
  repeatedPartialCancel: boolean
): Alert[] {
  const details = eventDetails(feedback, marker)
  const alerts: Alert[] = []

  if (marker.partial_cancel_amount_mismatch) {
    alerts.push({
      code: 'PAYAPP_PARTIAL_CANCEL_AMOUNT_CONFLICT',
      severity: 'warning',
      message: '같은 결제에 다른 부분취소 금액이 통보되었습니다.',
      details: { ...details, price: feedback.price },
      notifyAdmins: true,
    })
  } else if (repeatedPartialCancel) {
    // 표식은 첫 부분취소만 남는다. 추가 부분취소 금액은 경보로만 알 수 있다.
    alerts.push({
      code: 'PAYAPP_PARTIAL_CANCEL_REPEATED',
      severity: 'critical',
      message: '이미 부분취소된 결제에 부분취소가 다시 통보되었습니다. 실제 환불액을 확인하세요.',
      details: { ...details, price: feedback.price },
      notifyAdmins: true,
    })
  }

  return alerts
}

// 통보와 대사가 같은 취소 처리 결과에 같은 경보를 남긴다.
export function cancellationFollowUps(
  details: Record<string, Json | undefined>,
  result: PayAppRpcResult
): FollowUps {
  const alerts: Alert[] = []

  switch (result.result) {
    case 'double_refund_suspected':
      alerts.push({
        code: 'PAYAPP_DOUBLE_REFUND_SUSPECTED',
        severity: 'critical',
        message: '계좌이체로 환불한 결제가 페이앱에서도 취소되었습니다.',
        details,
        notifyAdmins: true,
      })
      break
    case 'cancel_handling_failed':
      alerts.push({
        code: 'PAYAPP_CANCEL_HANDLING_FAILED',
        severity: 'critical',
        message: '페이앱 취소 처리에 실패해 크레딧을 묶고 수동 확인으로 보냈습니다.',
        details,
        notifyAdmins: true,
      })
      break
    case 'already_quarantined':
      // 격리 중인 결제가 승인취소되면 잔액까지 환불된 것이다. 수동 완료 때 전액 회수해야 한다.
      if (result.marker === 'cancel') {
        alerts.push({
          code: 'PAYAPP_CANCEL_AFTER_QUARANTINE',
          severity: 'critical',
          // 관리자가 입력한 결제번호는 검증되지 않았다(카페 결제 취소일 수 있음). 문구는 DB 경보와 같다.
          message: result.reason === 'admin_confirmed_mul_no_unverified'
            ? '관리자가 결제확인한 결제가 페이앱에서 승인취소되었습니다. 이 사이트 결제의 취소인지 페이앱 콘솔과 먼저 대조하세요.'
            : '수동 확인 중인 결제가 페이앱에서 승인취소되었습니다. 전액 환불 기준으로 처리하세요.',
          details,
          notifyAdmins: true,
        })
      }
      break
    case 'partial_cancel_after_cancel':
      alerts.push({
        code: 'PAYAPP_PARTIAL_CANCEL_AFTER_CANCEL',
        severity: 'warning',
        message: '승인취소를 처리한 결제에 부분취소가 통보되었습니다. 실제 환불액을 확인하세요.',
        details: {
          ...details,
          partial_cancel_amount: result.partial_cancel_amount ?? null,
          actual_refund_amount: result.actual_refund_amount ?? null,
        },
        notifyAdmins: true,
      })
      break
    case 'partial_cancel_quarantined':
      if (result.outcome === 'absorbed_by_refund') {
        alerts.push({
          code: 'PAYAPP_PARTIAL_CANCEL_ABSORBED',
          severity: 'warning',
          message: '전액 환불된 결제에 부분취소가 통보되었습니다. 실제 환불액을 확인하세요.',
          details: {
            ...details,
            partial_cancel_amount: result.partial_cancel_amount ?? null,
            actual_refund_amount: result.actual_refund_amount ?? null,
          },
          notifyAdmins: true,
        })
      }
      break
    case 'deferred_refund_processing':
      alerts.push({
        code: 'PAYAPP_PARTIAL_CANCEL_DEFERRED',
        severity: 'warning',
        message: '환불 처리 중인 결제에 부분취소가 통보되었습니다. 환불이 끝난 뒤 대사가 정리합니다.',
        details,
      })
      break
  }

  const userNotification = result.result === 'refund_finalized' && result.user_id
    ? { kind: 'chargeRefundProviderFinalized' as const, userId: result.user_id, paymentOrderId: result.payment_order_id ?? null }
    : undefined

  return { alerts, userNotification }
}

// 검증 실패·주문 없음 통보의 공통 경보 분기(충전·회원권이 같이 쓴다 — 계획 6-4). 회원권 경보는 문구 끝을 고정한다(11-7).
async function replyIgnoredFeedback(
  admin: PaymentAdminClient,
  transmissionId: string,
  feedback: PayAppFeedback,
  followUps: FollowUps,
  result: PayAppRpcResult,
  marketPass = false,
  forceCritical = false
): Promise<PayAppWebhookReply> {
  const orderNotFound = result.result === 'order_not_found'
  // 취소 계열(승인취소·부분취소)을 처리하지 못하면 PG 환불 뒤 크레딧이 남을 수 있다. 바로 보게 한다.
  const cancelFamily = feedback.payState === 9 || feedback.payState === 64 ||
    feedback.payState === 70 || feedback.payState === 71
  const message = orderNotFound
    ? '주문을 찾을 수 없는 페이앱 통보를 받았습니다.'
    : `페이앱 통보 검증에 실패했습니다: ${result.reason ?? '사유 없음'}`
  followUps.alerts.push({
    code: orderNotFound
      ? 'PAYAPP_FEEDBACK_ORDER_NOT_FOUND'
      : result.reason ?? 'PAYAPP_FEEDBACK_IGNORED',
    severity: cancelFamily || forceCritical ? 'critical' : 'warning',
    message: marketPass ? withMarketPassAlertSuffix(message) : message,
    details: { ...eventDetails(feedback, result), price: feedback.price },
    // 결제완료인데 주문이 없으면 돈만 받은 상태일 수 있다.
    notifyAdmins: cancelFamily || !orderNotFound || feedback.payState === 4,
  })
  await markEvent(admin, transmissionId, 'ignored', result.reason ?? result.result)
  await runFollowUps(admin, followUps)
  return SUCCESS
}

function marketPassAlerts(alerts: Alert[]): Alert[] {
  return alerts.map((alert) => ({ ...alert, message: withMarketPassAlertSuffix(alert.message) }))
}

// 32번 회원권 통보(계획 6-4·5-2 결과 표가 정본). 충전 경로와 같은 이벤트 표·경보·후속 처리를 쓰되,
// 충전 회원 알림(chargeCompleted·chargeRefundProviderFinalized)은 만들지 않는다.
// notFoundFallsThrough: 충전 주문을 못 찾은 통보를 회원권 표에서 다시 찾는 경우. 회원권 주문도 없으면 null 을 돌려
// 부르는 쪽이 지금 분기(사이트 밖 무시·주문 없음 경보)를 그대로 타게 한다.
async function handleMarketPassFeedback(input: {
  admin: PaymentAdminClient
  feedback: PayAppFeedback
  transmissionId: string
  followUps: FollowUps
  firstDelivery: boolean
  notFoundFallsThrough: boolean
}): Promise<PayAppWebhookReply | null> {
  const { admin, feedback, transmissionId, followUps, firstDelivery } = input
  const passAdmin = admin as unknown as SupabaseClient

  const { data, error } = await applyMarketPassFeedback(passAdmin, feedback)
  if (error) {
    // 충전 apply 실패와 같다: 재통보를 첫 처리로 보도록 APPLY: 로 남기고 503.
    await markEvent(admin, transmissionId, 'failed', `APPLY:${error.code ?? 'FAILED'}`)
    // 문구 끝 고정은 var1 이 회원권 주문번호일 때만 — 충전 주문을 못 찾아 다시 찾는 통보는 사이트 밖 결제일 수 있다.
    const message = '페이앱 통보를 기록하지 못했습니다. 재통보가 끝나도 실패하면 페이앱 관리자 내역과 대조하세요.'
    followUps.alerts.push({
      code: 'PAYAPP_FEEDBACK_APPLY_FAILED',
      severity: 'critical',
      message: isMarketPassOrderId(feedback.orderId) ? withMarketPassAlertSuffix(message) : message,
      details: { ...eventDetails(feedback), price: feedback.price, error_code: error.code ?? null },
      notifyAdmins: true,
    })
    await runFollowUps(admin, followUps)
    return RETRY
  }

  const result = (data ?? {}) as MarketPassFeedbackResult
  if (result.result === 'order_not_found' && input.notFoundFallsThrough) return null

  if (result.result === 'cancel_marker_recorded' && result.payment_order_id) {
    // 표식은 이미 커밋됐다. reference_mismatch:true(관리자 결제 확인 주문에 붙은 취소 — 5-2 B1)여도
    // 결과의 payment_order_id 로 그대로 처리한다(계획 6-4 약속 ③).
    const repeatedPartialCancel = firstDelivery &&
      result.marker === 'partial_cancel' &&
      result.already_recorded === true
    followUps.alerts.push(...marketPassAlerts(markerAlerts(feedback, result, repeatedPartialCancel)))

    const refundResults: MarketPassFeedbackResult[] = []
    const sendRefundNotices = async () => {
      for (const refund of refundResults) await notifyMarketPassRefundFinalized(passAdmin, refund)
    }
    for (let call = 0; call < 2; call += 1) {
      const { data: processed, error: processError } = await processMarketPassCancellation(passAdmin, result.payment_order_id)

      if (processError) {
        await markEvent(admin, transmissionId, 'failed', `PROCESS:${processError.code ?? 'FAILED'}`)
        await runFollowUps(admin, followUps)
        await sendRefundNotices()
        return RETRY
      }

      // 취소 처리 경보는 DB 함수가 같은 거래에 남겼다(회원권 문구). 처리기는 결과 이름 확인과 환불 완료 알림만 한다.
      const processedResult = (processed ?? {}) as MarketPassFeedbackResult
      if (!processedResult.result || !MARKET_PASS_CANCELLATION_RESULTS.has(processedResult.result)) {
        followUps.alerts.push({
          code: 'PAYAPP_FEEDBACK_RESULT_UNKNOWN',
          severity: 'critical',
          message: withMarketPassAlertSuffix('페이앱 통보 처리 결과를 해석하지 못했습니다.'),
          details: { ...eventDetails(feedback, processedResult), result: processedResult.result ?? null },
        })
        await markEvent(admin, transmissionId, 'failed', 'RESULT_UNKNOWN')
        await runFollowUps(admin, followUps)
        await sendRefundNotices()
        return RETRY
      }
      refundResults.push(processedResult)

      if (!processedResult.marker || processedResult.marker === result.marker) break
    }

    await markEvent(admin, transmissionId, 'completed')
    await runFollowUps(admin, followUps)
    await sendRefundNotices()
    return SUCCESS
  }

  if (result.result === 'ignored' || result.result === 'order_not_found') {
    // DB 가 회원을 찾는 키 없이 경보를 이미 남긴 결과는 공통 경보 분기를 건너뛴다(계획 6-4 약속 ①) —
    // 공통 분기는 통보 원문에서 mul_no·order_id 를 다시 채워 그 회원의 탈퇴를 막는 두 번째 경보를 만든다.
    if (result.alert_recorded === true) {
      await markEvent(admin, transmissionId, 'ignored', result.reason ?? result.result)
      await runFollowUps(admin, followUps)
      return SUCCESS
    }
    // 두 표 모두에 있는 결제요청번호(mul_no 중복)는 결제 상태와 상관없이 critical(계획 5-2·6-9).
    return replyIgnoredFeedback(admin, transmissionId, feedback, followUps, result, true,
      result.reason === 'PASS_MUL_NO_DUPLICATED')
  }

  if (result.result && MARKET_PASS_FEEDBACK_COMPLETED_RESULTS.has(result.result)) {
    // 결제 금액 충돌·결제수단 불일치 경보만 쓰고 충전 회원 알림(chargeCompleted)은 버린다. 결제 완료 알림은 없다(결과 화면이 보여 줌).
    followUps.alerts.push(...marketPassAlerts(feedbackFollowUps(feedback, result).alerts))
    await markEvent(admin, transmissionId, 'completed', result.fulfillment_error_state ?? null)
    await runFollowUps(admin, followUps)
    return SUCCESS
  }

  followUps.alerts.push({
    code: 'PAYAPP_FEEDBACK_RESULT_UNKNOWN',
    severity: 'critical',
    message: withMarketPassAlertSuffix('페이앱 통보 처리 결과를 해석하지 못했습니다.'),
    details: { ...eventDetails(feedback, result), result: result.result ?? null },
  })
  await markEvent(admin, transmissionId, 'failed', 'RESULT_UNKNOWN')
  await runFollowUps(admin, followUps)
  return RETRY
}

export async function handlePayAppFeedback(
  body: string,
  admin: PaymentAdminClient
): Promise<PayAppWebhookReply> {
  let feedback: PayAppFeedback
  try {
    feedback = verifyPayAppFeedback(new URLSearchParams(body))
  } catch (error) {
    // 우리 키 설정이 틀린 경우 페이앱 재통보로 고칠 시간을 번다. 받은 값은 위조일 수 있어 남기지 않는다.
    const configurationInvalid = error instanceof PayAppError &&
      error.code === 'PAYAPP_CONFIGURATION_INVALID'
    await runFollowUps(admin, {
      alerts: [{
        code: configurationInvalid ? 'PAYAPP_CONFIGURATION_INVALID' : 'PAYAPP_FEEDBACK_UNAUTHORIZED',
        severity: 'critical',
        message: configurationInvalid
          ? '페이앱 설정이 없어 통보를 처리하지 못했습니다.'
          : '인증되지 않은 페이앱 통보를 거부했습니다.',
        details: {},
      }],
    })
    return { body: 'FAIL', status: configurationInvalid ? 503 : 401 }
  }

  const followUps: FollowUps = { alerts: [] }
  if (feedback.dateParseFailed) {
    followUps.alerts.push({
      code: 'PAYAPP_FEEDBACK_DATE_UNPARSED',
      severity: 'warning',
      message: '페이앱 통보의 일시 형식을 읽지 못했습니다.',
      details: eventDetails(feedback),
    })
  }

  // 다시 보내도 처리할 수 없는 통보는 기록과 경보만 남긴다.
  if (!feedback.mulNo || feedback.payState === null) {
    followUps.alerts.push({
      code: 'PAYAPP_FEEDBACK_MALFORMED',
      severity: 'warning',
      message: '결제요청번호나 결제 상태가 없는 페이앱 통보를 받았습니다.',
      details: eventDetails(feedback),
    })
    await runFollowUps(admin, followUps)
    return SUCCESS
  }

  const transmissionId = `payapp:${feedback.mulNo}:${feedback.payState}`
  const payloadHash = createHash('sha256')
    .update(JSON.stringify({ ...feedback, userId: undefined, feedbackType: undefined }))
    .digest('hex')

  // order_id는 비워 둔다(기존 대사 함수가 이 이벤트를 덮어쓰지 않게). 주문 연결은 거래 행으로 한다.
  const { error: insertError } = await admin
    .from('payment_webhook_events')
    .insert({
      transmission_id: transmissionId,
      event_type: `PAYAPP_PAY_STATE_${feedback.payState}`,
      order_id: null,
      payload_hash: payloadHash,
    })

  if (insertError && insertError.code !== '23505') return RETRY

  // 표식 기록(apply)이 실패했던 통보의 재통보도 첫 처리로 본다.
  let firstDelivery = !insertError
  if (insertError) {
    const { data: existing, error: existingError } = await admin
      .from('payment_webhook_events')
      .select('processing_status, last_error_code')
      .eq('transmission_id', transmissionId)
      .maybeSingle()

    if (existingError || !existing) return RETRY
    if (existing.processing_status === 'completed' || existing.processing_status === 'ignored') {
      return SUCCESS
    }
    firstDelivery = existing.processing_status === 'failed' &&
      (existing.last_error_code ?? '').startsWith('APPLY:')
  }

  // 32번: 회원권 주문번호(var1 PAYAPP_PASS_)는 충전 함수를 부르지 않고 회원권 경로로 바로 보낸다
  // (충전 함수가 order_not_found 경보를 남기지 않게 — 계획 6-4 ①).
  if (isMarketPassOrderId(feedback.orderId)) {
    const passReply = await handleMarketPassFeedback({
      admin, feedback, transmissionId, followUps, firstDelivery, notFoundFallsThrough: false,
    })
    if (passReply) return passReply
  }

  // 생성 타입은 null 인자를 표현하지 못하지만 RPC는 NULL을 받는다.
  const { data, error } = await admin.rpc('apply_payapp_feedback', {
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
  } as unknown as ApplyFeedbackArgs)

  if (error) {
    await markEvent(admin, transmissionId, 'failed', `APPLY:${error.code ?? 'FAILED'}`)
    // 재통보가 모두 실패하면 표식이 남지 않으므로 실패 자체를 경보로 남긴다.
    followUps.alerts.push({
      code: 'PAYAPP_FEEDBACK_APPLY_FAILED',
      severity: 'critical',
      message: '페이앱 통보를 기록하지 못했습니다. 재통보가 끝나도 실패하면 페이앱 관리자 내역과 대조하세요.',
      details: { ...eventDetails(feedback), price: feedback.price, error_code: error.code ?? null },
      notifyAdmins: true,
    })
    await runFollowUps(admin, followUps)
    return RETRY
  }

  const result = (data ?? {}) as PayAppRpcResult

  if (result.result === 'cancel_marker_recorded' && result.payment_order_id) {
    // 표식은 이미 커밋됐다. 처리가 실패하면 재통보나 대사가 다시 처리한다.
    // 한 번에 표식 하나(승인취소 우선)만 처리하므로, 이번 통보의 표식이 남았으면 한 번 더 부른다.
    const repeatedPartialCancel = firstDelivery &&
      result.marker === 'partial_cancel' &&
      result.already_recorded === true
    followUps.alerts.push(...markerAlerts(feedback, result, repeatedPartialCancel))

    for (let call = 0; call < 2; call += 1) {
      const { data: processed, error: processError } = await admin.rpc(
        'process_payapp_cancellation',
        { p_payment_order_id: result.payment_order_id }
      )

      if (processError) {
        await markEvent(admin, transmissionId, 'failed', `PROCESS:${processError.code ?? 'FAILED'}`)
        await runFollowUps(admin, followUps)
        return RETRY
      }

      const processedResult = (processed ?? {}) as PayAppRpcResult
      const cancellation = cancellationFollowUps(eventDetails(feedback, processedResult), processedResult)
      followUps.alerts.push(...cancellation.alerts)
      followUps.userNotification ??= cancellation.userNotification

      if (!processedResult.marker || processedResult.marker === result.marker) break
    }

    await markEvent(admin, transmissionId, 'completed')
    await runFollowUps(admin, followUps)
    return SUCCESS
  }

  // 32번: 충전 주문이 없으면 결제요청번호(부분취소는 원 결제요청번호)로 회원권 주문을 찾는다.
  // 사이트 밖 무시·주문 없음 경보 분기보다 앞이어야 한다(계획 6-4 ②, 계약 시험 ⑤). 못 찾으면 아래 분기를 그대로 탄다.
  if (result.result === 'order_not_found') {
    const passReply = await handleMarketPassFeedback({
      admin, feedback, transmissionId, followUps, firstDelivery, notFoundFallsThrough: true,
    })
    if (passReply) return passReply
  }

  // 페이앱 계정을 사이트 밖 판매에도 쓴다. 사이트 주문은 항상 var1(주문번호)을 보내므로,
  // var1이 없고 결제요청번호로도 주문을 찾지 못한 통보는 사이트 밖 결제로 보고 경보 없이 기록만 남긴다.
  // 부분취소(70·71)는 원 결제요청번호로 찾으므로, 그 번호가 없으면 찾을 단서가 없었던 것이라 경보 경로로 보낸다.
  const lookupKeyPresent = (feedback.payState !== 70 && feedback.payState !== 71) || Boolean(feedback.origMulNo)
  if (result.result === 'order_not_found' && !feedback.orderId && lookupKeyPresent) {
    // 사이트 밖 통보의 일시 형식 등은 우리와 무관하므로 앞 단계 경보도 남기지 않는다.
    await markEvent(admin, transmissionId, 'ignored', 'PAYAPP_FOREIGN_FEEDBACK')
    return SUCCESS
  }

  if (result.result === 'ignored' || result.result === 'order_not_found') {
    return replyIgnoredFeedback(admin, transmissionId, feedback, followUps, result)
  }

  if (result.result && COMPLETED_FEEDBACK_RESULTS.has(result.result)) {
    const completed = feedbackFollowUps(feedback, result)
    followUps.alerts.push(...completed.alerts)
    followUps.userNotification = completed.userNotification
    // 지급만 실패한 경우(recorded_pending) 원인을 이벤트에 남긴다.
    await markEvent(admin, transmissionId, 'completed', result.fulfillment_error_state ?? null)
    await runFollowUps(admin, followUps)
    return SUCCESS
  }

  followUps.alerts.push({
    code: 'PAYAPP_FEEDBACK_RESULT_UNKNOWN',
    severity: 'critical',
    message: '페이앱 통보 처리 결과를 해석하지 못했습니다.',
    details: { ...eventDetails(feedback, result), result: result.result ?? null },
  })
  await markEvent(admin, transmissionId, 'failed', 'RESULT_UNKNOWN')
  await runFollowUps(admin, followUps)
  return RETRY
}
