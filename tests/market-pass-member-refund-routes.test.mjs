import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { NextResponse, load } from './helpers/market-images-harness.mjs'

// 32번 묶음(연간 회원권) 7-1·10-5·14-1 ㉚·14-2: 회원 [환불 요청]·[요청 취소] route 와 마이페이지 회원권 화면의 계약·단위 시험.
// route 는 접수·철회 DB 함수 하나만 부르고(페이앱·finalize 0건), 회원 id 는 세션에서만 넣으며, 돌려주는 오류 코드는 문구 키 집합 안에 있다.
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const M2 = read('supabase/migrations/20270102101000_market_pass_core.sql')
const REQUEST_ROUTE_PATH = 'src/app/api/market/passes/refund-requests/route.ts'
const WITHDRAW_ROUTE_PATH = 'src/app/api/market/passes/refund-requests/[requestId]/withdraw/route.ts'
const REQUEST_ROUTE = read(REQUEST_ROUTE_PATH)
const WITHDRAW_ROUTE = read(WITHDRAW_ROUTE_PATH)
const VIEW = read('src/app/(solvook)/mypage/passes/_components/mypage-passes-view.tsx')
const PAGE = read('src/app/(solvook)/mypage/passes/page.tsx')

const passRules = load('src/lib/market-pass.ts')
const contentRules = load('src/lib/market-pass-content.ts', { '@/lib/market-pass': passRules })
const model = load('src/app/(solvook)/mypage/passes/_components/pass-period-model.ts', {
  '@/lib/kst-date-format': load('src/lib/kst-date-format.ts'),
  '@/lib/market-pass-content': contentRules,
})

const SESSION_USER = '00000000-0000-4000-8000-0000000000aa'
const OTHER_USER = '00000000-0000-4000-8000-0000000000bb'
const GRANT_ID = '00000000-0000-4000-8000-000000000011'
const REQUEST_KEY = '00000000-0000-4000-8000-000000000022'
const REQUEST_ID = '00000000-0000-4000-8000-000000000033'

const fnText = (name) => {
  const match = M2.match(new RegExp(`CREATE OR REPLACE FUNCTION public\\.${name}\\([\\s\\S]*?\\$fn_${name}\\$;`))
  assert.ok(match, name)
  return match[0]
}
const literalCodes = (text) => new Set([...text.matchAll(/(?:'code', |v_code := )'([A-Z_]+)'/g)].map((match) => match[1]))

function loadRoute(path, { loggedIn = true, rpcResult = { data: null, error: null } } = {}) {
  const calls = []
  const route = load(path, {
    'next/server': { NextResponse },
    '@/lib/supabase/server': {
      createClient: async () => ({ auth: { getUser: async () => ({ data: { user: loggedIn ? { id: SESSION_USER } : null } }) } }),
    },
    '@/lib/market-pass': passRules,
    '@/lib/market-pass-server': {
      marketPassDb: () => ({
        rpc: async (name, args) => {
          calls.push({ name, args })
          return typeof rpcResult === 'function' ? rpcResult(name, args) : rpcResult
        },
      }),
    },
  })
  return { route, calls }
}

const postJson = (body) => new Request('http://localhost/api/market/passes/refund-requests', {
  method: 'POST',
  headers: { 'content-type': 'application/json' },
  body: typeof body === 'string' ? body : JSON.stringify(body),
})
const withdrawCall = (route, requestId) => route.POST(new Request(`http://localhost/api/market/passes/refund-requests/${requestId}/withdraw`, { method: 'POST' }), {
  params: Promise.resolve({ requestId }),
})

// ─── 코드 집합(DB 원문 = 코드 목록 = 문구 키) ─────────────────────────────────────────────────────────────────
test('환불 요청 오류 코드: M2 request_market_pass_refund(+접수 모드 판정)의 {ok:false} 코드 = 코드 목록 = mypage.refundRequestErrors 키', () => {
  const eligibility = [...literalCodes(fnText('get_market_pass_refund_eligibility'))]
    // 처리 모드(p_request_id 있음)에서만 나오는 코드 — 회원 접수는 p_request_id NULL 로 부른다
    .filter((code) => code !== 'PASS_REFUND_REQUEST_NOT_PENDING')
  assert.match(fnText('request_market_pass_refund'), /get_market_pass_refund_eligibility\(p_grant_id, v_now, NULL\)/)
  const dbCodes = new Set([...literalCodes(fnText('request_market_pass_refund')), ...eligibility])
  assert.deepEqual([...dbCodes].sort(), [...passRules.MARKET_PASS_REFUND_REQUEST_ERROR_CODES].sort())
  assert.deepEqual([...contentRules.MARKET_PASS_CONTENT_KEYS['mypage.refundRequestErrors']], [...passRules.MARKET_PASS_REFUND_REQUEST_ERROR_CODES])
})

test('요청 취소 오류 코드: M2 withdraw_market_pass_refund_request 의 {ok:false} 코드 = 코드 목록 = mypage.refundWithdrawErrors 키', () => {
  const dbCodes = literalCodes(fnText('withdraw_market_pass_refund_request'))
  assert.deepEqual([...dbCodes].sort(), [...passRules.MARKET_PASS_WITHDRAW_ERROR_CODES].sort())
  assert.deepEqual([...contentRules.MARKET_PASS_CONTENT_KEYS['mypage.refundWithdrawErrors']], [...passRules.MARKET_PASS_WITHDRAW_ERROR_CODES])
})

// ─── ㉚ route 원문 ──────────────────────────────────────────────────────────────────────────────────────
test('㉚ route 원문: 부르는 RPC 는 함수 하나뿐, 페이앱·finalize·대표 처리 호출 0건, 회원 id 는 세션에서만', () => {
  for (const [source, fn] of [[REQUEST_ROUTE, 'request_market_pass_refund'], [WITHDRAW_ROUTE, 'withdraw_market_pass_refund_request']]) {
    assert.deepEqual([...source.matchAll(/\.rpc\('([a-z_]+)'/g)].map((match) => match[1]), [fn])
    assert.doesNotMatch(source, /payapp|cancelPayAppPayment|finalize_|record_market_pass|admin_refund_|fail_market_pass|market-pass-refund-processor/i)
    assert.match(source, /supabase\.auth\.getUser\(\)/)
    assert.match(source, /p_user_id: user\.id/)
    assert.doesNotMatch(source.replace(/\/\/.*$/gm, ''), /userId/)
  }
  // 본문 형식: grantId·requestKey 두 칸(모르는 키는 버림 — 본문의 userId 는 무시)
  assert.match(REQUEST_ROUTE, /const BodySchema = z\.object\(\{\n\s+grantId: z\.string\(\)\.uuid\(\),\n\s+requestKey: z\.string\(\)\.uuid\(\),\n\}\)\n/)
  // 필수 약관 동의·정지 가드를 부르지 않는다(환불은 동의·정지와 무관 — 7-1)
  for (const source of [REQUEST_ROUTE, WITHDRAW_ROUTE]) assert.doesNotMatch(source, /checkMemberConsentForApi|checkMemberSuspensionForApi/)
})

// ─── 환불 요청 route ────────────────────────────────────────────────────────────────────────────────────
test('환불 요청: 로그인 없음 401(DB 호출 없음), 형식 오류 400', async () => {
  const anonymous = loadRoute(REQUEST_ROUTE_PATH, { loggedIn: false })
  assert.equal((await anonymous.route.POST(postJson({ grantId: GRANT_ID, requestKey: REQUEST_KEY }))).status, 401)
  assert.equal(anonymous.calls.length, 0)

  const { route, calls } = loadRoute(REQUEST_ROUTE_PATH)
  for (const body of ['not json', { grantId: 'x', requestKey: REQUEST_KEY }, { grantId: GRANT_ID }, null]) {
    const response = await route.POST(postJson(body))
    assert.equal(response.status, 400, JSON.stringify(body))
    assert.equal((await response.json()).code, undefined)
  }
  assert.equal(calls.length, 0)
})

test('환불 요청: 본문의 userId 는 무시하고 세션 회원 id 로 부르며, 성공 200 {requestId, requestedAt}', async () => {
  const { route, calls } = loadRoute(REQUEST_ROUTE_PATH, {
    rpcResult: { data: { ok: true, request_id: REQUEST_ID, status: 'requested', requested_at: '2027-01-05T01:00:00+00:00', deadline: '2027-01-12T15:00:00+00:00', replay: false }, error: null },
  })
  const response = await route.POST(postJson({ grantId: GRANT_ID, requestKey: REQUEST_KEY, userId: OTHER_USER }))
  assert.equal(response.status, 200)
  const body = await response.json()
  assert.equal(body.success, true)
  assert.equal(body.requestId, REQUEST_ID)
  assert.equal(body.requestedAt, '2027-01-05T01:00:00+00:00')
  assert.deepEqual(calls, [{ name: 'request_market_pass_refund', args: { p_user_id: SESSION_USER, p_grant_id: GRANT_ID, p_request_key: REQUEST_KEY } }])
})

test('환불 요청: 판정 거짓은 409 + 문구 키에 있는 code, 목록 밖 코드·DB 오류는 code 없이 500', async () => {
  for (const code of passRules.MARKET_PASS_REFUND_REQUEST_ERROR_CODES) {
    const { route } = loadRoute(REQUEST_ROUTE_PATH, { rpcResult: { data: { ok: false, code, deadline: null, downloadCount: 0 }, error: null } })
    const response = await route.POST(postJson({ grantId: GRANT_ID, requestKey: REQUEST_KEY }))
    assert.equal(response.status, 409, code)
    assert.deepEqual(await response.json(), { success: false, code })
  }
  for (const rpcResult of [
    { data: { ok: false, code: 'PASS_REFUND_REQUEST_NOT_PENDING' }, error: null },
    { data: null, error: { code: 'P0001', message: 'PASS_INPUT_INVALID' } },
  ]) {
    const { route } = loadRoute(REQUEST_ROUTE_PATH, { rpcResult })
    const response = await route.POST(postJson({ grantId: GRANT_ID, requestKey: REQUEST_KEY }))
    assert.equal(response.status, 500)
    assert.deepEqual(await response.json(), { success: false })
  }
})

// ─── 요청 취소 route ────────────────────────────────────────────────────────────────────────────────────
test('요청 취소: 로그인 없음 401, requestId 형식 오류 400(둘 다 DB 호출 없음)', async () => {
  const anonymous = loadRoute(WITHDRAW_ROUTE_PATH, { loggedIn: false })
  assert.equal((await withdrawCall(anonymous.route, REQUEST_ID)).status, 401)
  const { route, calls } = loadRoute(WITHDRAW_ROUTE_PATH)
  assert.equal((await withdrawCall(route, 'not-a-uuid')).status, 400)
  assert.equal(anonymous.calls.length + calls.length, 0)
})

test('요청 취소: 세션 회원 id 로 부르고 성공 200 {requestId, status:withdrawn, canRequestAgain, deadline}', async () => {
  const { route, calls } = loadRoute(WITHDRAW_ROUTE_PATH, {
    rpcResult: { data: { ok: true, replay: false, request_id: REQUEST_ID, status: 'withdrawn', deadline: '2027-01-12T15:00:00+00:00', can_request_again: true }, error: null },
  })
  const response = await withdrawCall(route, REQUEST_ID)
  assert.equal(response.status, 200)
  assert.deepEqual(await response.json(), { success: true, requestId: REQUEST_ID, status: 'withdrawn', canRequestAgain: true, deadline: '2027-01-12T15:00:00+00:00' })
  assert.deepEqual(calls, [{ name: 'withdraw_market_pass_refund_request', args: { p_user_id: SESSION_USER, p_request_id: REQUEST_ID } }])
})

test('요청 취소: NOT_FOUND 404, NOT_PENDING·CANCEL_PENDING 409(+code), 그 밖은 code 없이 500', async () => {
  const expected = { PASS_REFUND_WITHDRAW_NOT_FOUND: 404, PASS_REFUND_WITHDRAW_NOT_PENDING: 409, PASS_REFUND_WITHDRAW_CANCEL_PENDING: 409 }
  assert.deepEqual(Object.keys(expected).sort(), [...passRules.MARKET_PASS_WITHDRAW_ERROR_CODES].sort())
  for (const [code, status] of Object.entries(expected)) {
    const { route } = loadRoute(WITHDRAW_ROUTE_PATH, { rpcResult: { data: { ok: false, code }, error: null } })
    const response = await withdrawCall(route, REQUEST_ID)
    assert.equal(response.status, status, code)
    assert.deepEqual(await response.json(), { success: false, code })
  }
  const { route } = loadRoute(WITHDRAW_ROUTE_PATH, { rpcResult: { data: null, error: { code: 'P0001', message: 'PASS_REFUND_GRANT_STATE_CHANGED' } } })
  const response = await withdrawCall(route, REQUEST_ID)
  assert.equal(response.status, 500)
  assert.deepEqual(await response.json(), { success: false })
})

// ─── 화면: 오류 코드 → 문구, 버튼 조건, 멱등키 ──────────────────────────────────────────────────────────────────
test('오류 문구: 코드 키가 있으면 그 글, 없으면 common.genericError, 그것도 없으면 null(날 코드를 보이지 않음)', () => {
  const content = contentRules.parseMarketPassContent({
    version: 3,
    mypage: { refundRequestErrors: { PASS_REFUND_DOWNLOADED: '받은 자료가 있어 환불할 수 없어요' }, refundWithdrawErrors: {} },
    common: { genericError: '잠시 뒤 다시 해 주세요' },
  })
  assert.equal(contentRules.pickMarketPassErrorText(content, 'mypage.refundRequestErrors', 'PASS_REFUND_DOWNLOADED'), '받은 자료가 있어 환불할 수 없어요')
  assert.equal(contentRules.pickMarketPassErrorText(content, 'mypage.refundRequestErrors', 'PASS_REFUND_PERIOD_ENDED'), '잠시 뒤 다시 해 주세요')
  assert.equal(contentRules.pickMarketPassErrorText(content, 'mypage.refundWithdrawErrors', null), '잠시 뒤 다시 해 주세요')
  assert.equal(contentRules.pickMarketPassErrorText(contentRules.parseMarketPassContent({ version: 1 }), 'mypage.refundRequestErrors', 'PASS_REFUND_DOWNLOADED'), null)
  // 화면은 두 route 오류를 각각 이 묶음으로 바꾼다
  assert.match(VIEW, /pickMarketPassErrorText\(content, 'mypage\.refundRequestErrors', result\.code\)/)
  assert.match(VIEW, /pickMarketPassErrorText\(content, 'mypage\.refundWithdrawErrors', result\.code\)/)
})

const grant = (overrides = {}) => ({
  grantId: GRANT_ID, orderUuid: 'o', orderId: 'PAYAPP_PASS_X', status: 'active', startsAt: '2027-01-05T01:00:00Z', endsAt: '2028-01-05T01:00:00Z',
  durationDays: 365, paidAt: '2027-01-05T01:00:00Z', amount: 99000, isCurrent: true, isFuture: false, isExpired: false,
  refund: { deadline: '2027-01-12T15:00:00Z', downloadCount: 0, canRequestRefund: true, code: null },
  openRequest: null, lastRejected: null, lastWithdrawnAt: null,
  ...overrides,
})
const CONTENT = contentRules.parseMarketPassContent({
  version: 2,
  common: { statusLabels: { active: '이용 중', refund_pending: '환불 요청 처리 중', expired: '만료', next: '다음 기간' } },
  mypage: {
    periodRefundInfo: '환불 요청 가능 기한 {환불기한} · 이 기간 받은 자료 {받은수}개',
    refundRequested: '{요청시각}에 환불을 요청했어요 · 처리 중',
    refundRequestRejected: '{과목} 회원권 환불 요청이 거절됐어요 · 사유: {사유}',
    refundConfirm: '{과목} 회원권 {시작일}~{만료일} 기간을 환불 요청할까요?',
  },
})

test('기간 카드: [환불 요청]은 canRequestRefund, [요청 취소]는 canWithdrawRequest 만 본다(화면이 기한·받은 수를 계산하지 않음)', () => {
  const subject = { subjectLabel: '국어' }
  assert.equal(model.buildPassPeriodView(grant(), subject, CONTENT).canRequestRefund, true)
  // 기한이 지났거나 받은 자료가 있어도 DB 가 참이라고 하면 보인다 / 거짓이면 숨긴다
  assert.equal(model.buildPassPeriodView(grant({ refund: { deadline: '2020-01-01T00:00:00Z', downloadCount: 3, canRequestRefund: true, code: null } }), subject, CONTENT).canRequestRefund, true)
  assert.equal(model.buildPassPeriodView(grant({ refund: { deadline: '2099-01-01T00:00:00Z', downloadCount: 0, canRequestRefund: false, code: 'PASS_REFUND_NOT_ACTIVE' } }), subject, CONTENT).canRequestRefund, false)

  const open = { requestId: REQUEST_ID, origin: 'member_request', status: 'requested', requestedAt: '2027-01-06T03:04:00Z', canWithdrawRequest: true }
  const pending = model.buildPassPeriodView(grant({ status: 'refund_pending', openRequest: open, refund: { deadline: '2027-01-12T15:00:00Z', downloadCount: 0, canRequestRefund: false, code: 'PASS_REFUND_ALREADY_OPEN' } }), subject, CONTENT)
  assert.equal(pending.withdrawRequestId, REQUEST_ID)
  assert.equal(pending.statusLabel, '환불 요청 처리 중')
  assert.equal(pending.requestedText, '2027.01.06 12:04에 환불을 요청했어요 · 처리 중')
  // 대표가 처리를 시작하면(processing) DB 가 canWithdrawRequest 를 거짓으로 준다 → 버튼 없음
  assert.equal(model.buildPassPeriodView(grant({ status: 'refund_pending', openRequest: { ...open, status: 'processing', canWithdrawRequest: false } }), subject, CONTENT).withdrawRequestId, null)

  // 화면 원문: 버튼 조건이 이 두 값 하나씩뿐
  assert.match(VIEW, /\{view\.canRequestRefund \? \(/)
  assert.match(VIEW, /\{view\.withdrawRequestId \? \(/)
  assert.doesNotMatch(VIEW, /deadline|downloadCount|Date\.now|new Date/)
})

test('기간 카드 글: 기한·받은 수 줄, 거절 사유(회원 사유만), 상태 이름표(다음 기간·만료는 시각으로)', () => {
  const subject = { subjectLabel: '국어' }
  const view = model.buildPassPeriodView(grant(), subject, CONTENT)
  assert.equal(view.refundInfo, '환불 요청 가능 기한 1월 12일(한국 시간) · 이 기간 받은 자료 0개')
  assert.equal(view.refundConfirmText, '국어 회원권 2027.01.05 10:00~2028.01.05 10:00 기간을 환불 요청할까요?')
  assert.equal(view.statusLabel, '이용 중')
  const rejected = model.buildPassPeriodView(grant({ lastRejected: { requestId: REQUEST_ID, rejectedAt: '2027-01-07T00:00:00Z', reason: '이미 받은 자료가 있어요' } }), subject, CONTENT)
  assert.equal(rejected.rejectedText, '국어 회원권 환불 요청이 거절됐어요 · 사유: 이미 받은 자료가 있어요')
  // 거절 뒤 다시 요청했다가 취소했으면 옛 거절 안내는 보이지 않는다
  assert.equal(model.buildPassPeriodView(grant({ lastRejected: { requestId: REQUEST_ID, rejectedAt: '2027-01-07T00:00:00Z', reason: 'x' }, lastWithdrawnAt: '2027-01-08T00:00:00Z' }), subject, CONTENT).rejectedText, null)
  assert.equal(model.passGrantStatusLabelKey({ status: 'active', isFuture: true, isExpired: false }), 'next')
  assert.equal(model.passGrantStatusLabelKey({ status: 'active', isFuture: false, isExpired: true }), 'expired')
  assert.equal(model.passGrantStatusLabelKey({ status: 'held', isFuture: false, isExpired: false }), 'held')
  // 문구가 없으면 줄을 비운다(코드 기본 문구 없음)
  assert.equal(model.buildPassPeriodView(grant(), subject, null).refundInfo, null)
})

test('멱등키: 같은 확인 창에서 두 번 눌러도 같은 requestKey, 요청 취소 뒤 다시 열면 새 requestKey', () => {
  let n = 0
  const makeKey = () => `key-${++n}`
  const dialog = model.openPassRefundDialog(GRANT_ID, makeKey)
  // 확인을 두 번 눌러도 같은 창 상태의 키를 보낸다(창을 열 때 한 번만 만든다)
  const sentKeys = [dialog.requestKey, dialog.requestKey]
  assert.deepEqual(sentKeys, ['key-1', 'key-1'])
  const reopened = model.openPassRefundDialog(GRANT_ID, makeKey)
  assert.equal(reopened.requestKey, 'key-2')
  // 기본 키는 uuid(route 가 uuid 만 받는다)
  assert.match(model.openPassRefundDialog(GRANT_ID).requestKey, /^[0-9a-f-]{36}$/)
  // 화면: 창을 열 때만 키를 만들고, 보낼 때는 창 상태의 키를 쓴다
  assert.equal([...VIEW.matchAll(/openPassRefundDialog\(/g)].length, 1)
  assert.match(VIEW, /requestKey: refundDialog\.requestKey/)
  assert.doesNotMatch(VIEW, /randomUUID/)
})

test('마이페이지 회원권 화면: 회원 id 는 세션 헤더에서만, 막힘 안내는 PASS_ITEM_NOT_AVAILABLE 만(허용 목록 밖 무시)', () => {
  assert.match(PAGE, /const userId = await getRequestAuthUserId\(\)\n\s+if \(!userId\) \{\n\s+redirect\(/)
  assert.match(PAGE, /getMarketPassStatusForRequest\(userId\)/)
  assert.match(PAGE, /const MYPAGE_PASS_BLOCK_CODE = 'PASS_ITEM_NOT_AVAILABLE'/)
  assert.match(PAGE, /passBlock === MYPAGE_PASS_BLOCK_CODE \? content\?\.texts\[`passBlock\.\$\{MYPAGE_PASS_BLOCK_CODE\}`\]/)
  assert.ok(passRules.isPassBlockCode('PASS_ITEM_NOT_AVAILABLE'))
})

test('탈퇴 표시: 환불 기간 막힘 문구·관리자 행 제목은 충전과 회원권을 함께 뜻한다(7-7)', () => {
  const withdrawal = read('src/lib/member-withdrawal.ts')
  const panel = read('src/app/(admin)/admin/users/[id]/member-withdrawal-panel.tsx')
  assert.match(withdrawal, /MEMBER_WITHDRAW_REFUND_PERIOD_OPEN: \{ status: 409, message: '환불 기간이 남은 결제\(충전·회원권\)가 있어/)
  assert.match(panel, /REFUND_PERIOD_OPEN: '환불 기간 남은 결제\(충전·회원권\)'/)
  assert.match(panel, /\['환불 기간 남은 결제\(충전·회원권\)', preview\.refundPeriodOpen\.length/)
  assert.doesNotMatch(panel, /환불 기간 남은 충전/)
})
