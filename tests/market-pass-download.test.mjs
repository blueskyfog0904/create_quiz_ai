import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { load, createFakeAdmin, marketImages, loadRoute } from './helpers/market-images-harness.mjs'

// 32번 묶음(연간 회원권) P3: 다운로드 route 의 회원권 분기(계획 8-1)·상품 상세 판정(10-4)·장바구니 안내(8-5).
// 계약 시험 ⑥(개별 권한 먼저·기록 뒤 서명 URL) ⑬(진단 = route = DB 함수 순서) ⑭(보관함·개수는 pass_file 을 읽지 않음)
// ⑯(subject_code 0건) ⑰(회원권 막힘은 303·허용 목록) — 계획 14-1.

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const ROUTE_PATH = 'src/app/api/market/items/[itemId]/download/route.ts'
const route = read(ROUTE_PATH)
const M2 = read('supabase/migrations/20270102101000_market_pass_core.sql')
const reserveSql = M2.slice(M2.indexOf('CREATE OR REPLACE FUNCTION public.reserve_market_pass_download('), M2.indexOf('$fn_reserve_market_pass_download$;'))
const passModule = load('src/lib/market-pass.ts')

const v2Body = route.slice(route.indexOf('async function handleMarketV2Download'), route.indexOf('async function handleLegacyMarketDownload'))
const passBody = route.slice(route.indexOf('async function tryMarketPassDownload'))

test('⑥ 개별 권한 판정이 회원권 판정보다 앞이고, 회원권은 DB 기록 함수 뒤에만 서명 URL 을 만든다', () => {
  const order = [
    'listMarketSubproductFileV2Entitlements(',
    'findMarketSubproductFileV2Entitlement(',
    'getMarketSubproductFileDownloadBlock(',
    'tryMarketPassDownload(',
  ].map((marker) => v2Body.indexOf(marker))
  assert.ok(order.every((index, position) => index > 0 && (position === 0 || index > order[position - 1])), JSON.stringify(order))
  // 회원권은 개별 권한이 없을 때(!entitlement)만, 주문 정보 없음(데이터 이상)은 넘기지 않는다
  assert.ok(v2Body.indexOf('if (!entitlement) {') < v2Body.indexOf('tryMarketPassDownload('))
  assert.match(v2Body, /if \(block !== 'order_missing'\) \{\s+const passResponse = await tryMarketPassDownload\(request, userId, itemId, file\)/)
  // 회원권 함수 안: 기록 함수(reserve) → ok 일 때만 서명 URL. 주문 기록(recordMarketV2DownloadEvent)은 쓰지 않는다
  assert.ok(passBody.length > 0)
  const reserveAt = passBody.indexOf(".rpc('reserve_market_pass_download'")
  const okAt = passBody.indexOf('if (result.ok) {')
  const signAt = passBody.indexOf('createSignedUrl(')
  assert.ok(reserveAt > 0 && okAt > reserveAt && signAt > okAt, JSON.stringify([reserveAt, okAt, signAt]))
  assert.equal((passBody.match(/createSignedUrl\(/g) ?? []).length, 1)
  assert.doesNotMatch(passBody, /recordMarketV2DownloadEvent|recordMarketDownloadEvent|\.insert\(/)
  // 함수 인자 이름은 M2 원문 그대로
  for (const arg of ['p_user_id', 'p_item_id', 'p_subproduct_file_id', 'p_ip_address', 'p_user_agent']) {
    assert.ok(reserveSql.includes(arg) && passBody.includes(`${arg}:`), arg)
  }
})

test('⑰ 회원권 막힘은 JSON 이 아니라 303, passBlock 값은 허용 목록(market-pass.ts PASS_BLOCK_CODES)에서만 나온다', () => {
  const list = route.match(/const MARKET_PASS_ITEM_REDIRECT_CODES: readonly PassBlockCode\[\] = \[([^\]]+)\]/)
  assert.ok(list, '상세로 보내는 코드 목록')
  const codes = [...list[1].matchAll(/'([A-Z_]+)'/g)].map((match) => match[1])
  assert.deepEqual(codes, ['PASS_DAILY_LIMIT', 'PASS_ITEM_EXCLUDED', 'PASS_ON_HOLD'])
  assert.match(route, /const MARKET_PASS_NOT_AVAILABLE_CODE: PassBlockCode = 'PASS_ITEM_NOT_AVAILABLE'/)
  for (const code of [...codes, 'PASS_ITEM_NOT_AVAILABLE']) assert.ok(passModule.PASS_BLOCK_CODES.includes(code), code)
  // DB 함수가 실제로 내는 실패 코드와 같은 이름
  for (const code of [...codes, 'PASS_ITEM_NOT_AVAILABLE', 'PASS_NONE']) assert.ok(reserveSql.includes(`'${code}'`), code)
  // 이동 값은 허용 목록에서 찾은 값(요청·DB 의 날 문자열을 넣지 않는다)
  assert.match(passBody, /const code = MARKET_PASS_ITEM_REDIRECT_CODES\.find\(\(allowed\) => allowed === result\.code\)/)
  assert.match(passBody, /detailUrl\.searchParams\.set\('passBlock', code\)\s+return NextResponse\.redirect\(detailUrl, 303\)/)
  assert.match(passBody, /passesUrl\.searchParams\.set\('passBlock', MARKET_PASS_NOT_AVAILABLE_CODE\)\s+return NextResponse\.redirect\(passesUrl, 303\)/)
  // 회원권 막힘을 JSON 으로 돌려주지 않는다(JSON 은 서명 URL 실패 500 하나뿐)
  assert.equal((passBody.match(/NextResponse\.json\(/g) ?? []).length, 1)
  assert.match(passBody, /code: 'SIGNED_URL_FAILED'/)
})

// ── 실제 route 를 가짜 DB 로 돌린다(진단 시험과 같은 도구) ─────────────────────────────────────────────
const ITEM_ID = '11111111-1111-4111-8111-111111111111'
const FILE_ID = '22222222-2222-4222-8222-222222222222'
const SUBPRODUCT_ID = '33333333-3333-4333-8333-333333333333'
const USER_ID = '00000000-0000-4000-8000-000000000001'
const baseItem = { id: ITEM_ID, workspace_subject: 'korean', status: 'published', is_active: true, deleted_at: null }
const baseFile = {
  id: FILE_ID, item_id: ITEM_ID, subproduct_id: SUBPRODUCT_ID, file_type_id: 'ft', workspace_subject: 'korean',
  storage_bucket: 'market-files', storage_path: 'a/b.pdf', original_file_name: 'b.pdf', is_active: true, deleted_at: null,
}

async function runRoute({ item = baseItem, rpc, signFails = false }) {
  const events = []
  const tables = {
    market_items: [item],
    market_subproduct_files: [baseFile],
    market_item_subproducts: [{ id: SUBPRODUCT_ID, item_id: ITEM_ID, workspace_subject: 'korean', title: '구성', is_active: true, deleted_at: null }],
    market_file_types: [{ id: 'ft', workspace_subject: 'korean', code: 'pdf', label: 'PDF' }],
    market_entitlements: [],
    market_refund_requests: [],
  }
  const { client, calls } = createFakeAdmin(({ table, ops }) => {
    if (ops.some(([name]) => name === 'insert')) {
      events.push(`insert:${table}`)
      return { data: {}, error: null }
    }
    const rows = tables[table].filter((row) => ops.every(([name, column, value]) => (name !== 'eq' && name !== 'is') || row[column] === value))
    return { data: ops.some(([name]) => name === 'maybeSingle') ? rows[0] ?? null : rows, error: null }
  }, {
    rpc: (name, args) => {
      events.push(`rpc:${name}`)
      return rpc(args)
    },
  })
  client.storage = {
    from: (bucket) => ({
      createSignedUrl: async (path) => {
        events.push(`signed-url:${bucket}/${path}`)
        return signFails ? { data: null, error: { message: 'storage down' } } : { data: { signedUrl: 'https://example.invalid/signed' }, error: null }
      },
    }),
  }
  const bypass = { createAdminClient: () => client }
  const workspaceSubject = load('src/lib/workspace-subject.ts')
  const itemsServer = load('src/lib/market-items-server.ts', {
    '@/lib/supabase/bypass': bypass,
    '@/lib/market-refunds': {},
    '@/lib/workspace-subject': workspaceSubject,
    '@/lib/market-images': marketImages,
    '@/lib/market-category-tree': load('src/lib/market-category-tree.ts', { '@/lib/workspace-subject': workspaceSubject }),
  })
  const { route: loaded, errors } = loadRoute(ROUTE_PATH, {
    userId: USER_ID,
    admin: { client },
    mocks: {
      '@/lib/market-items-server': itemsServer,
      '@/lib/market-purchase': load('src/lib/market-purchase.ts', { '@/lib/market-items-server': itemsServer }),
      '@/lib/market-refunds': { hasPendingMarketRefundRequestForTarget: async () => false, listPendingMarketRefundScopes: async () => new Map() },
      '@/lib/member-suspension-server': { checkMemberSuspensionForApi: async () => null },
    },
  })
  const request = new Request(`http://localhost/api/market/items/${ITEM_ID}/download?fileId=${FILE_ID}`, {
    headers: { 'x-forwarded-for': '203.0.113.7, 10.0.0.1', 'user-agent': 'test-agent' },
  })
  request.nextUrl = new URL(request.url)
  const response = await loaded.GET(request, { params: Promise.resolve({ itemId: ITEM_ID }) })
  const location = response.headers.get('location')
  const body = location ? null : await response.json()
  return { status: response.status, location, body, events, errors, rpcArgs: calls.filter((call) => call.type === 'rpc').map((call) => call.args) }
}

const fail = (code, extra = {}) => () => ({ data: { ok: false, code, ...extra }, error: null })
const NO_PASS_BODY = { success: false, error: { code: 'FORBIDDEN', message: '구매 후 다운로드할 수 있습니다.' } }

test('회원권이 없는 회원의 응답은 지금과 같다(403 JSON·기록·서명 URL 없음) — 함수 실패·이상 응답도 내주지 않는다', async () => {
  for (const [name, rpc] of [
    ['PASS_NONE', fail('PASS_NONE', { hasActivePass: false, subject: 'korean' })],
    ['기간 없는 제외 상품', fail('PASS_ITEM_EXCLUDED', { hasActivePass: false, subject: 'korean' })],
    ['기간 없는 비공개 상품', fail('PASS_ITEM_NOT_AVAILABLE', { hasActivePass: false })],
    ['알 수 없는 코드', fail('PASS_SOMETHING_NEW', { hasActivePass: true })],
    ['함수 오류(DB 적용 전 등)', () => ({ data: null, error: { code: 'PGRST202', message: 'function not found' } })],
    ['빈 응답', () => ({ data: null, error: null })],
  ]) {
    const result = await runRoute({ rpc })
    assert.equal(result.status, 403, name)
    assert.deepEqual(result.body, NO_PASS_BODY, name)
    assert.deepEqual(result.events, ['rpc:reserve_market_pass_download'], name)
  }
})

test('회원권으로 받기: 세션 회원·상품·파일·IP·기기로 기록 함수를 부르고, 성공한 뒤에만 함수가 준 파일 위치로 서명 URL(302)', async () => {
  const result = await runRoute({
    rpc: () => ({ data: { ok: true, event_id: 'ev', grant_id: 'g', used: 1, limit: 30, subject: 'korean', storage_bucket: 'market-files', storage_path: 'a/b.pdf' }, error: null }),
  })
  assert.equal(result.status, 302)
  assert.equal(result.location, 'https://example.invalid/signed')
  assert.deepEqual(result.events, ['rpc:reserve_market_pass_download', 'signed-url:market-files/a/b.pdf'])
  assert.deepEqual(result.rpcArgs, [{ p_user_id: USER_ID, p_item_id: ITEM_ID, p_subproduct_file_id: FILE_ID, p_ip_address: '203.0.113.7', p_user_agent: 'test-agent' }])
})

test('기록 뒤 서명 URL 이 실패하면 500(기록은 함수가 이미 남김 — R6), 주문 기록은 남기지 않는다', async () => {
  const result = await runRoute({
    signFails: true,
    rpc: () => ({ data: { ok: true, storage_bucket: 'market-files', storage_path: 'a/b.pdf' }, error: null }),
  })
  assert.equal(result.status, 500)
  assert.equal(result.body.error.code, 'SIGNED_URL_FAILED')
  assert.deepEqual(result.events, ['rpc:reserve_market_pass_download', 'signed-url:market-files/a/b.pdf'])
})

test('회원권 막힘은 303: 하루 상한·제외·확인 중은 상품 상세(과목 포함), 기간 있는 비공개 상품은 회원권 화면', async () => {
  for (const [rpc, expected] of [
    [fail('PASS_DAILY_LIMIT', { used: 30, limit: 30, subject: 'korean', hasActivePass: true }), `/items/${ITEM_ID}?subject=korean&passBlock=PASS_DAILY_LIMIT`],
    [fail('PASS_ITEM_EXCLUDED', { hasActivePass: true, subject: 'korean' }), `/items/${ITEM_ID}?subject=korean&passBlock=PASS_ITEM_EXCLUDED`],
    [fail('PASS_ON_HOLD', { hasActivePass: false, subject: 'korean' }), `/items/${ITEM_ID}?subject=korean&passBlock=PASS_ON_HOLD`],
    [fail('PASS_ON_HOLD', { hasActivePass: true, subject: 'korean' }), `/items/${ITEM_ID}?subject=korean&passBlock=PASS_ON_HOLD`],
  ]) {
    const result = await runRoute({ rpc })
    assert.equal(result.status, 303)
    const location = new URL(result.location)
    assert.equal(`${location.pathname}${location.search}`, expected)
    assert.deepEqual(result.events, ['rpc:reserve_market_pass_download'])
  }
  // D6: 숨김 상품(파일 조회 통과)만 회원권 화면으로. 보관·삭제 상품은 파일 조회에서 404 JSON 그대로(회원권 함수를 부르지 않음)
  const hidden = await runRoute({ item: { ...baseItem, status: 'hidden' }, rpc: fail('PASS_ITEM_NOT_AVAILABLE', { hasActivePass: true }) })
  assert.equal(hidden.status, 303)
  const hiddenLocation = new URL(hidden.location)
  assert.equal(`${hiddenLocation.pathname}${hiddenLocation.search}`, '/mypage/passes?passBlock=PASS_ITEM_NOT_AVAILABLE')
  for (const item of [{ ...baseItem, status: 'archived' }, { ...baseItem, deleted_at: '2026-01-01T00:00:00Z' }]) {
    const result = await runRoute({ item, rpc: fail('PASS_ITEM_NOT_AVAILABLE', { hasActivePass: true }) })
    assert.equal(result.status, 404, item.status)
    assert.deepEqual(result.events, [], item.status)
  }
})

test('⑬ 진단([6])·route 모형·DB 함수(reserve_market_pass_download)의 판정 순서가 같다', () => {
  // DB 원문: 공개 상품 조회 → 제외 → 기간 FOR SHARE(없으면 확인 중/없음) → 취소 표식 → 하루 상한 → 기록 INSERT
  const sqlOrder = [
    "AND i.status = 'published'",
    'IF v_excluded THEN',
    'FOR SHARE;',
    "'code', 'PASS_ON_HOLD', 'hasActivePass', false",
    'IF v_marker THEN',
    "'code', 'PASS_DAILY_LIMIT'",
    'INSERT INTO public.market_download_events',
  ].map((marker) => reserveSql.indexOf(marker))
  assert.ok(sqlOrder.every((index, position) => index > 0 && (position === 0 || index > sqlOrder[position - 1])), JSON.stringify(sqlOrder))
  const diagnosis = read('src/lib/market-download-diagnosis.ts')
  const fn = diagnosis.slice(diagnosis.indexOf('function diagnoseMarketPassDownload('), diagnosis.indexOf('const withPass ='))
  const codeOrder = ["itemStatus !== 'published'", 'pass.itemPassExcluded', '!pass.hasActiveGrant', 'pass.cancelMarker', 'pass.dailyLimit']
    .map((marker) => fn.indexOf(marker))
  assert.ok(codeOrder.every((index, position) => index > 0 && (position === 0 || index > codeOrder[position - 1])), JSON.stringify(codeOrder))
  // route 와 같이 주문 정보 없음은 회원권으로 넘기지 않는다
  assert.match(diagnosis, /\/\/ \[6\] 주문 정보 없음은 회원권으로 넘기지 않는다\(route 와 같음\)\n\s+if \(block === 'pending_refund'\)/)
})

test("⑭ '구매한 자료'·마이페이지 개수 함수는 출발점 표 2개 그대로이고 회원권 기록(pass_file)을 읽지 않는다", () => {
  const items = read('src/lib/market-items-server.ts')
  const count = items.slice(items.indexOf('export async function countMarketLibraryItemsForUser'), items.indexOf('export async function listMarketLibraryRowsForUser'))
  const library = items.slice(items.indexOf('export async function listMarketLibraryRowsForUser'))
  for (const source of [count, library]) {
    assert.ok(source.length > 0)
    assert.doesNotMatch(source, /pass_file|pass_grant_id|market_pass_/)
  }
})

test('⑯ 회원권 코드(다운로드 분기·상세·장바구니·파일 목록)는 market_items.subject_code 를 쓰지 않는다(workspace_subject 로만 맞춘다)', () => {
  const items = read('src/lib/market-items-server.ts')
  const passFiles = items.slice(items.indexOf('export async function listMarketPassDownloadFilesForItem'), items.indexOf('// 상품 과목은 카테고리 칸의 과목'))
  assert.ok(passFiles.includes('listMarketPassCoveredItemIds'))
  for (const [name, source] of [
    ['download route 회원권 분기', passBody],
    ['listMarketPassDownloadFilesForItem·listMarketPassCoveredItemIds', passFiles],
    ['상세 판정', read('src/lib/market-pass-item-detail.ts')],
    ['상세 화면', read('src/app/(solvook)/items/[itemId]/page.tsx')],
    ['장바구니 화면', read('src/app/(solvook)/cart/page.tsx')],
    ['DB 다운로드 함수', reserveSql],
  ]) {
    assert.doesNotMatch(source, /subject_code/, name)
  }
  assert.match(passFiles, /\.eq\('workspace_subject', item\.workspace_subject\)/)
  assert.match(passFiles, /\.in\('workspace_subject', subjects\)/)
})

// ── 버튼 목록(10-4): 8-2 식으로 고른다 ───────────────────────────────────────────────────────────────
function loadItemsServer(tables) {
  const { client } = createFakeAdmin(({ table, ops }) => {
    const rows = (tables[table] ?? []).filter((row) => ops.every(([name, column, value]) => (
      (name !== 'eq' && name !== 'is') || row[column] === value
    )))
    return { data: ops.some(([name]) => name === 'maybeSingle') ? rows[0] ?? null : rows, error: null }
  })
  const workspaceSubject = load('src/lib/workspace-subject.ts')
  return load('src/lib/market-items-server.ts', {
    '@/lib/supabase/bypass': { createAdminClient: () => client },
    '@/lib/market-refunds': {},
    '@/lib/workspace-subject': workspaceSubject,
    '@/lib/market-images': marketImages,
    '@/lib/market-category-tree': load('src/lib/market-category-tree.ts', { '@/lib/workspace-subject': workspaceSubject }),
  })
}

test('listMarketPassDownloadFilesForItem: 공개·활성·제외 아님 상품의 활성 파일만(서브상품·파일 유형 활성), 분류 순서, 같은 다운로드 주소', async () => {
  const subject = 'korean'
  const tables = {
    market_items: [{ ...baseItem, pass_excluded: false }],
    market_subproduct_files: [
      { id: 'f-hwp', item_id: ITEM_ID, subproduct_id: 's-hwp', file_type_id: 't-hwp', original_file_name: 'q.hwp', workspace_subject: subject, is_active: true, deleted_at: null },
      { id: 'f-pdf', item_id: ITEM_ID, subproduct_id: 's-pdf', file_type_id: 't-pdf', original_file_name: 'q.pdf', workspace_subject: subject, is_active: true, deleted_at: null },
      { id: 'f-off-sub', item_id: ITEM_ID, subproduct_id: 's-off', file_type_id: 't-pdf', original_file_name: 'x.pdf', workspace_subject: subject, is_active: true, deleted_at: null },
      { id: 'f-off-type', item_id: ITEM_ID, subproduct_id: 's-pdf', file_type_id: 't-off', original_file_name: 'y.zip', workspace_subject: subject, is_active: true, deleted_at: null },
      { id: 'f-inactive', item_id: ITEM_ID, subproduct_id: 's-pdf', file_type_id: 't-pdf', original_file_name: 'z.pdf', workspace_subject: subject, is_active: false, deleted_at: null },
    ],
    market_item_subproducts: [
      { id: 's-hwp', item_id: ITEM_ID, workspace_subject: subject, title: '문제 HWP', category_id: 'c-hwp', is_active: true, deleted_at: null },
      { id: 's-pdf', item_id: ITEM_ID, workspace_subject: subject, title: '문제 PDF', category_id: 'c-pdf', is_active: true, deleted_at: null },
      { id: 's-off', item_id: ITEM_ID, workspace_subject: subject, title: '내린 구성', category_id: 'c-pdf', is_active: false, deleted_at: null },
    ],
    market_file_types: [
      { id: 't-hwp', workspace_subject: subject, code: 'hwp', label: 'HWP', is_active: true, deleted_at: null },
      { id: 't-pdf', workspace_subject: subject, code: 'pdf', label: 'PDF', is_active: true, deleted_at: null },
      { id: 't-off', workspace_subject: subject, code: 'zip', label: 'ZIP', is_active: false, deleted_at: null },
    ],
    market_subproduct_categories: [
      { id: 'c-pdf', workspace_subject: subject, name: '문제(PDF)', slug: 'question_pdf', sort_order: 1 },
      { id: 'c-hwp', workspace_subject: subject, name: '문제(HWP)', slug: 'question_hwp', sort_order: 2 },
    ],
  }
  const files = await loadItemsServer(tables).listMarketPassDownloadFilesForItem(ITEM_ID, subject)
  assert.deepEqual(files.map((file) => [file.id, file.subproductTitle, file.categorySlug, file.fileTypeCode, file.downloadUrl]), [
    ['f-pdf', '문제(PDF)', 'question_pdf', 'pdf', `/api/market/items/${ITEM_ID}/download?fileId=f-pdf`],
    ['f-hwp', '문제(HWP)', 'question_hwp', 'hwp', `/api/market/items/${ITEM_ID}/download?fileId=f-hwp`],
  ])
  // 회원권 제외·숨김·비활성·삭제 상품이면 버튼이 없다
  for (const item of [
    { ...baseItem, pass_excluded: true },
    { ...baseItem, status: 'hidden' },
    { ...baseItem, is_active: false },
    { ...baseItem, deleted_at: '2026-01-01T00:00:00Z' },
  ]) {
    assert.deepEqual(await loadItemsServer({ ...tables, market_items: [item] }).listMarketPassDownloadFilesForItem(ITEM_ID, subject), [], JSON.stringify(item))
  }
})

// ── 상품 상세 판정(10-4·8-1·8-3) ────────────────────────────────────────────────────────────────────
const content = load('src/lib/market-pass-content.ts', { '@/lib/market-pass': passModule })
const { buildMarketPassItemDetailView } = load('src/lib/market-pass-item-detail.ts', {
  '@/lib/market-pass': passModule,
  '@/lib/market-pass-content': content,
  '@/lib/kst-date-format': load('src/lib/kst-date-format.ts'),
})

// 문구는 시험용 값(실제 문구는 DB 에만 있다)
const passContent = content.parseMarketPassContent({
  version: 3,
  itemDetail: {
    passDownloadLabel: 'T:받기',
    passBanner: 'T:{과목} 배너 {오늘수}/{하루상한} {만료일}',
    todayCountLabel: 'T:오늘 {오늘수}/{하루상한}',
    excludedItem: 'T:제외',
    promoLink: 'T:{과목} 판매',
    onHoldNotice: 'T:확인 중',
    ownedFileNotice: 'T:구매한 자료',
  },
  passBlock: { PASS_DAILY_LIMIT: 'T:상한 {오늘수}/{하루상한}', PASS_ON_HOLD: 'T:막힘' },
  common: { genericError: 'T:기본 오류' },
})
const subjectStatus = (overrides = {}) => ({
  workspaceSubject: 'korean', subjectLabel: '국어', displayName: '국어 회원권', productId: 'p1', price: 1, durationDays: 1,
  salesEnabled: true, purchasable: true, itemCount: 1, hasActivePass: false, current: null, chainEndsAt: null, onHold: false,
  todayCount: 3, dailyLimit: 30, grants: [], ...overrides,
})
const status = (subject) => ({ ok: true, now: '2027-01-01T00:00:00Z', canBuy: true, policy: { dailyDownloadLimit: 30, refundDays: 7, openToMembers: true }, subjects: [subject] })
const view = (input) => buildMarketPassItemDetailView({ item: { workspace_subject: 'korean', status: 'published' }, status: null, catalog: null, content: passContent, passBlock: null, ...input })
const kinds = (result) => result.notices.map((notice) => notice.kind)

test('상세: 회원권 유효 + 대상 상품 → 회원권 받기(배너·오늘 수), 유효 + 제외 → 구매 UI + 제외 한 줄', () => {
  const active = status(subjectStatus({ hasActivePass: true, chainEndsAt: '2027-12-31T14:59:00Z' }))
  const covered = view({ status: active })
  assert.equal(covered.covered, true)
  assert.deepEqual(kinds(covered), ['passBanner', 'todayCount'])
  assert.equal(covered.notices[0].text, 'T:국어 배너 3/30 2027.12.31 23:59')
  assert.deepEqual([covered.passDownloadLabel, covered.ownedFileNotice], ['T:받기', 'T:구매한 자료'])
  const excluded = view({ item: { workspace_subject: 'korean', status: 'published', pass_excluded: true }, status: active })
  assert.equal(excluded.covered, false)
  assert.deepEqual(kinds(excluded), ['excludedItem'])
  // 다른 과목 회원권은 이 상품을 덮지 않는다(과목은 workspace_subject 로만)
  const english = view({ item: { workspace_subject: 'english', status: 'published' }, status: active })
  assert.equal(english.covered, false)
})

test('상세: 환불 처리 중·확인 중뿐이면 보유로 보지 않고(구매 UI) 확인 중 한 줄, 판매 링크 없음(Q27)', () => {
  const result = view({ status: status(subjectStatus({ onHold: true })) })
  assert.equal(result.covered, false)
  assert.deepEqual(kinds(result), ['onHoldNotice'])
})

test('상세: 회원권 없음 → 판매 중이고 살 수 있을 때만 판매 링크(openToMembers=false 시험 기간의 일반 회원·비로그인은 숨김)', () => {
  assert.deepEqual(view({ status: status(subjectStatus()) }).notices, [{ kind: 'promoLink', text: 'T:국어 판매', href: '/passes' }])
  // DB 의 purchasable = 판매 중 AND (openToMembers OR 관리자) — 거짓이면 숨김
  assert.deepEqual(kinds(view({ status: status(subjectStatus({ purchasable: false })) })), [])
  // 비로그인: 공개 목록의 판매 중 + openToMembers
  const catalog = (openToMembers, salesEnabled = true) => ({
    policy: { dailyDownloadLimit: 30, refundDays: 7, openToMembers },
    products: [{ workspaceSubject: 'korean', subjectLabel: '국어', displayName: '국어', price: 1, durationDays: 1, salesEnabled, sortOrder: 1, productId: 'p1', itemCount: 1 }],
  })
  assert.deepEqual(kinds(view({ catalog: catalog(true) })), ['promoLink'])
  assert.deepEqual(kinds(view({ catalog: catalog(false) })), [])
  assert.deepEqual(kinds(view({ catalog: catalog(true, false) })), [])
  // 제외 상품에는 판매 링크를 보이지 않는다(회원권으로 받을 수 없는 자료)
  assert.deepEqual(kinds(view({ item: { workspace_subject: 'korean', status: 'published', pass_excluded: true }, catalog: catalog(true) })), [])
  // 문구 키가 비면 숨김, 문구를 읽지 못하면 아무것도 보이지 않는다(코드 기본 문구 없음)
  assert.deepEqual(kinds(buildMarketPassItemDetailView({ item: { workspace_subject: 'korean', status: 'published' }, status: status(subjectStatus()), catalog: null, content: content.parseMarketPassContent({ version: 1 }), passBlock: null })), [])
  assert.deepEqual(view({ content: null, status: status(subjectStatus({ hasActivePass: true })) }), { covered: false, notices: [], passDownloadLabel: null, ownedFileNotice: null })
})

test('상세: passBlock 은 허용 목록 값만 안내 띠(DB 문구), 하루 상한은 내 회원권 링크와 오늘 수, 목록 밖 값·비로그인은 무시', () => {
  const active = status(subjectStatus({ hasActivePass: true, todayCount: 30 }))
  const limit = view({ status: active, passBlock: 'PASS_DAILY_LIMIT' })
  assert.deepEqual(limit.notices[0], { kind: 'passBlock', text: 'T:상한 30/30', href: '/mypage/passes' })
  assert.deepEqual(view({ status: active, passBlock: 'PASS_ON_HOLD' }).notices[0], { kind: 'passBlock', text: 'T:막힘', href: null })
  // 그 코드의 글이 없으면 common.genericError(날 코드를 보이지 않음)
  assert.equal(view({ status: active, passBlock: 'PASS_ITEM_EXCLUDED' }).notices[0].text, 'T:기본 오류')
  for (const passBlock of ['PASS_NONE', '<script>', 'pass_daily_limit', '']) {
    assert.ok(!kinds(view({ status: active, passBlock })).includes('passBlock'), passBlock)
  }
  assert.deepEqual(kinds(view({ passBlock: 'PASS_DAILY_LIMIT' })), [])
})

test('상세 화면: 서버가 상태·문구를 읽어(실패해도 지금 상세) 회원권 대상이면 파일 목록을 넘기고, 구매 영역은 [회원권으로 받기]로 바뀐다', () => {
  const page = read('src/app/(solvook)/items/[itemId]/page.tsx')
  assert.match(page, /userId \? readPassValue\('상태', getMarketPassStatus\(userId\)\) : Promise\.resolve\(null\)/)
  assert.match(page, /passBlock: firstValue\(resolvedSearchParams\.passBlock\)/)
  assert.match(page, /if \(passView\.covered\) \{\s+const files = await readPassValue\('파일 목록', listMarketPassDownloadFilesForItem\(itemId, subject\)\)/)
  const actions = read('src/components/market/market-item-actions.tsx')
  const passBranch = actions.slice(actions.indexOf('const renderPassDownloads = '), actions.indexOf('const bundleKey = bundleOption'))
  assert.match(passBranch, /if \(pass\) \{\s+return renderPassDownloads\(pass\)\s+\}/)
  // 개별 권한으로 받을 수 있는 파일은 지금 버튼(28번 처음 받기 확인 창 포함), 나머지는 같은 다운로드 주소의 회원권 버튼(확인 창 없음)
  assert.match(passBranch, /const ownedReady = downloadFiles\.filter\(\(file\) => !isMarketDownloadFileBlocked\(file\)\)/)
  assert.match(passBranch, /renderDownloadButtons\(group\.owned\)/)
  assert.match(passBranch, /<a href=\{buildV2DownloadUrl\(itemId, file\.id\)\} aria-label=\{buttonLabel\}>/)
  assert.doesNotMatch(passBranch, /confirmIfFirst|Checkbox|addSelectedToCart|formatCredits/)
  // 문제(HWP)·문제(PDF) 중복 PDF 는 한쪽만
  assert.match(passBranch, /dedupeQuestionPdfFiles\(\[/)
})

test('장바구니: 회원권 대상 줄에만 DB 안내(cart.passCoveredNotice), 결제 경로는 그대로', () => {
  const page = read('src/app/(solvook)/cart/page.tsx')
  assert.match(page, /const notice = content\?\.texts\['cart\.passCoveredNotice'\]/)
  assert.match(page, /status\.subjects\.filter\(\(subject\) => subject\.hasActivePass\)/)
  const list = read('src/app/(solvook)/cart/_components/cart-line-list-view.tsx')
  assert.match(list, /passCovered && item\.itemId && passCovered\.itemIds\.includes\(item\.itemId\)/)
  // 결제 route·결제 함수는 회원권을 모른다(8-5 — 서버 결제는 바꾸지 않음)
  assert.doesNotMatch(read('src/app/api/market/cart/checkout/route.ts'), /pass/i)
})
