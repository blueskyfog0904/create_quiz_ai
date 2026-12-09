import 'server-only'

import type { SupabaseClient } from '@supabase/supabase-js'
import { cancelPayAppPayment } from '@/lib/payapp-server'
import { marketPassDb } from '@/lib/market-pass-server'
import {
  notifyMarketPassRefundFinalized,
  processMarketPassCancellation,
  withMarketPassAlertSuffix,
  type MarketPassFeedbackResult,
} from '@/lib/market-pass-webhook-server'

// 32번 묶음(연간 회원권) 5분 대사 단계(계획 6-8). /api/internal/payments/reconcile 가 충전 대사 뒤 finally 에서 부른다.
// 이 함수는 예외를 던지지 않는다 — 실패는 경보(PASS_RECONCILE_FAILED)로만 남기고, 충전 대사 결과·스케줄러 상태에 섞지 않는다.
// 페이앱 환불 취소(paycancel)를 자동으로 다시 보내지 않는다(30만 원 이중 환불 방지) — 결제창 취소(mode 'ready')만 보낸다.
// 함수 이름·인자·반환 키는 supabase/migrations/20270102101000_market_pass_core.sql(M2) 원문을 따른다.

type ReconcileAction = 'cancellation' | 'fulfillment' | 'expire_preparing' | 'expire_ready_unknown' | 'expire_ready'

interface MarketPassReconcileOrder {
  orderUuid: string
  orderId: string
  status: string
  action: ReconcileAction
  mulNo: string | null
  expiresAt: string | null
}

interface MarketPassReconcileBatch {
  orders: MarketPassReconcileOrder[]
  stuckRefunds: Array<{ requestId: string; lastAttemptAt: string | null }>
}

export type MarketPassReconcileOutcome =
  | 'cancellation_processed'
  | 'fulfilled'
  | 'already_fulfilled'
  | 'withdrawn_member_hold'
  | 'retry_later'
  | 'retry_exhausted'
  | 'expired'
  | 'manual_review'
  | 'unchanged'
  | 'skipped_paid'
  | 'skipped_input_invalid'

export interface MarketPassReconcileSummary {
  orders: Array<{ orderUuid: string; outcome: MarketPassReconcileOutcome | 'failed' }>
  refundsRequeued: number
  failures: string[]
}

// 만료된 결제창 요청을 이 시간 넘게 취소하지 못하면 수동 확인으로 넘긴다(충전 PAYAPP_READY_CANCEL_GRACE_MS 와 같은 규칙 — 계획 6-8).
const READY_CANCEL_GRACE_MS = 2 * 60 * 60 * 1000
// 잠금 경합·교착·잠금 대기 초과는 다음 회차가 다시 집는다(경보 없이).
const RETRYABLE_SQLSTATES = new Set(['40001', '40P01', '55P03'])
// 한 건(결제창 취소 시간 초과 10초 + RPC 몇 번)을 끝낼 여유. 남은 시간 예산이 이보다 적으면 새 건을 시작하지 않는다.
const STEP_RESERVE_MS = 30_000

class MarketPassRpcError extends Error {
  constructor(readonly code: string, readonly sqlState: string | null) {
    super(code)
  }
}

// RAISE EXCEPTION '<코드>' 는 message 에 코드가 실린다(충전 대사 readPayAppRpc 와 같은 규칙).
function rpcError(error: { code?: string; message?: string }) {
  const code = error.message?.match(/^[A-Z][A-Z0-9_]{3,}/)?.[0] ?? error.code ?? 'PASS_RPC_FAILED'
  return new MarketPassRpcError(code, error.code ?? null)
}

function readRpc<T>(response: { data: unknown; error: { code?: string; message?: string } | null }): T {
  if (response.error) throw rpcError(response.error)
  return (response.data ?? {}) as T
}

function isRetryable(error: unknown) {
  return error instanceof MarketPassRpcError && error.sqlState !== null && RETRYABLE_SQLSTATES.has(error.sqlState)
}

function errorCode(error: unknown) {
  if (error instanceof MarketPassRpcError) return error.code
  if (error && typeof error === 'object' && 'code' in error && typeof error.code === 'string') return error.code
  return error instanceof Error && /^[A-Z][A-Z0-9_]{3,}$/.test(error.message) ? error.message : 'PASS_RECONCILE_ERROR'
}

// 상태 변경은 모두 이 함수로 하고 읽은 상태를 p_expected_status 로 넘긴다(그사이 통보·저장이 바꾼 주문을 덮지 않음 — 5-2).
// 계획 6-4 약속 ②: PASS_INPUT_INVALID·PASS_PAID_ORDER_NOT_TERMINABLE 은 다시 던지지 않고 이 주문만 건너뛴다.
async function markTerminal(
  admin: SupabaseClient,
  order: MarketPassReconcileOrder,
  expectedStatus: string,
  status: 'expired' | 'manual_review',
  code: string
): Promise<MarketPassReconcileOutcome> {
  const { data, error } = await admin.rpc('mark_market_pass_order_terminal', {
    p_order_uuid: order.orderUuid,
    p_expected_status: expectedStatus,
    p_status: status,
    p_code: code,
  })
  if (error) {
    const normalized = rpcError(error)
    // 허용 목록 밖 값 — 이 주문은 건너뛰고 회차 끝 경보(PASS_RECONCILE_FAILED)로만 남긴다.
    if (normalized.code === 'PASS_INPUT_INVALID') return 'skipped_input_invalid'
    throw normalized
  }
  const result = (data ?? {}) as { ok?: boolean; changed?: boolean; code?: string }
  // 결제완료·관리자 확인·관측 금액이 있거나 부여·닫힌 주문 — 만료하지 않는다. 부여 경로·6-7 점검이 맡는다.
  if (result.ok === false) return 'skipped_paid'
  if (!result.changed) return 'unchanged'
  // manual_review 로 보낼 때 돈 위험 경보는 DB 가 같은 거래에 남긴다.
  return status
}

// 만료된 결제창 요청(ready·ready_unknown + mul_no): 결제창 취소 성공이면 만료, 실패면 만료 뒤 2시간까지 다음 회차에 다시,
// 넘으면 manual_review(PAYAPP_READY_CANCEL_FAILED). 충전과 달리 ready_unknown 도 실패를 무시하고 만료하지 않는다(금액이 큼 — 8판).
async function expireWithReadyCancel(
  admin: SupabaseClient,
  order: MarketPassReconcileOrder,
  expectedStatus: 'ready' | 'ready_unknown',
  mulNo: string
): Promise<MarketPassReconcileOutcome> {
  try {
    await cancelPayAppPayment({ mulNo, memo: '결제 요청 만료', mode: 'ready' })
  } catch {
    const expiredAt = order.expiresAt ? Date.parse(order.expiresAt) : Date.now()
    if (Date.now() - expiredAt < READY_CANCEL_GRACE_MS) return 'retry_later'
    return markTerminal(admin, order, expectedStatus, 'manual_review', 'PAYAPP_READY_CANCEL_FAILED')
  }
  return markTerminal(admin, order, expectedStatus, 'expired', 'PAYAPP_READY_EXPIRED')
}

async function reconcileOrder(admin: SupabaseClient, order: MarketPassReconcileOrder): Promise<MarketPassReconcileOutcome> {
  switch (order.action) {
    case 'cancellation': {
      // 미처리 취소 표식(가장 먼저). 경보는 DB 가 남긴다. ⑥ 확정이면 대사가 환불 완료 알림을 보낸다(통보가 503 인 사이 대사가 확정한 경우).
      const result = readRpc<MarketPassFeedbackResult>(await processMarketPassCancellation(admin, order.orderUuid))
      await notifyMarketPassRefundFinalized(admin, result)
      return 'cancellation_processed'
    }
    case 'fulfillment': {
      const result = readRpc<MarketPassFeedbackResult>(await admin.rpc('retry_market_pass_fulfillment', { p_order_uuid: order.orderUuid }))
      switch (result.result) {
        case 'fulfilled':
          return 'fulfilled'
        case 'already_fulfilled':
          return 'already_fulfilled'
        case 'withdrawn_member_hold':
          return 'withdrawn_member_hold'
        // 시도 수는 DB 가 올렸다. 3회째면 DB 가 manual_review + 경보를 남겼다.
        case 'retry_failed':
          return 'retry_later'
        case 'retry_exhausted':
          return 'retry_exhausted'
        case 'not_retryable':
          return markTerminal(admin, order, 'fulfillment_pending', 'manual_review', 'PASS_FULFILLMENT_NOT_RETRYABLE')
        default:
          throw new MarketPassRpcError('PASS_RECONCILE_RESULT_UNKNOWN', null)
      }
    }
    case 'expire_preparing':
      return markTerminal(admin, order, 'preparing', 'expired', 'PAYAPP_REQUEST_NOT_SENT')
    case 'expire_ready_unknown':
      // 결제창 요청 결과를 모르고 mul_no 도 없으면 결제창 취소를 보낼 수 없다.
      if (!order.mulNo) return markTerminal(admin, order, 'ready_unknown', 'expired', 'PAYAPP_REQUEST_OUTCOME_EXPIRED')
      return expireWithReadyCancel(admin, order, 'ready_unknown', order.mulNo)
    case 'expire_ready':
      if (!order.mulNo) return markTerminal(admin, order, 'ready', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED')
      return expireWithReadyCancel(admin, order, 'ready', order.mulNo)
    default:
      throw new MarketPassRpcError('PASS_RECONCILE_ACTION_UNKNOWN', null)
  }
}

async function recordReconcileFailed(failures: string[]) {
  try {
    const { error } = await marketPassDb().rpc('record_payment_alert', {
      p_code: 'PASS_RECONCILE_FAILED',
      p_severity: 'warning',
      p_message: withMarketPassAlertSuffix('회원권 대사 단계가 실패했습니다. 충전 대사와 결제 판매는 그대로입니다. 실패가 이어지면 원인을 확인하세요.'),
      // 같은 경보가 열려 있는 동안 한 줄(계획 6-8). 회원을 찾는 키는 넣지 않는다.
      p_details: { dedupe_key: 'pass_reconcile_failed', codes: [...new Set(failures)].slice(0, 20) },
    })
    if (error) console.error('[market-pass] 대사 실패 경보 기록 실패', { errorCode: error.code })
  } catch (error) {
    console.error('[market-pass] 대사 실패 경보 기록 실패', error instanceof Error ? error.message : error)
  }
}

// 시간 예산(timeBudgetMs)을 다 쓰면 남은 건은 다음 회차로 넘긴다 — 집은 주문은 리스(4분)가 끝나면 다음 회차가 다시 집는다.
// 예산 초과는 실패가 아니므로 경보 없이 로그만 남긴다.
export async function reconcileMarketPassOrders(limit: number, timeBudgetMs: number): Promise<MarketPassReconcileSummary> {
  const summary: MarketPassReconcileSummary = { orders: [], refundsRequeued: 0, failures: [] }
  const deadline = Date.now() + timeBudgetMs - STEP_RESERVE_MS
  const outOfTime = () => Date.now() >= deadline
  const logDeferred = (deferredOrders: number, deferredRefunds: number) => {
    console.error('[market-pass] 대사 시간 예산을 다 써 남은 건을 다음 회차로 넘김', { deferredOrders, deferredRefunds })
  }
  if (outOfTime()) {
    logDeferred(0, 0)
    return summary
  }
  try {
    const admin = marketPassDb()
    const batch = readRpc<Partial<MarketPassReconcileBatch>>(
      await admin.rpc('claim_market_pass_reconciliation_batch', { p_limit: limit })
    )
    const orders = batch.orders ?? []
    const stuckRefunds = batch.stuckRefunds ?? []
    let ordersDeferred = false

    for (const [index, order] of orders.entries()) {
      if (outOfTime()) {
        logDeferred(orders.length - index, stuckRefunds.length)
        ordersDeferred = true
        break
      }
      try {
        const outcome = await reconcileOrder(admin, order)
        if (outcome === 'skipped_input_invalid') summary.failures.push('PASS_INPUT_INVALID')
        summary.orders.push({ orderUuid: order.orderUuid, outcome })
      } catch (error) {
        if (isRetryable(error)) {
          summary.orders.push({ orderUuid: order.orderUuid, outcome: 'retry_later' })
        } else {
          summary.failures.push(errorCode(error))
          summary.orders.push({ orderUuid: order.orderUuid, outcome: 'failed' })
        }
      }
    }

    // 10분 넘게 processing 인 환불은 retryable_failed 로만 돌린다(경보는 DB 가 같은 거래에). 대표가 콘솔 확인 뒤 [재처리]한다.
    for (const [index, refund] of stuckRefunds.entries()) {
      if (ordersDeferred) break
      if (outOfTime()) {
        logDeferred(0, stuckRefunds.length - index)
        break
      }
      try {
        const result = readRpc<{ changed?: boolean }>(
          await admin.rpc('requeue_stuck_market_pass_refund', { p_request_id: refund.requestId })
        )
        if (result.changed) summary.refundsRequeued += 1
      } catch (error) {
        if (!isRetryable(error)) summary.failures.push(errorCode(error))
      }
    }
  } catch (error) {
    summary.failures.push(errorCode(error))
  }

  if (summary.failures.length) await recordReconcileFailed(summary.failures)
  return summary
}
