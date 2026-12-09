import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync, readdirSync } from 'node:fs'
import { load, NextResponse } from './helpers/market-images-harness.mjs'

// 32번 묶음(연간 회원권) 코드 2차 P5: 관리자 회원권 화면(상품·설정·회원 문구·목록), 판매 보고서 '회원권' 구역, 관리자 계정 삭제 막기(㉖).
// 기준: M2(20270102101000_market_pass_core.sql)·M3(20270102102000_market_pass_payment_hooks.sql)의 함수 이름·인자·반환 키·오류 코드.
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const M2 = read('supabase/migrations/20270102101000_market_pass_core.sql')
const M3 = read('supabase/migrations/20270102102000_market_pass_payment_hooks.sql')
const PASSES_DIR = 'src/app/(admin)/admin/passes'
const P5_SCREEN_FILES = [
  `${PASSES_DIR}/page.tsx`,
  ...readdirSync(new URL(`../${PASSES_DIR}/_components`, import.meta.url))
    .filter((name) => name.startsWith('pass-') && name.endsWith('-tab.tsx'))
    .map((name) => `${PASSES_DIR}/_components/${name}`),
]
const ROUTES = {
  product: 'src/app/api/admin/passes/products/[productId]/route.ts',
  productCreate: 'src/app/api/admin/passes/products/route.ts',
  policy: 'src/app/api/admin/passes/policy/route.ts',
  content: 'src/app/api/admin/passes/content/route.ts',
}

const marketPass = load('src/lib/market-pass.ts')
const content = load('src/lib/market-pass-content.ts', { '@/lib/market-pass': marketPass })
const adminFormat = load('src/lib/admin-format.ts')
const passAdmin = load('src/lib/market-pass-admin.ts', { '@/lib/admin-format': adminFormat, '@/lib/market-pass-content': content })

const functionBody = (sql, name) => {
  const start = sql.indexOf(`CREATE OR REPLACE FUNCTION public.${name}(`)
  assert.ok(start >= 0, `${name} 정의`)
  const end = sql.indexOf(`$fn_${name}$;`, start)
  return sql.slice(start, end)
}
const functionParams = (sql, name) => {
  const head = functionBody(sql, name).match(/FUNCTION public\.\w+\(([^)]*)\)/)[1]
  return head.split(',').map((part) => part.trim().split(/\s+/)[0])
}

// ---------------------------------------------------------------------------------------------------------------
// 회원 문구 탭: 편집 칸 = F 키 목록, 저장 값 만들기
// ---------------------------------------------------------------------------------------------------------------
test('문구 편집 칸 = F 의 MARKET_PASS_CONTENT_KEYS 전부(묶음 이름표 빠짐없이), 화면은 같은 목록으로 칸을 만든다', () => {
  const expected = content.MARKET_PASS_CONTENT_GROUPS.flatMap((group) => content.MARKET_PASS_CONTENT_KEYS[group].map((key) => `${group}.${key}`))
  assert.deepEqual(passAdmin.MARKET_PASS_CONTENT_PATHS, expected)
  assert.deepEqual(Object.keys(passAdmin.MARKET_PASS_CONTENT_GROUP_ADMIN_LABELS).sort(), [...content.MARKET_PASS_CONTENT_GROUPS].sort())
  const tab = read(`${PASSES_DIR}/_components/pass-content-tab.tsx`)
  assert.match(tab, /MARKET_PASS_CONTENT_GROUPS\.map\(\(group\) =>/)
  assert.match(tab, /MARKET_PASS_CONTENT_KEYS\[group\]/)
  assert.match(tab, /expectedVersion: content\.version/, '저장 때 판 번호를 넘긴다')
  assert.match(tab, /href="\/admin\/notifications"/, '알림 문구는 알림 화면 링크')
  assert.match(tab, /\{'\{과목\}'\}으로 쓰세요/, '과목 이름은 {과목} 안내')
})

test('저장 값 만들기: 중첩 묶음(checkout.errors 등), 빈 글·빈 목록은 넣지 않음, 모르는 칸은 거절, 다시 읽으면 같은 글', () => {
  const texts = Object.fromEntries(passAdmin.MARKET_PASS_CONTENT_PATHS
    .filter((path) => !passAdmin.isMarketPassContentListPath(path))
    .map((path, index) => [path, `글 ${index} {과목}`]))
  texts['passesPage.title'] = '   '
  const lists = { 'passesPage.cautions': ['하나', ' ', '둘 '], 'checkout.checkoutItems': [] }
  const built = passAdmin.buildMarketPassContentValue({ texts, lists })
  assert.equal(built.ok, true)
  assert.equal(built.value.checkout.errors.PASS_PRICE_CHANGED, texts['checkout.errors.PASS_PRICE_CHANGED'])
  assert.equal(built.value.mypage.refundWithdrawErrors.PASS_REFUND_WITHDRAW_NOT_FOUND, texts['mypage.refundWithdrawErrors.PASS_REFUND_WITHDRAW_NOT_FOUND'])
  assert.equal(built.value.common.statusLabels.active, texts['common.statusLabels.active'])
  assert.equal('title' in built.value.passesPage, false, '빈 글은 키 없음')
  assert.deepEqual(built.value.passesPage.cautions, ['하나', '둘'])
  assert.equal('checkoutItems' in built.value.checkout, false, '빈 목록은 키 없음')
  assert.equal('version' in built.value, false, '판 번호는 DB 함수가 붙인다')

  const parsed = content.parseMarketPassContent({ ...built.value, version: 3 })
  assert.equal(Object.keys(parsed.texts).length, Object.keys(texts).length - 1)
  assert.equal(parsed.texts['result.completed'], texts['result.completed'])

  assert.equal(passAdmin.buildMarketPassContentValue({ texts: { 'passesPage.unknown': 'x' }, lists: {} }).ok, false)
  assert.equal(passAdmin.buildMarketPassContentValue({ texts: { 'passesPage.cautions': 'x' }, lists: {} }).ok, false, '목록 칸을 글로 보내면 거절')
  assert.equal(passAdmin.buildMarketPassContentValue({ texts: {}, lists: { 'passesPage.title': ['x'] } }).ok, false, '글 칸을 목록으로 보내면 거절')
})

function loadContentRoute({ owner, currentEmail }) {
  const calls = []
  const route = load(ROUTES.content, {
    'next/server': { NextResponse },
    '@/lib/admin-permissions': { hasAdminPermission: (access, requirement) => requirement === 'owner' && access.owner === true },
    '@/lib/admin-permissions-server': { requireAdminApiPermission: async (requirement) => { calls.push({ guard: requirement }); return { access: { userId: 'actor-1', owner } } } },
    '@/lib/admin-request-meta': { adminRequestMeta: () => ({ ip: 'test' }) },
    '@/lib/market-pass-admin': passAdmin,
    '@/lib/market-pass-admin-server': {
      callMarketPassAdminRpc: async (fn, params) => { calls.push({ fn, params }); return { ok: true, version: params.p_expected_version + 1 } },
      marketPassAdminFailure: () => ({ status: 500, body: { error: 'x' } }),
      readMarketPassContentEmailGroup: async () => currentEmail,
    },
  })
  return { route, calls }
}

const contentRequest = (body) => new Request('http://localhost/api/admin/passes/content', { method: 'PUT', body: JSON.stringify(body) })

test('문구 route: passes.manage, 판 번호 그대로 넘김, 대표가 아니면 email 묶음은 지금 값 그대로(보낸 값 무시), 대표면 보낸 값', async () => {
  const body = { expectedVersion: 4, texts: { 'passesPage.title': '제목', 'email.subject': '바꾼 제목' }, lists: {} }
  const staff = loadContentRoute({ owner: false, currentEmail: { subject: '원래 제목', extra: 'raw' } })
  const response = await staff.route.PUT(contentRequest(body))
  assert.equal(response.status, 200)
  const rpc = staff.calls.find((call) => call.fn)
  assert.equal(staff.calls[0].guard, 'passes.manage')
  assert.equal(rpc.fn, 'save_market_pass_content')
  assert.deepEqual(Object.keys(rpc.params).sort(), ['p_actor', 'p_expected_version', 'p_request_meta', 'p_value'])
  assert.equal(rpc.params.p_expected_version, 4)
  assert.deepEqual(rpc.params.p_value.email, { subject: '원래 제목', extra: 'raw' }, '직원: email 은 저장된 원래 값')
  assert.equal(rpc.params.p_value.passesPage.title, '제목')

  const staffNoEmail = loadContentRoute({ owner: false, currentEmail: undefined })
  await staffNoEmail.route.PUT(contentRequest(body))
  assert.equal('email' in staffNoEmail.calls.find((call) => call.fn).params.p_value, false, '직원: 원래 email 이 없으면 넣지 않음')

  const owner = loadContentRoute({ owner: true, currentEmail: { subject: '원래 제목' } })
  await owner.route.PUT(contentRequest(body))
  assert.deepEqual(owner.calls.find((call) => call.fn).params.p_value.email, { subject: '바꾼 제목' }, '대표: 보낸 값')

  const bad = loadContentRoute({ owner: true })
  assert.equal((await bad.route.PUT(contentRequest({ expectedVersion: 4, texts: { 'nope.key': 'x' }, lists: {} }))).status, 400)
  assert.equal(bad.calls.some((call) => call.fn), false)
})

// ---------------------------------------------------------------------------------------------------------------
// route 4개: 가드·DB 함수 인자·D7(새 과목 행)
// ---------------------------------------------------------------------------------------------------------------
test('route 4개: 모두 passes.manage 가드, 부르는 DB 함수의 인자 이름 = M2 정의, 쓰기는 DB 함수로만', () => {
  const expectations = {
    product: ['PUT', 'save_market_pass_product'],
    productCreate: ['POST', 'save_market_pass_product'],
    policy: ['PUT', 'save_market_pass_policy'],
    content: ['PUT', 'save_market_pass_content'],
  }
  for (const [name, [method, fn]] of Object.entries(expectations)) {
    const source = read(ROUTES[name])
    assert.match(source, new RegExp(`export async function ${method}\\(`), name)
    assert.equal((source.match(/export async function (GET|POST|PUT|PATCH|DELETE)\(/g) ?? []).length, 1, `${name}: 핸들러 하나`)
    assert.match(source, /const guard = await requireAdminApiPermission\('passes\.manage'\)/, name)
    const call = source.match(new RegExp(`callMarketPassAdminRpc\\('${fn}', \\{([\\s\\S]+?)\\n    \\}\\)`))
    assert.ok(call, `${name}: ${fn} 호출`)
    const keys = [...call[1].matchAll(/(p_[a-z_]+):/g)].map((match) => match[1]).sort()
    assert.deepEqual(keys, [...functionParams(M2, fn)].sort(), `${name}: ${fn} 인자`)
    assert.doesNotMatch(source, /\.from\(|\.update\(|\.insert\(/, `${name}: 표 직접 쓰기 없음`)
  }
})

test('D7: save_market_pass_product 는 p_product_id NULL 이면 새 행 → POST route 는 p_product_id: null, 화면은 사이트 과목 확장 안내', () => {
  const body = functionBody(M2, 'save_market_pass_product')
  assert.match(body, /IF p_product_id IS NULL THEN\s+INSERT INTO public\.market_pass_products/)
  const create = read(ROUTES.productCreate)
  assert.match(create, /p_product_id: null,\s+p_expected_revision: null,/)
  assert.doesNotMatch(read(ROUTES.product).match(/const BodySchema = [\s\S]+?\n\}\)\n/)[0], /workspaceSubject/, '편집 route 는 과목 코드를 받지 않는다(.strict)')
  assert.match(read(`${PASSES_DIR}/_components/pass-products-tab.tsx`), /새 과목 자료를 팔려면 사이트 과목 확장이 먼저 필요해요/)
})

test('저장 함수의 거절 코드는 모두 관리자 안내가 있다(날 코드를 보이지 않음)', () => {
  const codes = new Set()
  for (const fn of ['save_market_pass_product', 'save_market_pass_policy', 'save_market_pass_content']) {
    for (const match of functionBody(M2, fn).matchAll(/'code', (?:CASE WHEN [^']+'[^']+' THEN )?'(PASS_[A-Z_]+)'(?: ELSE '(PASS_[A-Z_]+)' END)?/g)) {
      codes.add(match[1])
      if (match[2]) codes.add(match[2])
    }
  }
  assert.ok(codes.size >= 20, `코드 ${codes.size}개`)
  for (const code of codes) assert.ok(passAdmin.MARKET_PASS_ADMIN_ERROR_CODES.includes(code), code)
  assert.match(passAdmin.describeMarketPassAdminError('PASS_PRODUCT_PRICE_ABOVE_MAX', { maxPriceWon: 300000 }).error, /300,000원/, '숫자는 DB 가 돌려준 값')
  assert.equal(passAdmin.describeMarketPassAdminError('PASS_POLICY_OWNER_ONLY').status, 403)
  assert.equal(passAdmin.describeMarketPassAdminError('PASS_CONTENT_VERSION_CONFLICT').status, 409)
  assert.equal(passAdmin.describeMarketPassAdminError('PASS_UNKNOWN'), null)
})

// ---------------------------------------------------------------------------------------------------------------
// ⑪ 화면 코드에 일수·금액 숫자 없음, 대표 전용 입력은 대표에게만
// ---------------------------------------------------------------------------------------------------------------
test('⑪ 관리자 회원권 화면 코드에 영업일·일수·금액 숫자가 없다(모두 DB 설정·상품 값)', () => {
  assert.ok(P5_SCREEN_FILES.length >= 5)
  for (const file of P5_SCREEN_FILES) {
    const source = read(file)
      .replace(/\/\/[^\n]*/g, '')
      .replace(/className="[^"]*"/g, '')
      .replace(/minWidth=\{\d+\}/g, '')
      .replace(/rows=\{[^}]*\}/g, '')
    assert.doesNotMatch(source, /영업일/, file)
    // '판매 중 · 대상 0개'(계획 11-5 경고 글)의 0 은 설정 값이 아니다
    assert.doesNotMatch(source, /[1-9]\d*\s*(일|원|개|시간)/, `${file}: 숫자 + 단위 글자`)
    assert.doesNotMatch(source, /\b\d{2,}\b/, `${file}: 두 자리 이상 숫자`)
    assert.doesNotMatch(source, /\bconfirm\(|\balert\(|\badminAction\b|toLocaleString\(/, `${file}: 관리자 kit 래칫`)
  }
  // 범위 숫자는 화면·규칙 파일 어디에도 두지 않는다(DB 함수가 판정)
  const rules = read('src/lib/market-pass-admin.ts').replace(/\/\/[^\n]*/g, '')
  assert.doesNotMatch(rules, /\b(30|7|365|3650|1000|300000|10000000)\b/)
})

test('대표 전용 값(가격 상한·회원 공개·이메일 켜기·이메일 문구)은 대표에게만 입력, 환불 일수는 읽기 전용', () => {
  const settings = read(`${PASSES_DIR}/_components/pass-settings-tab.tsx`)
  assert.match(settings, /\{editing && isOwner \? \(\s*<Input id="pass-policy-max"/, '가격 상한 입력은 대표만')
  assert.match(settings, /\{isOwner \? \(\s*<div className="space-y-2">\s*\{ownerSwitch\('openToMembers'/, '회원 공개 스위치는 대표만')
  assert.match(settings, /ownerSwitch\(\s*'emailEnabled'/)
  assert.match(settings, /const value = isOwner\s*\? \{ dailyDownloadLimit, reminderDaysBefore: reminderDays, maxPriceWon, openToMembers: current\.openToMembers, emailEnabled: current\.emailEnabled \}\s*: \{ dailyDownloadLimit, reminderDaysBefore: reminderDays \}/, '직원은 대표 전용 키를 보내지 않음')
  assert.match(settings, /페이앱·카드사 결제 한도를 확인하지 않았으면 결제가 실패할 수 있어요/, '상한 올릴 때 확인 창')
  assert.match(settings, /confirmProviderLimit: raisingMax/)
  assert.match(settings, /약관 개정과 함께 바꿉니다/)
  assert.doesNotMatch(settings, /refundDays: /, '환불 일수는 보내지 않음')
  assert.doesNotMatch(read(ROUTES.policy), /refundDays|allowedPaymentMethods/, 'route 도 환불 일수·결제수단을 받지 않음')
  // 대표 전용 판정의 정본은 DB(M2) — route 는 대표 여부로 막지 않고 DB 가 PASS_POLICY_OWNER_ONLY 로 거절
  assert.match(functionBody(M2, 'save_market_pass_policy'), /'PASS_POLICY_OWNER_ONLY'/)
  assert.match(functionBody(M2, 'save_market_pass_content'), /'PASS_CONTENT_EMAIL_OWNER_ONLY'/)

  const contentTab = read(`${PASSES_DIR}/_components/pass-content-tab.tsx`)
  assert.match(contentTab, /const editableGroup = \(group: string\) => canManage && \(group !== MARKET_PASS_CONTENT_EMAIL_GROUP \|\| isOwner\)/)
  assert.match(contentTab, /readOnly=\{!editableGroup\(group\)\}/)
  assert.equal(passAdmin.MARKET_PASS_CONTENT_EMAIL_GROUP, 'email')

  const page = read(`${PASSES_DIR}/page.tsx`)
  assert.match(page, /await requireAdminPagePermission\('passes\.view'\)/)
  assert.match(page, /const isOwner = hasAdminPermission\(access, 'owner'\)/)
  assert.match(page, /const canManage = hasAdminPermission\(access, 'passes\.manage'\)/)
  assert.match(page, /<PassMoneyPanel data=\{data\} viewer=\{\{ isOwner, canManage \}\} \/>/, 'P6 돈 처리 구역은 부르기만')
})

test('알림 일수 입력 읽기: 쉼표·공백으로 나눈 정수만, 비우면 빈 목록', () => {
  assert.deepEqual(passAdmin.parseReminderDaysInput('30, 7'), [30, 7])
  assert.deepEqual(passAdmin.parseReminderDaysInput(' 14 3 '), [14, 3])
  assert.deepEqual(passAdmin.parseReminderDaysInput(''), [])
  assert.equal(passAdmin.parseReminderDaysInput('7일'), null)
  assert.equal(passAdmin.parseReminderDaysInput('-1'), null)
})

test('목록 탭: list_market_pass_admin 필터 키 = M3 이 읽는 키, 회원 칸은 가림 표시, 기간 상태 이름표 = DB CHECK', () => {
  const server = read('src/lib/market-pass-admin-server.ts')
  assert.match(server, /rpc\('list_market_pass_admin', \{ p_filters: params \}\)/)
  for (const key of [...server.matchAll(/params\.(\w+) = filters\./g)].map((match) => match[1])) {
    assert.match(functionBody(M3, 'list_market_pass_admin'), new RegExp(`v_filters ->> '${key}'`), key)
  }
  const statusCheck = M2.match(/status text NOT NULL DEFAULT 'active' CHECK \(status IN \(([^)]+)\)\)/)[1].match(/'([a-z_]+)'/g).map((item) => item.slice(1, -1))
  assert.deepEqual([...passAdmin.MARKET_PASS_GRANT_STATUSES], statusCheck)
  assert.deepEqual(Object.keys(passAdmin.MARKET_PASS_GRANT_STATUS_ADMIN_LABELS), statusCheck)
  const list = read(`${PASSES_DIR}/_components/pass-list-tab.tsx`)
  assert.match(list, /key: 'email', header: '회원', pii: true/)
  assert.match(list, /대기 중인 결제 기간 있음/)
  // 표 직접 읽기는 D4 범위(제외 수·알림 기록·문구의 email 묶음)만, 쓰기 없음
  assert.deepEqual([...server.matchAll(/\.from\('([a-z_]+)'\)/g)].map((match) => match[1]).sort(), ['market_items', 'market_pass_reminders', 'system_settings'])
  assert.doesNotMatch(server, /\.update\(|\.insert\(|\.delete\(|\.upsert\(/)
})

// ---------------------------------------------------------------------------------------------------------------
// 판매 보고서 '회원권' 구역(11-6) — 충전 숫자는 그대로
// ---------------------------------------------------------------------------------------------------------------
const report = load('src/lib/sales-report.ts', {
  '@/lib/admin-orders': load('src/lib/admin-orders.ts'),
  '@/lib/kst-period': load('src/lib/kst-period.ts'),
})

test('보고서: 회원권 줄 열 = report_market_pass_lines 반환 열, CSV 는 그 칸만, 합계·순매출', () => {
  const returns = functionBody(M3, 'report_market_pass_lines').match(/RETURNS TABLE\(([\s\S]+?)\)\n/)[1]
  assert.deepEqual(returns.split(',').map((part) => part.trim().split(/\s+/)[0]), [...report.MARKET_PASS_LINE_COLUMNS])
  const csvSource = read('src/lib/sales-report.ts').match(/export const MARKET_PASS_COLUMNS[\s\S]+?\n\]\n/)[0]
  for (const used of csvSource.matchAll(/row\.([a-z_]+)/g)) assert.ok(report.MARKET_PASS_LINE_COLUMNS.includes(used[1]), used[1])

  const lines = [
    { line_kind: 'pass_payment', order_id: 'PAYAPP_PASS_A', amount: 300000, vat: 27273, supply_amount: 272727, workspace_subject: 'korean', refund_origin: null, external_method: null },
    { line_kind: 'pass_payment', order_id: 'PAYAPP_PASS_B', amount: 300000, vat: 27273, supply_amount: 272727, workspace_subject: 'korean', refund_origin: null, external_method: null },
    { line_kind: 'pass_refund', order_id: 'PAYAPP_PASS_A', amount: 300000, vat: 27273, supply_amount: 272727, workspace_subject: 'korean', refund_origin: 'member_request', external_method: null },
  ]
  assert.deepEqual(report.sumMarketPassLines(lines), { paymentCount: 2, paymentAmount: 600000, paymentVat: 54546, refundCount: 1, refundAmount: 300000, refundVat: 27273 })
  const csv = report.buildCsv(['머리'], report.MARKET_PASS_COLUMNS, lines)
  assert.match(csv, /\r\n회원권 환불,PAYAPP_PASS_A,.*,korean,국어,.*,member_request,회원 요청,,\r\n$/)
  assert.equal(report.SALES_REPORT_KIND_LABELS.passes, '회원권 결제·환불 건별')
  assert.deepEqual(report.SALES_REPORT_KINDS.slice(0, 4), ['summary', 'payments', 'credits', 'usage'], '기존 파일 종류·순서 그대로')
})

function loadReportServer({ failPasses }) {
  const called = []
  const respond = { report_charge_daily: { days: [], warnings: {} }, report_credit_flow: { lines: [], balance: { active: 0, pendingRefund: 0, at: '' }, warnings: [] },
    report_credit_usage_value: { gross: {}, refund: {}, net: {}, warnings: [] }, report_payment_lines: [], report_market_pass_lines: [{ line_kind: 'pass_payment', amount: 1000, vat: 91 }] }
  const server = load('src/lib/sales-report-server.ts', {
    'server-only': {},
    '@/lib/sales-report': report,
    '@/lib/supabase/bypass': {
      createAdminClient: () => ({
        // 문구 행(sales_report_content)은 없는 것으로 둔다 — 파일 만들기는 기존처럼 예외
        from: () => ({ select: () => ({ eq: () => ({ maybeSingle: async () => ({ data: null, error: null }) }) }) }),
        rpc: (name) => ({
          abortSignal: async () => {
            called.push(name)
            if (failPasses && name === 'report_market_pass_lines') return { data: null, error: { code: 'PGRST202', message: 'function not found' } }
            return { data: respond[name], error: null }
          },
        }),
      }),
    },
  })
  return { server, called }
}

test('보고서 요약: 회원권 함수가 실패해도(DB 적용 전 등) 충전·크레딧 숫자는 그대로 보이고 회원권만 확인 불가', async () => {
  const period = report.resolveSalesReportPeriod({ from: '2026-11-01', to: '2026-11-30' }, new Date('2026-12-01T00:00:00Z')).period
  const failed = loadReportServer({ failPasses: true })
  const overview = await failed.server.getSalesReportOverview(period)
  assert.deepEqual(overview.charge, { days: [], warnings: {} })
  assert.equal(overview.passes, null)
  assert.match(overview.passesUnavailable, /회원권/)
  assert.deepEqual(failed.called.sort(), ['report_charge_daily', 'report_credit_flow', 'report_credit_usage_value', 'report_market_pass_lines'])

  const ok = loadReportServer({ failPasses: false })
  const good = await ok.server.getSalesReportOverview(period)
  assert.equal(good.passes.length, 1)
  assert.equal(good.passesUnavailable, null)

  // 충전 파일은 회원권 함수를 부르지 않는다(충전 검산·합계에 섞지 않음)
  const summary = loadReportServer({ failPasses: true })
  await assert.rejects(summary.server.buildSalesReportFile('summary', period), /sales_report_content|문구/, '문구 행이 없으면 예외(기존 동작)')
  assert.equal(summary.called.includes('report_market_pass_lines'), false)
  const source = read('src/lib/sales-report-server.ts')
  const passesBranch = source.slice(source.indexOf("} else if (kind === 'passes') {"), source.indexOf("} else if (kind === 'credits') {"))
  assert.match(passesBranch, /fetchMarketPassLines\(period\)/)
  assert.doesNotMatch(passesBranch, /fetchChargeDaily|fetchPaymentLines|compareChargeTotals/)
  assert.doesNotMatch(source.slice(source.indexOf("if (kind === 'summary' || kind === 'payments')"), source.indexOf("} else if (kind === 'passes') {")), /MarketPass/)
})

test('보고서 화면: 회원권 구역(결제·환불·순매출 카드 + 과목별), 회원권 줄을 못 읽으면 그 파일만 내려받기 막음', () => {
  const client = read('src/app/(admin)/admin/reports/sales-report-client.tsx')
  assert.match(client, /<Section title="회원권\(원\)">/)
  assert.match(client, /title="회원권 순매출\(결제 − 환불\)"/)
  assert.match(client, /\(passesUnavailable && kind === 'passes'\)/)
  assert.match(client, /passesUnavailable=\{!overview\.passes\}/)
})

// ---------------------------------------------------------------------------------------------------------------
// ㉖ 관리자 계정 삭제 막기 — 회원권 표 3개(RESTRICT FK)
// ---------------------------------------------------------------------------------------------------------------
test('㉖ 관리자 계정 삭제 전 검사에 회원권 표 3개(주문·결제 동의·환불 작업)를 센다 — 지우기·참조 해제보다 먼저', () => {
  const lib = read('src/lib/admin-accounts-server.ts')
  for (const [table, label] of [['market_pass_orders', '회원권 결제 주문'], ['market_pass_checkout_acks', '회원권 결제 동의'], ['market_pass_refund_requests', '회원권 환불 작업']]) {
    assert.match(lib, new RegExp(`\\{ table: '${table}', label: '${label}' \\}`), table)
    assert.match(M2, new RegExp(`CREATE TABLE public\\.${table} \\([\\s\\S]+?user_id uuid NOT NULL`), `${table}.user_id`)
  }
  const blocking = lib.indexOf('const blockingSources')
  assert.ok(blocking > 0 && blocking < lib.indexOf("await clearProfileReference('generate_listboard_posts', 'created_by')"), '참조 해제보다 먼저')
  assert.match(M2, /GRANT SELECT ON TABLE public\.market_pass_products, public\.market_pass_checkout_acks, public\.market_pass_orders, public\.market_pass_grants,\s+public\.market_pass_refund_requests, public\.market_pass_reminders\s+TO service_role;/, '서비스 키 읽기 권한')
})
