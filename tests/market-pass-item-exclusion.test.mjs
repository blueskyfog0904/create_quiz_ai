import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { load, createFakeAdmin, marketImages, loadRoute } from './helpers/market-images-harness.mjs'

// 32번 묶음(연간 회원권) 8-4 '회원권 제외'(market_items.pass_excluded, M1): 상품 편집 체크·저장 경로·작업 기록·목록 배지·복제 안내.
// 기존 상품 저장·복제는 지금과 같아야 한다 — 값을 받지 않으면 열을 쓰지 않는다(DB 적용 전에도 저장이 깨지지 않게).

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const ITEM_ID = '11111111-1111-4111-8111-111111111111'
const CATEGORY_ID = '22222222-2222-4222-8222-222222222222'
const M1 = read('supabase/migrations/20270102100000_market_pass_existing_ddl_1.sql')

test('M1 열과 같은 이름·기본값(false = 포함)', () => {
  assert.match(M1, /market_items\.pass_excluded boolean NOT NULL DEFAULT false/)
})

// ── 저장 함수: 값이 있을 때만 열을 쓴다 ───────────────────────────────────────────────────────────
function loadItemsServer(current) {
  const writes = []
  const { client } = createFakeAdmin(({ table, ops }) => {
    const write = ops.find(([name]) => name === 'insert' || name === 'update')
    if (write) {
      writes.push({ table, kind: write[0], payload: write[1] })
      return { data: { ...current, ...write[1], id: ITEM_ID }, error: null }
    }
    return { data: table === 'market_items' ? current : null, error: null }
  })
  const workspaceSubject = load('src/lib/workspace-subject.ts')
  const server = load('src/lib/market-items-server.ts', {
    '@/lib/supabase/bypass': { createAdminClient: () => client },
    '@/lib/market-refunds': {},
    '@/lib/workspace-subject': workspaceSubject,
    '@/lib/market-images': marketImages,
    '@/lib/market-category-tree': load('src/lib/market-category-tree.ts', { '@/lib/workspace-subject': workspaceSubject }),
  })
  return { server, writes }
}

const current = {
  id: ITEM_ID, workspace_subject: 'korean', title: '상품', summary: null, description: null, thumbnail_image_id: null, exam_year: null,
  exam_month: null, grade_level: null, source_type: null, source_1: null, source_2: null, source_3: null, source_4: null, question_count: null,
  category_item_id: CATEGORY_ID, pdf_price: 0, hwp_price: 0, zip_price: 0, sort_order: 0, status: 'published', draft_source: 'manual',
  is_active: true, published_at: '2026-01-01T00:00:00Z', updated_by: null, deleted_at: null,
}

test('updateMarketItem·createMarketItem: pass_excluded 는 받았을 때만 쓰고, 없으면 지금 payload 그대로(열 없음)', async () => {
  for (const [value, expected] of [[undefined, false], [true, true], [false, true]]) {
    const { server, writes } = loadItemsServer(current)
    await server.updateMarketItem(ITEM_ID, { title: '상품', pass_excluded: value })
    const [write] = writes
    assert.equal(write.kind, 'update')
    assert.equal(Object.hasOwn(write.payload, 'pass_excluded'), expected, String(value))
    if (expected) assert.equal(write.payload.pass_excluded, value)
  }
  for (const [value, expected] of [[undefined, false], [true, true]]) {
    const { server, writes } = loadItemsServer(current)
    await server.createMarketItem({ workspace_subject: 'korean', category_item_id: CATEGORY_ID, title: '새 상품', pass_excluded: value })
    assert.equal(writes[0].kind, 'insert')
    assert.equal(Object.hasOwn(writes[0].payload, 'pass_excluded'), expected, String(value))
  }
})

// ── 관리자 route: 본문 passExcluded → 저장, 바뀐 경우에만 작업 기록 ─────────────────────────────────
function loadItemRoute(path, { currentItem = current, savedItem } = {}) {
  const audits = []
  const updates = []
  const creates = []
  const { route } = loadRoute(path, {
    mocks: {
      '@/lib/admin-workspace': { resolveAdminWorkspaceSubject: () => 'korean' },
      '@/lib/market-categories-server': { getMarketCategoryItemWorkspaceSubject: async () => 'korean', listMarketCategorySubtreeIdsForAdmin: async () => [] },
      '@/lib/market-item-cleanup': { deleteOrHideMarketItem: async () => ({ result: 'deleted' }) },
      '@/lib/admin-audit-log-server': { recordAdminAudit: async (entry) => { audits.push(entry); return true }, alertAdminAuditFailure: async () => {} },
      '@/lib/market-items-server': {
        getMarketItemById: async () => currentItem,
        updateMarketItem: async (_id, input) => { updates.push(input); return savedItem ?? { ...currentItem, ...(input.pass_excluded === undefined ? {} : { pass_excluded: input.pass_excluded }) } },
        createMarketItem: async (input) => { creates.push(input); return { ...current, ...input, id: ITEM_ID } },
        listMarketItemsForAdmin: async () => [],
      },
    },
  })
  return { route, audits, updates, creates }
}

const patchBody = (extra = {}) => ({ title: '상품', pdfPrice: 0, hwpPrice: 0, zipPrice: 0, ...extra })
const call = (route, method, body) => route[method](
  new Request(`http://localhost/api/admin/market/items/${ITEM_ID}?subject=korean`, { method, body: JSON.stringify(body), headers: { 'Content-Type': 'application/json' } }),
  { params: Promise.resolve({ id: ITEM_ID }) }
)

test('PATCH: 제외로 바꾸면 저장하고 market_pass_item_exclusion_change 를 남긴다(전·후 값)', async () => {
  const { route, audits, updates } = loadItemRoute('src/app/api/admin/market/items/[id]/route.ts', { currentItem: { ...current, pass_excluded: false } })
  const response = await call(route, 'PATCH', patchBody({ passExcluded: true }))
  assert.equal(response.status, 200)
  assert.equal(updates[0].pass_excluded, true)
  assert.deepEqual(audits.map((entry) => entry.action), ['market_pass_item_exclusion_change'])
  assert.deepEqual([audits[0].targetType, audits[0].targetId, audits[0].details.before, audits[0].details.after], ['market_item', ITEM_ID, { pass_excluded: false }, { pass_excluded: true }])
})

test('PATCH: 값이 없거나 같으면 기록하지 않고, 값이 없으면 저장 입력에도 넣지 않는다(지금 저장 그대로)', async () => {
  const none = loadItemRoute('src/app/api/admin/market/items/[id]/route.ts')
  assert.equal((await call(none.route, 'PATCH', patchBody())).status, 200)
  assert.equal(none.updates[0].pass_excluded, undefined)
  assert.deepEqual(none.audits, [])
  const same = loadItemRoute('src/app/api/admin/market/items/[id]/route.ts', { currentItem: { ...current, pass_excluded: true } })
  assert.equal((await call(same.route, 'PATCH', patchBody({ passExcluded: true }))).status, 200)
  assert.deepEqual(same.audits, [])
  // 형식이 틀리면 400(저장 없음)
  const bad = loadItemRoute('src/app/api/admin/market/items/[id]/route.ts')
  assert.equal((await call(bad.route, 'PATCH', patchBody({ passExcluded: 'yes' }))).status, 400)
  assert.deepEqual(bad.updates, [])
})

test('POST: 처음부터 제외로 만들면 기록, 값이 없으면 DB 기본값(열을 넘기지 않음)', async () => {
  const body = { title: '새 상품', categoryItemId: CATEGORY_ID, pdfPrice: 0, hwpPrice: 0, zipPrice: 0 }
  const excluded = loadItemRoute('src/app/api/admin/market/items/route.ts')
  assert.equal((await call(excluded.route, 'POST', { ...body, passExcluded: true })).status, 201)
  assert.equal(excluded.creates[0].pass_excluded, true)
  assert.deepEqual(excluded.audits.map((entry) => [entry.action, entry.details.after]), [['market_pass_item_exclusion_change', { pass_excluded: true }]])
  const plain = loadItemRoute('src/app/api/admin/market/items/route.ts')
  assert.equal((await call(plain.route, 'POST', body)).status, 201)
  assert.equal(plain.creates[0].pass_excluded, undefined)
  assert.deepEqual(plain.audits, [])
})

test('작업 기록 이름은 ADMIN_AUDIT_ACTIONS 에 있고 앱 route 만 남긴다(상품 조회 함수 파일에서는 남기지 않음)', () => {
  const { ADMIN_AUDIT_ACTIONS } = load('src/lib/admin-audit-log.ts')
  assert.ok(ADMIN_AUDIT_ACTIONS.market_pass_item_exclusion_change)
  assert.doesNotMatch(read('src/lib/market-items-server.ts'), /recordAdminAudit|market_pass_item_exclusion_change/)
})

// ── 편집 화면 ────────────────────────────────────────────────────────────────────────────────────
test('편집 폼: 불러온 값으로 체크, 새 상품은 포함, 바꾼 경우에만 저장 본문에 넣는다', () => {
  const form = load('src/app/(admin)/admin/market/products/_lib/product-form.ts')
  const empty = form.buildEmptyForm()
  assert.deepEqual([empty.passExcluded, empty.savedPassExcluded], [false, false])
  const edited = form.buildEditForm({ ...current, pass_excluded: true })
  assert.deepEqual([edited.passExcluded, edited.savedPassExcluded], [true, true])
  // DB 적용 전 행(열 없음)은 포함
  const legacy = form.buildEditForm(current)
  assert.deepEqual([legacy.passExcluded, legacy.savedPassExcluded], [false, false])
  const hook = read('src/app/(admin)/admin/market/products/_hooks/use-product-form.ts')
  assert.match(hook, /\.\.\.\(form\.passExcluded !== form\.savedPassExcluded \? \{ passExcluded: form\.passExcluded \} : \{\}\),/)
  const section = read('src/app/(admin)/admin/market/products/_editor/basic-info-section.tsx')
  assert.match(section, /<Label htmlFor="product-pass-excluded">회원권 제외\(회원권으로 받을 수 없음\)<\/Label>/)
  assert.match(section, /onCheckedChange=\{\(checked\) => setForm\(\(current\) => \(\{ \.\.\.current, passExcluded: checked === true \}\)\)\}/)
})

test('목록 배지·복제 확인 창·복제본 편집 화면 안내(Q8: 복제본은 포함으로 만들어짐)', () => {
  const list = read('src/app/(admin)/admin/market/products/_list/product-list.tsx')
  assert.match(list, /\{item\.pass_excluded \? <AdminStatusBadge label="회원권 제외" tone="neutral" \/> : null\}/)
  assert.match(list, /\{duplicateTarget\?\.pass_excluded \? \(/)
  const section = read('src/app/(admin)/admin/market/products/_editor/basic-info-section.tsx')
  assert.match(section, /const isSessionCopy = Boolean\(form\.id && sessionCopyItemIds\.includes\(form\.id\)\)/)
  // 복제는 DB 함수가 한다 — 이 묶음은 복제 route·함수를 바꾸지 않는다(새 열은 DB 기본값 false)
  assert.doesNotMatch(read('src/app/api/admin/market/items/[id]/duplicate/route.ts'), /pass_excluded|passExcluded/)
})
