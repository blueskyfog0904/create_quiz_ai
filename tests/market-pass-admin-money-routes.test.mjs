import assert from 'node:assert/strict'
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import { createRequire } from 'node:module'
import { join } from 'node:path'
import test from 'node:test'
import ts from 'typescript'

// 32번 묶음(연간 회원권) 7-2·11-5 대표 돈 처리 route·화면(조각 P6):
// - route 가드(대표 전용 8개는 owner, 주문 수동 확인은 passes.manage) — 가드보다 먼저 본문을 읽지 않음
// - [거절]: PASS_REFUND_REJECT_ACK_REQUIRED 면 409 로 경고를 요구하고, 화면은 경고 확인 뒤에만 eligibleAcknowledged=true 로 다시 보냄.
//   처음 거절(transitioned)일 때만 회원 알림 1회. 콘솔 확인란을 체크하기 전에는 [거절] 버튼이 꺼져 있음
// - 환불 완료 알림은 처음 완료일 때만 1회(처리기·수동 완료)
// - 대표가 아니면 대표 전용 버튼이 없음
// - ㉗ 옛 route·함수 이름 0건

const require = createRequire(import.meta.url)
const ROOT = new URL('../', import.meta.url).pathname
const read = (path) => readFileSync(join(ROOT, path), 'utf8')

function loadModule(path, modules) {
  const code = ts.transpileModule(read(path), {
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

const ROUTE_DIR = 'src/app/api/admin/passes'
// 통합(I)용 표 — tests/admin-guard-coverage-contract.test.mjs ROUTE_REQUIREMENTS 에 그대로 옮긴다.
const P6_ROUTE_GUARDS = {
  'refunds/[id]/process/route.ts': 'owner',
  'refunds/[id]/reject/route.ts': 'owner',
  'refunds/[id]/retry/route.ts': 'owner',
  'refunds/[id]/manual-complete/route.ts': 'owner',
  'orders/[orderUuid]/review/route.ts': 'passes.manage',
  'orders/[orderUuid]/withdrawn-close/route.ts': 'owner',
  'orders/[orderUuid]/cancel-request-confirm/route.ts': 'owner',
  'grants/[grantId]/revoke/route.ts': 'owner',
  'grants/[grantId]/release-hold/route.ts': 'owner',
}

const UUID = '22222222-2222-4222-8222-222222222222'

class PayAppError extends Error {
  constructor(code) {
    super('페이앱 요청을 처리하지 못했습니다.')
    this.code = code
  }
}

// rpc 이름 → 응답 data. calls 에 rpc·페이앱 취소·알림을 남긴다.
function harness(responses) {
  const calls = { rpc: [], cancel: [], notifications: [], completedNotifications: [], guards: [] }
  const db = {
    rpc: async (fn, params) => {
      calls.rpc.push({ fn, params })
      if (!(fn in responses)) throw new Error(`모르는 함수: ${fn}`)
      return { data: responses[fn], error: null }
    },
  }
  const memberNotifications = {
    sendMemberNotification: async (request) => {
      calls.notifications.push(request)
      return { sent: true }
    },
    notificationFailed: (result) => !result.sent && result.reason !== 'disabled',
  }
  const passServer = {
    marketPassDb: () => db,
    notifyMarketPassRefundCompleted: async (input) => {
      calls.completedNotifications.push(input)
      return { sent: true }
    },
  }
  const actions = loadModule('src/lib/market-pass-admin-actions.ts', {})
  const actionsServer = loadModule('src/lib/market-pass-admin-actions-server.ts', {
    '@/lib/market-pass-admin-actions': actions,
    '@/lib/market-pass-server': passServer,
    '@/lib/member-notifications-server': memberNotifications,
  })
  const processor = loadModule('src/lib/market-pass-refund-processor.ts', {
    '@/lib/payapp-server': { PayAppError, cancelPayAppPayment: async (input) => { calls.cancel.push(input) } },
    '@/lib/market-pass-server': passServer,
  })
  const modules = {
    'next/server': { NextResponse: { json: (body, init) => ({ body, status: init?.status ?? 200 }) } },
    '@/lib/admin-permissions-server': {
      requireAdminApiPermission: async (requirement) => {
        calls.guards.push(requirement)
        return { access: { userId: 'owner-1', role: 'owner', grants: {} } }
      },
    },
    '@/lib/admin-request-meta': { adminRequestMeta: () => ({ ip: null, user_agent: null }) },
    '@/lib/market-pass-admin-actions': actions,
    '@/lib/market-pass-admin-actions-server': actionsServer,
    '@/lib/market-pass-refund-processor': processor,
    '@/lib/member-notifications-server': memberNotifications,
  }
  const route = (path) => loadModule(`${ROUTE_DIR}/${path}`, modules)
  const post = (path, params, body) => route(path).POST(
    new Request('http://localhost/api', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body ?? {}) }),
    { params: Promise.resolve(params) },
  )
  return { calls, post }
}

test('P6 route 는 이 9개이고 메서드는 POST 하나, 가드는 표대로(대표 전용 8개 owner·주문 수동 확인 passes.manage), 가드 앞에서 본문을 읽지 않는다', () => {
  const walk = (dir) => readdirSync(join(ROOT, dir)).flatMap((entry) => {
    const path = `${dir}/${entry}`
    return statSync(join(ROOT, path)).isDirectory() ? walk(path) : entry === 'route.ts' ? [path.slice(ROUTE_DIR.length + 1)] : []
  })
  const mine = walk(ROUTE_DIR).filter((path) => /^(refunds|orders|grants)\//.test(path)).sort()
  assert.deepEqual(mine, Object.keys(P6_ROUTE_GUARDS).sort())
  for (const [path, requirement] of Object.entries(P6_ROUTE_GUARDS)) {
    const source = read(`${ROUTE_DIR}/${path}`)
    assert.deepEqual([...source.matchAll(/^export async function (\w+)\(/gm)].map((match) => match[1]), ['POST'], path)
    const guardAt = source.indexOf(`requireAdminApiPermission('${requirement}')`)
    assert.ok(guardAt > 0, `${path}: ${requirement} 가드`)
    assert.match(source, /if \('error' in guard\) \{\s*return NextResponse\.json/, path)
    const bodyAt = source.search(/request\.json\(|\.rpc\(|processMarketPassRefund\(|callMarketPassAdminRpc\(/)
    assert.ok(bodyAt === -1 || bodyAt > guardAt, `${path}: 가드보다 먼저 본문·DB 를 건드림`)
  }
})

test('[거절] 다시 판정이 참이면 409 PASS_REFUND_REJECT_ACK_REQUIRED(알림 없음), 경고 확인 뒤 다시 부르면 처음 거절에서만 회원 알림 1회', async () => {
  const body = { memberReason: '이 기간 자료를 받으셔서 환불할 수 없습니다.', providerNotCancelledConfirmed: true, eligibleAcknowledged: false }
  const first = harness({
    reject_market_pass_refund_request: { ok: false, code: 'PASS_REFUND_REJECT_ACK_REQUIRED', eligible: true, deadline: '2027-01-08T00:00:00Z', downloadCount: 0 },
  })
  const warned = await first.post('refunds/[id]/reject/route.ts', { id: UUID }, body)
  assert.equal(warned.status, 409)
  assert.equal(warned.body.code, 'PASS_REFUND_REJECT_ACK_REQUIRED')
  assert.equal(warned.body.deadline, '2027-01-08T00:00:00Z')
  assert.equal(warned.body.downloadCount, 0)
  assert.equal(first.calls.rpc[0].params.p_eligible_acknowledged, false)
  assert.equal(first.calls.notifications.length, 0)

  const second = harness({
    reject_market_pass_refund_request: { ok: true, replay: false, status: 'rejected', eligible: true, transitioned: true, user_id: 'user-1', subject_label: '국어', reason: '다듬은 사유' },
  })
  const done = await second.post('refunds/[id]/reject/route.ts', { id: UUID }, { ...body, eligibleAcknowledged: true })
  assert.equal(done.status, 200)
  assert.equal(second.calls.rpc[0].params.p_eligible_acknowledged, true)
  assert.equal(second.calls.rpc[0].params.p_provider_not_cancelled_confirmed, true)
  assert.deepEqual(second.calls.notifications, [
    { kind: 'marketPassRefundRejected', userId: 'user-1', values: { '{과목}': '국어', '{사유}': '다듬은 사유' } },
  ])

  const replay = harness({
    reject_market_pass_refund_request: { ok: true, replay: true, status: 'rejected', transitioned: false, eligible: true, user_id: 'user-1' },
  })
  const again = await replay.post('refunds/[id]/reject/route.ts', { id: UUID }, { ...body, eligibleAcknowledged: true })
  assert.equal(again.status, 200)
  assert.equal(replay.calls.notifications.length, 0)
})

test('[거절] 다른 거절 코드는 알림 없이 문구·상태로 돌려준다', async () => {
  const h = harness({ reject_market_pass_refund_request: { ok: false, code: 'PASS_REFUND_REJECT_CONSOLE_UNCONFIRMED' } })
  const response = await h.post('refunds/[id]/reject/route.ts', { id: UUID }, { memberReason: '사유', providerNotCancelledConfirmed: false, eligibleAcknowledged: false })
  assert.equal(response.status, 409)
  assert.equal(response.body.code, 'PASS_REFUND_REJECT_CONSOLE_UNCONFIRMED')
  assert.equal(h.calls.notifications.length, 0)
  const owner = harness({ reject_market_pass_refund_request: { ok: false, code: 'PASS_REFUND_OWNER_ONLY' } })
  assert.equal((await owner.post('refunds/[id]/reject/route.ts', { id: UUID }, { memberReason: '사유', providerNotCancelledConfirmed: true, eligibleAcknowledged: false })).status, 403)
})

test('[회원권 환불] 처음 완료면 환불 완료 알림 1회, replay 면 페이앱·알림 0회', async () => {
  const h = harness({
    admin_refund_market_pass: { ok: true, replay: false, status: 'processing', mul_no: '2000', amount: 300000 },
    record_market_pass_refund_provider_cancel: { ok: true, recorded: true, status: 'processing' },
    finalize_market_pass_refund: { ok: true, transitioned: true, already_completed: false, user_id: 'user-1', subject_label: '영어', amount: 300000 },
  })
  const response = await h.post('refunds/[id]/process/route.ts', { id: UUID }, {})
  assert.equal(response.status, 200)
  assert.equal(h.calls.cancel.length, 1)
  assert.deepEqual(h.calls.completedNotifications, [{ userId: 'user-1', subjectLabel: '영어', amount: 300000 }])

  const replay = harness({ admin_refund_market_pass: { ok: true, replay: true, status: 'processing' } })
  const again = await replay.post('refunds/[id]/process/route.ts', { id: UUID }, {})
  assert.equal(again.status, 200)
  assert.equal(again.body.replay, true)
  assert.equal(replay.calls.cancel.length, 0)
  assert.equal(replay.calls.completedNotifications.length, 0)
})

test('[재처리] 확정만 하는 경로가 실패하면 502 + [수동 완료] ‘취소됨 + 콘솔 취소’ 출구를 안내한다(페이앱 0회)', async () => {
  const h = harness({
    retry_market_pass_refund: { ok: true, finalize_only: true, request_id: UUID, cancel_key: 'payapp-cancel:2000', cancelled_at: '2027-01-02T00:00:00Z' },
    finalize_market_pass_refund: null,
    fail_market_pass_refund: { ok: true, changed: true, status: 'retryable_failed', code: 'PASS_REFUND_FINALIZE_PENDING' },
  })
  const response = await h.post('refunds/[id]/retry/route.ts', { id: UUID }, {})
  assert.equal(response.status, 502)
  assert.equal(response.body.status, 'retryable_failed')
  assert.match(response.body.error, /\[재처리\]로 확정만 다시 하세요\. 계속 실패하면 \[수동 완료\]에서 ‘취소됨 \+ 콘솔 취소’로 닫아 주세요\.$/)
  assert.equal(h.calls.cancel.length, 0)
  assert.equal(h.calls.completedNotifications.length, 0)
})

test('[수동 완료] 처음 완료(transitioned)면 알림 1회, 이미 완료면 0회', async () => {
  const body = { externalMethod: 'provider_admin_cancel', consoleResult: 'cancelled', amount: 300000, note: '콘솔 취소 확인' }
  const first = harness({ complete_manual_market_pass_refund: { ok: true, transitioned: true, user_id: 'user-1', subject_label: '국어', amount: 300000 } })
  assert.equal((await first.post('refunds/[id]/manual-complete/route.ts', { id: UUID }, body)).status, 200)
  assert.equal(first.calls.completedNotifications.length, 1)
  const again = harness({ complete_manual_market_pass_refund: { ok: true, transitioned: false, already_completed: true, user_id: 'user-1' } })
  assert.equal((await again.post('refunds/[id]/manual-complete/route.ts', { id: UUID }, body)).status, 200)
  assert.equal(again.calls.completedNotifications.length, 0)
})

test('주문 수동 확인: 통보 없는 결제 확인(mul_no 입력)은 var1 대조 확인 없이는 DB 를 부르지 않는다', async () => {
  const h = harness({ resolve_market_pass_order_review: { ok: true, after_status: 'completed' } })
  const refused = await h.post('orders/[orderUuid]/review/route.ts', { orderUuid: UUID }, { action: 'paid_confirmed', note: '콘솔 대조', mulNo: '12345', paidAt: '2027-01-02T01:00:00.000Z' })
  assert.equal(refused.status, 400)
  assert.equal(h.calls.rpc.length, 0)
  const accepted = await h.post('orders/[orderUuid]/review/route.ts', { orderUuid: UUID }, { action: 'paid_confirmed', note: '콘솔 대조', mulNo: '12345', paidAt: '2027-01-02T01:00:00.000Z', var1Confirmed: true })
  assert.equal(accepted.status, 200)
  assert.equal(h.calls.rpc[0].params.p_request_meta.var1_confirmed, true)
  assert.deepEqual(h.calls.guards, ['passes.manage', 'passes.manage'])
})

test('화면 [거절]: 콘솔 확인란을 체크하기 전에는 버튼이 꺼져 있고, ACK_REQUIRED 를 받으면 경고 확인 뒤에만 eligibleAcknowledged=true 로 다시 보낸다', () => {
  const source = read('src/app/(admin)/admin/passes/_components/money-refund-requests.tsx')
  assert.match(source, /const canSubmit = [^\n]*consoleConfirmed/)
  assert.match(source, /variant="adminDanger"[^\n]*disabled=\{!canSubmit\}/)
  assert.match(source, /eligibleAcknowledged: false/)
  const ackAt = source.indexOf("result.data?.code === 'PASS_REFUND_REJECT_ACK_REQUIRED'")
  const askAt = source.indexOf('await ask(', ackAt)
  const stopAt = source.indexOf('if (!acknowledged) return', askAt)
  const resendAt = source.indexOf('eligibleAcknowledged: true', stopAt)
  assert.ok(ackAt > 0 && askAt > ackAt && stopAt > askAt && resendAt > stopAt, '경고 확인 → 취소면 멈춤 → 확인이면 다시 보냄 순서')
  assert.match(source, /전자상거래법/)
})

test('대표가 아니면 대표 전용 버튼이 없다(환불·거절·재처리·수동 완료·취소 요청 확인·탈퇴 보류 닫기·회수·격리 해제)', () => {
  const dir = 'src/app/(admin)/admin/passes/_components'
  const panel = read(`${dir}/pass-money-panel.tsx`)
  assert.match(panel, /export interface PassMoneyPanelProps \{\s*data: MarketPassAdminList[\s\S]*viewer: \{ isOwner: boolean; canManage: boolean \}/)
  assert.match(panel, /export function PassMoneyPanel\(\{ data, viewer \}: PassMoneyPanelProps\)/)
  assert.match(panel, /\{viewer\.isOwner \? <MoneyGrants /)
  const requests = read(`${dir}/money-refund-requests.tsx`)
  assert.match(requests, /if \(isOwner\) \{\s*columns\.push\(\{\s*key: 'actions'/)
  assert.match(requests, /\{isOwner \? \(\s*<MoneyRejectDialog/)
  const jobs = read(`${dir}/money-refund-jobs.tsx`)
  assert.match(jobs, /if \(isOwner\) \{\s*columns\.push\(\{\s*key: 'actions'/)
  const orders = read(`${dir}/money-orders.tsx`)
  assert.match(orders, /if \(viewer\.isOwner\) \{\s*cancelColumns\.push/)
  assert.match(orders, /viewer\.isOwner && row\.withdrawnHold \?/)
  // 버튼 경로는 대표 전용 route 만 쓴다(직원이 누를 수 있는 곳에 대표 route 가 없게)
  const ownerPaths = Object.entries(P6_ROUTE_GUARDS).filter(([, requirement]) => requirement === 'owner').map(([path]) => path.split('/').at(-2))
  for (const segment of ownerPaths) {
    const users = [requests, jobs, orders, read(`${dir}/money-grants.tsx`)].filter((source) => source.includes(`/${segment}\``))
    assert.equal(users.length, 1, `${segment} 를 부르는 화면은 하나`)
  }
})

test('직원에게 보이는 주문 수동 확인 동작: 통보 없는 결제 확인·표식 없는 취소 처리·탈퇴 회원 주문은 대표에게만', () => {
  const { marketPassReviewActionsFor } = loadModule('src/lib/market-pass-admin-actions.ts', {})
  const base = {
    failureCode: 'PAYAPP_READY_CANCEL_FAILED', paidFeedbackAt: null, adminPaidConfirmedAt: null, observedPaidAmount: null,
    hasGrant: false, cancelMarker: false, partialCancelMarker: false, withdrawnHold: false, memberWithdrawn: false,
  }
  const staff = { isOwner: false, canManage: true }
  const owner = { isOwner: true, canManage: true }
  assert.deepEqual(marketPassReviewActionsFor(base, staff), ['unpaid_confirmed'])
  assert.deepEqual(marketPassReviewActionsFor(base, owner), ['paid_confirmed', 'unpaid_confirmed', 'cancel_handled'])
  assert.deepEqual(marketPassReviewActionsFor({ ...base, paidFeedbackAt: '2027-01-01T00:00:00Z' }, staff), ['paid_confirmed'])
  assert.deepEqual(marketPassReviewActionsFor({ ...base, cancelMarker: true }, staff), ['cancel_handled'])
  assert.deepEqual(marketPassReviewActionsFor({ ...base, memberWithdrawn: true }, staff), [])
  assert.deepEqual(marketPassReviewActionsFor({ ...base, withdrawnHold: true }, owner), [])
  assert.deepEqual(marketPassReviewActionsFor({ ...base, hasGrant: true }, owner), [])
  assert.deepEqual(marketPassReviewActionsFor(base, { isOwner: false, canManage: false }), [])
})

function walkSource(dir) {
  return readdirSync(join(ROOT, dir)).flatMap((entry) => {
    const path = `${dir}/${entry}`
    return statSync(join(ROOT, path)).isDirectory() ? walkSource(path) : /\.(ts|tsx)$/.test(entry) ? [path] : []
  })
}

test('㉗ 옛 route·함수 이름이 코드에 0건(7판 [요청 닫기]·3판 직원 승인·거절·대표 수동 지급)', () => {
  const sources = walkSource('src').map((path) => [path, read(path)])
  const banned = [
    /close_market_pass_refund_request/,
    /claim_market_pass_refund\b/,
    /reject_market_pass_refund(?!_request)\b/,
    /admin_grant_market_pass/,
    /market_pass_refund_request_close/,
    /market_pass_refund_approve/,
    /market_pass_refund_exception/,
    /\/api\/admin\/passes\/refunds\/[^'"`\s]*\/(close|approve)\b/,
  ]
  for (const [path, source] of sources) {
    for (const pattern of banned) assert.doesNotMatch(source, pattern, `${path}: ${pattern}`)
  }
  for (const old of ['close', 'approve']) assert.equal(existsSync(join(ROOT, `${ROUTE_DIR}/refunds/[id]/${old}`)), false, old)
})
