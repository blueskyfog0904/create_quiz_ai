import assert from 'node:assert/strict'
import test from 'node:test'
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { join } from 'node:path'
import { adminGuardMocks, load } from './helpers/market-images-harness.mjs'

// 30번 묶음(쿠폰) 계획 9절 단계 5·6 — 관리자 route·화면의 계약. 권한 표·메뉴·작업 기록 종류·열람 기록 키·대시보드 couponC 는
// 각 기존 계약 시험(admin-guard-coverage·admin-sidebar-permission·admin-permissions·admin-audit-log·bundle13·bundle21)이 본다.

const ROOT = new URL('../', import.meta.url).pathname
const read = (path) => readFileSync(join(ROOT, path), 'utf8')
const M2 = read('supabase/migrations/20261230101000_coupon_core.sql')
const PLAN = read('docs/plan-bundle30-coupon.md')

const pure = {
  '@/lib/admin-accounts-shared': load('src/lib/admin-accounts-shared.ts'),
  '@/lib/admin-format': load('src/lib/admin-format.ts'),
}
const admin = load('src/lib/coupon-admin.ts', pure)
const content = load('src/lib/coupon-content.ts')
const listPagination = load('src/lib/list-pagination.ts')
const couponRedeem = load('src/lib/coupon-redeem.ts', { '@/lib/coupon-content': content })

const ACTOR = '00000000-0000-4000-8000-000000000001'
const COUPON = '11111111-1111-4111-8111-111111111111'
const DIST = '22222222-2222-4222-8222-222222222222'
const KEY = '33333333-3333-4333-8333-333333333333'
const MEMBER_A = '44444444-4444-4444-8444-444444444444'
const MEMBER_B = '55555555-5555-4555-8555-555555555555'
const grant = (permission) => ({ permission, limits: {} })
const json = { NextResponse: { json: (body, init) => ({ body, status: init?.status ?? 200 }) } }

function walk(dir, found = []) {
  for (const entry of readdirSync(join(ROOT, dir))) {
    const path = `${dir}/${entry}`
    if (statSync(join(ROOT, path)).isDirectory()) walk(path, found)
    else if (/\.(ts|tsx)$/.test(entry)) found.push(path)
  }
  return found
}

// 서버 모듈을 가짜 서비스 키 클라이언트(rpc 만)로 불러온다.
function serverModule(rpc, calls) {
  return load('src/lib/coupon-admin-server.ts', {
    'server-only': {},
    '@/lib/supabase/bypass': { createAdminClient: () => ({ rpc: async (name, args) => { calls.push([name, args]); return rpc(name, args) } }) },
    '@/lib/list-pagination': listPagination,
    '@/lib/coupon-redeem': couponRedeem,
    '@/lib/coupon-admin': admin,
  })
}

function loadRoute(path, { session = {}, rpc = async () => ({ data: { ok: true }, error: null }), extra = {} } = {}) {
  const calls = []
  const route = load(path, {
    'next/server': json,
    ...adminGuardMocks(session),
    '@/lib/admin-request-meta': { adminRequestMeta: () => ({ ip: null, user_agent: null }) },
    '@/lib/coupon-admin': admin,
    '@/lib/coupon-content': content,
    '@/lib/coupon-admin-server': serverModule(rpc, calls),
    ...extra,
  })
  return { route, calls }
}
const post = (route, body, params = { id: COUPON }) => route.POST({ json: async () => body, headers: new Headers() }, { params: Promise.resolve(params) })

// ---------------------------------------------------------------------------------------------------------------
// 예외 이름 → 한글 표
// ---------------------------------------------------------------------------------------------------------------
// 정상 경로로 나오지 않는 코드 오류(보호 트리거·받기 이중 안전)는 일반 안내(500)로 둔다.
const INTERNAL = new Set(['COUPON_CODE_APPEND_ONLY', 'COUPON_DISTRIBUTION_APPEND_ONLY', 'COUPON_REDEMPTION_APPEND_ONLY', 'COUPON_APPEND_ONLY', 'COUPON_CODE_STATE_CHANGED'])

test('route 예외 → 한글 표: M2 의 RAISE 이름(내부 보호 트리거 제외)과 계획 5-0 예외 이름(쓰지 않는 SELF_TARGET 제외)이 모두 같다', () => {
  const raised = new Set([...M2.matchAll(/RAISE EXCEPTION '(COUPON_[A-Z_]+)/g)].map((match) => match[1]).filter((name) => !INTERNAL.has(name)))
  assert.deepEqual(Object.keys(admin.COUPON_ADMIN_ERRORS).sort(), [...raised].sort())
  const planned = PLAN.match(/\*\*예외 이름\*\*\(관리자 함수, RAISE\): ([^\n]+)/)[1]
  const plannedNames = new Set([...planned.matchAll(/`(COUPON_[A-Z_]+)`/g)].map((match) => match[1]))
  plannedNames.delete('COUPON_SELF_TARGET')
  for (const name of plannedNames) assert.ok(name in admin.COUPON_ADMIN_ERRORS, name)
  for (const [name, [status]] of Object.entries(admin.COUPON_ADMIN_ERRORS)) assert.ok([400, 403, 404, 409, 500].includes(status), name)
})

test('예외 글의 숫자(limit·remaining·available)를 안내에 넣고, 모르는 예외는 null', () => {
  assert.deepEqual(admin.describeCouponAdminError('COUPON_STAFF_DAILY_LIMIT remaining=20000'), {
    status: 403, code: 'COUPON_STAFF_DAILY_LIMIT', error: '오늘 직원 쿠폰 내보내기 상한을 넘습니다. 오늘 남은 양: 20,000 크레딧. 대표 관리자에게 요청해 주세요.',
  })
  assert.match(admin.describeCouponAdminError('COUPON_CODES_NOT_ENOUGH available=2').error, /2개뿐/)
  assert.match(admin.describeCouponAdminError('COUPON_CREDITS_OVER_LIMIT limit=10000').error, /10,000 크레딧 이하/)
  assert.equal(admin.describeCouponAdminError('COUPON_ASSIGNMENT_REVISION_CONFLICT revision=3').status, 409)
  assert.equal(admin.describeCouponAdminError('COUPON_CODE_APPEND_ONLY'), null)
  assert.equal(admin.describeCouponAdminError('timeout'), null)
})

// ---------------------------------------------------------------------------------------------------------------
// 상한 설정 규칙(화면·route 검사 = DB coupon_policy_valid 범위)
// ---------------------------------------------------------------------------------------------------------------
test('상한 설정: M2 처음 값을 그대로 읽고, 키가 하나라도 다르면 null, 범위 검사는 DB 와 같다', () => {
  const initial = JSON.parse(M2.match(/'coupon_policy',\n {2}'(\{[^']+\})'::jsonb/)[1])
  assert.deepEqual(admin.parseCouponPolicy(initial), initial)
  assert.equal(admin.parseCouponPolicy({ ...initial, extra: 1 }), null)
  assert.equal(admin.parseCouponPolicy({ ...initial, redeemEnabled: 'true' }), null)
  assert.equal(admin.parseCouponPolicy({ ...initial, failLimit: 0 }), null)
  const numbers = Object.fromEntries(admin.COUPON_POLICY_NUMBER_KEYS.map((key) => [key, initial[key]]))
  assert.deepEqual(admin.validateCouponPolicyInput(numbers), [])
  assert.equal(admin.validateCouponPolicyInput({ ...numbers, maxValidityDays: 301, defaultValidityDays: 30 }).length, 1)
  assert.equal(admin.validateCouponPolicyInput({ ...numbers, defaultValidityDays: 91 }).length, 1)
  assert.equal(admin.validateCouponPolicyInput({ ...numbers, maxCreditsPerRedemption: 2000000 }).length, 1)
  assert.equal(admin.validateCouponPolicyInput({ ...numbers, revokeBatchSize: 2001 }).length, 1)
  assert.equal(admin.validateCouponPolicyInput({ ...numbers, failWindowMinutes: 1.5 }).length, 1)
})

// ---------------------------------------------------------------------------------------------------------------
// 담당(배정) — 2026-12-03 대표 답 Q5
// ---------------------------------------------------------------------------------------------------------------
test('담당(배정) 규칙: 세 가지 중 하나, 이름 1~40자·줄바꿈 금지, 표시는 로그인 ID, [담당 바꾸기]는 실행자 본인(distribute)·manage(대표 포함)만', () => {
  assert.deepEqual(admin.couponAssigneeRpcArgs(null), { p_assignee_admin_id: null, p_assignee_name: null })
  assert.deepEqual(admin.couponAssigneeRpcArgs({ type: 'admin', adminId: ACTOR }), { p_assignee_admin_id: ACTOR, p_assignee_name: null })
  assert.deepEqual(admin.couponAssigneeRpcArgs({ type: 'name', name: '  김담당 ' }), { p_assignee_admin_id: null, p_assignee_name: '김담당' })
  assert.equal(admin.couponAssigneeNameProblem('가'.repeat(40)), null)
  assert.match(admin.couponAssigneeNameProblem('가'.repeat(41)), /40자/)
  assert.match(admin.couponAssigneeNameProblem('이름\n둘'), /줄바꿈/)
  assert.match(admin.couponAssigneeNameProblem('   '), /적어 주세요/)
  assert.equal(admin.COUPON_ASSIGNEE_NAME_MAX, 40)
  assert.equal(admin.couponAssigneeLabel({ adminLogin: 'cs01@admin.summersun.local', name: null }), 'cs01')
  // 관리자 도메인이 아닌 계정(대표 이메일 로그인)은 이메일 전체 — 기존 extractAdminLoginId 규칙(Q5 근거)
  assert.equal(admin.couponAssigneeLabel({ adminLogin: 'owner@example.com' }), 'owner@example.com')
  assert.equal(admin.couponAssigneeLabel({ name: '홍길동' }), '홍길동')
  assert.equal(admin.couponAssigneeLabel(null), null)
  const can = (over) => admin.canChangeCouponAssignee({ actorId: ACTOR, viewerId: ACTOR, canDistribute: false, canManage: false, ...over })
  assert.equal(can({ canDistribute: true }), true, '실행자 본인 + distribute')
  assert.equal(can({ canDistribute: true, viewerId: MEMBER_A }), false, '남의 배포는 distribute 만으로 못 바꿈(배정된 관리자여도)')
  assert.equal(can({ canManage: true, viewerId: MEMBER_A }), true, 'manage(대표 포함)')
  assert.equal(can({}), false, '실행자 본인이어도 distribute 가 없으면')
})

test('가져가기 route: distribute 가드, 담당 인자 2개를 넘기고 번호 원문은 이 응답에서만, 같은 키 재요청은 원문 없이', async () => {
  const taken = loadRoute('src/app/api/admin/coupons/[id]/take/route.ts', {
    rpc: async () => ({ data: { ok: true, distribution_id: DIST, count: 1, codes: [{ id: 'c1', code: 'ABCD-EFGH-JKMN' }], assignee: null }, error: null }),
  })
  const ok = await post(taken.route, { count: 1, note: '설명회', assignee: { type: 'name', name: ' 홍길동 ' }, idempotencyKey: KEY })
  assert.equal(ok.status, 200)
  assert.deepEqual(ok.body.codes, [{ id: 'c1', code: 'ABCD-EFGH-JKMN' }])
  assert.deepEqual(taken.calls, [['take_coupon_codes', {
    p_actor: ACTOR, p_coupon_id: COUPON, p_count: 1, p_note: '설명회', p_assignee_admin_id: null, p_assignee_name: '홍길동',
    p_operation_key: `coupon_take:${KEY}`, p_request_meta: { ip: null, user_agent: null },
  }]])

  const replay = loadRoute('src/app/api/admin/coupons/[id]/take/route.ts', { rpc: async () => ({ data: { ok: true, already: true, distribution_id: DIST, count: 1 }, error: null }) })
  const again = await post(replay.route, { count: 1, note: '설명회', assignee: null, idempotencyKey: KEY })
  assert.deepEqual([again.body.already, again.body.distributionId, again.body.codes], [true, DIST, []])

  // 계정과 이름을 함께, 41자 이름, 메모 없음 → 함수를 부르지 않는다
  for (const body of [
    { count: 1, note: 'x', assignee: { type: 'admin', adminId: ACTOR, name: 'a' }, idempotencyKey: KEY },
    { count: 1, note: 'x', assignee: { type: 'name', name: '가'.repeat(41) }, idempotencyKey: KEY },
    { count: 1, note: ' ', assignee: null, idempotencyKey: KEY },
  ]) {
    const bad = loadRoute('src/app/api/admin/coupons/[id]/take/route.ts')
    assert.equal((await post(bad.route, body)).status, 400, JSON.stringify(body))
    assert.equal(bad.calls.length, 0)
  }
  // manage 만 있는 직원은 가져가지 못한다(역할 분리)
  const manager = loadRoute('src/app/api/admin/coupons/[id]/take/route.ts', { session: { role: 'staff', grants: [grant('members.view'), grant('coupons.view'), grant('coupons.manage')] } })
  assert.equal((await post(manager.route, { count: 1, note: 'x', assignee: null, idempotencyKey: KEY })).status, 403)
  assert.equal(manager.calls.length, 0)
  // DB 거절은 한글 안내로
  const limited = loadRoute('src/app/api/admin/coupons/[id]/take/route.ts', { rpc: async () => ({ data: null, error: { message: 'COUPON_STAFF_DAILY_LIMIT remaining=0' } }) })
  const refused = await post(limited.route, { count: 1, note: 'x', assignee: null, idempotencyKey: KEY })
  assert.deepEqual([refused.status, refused.body.code], [403, 'COUPON_STAFF_DAILY_LIMIT'])
  assert.match(read('src/app/api/admin/coupons/[id]/take/route.ts'), /'Cache-Control': 'no-store'/)
})

test('담당 바꾸기 route: distribute 또는 manage 가드, 판 번호·담당·선택 사유를 넘기고 실행자 판정은 DB', async () => {
  const changed = loadRoute('src/app/api/admin/coupons/[id]/distributions/[distributionId]/assignee/route.ts', {
    session: { role: 'staff', grants: [grant('members.view'), grant('coupons.view'), grant('coupons.distribute')] },
    rpc: async () => ({ data: { ok: true, revision: 2 }, error: null }),
  })
  const ok = await post(changed.route, { expectedRevision: 1, assignee: { type: 'admin', adminId: MEMBER_A } }, { id: COUPON, distributionId: DIST })
  assert.equal(ok.status, 200)
  assert.deepEqual(changed.calls[0], ['set_coupon_distribution_assignee', {
    p_actor: ACTOR, p_distribution_id: DIST, p_expected_revision: 1, p_assignee_admin_id: MEMBER_A, p_assignee_name: null, p_reason: null,
    p_request_meta: { ip: null, user_agent: null },
  }])
  const conflict = loadRoute('src/app/api/admin/coupons/[id]/distributions/[distributionId]/assignee/route.ts', {
    rpc: async () => ({ data: null, error: { message: 'COUPON_ASSIGNMENT_REVISION_CONFLICT revision=2' } }),
  })
  const refused = await post(conflict.route, { expectedRevision: 1, assignee: null, reason: '담당 교체' }, { id: COUPON, distributionId: DIST })
  assert.deepEqual([refused.status, refused.body.code, refused.body.error], [409, 'COUPON_ASSIGNMENT_REVISION_CONFLICT', '다른 관리자가 먼저 바꿨어요 — 새로 고친 값을 확인해 주세요.'])
  const viewOnly = loadRoute('src/app/api/admin/coupons/[id]/distributions/[distributionId]/assignee/route.ts', { session: { role: 'staff', grants: [grant('members.view'), grant('coupons.view')] } })
  assert.equal((await post(viewOnly.route, { expectedRevision: 0, assignee: null }, { id: COUPON, distributionId: DIST })).status, 403)
})

test('회수 route: 커밋 뒤 회원별 회수량으로 creditRevoked 알림과 잔액 점검, 같은 키 재요청(already)이면 다시 보내지 않음', async () => {
  const sent = []
  const checked = []
  const extra = {
    '@/lib/member-notifications-server': {
      sendMemberNotification: async (request) => { sent.push(request); return { status: 'sent' } },
      notificationFailed: (result) => result.status === 'failed',
    },
    '@/lib/credits': { reportCreditBalanceAfterMutation: async (userId, context) => { checked.push([userId, context]) } },
  }
  const result = { ok: true, revocation_id: 'r1', revoked: 1500, unrecoverable: 500, expired: 0, redemptions: 2, partial: true, remaining: 3,
    affected: [{ userId: MEMBER_A, revoked: 1000 }, { userId: MEMBER_B, revoked: 500 }] }
  const revoke = loadRoute('src/app/api/admin/coupons/[id]/revoke/route.ts', { rpc: async () => ({ data: result, error: null }), extra })
  const ok = await post(revoke.route, { redemptionId: null, reason: '이벤트 대상 아님', idempotencyKey: KEY })
  assert.equal(ok.status, 200)
  assert.deepEqual([ok.body.partial, ok.body.remaining, ok.body.members], [true, 3, 2])
  assert.deepEqual(sent.map((item) => [item.kind, item.userId, item.values['{수량}'], item.values['{사유}']]), [
    ['creditRevoked', MEMBER_A, 1000, '이벤트 대상 아님'],
    ['creditRevoked', MEMBER_B, 500, '이벤트 대상 아님'],
  ])
  assert.deepEqual(checked, [[MEMBER_A, 'Coupon revoke'], [MEMBER_B, 'Coupon revoke']])
  assert.equal(revoke.calls[0][1].p_operation_key, `coupon_revoke:${KEY}`)

  sent.length = 0
  checked.length = 0
  const replay = loadRoute('src/app/api/admin/coupons/[id]/revoke/route.ts', { rpc: async () => ({ data: { ...result, already: true }, error: null }), extra })
  assert.equal((await post(replay.route, { redemptionId: null, reason: 'x', idempotencyKey: KEY })).status, 200)
  assert.deepEqual([sent.length, checked.length], [0, 0])

  const active = loadRoute('src/app/api/admin/coupons/[id]/revoke/route.ts', { rpc: async () => ({ data: null, error: { message: 'COUPON_NOT_ACTIVE' } }), extra })
  assert.equal((await post(active.route, { redemptionId: null, reason: 'x', idempotencyKey: KEY })).status, 409)
  assert.equal(sent.length, 0)
})

test('상한 설정 route: coupons.limits.manage(대표 통과)·키 12개만·범위 검사 뒤 판 번호·사유를 넘긴다', async () => {
  const initial = JSON.parse(M2.match(/'coupon_policy',\n {2}'(\{[^']+\})'::jsonb/)[1])
  const { version, ...value } = initial
  const limits = loadRoute('src/app/api/admin/coupons/policy/route.ts', {
    session: { role: 'staff', grants: [grant('members.view'), grant('coupons.view'), grant('coupons.limits.manage')] },
    rpc: async () => ({ data: { ok: true, version: version + 1 }, error: null }),
  })
  const ok = await limits.route.PUT({ json: async () => ({ expectedVersion: version, value: { ...value, staffDailyTotalCredits: 60000 }, reason: '행사' }), headers: new Headers() })
  assert.equal(ok.status, 200)
  assert.equal(limits.calls[0][0], 'set_coupon_policy')
  assert.deepEqual([limits.calls[0][1].p_expected_version, limits.calls[0][1].p_value.staffDailyTotalCredits, limits.calls[0][1].p_reason], [version, 60000, '행사'])
  const manager = loadRoute('src/app/api/admin/coupons/policy/route.ts', { session: { role: 'staff', grants: [grant('members.view'), grant('coupons.view'), grant('coupons.manage')] } })
  assert.equal((await manager.route.PUT({ json: async () => ({ expectedVersion: version, value, reason: 'x' }), headers: new Headers() })).status, 403)
  for (const body of [{ expectedVersion: version, value: { ...value, extra: 1 }, reason: 'x' }, { expectedVersion: version, value: { ...value, maxValidityDays: 301 }, reason: 'x' }, { expectedVersion: version, value, reason: ' ' }]) {
    const bad = loadRoute('src/app/api/admin/coupons/policy/route.ts')
    assert.equal((await bad.route.PUT({ json: async () => body, headers: new Headers() })).status, 400)
    assert.equal(bad.calls.length, 0)
  }
})

// ---------------------------------------------------------------------------------------------------------------
// 화면 원문 계약
// ---------------------------------------------------------------------------------------------------------------
const DETAIL = 'src/app/(admin)/admin/coupons/[id]'
const detailClient = read(`${DETAIL}/coupon-detail-client.tsx`)
const detailPage = read(`${DETAIL}/page.tsx`)

test('번호 표는 어느 코드도 직접 읽지 않고, 배포 기록은 list_coupon_distributions·회수 대화상자는 미리보기 route 를 쓴다', () => {
  for (const file of walk('src')) assert.doesNotMatch(read(file), /from\(['"]coupon_codes['"]\)/, file)
  const server = read('src/lib/coupon-admin-server.ts')
  assert.match(server, /rpc\('list_coupon_distributions'/)
  assert.match(server, /rpc\('list_coupon_codes'/)
  assert.match(server, /rpc\('get_coupon_detail'/)
  assert.match(read(`${DETAIL}/coupon-revoke-dialog.tsx`), /fetch\(`\/api\/admin\/coupons\/\$\{couponId\}\/revoke\/preview\$\{query\}`/)
  assert.match(read('src/app/api/admin/coupons/[id]/revoke/preview/route.ts'), /callCouponAdminRpc\('preview_coupon_revoke'/)
})

test('담당 배정 화면: 세 가지 칸·40자·개인정보 안내·표시용 안내, 목록은 distribute/manage 일 때만, 표마다 담당(배정)·가져간 계정(로그인 ID) 두 열', () => {
  const fields = read(`${DETAIL}/coupon-assignee-fields.tsx`)
  for (const label of ['지정 안 함', '관리자 계정', '이름 직접 입력']) assert.ok(fields.includes(`'${label}'`), label)
  assert.match(fields, /maxLength=\{COUPON_ASSIGNEE_NAME_MAX\}/)
  assert.ok(fields.includes('이름·별칭만 적어 주세요 — 전화번호·계좌 같은 개인정보는 적지 마세요.'))
  assert.ok(fields.includes('담당은 표시용이에요 — 번호를 다시 볼 수 있는 사람은 가져간 계정뿐이에요.'))
  assert.match(detailPage, /const assigneeOptions = detail\.kind === 'single_use' && \(canDistribute \|\| canManage\)\s*\? await listCouponAssigneeOptions\(\)/)
  assert.match(read('src/lib/coupon-admin-server.ts'), /\.eq\('is_admin', true\)\s*\.is\('withdrawn_at', null\)/)
  // 번호 목록·사용 기록·배포 기록 세 표 모두 두 열
  assert.equal(detailClient.match(/header: '담당\(배정\)'/g).length, 3)
  assert.equal(detailClient.match(/header: '가져간 계정\(로그인 ID\)'/g).length, 3)
  // [담당 바꾸기] 는 실행자 본인·manage·대표에게만(배정된 관리자라는 것만으로는 보이지 않음)
  assert.match(detailClient, /canChangeCouponAssignee\(\{ actorId: row\.actorId, viewerId, canDistribute, canManage \}\) \? \(\s*<Button[^>]*onClick=\{\(\) => setAssigneeTarget\(row\)\}>담당 바꾸기<\/Button>/)
  assert.equal(detailClient.match(/setAssigneeTarget\(row\)/g).length, 1)
  // 담당이 바뀌면 이력(전→후)이 행 안에 보인다
  assert.match(detailClient, /\{item\.before \?\? '미지정'\} → \{item\.after \?\? '미지정'\}/)
})

test('사용 기록 탭: 열람 기록(coupons.redemptions)을 먼저 남기고 실패하면 이메일을 가린다', () => {
  const at = detailPage.indexOf("screen: 'coupons.redemptions'")
  assert.ok(at > 0)
  assert.ok(detailPage.indexOf('listCouponRedemptionsForAdmin(') < at)
  assert.match(detailPage, /result && !logged \? \{ \.\.\.result, rows: result\.rows\.map\(\(row\) => \(\{ \.\.\.row, email: null \}\)\) \} : result/)
})

test('5회차 minor: 직원은 회원당 1번 칸을 끌 수 없고(이유 한 줄), 회수가 끝나지 않으면 재개를 막고, 대표가 멈춘 쿠폰은 재개 대신 안내', () => {
  const create = read('src/app/(admin)/admin/coupons/create-coupon-dialog.tsx')
  assert.match(create, /<Checkbox\s+id="coupon-one-per-member"[\s\S]*?disabled=\{!isOwner\}/)
  assert.ok(create.includes('이 칸을 끄는 것은 대표 관리자만 할 수 있습니다'))
  assert.match(detailClient, /disabled=\{busy \|\| backlogBlocksResume\}>재개<\/Button>/)
  assert.match(detailClient, /const backlogBlocksResume = revokeBacklog !== null && revokeBacklog > 0/)
  assert.match(detailPage, /const revokeBacklog = canManage \? await readCouponRevokeBacklog\(id\) : 0/)
  assert.match(detailClient, /const ownerStopped = detail\.status === 'paused' && detail\.statusChangedByOwner && !isOwner/)
  assert.ok(detailClient.includes('대표가 중지한 쿠폰 — 재개는 대표만 할 수 있어요.'))
  // 쿠폰 전체 회수는 중지 상태에서만(DB 도 COUPON_NOT_ACTIVE)
  assert.match(detailClient, /setRevokeTarget\(\{ redemptionId: null, label: '쿠폰 전체' \}\)\}\s*disabled=\{detail\.status === 'active' \|\| busy\}/)
  // 회수 사유는 회원 알림에 그대로 보인다는 안내
  assert.ok(read(`${DETAIL}/coupon-revoke-dialog.tsx`).includes('적은 사유는 회원 알림에 그대로 보여요 — 내부 판단(예: 유출 의심)은 쓰지 마세요.'))
})

test('메뉴 아이콘은 크레딧 관리(coins)와 다르고, 설정 화면의 직원 저장 안내와 상한·충전 환불 관계 안내가 있다', () => {
  const sidebar = read('src/lib/admin-sidebar.ts')
  assert.match(sidebar, /\{ name: '쿠폰', href: '\/admin\/coupons', icon: 'ticket' \}/)
  const settings = read('src/app/(admin)/admin/coupons/settings/coupon-settings-client.tsx')
  assert.match(settings, /\{!isOwner \? <AdminNotice kind="warning">저장하면 대표에게 알림이 가요/)
  assert.ok(settings.includes('충전 환불 일수를 늘리기 전에 이 값을 먼저 낮추세요'))
})
