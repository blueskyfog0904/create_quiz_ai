import assert from 'node:assert/strict'
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { createRequire } from 'node:module'
import { join, relative } from 'node:path'
import test from 'node:test'
import ts from 'typescript'

// 32번 묶음(연간 회원권) 7-2 회원권 환불 처리기: 순서(판정·작업 잡기 → 페이앱 취소 → 성공 기록 → 확정/실패 기록)와
// 페이앱 취소 호출 횟수(replay·관리자 결제 확인·거절·확정만 다시 = 0회, 처음 처리·재처리 = 1회), 성공 기록 실패 때 fail 을 부르지 않음(R19),
// finalize·record·fail 을 부르는 앱 코드가 처리기뿐임(㉙)을 모의 객체로 확인한다.

const require = createRequire(import.meta.url)
const ROOT = new URL('../', import.meta.url).pathname

function loadModule(path, modules) {
  const code = ts.transpileModule(readFileSync(new URL(path, import.meta.url), 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
  }).outputText
  const loaded = { exports: {} }
  const stubRequire = (name) => {
    if (name === 'server-only') return {}
    if (name in modules) return modules[name]
    return require(name)
  }
  new Function('exports', 'require', code)(loaded.exports, stubRequire)
  return loaded.exports
}

class PayAppError extends Error {
  constructor(code, outcome = 'definite_failure') {
    super('페이앱 요청을 처리하지 못했습니다.')
    this.code = code
    this.outcome = outcome
    this.status = 502
    this.providerErrorCode = null
    this.providerMessage = null
  }
}

const REQUEST_ID = '11111111-1111-4111-8111-111111111111'

// handlers: rpc 이름 → (params) => { data, error }. 부른 순서는 calls.order 에 남는다.
function createProcessor(handlers, { cancel } = {}) {
  const calls = { order: [], rpc: [], cancel: [] }
  const processor = loadModule('../src/lib/market-pass-refund-processor.ts', {
    '@/lib/payapp-server': {
      PayAppError,
      cancelPayAppPayment: async (input) => {
        calls.cancel.push(input)
        calls.order.push('cancel')
        if (cancel) await cancel(input)
      },
    },
    '@/lib/market-pass-server': {
      marketPassDb: () => ({
        rpc: async (fn, params) => {
          calls.rpc.push({ fn, params })
          calls.order.push(fn)
          const handler = handlers[fn]
          if (!handler) throw new Error(`모르는 함수: ${fn}`)
          return handler(params)
        },
      }),
    },
  })
  return {
    calls,
    process: () => processor.processMarketPassRefund({ kind: 'process', requestId: REQUEST_ID, actorId: 'owner-1', note: null, requestMeta: { ip: null } }),
    retry: () => processor.processMarketPassRefund({ kind: 'retry', requestId: REQUEST_ID, actorId: 'owner-1' }),
  }
}

const ok = (data) => async () => ({ data, error: null })
const dbError = (message) => async () => ({ data: null, error: { message, code: 'P0001' } })
const started = ok({ ok: true, replay: false, request_id: REQUEST_ID, status: 'processing', mul_no: '2000', amount: 300000 })
const recorded = ok({ ok: true, recorded: true, status: 'processing' })
const finalized = ok({ ok: true, transitioned: true, already_completed: false, user_id: 'user-1', subject_label: '국어', amount: 300000 })
const failed = (status) => ok({ ok: true, changed: true, status })

test('처음 처리: 판정·작업 잡기 → 페이앱 전취소 1회 → 성공 기록 → 확정(processor) 순서, 실패 기록 없음', async () => {
  const processor = createProcessor({
    admin_refund_market_pass: started,
    record_market_pass_refund_provider_cancel: recorded,
    finalize_market_pass_refund: finalized,
  })
  const result = await processor.process()
  assert.deepEqual(processor.calls.order, ['admin_refund_market_pass', 'cancel', 'record_market_pass_refund_provider_cancel', 'finalize_market_pass_refund'])
  assert.deepEqual(processor.calls.cancel, [{ mulNo: '2000', memo: `회원권 환불 요청 ${REQUEST_ID}` }])
  const record = processor.calls.rpc.find((call) => call.fn === 'record_market_pass_refund_provider_cancel').params
  const finalize = processor.calls.rpc.find((call) => call.fn === 'finalize_market_pass_refund').params
  assert.equal(record.p_cancel_key, 'payapp-cancel:2000')
  assert.equal(finalize.p_cancel_key, 'payapp-cancel:2000')
  assert.equal(finalize.p_cancelled_at, record.p_cancelled_at)
  assert.equal(finalize.p_via, 'processor')
  assert.equal(result.outcome, 'completed')
  assert.equal(result.transitioned, true)
  assert.equal(result.userId, 'user-1')
  assert.equal(result.subjectLabel, '국어')
  assert.equal(result.amount, 300000)
})

test('replay:true(이미 requested 가 아님)이면 페이앱 취소·기록·확정·실패 기록 0회', async () => {
  const processor = createProcessor({ admin_refund_market_pass: ok({ ok: true, replay: true, request_id: REQUEST_ID, status: 'withdrawn' }) })
  const result = await processor.process()
  assert.deepEqual(result, { outcome: 'replay', status: 'withdrawn' })
  assert.equal(processor.calls.cancel.length, 0)
  assert.deepEqual(processor.calls.order, ['admin_refund_market_pass'])
})

test('관리자 결제 확인 주문(manual_required)·판정 거짓(ok:false)이면 페이앱 취소 0회', async () => {
  const manual = createProcessor({ admin_refund_market_pass: ok({ ok: true, replay: false, status: 'manual_required', amount: 300000 }) })
  assert.deepEqual(await manual.process(), { outcome: 'manual_required' })
  assert.equal(manual.calls.cancel.length, 0)

  const denied = createProcessor({ admin_refund_market_pass: ok({ ok: false, code: 'PASS_REFUND_DOWNLOADED', eligible: false, deadline: '2027-01-08T00:00:00Z', downloadCount: 2 }) })
  const result = await denied.process()
  assert.equal(result.outcome, 'rejected')
  assert.equal(result.code, 'PASS_REFUND_DOWNLOADED')
  assert.equal(result.downloadCount, 2)
  assert.equal(denied.calls.cancel.length, 0)
  assert.deepEqual(denied.calls.order, ['admin_refund_market_pass'])
})

test('판정·작업 잡기 DB 오류는 그대로 던지고 페이앱을 부르지 않는다', async () => {
  const processor = createProcessor({ admin_refund_market_pass: dbError('connection reset') })
  await assert.rejects(processor.process())
  assert.equal(processor.calls.cancel.length, 0)
})

test('페이앱 취소 성공 뒤 성공 기록(record) 호출이 실패하면 fail 을 부르지 않고 확정도 하지 않는다(R19)', async () => {
  const processor = createProcessor({
    admin_refund_market_pass: started,
    record_market_pass_refund_provider_cancel: dbError('canceling statement due to statement timeout'),
    finalize_market_pass_refund: finalized,
    fail_market_pass_refund: failed('manual_required'),
  })
  const result = await processor.process()
  assert.deepEqual(result, { outcome: 'record_failed' })
  assert.equal(processor.calls.cancel.length, 1)
  assert.ok(!processor.calls.order.includes('fail_market_pass_refund'))
  assert.ok(!processor.calls.order.includes('finalize_market_pass_refund'))
})

test('페이앱 확정 거절(state=0)은 재시도 불가로, 결과 불명·설정 오류는 재시도 가능으로 실패 기록한다', async () => {
  const rejected = createProcessor(
    { admin_refund_market_pass: started, fail_market_pass_refund: failed('manual_required') },
    { cancel: async () => { throw new PayAppError('PAYAPP_REQUEST_REJECTED') } },
  )
  const result = await rejected.process()
  assert.equal(result.outcome, 'cancel_failed')
  assert.equal(result.status, 'manual_required')
  const fail = rejected.calls.rpc.find((call) => call.fn === 'fail_market_pass_refund').params
  assert.deepEqual(fail, { p_request_id: REQUEST_ID, p_code: 'PAYAPP_REQUEST_REJECTED', p_retryable: false })
  assert.ok(!rejected.calls.order.includes('record_market_pass_refund_provider_cancel'))
  assert.ok(!rejected.calls.order.includes('finalize_market_pass_refund'))

  for (const code of ['PAYAPP_REQUEST_TIMEOUT', 'PAYAPP_CONFIGURATION_INVALID']) {
    const unknown = createProcessor(
      { admin_refund_market_pass: started, fail_market_pass_refund: failed('retryable_failed') },
      { cancel: async () => { throw new PayAppError(code, 'outcome_unknown') } },
    )
    await unknown.process()
    assert.equal(unknown.calls.rpc.find((call) => call.fn === 'fail_market_pass_refund').params.p_retryable, true, code)
  }
})

test('실패 기록이 completed 를 돌려주면(그사이 통보가 확정) 성공으로 본다', async () => {
  const processor = createProcessor(
    { admin_refund_market_pass: started, fail_market_pass_refund: ok({ ok: true, changed: false, status: 'completed' }) },
    { cancel: async () => { throw new PayAppError('PAYAPP_REQUEST_REJECTED') } },
  )
  const result = await processor.process()
  assert.equal(result.outcome, 'completed')
  assert.equal(result.transitioned, false)
})

test('성공 기록 뒤 확정이 실패하면 fail 을 불러 재처리 대기(확정만 남음)로 둔다', async () => {
  const processor = createProcessor({
    admin_refund_market_pass: started,
    record_market_pass_refund_provider_cancel: recorded,
    finalize_market_pass_refund: dbError('PASS_REFUND_GRANT_STATE_INVALID'),
    fail_market_pass_refund: ok({ ok: true, changed: true, status: 'retryable_failed', code: 'PASS_REFUND_FINALIZE_PENDING' }),
  })
  const result = await processor.process()
  assert.deepEqual(result, { outcome: 'finalize_failed', code: 'PASS_REFUND_GRANT_STATE_INVALID', status: 'retryable_failed' })
  assert.deepEqual(processor.calls.order, [
    'admin_refund_market_pass', 'cancel', 'record_market_pass_refund_provider_cancel', 'finalize_market_pass_refund', 'fail_market_pass_refund',
  ])
})

test('성공 기록이 그사이 수동 완료된 작업(completed)을 알리면 확정하지 않는다', async () => {
  const processor = createProcessor({
    admin_refund_market_pass: started,
    record_market_pass_refund_provider_cancel: ok({ ok: true, recorded: false, status: 'completed', double_refund_suspected: true }),
    finalize_market_pass_refund: finalized,
  })
  const result = await processor.process()
  assert.equal(result.outcome, 'completed')
  assert.equal(result.transitioned, false)
  assert.equal(result.doubleRefundSuspected, true)
  assert.ok(!processor.calls.order.includes('finalize_market_pass_refund'))
})

test('재처리: 취소 성공 기록이 있으면(finalize_only) 페이앱 0회·성공 기록 0회, 확정만', async () => {
  const processor = createProcessor({
    retry_market_pass_refund: ok({ ok: true, finalize_only: true, request_id: REQUEST_ID, cancel_key: 'payapp-cancel:2000', cancelled_at: '2027-01-02T00:00:00Z' }),
    finalize_market_pass_refund: finalized,
  })
  const result = await processor.retry()
  assert.equal(result.outcome, 'completed')
  assert.equal(processor.calls.cancel.length, 0)
  assert.deepEqual(processor.calls.order, ['retry_market_pass_refund', 'finalize_market_pass_refund'])
  const finalize = processor.calls.rpc.find((call) => call.fn === 'finalize_market_pass_refund').params
  assert.equal(finalize.p_cancel_key, 'payapp-cancel:2000')
  assert.equal(finalize.p_cancelled_at, '2027-01-02T00:00:00Z')
})

test('재처리: 취소 성공 기록이 없으면 페이앱 1회 → 성공 기록 → 확정', async () => {
  const processor = createProcessor({
    retry_market_pass_refund: ok({ ok: true, finalize_only: false, request_id: REQUEST_ID, mul_no: '2000', amount: 300000 }),
    record_market_pass_refund_provider_cancel: recorded,
    finalize_market_pass_refund: finalized,
  })
  await processor.retry()
  assert.deepEqual(processor.calls.order, ['retry_market_pass_refund', 'cancel', 'record_market_pass_refund_provider_cancel', 'finalize_market_pass_refund'])
})

test('재처리 거절(방어 재확인 실패 등)이면 페이앱 0회', async () => {
  const processor = createProcessor({ retry_market_pass_refund: ok({ ok: false, code: 'PASS_REFUND_RECHECK_FAILED' }) })
  const result = await processor.retry()
  assert.equal(result.outcome, 'rejected')
  assert.equal(result.code, 'PASS_REFUND_RECHECK_FAILED')
  assert.equal(processor.calls.cancel.length, 0)
})

function walk(dir) {
  return readdirSync(dir).flatMap((entry) => {
    const path = join(dir, entry)
    return statSync(path).isDirectory() ? walk(path) : /\.(ts|tsx)$/.test(entry) ? [path] : []
  })
}

test('㉙ finalize·record·fail 을 부르는 앱 코드: 관리자·회원 route 와 관리자 서버 도우미에는 없고 처리기에만 있다', () => {
  const callers = (name) => walk(join(ROOT, 'src'))
    .filter((path) => new RegExp(`['"]${name}['"]`).test(readFileSync(path, 'utf8')))
    .map((path) => relative(ROOT, path))
  // 통보·대사(조각 P2)는 계획 ㉙ 이 허용한 다른 호출처다 — route·회원 화면·관리자 도우미는 아니다.
  const allowedOutside = new Set(['src/lib/payapp-webhook-server.ts', 'src/lib/market-pass-webhook-server.ts', 'src/lib/market-pass-reconciliation-server.ts'])
  for (const name of ['finalize_market_pass_refund', 'record_market_pass_refund_provider_cancel', 'fail_market_pass_refund']) {
    const found = callers(name)
    assert.ok(found.includes('src/lib/market-pass-refund-processor.ts'), `${name}: 처리기가 부른다`)
    for (const path of found) {
      assert.ok(path === 'src/lib/market-pass-refund-processor.ts' || allowedOutside.has(path), `${name}: 허용되지 않은 호출처 ${path}`)
    }
  }
  assert.doesNotMatch(readFileSync(join(ROOT, 'src/lib/market-pass-admin-actions-server.ts'), 'utf8'), /cancelPayAppPayment/)
})
