import assert from 'node:assert/strict'
import test from 'node:test'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import * as harness from './helpers/market-images-harness.mjs'

const { load } = harness

// 30번 묶음(쿠폰, 계획 docs/plan-bundle30-coupon.md 6-2·9절 단계 3a): 코드 1차 표시 — 쿠폰 원천·거래가 어디서도 '충전'으로 안 보이고,
// 문구(DB coupon_content)가 없으면 기존 공통 단어로 보이며, 1차 파일에는 새 DB 객체 이름이 없다(DB 적용 전에 배포할 수 있게).
// 코드 2차 경우(단계 3b — 계통 조회·탈퇴 회원 현금 정산 양식 6-6)는 이 파일 아래쪽 '코드 2차' 절.
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const sourceDisplay = load('src/lib/credit-source-display.ts')
const txDisplay = load('src/lib/credit-transaction-display.ts')
const kind = load('src/lib/admin-credit-transaction-kind.ts')
const report = load('src/lib/sales-report.ts', {
  '@/lib/admin-orders': load('src/lib/admin-orders.ts'),
  '@/lib/kst-period': load('src/lib/kst-period.ts'),
})

const couponLabels = { sourceLabel: '쿠폰', revokedSourceLabel: '쿠폰 / 회수' }
const couponTexts = { sourceLabel: '쿠폰', grantDescription: '쿠폰으로 크레딧 {크레딧}개 받음', revokeDescription: '쿠폰 크레딧 {크레딧}개 회수' }

test('원천 이름표: 쿠폰은 DB 문구, 회수되면 "쿠폰 / 회수", 문구가 없으면 기존 공통 단어 — "충전"·"환불" 아님', () => {
  const coupon = (status) => ({ status, plan: null, sourceCategory: 'coupon' })
  assert.equal(sourceDisplay.getCreditSourceCategoryLabel(coupon('active'), couponLabels), '쿠폰')
  assert.equal(sourceDisplay.getCreditSourceCategoryLabel(coupon('refunded'), couponLabels), '쿠폰 / 회수')
  assert.equal(sourceDisplay.getCreditSourceCategoryLabel(coupon('active')), '기타 지급')
  assert.equal(sourceDisplay.getCreditSourceCategoryLabel(coupon('active'), null), '기타 지급')
  assert.equal(sourceDisplay.getCreditSourceCategoryLabel(coupon('refunded')), '기타 지급 / 회수')
  for (const status of ['active', 'pending_refund', 'refunded']) {
    for (const labels of [couponLabels, null]) {
      assert.doesNotMatch(sourceDisplay.getCreditSourceCategoryLabel(coupon(status), labels), /충전|환불/)
    }
  }
  // 기존 분류는 그대로(쿠폰 이름표를 넘겨도 영향 없음)
  assert.equal(sourceDisplay.getCreditSourceCategoryLabel({ status: 'refunded', plan: null, sourceCategory: 'plan_purchase' }, couponLabels), '충전 상품 구매 / 환불')
  assert.equal(sourceDisplay.getCreditSourceCategoryLabel({ status: 'active', plan: null, sourceCategory: 'admin_grant' }, couponLabels), '관리자 지급')
})

test('"회수됨" 배지 판정: 회수된 쿠폰 원천·쿠폰 계통 재지급 원천(환불 완료 아님), 그 밖은 아님', () => {
  assert.equal(sourceDisplay.isRevokedCouponSource({ status: 'refunded', sourceCategory: 'coupon' }), true)
  assert.equal(sourceDisplay.isRevokedCouponSource({ status: 'refunded', sourceCategory: 'system_refund', originCategory: 'coupon' }), true, '쿠폰 계통 재지급')
  assert.equal(sourceDisplay.isRevokedCouponSource({ status: 'refunded', sourceCategory: 'system_refund' }), false, '계통을 모르면 기존 환불 완료')
  assert.equal(sourceDisplay.isRevokedCouponSource({ status: 'refunded', sourceCategory: 'system_refund', originCategory: 'plan_purchase' }), false)
  assert.equal(sourceDisplay.isRevokedCouponSource({ status: 'active', sourceCategory: 'coupon' }), false)
  assert.equal(sourceDisplay.isRevokedCouponSource({ status: 'refunded', sourceCategory: 'plan_purchase' }), false)
})

test('회원 거래: 쿠폰 지급은 DB 문구(없으면 "지급"), 쿠폰 회수는 "회수" — 어디서도 "충전"·"환불"로 안 보임', () => {
  const grant = { type: 'purchase', amount: 1000, description: '', resource_type: 'coupon_redemption', source: { source_category: 'coupon' } }
  assert.equal(txDisplay.getCreditTransactionTypeLabel(grant, couponTexts), '쿠폰')
  assert.equal(txDisplay.getCreditTransactionDescription(grant, couponTexts), '쿠폰으로 크레딧 1,000개 받음')
  assert.equal(txDisplay.getCreditTransactionTypeLabel(grant), '지급')
  assert.equal(txDisplay.getCreditTransactionDescription(grant), '크레딧 1,000개 지급')

  const revoke = { type: 'refund', amount: -700, description: '저장된 설명', resource_type: 'coupon_revoke', source: { source_category: 'coupon' } }
  assert.equal(txDisplay.getCreditTransactionTypeLabel(revoke, couponTexts), '회수')
  assert.equal(txDisplay.getCreditTransactionTypeLabel(revoke), '회수')
  assert.equal(txDisplay.getCreditTransactionDescription(revoke, couponTexts), '쿠폰 크레딧 700개 회수')
  assert.equal(txDisplay.getCreditTransactionDescription(revoke), '저장된 설명', '문구가 없으면 저장된 설명')
  // 쿠폰 계통 재지급 원천(분류 system_refund)의 회수 행
  const lineageRevoke = { ...revoke, source: { source_category: 'system_refund' } }
  assert.equal(txDisplay.getCreditTransactionTypeLabel(lineageRevoke, couponTexts), '회수')
  assert.equal(txDisplay.getCreditTransactionDescription(lineageRevoke, couponTexts), '쿠폰 크레딧 700개 회수')
  // 원천을 못 읽어도 resource_type 으로 회수
  assert.equal(txDisplay.getCreditTransactionTypeLabel({ ...revoke, source: null }), '회수')

  for (const tx of [grant, revoke, lineageRevoke]) {
    for (const texts of [couponTexts, null]) {
      assert.doesNotMatch(txDisplay.getCreditTransactionTypeLabel(tx, texts), /충전|환불/)
      assert.doesNotMatch(txDisplay.getCreditTransactionDescription(tx, texts), /충전/)
    }
  }
  // 쿠폰 원천에 되돌린 사용 취소(양수 refund)는 기존처럼 '환불'
  assert.equal(txDisplay.getCreditTransactionTypeLabel({ type: 'refund', amount: 300, description: '', source: { source_category: 'coupon' } }), '환불')
})

test('회원 거래 배지 색: 쿠폰은 이름표 글자가 아니라 거래 종류로(대표가 문구를 고쳐도 같은 색)', () => {
  assert.equal(txDisplay.getCreditTransactionBadgeTone({ resource_type: 'coupon_redemption' }, '이벤트 선물'), 'grant')
  assert.equal(txDisplay.getCreditTransactionBadgeTone({ resource_type: 'coupon_revoke' }, '아무 글자'), 'recovery')
  assert.equal(txDisplay.getCreditTransactionBadgeTone({}, '충전'), 'grant')
  assert.equal(txDisplay.getCreditTransactionBadgeTone({ resource_type: null }, '지급'), 'grant')
  assert.equal(txDisplay.getCreditTransactionBadgeTone({}, '회수'), 'recovery')
  assert.equal(txDisplay.getCreditTransactionBadgeTone({}, '사용'), 'neutral')
  const view = read('src/app/(solvook)/mypage/credits/_components/credits-view.tsx')
  assert.match(view, /getCreditTransactionBadgeTone\(transaction, label\)/)
  assert.doesNotMatch(view, /label === '충전' \|\| label === '지급'/, '글자 비교는 공용 함수로 옮김')
})

test('관리자 거래 종류: 쿠폰 지급·쿠폰 회수(쿠폰 계통 재지급 원천의 회수도 "관리자 회수"가 아님), 기존 분류 그대로', () => {
  const label = (type, amount, source_category, resource_type) => kind.getAdminCreditTransactionKind({ type, amount, source_category, resource_type }).label
  assert.equal(label('purchase', 1000, 'coupon', 'coupon_redemption'), '쿠폰 지급')
  assert.equal(label('refund', -500, 'coupon', 'coupon_revoke'), '쿠폰 회수')
  assert.equal(label('refund', -500, 'system_refund', 'coupon_revoke'), '쿠폰 회수', 'resource_type 판정이 분류 판정보다 먼저')
  assert.equal(label('refund', -500, 'coupon', null), '쿠폰 회수', '분류 coupon 음수 refund 는 "환불 회수"가 아님')
  assert.equal(label('refund', 500, 'coupon', null), '사용 취소')
  assert.equal(kind.getAdminCreditTransactionKind({ type: 'refund', amount: -500, source_category: 'coupon', resource_type: 'coupon_revoke' }).tone, 'red')
  // 기존 그대로
  assert.equal(label('refund', -300, 'admin_grant', null), '관리자 회수')
  assert.equal(label('refund', -300, 'system_refund', null), '관리자 회수')
  assert.equal(label('refund', -300, 'plan_purchase', null), '환불 회수')
  assert.equal(label('purchase', 300, 'plan_purchase', null), '충전')
  assert.equal(kind.getAdminCreditTransactionKind({ type: 'purchase', amount: 1, source_category: 'admin_grant' }).label, '관리자 지급', 'resource_type 없이 불러도 됨')
  assert.ok(!kind.ADMIN_GRANT_SOURCE_CATEGORIES.includes('coupon'), '쿠폰 원천에 기존 관리자 회수 버튼이 뜨지 않게')
  assert.deepEqual({ ...kind.ADMIN_COUPON_SOURCE_LABELS }, couponLabels)
  // 거래를 읽는 곳이 resource_type 을 싣는다
  assert.match(read('src/lib/admin-member-detail-server.ts'), /created_at, resource_type, source:credit_sources!credit_transactions_source_id_fkey/)
  assert.match(read('src/lib/admin-credit-transactions-server.ts'), /TRANSACTION_COLUMNS = '[^']*resource_type/)
  const credits = read('src/app/(admin)/admin/credits/credits-client.tsx')
  assert.match(credits, /결제 충전, 관리자 지급, 쿠폰, 환불 지급 — 원화 매출은 판매 보고서·대시보드 순 충전 매출/)
  assert.match(credits, /결제 환불·관리자 회수·쿠폰 회수로 빠진 크레딧/)
})

test('판매 보고서: 쿠폰 이름표, 잔액 쿠폰 키가 있을 때만 "그중 쿠폰" 줄(옛 응답은 줄 없음)', () => {
  assert.equal(report.CREDIT_CATEGORY_LABELS.coupon, '쿠폰')
  assert.equal(report.CREDIT_CATEGORY_LABELS.coupon_reissue, '쿠폰 계통 자료 환불 재지급')
  assert.equal(report.CREDIT_FLOW_LINE_LABELS.coupon_revoke, '쿠폰 회수')
  const flow = {
    lines: [
      { line: 'grant', category: 'coupon', subject: null, purchaseType: null, count: 2, credits: 2000 },
      { line: 'grant', category: 'coupon_reissue', subject: null, purchaseType: null, count: 1, credits: 300 },
      { line: 'coupon_revoke', category: null, subject: null, purchaseType: null, count: 1, credits: -700 },
    ],
    balance: { active: 5000, pendingRefund: 0, at: '2026-12-03T00:00:00Z' },
    warnings: [],
  }
  const oldRows = report.buildCreditRows(flow)
  assert.deepEqual(oldRows.slice(0, 3).map((row) => [row.line, row.category]),
    [['지급', '쿠폰'], ['지급', '쿠폰 계통 자료 환불 재지급'], ['쿠폰 회수', '']])
  assert.equal(oldRows.length, 5, '잔액 줄 2개만')
  assert.ok(!oldRows.some((row) => row.line.includes('쿠폰 —')))
  for (const row of oldRows) assert.notEqual(row.category, 'coupon', '원문 코드값으로 보이지 않음')

  const rows = report.buildCreditRows({ ...flow, balance: { ...flow.balance, coupon: 1200 } })
  assert.equal(rows.length, 6)
  assert.deepEqual(rows.at(-1), { line: '잔액(내려받은 시각, 그중 쿠폰 — 미사용 쿠폰 크레딧)', category: '', subject: '', purchaseType: '', count: null, credits: 1200 })
  const zero = report.buildCreditRows({ ...flow, balance: { ...flow.balance, coupon: 0 } })
  assert.equal(zero.at(-1).credits, 0, '0 이어도 키가 있으면 줄을 보인다')
})

test('회원 크레딧 화면: 문구는 DB coupon_content, 거래에 resource_type, 쿠폰 원천 환불 안내·거르기·배지', () => {
  const page = read('src/app/(solvook)/mypage/credits/page.tsx')
  assert.match(page, /\.eq\('key', COUPON_CONTENT_SETTING_KEY\)\.maybeSingle\(\)/)
  assert.match(page, /return parseCouponContent\(data\?\.value \?\? null\)/)
  assert.match(page, /'id, type, amount, balance_after, description, created_at, resource_type, source:credit_sources\(source_category\)'/)
  assert.match(page, /resource_type: tx\.resource_type,/)
  assert.match(page, /source\.source_category === 'coupon' && couponContent\s*\?\s*couponContent\.member\.refundBlocked/)
  assert.match(page, /couponContent=\{couponContent\}/)
  const view = read('src/app/(solvook)/mypage/credits/_components/credits-view.tsx')
  // 코드 2차: 계통(originCategory)도 넘긴다 — 쿠폰 계통 재지급 원천의 '회수됨' 배지
  assert.match(view, /isRevokedCouponSource\(\{ status: source\.status, sourceCategory: source\.source_category, originCategory: source\.originCategory \}\)/)
  assert.match(view, /\{couponContent\?\.member\.revokedBadge \?\? '회수'\}/)
  assert.match(view, /\.\.\.\(couponContent \? \[\{ value: 'coupon', label: couponContent\.member\.filterLabel \}\] : \[\]\)/)
  assert.match(view, /getCreditTransactionDescription\(tx, couponTexts\)/)
  assert.equal((view.match(/\}, couponTexts\)\}/g) ?? []).length, 2, '원천 이름표 두 곳에 문구를 넘김')
  // 옛 화면(꺼짐)도 같은 배지 분기
  assert.match(read('src/app/legacy/mypage/credits/credits-client.tsx'), /isRevokedCouponSource\(\{ status: source\.status, sourceCategory: source\.source_category \}\)/)
  // 자료 환불 대표 정산 화면: 회수된 쿠폰 원천 안내(7-2)
  const owner = read('src/app/(admin)/admin/refunds/market-refunds-client.tsx')
  assert.match(owner, /isRevokedCouponSource\(\{ status: source\.status, sourceCategory: source\.category, originCategory: source\.originCategory \}\)/)
  assert.match(owner, /회수된 쿠폰 크레딧입니다 — &apos;지급 안 함&apos;을 권합니다/)
})

// ---------------------------------------------------------------------------------------------------------------
// 1차 파일에 새 DB 객체 이름이 없음(8-5 1 — DB 보다 먼저 운영에 나가도 없는 함수·표를 부르지 않게)
// ---------------------------------------------------------------------------------------------------------------
const FIRST_STAGE_FILES = [
  'src/lib/coupon-code.ts',
  'src/lib/coupon-content.ts',
  'src/lib/credit-source-display.ts',
  'src/lib/credit-transaction-display.ts',
  'src/lib/admin-credit-transaction-kind.ts',
  'src/lib/admin-member-detail-server.ts',
  'src/lib/sales-report.ts',
  'src/lib/sales-report-server.ts',
  'src/app/(admin)/admin/credits/credits-client.tsx',
  'src/app/(admin)/admin/users/[id]/page.tsx',
  'src/app/(admin)/admin/refunds/market-refunds-client.tsx',
  'src/app/(solvook)/mypage/credits/page.tsx',
  'src/app/(solvook)/mypage/credits/_components/credits-view.tsx',
  'src/app/legacy/mypage/credits/credits-client.tsx',
]
// 코드 2차(단계 3b)에서 새 DB 객체를 부르게 될 1차 파일 → 그때 허용할 이름.
// U4(코드 2차): 계통 조회는 서버 도우미(src/lib/coupon-server.ts)가 부르므로 회원 크레딧 page·회원 상세 서버에는 DB 이름이 들어가지 않는다(빈 목록 그대로).
// 관리자 회원 상세 page 의 'coupons' 는 표가 아니라 '쿠폰 화면에서 회수' 링크 주소(/admin/coupons)와 권한 이름(coupons.manage)이다.
const SECOND_STAGE_ALLOWED = {
  'src/app/(solvook)/mypage/credits/page.tsx': [],
  'src/lib/admin-member-detail-server.ts': [],
  'src/app/(admin)/admin/users/[id]/page.tsx': ['coupons'],
  // 단계 4 쿠폰 등록 카드가 부르는 회원 route 주소(/api/credits/coupons/redeem) — 표 이름이 아니다. 카드는 설정 스위치가 켜져 있을 때만 그린다.
  'src/app/(solvook)/mypage/credits/_components/credits-view.tsx': ['coupons'],
}
// 계획서 4-2·5절의 새 표·함수·트리거·정책 이름(M2·M3 파일이 생기면 그 파일에서 뽑은 이름이 더해진다).
const PLAN_NEW_DB_OBJECTS = [
  'coupons', 'coupon_codes', 'coupon_code_batches', 'coupon_distributions', 'coupon_distribution_assignments',
  'coupon_redemptions', 'coupon_revocations', 'coupon_revocation_items', 'coupon_redeem_attempts',
  'coupon_actor_allowed', 'coupon_normalize_code', 'coupon_generate_code', 'coupon_policy_value', 'coupon_revoke_batch_size',
  'coupon_content_value', 'credit_source_origin_category', 'list_coupon_lineage_sources', 'market_order_credit_origin_split',
  'create_coupon', 'generate_coupon_codes', 'take_coupon_codes', 'set_coupon_distribution_assignee', 'cancel_coupon_code_distribution',
  'reveal_taken_coupon_codes', 'redeem_coupon', 'set_coupon_status', 'revoke_coupon_credits', 'set_coupon_policy', 'save_coupon_content',
  'get_coupon_detail', 'list_coupon_codes', 'list_coupon_distributions', 'preview_coupon_revoke',
  'guard_coupon_code_mutation', 'guard_coupon_distribution_mutation',
  'system_settings_coupon_policy_no_client_write', 'system_settings_coupon_content_no_client_write',
]
const BUNDLE30_MIGRATIONS = ['20261230100000', '20261230101000', '20261230102000', '20261230103000']

function namesCreatedIn(sql) {
  const pattern = /CREATE\s+(?:OR\s+REPLACE\s+)?(?:TABLE|FUNCTION|POLICY|TRIGGER)\s+(?:IF\s+NOT\s+EXISTS\s+)?(?:public\.)?"?([a-z_][a-z0-9_]*)/gi
  return [...sql.matchAll(pattern)].map((match) => match[1].toLowerCase())
}

function newDbObjectNames() {
  const migrations = readdirSync(new URL('../supabase/migrations/', import.meta.url)).filter((name) => name.endsWith('.sql')).sort()
  const isBundle30 = (name) => BUNDLE30_MIGRATIONS.some((version) => name.startsWith(version))
  const earlier = new Set(migrations.filter((name) => !isBundle30(name) && name < BUNDLE30_MIGRATIONS[0])
    .flatMap((name) => namesCreatedIn(read(`supabase/migrations/${name}`))))
  const fromBundle30 = migrations.filter(isBundle30)
    .flatMap((name) => namesCreatedIn(read(`supabase/migrations/${name}`)))
    .filter((name) => !earlier.has(name))
  return [...new Set([...PLAN_NEW_DB_OBJECTS, ...fromBundle30])]
}

test('1차 파일 목록에 새 DB 객체 이름 문자열이 없음(2차 파일은 허용 표에 적은 이름만)', () => {
  const names = newDbObjectNames()
  assert.ok(names.includes('redeem_coupon') && names.includes('coupon_redemptions') && names.includes('list_coupon_lineage_sources'))
  for (const path of FIRST_STAGE_FILES) {
    assert.ok(existsSync(new URL(`../${path}`, import.meta.url)), path)
    const text = read(path)
    const allowed = SECOND_STAGE_ALLOWED[path] ?? []
    for (const name of names) {
      if (allowed.includes(name)) continue
      assert.ok(!new RegExp(`(?<![A-Za-z0-9_])${name}(?![A-Za-z0-9_])`).test(text), `${path} 에 새 DB 객체 이름 ${name}`)
    }
  }
  for (const path of Object.keys(SECOND_STAGE_ALLOWED)) assert.ok(FIRST_STAGE_FILES.includes(path), path)
})

// ---------------------------------------------------------------------------------------------------------------
// 코드 2차(단계 3b): 계통 조회(회원 크레딧·관리자 회원 상세·대표 정산)와 탈퇴 회원 현금 정산 양식(6-6)
// ---------------------------------------------------------------------------------------------------------------
const origin = load('src/lib/coupon-credit-origin.ts')
const MEMBER = '11111111-1111-4111-8111-111111111111'

test('2차 회원 크레딧: 계통은 서비스 키 도우미로(환불 재지급·refunded 원천이 있을 때만), 실패하면 계통 없이 그림', () => {
  const page = read('src/app/(solvook)/mypage/credits/page.tsx')
  assert.match(page, /import \{ readCouponLineageSources \} from '@\/lib\/coupon-server'/)
  assert.match(page, /\.some\(\(source\) => source\.source_category === 'system_refund' && source\.status === 'refunded'\)/)
  // 회원 id 는 세션 값(getRequestAuthUserId)
  assert.match(page, /await readCouponLineageSources\(userId\)\.then\(/)
  assert.match(page, /console\.error\('\[mypage credits\] 쿠폰 계통 조회 실패'[^\n]*\n\s*return null/)
  assert.match(page, /originCategory: couponLineageIds\?\.has\(source\.id\) \? 'coupon' : null,/)
  // 계통이 없으면(null) 쿠폰 계통 재지급 원천은 기존 '환불 완료' 배지, 계통이 있으면 '회수됨'
  const revoked = (originCategory) => sourceDisplay.isRevokedCouponSource({ status: 'refunded', sourceCategory: 'system_refund', originCategory })
  assert.equal(revoked(null), false)
  assert.equal(revoked('coupon'), true)
  // 서버 도우미: 목록 함수를 회원 id 하나로 부르고, 결과 모양을 검사한다
  const calls = []
  const server = load('src/lib/coupon-server.ts', {
    '@/lib/supabase/bypass': { createAdminClient: () => ({ rpc: async (name, args) => { calls.push([name, args]); return { data: [{ source_id: 's1', coupon_id: 'c1' }, { source_id: 's2', coupon_id: null }, { nope: 1 }], error: null } } }) },
    '@/lib/coupon-content': load('src/lib/coupon-content.ts'),
  })
  return server.readCouponLineageSources(MEMBER).then((rows) => {
    assert.deepEqual(calls, [['list_coupon_lineage_sources', { p_user_id: MEMBER }]])
    assert.deepEqual(rows, [{ sourceId: 's1', couponId: 'c1' }, { sourceId: 's2', couponId: null }])
  })
})

function loadMemberDetail(lineage) {
  const { createFakeAdmin } = harness
  const handler = ({ table }) => {
    if (table === 'profiles') return { data: { id: MEMBER, email: 'm@example.com', display_tag: null, phone: null, created_at: '2026-12-01T00:00:00Z', provider: 'email', is_admin: false, withdrawn_at: null }, error: null }
    if (table === 'credit_sources') return { data: [{ id: 'src-coupon', source_category: 'coupon' }, { id: 'src-reissue', source_category: 'system_refund' }], error: null }
    return { data: [], count: 0, error: null }
  }
  const { client } = createFakeAdmin(handler)
  const errors = []
  const server = load('src/lib/admin-member-detail-server.ts', {
    '@/lib/supabase/bypass': { createAdminClient: () => client },
    '@/lib/payment-orders-server': { createPaymentAdminClient: () => client },
    '@/lib/credit-balance': { getCreditBalanceSnapshot: async () => ({ spendableBalance: 100, expiredBalance: 0, nextExpirationAt: null, databaseNow: '2026-12-03T00:00:00Z' }) },
    '@/lib/admin-orders-server': {},
    '@/lib/admin-orders': load('src/lib/admin-orders.ts'),
    '@/lib/payment-review-actions': {},
    '@/lib/admin-permissions': load('src/lib/admin-permissions.ts'),
    '@/lib/signup-consent-server': {},
    '@/lib/member-withdrawal-server': {},
    '@/lib/member-withdrawal': {},
    '@/lib/withdrawn-member-redaction-server': {},
    '@/lib/admin-member-suspension-server': {},
    '@/lib/coupon-server': { readCouponLineageSources: lineage },
  }, errors)
  return { server, errors }
}

test('2차 관리자 회원 상세: 계통 조회가 예외를 내도 readCredits 가 잡아 couponLineage null — 크레딧 구역은 failed 가 아님', async () => {
  const access = { userId: 'admin-2', role: 'staff', grants: { 'credits.view': {} } }
  const failing = loadMemberDetail(async () => { throw new Error('rpc down') })
  const failed = await failing.server.getAdminMemberDetail(access, MEMBER)
  assert.equal(failed.credits.failed, false)
  assert.equal(failed.credits.data.couponLineage, null)
  assert.deepEqual(failed.credits.data.sources.map((source) => source.id), ['src-coupon', 'src-reissue'], '원천 목록은 그대로')
  assert.equal(failed.credits.data.spendableBalance, 100)
  assert.ok(failing.errors.some(([message]) => String(message).includes('쿠폰 계통')))

  const ok = loadMemberDetail(async (userId) => {
    assert.equal(userId, MEMBER)
    return [{ sourceId: 'src-coupon', couponId: 'coupon-1' }, { sourceId: 'src-reissue', couponId: null }]
  })
  const detail = await ok.server.getAdminMemberDetail(access, MEMBER)
  assert.deepEqual(detail.credits.data.couponLineage, { 'src-coupon': 'coupon-1', 'src-reissue': null })

  // 화면: 쿠폰 계통 원천은 기존 회수 버튼 대신 링크(쿠폰 id 가 없으면 목록으로), coupons.manage 가 있을 때만
  const page = read('src/app/(admin)/admin/users/[id]/page.tsx')
  assert.match(page, /const canRevokeCoupons = hasAdminPermission\(access, 'coupons\.manage'\)/)
  assert.match(page, /source\.source_category === 'coupon' \|\| \(credits\.couponLineage && source\.id in credits\.couponLineage\)\s*\? \(canRevokeCoupons \? \(/)
  assert.match(page, /href=\{credits\.couponLineage\?\.\[source\.id\] \? `\/admin\/coupons\/\$\{credits\.couponLineage\[source\.id\]\}` : '\/admin\/coupons'\}/)
  assert.match(page, />\s*쿠폰 화면에서 회수\s*<\/Link>/)
  // 계통 RPC 이름은 서버 도우미에만(회원 상세 lib 에는 .rpc( 가 없다 — 조회 전용 계약 그대로)
  assert.doesNotMatch(read('src/lib/admin-member-detail-server.ts'), /\.rpc\(/)
})

test('2차 대표 정산(자료 환불): 회수된 쿠폰 계통 재지급 원천도 안내 — 계통은 그런 원천이 있을 때만 읽고 실패하면 분류만', () => {
  const lib = read('src/lib/market-refunds.ts')
  const owner = lib.slice(lib.indexOf('export async function getMarketRefundOwnerContext'))
  assert.match(owner, /if \(sourceRows\.some\(\(source\) => source\.source_category === 'system_refund' && source\.status === 'refunded'\)\) \{/)
  assert.match(owner, /\.rpc\('list_coupon_lineage_sources', \{ p_user_id: request\.user_id \}\)/)
  assert.match(owner, /originCategory: couponLineageIds\?\.has\(source\.id\) \? 'coupon' as const : null,/)
  assert.equal(sourceDisplay.isRevokedCouponSource({ status: 'refunded', sourceCategory: 'system_refund', originCategory: 'coupon' }), true)
})

const split = (paid, coupon, otherFree = [0, 0, 0], unknown = [0, 0, 0], prior = { count: 0, amountWon: 0 }) => {
  const amounts = ([consumed, refunded, remaining]) => ({ consumed, refunded, remaining })
  const buckets = { paid: amounts(paid), coupon: amounts(coupon), otherFree: amounts(otherFree), unknown: amounts(unknown) }
  const charged = Object.values(buckets).reduce((sum, bucket) => sum + bucket.consumed, 0)
  const committed = Object.values(buckets).reduce((sum, bucket) => sum + bucket.refunded, 0)
  return { ...buckets, chargedCredits: charged, committedCredits: committed, priorCashRefunds: prior }
}

test('2차 6-6 현금 정산 양식 판정: remaining 기준 — 쿠폰·무상·확인 불가 남은 몫이 있으면 확인 칸 필수', () => {
  const check = (raw) => origin.checkWithdrawnCashRefundOrigin(origin.parseMarketOrderCreditOrigin(raw))
  // 남은 몫에 쿠폰 → 칸 필수
  assert.deepEqual(check(split([5000, 0, 5000], [3000, 0, 3000])), { originUnknown: false, confirmRequired: true, noPaidRemaining: false, priorCashRefund: null })
  // consumed 에 유상이 있어도 remaining 유상 0·쿠폰 5,000(충전분 먼저 복구된 부분 환불 뒤) → 칸 필수 + '남은 몫에 유상 없음'
  assert.deepEqual(check(split([5000, 5000, 0], [5000, 0, 5000])), { originUnknown: false, confirmRequired: true, noPaidRemaining: true, priorCashRefund: null })
  // 남은 몫이 유상뿐 → 칸 없음
  assert.deepEqual(check(split([5000, 0, 5000], [2000, 2000, 0])), { originUnknown: false, confirmRequired: false, noPaidRemaining: false, priorCashRefund: null })
  // 확인 불가 U ≥ 1 → 칸 필수
  assert.equal(check(split([5000, 0, 5000], [0, 0, 0], [0, 0, 0], [1, 0, 1])).confirmRequired, true)
  // 그 밖의 무상(연결 없는 환불 재지급 포함 — DB 가 otherFree 로 보냄) → 칸 필수
  assert.equal(check(split([5000, 0, 5000], [0, 0, 0], [700, 0, 700])).confirmRequired, true)
  // 앞선 현금 정산 기록 → 경고 값
  assert.deepEqual(check(split([5000, 0, 5000], [0, 0, 0], undefined, undefined, { count: 2, amountWon: 9900 })).priorCashRefund, { count: 2, amountWon: 9900 })
  // 출처 실패(null)·모양이 틀림 → 경고·칸 필수
  for (const raw of [null, undefined, 'x', { ...split([1, 0, 1], [0, 0, 0]), coupon: { consumed: -1, refunded: 0, remaining: 0 } }, { ...split([1, 0, 1], [0, 0, 0]), priorCashRefunds: null }]) {
    assert.deepEqual(check(raw), { originUnknown: true, confirmRequired: true, noPaidRemaining: false, priorCashRefund: null })
  }
  // 기록 details 의 스냅샷(계통 4개 × 쓴·환불·남은 몫), 출처를 모르면 null
  const parsed = origin.parseMarketOrderCreditOrigin(split([5000, 5000, 0], [5000, 0, 5000]))
  assert.deepEqual(JSON.parse(origin.buildCreditOriginSnapshot(parsed)), {
    paid: { consumed: 5000, refunded: 5000, remaining: 0 },
    coupon: { consumed: 5000, refunded: 0, remaining: 5000 },
    otherFree: { consumed: 0, refunded: 0, remaining: 0 },
    unknown: { consumed: 0, refunded: 0, remaining: 0 },
  })
  assert.ok(origin.buildCreditOriginSnapshot(parsed).length <= 1000, '기록 route 의 글자 값 1,000자 안')
  assert.equal(origin.buildCreditOriginSnapshot(null), null)
  assert.deepEqual(Object.values(origin.CREDIT_ORIGIN_BUCKET_LABELS), ['유상(충전)', '쿠폰 계통', '그 밖의 무상', '확인 불가'])
})

test('2차 6-6 현금 정산 양식 화면: 남은 몫 표시·확인 칸이 기록 버튼을 막음·경고·details 에 credit_origin', () => {
  const dialog = read('src/app/(admin)/admin/orders/market-exception-refund-dialog.tsx')
  const form = dialog.slice(dialog.indexOf('function WithdrawnCashRefundForm'))
  assert.match(form, /const origin = parseMarketOrderCreditOrigin\(context\.creditOrigin\)/)
  // 문구(DB)를 못 읽어도 확인 칸은 필수(안전 쪽)
  assert.match(form, /const originConfirmRequired = originCheck\.confirmRequired \|\| couponTexts === null/)
  assert.match(form, /&& \(!originConfirmRequired \|\| originConfirmed\)/)
  assert.match(form, /disabled=\{submitting \|\| !ready\}/)
  assert.match(form, /아직 환불 안 된 몫: \{creditOriginLine\(origin, 'remaining'\)\}/)
  assert.match(form, /쓴 몫: \{creditOriginLine\(origin, 'consumed'\)\}/)
  assert.match(form, /이미 환불된 몫: \{creditOriginLine\(origin, 'refunded'\)\}/)
  assert.match(form, /couponTexts\.withdrawnCashRefundOriginUnknown : CREDIT_ORIGIN_FALLBACK_WARNING/)
  assert.match(form, /couponTexts\.withdrawnCashRefundNotice/)
  assert.match(form, /couponTexts\?\.withdrawnCashRefundConfirm \?\? CREDIT_ORIGIN_FALLBACK_CONFIRM/)
  assert.match(form, /origin && originCheck\.noPaidRemaining \? \(\s*<AdminNotice kind="warning">남은 몫에 유상\(충전\) 크레딧이 없어요\.<\/AdminNotice>/)
  assert.match(form, /originCheck\.priorCashRefund \? \(\s*<AdminNotice kind="warning">\s*이 주문에 이미 현금 정산 기록이 있어요/)
  assert.match(form, /credit_origin: buildCreditOriginSnapshot\(origin\), credit_origin_confirmed: originConfirmed \}/)
  // 문구는 GET route 가 탈퇴 회원 주문일 때만 DB 에서 읽어 싣는다
  const route = read('src/app/api/admin/market/orders/[id]/exception-refund/route.ts')
  assert.match(route, /const couponAdminTexts = context\.memberWithdrawn \? \(await readCouponContentForAdmin\(\)\)\?\.admin \?\? null : null/)
})

test('2차 6-6 주문 환불 문맥: 탈퇴 회원일 때만 서비스 키로 계통 나눔을 부르고, 실패하면 creditOrigin null', async () => {
  const run = async ({ withdrawn, rpcError = null }) => {
    const { createFakeAdmin } = harness
    const order = { id: 'order-1', user_id: MEMBER, item_id: 'item-1', purchase_type: 'single', status: 'completed', charged_credits: 1000, refund_committed_credits: 0, refunded_credits: 0, created_at: '2026-12-01T00:00:00Z' }
    const handler = ({ table, ops }) => {
      if (table === 'market_purchase_orders' && ops.some(([name]) => name === 'maybeSingle')) return { data: order, error: null }
      if (table === 'profiles') return { data: { withdrawn_at: withdrawn ? '2026-12-02T00:00:00Z' : null }, error: null }
      return { data: table === 'market_items' ? { title: '자료' } : [], error: null }
    }
    const { client, calls } = createFakeAdmin(handler, { rpc: (name) => (name === 'market_order_credit_origin_split'
      ? (rpcError ? { data: null, error: rpcError } : { data: split([1000, 0, 1000], [0, 0, 0]), error: null })
      : { data: [], error: null }) })
    const errors = []
    const refunds = load('src/lib/market-refunds.ts', {
      '@/lib/credits': {},
      '@/lib/supabase/bypass': { createAdminClient: () => client },
      '@/lib/workspace-subject': load('src/lib/workspace-subject.ts'),
      '@/lib/market-purchase-policy': load('src/lib/market-purchase-policy.ts'),
      '@/lib/market-purchase-policy-server': {},
    }, errors)
    const context = await refunds.getMarketOrderRefundContext('order-1')
    return { context, rpcNames: calls.filter((call) => call.type === 'rpc').map((call) => [call.name, call.args]) }
  }
  const member = await run({ withdrawn: false })
  assert.equal(member.context.creditOrigin, null)
  assert.ok(!member.rpcNames.some(([name]) => name === 'market_order_credit_origin_split'), '탈퇴 회원이 아니면 부르지 않음')
  const withdrawn = await run({ withdrawn: true })
  assert.deepEqual(withdrawn.rpcNames.filter(([name]) => name === 'market_order_credit_origin_split'), [['market_order_credit_origin_split', { p_order_id: 'order-1' }]])
  assert.equal(withdrawn.context.creditOrigin.paid.remaining, 1000)
  const failedSplit = await run({ withdrawn: true, rpcError: { code: 'XX000', message: 'boom' } })
  assert.equal(failedSplit.context.creditOrigin, null)
  assert.equal(failedSplit.context.memberWithdrawn, true)
})
