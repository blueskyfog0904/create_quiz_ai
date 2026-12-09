import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { load } from './helpers/market-images-harness.mjs'

// 32번 묶음 코드 2차 P2: 페이앱 통보 처리기의 회원권 분기(계획 6-4·6-9·5-2·5-3).
// 계약 ⑤(회원권 조회가 사이트 밖 무시 분기보다 앞), ⑲(완료 집합 = M2 결과 이름), 6-4 약속 ①·③ 과 회원 알림 규칙을 본다.

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const webhookSource = read('src/lib/payapp-webhook-server.ts')
const passWebhookSource = read('src/lib/market-pass-webhook-server.ts')
const M2 = read('supabase/migrations/20270102101000_market_pass_core.sql')

const ENV = {
  PAYAPP_USERID: 'seller01',
  PAYAPP_LINKKEY: 'link-key-secret',
  PAYAPP_LINKVAL: 'link-val-secret',
  PAYMENT_CALLBACK_ORIGIN: 'https://www.example.com',
}
Object.assign(process.env, ENV)

const ORDER_UUID = '00000000-0000-4000-8000-0000000000a1'
const OTHER_UUID = '00000000-0000-4000-8000-0000000000b2'
const USER_UUID = '00000000-0000-4000-8000-0000000000c3'
const PASS_ORDER_ID = 'PAYAPP_PASS_MABC123_0123456789ABCDEF0123456789ABCDEF'
const SUFFIX = '— 관리자 > 회원권(/admin/passes)에서 대표가 처리'

const memberSent = []
const passNotices = []
let passNoticeResult = { sent: true }
const payapp = load('src/lib/payapp-server.ts')
const marketPassWebhook = load('src/lib/market-pass-webhook-server.ts', {
  '@/lib/market-pass': load('src/lib/market-pass.ts'),
  '@/lib/market-pass-server': {
    notifyMarketPassRefundCompleted: async (input) => {
      passNotices.push(input)
      return passNoticeResult
    },
  },
})
const { handlePayAppFeedback } = load('src/lib/payapp-webhook-server.ts', {
  '@/lib/payapp-server': payapp,
  '@/lib/member-notifications-server': {
    sendMemberNotification: async (request) => {
      memberSent.push(request)
      return { sent: true }
    },
  },
  '@/lib/market-pass-webhook-server': marketPassWebhook,
})

function body(overrides = {}) {
  return new URLSearchParams({
    userid: 'seller01',
    linkkey: 'link-key-secret',
    linkval: 'link-val-secret',
    mul_no: '5000',
    var1: PASS_ORDER_ID,
    pay_state: '4',
    price: '300000',
    pay_type: '1',
    pay_date: '2026-12-08 10:00:00',
    feedbacktype: '0',
    ...overrides,
  }).toString()
}

function createFakeAdmin(rpc = {}) {
  const events = new Map()
  const calls = { rpc: [], alerts: [] }
  const admin = {
    events,
    calls,
    from(table) {
      assert.equal(table, 'payment_webhook_events')
      return {
        insert(row) {
          if (events.has(row.transmission_id)) return Promise.resolve({ error: { code: '23505' } })
          events.set(row.transmission_id, { ...row, processing_status: 'pending' })
          return Promise.resolve({ error: null })
        },
        update(values) {
          return {
            eq: (_column, value) => ({
              neq(column, excluded) {
                const event = events.get(value)
                if (event && event[column] !== excluded) Object.assign(event, values)
                return Promise.resolve({ error: null })
              },
            }),
          }
        },
        select() {
          return { eq: (_column, value) => ({ maybeSingle: () => Promise.resolve({ data: events.get(value) ?? null, error: null }) }) }
        },
      }
    },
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
  return admin
}

const ok = (data) => ({ data, error: null })
const fail = (code) => ({ data: null, error: { code, message: code } })
const rpcNames = (admin) => admin.calls.rpc.map((call) => call.name)

function reset() {
  memberSent.length = 0
  passNotices.length = 0
  passNoticeResult = { sent: true }
}

// ── 계약 ⑤·⑲ ────────────────────────────────────────────────────────────────────────────
test('⑤ 회원권 조회 호출은 충전 함수보다 앞(var1 PAYAPP_PASS_)·사이트 밖 무시 분기보다 앞(order_not_found)', () => {
  const handler = webhookSource.slice(webhookSource.indexOf('export async function handlePayAppFeedback'))
  const prefixCall = handler.indexOf('notFoundFallsThrough: false')
  const chargeApply = handler.indexOf("admin.rpc('apply_payapp_feedback'")
  const fallbackCall = handler.indexOf('notFoundFallsThrough: true')
  const foreign = handler.indexOf("'PAYAPP_FOREIGN_FEEDBACK'")
  const commonAlert = handler.indexOf('return replyIgnoredFeedback(')
  assert.ok(prefixCall > 0 && chargeApply > prefixCall, '접두사 분기가 충전 apply 보다 앞')
  assert.ok(fallbackCall > chargeApply, '찾기 분기는 충전 apply 뒤')
  assert.ok(foreign > fallbackCall, '회원권 찾기가 사이트 밖 무시보다 앞')
  assert.ok(commonAlert > foreign, '회원권 찾기가 주문 없음 경보보다 앞')
  assert.match(handler.slice(fallbackCall - 200, fallbackCall), /if \(result\.result === 'order_not_found'\)/)
  assert.match(passWebhookSource, /admin\.rpc\('apply_market_pass_feedback'/)
})

function functionBody(source, name) {
  const start = source.indexOf(`CREATE OR REPLACE FUNCTION public.${name}(`)
  assert.ok(start >= 0, name)
  return source.slice(start, source.indexOf(`$fn_${name}$;`, start))
}

function resultNames(fnBody) {
  const names = new Set()
  for (const match of fnBody.matchAll(/'result',\s*'([a-z_]+)'/g)) names.add(match[1])
  for (const match of fnBody.matchAll(/v_result := '([a-z_]+)'/g)) names.add(match[1])
  // apply 의 부여 결과 CASE(… THEN 'recorded_pending' WHEN … THEN 'withdrawn_member_hold' ELSE 'fulfilled' END)
  for (const match of fnBody.matchAll(/'result', CASE ([\s\S]*?) END/g)) {
    for (const inner of match[1].matchAll(/(?:THEN|ELSE) '([a-z_]+)'/g)) names.add(inner[1])
  }
  return names
}

test('⑲ 완료 집합 = M2 apply 결과 이름(ignored·order_not_found·cancel_marker_recorded 제외), 취소 결과 집합 = M2 처리 함수 결과 이름', () => {
  const applyNames = resultNames(functionBody(M2, 'apply_market_pass_feedback'))
  const routed = new Set(['ignored', 'order_not_found', 'cancel_marker_recorded'])
  for (const name of routed) assert.ok(applyNames.has(name), name)
  assert.deepEqual(
    [...marketPassWebhook.MARKET_PASS_FEEDBACK_COMPLETED_RESULTS].sort(),
    [...applyNames].filter((name) => !routed.has(name)).sort()
  )
  assert.equal(marketPassWebhook.MARKET_PASS_FEEDBACK_COMPLETED_RESULTS.has('ignored'), false)
  assert.equal(marketPassWebhook.MARKET_PASS_FEEDBACK_COMPLETED_RESULTS.has('order_not_found'), false)

  const processNames = resultNames(functionBody(M2, 'process_market_pass_cancellation'))
  assert.deepEqual([...marketPassWebhook.MARKET_PASS_CANCELLATION_RESULTS].sort(), [...processNames].sort())
  // 처리 함수의 모든 반환에 marker 가 있어 두 번째 호출 조건을 판단할 수 있다
  const processBody = functionBody(M2, 'process_market_pass_cancellation')
  const returns = [...processBody.matchAll(/RETURN jsonb_build_object\('ok', true, 'result'[^;]*;/g)].map((match) => match[0])
  assert.ok(returns.length >= 3)
  for (const statement of returns) assert.match(statement, /'marker'/)
})

test('약속 ①: alert_recorded 를 실은 결과는 M2 에서 회원 키가 없고, 처리기는 그 결과에 공통 경보 분기를 타지 않는다(원문)', () => {
  const applyBody = functionBody(M2, 'apply_market_pass_feedback')
  const alertRecorded = [...applyBody.matchAll(/RETURN jsonb_build_object\([^;]*'alert_recorded', true\);/g)].map((match) => match[0])
  assert.equal(alertRecorded.length, 2)
  for (const statement of alertRecorded) assert.doesNotMatch(statement, /payment_order_id|'order_id'|mul_no|user_id/)
  const passHandler = webhookSource.slice(webhookSource.indexOf('async function handleMarketPassFeedback'), webhookSource.indexOf('export async function handlePayAppFeedback'))
  const skip = passHandler.indexOf('if (result.alert_recorded === true)')
  assert.ok(skip > 0 && skip < passHandler.indexOf('return replyIgnoredFeedback('))
})

test('회원권 경로는 충전 회원 알림 종류를 만들지 않고, 웹훅 파일의 알림 종류는 충전 두 가지뿐이다', () => {
  assert.deepEqual([...webhookSource.matchAll(/kind: '(\w+)' as const/g)].map((match) => match[1]).sort(), ['chargeCompleted', 'chargeRefundProviderFinalized'])
  assert.doesNotMatch(webhookSource, /marketPassRefundCompleted/)
  const passHandler = webhookSource.slice(webhookSource.indexOf('async function handleMarketPassFeedback'), webhookSource.indexOf('export async function handlePayAppFeedback'))
  assert.doesNotMatch(passHandler, /userNotification|cancellationFollowUps|process_payapp_cancellation/)
})

// ── 동작 ────────────────────────────────────────────────────────────────────────────────
test('var1 PAYAPP_PASS_ 통보는 충전 apply 를 부르지 않고 회원권 apply 로 같은 인자를 넘긴다', async () => {
  reset()
  const admin = createFakeAdmin({
    apply_market_pass_feedback: () => ok({ result: 'fulfilled', payment_order_id: ORDER_UUID, order_id: PASS_ORDER_ID, user_id: USER_UUID }),
  })
  assert.deepEqual(await handlePayAppFeedback(body(), admin), { body: 'SUCCESS', status: 200 })
  assert.deepEqual(rpcNames(admin), ['apply_market_pass_feedback'])
  assert.deepEqual(admin.calls.rpc[0].args, {
    p_userid: 'seller01',
    p_mul_no: '5000',
    p_orig_mul_no: null,
    p_order_id: PASS_ORDER_ID,
    p_pay_state: 4,
    p_price: 300000,
    p_orig_price: null,
    p_pay_type: 1,
    p_pay_date: '2026-12-08T01:00:00.000Z',
    p_canceldate: null,
  })
  assert.equal(admin.events.get('payapp:5000:4').processing_status, 'completed')
  // 결제 완료 회원 알림은 없다(결과 화면이 보여 줌) — 충전 chargeCompleted 도 가지 않는다
  assert.equal(memberSent.length, 0)
  assert.equal(passNotices.length, 0)

  // 같은 통보가 다시 오면 처리하지 않는다
  await handlePayAppFeedback(body({ feedbacktype: '1' }), admin)
  assert.equal(admin.calls.rpc.length, 1)
})

test('var1 없는 통보: 충전 주문이 없으면 회원권 주문을 찾아 회원권 경로로 처리한다(6-9)', async () => {
  reset()
  const admin = createFakeAdmin({
    apply_payapp_feedback: () => ok({ result: 'order_not_found' }),
    apply_market_pass_feedback: () => ok({ result: 'already_fulfilled', payment_order_id: ORDER_UUID, order_id: PASS_ORDER_ID, user_id: USER_UUID }),
  })
  assert.equal((await handlePayAppFeedback(body({ var1: '' }), admin)).body, 'SUCCESS')
  assert.deepEqual(rpcNames(admin), ['apply_payapp_feedback', 'apply_market_pass_feedback'])
  assert.equal(admin.events.get('payapp:5000:4').processing_status, 'completed')
  assert.equal(admin.calls.alerts.length, 0)
})

test('var1 없는 통보가 어느 표에도 없으면 지금처럼 사이트 밖 무시(경보 없음), 충전 주문이 있으면 회원권 함수를 부르지 않는다', async () => {
  reset()
  const foreign = createFakeAdmin({
    apply_payapp_feedback: () => ok({ result: 'order_not_found' }),
    apply_market_pass_feedback: () => ok({ result: 'order_not_found' }),
  })
  assert.equal((await handlePayAppFeedback(body({ var1: '' }), foreign)).body, 'SUCCESS')
  assert.equal(foreign.events.get('payapp:5000:4').last_error_code, 'PAYAPP_FOREIGN_FEEDBACK')
  assert.equal(foreign.calls.alerts.length, 0)

  const charge = createFakeAdmin({
    apply_payapp_feedback: () => ok({ result: 'fulfilled', payment_order_id: OTHER_UUID, user_id: USER_UUID }),
  })
  await handlePayAppFeedback(body({ var1: 'PAYAPP_ORDER_1' }), charge)
  assert.deepEqual(rpcNames(charge), ['apply_payapp_feedback'])
  assert.equal(memberSent[0].kind, 'chargeCompleted')
})

test('회원권 조회 RPC 가 실패하면 503 과 APPLY 기록(재통보를 첫 처리로 봄)', async () => {
  reset()
  for (const var1 of ['', PASS_ORDER_ID]) {
    const admin = createFakeAdmin({
      apply_payapp_feedback: () => ok({ result: 'order_not_found' }),
      apply_market_pass_feedback: () => fail('57014'),
    })
    assert.deepEqual(await handlePayAppFeedback(body({ var1 }), admin), { body: 'FAIL', status: 503 })
    assert.equal(admin.events.get('payapp:5000:4').processing_status, 'failed')
    assert.equal(admin.events.get('payapp:5000:4').last_error_code, 'APPLY:57014')
    assert.deepEqual(admin.calls.alerts.map((alert) => alert.p_code), ['PAYAPP_FEEDBACK_APPLY_FAILED'])
    // 문구 끝 고정은 var1 이 회원권 주문번호일 때만(var1 없는 통보는 사이트 밖 결제일 수 있다)
    assert.equal(admin.calls.alerts[0].p_message.endsWith(SUFFIX), var1 === PASS_ORDER_ID, var1)
  }
})

test('회원권 경로의 PASS_MUL_NO_DUPLICATED 는 결제완료여도 critical, 충전 경로의 ignored 경보 등급은 그대로', async () => {
  reset()
  for (const var1 of ['', PASS_ORDER_ID]) {
    const admin = createFakeAdmin({
      apply_payapp_feedback: () => ok({ result: 'order_not_found' }),
      apply_market_pass_feedback: () => ok({ result: 'ignored', reason: 'PASS_MUL_NO_DUPLICATED', payment_order_id: ORDER_UUID, order_id: PASS_ORDER_ID }),
    })
    assert.deepEqual(await handlePayAppFeedback(body({ var1 }), admin), { body: 'SUCCESS', status: 200 })
    const [alert] = admin.calls.alerts
    assert.equal(alert.p_code, 'PASS_MUL_NO_DUPLICATED')
    assert.equal(alert.p_severity, 'critical', var1)
    assert.ok(alert.p_message.endsWith(SUFFIX))
  }

  const charge = createFakeAdmin({
    apply_payapp_feedback: () => ok({ result: 'ignored', reason: 'PASS_MUL_NO_DUPLICATED', payment_order_id: OTHER_UUID }),
  })
  await handlePayAppFeedback(body({ var1: 'PAYAPP_ORDER_1' }), charge)
  assert.deepEqual(rpcNames(charge), ['apply_payapp_feedback'])
  assert.equal(charge.calls.alerts[0].p_severity, 'warning')
  assert.equal(charge.calls.alerts[0].p_message.endsWith(SUFFIX), false)
  // 충전 경로의 호출은 인자를 더하지 않는다
  assert.match(webhookSource, /return replyIgnoredFeedback\(admin, transmissionId, feedback, followUps, result\)\n/)
})

test('약속 ①: alert_recorded:true 결과는 공통 경보 분기를 건너뛴다(두 번째 경보 없음, 이벤트 ignored)', async () => {
  reset()
  for (const reason of ['PASS_ADMIN_CONFIRMED_UNVERIFIED_FEEDBACK', 'PAYAPP_FEEDBACK_AMOUNT_MISMATCH']) {
    for (const var1 of ['', PASS_ORDER_ID]) {
      const admin = createFakeAdmin({
        apply_payapp_feedback: () => ok({ result: 'order_not_found' }),
        apply_market_pass_feedback: () => ok({ result: 'ignored', reason, alert_recorded: true }),
      })
      assert.deepEqual(await handlePayAppFeedback(body({ var1 }), admin), { body: 'SUCCESS', status: 200 })
      const event = admin.events.get('payapp:5000:4')
      assert.equal(event.processing_status, 'ignored')
      assert.equal(event.last_error_code, reason)
      assert.equal(admin.calls.alerts.length, 0, `${reason}/${var1}`)
    }
  }
})

test('ignored(alert_recorded 없음)·var1 있는 order_not_found 는 충전과 같은 경보 분기(문구 끝 고정)', async () => {
  reset()
  for (const [payState, severity] of [['9', 'critical'], ['70', 'critical'], ['4', 'warning'], ['1', 'warning']]) {
    const admin = createFakeAdmin({
      apply_market_pass_feedback: () => ok({ result: 'ignored', reason: 'PAYAPP_FEEDBACK_AMOUNT_MISMATCH', payment_order_id: ORDER_UUID, order_id: PASS_ORDER_ID }),
    })
    assert.equal((await handlePayAppFeedback(body({ pay_state: payState, orig_mul_no: '4999' }), admin)).body, 'SUCCESS')
    assert.equal(admin.events.get(`payapp:5000:${payState}`).processing_status, 'ignored')
    const [alert] = admin.calls.alerts
    assert.equal(alert.p_code, 'PAYAPP_FEEDBACK_AMOUNT_MISMATCH')
    assert.equal(alert.p_severity, severity, payState)
    assert.equal(alert.p_details.payment_order_id, ORDER_UUID)
    assert.ok(alert.p_message.endsWith(SUFFIX))
  }

  const notFound = createFakeAdmin({ apply_market_pass_feedback: () => ok({ result: 'order_not_found' }) })
  await handlePayAppFeedback(body({ pay_state: '9' }), notFound)
  assert.equal(notFound.events.get('payapp:5000:9').processing_status, 'ignored')
  assert.equal(notFound.calls.alerts[0].p_code, 'PAYAPP_FEEDBACK_ORDER_NOT_FOUND')
  assert.equal(notFound.calls.alerts[0].p_severity, 'critical')
  assert.equal(notFound.calls.alerts[0].p_details.order_id, PASS_ORDER_ID)
})

test('완료 결과는 모두 이벤트를 닫고 SUCCESS, 회원 알림 없음, 금액 충돌·결제수단 경보는 충전 후속 경보 그대로(문구 끝 고정)', async () => {
  reset()
  for (const result of marketPassWebhook.MARKET_PASS_FEEDBACK_COMPLETED_RESULTS) {
    const admin = createFakeAdmin({
      apply_market_pass_feedback: () => ok({ result, payment_order_id: ORDER_UUID, user_id: USER_UUID, paid_amount_conflict: true, pay_type_mismatch: true }),
    })
    assert.deepEqual(await handlePayAppFeedback(body(), admin), { body: 'SUCCESS', status: 200 }, result)
    assert.equal(admin.events.get('payapp:5000:4').processing_status, 'completed', result)
    assert.deepEqual(admin.calls.alerts.map((alert) => alert.p_code), ['PAYAPP_PAY_TYPE_MISMATCH', 'PAYAPP_PAID_AMOUNT_CONFLICT'], result)
    for (const alert of admin.calls.alerts) assert.ok(alert.p_message.endsWith(SUFFIX), result)
  }
  assert.equal(memberSent.length, 0)
  assert.equal(passNotices.length, 0)

  const pending = createFakeAdmin({
    apply_market_pass_feedback: () => ok({ result: 'recorded_pending', payment_order_id: ORDER_UUID, fulfillment_error_state: '23514' }),
  })
  await handlePayAppFeedback(body(), pending)
  assert.equal(pending.events.get('payapp:5000:4').last_error_code, '23514')

  const unknown = createFakeAdmin({ apply_market_pass_feedback: () => ok({ result: 'something_new' }) })
  assert.equal((await handlePayAppFeedback(body(), unknown)).body, 'FAIL')
  assert.equal(unknown.calls.alerts[0].p_code, 'PAYAPP_FEEDBACK_RESULT_UNKNOWN')
})

test('약속 ③: cancel_marker_recorded + reference_mismatch:true 여도 결과의 payment_order_id 로 취소 처리를 부른다', async () => {
  reset()
  const admin = createFakeAdmin({
    apply_payapp_feedback: () => ok({ result: 'order_not_found' }),
    apply_market_pass_feedback: () => ok({
      result: 'cancel_marker_recorded', marker: 'cancel', already_recorded: false, reference_mismatch: true,
      reference_order_uuid: OTHER_UUID, payment_order_id: ORDER_UUID, order_id: 'PAYAPP_PASS_A',
    }),
    process_market_pass_cancellation: () => ok({ ok: true, result: 'external_cancel_quarantined', marker: 'cancel', payment_order_id: ORDER_UUID }),
  })
  assert.deepEqual(await handlePayAppFeedback(body({ pay_state: '9' }), admin), { body: 'SUCCESS', status: 200 })
  assert.deepEqual(admin.calls.rpc.at(-1), { name: 'process_market_pass_cancellation', args: { p_order_uuid: ORDER_UUID } })
  assert.equal(admin.events.get('payapp:5000:9').processing_status, 'completed')
})

test('취소 결과는 모두 완료로 닫고, 경보는 DB 가 남기므로 처리기는 충전 취소 경보를 만들지 않는다', async () => {
  reset()
  for (const result of marketPassWebhook.MARKET_PASS_CANCELLATION_RESULTS) {
    const admin = createFakeAdmin({
      apply_market_pass_feedback: () => ok({ result: 'cancel_marker_recorded', marker: 'cancel', payment_order_id: ORDER_UUID }),
      process_market_pass_cancellation: () => ok({ ok: true, result, marker: 'cancel', payment_order_id: ORDER_UUID }),
    })
    assert.deepEqual(await handlePayAppFeedback(body({ pay_state: '9' }), admin), { body: 'SUCCESS', status: 200 }, result)
    assert.equal(admin.events.get('payapp:5000:9').processing_status, 'completed', result)
    assert.equal(admin.calls.alerts.length, 0, result)
  }
  assert.equal(memberSent.length, 0)
})

test('refund_finalized + transitioned:true 면 환불 완료 알림 1회, transitioned:false 면 0회', async () => {
  reset()
  const finalized = (transitioned) => createFakeAdmin({
    apply_market_pass_feedback: () => ok({ result: 'cancel_marker_recorded', marker: 'cancel', payment_order_id: ORDER_UUID }),
    process_market_pass_cancellation: () => ok({
      ok: true, result: 'refund_finalized', marker: 'cancel', payment_order_id: ORDER_UUID, user_id: USER_UUID,
      transitioned, subject_label: '국어', amount: 300000,
    }),
  })
  await handlePayAppFeedback(body({ pay_state: '9' }), finalized(false))
  assert.equal(passNotices.length, 0)
  await handlePayAppFeedback(body({ pay_state: '9' }), finalized(true))
  assert.deepEqual(passNotices, [{ userId: USER_UUID, subjectLabel: '국어', amount: 300000 }])
  assert.equal(memberSent.length, 0)

  // 알림 실패는 응답을 바꾸지 않고 흔적 경보 1건(회원 id 없음)
  passNoticeResult = { sent: false, reason: 'insert_failed' }
  const failed = finalized(true)
  assert.deepEqual(await handlePayAppFeedback(body({ pay_state: '9' }), failed), { body: 'SUCCESS', status: 200 })
  const [trace] = failed.calls.alerts
  assert.equal(trace.p_code, 'MEMBER_NOTIFICATION_FAILED')
  assert.match(trace.p_details.dedupe_key, /^member_notification_failed:marketPassRefundCompleted:\d{4}-\d{2}-\d{2}$/)
  assert.equal(trace.p_details.related_payment_order_id, ORDER_UUID)
  assert.equal(JSON.stringify(trace).includes(USER_UUID), false)
  assert.equal('payment_order_id' in trace.p_details, false)
})

test('처리한 표식이 이번 통보 표식과 다르면 한 번 더 부르고, 처리 RPC 가 실패하면 503·PROCESS 기록', async () => {
  reset()
  const twice = createFakeAdmin({
    apply_market_pass_feedback: () => ok({ result: 'cancel_marker_recorded', marker: 'partial_cancel', payment_order_id: ORDER_UUID }),
    process_market_pass_cancellation: (_args, count) => ok(count === 1
      ? { ok: true, result: 'external_cancel_quarantined', marker: 'cancel' }
      : { ok: true, result: 'partial_cancel_after_cancel', marker: 'partial_cancel' }),
  })
  await handlePayAppFeedback(body({ pay_state: '70', mul_no: '5005', orig_mul_no: '5000', price: '1000', orig_price: '300000' }), twice)
  assert.equal(rpcNames(twice).filter((name) => name === 'process_market_pass_cancellation').length, 2)

  const once = createFakeAdmin({
    apply_market_pass_feedback: () => ok({ result: 'cancel_marker_recorded', marker: 'cancel', payment_order_id: ORDER_UUID }),
    process_market_pass_cancellation: () => ok({ ok: true, result: 'nothing_to_process', marker: null }),
  })
  await handlePayAppFeedback(body({ pay_state: '9' }), once)
  assert.equal(rpcNames(once).filter((name) => name === 'process_market_pass_cancellation').length, 1)

  const failing = createFakeAdmin({
    apply_market_pass_feedback: () => ok({ result: 'cancel_marker_recorded', marker: 'cancel', payment_order_id: ORDER_UUID }),
    process_market_pass_cancellation: () => fail('40001'),
  })
  assert.deepEqual(await handlePayAppFeedback(body({ pay_state: '9' }), failing), { body: 'FAIL', status: 503 })
  assert.equal(failing.events.get('payapp:5000:9').last_error_code, 'PROCESS:40001')

  const unknown = createFakeAdmin({
    apply_market_pass_feedback: () => ok({ result: 'cancel_marker_recorded', marker: 'cancel', payment_order_id: ORDER_UUID }),
    process_market_pass_cancellation: () => ok({ ok: true, result: 'deferred_refund_processing', marker: 'cancel' }),
  })
  assert.deepEqual(await handlePayAppFeedback(body({ pay_state: '9' }), unknown), { body: 'FAIL', status: 503 })
  assert.equal(unknown.calls.alerts[0].p_code, 'PAYAPP_FEEDBACK_RESULT_UNKNOWN')
})

test('부분취소 금액 불일치·반복 부분취소 경보는 충전 표식 경보 그대로(문구 끝 고정)', async () => {
  reset()
  const admin = createFakeAdmin({
    apply_market_pass_feedback: () => ok({
      result: 'cancel_marker_recorded', marker: 'partial_cancel', already_recorded: true, partial_cancel_amount_mismatch: true, payment_order_id: ORDER_UUID,
    }),
    process_market_pass_cancellation: () => ok({ ok: true, result: 'nothing_to_process', marker: null }),
  })
  await handlePayAppFeedback(body({ pay_state: '70', mul_no: '5006', orig_mul_no: '5000', price: '1000', orig_price: '300000' }), admin)
  assert.deepEqual(admin.calls.alerts.map((alert) => alert.p_code), ['PAYAPP_PARTIAL_CANCEL_AMOUNT_CONFLICT'])
  assert.ok(admin.calls.alerts[0].p_message.endsWith(SUFFIX))
})
