import assert from 'node:assert/strict'
import test from 'node:test'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import '../src/components/features/passages/node-test-register.mjs'

// 28번 계획(docs/plan-bundle28-download-period.md) 9절·12-3 '동의': 다운로드 기간 두 일수가 결제 동의 원문·지문에 들어가는 규칙(TS).
// 같은 예시 묶음(tests/fixtures/bundle28-consent-examples.json)을 SQL(build_checkout_consent_v2) 리허설이 써서 TS 지문 = SQL 지문을 맞춘다.
const consent = await import('../src/lib/checkout-consent.ts')
const policy = await import('../src/lib/market-purchase-policy.ts')
const admin = await import('../src/lib/checkout-consent-admin.ts')

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const examples = JSON.parse(read('tests/fixtures/bundle28-consent-examples.json'))
const bundle11 = JSON.parse(read('tests/fixtures/bundle11-consent-examples.json'))
const sha = (text) => createHash('sha256').update(text, 'utf8').digest('hex')
const valueOf = (c) => {
  const value = { ...examples.base, ...c.patch }
  for (const key of c.remove) delete value[key]
  for (const [key, raw] of Object.entries(c.rawNumbers)) value[key] = JSON.parse(raw)
  return value
}
const caseOf = (name) => examples.cases.find((c) => c.name.startsWith(name))
const draftOf = (c) => consent.buildCheckoutConsentDraft('market', valueOf(c), examples.refundDays)

// 기준 벡터의 두 일수는 일부러 서로 다른 값(보관 30·받은 뒤 7)이다 — 같은 값이면 두 자리표시가 서로 바뀌어 채워져도 원문이 같아 가려낼 수 없다.
// 시행 값(4판: 보관 7·받은 뒤 7·환불 7)은 아래 '세 숫자가 모두 7' 벡터와 tests/bundle28-download-period-db-contract.test.mjs(시행 스크립트의 값)가 본다.
test('기준 벡터: 다운로드 기간 줄이 요약의 맨 앞이고 세 자리표시가 모두 채워진 원문·지문', () => {
  const draft = draftOf(caseOf('기준'))
  assert.ok(draft)
  const text = consent.buildCheckoutConsentText(draft)
  assert.equal(text, [
    '주문 내용·구매 조건 확인 및 동의',
    '자료는 구매일 다음 날부터 30일째 되는 날까지 받을 수 있어요. 하나라도 받으면 같은 주문의 받지 않은 자료까지 처음 받은 날 다음 날부터 7일째 되는 날까지만 받을 수 있어요.',
    '받지 않은 자료는 구매일 다음 날부터 7일째 되는 날까지 환불을 신청할 수 있어요.',
    '받은 자료는 환불되지 않아요.',
    '하자가 있으면 환불돼요.',
    '자료 다운로드 기간', '보관 30일째, 받은 뒤 7일째 본문',
    '자료 환불 안내',
    '구매한 자료는 구매일 다음 날부터 30일째 되는 날까지 처음 받을 수 있고, 하나라도 받으면 처음 받은 날의 다음 날부터 7일째 되는 날까지 다시 받을 수 있습니다.',
    '받지 않은 자료는 7일째 되는 날까지 환불을 신청할 수 있습니다.',
    '자료 이용 범위', '이용 범위 본문',
    '취소·환불정책', '링크:refundPolicy',
    '서비스 이용약관', '링크:serviceTerms',
  ].join('\n'))
  assert.equal(sha(text), caseOf('기준').noticeSha256)
  assert.doesNotMatch(text, /[{}]/)
  // 묶음에 두 일수가 실린다(주문에 고정될 값 = 회원이 본 값)
  assert.deepEqual([draft.refundDays, draft.downloadHoldDays, draft.downloadAfterDays], [7, 30, 7])
  // 요약 줄 순서: 다운로드 기간 → 환불 기간 → 환불 제한 → 덧붙임
  assert.deepEqual(consent.getCheckoutConsentSpec('market', examples.base).summaryRoles.map((role) => role.role),
    ['downloadPeriod', 'refundPeriod', 'restriction', 'note'])
  assert.deepEqual(consent.CHECKOUT_CONSENT_MARKET_DOWNLOAD_ROLE.placeholders, ['{자료보관기간}', '{자료다운로드기간}'])
})

test('예시 묶음: 받음·거절·지문이 정해진 값과 같다(SQL 리허설과 같은 파일)', () => {
  assert.ok(examples.cases.length >= 21)
  for (const c of examples.cases) {
    const value = valueOf(c)
    const draft = consent.buildCheckoutConsentDraft('market', value, examples.refundDays)
    assert.equal(draft !== null, c.ok, c.name)
    assert.equal(consent.checkCheckoutConsentKeys('market', value).length === 0, c.ok, c.name)
    if (c.ok) assert.equal(sha(consent.buildCheckoutConsentText(draft)), c.noticeSha256, c.name)
  }
  // 12-3 이 짚은 경우가 모두 들어 있다
  for (const name of ['글자 "7"', '7.5', '0', '3651', '보관 일수만 있음', '받은 뒤 일수만 있음', '두 일수가 있는데 다운로드 기간 줄 없음',
    '다운로드 기간 줄에 보관 자리표시 없음', '다운로드 기간 줄에 받은 뒤 자리표시 없음', '두 일수가 없는데 다운로드 기간 줄 있음',
    '두 일수가 없는데 항목이 가리킨 본문에 새 자리표시', '요약 합계 341자']) {
    assert.ok(examples.cases.some((c) => c.name.startsWith(name) && c.ok === false), name)
  }
  assert.equal(caseOf('요약 합계 340자').ok, true)
  assert.equal(consent.CHECKOUT_CONSENT_MARKET_SUMMARY_TOTAL_MAX, 340)
})

test('세 숫자가 모두 7(4판 시행 값): 묶음이 만들어지고, 세 자리표시가 같은 글자로 채워져도 중괄호가 남지 않으며 지문은 기준과 다르다', () => {
  const same = caseOf('세 숫자가 모두 7')
  assert.equal(same.ok, true)
  const draft = draftOf(same)
  assert.deepEqual([draft.refundDays, draft.downloadHoldDays, draft.downloadAfterDays], [7, 7, 7])
  const text = consent.buildCheckoutConsentText(draft)
  assert.equal(sha(text), same.noticeSha256)
  assert.notEqual(same.noticeSha256, caseOf('기준').noticeSha256)
  assert.doesNotMatch(text, /[{}]|30/)
  // 기준 벡터의 원문에서 보관 일수 자리(30)만 7 로 바뀐 글이다 — 받은 뒤 일수·환불 기간 자리는 그대로
  assert.equal(text, consent.buildCheckoutConsentText(draftOf(caseOf('기준'))).replaceAll('30', '7'))
  assert.equal(draft.consentSummary[0].match(/7일째/g).length, 2)
  assert.equal(draft.consentItems[0].texts[0], '보관 7일째, 받은 뒤 7일째 본문')
})

test('숫자를 글자로: 7.0 은 7 로 채워 지문이 같고, 두 일수를 바꾸면 지문이 달라진다', () => {
  assert.equal(caseOf('7.0').noticeSha256, caseOf('기준').noticeSha256)
  assert.notEqual(caseOf('두 일수 60·14').noticeSha256, caseOf('기준').noticeSha256)
  const changed = draftOf(caseOf('두 일수 60·14'))
  assert.deepEqual([changed.downloadHoldDays, changed.downloadAfterDays], [60, 14])
  assert.match(changed.consentSummary[0], /60일째 되는 날까지 받을 수 있어요.*14일째 되는 날까지만/)
  // 제목·항목 이름에도 채운다
  const filled = draftOf(caseOf('제목·항목 이름에도 채운다'))
  assert.equal(filled.consentTitle, '30·7 확인')
  assert.equal(filled.consentItems[0].label, '30·7')
})

test('두 일수가 없는 값(지금 저장된 모양)은 28번 전과 글자 하나 다르지 않다: 11번 예시 묶음의 지문 그대로', () => {
  for (const c of bundle11.cases.filter((entry) => entry.ok)) {
    const value = { ...bundle11.bases[c.kind], ...c.patch }
    for (const key of c.remove) delete value[key]
    const draft = consent.buildCheckoutConsentDraft(c.kind, value, bundle11.refundDays[c.kind])
    assert.equal(sha(consent.buildCheckoutConsentText(draft)), c.noticeSha256, c.name)
    assert.deepEqual([draft.downloadHoldDays, draft.downloadAfterDays], [null, null], c.name)
  }
  // 두 일수가 없으면 사양은 그대로(다운로드 기간 줄 없음, 자리표시는 환불 기간 하나)
  assert.equal(consent.getCheckoutConsentSpec('market', bundle11.bases.market), consent.CHECKOUT_CONSENT_SPECS.market)
  assert.deepEqual(consent.CHECKOUT_CONSENT_SPECS.market.summaryRoles.map((role) => role.role), ['refundPeriod', 'restriction', 'note'])
  // 충전은 두 일수 키가 있어도 보지 않는다
  assert.equal(consent.readCheckoutConsentDownloadDays('point_charge', { downloadHoldDays: 'x' }), null)
  assert.equal(consent.getCheckoutConsentSpec('point_charge', {}), consent.CHECKOUT_CONSENT_SPECS.point_charge)
})

test('두 일수 읽기는 구매 고지 모듈과 동의 모듈이 같은 결과를 낸다(없음·값·틀림)', () => {
  const vectors = [
    [{}, 'none'], [{ downloadHoldDays: 30, downloadAfterDays: 7 }, 'on'], [{ downloadHoldDays: 1, downloadAfterDays: 3650 }, 'on'],
    [{ downloadHoldDays: 30 }, 'invalid'], [{ downloadAfterDays: 7 }, 'invalid'], [{ downloadHoldDays: '30', downloadAfterDays: 7 }, 'invalid'],
    [{ downloadHoldDays: 30, downloadAfterDays: 7.5 }, 'invalid'], [{ downloadHoldDays: 0, downloadAfterDays: 7 }, 'invalid'],
    [{ downloadHoldDays: 3651, downloadAfterDays: 7 }, 'invalid'], [{ downloadHoldDays: null, downloadAfterDays: null }, 'invalid'],
    [{ downloadHoldDays: -1, downloadAfterDays: 7 }, 'invalid'],
  ]
  for (const [value, status] of vectors) {
    const setting = policy.readMarketDownloadPeriodSetting(value)
    assert.equal(setting.status, status, JSON.stringify(value))
    const days = consent.readCheckoutConsentDownloadDays('market', value)
    assert.equal(days === 'invalid' ? 'invalid' : days === null ? 'none' : 'on', status, JSON.stringify(value))
    if (status === 'on') assert.deepEqual(days, policy.toMarketDownloadPeriodDays(setting))
  }
  assert.equal(policy.MARKET_REFUND_DAYS_MAX, consent.MARKET_DOWNLOAD_PERIOD_DAYS_MAX)
  assert.equal(policy.MARKET_DOWNLOAD_HOLD_DAYS_PLACEHOLDER, consent.MARKET_DOWNLOAD_HOLD_PLACEHOLDER)
  assert.equal(policy.MARKET_DOWNLOAD_AFTER_DAYS_PLACEHOLDER, consent.MARKET_DOWNLOAD_AFTER_PLACEHOLDER)
})

test('바깥에서 받은 묶음 해석: 두 일수 키가 없으면 null, 있으면 둘 다 1~3650 정수여야 한다', () => {
  const draft = draftOf(caseOf('기준'))
  const bundle = { ...draft, noticeSha256: sha(consent.buildCheckoutConsentText(draft)) }
  const parsed = consent.parseCheckoutConsentBundle(bundle)
  assert.deepEqual([parsed.downloadHoldDays, parsed.downloadAfterDays], [30, 7])
  assert.equal(sha(consent.buildCheckoutConsentText(parsed)), bundle.noticeSha256)
  // 28번 전 DB 함수·두 일수가 없는 묶음: 키가 없다
  const legacy = { ...bundle }
  delete legacy.downloadHoldDays
  delete legacy.downloadAfterDays
  assert.deepEqual([consent.parseCheckoutConsentBundle(legacy).downloadHoldDays, consent.parseCheckoutConsentBundle(legacy).downloadAfterDays], [null, null])
  for (const bad of [{ downloadHoldDays: 30, downloadAfterDays: null }, { downloadHoldDays: '30' }, { downloadAfterDays: 7.5 }, { downloadHoldDays: 0 }, { downloadAfterDays: 3651 }]) {
    assert.equal(consent.parseCheckoutConsentBundle({ ...bundle, ...bad }), null, JSON.stringify(bad))
  }
})

test('관리자 입력 정리: 다운로드 기간 줄을 버리지 않고, 역할 이름표가 있다', () => {
  const normalized = admin.normalizeCheckoutConsentKeysInput('market', examples.base)
  assert.deepEqual(Object.keys(normalized.consentSummary).sort(), ['downloadPeriod', 'note', 'refundPeriod', 'restriction'])
  assert.equal(normalized.consentSummary.downloadPeriod, examples.base.consentSummary.downloadPeriod)
  assert.equal(admin.CHECKOUT_CONSENT_ROLE_LABELS.downloadPeriod, '다운로드 기간')
  // 충전에는 이 줄이 없다
  assert.equal(Object.hasOwn(admin.normalizeCheckoutConsentKeysInput('point_charge', { consentSummary: { downloadPeriod: 'x' } }).consentSummary, 'downloadPeriod'), false)
  // 지문에 드는 칸: 항목이 가리키면 다운로드 기간 본문도 지문에 든다
  const fields = admin.checkoutConsentFingerprintFields('market', 2, examples.base)
  assert.ok(fields.has('downloadPeriodNotice') && fields.has('consentSummary') && fields.has('confirmNotice'))
})

test('1판(펼친 고지) 갈래: 두 일수가 있으면 체크 문구에 두 자리표시 필수, 값이 틀리면 닫힘, 없으면 28번 전과 같은 글', () => {
  const texts = {
    checkboxLabel: '보관 {자료보관기간}일째·받은 뒤 {자료다운로드기간}일째·환불 {자료환불기간}일째 확인',
    confirmNotice: '환불 {자료환불기간}일째, 다운로드 {자료다운로드기간}일째',
  }
  const base = { version: 1, refundDays: 7, usageScopeNotice: 'a', downloadPeriodNotice: 'b', detailRefundNotice: 'c', refundExpiredReason: 'd', purchaseCompleteNotice: 'e', partialRefundConfirmNotice: 'f', ...texts }
  const on = { status: 'on', downloadHoldDays: 30, downloadAfterDays: 7 }
  assert.deepEqual(policy.buildMarketPurchaseNoticeTexts(base, on), {
    checkboxLabel: '보관 30일째·받은 뒤 7일째·환불 7일째 확인',
    confirmNotice: '환불 7일째, 다운로드 7일째',
  })
  assert.equal(policy.buildMarketPurchaseNoticeTexts({ ...base, checkboxLabel: '환불 {자료환불기간}일째·{자료보관기간}' }, on), null)
  assert.equal(policy.buildMarketPurchaseNoticeTexts(base, { status: 'invalid' }), null)
  // 두 일수가 없는데 새 자리표시가 있으면 채울 숫자가 없어 닫는다
  assert.equal(policy.buildMarketPurchaseNoticeTexts(base, { status: 'none' }), null)
  const legacy = { ...base, checkboxLabel: '환불 {자료환불기간}일째 확인', confirmNotice: '본문 {자료환불기간}' }
  assert.deepEqual(policy.buildMarketPurchaseNoticeTexts(legacy, { status: 'none' }), { checkboxLabel: '환불 7일째 확인', confirmNotice: '본문 7' })
})

test('SQL 과 같은 규칙이 28번 마이그레이션에 있다(자리표시·역할·한도·정수로 바꾼 뒤 글자로)', () => {
  const migration = read('supabase/migrations/20261228100000_market_download_period.sql')
  const build = migration.slice(migration.indexOf('CREATE OR REPLACE FUNCTION public.build_checkout_consent_v2('), migration.indexOf('CREATE OR REPLACE FUNCTION public.record_purchase_notice_ack('))
  assert.match(build, /v_roles := ARRAY\['downloadPeriod', 'refundPeriod', 'restriction', 'note'\];/)
  assert.match(build, /IF p_kind = 'market' AND v_total > 340 THEN/)
  assert.ok(build.includes("replace(replace(replace(v_line, '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)"))
  assert.match(build, /v_hold := v_hold_days::text;/)
  assert.match(build, /jsonb_build_object\('downloadHoldDays', v_hold_days, 'downloadAfterDays', v_after_days\)/)
})
