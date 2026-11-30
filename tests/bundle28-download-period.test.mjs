import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync, readdirSync, statSync } from 'node:fs'
import { join } from 'node:path'
import { load, createFakeAdmin, marketImages, NextResponse } from './helpers/market-images-harness.mjs'

// 28번 계획(docs/plan-bundle28-download-period.md) 12-3 '계약·단위(TS)': 기한 계산, 권한 고르기와 화면용 다섯 값, 정책 해석·저장 검사,
// 환불 기간의 주문 고정, 결제 응답의 주문별 날짜, 관리자 숫자 저장. 동의 원문·지문은 bundle28-download-period-consent.test.mjs,
// 다운로드 route 의 응답과 관리자 진단의 대조는 market-download-diagnosis.test.mjs 가 본다.
const ROOT = new URL('../', import.meta.url).pathname
const read = (path) => readFileSync(join(ROOT, path), 'utf8')

const rules = load('src/lib/market-refund-rules.ts')
const period = load('src/lib/market-download-period.ts')
const purchase = load('src/lib/market-purchase.ts', { '@/lib/market-items-server': {} })
const policy = load('src/lib/market-purchase-policy.ts')
const pointPolicyLib = load('src/lib/point-charge-policy.ts', { '@/lib/payment-constants': { MAX_POINT_CHARGE_AMOUNT: 100000 } })
const consentLib = load('src/lib/checkout-consent.ts', { '@/lib/point-charge-policy': pointPolicyLib })
const workspaceSubject = load('src/lib/workspace-subject.ts')

const kst = (text) => new Date(`${text}+09:00`)
const iso = (text) => kst(text).toISOString()

// ───── 1. 기한 계산(1-4): 세 기간 모두 '기준일의 다음 날부터 N일째 되는 날 24:00 한국 시간' ─────
test('기한 계산 표: 23:59:59·00:00:00 경계에서 보관·받은 뒤·환불이 같은 식(N = 1·7·30)', () => {
  const table = [
    // [기준 시각(KST), N, 마감(KST)]
    ['2026-12-01T14:00:00', 30, '2027-01-01T00:00:00'], // N = 30(시행 전에 산 주문의 환불 기간) → 12월 31일 24시
    ['2026-12-01T14:00:00', 7, '2026-12-09T00:00:00'], // 12월 1일 구매: 받기 전 기한(보관 7)·환불 7·산 날 받은 경우의 받은 뒤 7 → 모두 12월 8일 24시
    ['2026-12-01T23:59:59', 7, '2026-12-09T00:00:00'],
    ['2026-12-02T00:00:00', 7, '2026-12-10T00:00:00'],
    ['2026-12-08T23:59:00', 7, '2026-12-16T00:00:00'], // 구매 뒤 7일째 23:59 에 처음 받음 → 12월 15일 24시(구매 뒤 14일째)
    ['2026-12-30T23:30:00', 7, '2027-01-07T00:00:00'], // 해를 넘기는 경계
    ['2026-12-31T00:10:00', 7, '2027-01-08T00:00:00'],
    ['2026-12-31T23:59:59', 1, '2027-01-02T00:00:00'],
    ['2027-01-01T00:00:00', 1, '2027-01-03T00:00:00'],
    ['2026-12-01T00:00:00', 30, '2027-01-01T00:00:00'],
  ]
  for (const [base, days, deadline] of table) {
    assert.equal(rules.marketRefundDeadline(kst(base), days).toISOString(), iso(deadline), `${base} + ${days}`)
    // 지금 처음 받으면 찍히는 기한도 같은 식이다(DB 트리거의 market_refund_deadline(기록 시각, 받은 뒤 일수))
    assert.equal(period.marketFirstDownloadDeadline(days, kst(base)).toISOString(), iso(deadline), `first ${base} + ${days}`)
  }
})

// 4판(대표 결정 2026-11-30): 세 숫자가 모두 7이다. 12월 1일 14시에 산 주문을 따라가며 계획 0절의 날짜 표를 확인한다.
test('세 숫자가 모두 7일 때: 받기 전 기한과 환불 마감이 같은 시각이고, 7일째 23:59 에 처음 받으면 14일째까지·8일째 0시에는 받을 수 없다', () => {
  const HOLD = 7
  const AFTER = 7
  const REFUND = 7
  const purchasedAt = kst('2026-12-01T14:00:00')
  const holdDeadline = rules.marketRefundDeadline(purchasedAt, HOLD)
  // 받기 전 기한 = 환불 마감 = 12월 8일 24시(같은 시각)
  assert.equal(holdDeadline.toISOString(), iso('2026-12-09T00:00:00'))
  assert.equal(rules.marketRefundDeadline(purchasedAt, REFUND).getTime(), holdDeadline.getTime())
  assert.equal(period.formatMarketDownloadLastDay(holdDeadline.toISOString()), rules.formatMarketRefundLastDay(holdDeadline.toISOString()).replace(/까지$/, ''))
  const order = (patch = {}) => narrow({ download_expires_at: holdDeadline.toISOString(), download_first_at: null, download_after_days: AFTER, ...patch })
  const at = (now, entitlements) => ({
    chosen: purchase.findMarketSubproductFileV2Entitlement(target, entitlements, [], now)?.source_order_id ?? null,
    block: purchase.getMarketSubproductFileDownloadBlock(target, entitlements, [], now),
    view: purchase.describeMarketSubproductFileDownload(target, entitlements, [], now),
  })
  // 7일째 23:59: 받을 수 있고(처음 받기 확인 창 대상), '오늘까지'가 붙는다. 지금 받으면 12월 15일 24시(구매 뒤 14일째)까지다
  const lastMinute = kst('2026-12-08T23:59:00')
  const open = at(lastMinute, [order()])
  assert.deepEqual([open.chosen, open.block, open.view.downloadExpired, open.view.downloadStarted], ['order-a', null, false, false])
  assert.equal(period.needsFirstDownloadConfirm(open.view), true)
  assert.equal(period.isMarketDownloadLastDay(holdDeadline.toISOString(), lastMinute), true)
  const afterFirst = period.marketFirstDownloadDeadline(open.view.downloadAfterDays, lastMinute)
  assert.equal(afterFirst.toISOString(), iso('2026-12-16T00:00:00'))
  assert.equal(afterFirst.getTime(), rules.marketRefundDeadline(purchasedAt, HOLD + AFTER).getTime())
  // 그렇게 받은 주문은 8일째부터 14일째까지 다시 받을 수 있다(환불 기간은 12월 8일 24시에 끝나 있다)
  const started = order({ download_first_at: lastMinute.toISOString(), download_expires_at: afterFirst.toISOString() })
  assert.equal(at(kst('2026-12-09T00:00:00'), [started]).chosen, 'order-a')
  assert.equal(at(kst('2026-12-15T23:59:59'), [started]).chosen, 'order-a')
  assert.equal(at(kst('2026-12-16T00:00:00'), [started]).block, 'period_expired')
  // 8일째 0시: 한 번도 받지 않은 주문은 받을 수 없다(기간 종료 — 같은 시각에 환불 기간도 끝났다)
  const midnight = kst('2026-12-09T00:00:00')
  const closed = at(midnight, [order()])
  assert.deepEqual([closed.chosen, closed.block, closed.view.downloadExpired, closed.view.pendingRefundBlocked], [null, 'period_expired', true, false])
  assert.equal(period.needsFirstDownloadConfirm(closed.view), false)
  assert.equal(rules.isWithinMarketRefundPeriod(purchasedAt, REFUND, lastMinute), true)
  assert.equal(rules.isWithinMarketRefundPeriod(purchasedAt, REFUND, midnight), false)
  // 산 날 바로 받으면 기한은 받기 전 기한과 같은 날 그대로다(앞당겨지지도 늦춰지지도 않는다)
  assert.equal(period.marketFirstDownloadDeadline(AFTER, kst('2026-12-01T15:00:00')).getTime(), holdDeadline.getTime())
  // 하루 늦게 받을 때마다 하루씩 늦춰진다(받은 뒤 일수가 보관 일수보다 짧지 않으면 앞당겨지는 날이 없다)
  for (let day = 1; day <= HOLD; day += 1) {
    const first = new Date(purchasedAt.getTime() + day * 86_400_000)
    assert.ok(period.marketFirstDownloadDeadline(AFTER, first).getTime() > holdDeadline.getTime(), `${day}일째`)
  }
})

test('기한 판정: 기한이 없으면 늘 열림, 판정은 지금 < 기한(마지막 날 포함), 마지막 날 표시', () => {
  const expiresAt = iso('2026-12-09T00:00:00')
  assert.equal(period.isMarketDownloadPeriodOpen(null, kst('2099-01-01T00:00:00')), true)
  assert.equal(period.isMarketDownloadPeriodOpen(undefined), true)
  assert.equal(period.isMarketDownloadPeriodOpen(expiresAt, kst('2026-12-08T23:59:59')), true)
  assert.equal(period.isMarketDownloadPeriodOpen(expiresAt, kst('2026-12-09T00:00:00')), false)
  // '오늘까지' 강조는 마지막 날에만(며칠 전부터라는 숫자를 코드에 두지 않는다 — 6-1)
  assert.equal(period.isMarketDownloadLastDay(expiresAt, kst('2026-12-07T23:59:59')), false)
  assert.equal(period.isMarketDownloadLastDay(expiresAt, kst('2026-12-08T00:00:00')), true)
  assert.equal(period.isMarketDownloadLastDay(expiresAt, kst('2026-12-08T23:59:59')), true)
  assert.equal(period.isMarketDownloadLastDay(expiresAt, kst('2026-12-09T00:00:00')), false)
  assert.equal(period.isMarketDownloadLastDay(null, kst('2026-12-08T12:00:00')), false)
  // 날짜 문장의 {날짜} 자리: 'N월 N일(한국 시간)'(뒤의 '까지'는 DB 문장이 가진다)
  assert.equal(period.formatMarketDownloadLastDay(expiresAt), '12월 8일(한국 시간)')
  assert.equal(policy.fillMarketDownloadDate('{날짜}까지 다시 받을 수 있어요', period.formatMarketDownloadLastDay(expiresAt)), '12월 8일(한국 시간)까지 다시 받을 수 있어요')
})

// ───── 2. 권한 고르기와 화면용 다섯 값(5절) ─────
const ITEM = 'item-1'
const target = { itemId: ITEM, subproductId: 'sub-1', fileId: 'file-1' }
const NOW = kst('2026-12-10T12:00:00')
const PAST = iso('2026-12-09T00:00:00')
const FUTURE = iso('2026-12-20T00:00:00')
const LATER = iso('2027-01-05T00:00:00')
const narrow = (patch = {}) => ({ id: 'ent-a', item_id: ITEM, scope: 'subproduct', subproduct_id: 'sub-1', file_id: null, source_order_id: 'order-a', status: 'active', ...patch })
const wide = (patch = {}) => ({ id: 'ent-b', item_id: ITEM, scope: 'item', subproduct_id: null, file_id: null, source_order_id: 'order-b', status: 'active', ...patch })
const describe = (entitlements, pending = []) => purchase.describeMarketSubproductFileDownload(target, entitlements, pending, NOW)
const chosen = (entitlements, pending = []) => purchase.findMarketSubproductFileV2Entitlement(target, entitlements, pending, NOW)?.source_order_id ?? null
const block = (entitlements, pending = []) => purchase.getMarketSubproductFileDownloadBlock(target, entitlements, pending, NOW)

test('권한 고르기: 기한 없음·남음·지남, 좁은 권한이 지났으면 넓은 권한, 환불 심사와 겹치면 심사 안내가 먼저', () => {
  // 기한 없는 주문(시행 전 구매)은 지금처럼 받는다
  assert.equal(chosen([narrow()]), 'order-a')
  assert.deepEqual(describe([narrow()]), { downloadExpiresAt: null, downloadStarted: false, downloadExpired: false, pendingRefundBlocked: false, downloadAfterDays: null })
  // 기한 남음: 받기 전(처음 받기 확인 창 대상)·받은 뒤
  assert.deepEqual(describe([narrow({ download_expires_at: FUTURE, download_first_at: null, download_after_days: 7 })]),
    { downloadExpiresAt: FUTURE, downloadStarted: false, downloadExpired: false, pendingRefundBlocked: false, downloadAfterDays: 7 })
  assert.deepEqual(describe([narrow({ download_expires_at: FUTURE, download_first_at: iso('2026-12-05T10:00:00'), download_after_days: 7 })]),
    { downloadExpiresAt: FUTURE, downloadStarted: true, downloadExpired: false, pendingRefundBlocked: false, downloadAfterDays: 7 })
  // 기한 지남: 기간 종료(환불 심사 중으로 보이지 않는다)
  const expired = narrow({ download_expires_at: PAST, download_first_at: iso('2026-12-01T10:00:00'), download_after_days: 7 })
  assert.equal(chosen([expired]), null)
  assert.equal(block([expired]), 'period_expired')
  assert.deepEqual(describe([expired]), { downloadExpiresAt: PAST, downloadStarted: true, downloadExpired: true, pendingRefundBlocked: false, downloadAfterDays: 7 })
  // 좁은 권한은 지났고 넓은 권한이 남음: 받기가 넓은 주문에 붙고, 그 주문 기준 값이 나온다(처음 받기 전이면 확인 창 대상)
  const wideOpen = wide({ download_expires_at: LATER, download_first_at: null, download_after_days: 14 })
  assert.equal(chosen([expired, wideOpen]), 'order-b')
  assert.deepEqual(describe([wideOpen, expired]), { downloadExpiresAt: LATER, downloadStarted: false, downloadExpired: false, pendingRefundBlocked: false, downloadAfterDays: 14 })
  // 둘 다 남으면 좁은 권한 먼저(패키지 주문의 기간은 시작되지 않는다)
  assert.equal(chosen([wideOpen, narrow({ download_expires_at: FUTURE })]), 'order-a')
  // 여러 권한이 모두 지남: 가장 늦은 기한을 보인다
  const wideExpired = wide({ download_expires_at: iso('2026-12-10T00:00:00'), download_first_at: null, download_after_days: 14 })
  assert.equal(describe([expired, wideExpired]).downloadExpiresAt, iso('2026-12-10T00:00:00'))
  assert.equal(describe([expired, wideExpired]).downloadExpired, true)
})

test('거절 우선순위: 권한 없음 → 환불 심사 중 → 다운로드 기간 종료 → 주문 정보 없음', () => {
  const expired = narrow({ download_expires_at: PAST })
  assert.equal(block([]), 'no_entitlement')
  assert.equal(block([narrow({ item_id: 'other' })]), 'no_entitlement')
  // 기한이 남았지만 환불 심사 중
  assert.equal(block([narrow({ download_expires_at: FUTURE })], ['order-a']), 'pending_refund')
  // 심사 중이면서 기한도 지난 권한만 남음 → 환불 심사 중이 먼저(화면도 '환불 심사 중')
  assert.equal(block([expired], ['order-a']), 'pending_refund')
  assert.deepEqual(describe([expired], ['order-a']), { downloadExpiresAt: PAST, downloadStarted: false, downloadExpired: false, pendingRefundBlocked: true, downloadAfterDays: null })
  // 한 주문은 심사 중, 다른 주문은 기한 지남 → 환불 심사 중
  assert.equal(block([narrow({ download_expires_at: FUTURE }), wide({ download_expires_at: PAST })], ['order-a']), 'pending_refund')
  // 심사 중인 주문은 건너뛰고 기한이 남은 다른 주문에 붙는다
  assert.equal(chosen([narrow({ download_expires_at: FUTURE }), wide({ download_expires_at: LATER })], ['order-a']), 'order-b')
  // 기한 지남 + 주문 정보 없음 → 기간 종료
  assert.equal(block([expired, wide({ source_order_id: null })]), 'period_expired')
  assert.equal(block([narrow({ source_order_id: null })]), 'order_missing')
  // 받을 수 없고 기간 종료가 아니면 지금처럼 pendingRefundBlocked(시행 전 상태에서는 28번 전과 같은 값)
  assert.deepEqual(describe([narrow({ source_order_id: null })]), { downloadExpiresAt: null, downloadStarted: false, downloadExpired: false, pendingRefundBlocked: true, downloadAfterDays: null })
  // downloadExpired 와 pendingRefundBlocked 는 함께 참이 되지 않는다
  for (const [entitlements, pending] of [[[expired], []], [[expired], ['order-a']], [[narrow()], ['order-a']], [[narrow()], []]]) {
    const view = describe(entitlements, pending)
    assert.equal(view.downloadExpired && view.pendingRefundBlocked, false)
  }
})

test('처음 받기 확인 창 대상: 기간이 있는 주문이고 아직 처음 받기 전이며 지금 받을 수 있는 파일만', () => {
  const confirm = (entitlements, pending = []) => period.needsFirstDownloadConfirm(describe(entitlements, pending))
  assert.equal(confirm([narrow({ download_expires_at: FUTURE, download_after_days: 7 })]), true)
  assert.equal(confirm([narrow({ download_expires_at: FUTURE, download_first_at: iso('2026-12-05T10:00:00'), download_after_days: 7 })]), false)
  // 기한 없는 주문은 묻지 않는다(시행 전 구매 — 지금처럼 바로 받는다)
  assert.equal(confirm([narrow()]), false)
  assert.equal(confirm([narrow({ download_expires_at: PAST, download_after_days: 7 })]), false)
  assert.equal(confirm([narrow({ download_expires_at: FUTURE, download_after_days: 7 })], ['order-a']), false)
})

// ───── 3. 정책 해석·저장 검사(2-1·8-1) ─────
const storedTexts = {
  checkboxLabel: '환불 {자료환불기간}일째 확인',
  confirmNotice: '환불 안내 {자료환불기간}',
  usageScopeNotice: '이용 범위',
  downloadPeriodNotice: '다운로드 안내',
  detailRefundNotice: '환불 {자료환불기간}일째',
  refundExpiredReason: '{자료환불기간}일이 지났습니다.',
  purchaseCompleteNotice: '구매 후 바로 받을 수 있습니다.',
  partialRefundConfirmNotice: '받지 않은 자료 환불',
}
const periodTexts = {
  ...storedTexts,
  checkboxLabel: '보관 {자료보관기간}일째·받은 뒤 {자료다운로드기간}일째·환불 {자료환불기간}일째 확인',
  downloadPeriodNotice: '보관 {자료보관기간}일째, 받은 뒤 {자료다운로드기간}일째',
  purchaseCompleteNotice: '보관 {자료보관기간}일째까지 받을 수 있습니다.',
}
const extraTexts = {
  purchaseCompleteDialogNotice: '아래 날짜까지 받을 수 있어요.',
  libraryDownloadPeriodNotice: '자료마다 받을 수 있는 날짜가 표시됩니다.',
  downloadExpiredNotice: '다운로드 기간이 끝난 자료입니다.',
  firstDownloadConfirmNotice: '지금 받으면 다운로드 기간이 시작됩니다.',
  libraryHoldDeadlineNotice: '{날짜}까지 받지 않으면 받을 수 없어요',
  libraryRedownloadDeadlineNotice: '{날짜}까지 다시 받을 수 있어요',
  firstDownloadDeadlineNotice: '지금 받으면 {날짜}까지 다시 받을 수 있어요',
  cartAlreadyOwnedNotice: '이미 구매한 자료입니다.',
}
// 시험용 값이다(4판 시행 값은 보관 7·받은 뒤 7). 두 일수가 같으면 어느 칸의 값이 어느 자리표시·열에 들어갔는지 가려낼 수 없어 일부러 다르게 둔다.
const DAYS = { downloadHoldDays: 30, downloadAfterDays: 7 }

test('두 일수가 틀리거나 새 문구가 비어도 parseMarketPurchasePolicy(환불 읽기가 같이 쓰는 해석)는 성공한다', () => {
  const raw = { version: 3, refundDays: 30, ...storedTexts }
  assert.equal(policy.MARKET_PURCHASE_POLICY_TEXT_KEYS.length, 8)
  for (const broken of [{}, { downloadHoldDays: '30' }, { downloadHoldDays: 30 }, { downloadHoldDays: 0, downloadAfterDays: 7 }, { libraryHoldDeadlineNotice: '' }]) {
    const parsed = policy.parseMarketPurchasePolicy({ ...raw, ...broken })
    assert.ok(parsed, JSON.stringify(broken))
    assert.equal(parsed.refundDays, 30)
    assert.equal(Object.hasOwn(parsed, 'downloadHoldDays'), false)
  }
  // 새 문구는 따로 읽는다: 없거나 깨진 키만 null
  const read8 = policy.readMarketPurchaseExtraTexts({ ...raw, ...extraTexts, downloadExpiredNotice: '   ', libraryHoldDeadlineNotice: '날짜 자리 없음', cartAlreadyOwnedNotice: '중괄호 {x}' })
  assert.equal(read8.purchaseCompleteDialogNotice, extraTexts.purchaseCompleteDialogNotice)
  assert.equal(read8.libraryRedownloadDeadlineNotice, extraTexts.libraryRedownloadDeadlineNotice)
  assert.deepEqual([read8.downloadExpiredNotice, read8.libraryHoldDeadlineNotice, read8.cartAlreadyOwnedNotice], [null, null, null])
  assert.deepEqual(Object.values(policy.readMarketPurchaseExtraTexts(raw)), Array(8).fill(null))
  assert.deepEqual(Object.keys(policy.readMarketPurchaseExtraTexts(null)).sort(), [...policy.MARKET_PURCHASE_EXTRA_TEXT_KEYS].sort())
})

test('새 문구 칸 검사: 날짜 문장 3개만 {날짜} 를 꼭 한 번, 그 밖은 중괄호 없음(기간 자리표시도 쓸 수 없다)', () => {
  for (const key of policy.MARKET_PURCHASE_EXTRA_TEXT_KEYS) assert.equal(policy.checkMarketPurchaseExtraText(key, extraTexts[key]), null, key)
  for (const key of policy.MARKET_DOWNLOAD_DATE_TEXT_KEYS) {
    assert.match(policy.checkMarketPurchaseExtraText(key, '날짜 자리 없음'), /\{날짜\}을\(를\) 한 번만/)
    assert.match(policy.checkMarketPurchaseExtraText(key, '{날짜}와 {날짜}'), /한 번만/)
    assert.match(policy.checkMarketPurchaseExtraText(key, '{날짜}까지 {자료보관기간}일'), /외의 중괄호/)
  }
  for (const key of ['purchaseCompleteDialogNotice', 'libraryDownloadPeriodNotice', 'downloadExpiredNotice', 'firstDownloadConfirmNotice', 'cartAlreadyOwnedNotice']) {
    assert.match(policy.checkMarketPurchaseExtraText(key, '{날짜}까지'), /중괄호를 쓸 수 없습니다/, key)
    assert.match(policy.checkMarketPurchaseExtraText(key, '{자료다운로드기간}일'), /중괄호를 쓸 수 없습니다/, key)
    assert.match(policy.checkMarketPurchaseExtraText(key, ''), /입력해 주세요/, key)
    assert.match(policy.checkMarketPurchaseExtraText(key, '가'.repeat(policy.MARKET_PURCHASE_EXTRA_TEXT_LIMITS[key] + 1)), /자 이하/, key)
  }
})

test('저장 검사: 두 일수가 없으면 새 자리표시 금지, 있으면 정해진 글에서만·꼭 둘 다, 숫자 직접 적기 거부', () => {
  // 시행 전(두 일수 없음): 지금 저장된 모양은 통과하고, 새 자리표시는 어느 글에서도 거절
  assert.equal(policy.validateMarketPurchasePolicyTexts(storedTexts), null)
  assert.equal(policy.validateMarketPurchasePolicyTexts(storedTexts, null), null)
  for (const key of policy.MARKET_PURCHASE_POLICY_TEXT_KEYS) {
    assert.match(policy.validateMarketPurchasePolicyTexts({ ...storedTexts, [key]: `${storedTexts[key]} {자료보관기간}` }), /다운로드 기간 자리표시를 쓸 수 없습니다\(다운로드 기간이 아직 시행 전/, key)
  }
  // 두 일수가 있을 때
  assert.equal(policy.validateMarketPurchasePolicyTexts(periodTexts, DAYS), null)
  assert.deepEqual([...policy.MARKET_DOWNLOAD_PLACEHOLDER_ALLOWED].sort(), ['checkboxLabel', 'confirmNotice', 'detailRefundNotice', 'downloadPeriodNotice', 'purchaseCompleteNotice'])
  for (const key of ['refundExpiredReason', 'partialRefundConfirmNotice', 'usageScopeNotice']) {
    assert.match(policy.validateMarketPurchasePolicyTexts({ ...periodTexts, [key]: `${periodTexts[key]} {자료다운로드기간}` }, DAYS), /다운로드 기간 자리표시를 쓸 수 없습니다\./, key)
  }
  // 다운로드 기간 글·1판 체크 문구에는 두 자리표시가 모두 있어야 한다
  assert.match(policy.validateMarketPurchasePolicyTexts({ ...periodTexts, downloadPeriodNotice: '보관 {자료보관기간}일째' }, DAYS), /모두 넣어 주세요/)
  assert.match(policy.validateMarketPurchasePolicyTexts({ ...periodTexts, checkboxLabel: '환불 {자료환불기간}일째 확인' }, DAYS), /모두 넣어 주세요/)
  // 기간을 숫자로 직접 적으면 거절: 새 자리표시를 쓸 수 있는 글 전부
  for (const key of policy.MARKET_DOWNLOAD_PLACEHOLDER_ALLOWED) {
    assert.match(policy.validateMarketPurchasePolicyTexts({ ...periodTexts, [key]: `${periodTexts[key]} 30일` }, DAYS), /기간을 숫자로 적지 말고/, key)
  }
  // 시행 전에는 숫자 검사 범위가 지금 그대로(필수 키 3개)다
  assert.equal(policy.validateMarketPurchasePolicyTexts({ ...storedTexts, downloadPeriodNotice: '30일 동안' }), null)
  assert.match(policy.validateMarketPurchasePolicyTexts({ ...storedTexts, checkboxLabel: '환불 {자료환불기간}일째·30일' }), /기간을 숫자로 적지 말고/)
  // 다른 중괄호는 여전히 거절
  assert.match(policy.validateMarketPurchasePolicyTexts({ ...periodTexts, confirmNotice: '환불 {자료환불기간} {x}' }, DAYS), /정해진 자리표시 외의 중괄호/)
  assert.match(policy.validateMarketPurchasePolicyTexts({ ...storedTexts, usageScopeNotice: '{x}' }), /\{자료환불기간\} 외의 중괄호/)
})

test('두 일수 저장 검사: 1~3650 정수, 보관 일수는 환불 기간보다 짧을 수 없다(받은 뒤 일수는 따로)', () => {
  assert.equal(policy.validateMarketDownloadPeriodDays({ downloadHoldDays: 30, downloadAfterDays: 7 }, 7), null)
  // 4판 시행 값: 세 숫자가 모두 7 — 보관 일수 = 환불 기간은 받아들인다(받기와 환불이 같은 날 끝난다)
  assert.equal(policy.validateMarketDownloadPeriodDays({ downloadHoldDays: 7, downloadAfterDays: 7 }, 7), null)
  assert.equal(policy.validateMarketDownloadPeriodDays({ downloadHoldDays: 7, downloadAfterDays: 1 }, 7), null)
  assert.equal(policy.validateMarketDownloadPeriodDays({ downloadHoldDays: 3650, downloadAfterDays: 3650 }, 7), null)
  assert.match(policy.validateMarketDownloadPeriodDays({ downloadHoldDays: 6, downloadAfterDays: 7 }, 7), /보관 일수는 환불 기간\(7일\)보다 짧을 수 없습니다/)
  for (const bad of [0, 3651, 7.5, '7', null, undefined, -1]) {
    assert.match(policy.validateMarketDownloadPeriodDays({ downloadHoldDays: bad, downloadAfterDays: 7 }, 1), /보관 일수는 1~3650/, String(bad))
    assert.match(policy.validateMarketDownloadPeriodDays({ downloadHoldDays: 30, downloadAfterDays: bad }, 1), /받은 뒤 일수는 1~3650/, String(bad))
  }
})

test('자리표시 채우기 한 곳: 세 숫자를 채우고, 두 일수가 없으면 환불 기간만 채운다', () => {
  const text = '{자료보관기간}·{자료다운로드기간}·{자료환불기간}·{자료환불기간}'
  assert.equal(policy.fillMarketPolicyPlaceholders(text, { refundDays: 7, downloadHoldDays: 30, downloadAfterDays: 14 }), '30·14·7·7')
  assert.equal(policy.fillMarketPolicyPlaceholders(text, { refundDays: 7, downloadHoldDays: null, downloadAfterDays: null }), '{자료보관기간}·{자료다운로드기간}·7·7')
  const filled = policy.fillMarketPurchasePolicyTexts({ version: 1, refundDays: 7, ...periodTexts }, DAYS)
  assert.equal(filled.downloadPeriodNotice, '보관 30일째, 받은 뒤 7일째')
  // 넘기지 않으면 28번 전과 같은 결과
  assert.equal(policy.fillMarketPurchasePolicyTexts({ version: 1, refundDays: 30, ...storedTexts }).checkboxLabel, '환불 30일째 확인')
})

// ───── 4. 정책 서버: 화면용 값·읽기 실패 범위·숫자 저장 ─────
function settingsAdmin(settings, { updateRows = 1 } = {}) {
  const updates = []
  const client = {
    from: () => {
      const query = { key: null, filters: [], payload: null }
      query.select = () => query
      query.eq = (column, value) => { if (column === 'key') query.key = value; else query.filters.push(['eq', column, value]); return query }
      query.is = (column, value) => { query.filters.push(['is', column, value]); return query }
      query.update = (payload) => { query.payload = payload; return query }
      query.maybeSingle = async () => ({ data: settings[query.key] === undefined ? null : { value: settings[query.key] }, error: null })
      query.then = (resolve, reject) => {
        if (query.payload) updates.push({ key: query.key, filters: query.filters, value: query.payload.value })
        return Promise.resolve({ data: Array(updateRows).fill({ key: query.key }), error: null }).then(resolve, reject)
      }
      return query
    },
    rpc: async () => ({ data: null, error: null }),
  }
  return { client, updates }
}

function loadPolicyServer(admin, { preview = false, previewKeys = null } = {}) {
  const revalidations = []
  const alerts = []
  const bypass = { createAdminClient: () => admin.client }
  const consentServer = load('src/lib/checkout-consent-server.ts', {
    'server-only': {},
    '@/lib/supabase/bypass': bypass,
    '@/lib/footer-content': { SITE_FOOTER_CONTENT_SETTING_KEY: 'site_footer_content' },
    '@/lib/checkout-consent': consentLib,
  })
  const server = load('src/lib/market-purchase-policy-server.ts', {
    'server-only': {},
    'next/cache': { revalidateTag: (...args) => revalidations.push(args), unstable_cache: (fn) => fn },
    '@/lib/supabase/bypass': bypass,
    '@/lib/market-purchase-policy': policy,
    '@/lib/checkout-consent': consentLib,
    '@/lib/checkout-consent-server': { ...consentServer, recordCheckoutConsentUnavailableAlert: async (...args) => { alerts.push(args) } },
    '@/lib/checkout-consent-preview': { isCheckoutConsentPreview: () => preview, readCheckoutConsentPreviewKeys: async (kind) => previewKeys?.[kind] ?? null },
  })
  return { server, revalidations, alerts }
}

const consentKeys = {
  consentFormat: 2,
  consentTitle: '주문 내용·구매 조건 확인 및 동의',
  consentSummary: {
    downloadPeriod: '보관 {자료보관기간}째, 받은 뒤 {자료다운로드기간}째까지 받을 수 있어요.',
    refundPeriod: '{자료환불기간}째 되는 날까지 환불을 신청할 수 있어요.',
    restriction: '받은 자료는 환불되지 않아요.',
  },
  consentItems: [
    { key: 'downloadPeriod', label: '자료 다운로드 기간', view: 'text', textKeys: ['downloadPeriodNotice'] },
    { key: 'purchaseNotice', label: '자료 환불 안내', view: 'text', textKeys: ['confirmNotice'] },
    { key: 'refundPolicy', label: '취소·환불정책', view: 'link', link: 'refundPolicy' },
    { key: 'terms', label: '서비스 이용약관', view: 'link', link: 'serviceTerms' },
  ],
  cartCheckoutNotice: '선택한 자료를 한 번에 구매합니다.',
  partialOwnedConfirmLabel: '전체 패키지는 정가로 구매됩니다.',
}
const onPolicy = { version: 5, refundDays: 7, ...DAYS, ...periodTexts, ...extraTexts, ...consentKeys }
const offPolicy = { version: 3, refundDays: 30, ...storedTexts }
const document = { label: '문서', content: '본문', enabled: true }
const footer = { policyDocuments: { refundPolicy: document, serviceTerms: document } }

test('화면용 값: 두 일수가 있으면 세 숫자를 채우고 두 일수·새 문구를 싣는다. 없으면 28번 전과 같은 글', async () => {
  const on = loadPolicyServer(settingsAdmin({ market_purchase_policy: onPolicy }))
  const view = await on.server.getMarketPurchasePolicyView()
  assert.deepEqual(view.downloadPeriod, DAYS)
  assert.equal(view.downloadPeriodNotice, '보관 30일째, 받은 뒤 7일째')
  assert.equal(view.refundDays, 7)
  assert.equal(view.downloadPeriodTexts.libraryHoldDeadlineNotice, '{날짜}까지 받지 않으면 받을 수 없어요')
  assert.equal(view.downloadPeriodTexts.cartAlreadyOwnedNotice, '이미 구매한 자료입니다.')

  const off = loadPolicyServer(settingsAdmin({ market_purchase_policy: offPolicy }))
  const offView = await off.server.getMarketPurchasePolicyView()
  assert.equal(offView.downloadPeriod, null)
  assert.deepEqual(Object.values(offView.downloadPeriodTexts), Array(8).fill(null))
  for (const key of policy.MARKET_PURCHASE_POLICY_TEXT_KEYS) {
    assert.equal(offView[key], storedTexts[key].split('{자료환불기간}').join('30'), key)
  }
})

test('읽기 실패 범위(8-1): 두 일수가 깨져도 환불 정책·화면 읽기는 그대로이고, 새 자리표시가 든 글만 비운다', async () => {
  const broken = { ...onPolicy, downloadHoldDays: '30' }
  const { server } = loadPolicyServer(settingsAdmin({ market_purchase_policy: broken, site_footer_content: footer }))
  // 환불 신청·승인·거부와 보관함 환불 칸
  assert.deepEqual(await server.readMarketRefundPolicyUncached(), { refundDays: 7, refundExpiredReason: periodTexts.refundExpiredReason })
  assert.deepEqual(await server.getMarketRefundPolicyCached(), { refundDays: 7, refundExpiredReason: periodTexts.refundExpiredReason })
  // 상품 상세·보관함: 숫자 배지는 숨기고(null), 채울 숫자가 없는 글은 중괄호를 보이지 않게 비운다
  const view = await server.getMarketPurchasePolicyView()
  assert.equal(view.downloadPeriod, null)
  assert.equal(view.downloadPeriodNotice, '')
  assert.equal(view.purchaseCompleteNotice, '')
  assert.equal(view.detailRefundNotice, '환불 7일째')
  assert.equal(view.partialRefundConfirmNotice, storedTexts.partialRefundConfirmNotice)
  assert.equal(view.downloadPeriodTexts.downloadExpiredNotice, extraTexts.downloadExpiredNotice)
})

test('장바구니 읽기: 두 일수가 틀리면 2판 묶음이 닫히고 경보, 맞으면 두 일수를 실은 묶음과 새 문구가 나온다', async () => {
  const ok = loadPolicyServer(settingsAdmin({ market_purchase_policy: onPolicy, site_footer_content: footer }))
  const readOk = await ok.server.readMarketPurchaseConsentUncached()
  assert.deepEqual([readOk.consent.refundDays, readOk.consent.downloadHoldDays, readOk.consent.downloadAfterDays], [7, 30, 7])
  assert.equal(readOk.consent.consentSummary[0], '보관 30째, 받은 뒤 7째까지 받을 수 있어요.')
  assert.equal(readOk.extraTexts.cartAlreadyOwnedNotice, '이미 구매한 자료입니다.')
  assert.equal(ok.alerts.length, 0)

  for (const patch of [{ downloadHoldDays: 30.5 }, { downloadAfterDays: '7' }]) {
    const bad = loadPolicyServer(settingsAdmin({ market_purchase_policy: { ...onPolicy, ...patch }, site_footer_content: footer }))
    const read = await bad.server.readMarketPurchaseConsentUncached()
    assert.equal(read.consent, null, JSON.stringify(patch))
    assert.equal(bad.alerts.length, 1)
  }
  // 하나만 있음
  const single = { ...onPolicy }
  delete single.downloadAfterDays
  const one = loadPolicyServer(settingsAdmin({ market_purchase_policy: single, site_footer_content: footer }))
  assert.equal((await one.server.readMarketPurchaseConsentUncached()).consent, null)
  // 두 일수가 있는데 다운로드 기간 요약 줄이 없으면 닫힘
  const noLine = { ...onPolicy, consentSummary: { refundPeriod: onPolicy.consentSummary.refundPeriod, restriction: onPolicy.consentSummary.restriction } }
  const closed = loadPolicyServer(settingsAdmin({ market_purchase_policy: noLine, site_footer_content: footer }))
  assert.equal((await closed.server.readMarketPurchaseConsentUncached()).consent, null)
})

test('1판 고지: 두 일수 규칙으로 닫히면 null 과 경보, 시행 전 값은 28번 전과 같은 글·지문', async () => {
  const legacy = loadPolicyServer(settingsAdmin({ market_purchase_policy: offPolicy }))
  const read = await legacy.server.readMarketPurchaseConsentUncached()
  assert.equal(read.consentFormat, 1)
  assert.equal(read.notice.checkboxLabel, '환불 30일째 확인')
  assert.equal(read.notice.noticeSha256, legacy.server.computeMarketPurchaseNoticeSha256('환불 30일째 확인', '환불 안내 30'))
  assert.equal(legacy.alerts.length, 0)

  const format1 = { ...onPolicy, consentFormat: 1 }
  const on = loadPolicyServer(settingsAdmin({ market_purchase_policy: format1 }))
  assert.equal((await on.server.readMarketPurchaseConsentUncached()).notice.checkboxLabel, '보관 30일째·받은 뒤 7일째·환불 7일째 확인')
  const closed = loadPolicyServer(settingsAdmin({ market_purchase_policy: { ...format1, checkboxLabel: '환불 {자료환불기간}일째 확인' } }))
  assert.equal((await closed.server.readMarketPurchaseConsentUncached()).notice, null)
  assert.deepEqual(closed.alerts.map(([, details]) => details.reason), ['download_period_invalid'])
})

test('두 일수 저장: 두 키만 바꾸고 version+1, 낙관적 잠금(편집 번호·두 일수·환불 기간), 캐시 비우기', async () => {
  const admin = settingsAdmin({ market_purchase_policy: onPolicy, site_footer_content: footer })
  const { server, revalidations } = loadPolicyServer(admin)
  const saved = await server.saveMarketDownloadPeriodDays({ downloadHoldDays: 60, downloadAfterDays: 14, expectedVersion: 5, expectedDownloadHoldDays: 30, expectedDownloadAfterDays: 7 })
  assert.equal(admin.updates.length, 1)
  const [update] = admin.updates
  assert.deepEqual(update.value, { ...onPolicy, downloadHoldDays: 60, downloadAfterDays: 14, version: 6 })
  assert.deepEqual(update.filters, [
    ['eq', 'value->>refundDays', '7'], ['eq', 'value->>downloadHoldDays', '30'], ['eq', 'value->>downloadAfterDays', '7'], ['eq', 'value->>version', '5'],
  ])
  assert.deepEqual([saved.beforeDays, saved.afterDays, saved.versionBefore, saved.versionAfter], [DAYS, { downloadHoldDays: 60, downloadAfterDays: 14 }, 5, 6])
  assert.deepEqual(revalidations, [['market_purchase_policy', { expire: 0 }]])
  // 새 값으로 동의 지문이 달라진다(열어 둔 장바구니는 409 로 다시 동의)
  const before = consentLib.buildCheckoutConsentText(consentLib.buildCheckoutConsentDraft('market', saved.before, 7))
  const after = consentLib.buildCheckoutConsentText(consentLib.buildCheckoutConsentDraft('market', saved.after, 7))
  assert.notEqual(before, after)
})

test('두 일수 저장 거절: 폼을 연 뒤 바뀜, 시행 전(처음 켜기는 스크립트), 동의 글이 만들어지지 않는 값, 그사이 다른 저장', async () => {
  const input = { downloadHoldDays: 60, downloadAfterDays: 14, expectedVersion: 5, expectedDownloadHoldDays: 30, expectedDownloadAfterDays: 7 }
  const stale = settingsAdmin({ market_purchase_policy: onPolicy })
  await assert.rejects(loadPolicyServer(stale).server.saveMarketDownloadPeriodDays({ ...input, expectedVersion: 4 }), /다른 곳에서 구매 고지 설정이 바뀌었습니다/)
  await assert.rejects(loadPolicyServer(stale).server.saveMarketDownloadPeriodDays({ ...input, expectedDownloadHoldDays: 31 }), /다른 곳에서/)
  assert.equal(stale.updates.length, 0)

  const off = settingsAdmin({ market_purchase_policy: offPolicy })
  await assert.rejects(loadPolicyServer(off).server.saveMarketDownloadPeriodDays({ ...input, expectedVersion: 3 }), /아직 시행 전입니다\. 처음 켜기와 끄기는 스크립트로만/)
  assert.equal(off.updates.length, 0)

  // 결제가 닫히는 값은 저장하지 않는다(요약 줄에 자리표시가 빠져 묶음이 만들어지지 않음)
  const noLine = { ...onPolicy, consentSummary: { ...onPolicy.consentSummary, downloadPeriod: '자리표시 없는 줄' } }
  const closed = settingsAdmin({ market_purchase_policy: noLine })
  await assert.rejects(loadPolicyServer(closed).server.saveMarketDownloadPeriodDays(input), /결제 동의 글을 만들 수 없어 저장하지 않았습니다/)
  assert.equal(closed.updates.length, 0)

  // 읽은 뒤 다른 곳에서 저장되면(조건에 맞는 행 0줄) 저장하지 않은 것으로 알린다
  const raced = settingsAdmin({ market_purchase_policy: onPolicy }, { updateRows: 0 })
  const racedServer = loadPolicyServer(raced)
  await assert.rejects(racedServer.server.saveMarketDownloadPeriodDays(input), /다른 곳에서 구매 고지 설정이 바뀌었습니다/)
  assert.equal(racedServer.revalidations.length, 0)
})

test('문구 저장은 두 일수를 지우지 않고, 잠금 조건에 두 일수가 든다(시행 전에는 키가 없어야 한다)', async () => {
  const admin = settingsAdmin({ market_purchase_policy: onPolicy })
  const { server } = loadPolicyServer(admin)
  await server.saveMarketPurchasePolicyTexts({
    texts: { ...periodTexts, usageScopeNotice: '바뀐 이용 범위' }, consentKeys: null, cartTexts: null,
    extraTexts: { downloadExpiredNotice: '바뀐 종료 안내' }, expectedVersion: 5,
  })
  const [update] = admin.updates
  assert.deepEqual([update.value.downloadHoldDays, update.value.downloadAfterDays, update.value.refundDays, update.value.version], [30, 7, 7, 6])
  assert.equal(update.value.downloadExpiredNotice, '바뀐 종료 안내')
  assert.equal(update.value.libraryHoldDeadlineNotice, extraTexts.libraryHoldDeadlineNotice)
  assert.deepEqual(update.value.consentSummary, onPolicy.consentSummary)
  assert.deepEqual(update.filters, [
    ['eq', 'value->>refundDays', '7'], ['eq', 'value->>version', '5'], ['eq', 'value->>downloadHoldDays', '30'], ['eq', 'value->>downloadAfterDays', '7'],
  ])

  const off = settingsAdmin({ market_purchase_policy: offPolicy })
  await loadPolicyServer(off).server.saveMarketPurchasePolicyTexts({ texts: storedTexts, consentKeys: null, cartTexts: null, expectedVersion: 3 })
  assert.deepEqual(off.updates[0].filters, [
    ['eq', 'value->>refundDays', '30'], ['eq', 'value->>version', '3'], ['is', 'value->downloadHoldDays', null], ['is', 'value->downloadAfterDays', null],
  ])
  assert.equal(Object.hasOwn(off.updates[0].value, 'downloadHoldDays'), false)
})

test('개발 전용 미리보기: 스위치가 켜지고 키 파일이 있을 때만 화면용 값에 덮는다(캐시 읽기에도)', async () => {
  const previewKeys = { market: { ...DAYS, ...periodTexts, ...extraTexts } }
  const off = loadPolicyServer(settingsAdmin({ market_purchase_policy: offPolicy }), { preview: false, previewKeys })
  assert.equal((await off.server.getMarketPurchasePolicyView()).downloadPeriod, null)
  const on = loadPolicyServer(settingsAdmin({ market_purchase_policy: offPolicy }), { preview: true, previewKeys })
  const view = await on.server.getMarketPurchasePolicyView()
  assert.deepEqual(view.downloadPeriod, DAYS)
  // refundDays 는 덮지 않는 키라 저장된 값(30)이 그대로다
  assert.equal(view.downloadPeriodNotice, '보관 30일째, 받은 뒤 7일째')
  assert.equal(view.refundDays, 30)
  // 주문 기한을 덮는 파일 읽기를 부르는 곳은 상품 상세·자료 보관함 목록 함수 두 곳뿐이다(다운로드 route·결제·환불 경로에는 없다)
  const callers = walk('src').filter((path) => path !== 'src/lib/checkout-consent-preview.ts' && read(path).includes('readDownloadPeriodPreviewOrders('))
  assert.deepEqual(callers, ['src/lib/market-items-server.ts'])
  const itemsServer = read('src/lib/market-items-server.ts')
  assert.equal((itemsServer.match(/readDownloadPeriodPreviewOrders\(\)/g) ?? []).length, 2)
  for (const name of ['listMarketSubproductDownloadFilesForUser', 'listMarketLibraryRowsForUser']) {
    const start = itemsServer.indexOf(`export async function ${name}(`)
    const end = itemsServer.indexOf('\nexport async function ', start + 10)
    assert.match(itemsServer.slice(start, end === -1 ? undefined : end), /readDownloadPeriodPreviewOrders\(\)/, name)
  }
  assert.doesNotMatch(itemsServer.slice(itemsServer.indexOf('export async function listMarketV2EntitlementsForItem('), itemsServer.indexOf('export async function getActiveMarketSubproductFileForDownload(')), /Preview/)
  assert.deepEqual(walk('src').filter((path) => read(path).includes('DOWNLOAD_PERIOD_PREVIEW_ORDERS_FILE')), ['src/lib/checkout-consent-preview.ts'])
  // 스위치가 꺼져 있으면(시험·운영) 파일을 읽지 않는다
  const { readDownloadPeriodPreviewOrders } = load('src/lib/checkout-consent-preview.ts')
  assert.equal(await readDownloadPeriodPreviewOrders(), null)
})

function walk(dir, found = []) {
  for (const entry of readdirSync(join(ROOT, dir))) {
    const path = `${dir}/${entry}`
    if (statSync(join(ROOT, path)).isDirectory()) walk(path, found)
    else if (/\.(ts|tsx)$/.test(entry)) found.push(path)
  }
  return found
}

// ───── 5. 환불 기간의 주문 고정(7-2) ─────
function loadRefunds(handler) {
  const { client } = createFakeAdmin(handler)
  return load('src/lib/market-refunds.ts', {
    '@/lib/credits': {},
    '@/lib/supabase/bypass': { createAdminClient: () => client },
    '@/lib/workspace-subject': workspaceSubject,
    '@/lib/market-purchase-policy': policy,
    '@/lib/market-purchase-policy-server': {},
  })
}
const refundPolicy = (refundDays) => ({ refundDays, refundExpiredReason: '구매일 다음 날부터 {자료환불기간}일이 지난 자료는 환불할 수 없습니다.' })
const orderRow = (patch = {}) => ({
  id: 'order-1', user_id: 'user-1', item_id: ITEM, workspace_subject: 'korean', created_at: iso('2026-12-01T14:00:00'), status: 'completed',
  charged_credits: 1000, refund_committed_credits: 0, credit_consumptions: [{ sourceId: 'source-1', amount: 1000 }], refund_period_days: null, ...patch,
})
// 미리 읽은 값 없이 도는 길(신청·승인 사전 검사·거부 — loadRefundTarget)과 미리 읽은 값을 넘기는 길(보관함 — buildRefundTargetSnapshotFromOrder)
async function judge(row, policyDays, judgeAt) {
  const handler = ({ table, ops }) => {
    if (table === 'market_purchase_orders' && ops.some(([name]) => name === 'maybeSingle')) return { data: row, error: null }
    if (table === 'market_download_events') return { count: 0, error: null }
    if (ops.some(([name]) => name === 'maybeSingle')) return { data: null, error: null }
    return { data: [], error: null }
  }
  const refunds = loadRefunds(handler)
  const input = { userId: 'user-1', targetKind: 'v2_order', targetId: row.id }
  const loaded = await refunds.getMarketRefundEligibility(input, { refundPolicy: refundPolicy(policyDays), judgeAt })
  const preloaded = await refunds.getMarketRefundEligibility(input, {
    refundPolicy: refundPolicy(policyDays), judgeAt,
    preloaded: { target: refunds.buildRefundTargetSnapshotFromOrder(row), downloadCount: 0, latestRequestStatus: null },
  })
  assert.deepEqual([loaded.status, loaded.reason, loaded.refundDeadline], [preloaded.status, preloaded.reason, preloaded.refundDeadline], '두 길의 판정이 같다')
  return loaded
}

test('환불 판정: 주문에 고정된 환불 기간으로 세고(설정 값이 달라도), 값이 비면 설정 값. 두 길이 같은 결과', async () => {
  const day20 = kst('2026-12-20T12:00:00')
  // 주문 30 + 설정 7 → 30일로 판정(시행 전에 산 주문은 시행 뒤에도 30일)
  const kept = await judge(orderRow({ refund_period_days: 30 }), 7, day20)
  assert.deepEqual([kept.status, kept.refundable, kept.refundDeadline], ['available', true, iso('2027-01-01T00:00:00')])
  // 주문 7 + 설정 30 → 7일로 판정, '기간 지남' 글의 숫자도 주문의 값
  const short = await judge(orderRow({ refund_period_days: 7 }), 30, day20)
  assert.deepEqual([short.status, short.refundDeadline], ['blocked', iso('2026-12-09T00:00:00')])
  assert.equal(short.reason, '구매일 다음 날부터 7일이 지난 자료는 환불할 수 없습니다.')
  // 경계: 7일째 23:59:59 까지 신청 가능(승인 사전 검사는 기준 시각 = 신청 시각)
  assert.equal((await judge(orderRow({ refund_period_days: 7 }), 30, kst('2026-12-08T23:59:59'))).status, 'available')
  assert.equal((await judge(orderRow({ refund_period_days: 7 }), 30, kst('2026-12-09T00:00:00'))).status, 'blocked')
  // 주문 값이 비면 설정 값
  const fallback = await judge(orderRow({ refund_period_days: null }), 7, day20)
  assert.deepEqual([fallback.status, fallback.refundDeadline], ['blocked', iso('2026-12-09T00:00:00')])
  assert.equal(fallback.reason, '구매일 다음 날부터 7일이 지난 자료는 환불할 수 없습니다.')
  assert.equal((await judge(orderRow({ refund_period_days: null }), 30, day20)).status, 'available')
})

test('환불 판정: 설정을 읽지 못하면 주문에 값이 있어도 지금처럼 판정하지 않는다(확인할 수 없음)', async () => {
  const refunds = loadRefunds(() => ({ data: [], error: null }))
  const result = await refunds.getMarketRefundEligibility({ userId: 'user-1', targetKind: 'v2_order', targetId: 'order-1' }, {
    refundPolicy: null,
    preloaded: { target: refunds.buildRefundTargetSnapshotFromOrder(orderRow({ refund_period_days: 30 })), downloadCount: 0, latestRequestStatus: null },
  })
  assert.deepEqual([result.status, result.refundDeadline], ['unavailable', null])
  // 옛 구매 표의 구매는 고정 값이 없어 설정 값으로 센다
  const legacy = refunds.buildRefundTargetSnapshotFromPurchase({ id: 'p', user_id: 'u', item_id: ITEM, purchased_at: iso('2026-12-01T14:00:00'), status: 'completed', price_credits: 1, credit_consumptions: [] })
  assert.equal(legacy.refundPeriodDays, null)
})

// ───── 6. 결제 응답·영수증의 주문별 날짜(8-2 ⑤) ─────
function loadCartServer(handler) {
  const { client, calls } = createFakeAdmin(handler)
  const errors = []
  const cart = load('src/lib/market-cart-server.ts', {
    'server-only': {},
    'next/server': { NextResponse },
    '@/lib/credit-balance': {},
    '@/lib/market-checkout-server': {},
    '@/lib/supabase/server': {},
    '@/lib/supabase/bypass': { createAdminClient: () => client },
    '@/lib/market-images': marketImages,
    '@/lib/market-purchase-info': {},
    '@/lib/market-purchase-policy-server': {},
    '@/lib/footer-content-server': {},
  }, errors)
  return { cart, calls, errors }
}
const receipt = { ok: true, batchId: 'batch', totalCredits: 300, orders: [{ orderId: 'o1', itemTitle: '가' }, { orderId: 'o2', itemTitle: '나' }], alreadyCompleted: false }

test('결제 응답: 주문별 받을 수 있는 마지막 기한과 환불 신청 마감이 실린다(기한 없는 주문은 null)', async () => {
  const rows = [
    { id: 'o1', created_at: iso('2026-12-01T14:00:00'), refund_period_days: 7, download_expires_at: iso('2027-01-01T00:00:00') },
    { id: 'o2', created_at: iso('2026-12-01T14:00:00'), refund_period_days: 30, download_expires_at: null },
  ]
  const { cart, calls } = loadCartServer(() => ({ data: rows, error: null }))
  const attached = await cart.attachMarketCheckoutOrderPeriods('user-1', receipt)
  assert.deepEqual(attached.orders, [
    { orderId: 'o1', itemTitle: '가', downloadExpiresAt: iso('2027-01-01T00:00:00'), refundDeadline: iso('2026-12-09T00:00:00') },
    { orderId: 'o2', itemTitle: '나', downloadExpiresAt: null, refundDeadline: iso('2027-01-01T00:00:00') },
  ])
  assert.equal(attached.totalCredits, 300)
  // 그 회원의 그 주문만, 필요한 열만 읽는다
  const [query] = calls
  assert.equal(query.table, 'market_purchase_orders')
  assert.deepEqual(query.ops, [['select', 'id, created_at, refund_period_days, download_expires_at'], ['eq', 'user_id', 'user-1'], ['in', 'id', ['o1', 'o2']]])
})

test('결제 응답: 기한 읽기가 실패해도 성공 응답은 그대로다(날짜만 빠진다)', async () => {
  for (const handler of [() => ({ data: null, error: { message: 'column does not exist' } }), () => { throw new Error('network') }]) {
    const { cart } = loadCartServer(handler)
    assert.deepEqual(await cart.attachMarketCheckoutOrderPeriods('user-1', receipt), receipt)
  }
  // 정상 결제 응답(결제 route)과 영수증 조회가 같은 함수를 쓴다
  const route = read('src/app/api/market/cart/checkout/route.ts')
  assert.match(route, /const receipt = await attachMarketCheckoutOrderPeriods\(guard\.userId, outcome\.receipt\)\n\n  return NextResponse\.json\(\{\n    success: true,\n    data: receipt,/)
  const cartSource = read('src/lib/market-cart-server.ts')
  const receiptFn = cartSource.slice(cartSource.indexOf('export async function getMarketCheckoutReceipt('))
  assert.match(receiptFn, /return attachMarketCheckoutOrderPeriods\(userId, \{\n    \.\.\.receipt,\n    alreadyCompleted: true,/)
  // 결제 함수 호출과 묶음의 사본은 그대로다
  assert.match(route, /const outcome = await runMarketCheckout\(\{/)
  assert.match(receiptFn, /\.select\('result_payload'\)/)
})

// ───── 7. 소스 계약 ─────
test('다운로드 route: 기한 판정은 권한 고르기 함수 안에 있고, 기간 종료는 자료 보관함 303(과목·표시)이며 거절은 기록하지 않는다', () => {
  const route = read('src/app/api/market/items/[itemId]/download/route.ts')
  const v2 = route.slice(route.indexOf('async function handleMarketV2Download'), route.indexOf('async function handleLegacyMarketDownload'))
  assert.match(v2, /const block = getMarketSubproductFileDownloadBlock\(target, coveringEntitlements, pendingRefundOrderIds\)/)
  assert.match(v2, /if \(block === 'period_expired'\) \{\s*const libraryUrl = new URL\('\/library', request\.url\)\s*libraryUrl\.searchParams\.set\('subject', file\.workspace_subject\)\s*libraryUrl\.searchParams\.set\(MARKET_DOWNLOAD_EXPIRED_QUERY_KEY, MARKET_DOWNLOAD_EXPIRED_QUERY_VALUE\)\s*return NextResponse\.redirect\(libraryUrl, 303\)/)
  // 기록(주문의 받은 뒤 기간을 시작시키는 다운로드 기록)은 서명 주소 발급 뒤 한 곳뿐이고, 거절 갈래보다 뒤다
  assert.equal((v2.match(/recordMarketV2DownloadEvent\(/g) ?? []).length, 1)
  assert.ok(v2.indexOf("block === 'period_expired'") < v2.indexOf('createSignedUrl(') && v2.indexOf('createSignedUrl(') < v2.indexOf('recordMarketV2DownloadEvent('))
  // 옛 방식(?assetKind=)은 손대지 않는다
  const legacy = route.slice(route.indexOf('async function handleLegacyMarketDownload'))
  assert.doesNotMatch(legacy, /download_expires_at|period_expired|getMarketSubproductFileDownloadBlock/)
  assert.deepEqual([period.MARKET_DOWNLOAD_EXPIRED_QUERY_KEY, period.MARKET_DOWNLOAD_EXPIRED_QUERY_VALUE], ['download', 'expired'])
})

test('권한 조회는 출처 주문의 기한을 주문 행에서 함께 읽는다(상세·route·보관함·관리자 진단)', () => {
  const itemsServer = read('src/lib/market-items-server.ts')
  const entitlementRule = itemsServer.slice(itemsServer.indexOf('export async function listMarketV2EntitlementsForItem'), itemsServer.indexOf('export async function getActiveMarketSubproductFileForDownload'))
  assert.match(entitlementRule, /source_order:market_purchase_orders!market_entitlements_order_workspace_fkey\(download_expires_at, download_first_at, download_after_days\)/)
  assert.match(entitlementRule, /download_expires_at: sourceOrder\?\.download_expires_at \?\? null,/)
  // 보관함은 이미 읽은 주문 행에서 옮긴다
  const library = itemsServer.slice(itemsServer.indexOf('export async function listMarketLibraryRowsForUser('))
  assert.match(library, /const order = entitlement\.source_order_id \? v2OrderById\.get\(entitlement\.source_order_id\) : undefined/)
  // 따로 적은 판정 식은 남아 있지 않다
  assert.equal((itemsServer.match(/describeMarketSubproductFileDownload\(/g) ?? []).length, 2)
  assert.doesNotMatch(itemsServer, /const downloadable = /)
  const adminOrders = read('src/lib/admin-orders-server.ts')
  assert.match(adminOrders, /refund_period_days, download_hold_days, download_after_days, download_first_at, download_expires_at,/)
  assert.match(adminOrders, /expired: !isMarketDownloadPeriodOpen\(row\.download_expires_at\),/)
  // 생성 타입에 새 열 7개와 함수가 있다(마이그레이션 적용 뒤 다시 만들 때 같은 모양)
  const types = read('src/types/supabase.ts')
  const orders = types.slice(types.indexOf('      market_purchase_orders: {'), types.indexOf('      market_purchases: {'))
  for (const column of ['refund_period_days', 'download_hold_days', 'download_after_days', 'download_first_at', 'download_expires_at']) {
    assert.equal((orders.match(new RegExp(`\\b${column}\\??: (number|string) \\| null`, 'g')) ?? []).length, 3, column)
  }
  const acks = types.slice(types.indexOf('      market_purchase_notice_acks: {'), types.indexOf('      market_purchase_orders: {'))
  for (const column of ['download_hold_days', 'download_after_days']) {
    assert.equal((acks.match(new RegExp(`\\b${column}\\??: number \\| null`, 'g')) ?? []).length, 3, column)
  }
  assert.match(types, /admin_extend_market_download: \{\n\s+Args: \{\n\s+p_admin_id: string\n\s+p_expected_expires_at: string\n\s+p_new_last_day: string\n\s+p_order_id: string\n\s+p_reason: string\n\s+p_support_ticket_id: string/)
  assert.match(types, /market_purchase_download_after_days: \{ Args: never; Returns: number \}\n\s+market_purchase_download_hold_days: \{ Args: never; Returns: number \}/)
})

test('기한 다시 열기 route: 권한 refunds.market, DB 함수가 최종 판정, 거절 code 는 마이그레이션의 함수와 같다', () => {
  const route = read('src/app/api/admin/market/orders/[id]/download-extension/route.ts')
  assert.match(route, /const guard = await requireAdminApiPermission\('refunds\.market'\)/)
  assert.match(route, /\.rpc\('admin_extend_market_download', \{\n\s+p_admin_id: guard\.access\.userId,\n\s+p_order_id: id,\n\s+p_expected_expires_at: body\.expectedExpiresAt,\n\s+p_new_last_day: body\.newLastDay,\n\s+p_reason: body\.reason,/)
  assert.match(route, /reason: z\.string\(\)\.trim\(\)\.min\(5, /)
  const migration = read('supabase/migrations/20261228100000_market_download_period.sql')
  const fn = migration.slice(migration.indexOf('CREATE OR REPLACE FUNCTION public.admin_extend_market_download('), migration.indexOf('$fn_admin_extend_market_download$;'))
  const codes = [...new Set([...fn.matchAll(/'code', '([A-Z_]+)'/g)].map((match) => match[1]))].sort()
  const messages = route.slice(route.indexOf('const RULE_MESSAGES'), route.indexOf('export async function POST'))
  assert.deepEqual([...messages.matchAll(/^  ([A-Z_]+): /gm)].map((match) => match[1]).sort(), codes)
  assert.match(fn, /'expires_after', v_new, 'started', v_started\)/)
  assert.match(route, /downloadExpiresAt: typeof result\.expires_after === 'string' \? result\.expires_after : null,/)
})

test('기간 숫자·새 고지 문구는 코드에 없다(값은 DB 설정과 주문 행에만)', () => {
  const files = [
    'src/lib/market-download-period.ts', 'src/lib/market-purchase.ts', 'src/lib/market-purchase-policy.ts', 'src/lib/market-purchase-policy-server.ts',
    'src/lib/checkout-consent.ts', 'src/lib/checkout-consent-admin.ts', 'src/lib/market-refunds.ts', 'src/lib/market-cart-server.ts',
    'src/app/api/market/items/[itemId]/download/route.ts', 'src/app/api/market/cart/checkout/route.ts',
    'src/app/(admin)/admin/footer/purchase-policy-actions.ts',
  ]
  for (const path of files) {
    const code = read(path).split('\n').filter((line) => !line.trimStart().startsWith('//')).join('\n')
    assert.doesNotMatch(code, /(?<![0-9])(7|30)\s*일/, path)
    assert.doesNotMatch(code, /downloadHoldDays: (7|30)\b|downloadAfterDays: (7|30)\b|refundDays: (7|30)\b/, path)
    assert.doesNotMatch(code, /받지 않으면 받을 수 없어요|다시 받을 수 있어요|다운로드 기간이 끝난 자료입니다|이미 구매한 자료입니다|제한 없이/, path)
  }
  // 기한 계산 함수는 새로 만들지 않고 환불 마감 식을 그대로 쓴다(market-refund-rules.ts 는 고치지 않는다)
  const periodSource = read('src/lib/market-download-period.ts')
  assert.match(periodSource, /import \{ formatMarketRefundLastDay, marketRefundDeadline \} from '@\/lib\/market-refund-rules'/)
  assert.match(periodSource, /return marketRefundDeadline\(now, downloadAfterDays\)/)
})

test('관리자: 숫자 저장 액션은 새 권한으로 가드하고 작업 기록을 남기며, 권한 목록에 새 항목이 있다', () => {
  const action = read('src/app/(admin)/admin/footer/purchase-policy-actions.ts')
  const save = action.slice(action.indexOf('export async function saveMarketDownloadPeriodDaysAction('))
  assert.match(save, /await requireAdmin\(\)\n  const access = await assertAdminActionPermission\('purchase\.periods\.manage'\)/)
  assert.ok(save.indexOf('validateMarketDownloadPeriodDays(input, current.policy.refundDays)') < save.indexOf('await saveMarketDownloadPeriodDays({'))
  assert.match(save, /action: 'market_download_period_update',/)
  for (const key of ['download_hold_days_before', 'download_hold_days_after', 'download_after_days_before', 'download_after_days_after', 'version_before', 'version_after', 'notice_sha256_before', 'notice_sha256_after']) {
    assert.ok(save.includes(`${key}: `), key)
  }
  // 문구 저장은 지금 권한 그대로이고 환불 기간은 받지 않는다
  assert.match(action, /export async function saveMarketPurchasePolicyAction\([\s\S]*?const access = await assertAdminActionPermission\('site\.manage'\)/)
  assert.doesNotMatch(action, /refundDays: input\./)
  const permissions = load('src/lib/admin-permissions.ts')
  assert.deepEqual(permissions.ADMIN_PERMISSIONS['purchase.periods.manage'].requires, ['site.manage'])
  const staff = (...keys) => permissions.buildAdminAccess('u', { is_admin: true, admin_role: 'staff' }, keys.map((permission) => ({ permission, limits: {} })))
  assert.equal(permissions.hasAdminPermission(staff('site.manage'), 'purchase.periods.manage'), false)
  assert.equal(permissions.hasAdminPermission(staff('purchase.periods.manage'), 'purchase.periods.manage'), false)
  assert.equal(permissions.hasAdminPermission(staff('site.manage', 'purchase.periods.manage'), 'purchase.periods.manage'), true)
  assert.equal(permissions.hasAdminPermission(permissions.buildAdminAccess('u', { is_admin: true, admin_role: 'owner' }, []), 'purchase.periods.manage'), true)
  const { ADMIN_AUDIT_ACTIONS } = load('src/lib/admin-audit-log.ts')
  assert.equal(ADMIN_AUDIT_ACTIONS.market_download_period_update, '자료 다운로드 기간 변경')
  assert.equal(ADMIN_AUDIT_ACTIONS.market_download_extend, '자료 다운로드 기한 다시 열기')
  const { MARKET_DOWNLOAD_BLOCK_REASON_LABELS } = load('src/lib/admin-orders.ts')
  assert.equal(MARKET_DOWNLOAD_BLOCK_REASON_LABELS.download_period_expired, '다운로드 기간 종료')
})

// ───── 8. 상품 상세·자료 보관함 목록 함수를 실제로 돌린다(가짜 DB): route 와 같은 판정으로 파일마다 다섯 값이 나온다 ─────
const EXPIRED_AT = '2020-01-08T15:00:00.000Z'
const OPEN_UNTIL = '2999-01-08T15:00:00.000Z'
const FIRST_AT = '2020-01-01T03:00:00.000Z'
function runListFunctions({ orders, refunds = [], previewOrders = null }) {
  const entitlementRows = [
    { id: 'ent-a', workspace_subject: 'korean', user_id: 'user-1', item_id: ITEM, scope: 'subproduct', subproduct_id: 'sub-1', file_id: null, source_order_id: 'order-a', status: 'active', created_at: '2026-12-01T05:00:00.000Z' },
    { id: 'ent-b', workspace_subject: 'korean', user_id: 'user-1', item_id: ITEM, scope: 'item', subproduct_id: null, file_id: null, source_order_id: 'order-b', status: 'active', created_at: '2026-12-02T05:00:00.000Z' },
  ].filter((row) => orders[row.source_order_id])
  const orderRows = Object.entries(orders).map(([id, columns]) => ({
    id, workspace_subject: 'korean', user_id: 'user-1', item_id: ITEM, status: 'completed', purchase_type: id === 'order-b' ? 'bundle' : 'subproduct',
    created_at: '2026-12-01T05:00:00.000Z', charged_credits: 100, refund_committed_credits: 0, credit_consumptions: [], refund_period_days: null,
    download_hold_days: null, download_after_days: null, download_first_at: null, download_expires_at: null, ...columns,
  }))
  const tables = {
    market_purchases: [],
    // PostgREST 는 상세·route 의 권한 조회에 출처 주문을 source_order 로 돌려준다(보관함은 주문 행을 따로 읽는다)
    market_entitlements: entitlementRows.map((row) => {
      const order = orderRows.find((candidate) => candidate.id === row.source_order_id)
      return { ...row, source_order: { download_expires_at: order.download_expires_at, download_first_at: order.download_first_at, download_after_days: order.download_after_days } }
    }),
    market_items: [{ id: ITEM, workspace_subject: 'korean', status: 'published', is_active: true, deleted_at: null, title: '상품', category_item_id: null, summary: null, exam_year: null, grade_level: null }],
    market_item_files: [],
    market_download_events: [],
    market_category_items: [],
    market_subproduct_files: [
      { id: 'file-1', item_id: ITEM, subproduct_id: 'sub-1', file_type_id: 'ft', original_file_name: 'a.pdf', workspace_subject: 'korean', is_active: true, deleted_at: null },
      { id: 'file-2', item_id: ITEM, subproduct_id: 'sub-2', file_type_id: 'ft', original_file_name: 'b.pdf', workspace_subject: 'korean', is_active: true, deleted_at: null },
    ],
    market_item_subproducts: [
      { id: 'sub-1', item_id: ITEM, workspace_subject: 'korean', title: '문제', category_id: 'cat-1' },
      { id: 'sub-2', item_id: ITEM, workspace_subject: 'korean', title: '해설', category_id: 'cat-2' },
    ],
    market_file_types: [{ id: 'ft', workspace_subject: 'korean', code: 'pdf', label: 'PDF' }],
    market_subproduct_categories: [
      { id: 'cat-1', workspace_subject: 'korean', name: '문제(PDF)', slug: 'question_pdf', sort_order: 1 },
      { id: 'cat-2', workspace_subject: 'korean', name: '해설(PDF)', slug: 'answer_pdf', sort_order: 2 },
    ],
    market_purchase_orders: orderRows,
    market_purchase_lines: [],
    market_refund_requests: refunds.map((row, index) => ({ id: `refund-${index}`, target_kind: 'v2_order', status: 'pending', refund_kind: 'full', refund_subproduct_ids: null, created_at: '2026-12-03T05:00:00.000Z', ...row })),
  }
  const { client } = createFakeAdmin(({ table, ops }) => {
    const rows = tables[table].filter((row) => ops.every(([name, column, value]) => (name !== 'eq' && name !== 'is') || row[column] === value))
    return { data: ops.some(([name]) => name === 'maybeSingle') ? rows[0] ?? null : rows, error: null }
  })
  const itemsServer = load('src/lib/market-items-server.ts', {
    '@/lib/supabase/bypass': { createAdminClient: () => client },
    '@/lib/market-refunds': {
      buildRefundTargetSnapshotFromOrder: (order) => order,
      buildRefundTargetSnapshotFromPurchase: (row) => row,
      getMarketRefundEligibility: async () => ({ requestedRefundCredits: 0, purchasedAt: '2026-12-01T05:00:00.000Z', refundDeadline: null, downloadCount: 0, status: 'blocked', reason: null, upgradeOrderIds: [] }),
      getMarketRefundPolicyCached: async () => null,
      previewMarketPartialRefund: async () => ({ code: 'NOT_ELIGIBLE', targets: [] }),
    },
    '@/lib/workspace-subject': workspaceSubject,
    '@/lib/market-images': marketImages,
    '@/lib/market-category-tree': load('src/lib/market-category-tree.ts', { '@/lib/workspace-subject': workspaceSubject }),
    '@/lib/checkout-consent-preview': { readDownloadPeriodPreviewOrders: async () => (previewOrders ? new Map(Object.entries(previewOrders)) : null) },
  })
  const five = (file) => [file.id, file.downloadExpiresAt, file.downloadStarted, file.downloadExpired, file.pendingRefundBlocked, file.downloadAfterDays]
  return {
    detail: async () => (await itemsServer.listMarketSubproductDownloadFilesForUser('user-1', ITEM, 'korean')).map(five),
    library: async () => ((await itemsServer.listMarketLibraryRowsForUser('user-1', 'korean'))[0]?.v2DownloadFiles ?? []).map(five),
  }
}

test('목록 함수: 시행 전 상태(주문의 다운로드 열이 빈 주문)는 28번 전과 같은 값이다 — 기한 없음, 환불 심사 중일 때만 막힘', async () => {
  const plain = runListFunctions({ orders: { 'order-a': {}, 'order-b': {} } })
  const expected = [['file-1', null, false, false, false, null], ['file-2', null, false, false, false, null]]
  assert.deepEqual(await plain.detail(), expected)
  assert.deepEqual(await plain.library(), expected)
  // 개별 주문만 있고 그 주문이 환불 심사 중이면 지금처럼 '환불 심사 중'으로 막힌다
  const pending = runListFunctions({ orders: { 'order-a': {} }, refunds: [{ order_id: 'order-a' }] })
  assert.deepEqual(await pending.detail(), [['file-1', null, false, false, true, null]])
  assert.deepEqual(await pending.library(), [['file-1', null, false, false, true, null]])
})

test('목록 함수: 상세와 보관함이 같은 값을 낸다 — 좁은 권한의 주문이 끝났으면 넓은 권한의 주문에 붙고, 모두 끝나면 기간 종료', async () => {
  const expiredA = { download_hold_days: 30, download_after_days: 7, download_first_at: FIRST_AT, download_expires_at: EXPIRED_AT }
  const openB = { download_hold_days: 30, download_after_days: 14, download_first_at: null, download_expires_at: OPEN_UNTIL }
  // 개별 주문 A 는 끝났고 패키지 주문 B 는 받기 전: 두 파일 모두 B 에 붙는다(B 가 처음 받는 주문이라 확인 창 대상)
  const both = runListFunctions({ orders: { 'order-a': expiredA, 'order-b': openB } })
  const attachedToB = [['file-1', OPEN_UNTIL, false, false, false, 14], ['file-2', OPEN_UNTIL, false, false, false, 14]]
  assert.deepEqual(await both.detail(), attachedToB)
  assert.deepEqual(await both.library(), attachedToB)
  // 개별 주문 A 만 있고 끝남: 기간 종료(환불 심사 중으로 보이지 않는다)
  const onlyA = runListFunctions({ orders: { 'order-a': expiredA } })
  assert.deepEqual(await onlyA.detail(), [['file-1', EXPIRED_AT, true, true, false, 7]])
  assert.deepEqual(await onlyA.library(), [['file-1', EXPIRED_AT, true, true, false, 7]])
  // 끝난 주문이 환불 심사 중이면 '환불 심사 중'이 먼저다
  const pendingExpired = runListFunctions({ orders: { 'order-a': expiredA }, refunds: [{ order_id: 'order-a' }] })
  assert.deepEqual(await pendingExpired.detail(), [['file-1', EXPIRED_AT, true, false, true, 7]])
  assert.deepEqual(await pendingExpired.library(), [['file-1', EXPIRED_AT, true, false, true, 7]])
  // 받은 뒤(기한 남음)
  const started = runListFunctions({ orders: { 'order-a': { ...expiredA, download_expires_at: OPEN_UNTIL } } })
  assert.deepEqual(await started.detail(), [['file-1', OPEN_UNTIL, true, false, false, 7]])
  assert.deepEqual(await started.library(), [['file-1', OPEN_UNTIL, true, false, false, 7]])
})

test('목록 함수: 개발 전용 미리보기 파일은 화면용 값만 덮는다(두 목록 함수에서 같은 값)', async () => {
  const preview = runListFunctions({
    orders: { 'order-a': {} },
    previewOrders: { 'order-a': { downloadExpiresAt: EXPIRED_AT, downloadFirstAt: FIRST_AT, downloadAfterDays: 7 } },
  })
  assert.deepEqual(await preview.detail(), [['file-1', EXPIRED_AT, true, true, false, 7]])
  assert.deepEqual(await preview.library(), [['file-1', EXPIRED_AT, true, true, false, 7]])
})

// ───── 9. 환불 승인 화면의 경고(15절 1): 일부 환불 뒤 남는 자료가 다른 주문의 권한에 기대는 경우 ─────
function loadRefundWarnings({ bundle = {}, other = {}, approved = [], nowOrder = 'order-b' }) {
  const tables = {
    market_purchase_orders: [
      { id: 'order-b', user_id: 'user-1', item_id: ITEM, purchase_type: 'bundle', download_expires_at: OPEN_UNTIL, ...bundle },
      { id: 'order-s', user_id: 'user-1', item_id: ITEM, purchase_type: 'subproduct', download_expires_at: OPEN_UNTIL },
    ],
    market_bundle_line_components: [
      { order_id: 'order-b', subproduct_id: 'sub-1', category_slug: 'question_pdf' },
      { order_id: 'order-b', subproduct_id: 'sub-2', category_slug: 'answer_pdf' },
    ],
    // 그 회원이 개별 주문 A 로도 가진 자료(문제 PDF). PostgREST 는 출처 주문을 source_order 로 돌려준다.
    market_entitlements: [
      { user_id: 'user-1', item_id: ITEM, scope: 'subproduct', status: 'active', subproduct_id: 'sub-1', source_order_id: 'order-a', source_order: { download_expires_at: EXPIRED_AT }, ...other },
      { user_id: 'user-1', item_id: ITEM, scope: 'subproduct', status: 'active', subproduct_id: 'sub-2', source_order_id: nowOrder, source_order: { download_expires_at: OPEN_UNTIL } },
    ],
    market_item_subproducts: [
      { id: 'sub-1', title: '문제', market_subproduct_categories: { name: '문제(PDF)', slug: 'question_pdf' } },
      { id: 'sub-2', title: '해설', market_subproduct_categories: { name: '해설(PDF)', slug: 'answer_pdf' } },
      { id: 'sub-9', title: '문제 교체본', market_subproduct_categories: { name: '문제(PDF)', slug: 'question_pdf' } },
    ],
    market_refund_requests: approved.map((ids) => ({ order_id: 'order-b', status: 'approved', refund_subproduct_ids: ids })),
  }
  return loadRefunds(({ table, ops }) => {
    const rows = tables[table].filter((row) => ops.every(([name, column, value]) => (
      name === 'eq' || name === 'is' ? row[column] === value : name === 'neq' ? row[column] !== value : true
    )))
    return { data: ops.some(([name]) => name === 'maybeSingle') ? rows[0] ?? null : rows, error: null }
  })
}

test('환불 승인 경고: 남는 자료가 기한이 끝났거나 먼저 끝나는 다른 주문의 권한에 기대면 알리고, 아니면 알리지 않는다', async () => {
  const warn = (options, targets) => loadRefundWarnings(options).listMarketRefundRemainingDownloadWarnings({ orderId: 'order-b', refundSubproductIds: targets })
  // 해설만 환불하고 문제는 남긴다 → 문제는 개별 주문 A 의 권한에 기대는데 A 의 기한이 끝났다
  assert.deepEqual(await warn({}, ['sub-2']), [
    { subproductId: 'sub-1', title: '문제(PDF)', otherOrderId: 'order-a', otherOrderExpiresAt: EXPIRED_AT, expired: true, endsEarlier: false },
  ])
  // A 의 기한이 남았지만 패키지 주문보다 먼저 끝난다
  const earlier = '2998-01-01T15:00:00.000Z'
  assert.deepEqual((await warn({ other: { source_order: { download_expires_at: earlier } } }, ['sub-2'])).map((row) => [row.expired, row.endsEarlier]), [[false, true]])
  // 패키지 주문이 기한 없는 주문이면 기한이 있는 다른 주문이 먼저 끝난다
  assert.deepEqual((await warn({ bundle: { download_expires_at: null }, other: { source_order: { download_expires_at: earlier } } }, ['sub-2'])).map((row) => row.endsEarlier), [true])
  // 알리지 않는 경우: 다른 주문이 더 늦게 끝남·기한 없음, 그 자료를 이번에 환불함, 이미 환불된 구성, 패키지 주문이 아님
  assert.deepEqual(await warn({ bundle: { download_expires_at: earlier }, other: { source_order: { download_expires_at: OPEN_UNTIL } } }, ['sub-2']), [])
  assert.deepEqual(await warn({ other: { source_order: { download_expires_at: null } } }, ['sub-2']), [])
  assert.deepEqual(await warn({}, ['sub-1']), [])
  assert.deepEqual(await warn({ approved: [['sub-1']] }, ['sub-2']), [])
  assert.deepEqual(await loadRefundWarnings({}).listMarketRefundRemainingDownloadWarnings({ orderId: 'order-s', refundSubproductIds: [] }), [])
  // 같은 분류의 교체본을 다른 주문으로 가진 경우도 그 구성 자료로 알린다
  assert.deepEqual((await warn({ other: { subproduct_id: 'sub-9' } }, ['sub-2'])).map((row) => [row.subproductId, row.otherOrderId]), [['sub-1', 'order-a']])
})

test('환불 승인 경고는 읽기 조회뿐이다: 승인·환불 함수는 이 값을 보지 않고, 목록 route 는 읽지 못해도 목록을 돌려준다', () => {
  const refunds = read('src/lib/market-refunds.ts')
  const warningStart = refunds.indexOf('export async function listMarketBundleOtherOrderCoverage(')
  const warnings = refunds.slice(warningStart)
  assert.doesNotMatch(warnings, /\.(insert|update|upsert|delete|rpc)\(/)
  // 승인·거부·예외 환불 처리 코드는 경고 함수를 부르지 않는다(막지 않는다)
  const before = refunds.slice(0, warningStart)
  assert.equal((before.match(/listMarketBundleOtherOrderCoverage\(/g) ?? []).length, 1)
  assert.match(before, /otherOrderCoverage = await listMarketBundleOtherOrderCoverage\(orderId\)/)
  assert.doesNotMatch(before, /listMarketRefundRemainingDownloadWarnings/)
  const route = read('src/app/api/admin/market/refunds/route.ts')
  assert.match(route, /if \(row\.status !== 'pending' \|\| !row\.order_id \|\| targets\.length === 0\) return \{ \.\.\.row, remainingDownloadWarnings: \[\] \}/)
  assert.match(route, /return \{ \.\.\.row, remainingDownloadWarnings: null \}/)
  assert.doesNotMatch(read('src/app/api/admin/market/refunds/[id]/route.ts'), /remainingDownloadWarnings|listMarketRefundRemainingDownloadWarnings/)
})
