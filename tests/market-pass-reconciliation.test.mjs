import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { load, NextResponse } from './helpers/market-images-harness.mjs'

// 32번 묶음 코드 2차 P2: 회원권 5분 대사(계획 6-8·14-2)와 대사 route 의 finally 순서.
// ⑳ 환불 자동 재취소 금지(결제창 취소 mode 'ready' 만), 6-4 약속 ②(PASS_INPUT_INVALID·PASS_PAID_ORDER_NOT_TERMINABLE 을 다시 던지지 않음).

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const serverSource = read('src/lib/market-pass-reconciliation-server.ts')
const routeSource = read('src/app/api/internal/payments/reconcile/route.ts')
const M2 = read('supabase/migrations/20270102101000_market_pass_core.sql')

const SUFFIX = '— 관리자 > 회원권(/admin/passes)에서 대표가 처리'
const HOUR = 60 * 60 * 1000
// 넉넉한 시간 예산(route 의 maxDuration 300초)
const BUDGET = 300_000

function setup({ rpc = {}, cancel = async () => {}, dbThrows = false, notice = { sent: true } } = {}) {
  const calls = { rpc: [], alerts: [], cancels: [], notices: [], logs: [] }
  const admin = {
    async rpc(name, args) {
      if (name === 'record_payment_alert') {
        calls.alerts.push(args)
        return { data: true, error: null }
      }
      calls.rpc.push({ name, args })
      const handler = rpc[name]
      if (!handler) throw new Error(`unexpected rpc ${name}`)
      return handler(args, calls.rpc.filter((call) => call.name === name).length)
    },
  }
  const marketPassServer = {
    marketPassDb: () => {
      if (dbThrows) throw new Error('SUPABASE_ENV_MISSING')
      return admin
    },
    notifyMarketPassRefundCompleted: async (input) => {
      calls.notices.push(input)
      return notice
    },
  }
  const marketPassWebhook = load('src/lib/market-pass-webhook-server.ts', {
    '@/lib/market-pass': load('src/lib/market-pass.ts'),
    '@/lib/market-pass-server': marketPassServer,
  })
  const server = load('src/lib/market-pass-reconciliation-server.ts', {
    '@/lib/payapp-server': {
      cancelPayAppPayment: async (input) => {
        calls.cancels.push(input)
        return cancel(input)
      },
    },
    '@/lib/market-pass-server': marketPassServer,
    '@/lib/market-pass-webhook-server': marketPassWebhook,
  }, calls.logs)
  return { server, calls }
}

const ok = (data) => ({ data, error: null })
const raise = (message, code = 'P0001') => ({ data: null, error: { code, message } })
const order = (overrides) => ({ orderUuid: 'o-1', orderId: 'PAYAPP_PASS_A', status: 'ready', action: 'expire_ready', mulNo: '7000', expiresAt: new Date(Date.now() - HOUR).toISOString(), ...overrides })
const batch = (orders, stuckRefunds = []) => () => ok({ orders, stuckRefunds })
const terminalCalls = (calls) => calls.rpc.filter((call) => call.name === 'mark_market_pass_order_terminal').map((call) => call.args)

// ── 계약 ────────────────────────────────────────────────────────────────────────────────
test('⑳ 대사는 cancelPayAppPayment 를 결제창 취소(mode ready)로만 부르고, 환불 RPC(finalize·record·admin_refund)를 부르지 않는다', () => {
  const callsInSource = [...serverSource.matchAll(/cancelPayAppPayment\(([^)]*)\)/g)].map((match) => match[1])
  assert.equal(callsInSource.length, 1)
  for (const args of callsInSource) assert.match(args, /mode: 'ready'/)
  assert.doesNotMatch(serverSource, /finalize_market_pass_refund|record_market_pass_refund_provider_cancel|admin_refund_market_pass|retry_market_pass_refund\b/)
})

test('대사가 쓰는 M2 함수 이름·retry 결과 이름이 원문과 같다', () => {
  for (const name of ['claim_market_pass_reconciliation_batch', 'retry_market_pass_fulfillment', 'mark_market_pass_order_terminal', 'requeue_stuck_market_pass_refund']) {
    assert.ok(M2.includes(`CREATE OR REPLACE FUNCTION public.${name}(`), name)
    assert.ok(serverSource.includes(`'${name}'`), name)
  }
  const start = M2.indexOf('CREATE OR REPLACE FUNCTION public.retry_market_pass_fulfillment(')
  const body = M2.slice(start, M2.indexOf('$fn_retry_market_pass_fulfillment$;', start))
  const names = new Set([...body.matchAll(/'result',\s*'([a-z_]+)'/g)].map((match) => match[1]))
  for (const match of body.matchAll(/(?:THEN|ELSE) '([a-z_]+)'/g)) names.add(match[1])
  assert.deepEqual([...names].sort(), ['already_fulfilled', 'fulfilled', 'not_retryable', 'retry_exhausted', 'retry_failed', 'withdrawn_member_hold'])
  for (const name of names) assert.ok(serverSource.includes(`case '${name}':`), name)
  // claim 반환 키(orders·stuckRefunds 와 각 행 키)
  const claim = M2.slice(M2.indexOf('CREATE OR REPLACE FUNCTION public.claim_market_pass_reconciliation_batch('))
  for (const key of ['orderUuid', 'orderId', 'status', 'action', 'mulNo', 'expiresAt', 'requestId', 'orders', 'stuckRefunds']) assert.ok(claim.includes(`'${key}'`), key)
  for (const action of ['cancellation', 'fulfillment', 'expire_preparing', 'expire_ready_unknown', 'expire_ready']) {
    assert.ok(claim.includes(`'${action}'`), action)
    assert.ok(serverSource.includes(`case '${action}':`), action)
  }
})

test('route: 충전 대사를 try…finally 로 감싸 finally 에서 회원권 단계를 부르고, 응답에 회원권 결과를 넣지 않는다', () => {
  assert.match(routeSource, /try \{\s+run = await reconcilePendingPayments\(parsed\.data\.limit\)\s+\} finally \{\s+await reconcileMarketPassOrders\(parsed\.data\.limit, maxDuration \* 1000 - \(Date\.now\(\) - startedAt\)\)\s+\}/)
  assert.match(routeSource, /^export const maxDuration = 300$/m)
  // 시작 시각은 POST 첫 줄(충전 단계가 쓴 시간이 예산에서 빠진다)
  assert.match(routeSource, /export async function POST\(request: Request\) \{\s+const startedAt = Date\.now\(\)/)
})

// ── route 동작 ──────────────────────────────────────────────────────────────────────────
function loadRoute({ charge, pass }) {
  const order = []
  const budgets = []
  const route = load('src/app/api/internal/payments/reconcile/route.ts', {
    'next/server': { NextResponse },
    '@/lib/payment-reconciliation-server': {
      reconcilePendingPayments: async (limit) => {
        order.push(['charge', limit])
        return charge()
      },
    },
    '@/lib/market-pass-reconciliation-server': {
      reconcileMarketPassOrders: async (limit, timeBudgetMs) => {
        order.push(['pass', limit])
        budgets.push(timeBudgetMs)
        return pass()
      },
    },
  })
  return { route, order, budgets }
}

const request = () => new Request('https://example.com/api/internal/payments/reconcile', {
  method: 'POST',
  headers: { Authorization: 'Bearer cron-secret', 'content-type': 'application/json' },
  body: JSON.stringify({ limit: 7 }),
})

test('route: 충전 대사가 성공하면 회원권 단계가 그 뒤에 돌고 응답은 지금 모양 그대로', async () => {
  process.env.CRON_SECRET = 'cron-secret'
  const { route, order } = loadRoute({
    charge: () => ({ acquired: true, runId: 'run-1', backlog: 0, results: [{ orderId: 'PAYAPP_X', outcome: 'payment_expired' }] }),
    pass: () => ({ orders: [{ orderUuid: 'o-1', outcome: 'expired' }], refundsRequeued: 0, failures: [] }),
  })
  const response = await route.POST(request())
  assert.equal(response.status, 200)
  assert.deepEqual(await response.json(), { success: true, acquired: true, runId: 'run-1', backlog: 0, processed: 1, results: [{ orderId: 'PAYAPP_X', outcome: 'payment_expired' }] })
  assert.deepEqual(order, [['charge', 7], ['pass', 7]])
})

test('route: 충전 대사가 던져도 회원권 단계는 돌고, 충전 예외가 그대로 나간다(응답 500 동작 불변)', async () => {
  process.env.CRON_SECRET = 'cron-secret'
  const { route, order } = loadRoute({
    charge: () => { throw new Error('PAYMENT_RECONCILIATION_START_FAILED') },
    pass: () => ({ orders: [], refundsRequeued: 0, failures: [] }),
  })
  await assert.rejects(route.POST(request()), /PAYMENT_RECONCILIATION_START_FAILED/)
  assert.deepEqual(order, [['charge', 7], ['pass', 7]])
})

test('route: 회원권 단계 시간 예산 = maxDuration(300초) − 충전 단계까지 쓴 시간', async () => {
  process.env.CRON_SECRET = 'cron-secret'
  const realNow = Date.now
  let now = realNow()
  Date.now = () => now
  try {
    const { route, budgets } = loadRoute({
      charge: () => {
        now += 200_000
        return { acquired: true, runId: 'run-1', backlog: 0, results: [] }
      },
      pass: () => ({ orders: [], refundsRequeued: 0, failures: [] }),
    })
    assert.equal((await route.POST(request())).status, 200)
    assert.deepEqual(budgets, [100_000])
  } finally {
    Date.now = realNow
  }
})

// ── 대사 동작(14-2) ─────────────────────────────────────────────────────────────────────
test('만료된 ready_unknown + mul_no: 취소 성공 → expired(PAYAPP_READY_EXPIRED), 2시간 안 실패 → 그대로, 넘으면 manual_review(PAYAPP_READY_CANCEL_FAILED)', async () => {
  const cases = [
    { label: 'success', cancel: async () => {}, expiresAt: new Date(Date.now() - HOUR).toISOString(), terminal: [['ready_unknown', 'expired', 'PAYAPP_READY_EXPIRED']], outcome: 'expired' },
    { label: 'within grace', cancel: async () => { throw new Error('PAYAPP_REQUEST_REJECTED') }, expiresAt: new Date(Date.now() - HOUR).toISOString(), terminal: [], outcome: 'retry_later' },
    { label: 'after grace', cancel: async () => { throw new Error('PAYAPP_REQUEST_REJECTED') }, expiresAt: new Date(Date.now() - 3 * HOUR).toISOString(), terminal: [['ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED']], outcome: 'manual_review' },
  ]
  for (const item of cases) {
    const { server, calls } = setup({
      cancel: item.cancel,
      rpc: {
        claim_market_pass_reconciliation_batch: batch([order({ status: 'ready_unknown', action: 'expire_ready_unknown', expiresAt: item.expiresAt })]),
        mark_market_pass_order_terminal: (args) => ok({ ok: true, changed: true, status: args.p_status }),
      },
    })
    const summary = await server.reconcileMarketPassOrders(20, BUDGET)
    assert.deepEqual(calls.cancels, [{ mulNo: '7000', memo: '결제 요청 만료', mode: 'ready' }], item.label)
    assert.deepEqual(terminalCalls(calls).map((args) => [args.p_expected_status, args.p_status, args.p_code]), item.terminal, item.label)
    assert.equal(summary.orders[0].outcome, item.outcome, item.label)
    assert.equal(calls.alerts.length, 0, item.label)
  }
})

test('mul_no 가 없으면: ready_unknown → expired(PAYAPP_REQUEST_OUTCOME_EXPIRED), ready → manual_review(PAYAPP_READY_CANCEL_FAILED), 결제창 취소 없음', async () => {
  const { server, calls } = setup({
    rpc: {
      claim_market_pass_reconciliation_batch: batch([
        order({ orderUuid: 'o-1', status: 'ready_unknown', action: 'expire_ready_unknown', mulNo: null }),
        order({ orderUuid: 'o-2', status: 'ready', action: 'expire_ready', mulNo: null }),
        order({ orderUuid: 'o-3', status: 'preparing', action: 'expire_preparing', mulNo: null }),
      ]),
      mark_market_pass_order_terminal: (args) => ok({ ok: true, changed: true, status: args.p_status }),
    },
  })
  await server.reconcileMarketPassOrders(20, BUDGET)
  assert.equal(calls.cancels.length, 0)
  assert.deepEqual(terminalCalls(calls).map((args) => [args.p_order_uuid, args.p_expected_status, args.p_status, args.p_code]), [
    ['o-1', 'ready_unknown', 'expired', 'PAYAPP_REQUEST_OUTCOME_EXPIRED'],
    ['o-2', 'ready', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED'],
    ['o-3', 'preparing', 'expired', 'PAYAPP_REQUEST_NOT_SENT'],
  ])
})

test('약속 ②: PASS_INPUT_INVALID 는 다시 던지지 않고 그 주문만 건너뛰며 경보 1건, PASS_PAID_ORDER_NOT_TERMINABLE 은 경보 없이 건너뛴다', async () => {
  const { server, calls } = setup({
    rpc: {
      claim_market_pass_reconciliation_batch: batch([
        order({ orderUuid: 'o-1', action: 'expire_ready', mulNo: null }),
        order({ orderUuid: 'o-2', status: 'ready_unknown', action: 'expire_ready_unknown', mulNo: null }),
        order({ orderUuid: 'o-3', status: 'preparing', action: 'expire_preparing', mulNo: null }),
      ]),
      mark_market_pass_order_terminal: (args) => {
        if (args.p_order_uuid === 'o-1') return raise('PASS_INPUT_INVALID')
        if (args.p_order_uuid === 'o-2') return ok({ ok: false, code: 'PASS_PAID_ORDER_NOT_TERMINABLE', status: 'ready_unknown' })
        return ok({ ok: true, changed: false, status: 'ready' })
      },
    },
  })
  const summary = await server.reconcileMarketPassOrders(20, BUDGET)
  assert.deepEqual(summary.orders.map((item) => item.outcome), ['skipped_input_invalid', 'skipped_paid', 'unchanged'])
  assert.deepEqual(calls.alerts.map((alert) => alert.p_code), ['PASS_RECONCILE_FAILED'])
  assert.deepEqual(calls.alerts[0].p_details.codes, ['PASS_INPUT_INVALID'])
})

test('부여 재시도: not_retryable 은 manual_review(PASS_FULFILLMENT_NOT_RETRYABLE), 나머지는 상태를 바꾸지 않는다', async () => {
  for (const [result, terminal, outcome] of [
    ['not_retryable', [['fulfillment_pending', 'manual_review', 'PASS_FULFILLMENT_NOT_RETRYABLE']], 'manual_review'],
    ['fulfilled', [], 'fulfilled'],
    ['already_fulfilled', [], 'already_fulfilled'],
    ['withdrawn_member_hold', [], 'withdrawn_member_hold'],
    ['retry_failed', [], 'retry_later'],
    ['retry_exhausted', [], 'retry_exhausted'],
  ]) {
    const { server, calls } = setup({
      rpc: {
        claim_market_pass_reconciliation_batch: batch([order({ status: 'fulfillment_pending', action: 'fulfillment' })]),
        retry_market_pass_fulfillment: () => ok({ result, payment_order_id: 'o-1' }),
        mark_market_pass_order_terminal: (args) => ok({ ok: true, changed: true, status: args.p_status }),
      },
    })
    const summary = await server.reconcileMarketPassOrders(20, BUDGET)
    assert.deepEqual(terminalCalls(calls).map((args) => [args.p_expected_status, args.p_status, args.p_code]), terminal, result)
    assert.equal(summary.orders[0].outcome, outcome, result)
    assert.equal(calls.alerts.length, 0, result)
    assert.equal(calls.notices.length, 0, result)
  }
})

test('미처리 취소 표식: 처리 결과가 refund_finalized + transitioned 면 대사가 환불 완료 알림을 보낸다(아니면 보내지 않음)', async () => {
  for (const transitioned of [true, false]) {
    const { server, calls } = setup({
      rpc: {
        claim_market_pass_reconciliation_batch: batch([order({ status: 'completed', action: 'cancellation' })]),
        process_market_pass_cancellation: () => ok({
          ok: true, result: 'refund_finalized', marker: 'cancel', payment_order_id: 'o-1', user_id: 'u-1',
          transitioned, subject_label: '영어', amount: 300000,
        }),
      },
    })
    await server.reconcileMarketPassOrders(20, BUDGET)
    assert.deepEqual(calls.rpc.map((call) => call.name), ['claim_market_pass_reconciliation_batch', 'process_market_pass_cancellation'])
    assert.deepEqual(calls.rpc[1].args, { p_order_uuid: 'o-1' })
    assert.deepEqual(calls.notices, transitioned ? [{ userId: 'u-1', subjectLabel: '영어', amount: 300000 }] : [])
  }
})

test('10분 넘게 processing 인 환불은 requeue 로만 돌리고(페이앱 취소 없음), 재시도 계열 오류는 경보 없이 다음 회차로', async () => {
  const { server, calls } = setup({
    rpc: {
      claim_market_pass_reconciliation_batch: batch(
        [order({ status: 'completed', action: 'cancellation' })],
        [{ requestId: 'r-1', lastAttemptAt: '2026-12-08T00:00:00Z' }, { requestId: 'r-2', lastAttemptAt: '2026-12-08T00:01:00Z' }]
      ),
      process_market_pass_cancellation: () => raise('PASS_CANCELLATION_STATE_CHANGED', '40001'),
      requeue_stuck_market_pass_refund: (args) => ok({ changed: args.p_request_id === 'r-1', status: 'retryable_failed' }),
    },
  })
  const summary = await server.reconcileMarketPassOrders(20, BUDGET)
  assert.equal(summary.refundsRequeued, 1)
  assert.deepEqual(summary.orders, [{ orderUuid: 'o-1', outcome: 'retry_later' }])
  assert.equal(calls.cancels.length, 0)
  assert.equal(calls.alerts.length, 0)
})

test('회원권 단계는 예외를 던지지 않는다: 배치·처리 실패는 PASS_RECONCILE_FAILED 경보(dedupe_key 고정·문구 끝 고정) 한 건', async () => {
  const claimFails = setup({ rpc: { claim_market_pass_reconciliation_batch: () => raise('PASS_INPUT_INVALID') } })
  const summary = await claimFails.server.reconcileMarketPassOrders(20, BUDGET)
  assert.deepEqual(summary.failures, ['PASS_INPUT_INVALID'])
  const [alert] = claimFails.calls.alerts
  assert.equal(alert.p_code, 'PASS_RECONCILE_FAILED')
  assert.equal(alert.p_severity, 'warning')
  assert.equal(alert.p_details.dedupe_key, 'pass_reconcile_failed')
  assert.ok(alert.p_message.endsWith(SUFFIX))
  assert.equal('payment_order_id' in alert.p_details || 'mul_no' in alert.p_details, false)

  // 한 주문의 실패는 다른 주문을 막지 않는다
  const oneFails = setup({
    rpc: {
      claim_market_pass_reconciliation_batch: batch([
        order({ orderUuid: 'o-1', status: 'completed', action: 'cancellation' }),
        order({ orderUuid: 'o-2', status: 'preparing', action: 'expire_preparing', mulNo: null }),
      ]),
      process_market_pass_cancellation: () => raise('PASS_ORDER_NOT_FOUND'),
      mark_market_pass_order_terminal: (args) => ok({ ok: true, changed: true, status: args.p_status }),
    },
  })
  const partial = await oneFails.server.reconcileMarketPassOrders(20, BUDGET)
  assert.deepEqual(partial.orders.map((item) => item.outcome), ['failed', 'expired'])
  assert.deepEqual(oneFails.calls.alerts.map((item) => item.p_code), ['PASS_RECONCILE_FAILED'])

  // 서비스 키 클라이언트를 만들지 못해도 던지지 않는다
  const noDb = setup({ dbThrows: true })
  const result = await noDb.server.reconcileMarketPassOrders(20, BUDGET)
  assert.equal(result.failures.length, 1)
})

test('시간 예산: 다 쓰면 남은 주문·환불 재처리 대기는 다음 회차로 넘기고 경보 없이 로그만, 그 전 실패의 경보는 그대로', async () => {
  const realNow = Date.now
  let now = realNow()
  Date.now = () => now
  try {
    // 예산이 한 건 여유(30초)보다 적으면 배치를 집지도 않는다(리스를 잡지 않음)
    const none = setup({ rpc: {} })
    const empty = await none.server.reconcileMarketPassOrders(20, 29_000)
    assert.deepEqual(empty, { orders: [], refundsRequeued: 0, failures: [] })
    assert.deepEqual(none.calls.rpc, [])
    assert.equal(none.calls.alerts.length, 0)
    assert.equal(none.calls.logs.length, 1)

    // 첫 건이 60초를 쓰면(예산 80초 − 여유 30초 = 50초 초과) 나머지는 넘긴다
    const partial = setup({
      rpc: {
        claim_market_pass_reconciliation_batch: batch(
          [
            order({ orderUuid: 'o-1', status: 'completed', action: 'cancellation' }),
            order({ orderUuid: 'o-2', status: 'preparing', action: 'expire_preparing', mulNo: null }),
            order({ orderUuid: 'o-3', status: 'preparing', action: 'expire_preparing', mulNo: null }),
          ],
          [{ requestId: 'r-1', lastAttemptAt: '2026-12-08T00:00:00Z' }]
        ),
        process_market_pass_cancellation: () => {
          now += 60_000
          return raise('PASS_ORDER_NOT_FOUND')
        },
      },
    })
    const summary = await partial.server.reconcileMarketPassOrders(20, 80_000)
    assert.deepEqual(summary.orders, [{ orderUuid: 'o-1', outcome: 'failed' }])
    assert.deepEqual(partial.calls.rpc.map((call) => call.name), ['claim_market_pass_reconciliation_batch', 'process_market_pass_cancellation'])
    assert.equal(partial.calls.logs.length, 1)
    assert.deepEqual(partial.calls.logs[0][1], { deferredOrders: 2, deferredRefunds: 1 })
    // 예산 초과는 경보가 아니다 — 경보는 넘기기 전의 실제 실패 한 건뿐
    assert.deepEqual(partial.calls.alerts.map((alert) => alert.p_code), ['PASS_RECONCILE_FAILED'])
    assert.deepEqual(partial.calls.alerts[0].p_details.codes, ['PASS_ORDER_NOT_FOUND'])
  } finally {
    Date.now = realNow
  }
})
