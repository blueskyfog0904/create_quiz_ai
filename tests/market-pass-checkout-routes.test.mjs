import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { createFakeAdmin, load, NextResponse } from './helpers/market-images-harness.mjs'

// 32번 묶음(연간 회원권) 코드 2차 P1 — 계획 6-1~6-3·10-2·10-3, 계약 시험 ⑪(가격 출처·오류 코드 ⊂ checkout.errors)·⑫(충전 기본값 불변)·⑮(주문번호 형식·복귀).
const require = createRequire(import.meta.url)
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')

const ORDERS_ROUTE = 'src/app/api/market/passes/orders/route.ts'
const STATUS_ROUTE = 'src/app/api/market/passes/orders/status/route.ts'
const RETURN_ROUTE = 'src/app/api/market/passes/payapp/return/route.ts'
const M2 = read('supabase/migrations/20270102101000_market_pass_core.sql')

const MEMBER = '11111111-1111-4111-8111-111111111111'
const PRODUCT = '22222222-2222-4222-8222-222222222222'
const ATTEMPT = '33333333-3333-4333-8333-333333333333'
const ORDER_UUID = '44444444-4444-4444-8444-444444444444'
const ACK = '55555555-5555-4555-8555-555555555555'
const NOTICE_SHA = 'b'.repeat(64)
const TERMS_SHA = 'c'.repeat(64)
const ORDER_NO = 'PAYAPP_PASS_ABC123_0123456789ABCDEF0123456789ABCDEF'

const marketPass = load('src/lib/market-pass.ts')
const orderStatus = load('src/lib/payapp-order-status.ts')

// 주문 행의 금액·상품명은 일부러 요청 금액과 다르게 둔다 — 페이앱 요청이 어느 값을 쓰는지 가르려고.
const ORDER_ROW = {
  id: ORDER_UUID,
  order_id: ORDER_NO,
  status: 'preparing',
  expected_amount: 290000,
  vat_amount: 26364,
  product_name_snapshot: '스냅숏 상품명',
  pay_url: null,
  expires_at: new Date(Date.now() + 30 * 60_000).toISOString(),
}

class PayAppError extends Error {
  constructor({ code, providerErrorCode = null }) {
    super(code)
    this.code = code
    this.providerErrorCode = providerErrorCode
  }
}

function functionBody(name) {
  const start = M2.indexOf(`CREATE OR REPLACE FUNCTION public.${name}(`)
  assert.ok(start > 0, name)
  const end = M2.indexOf(`$fn_${name}$;`, start)
  return M2.slice(start, end)
}
const okFalseCodes = (body) => [...new Set([...body.matchAll(/'code', '([A-Z_]+)'/g)].map((match) => match[1]))]

function loadOrdersRoute({
  user = { id: MEMBER, email: 'm@example.com' },
  consentBlock = null,
  payappReady = true,
  rpc = {},
  orderRows = [ORDER_ROW],
  requestPayApp,
  method = { code: 'card', provider_open_pay_type: 'card', is_enabled: true },
} = {}) {
  const events = []
  const rows = [...orderRows]
  const rpcResults = {
    record_market_pass_checkout_ack: () => ({ data: { ok: true, ack_id: ACK, replay: false }, error: null }),
    prepare_market_pass_order: () => ({ data: { ok: true, order_uuid: ORDER_UUID, order_id: ORDER_NO, status: 'preparing', reused: false }, error: null }),
    begin_market_pass_payapp_request: () => ({ data: { claimed: true, status: 'ready_unknown' }, error: null }),
    store_market_pass_payapp_request: () => ({ data: { ok: true, status: 'ready' }, error: null }),
    fail_market_pass_payapp_request: () => ({ data: { ok: true, changed: true }, error: null }),
    build_market_pass_checkout_notice: () => ({ data: { ok: true, text: '새 고지', sha256: 'd'.repeat(64), productId: PRODUCT, workspaceSubject: 'korean', price: 310000, durationDays: 365, refundDays: 7, dailyLimit: 30 }, error: null }),
    ...rpc,
  }
  const { client } = createFakeAdmin(({ table, ops }) => {
    events.push(['from', table, ops])
    if (table === 'payment_methods') return { data: method, error: null }
    if (table === 'policy_document_snapshots') return { data: { content_sha256: TERMS_SHA }, error: null }
    if (table === 'market_pass_orders') return { data: rows.length > 1 ? rows.shift() : rows[0], error: null }
    return { data: null, error: { code: 'UNEXPECTED_TABLE' } }
  }, {
    rpc: (name, args) => {
      events.push(['rpc', name, args])
      const result = rpcResults[name]
      assert.ok(result, `모르는 RPC ${name}`)
      return result(args)
    },
  })
  const payappServer = {
    PayAppError,
    assertPayAppReady: () => {
      if (!payappReady) throw new PayAppError({ code: 'PAYAPP_DISABLED' })
      return { userId: 'merchant-1', callbackOrigin: 'https://example.test' }
    },
    requestPayAppPayment: async (input) => {
      events.push(['payapp', input])
      if (requestPayApp) return requestPayApp(input)
      return { mulNo: '123456', payUrl: 'https://payapp.test/pay/1' }
    },
  }
  const marketPassServer = {
    marketPassDb: () => client,
    readMarketPassPolicy: async () => ({ value: { maxPriceWon: 300000, allowedPaymentMethods: ['card'] }, version: 1 }),
  }
  const checkoutServer = load('src/lib/market-pass-checkout-server.ts', {
    '@/lib/market-pass': marketPass,
    '@/lib/payapp-server': payappServer,
  })
  const route = load(ORDERS_ROUTE, {
    'next/server': { NextResponse },
    zod: require('zod'),
    '@/lib/payapp-order-status': orderStatus,
    '@/lib/payapp-server': payappServer,
    '@/lib/supabase/server': { createClient: async () => ({ auth: { getUser: async () => ({ data: { user } }) } }) },
    '@/lib/consent-guard-server': {
      checkMemberConsentForApi: async () => {
        events.push(['consent'])
        return consentBlock
      },
      consentBlockResponse: (block) => NextResponse.json({ error: block.message, code: block.code }, { status: block.status }),
    },
    '@/lib/market-pass': marketPass,
    '@/lib/market-pass-server': marketPassServer,
    '@/lib/market-pass-checkout-server': checkoutServer,
  })
  const post = async (body) => {
    const response = await route.POST(new Request('http://localhost/api/market/passes/orders', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: typeof body === 'string' ? body : JSON.stringify(body),
    }))
    return { status: response.status, body: await response.json() }
  }
  return { post, events }
}

const validBody = (overrides = {}) => ({
  productId: PRODUCT,
  checkoutAttemptId: ATTEMPT,
  paymentMethodCode: 'card',
  phone: '010-1234-5678',
  noticeSha256: NOTICE_SHA,
  expectedAmount: 300000,
  ...overrides,
})
const rpcNames = (events) => events.filter(([kind]) => kind === 'rpc').map(([, name]) => name)
const payappCalls = (events) => events.filter(([kind]) => kind === 'payapp')

test('⑪ 페이앱 요청의 가격·부가세·상품명은 prepare 가 만든 주문 행 값이고, 상한·복귀 경로는 회원권 값이다', async () => {
  const { post, events } = loadOrdersRoute()
  const result = await post(validBody())
  assert.equal(result.status, 200)
  assert.deepEqual(result.body, { ok: true, status: 'ready', orderId: ORDER_NO, amount: 290000, payUrl: 'https://payapp.test/pay/1' })
  const [[, input]] = payappCalls(events)
  assert.equal(input.price, 290000, '요청 본문 금액(300000)이 아니라 주문 행 expected_amount')
  assert.equal(input.vatAmount, 26364)
  assert.equal(input.goodName, '스냅숏 상품명')
  assert.equal(input.orderId, ORDER_NO)
  assert.equal(input.recvPhone, '01012345678')
  assert.equal(input.openPayType, 'card')
  assert.equal(input.maxPrice, 300000, '설정 maxPriceWon')
  assert.equal(input.returnPath, '/api/market/passes/payapp/return')
  assert.ok(!events.some(([kind, table]) => kind === 'from' && table === 'market_pass_products'), '상품 행 가격을 다시 읽지 않는다')

  const source = read(ORDERS_ROUTE)
  assert.match(source, /price: preparedOrder\.expected_amount,\s*vatAmount: preparedOrder\.vat_amount,/)
  assert.match(source, /goodName: preparedOrder\.product_name_snapshot,/)
  assert.doesNotMatch(source, /market_pass_products|is_admin/)
})

test('순서: 동의 가드 → 고지 동의 → prepare → 주문 행 → begin → 페이앱 → store (충전 route 와 같은 갈래)', async () => {
  const { post, events } = loadOrdersRoute()
  await post(validBody())
  const order = events.map(([kind, name]) => (kind === 'from' ? `from:${name}` : kind === 'rpc' ? name : kind))
  const at = (step) => {
    const index = order.indexOf(step)
    assert.ok(index >= 0, step)
    return index
  }
  assert.equal(order[0], 'consent', '첫 DB·외부 호출보다 먼저 동의·정지 확인')
  assert.ok(at('record_market_pass_checkout_ack') < at('prepare_market_pass_order'))
  assert.ok(at('prepare_market_pass_order') < at('from:market_pass_orders'))
  assert.ok(at('from:market_pass_orders') < at('begin_market_pass_payapp_request'))
  assert.ok(at('begin_market_pass_payapp_request') < at('payapp'))
  assert.ok(at('payapp') < at('store_market_pass_payapp_request'))

  const ack = events.find(([kind, name]) => kind === 'rpc' && name === 'record_market_pass_checkout_ack')[2]
  assert.deepEqual(ack, { p_user_id: MEMBER, p_product_id: PRODUCT, p_checkout_attempt_id: ATTEMPT, p_notice_sha256: NOTICE_SHA, p_terms_sha256: TERMS_SHA })
  const prepare = events.find(([kind, name]) => kind === 'rpc' && name === 'prepare_market_pass_order')[2]
  assert.equal(prepare.p_user_id, MEMBER, '회원 id 는 세션 값')
  assert.equal(prepare.p_ack_id, ACK)
  assert.equal(prepare.p_expected_amount, 300000)
  assert.equal(prepare.p_merchant_id, 'merchant-1')
  assert.equal(prepare.p_ttl_minutes, 30)
  assert.match(prepare.p_order_id, /^PAYAPP_PASS_[0-9A-Z_]{1,70}$/)
  assert.match(prepare.p_request_fingerprint, /^[0-9a-f]{64}$/)
  // M2 prepare 의 인자 이름과 같다
  const signature = M2.match(/FUNCTION public\.prepare_market_pass_order\(([^)]*)\)/)[1]
  assert.deepEqual(Object.keys(prepare).sort(), [...signature.matchAll(/(p_\w+)/g)].map((match) => match[1]).sort())
})

test('로그인·동의·입력·결제 준비에서 막히면 DB·페이앱을 부르지 않는다', async () => {
  const anonymous = loadOrdersRoute({ user: null })
  assert.equal((await anonymous.post(validBody())).status, 401)
  assert.deepEqual(rpcNames(anonymous.events), [])

  const blocked = loadOrdersRoute({ consentBlock: { status: 403, code: 'CONSENT_REQUIRED', message: 'm' } })
  const consent = await blocked.post(validBody())
  assert.equal(consent.status, 403)
  assert.equal(consent.body.code, 'CONSENT_REQUIRED')
  assert.deepEqual(rpcNames(blocked.events), [])

  for (const body of [validBody({ extra: 1 }), validBody({ productId: 'x' }), validBody({ noticeSha256: 'A'.repeat(64) }), validBody({ expectedAmount: 1.5 }), 'not json']) {
    const route = loadOrdersRoute()
    const result = await route.post(body)
    assert.equal(result.status, 400, JSON.stringify(body))
    assert.equal(result.body.code, undefined)
    assert.deepEqual(rpcNames(route.events), [])
  }

  const phone = loadOrdersRoute()
  const badPhone = await phone.post(validBody({ phone: '02-123-4567' }))
  assert.deepEqual([badPhone.status, badPhone.body.code], [400, 'PHONE_INVALID'])
  assert.deepEqual(rpcNames(phone.events), [])

  const notReady = loadOrdersRoute({ payappReady: false })
  const closed = await notReady.post(validBody())
  assert.deepEqual([closed.status, closed.body.code], [503, 'PAYMENTS_NOT_READY'])
  assert.deepEqual(rpcNames(notReady.events), [])
})

test('고지가 바뀌면 409 + 새 고지, 가격·동의 조건이 바뀌면 409 + 지금 고지 — 주문을 만들지 않거나 페이앱을 부르지 않는다', async () => {
  const changed = loadOrdersRoute({
    rpc: {
      record_market_pass_checkout_ack: () => ({ data: { ok: false, code: 'PASS_NOTICE_CHANGED', notice: { ok: true, text: '바뀐 고지', sha256: 'e'.repeat(64), productId: PRODUCT, workspaceSubject: 'korean', price: 300000, durationDays: 365, refundDays: 7, dailyLimit: 30 } }, error: null }),
    },
  })
  const notice = await changed.post(validBody())
  assert.equal(notice.status, 409)
  assert.deepEqual(notice.body, { ok: false, code: 'PASS_NOTICE_CHANGED', notice: { text: '바뀐 고지', sha256: 'e'.repeat(64), price: 300000 } })
  assert.deepEqual(rpcNames(changed.events), ['record_market_pass_checkout_ack'])

  for (const code of ['PASS_PRICE_CHANGED', 'PASS_ACK_MISMATCH']) {
    const route = loadOrdersRoute({ rpc: { prepare_market_pass_order: () => ({ data: { ok: false, code }, error: null }) } })
    const result = await route.post(validBody())
    assert.equal(result.status, 409)
    assert.equal(result.body.code, code)
    assert.equal(result.body.notice.price, 310000)
    assert.equal(payappCalls(route.events).length, 0)
  }
})

test('state=0 확정 거절·페이앱 호출 전 오류만 fail_… 로 닫고, 선점 뒤 다른 실패·저장 실패는 주문을 남겨 대사에 맡긴다(돈 두 번 방지)', async () => {
  const rejected = loadOrdersRoute({ requestPayApp: () => { throw new PayAppError({ code: 'PAYAPP_REQUEST_REJECTED', providerErrorCode: '70010' }) } })
  const reject = await rejected.post(validBody())
  assert.deepEqual([reject.status, reject.body], [502, { ok: false, code: 'PAYAPP_REQUEST_FAILED' }])
  const fail = rejected.events.filter(([kind, name]) => kind === 'rpc' && name === 'fail_market_pass_payapp_request')
  assert.equal(fail.length, 1)
  assert.deepEqual(fail[0][2], { p_order_uuid: ORDER_UUID, p_code: 'PAYAPP_70010' })

  const lowercase = loadOrdersRoute({ requestPayApp: () => { throw new PayAppError({ code: 'PAYAPP_REQUEST_REJECTED', providerErrorCode: 'bad-code' }) } })
  await lowercase.post(validBody())
  assert.equal(lowercase.events.find(([kind, name]) => kind === 'rpc' && name === 'fail_market_pass_payapp_request')[2].p_code, 'PAYAPP_REQUEST_REJECTED', 'DB 형식에 맞지 않는 코드는 쓰지 않는다')

  // 페이앱 호출 전에 난 오류(입력·설정)는 요청이 가지 않았으므로 오류 코드 그대로 닫는다
  for (const code of ['PAYAPP_INPUT_INVALID', 'PAYAPP_DISABLED', 'PAYAPP_CONFIGURATION_INVALID']) {
    const notSent = loadOrdersRoute({ requestPayApp: () => { throw new PayAppError({ code }) } })
    const result = await notSent.post(validBody())
    assert.deepEqual([result.status, result.body], [502, { ok: false, code: 'PAYAPP_REQUEST_FAILED' }], code)
    const closed = notSent.events.filter(([kind, name]) => kind === 'rpc' && name === 'fail_market_pass_payapp_request')
    assert.deepEqual(closed.map(([, , args]) => args), [{ p_order_uuid: ORDER_UUID, p_code: code }], code)
    assert.match(code, /^[A-Z][A-Z0-9_]{0,79}$/, 'M2 fail 함수 p_code 형식')
  }

  // 보냈는지 알 수 없는 오류는 닫지 않는다(HTTP·시간 초과·네트워크·응답 이상 — 모두 callPayApp 안에서 난다)
  for (const requestPayApp of [
    () => { throw new PayAppError({ code: 'PAYAPP_RESPONSE_INVALID' }) },
    () => { throw new PayAppError({ code: 'PAYAPP_HTTP_ERROR' }) },
    () => { throw new PayAppError({ code: 'PAYAPP_REQUEST_TIMEOUT' }) },
    () => { throw new PayAppError({ code: 'PAYAPP_NETWORK_ERROR' }) },
    () => { throw new Error('network') },
  ]) {
    const unknown = loadOrdersRoute({ requestPayApp })
    const result = await unknown.post(validBody())
    assert.deepEqual([result.status, result.body.code], [409, 'PAYAPP_REQUEST_FAILED'])
    assert.ok(!rpcNames(unknown.events).includes('fail_market_pass_payapp_request'))
    assert.ok(!rpcNames(unknown.events).includes('store_market_pass_payapp_request'))
  }

  for (const store of [() => ({ data: null, error: { code: 'XX000' } }), () => ({ data: { ok: false, code: 'PASS_MUL_NO_MISMATCH' }, error: null })]) {
    const unstored = loadOrdersRoute({ rpc: { store_market_pass_payapp_request: store } })
    const result = await unstored.post(validBody())
    assert.deepEqual([result.status, result.body.code], [409, 'PAYAPP_REQUEST_FAILED'])
    assert.equal(result.body.payUrl, undefined, '저장하지 못한 결제창 주소는 돌려주지 않는다')
    assert.ok(!rpcNames(unstored.events).includes('fail_market_pass_payapp_request'))
  }

  const source = read(ORDERS_ROUTE)
  assert.equal((source.match(/'fail_market_pass_payapp_request'/g) ?? []).length, 1)
  const catchBlock = source.slice(source.indexOf('} catch (error) {'))
  assert.match(catchBlock, /requestClaimed && preparedOrder && error instanceof PayAppError &&\s*\(error\.code === 'PAYAPP_REQUEST_REJECTED' \|\| PAYAPP_NOT_SENT_CODES\.has\(error\.code\)\)/)

  // 닫는 코드 목록 = 페이앱 요청 함수가 callPayApp 전에 던지는 오류뿐(입력 검사·결제 준비 확인)
  const notSentList = source.match(/const PAYAPP_NOT_SENT_CODES = new Set\(\[([^\]]*)\]\)/)[1]
  assert.deepEqual([...notSentList.matchAll(/'([A-Z_]+)'/g)].map((match) => match[1]).sort(), ['PAYAPP_CONFIGURATION_INVALID', 'PAYAPP_DISABLED', 'PAYAPP_INPUT_INVALID'])
  const payappServer = read('src/lib/payapp-server.ts')
  const requestFn = payappServer.slice(payappServer.indexOf('export async function requestPayAppPayment('), payappServer.indexOf('export async function cancelPayAppPayment('))
  const beforeCall = requestFn.slice(0, requestFn.indexOf("await callPayApp('request'"))
  assert.match(beforeCall, /assertPayAppReady\(\)/)
  assert.match(beforeCall, /throw invalidInputError\('request'\)/)
  const callPayApp = payappServer.slice(payappServer.indexOf('async function callPayApp('), payappServer.indexOf('export async function requestPayAppPayment('))
  for (const code of ['PAYAPP_CONFIGURATION_INVALID', 'PAYAPP_DISABLED', 'PAYAPP_INPUT_INVALID']) assert.ok(!callPayApp.includes(code), `${code} 는 페이앱 호출 안에서 나지 않는다`)
})

test('선점하지 못하거나 같은 시도의 기존 주문이면 payrequest 를 다시 보내지 않는다', async () => {
  const lost = loadOrdersRoute({
    rpc: { begin_market_pass_payapp_request: () => ({ data: { claimed: false, status: 'ready' }, error: null }) },
    orderRows: [ORDER_ROW, { ...ORDER_ROW, status: 'ready', pay_url: 'https://payapp.test/pay/stored' }],
  })
  const reuse = await lost.post(validBody())
  assert.deepEqual(reuse.body, { ok: true, status: 'ready', orderId: ORDER_NO, amount: 290000, payUrl: 'https://payapp.test/pay/stored' })
  assert.equal(payappCalls(lost.events).length, 0)

  for (const code of ['PASS_SALES_CLOSED', 'MEMBER_WITHDRAWN']) {
    const closed = loadOrdersRoute({ rpc: { begin_market_pass_payapp_request: () => ({ data: { claimed: false, status: 'failed', code }, error: null }) } })
    const result = await closed.post(validBody())
    assert.equal(result.body.code, code)
    assert.equal(payappCalls(closed.events).length, 0)
  }

  const cases = [
    [{ status: 'ready', pay_url: 'https://payapp.test/pay/again' }, (body) => assert.equal(body.payUrl, 'https://payapp.test/pay/again')],
    [{ status: 'ready', pay_url: 'https://payapp.test/pay/late', expires_at: new Date(Date.now() + 60_000).toISOString() }, (body) => assert.equal(body.code, 'PAYAPP_REQUEST_FAILED')],
    [{ status: 'completed' }, (body) => assert.deepEqual(body, { ok: true, status: 'result', orderId: ORDER_NO, resultUrl: `/passes/result?orderId=${ORDER_NO}` })],
    [{ status: 'manual_review' }, (body) => assert.equal(body.status, 'result')],
    [{ status: 'ready_unknown' }, (body) => assert.equal(body.code, 'PAYAPP_REQUEST_FAILED')],
    [{ status: 'expired' }, (body) => assert.equal(body.code, 'PAYAPP_REQUEST_FAILED')],
  ]
  for (const [row, check] of cases) {
    const existing = loadOrdersRoute({
      rpc: { prepare_market_pass_order: () => ({ data: { ok: true, order_uuid: ORDER_UUID, order_id: ORDER_NO, status: row.status, reused: true }, error: null }) },
      orderRows: [{ ...ORDER_ROW, ...row }],
    })
    const result = await existing.post(validBody())
    check(result.body)
    assert.ok(!rpcNames(existing.events).includes('begin_market_pass_payapp_request'), row.status)
    assert.equal(payappCalls(existing.events).length, 0, row.status)
  }
})

test('⑪ route 가 돌려주는 오류 코드 ⊂ checkout.errors.* ∪ {PASS_NOTICE_CHANGED}, DB 가 {ok:false} 로 주는 코드도 그 집합 안', () => {
  const allowed = new Set([...marketPass.MARKET_PASS_CHECKOUT_ERROR_CODES, marketPass.MARKET_PASS_NOTICE_CHANGED_CODE])
  const source = read(ORDERS_ROUTE)
  const literal = [...source.matchAll(/(?:errorResponse\(|code: )'([A-Z_]+)'/g)].map((match) => match[1])
  assert.ok(literal.length > 5)
  for (const code of literal) assert.ok(allowed.has(code), code)
  // DB 코드는 목록 확인(isMarketPassCheckoutErrorCode)을 지나야만 응답에 실린다
  assert.match(source, /return isMarketPassCheckoutErrorCode\(code\) \? errorResponse\(code, extra\) : failureResponse\(500\)/)

  const checkoutServer = read('src/lib/market-pass-checkout-server.ts')
  const statusKeys = [...checkoutServer.match(/MARKET_PASS_CHECKOUT_ERROR_STATUS[^{]*\{([\s\S]*?)\n\}/)[1].matchAll(/^\s+([A-Z_]+):/gm)].map((match) => match[1])
  assert.deepEqual(statusKeys.sort(), [...allowed].sort(), '상태 표 = 코드 집합')

  for (const name of ['prepare_market_pass_order', 'record_market_pass_checkout_ack', 'build_market_pass_checkout_notice', 'begin_market_pass_payapp_request']) {
    for (const code of okFalseCodes(functionBody(name))) assert.ok(allowed.has(code), `${name}: ${code}`)
  }
  // prepare 의 {ok:false} 코드 전부가 문구 키에 있다(6판 못 박음)
  assert.deepEqual(okFalseCodes(functionBody('prepare_market_pass_order')).filter((code) => !allowed.has(code)), [])
})

test('⑫ 충전 결제 요청은 상한·복귀 경로 인자를 넘기지 않아 기본값(충전 상한·충전 복귀) 그대로다', () => {
  const chargeRoute = read('src/app/api/payments/payapp/orders/route.ts')
  const call = chargeRoute.slice(chargeRoute.indexOf('await requestPayAppPayment({'), chargeRoute.indexOf('})', chargeRoute.indexOf('await requestPayAppPayment({')))
  assert.doesNotMatch(call, /maxPrice|returnPath/)
  const payappServer = read('src/lib/payapp-server.ts')
  assert.match(payappServer, /const maxPrice = input\.maxPrice \?\? MAX_POINT_CHARGE_AMOUNT/)
  assert.match(payappServer, /new URL\(input\.returnPath \?\? '\/api\/payments\/payapp\/return', config\.callbackOrigin\)/)
  assert.match(payappServer, /feedbackurl: `\$\{config\.callbackOrigin\}\/api\/payments\/webhooks\/payapp`/, '통보 주소는 하나(회원권도 같음 — 6-2)')
  assert.match(read('src/app/api/payments/payapp/return/route.ts'), /new URL\('\/checkout\/payapp\/result', request\.url\)/)
})

test('⑮ 주문번호 PAYAPP_PASS_ 형식 = DB CHECK, 기존 복귀 정규식에도 맞고, 회원권 route 정규식은 DB CHECK 와 같다', () => {
  const dbCheck = M2.match(/order_id text NOT NULL UNIQUE CHECK \(order_id ~ '([^']+)'\)/)[1]
  assert.equal(dbCheck, '^PAYAPP_PASS_[0-9A-Z_]{1,70}$')
  for (let i = 0; i < 20; i += 1) {
    const id = marketPass.buildMarketPassOrderId()
    assert.match(id, new RegExp(dbCheck))
    assert.match(id, /^PAYAPP_[0-9A-Z_]{1,80}$/)
  }
  for (const path of [STATUS_ROUTE, RETURN_ROUTE, 'src/app/(solvook)/passes/result/page.tsx']) {
    assert.ok(read(path).includes(`const ORDER_ID_PATTERN = /${dbCheck}/`), path)
  }
})

test('⑮ 복귀 route: GET·POST 모두 값을 믿지 않고 /passes/result 로만 303, 회원권 주문번호만 싣는다', async () => {
  class RedirectResponse extends NextResponse {
    static redirect(url, status) {
      return new Response(null, { status, headers: { location: String(url) } })
    }
  }
  const route = load(RETURN_ROUTE, { 'next/server': { NextResponse: RedirectResponse } })
  for (const method of ['GET', 'POST']) {
    const ok = await route[method](new Request(`https://example.test/api/market/passes/payapp/return?orderId=${ORDER_NO}&state=1`, { method }))
    assert.equal(ok.status, 303)
    assert.equal(ok.headers.get('location'), `https://example.test/passes/result?orderId=${ORDER_NO}`)
    for (const bad of ['PAYAPP_ABC_DEF', 'PAYAPP_PASS_abc', `${ORDER_NO}%0A`, 'https://evil.test']) {
      const response = await route[method](new Request(`https://example.test/api/market/passes/payapp/return?orderId=${bad}`, { method }))
      assert.equal(response.headers.get('location'), 'https://example.test/passes/result', bad)
    }
  }
})

test('주문 상태 route: 본인 주문만(세션 회원 id), 공개 상태 5개, 완료면 기간 끝 — 쓰기 없음', async () => {
  const loadStatus = ({ user = { id: MEMBER }, order = { order_id: ORDER_NO, status: 'completed', workspace_subject: 'korean', product_id: PRODUCT, grant_id: 'g1' } } = {}) => {
    const { client, calls } = createFakeAdmin(({ table }) => {
      if (table === 'market_pass_orders') return { data: order, error: null }
      if (table === 'market_pass_products') return { data: { subject_label: '국어' }, error: null }
      if (table === 'market_pass_grants') return { data: { ends_at: '2027-12-08T06:00:00.000Z' }, error: null }
      return { data: null, error: { code: 'X' } }
    })
    const route = load(STATUS_ROUTE, {
      'next/server': { NextResponse },
      '@/lib/payapp-order-status': orderStatus,
      '@/lib/supabase/server': { createClient: async () => ({ auth: { getUser: async () => ({ data: { user } }) } }) },
      '@/lib/market-pass-server': { marketPassDb: () => client },
    })
    const get = async (orderId) => {
      const response = await route.GET(new Request(`http://localhost/api/market/passes/orders/status?orderId=${orderId}`))
      return { status: response.status, body: await response.json(), headers: response.headers }
    }
    return { get, calls }
  }

  const done = loadStatus()
  const completed = await done.get(ORDER_NO)
  assert.equal(completed.status, 200)
  assert.deepEqual(completed.body, { status: 'completed', orderId: ORDER_NO, workspaceSubject: 'korean', subjectLabel: '국어', endsAt: '2027-12-08T06:00:00.000Z' })
  const orderQuery = done.calls.find((call) => call.table === 'market_pass_orders')
  assert.ok(orderQuery.ops.some(([name, column, value]) => name === 'eq' && column === 'user_id' && value === MEMBER), '본인 주문만')
  assert.ok(done.calls.every((call) => call.type === 'query' && call.ops.every(([name]) => !['insert', 'update', 'upsert', 'delete'].includes(name))))

  for (const [status, expected] of [['fulfillment_pending', 'pending'], ['manual_review', 'pending'], ['ready', 'pending'], ['failed', 'failed'], ['expired', 'expired'], ['refunded', 'refunded']]) {
    const result = await loadStatus({ order: { order_id: ORDER_NO, status, workspace_subject: 'korean', product_id: PRODUCT, grant_id: null } }).get(ORDER_NO)
    assert.equal(result.body.status, expected, status)
    assert.equal(result.body.endsAt, null)
  }

  assert.equal((await loadStatus({ user: null }).get(ORDER_NO)).status, 401)
  const wrong = loadStatus()
  assert.equal((await wrong.get('PAYAPP_ABC')).status, 404)
  assert.equal(wrong.calls.length, 0)
  assert.equal((await loadStatus({ order: null }).get(ORDER_NO)).status, 404)
  assert.match(read(STATUS_ROUTE), /'Cache-Control': 'no-store'/)
})

test('회원 화면: 결제·결과 화면은 서버가 로그인을 확인해 next 인자로 보내고, 화면 코드에 회원 문구·is_admin 판정이 없다', () => {
  const checkoutPage = read('src/app/(solvook)/passes/checkout/page.tsx')
  const resultPage = read('src/app/(solvook)/passes/result/page.tsx')
  for (const page of [checkoutPage, resultPage]) {
    assert.match(page, /if \(!user\) \{\s*redirect\(buildAuthRedirectPath\(/)
  }
  assert.match(read('src/lib/auth-paths.ts'), /new URLSearchParams\(\{ next \}\)/)
  assert.match(checkoutPage, /if \(!subject\?\.purchasable\) \{\s*redirect\('\/passes'\)/, '살 수 없는 상품(판매 안 함·공개 전)은 회원권 화면으로')
  assert.match(read('src/app/(solvook)/passes/page.tsx'), /open: status\.canBuy/, '공개 전 관리자 판정은 상태의 canBuy')

  const screens = [
    'src/app/(solvook)/passes/page.tsx',
    'src/app/(solvook)/passes/_components/passes-view.tsx',
    'src/app/(solvook)/passes/checkout/page.tsx',
    'src/app/(solvook)/passes/checkout/_components/pass-checkout-client.tsx',
    'src/app/(solvook)/passes/result/page.tsx',
    'src/app/(solvook)/passes/result/_components/pass-result-client.tsx',
  ]
  const placeholders = new Set(load('src/lib/market-pass-content.ts', { '@/lib/market-pass': marketPass }).MARKET_PASS_CONTENT_PLACEHOLDERS)
  for (const path of screens) {
    const source = read(path)
      .replace(/\/\/[^\n]*/g, '')
      .replace(/console\.error\([^\n]*\n/g, '')
      .replace(/logReadFailure\('[^']*'/g, '')
      .replace(/'\{[가-힣]+\}'/g, (token) => (placeholders.has(token.slice(1, -1)) ? '' : token))
    assert.doesNotMatch(source, /is_admin/, path)
    // 주석·서버 로그·자리표시 키를 뺀 코드에 한글이 있으면 하드코딩 회원 문구다(글은 DB market_pass_content 만)
    assert.doesNotMatch(source, /[가-힣]/, path)
  }
})
