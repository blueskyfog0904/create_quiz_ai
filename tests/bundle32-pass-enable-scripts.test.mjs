import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { load } from './helpers/market-images-harness.mjs'
import { memberNotificationRules as rules, seedMemberNotificationTexts } from './helpers/member-notifications-harness.mjs'

// 32번 묶음(연간 회원권) 단계 5 시행 스크립트·끄기 스크립트(계획 13-1·13-3 ①'·13-5 단계 5·14-1 ㉓)의 계약.
// 기준: 문구 키 = src/lib/market-pass-content.ts MARKET_PASS_CONTENT_KEYS, 알림 종류 = M2 member_notification_texts_problem 의 v_kinds 끝 3개,
//   문구 초안 = 계획서에 초안 글이 있는 키는 그 글 그대로(PLAN_DRAFT_PATHS), 나머지 키는 초안(키·자리표시·숫자 규칙만 본다).
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const ON = read('supabase/scripts/20270101_bundle32_content_draft.sql')
const OFF = read('supabase/scripts/20270101_bundle32_notifications_off.sql')
const M2 = read('supabase/migrations/20270102101000_market_pass_core.sql')
const PLAN = read('docs/plan-bundle32-annual-pass.md')

const marketPass = load('src/lib/market-pass.ts')
const content = load('src/lib/market-pass-content.ts', { '@/lib/market-pass': marketPass })
const passAdmin = load('src/lib/market-pass-admin.ts', { '@/lib/admin-format': load('src/lib/admin-format.ts'), '@/lib/market-pass-content': content })

const PASS_KINDS = ['marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected']
const sqlArrayItems = (text) => [...text.matchAll(/'([^']+)'/g)].map((match) => match[1])
const dollarJson = (source, tag) => {
  const match = source.match(new RegExp(`constant jsonb := \\$${tag}\\$([\\s\\S]*?)\\$${tag}\\$;`))
  assert.ok(match, tag)
  return JSON.parse(match[1])
}
const block = (source, tag) => {
  const from = source.indexOf(`DO $${tag}$`)
  const to = source.indexOf(`$${tag}$;`, from)
  assert.ok(from >= 0 && to > from, tag)
  return source.slice(from, to)
}
const pinnedFunctions = (text) => Object.fromEntries([...text.matchAll(/ARRAY\['(public\.[^']+)', '([0-9a-f]{32})'/g)].map((m) => [m[1], m[2]]))
const m2Function = (name) => {
  const match = M2.match(new RegExp(`CREATE OR REPLACE FUNCTION public\\.${name}\\([\\s\\S]*?\\$fn_${name}\\$;`))
  assert.ok(match, name)
  return match[0]
}
const DRAFTS = dollarJson(ON, 'drafts')
const KINDS = dollarJson(ON, 'kinds')
const PLACEHOLDERS = dollarJson(ON, 'placeholders')
const TOKEN = /\{[^{}]*\}/g

// 계획서에 따옴표로 둘러싼 초안 글이 있는 키(3-7·4-5·6-3·8-5·10-2·10-4·12-5) — 스크립트 글이 그 글과 한 글자도 달라서는 안 된다.
const PLAN_DRAFT_PATHS = [
  'passesPage.scopeDescription', 'passesPage.cardDailyLimitLabel', 'passesPage.refundNotice', 'passesPage.extendButton', 'passesPage.extendNotice',
  'passesPage.myStatusNextWaiting', 'passesPage.comingSoon', 'passesPage.noProducts',
  'checkout.checkoutItems', 'checkout.agreeLabel',
  'result.completed',
  'itemDetail.passBanner', 'itemDetail.excludedItem', 'itemDetail.onHoldNotice', 'itemDetail.ownedFileNotice',
  'mypage.refundGuide', 'mypage.periodRefundInfo', 'mypage.refundButton', 'mypage.refundConfirm', 'mypage.refundRequested',
  'mypage.refundWithdrawButton', 'mypage.refundWithdrawConfirm', 'mypage.refundWithdrawDone', 'mypage.refundRequestRejected',
  'mypage.paymentsLineLabel', 'mypage.refundWithdrawErrors.PASS_REFUND_WITHDRAW_NOT_PENDING',
  ...content.MARKET_PASS_CONTENT_KEYS['common.statusLabels'].map((key) => `common.statusLabels.${key}`),
  'cart.passCoveredNotice',
]
// 계획서 글에서 일부러 바꾼 곳(스크립트 글 → 계획서 글). 결제 고지 첫 줄: DB 가 {가격}을 숫자만(예 300,000) 채우므로 '원'을 붙였다.
const PLAN_DRAFT_EDITS = new Map([
  ['{과목} 연간 회원권 · {가격}원 · {기간}일 · 자동 갱신 없음', '{과목} 연간 회원권 · {가격} · {기간}일 · 자동 갱신 없음'],
])
const planTextOf = (text) => PLAN_DRAFT_EDITS.get(text) ?? text

// 키마다 화면·DB 가 실제로 채우는 자리표시(그 밖의 자리표시는 회원에게 {…} 글자로 보인다). 표에 없는 키는 자리표시를 쓰지 않는다.
//   passes-view.tsx PassCard·PassesView·mineLines, pass-checkout-client.tsx(가격 줄은 {과목}·{가격}·{기간}만), pass-result-client.tsx,
//   market-pass-item-detail.ts(passBlock 도 같은 값), mypage passes(pass-period-model.ts·mypage-passes-view.tsx·mypage-pass-card.tsx),
//   mypage/payments/page.tsx, market-pass-reminders-server.ts(메일). 결제 고지(checkoutItems)는 M2 build_market_pass_checkout_notice 가 채우는 것만(아래 시험).
const CARD_VALUES = ['{과목}', '{가격}', '{기간}', '{하루상한}', '{환불기간}']
const POLICY_VALUES = ['{하루상한}', '{환불기간}']
const ITEM_VALUES = ['{과목}', '{오늘수}', '{하루상한}', '{만료일}']
const TODAY_VALUES = ['{과목}', '{오늘수}', '{하루상한}']
const PERIOD_VALUES = ['{과목}', '{시작일}', '{만료일}', '{기간}', '{가격}', '{받은수}', '{환불기한}', '{요청시각}']
const EMAIL_VALUES = ['{과목}', '{만료일}', '{남은일수}']
const PATH_PLACEHOLDERS = {
  'passesPage.cardPriceLabel': ['{과목}', '{가격}', '{기간}'],
  'passesPage.cardDurationLabel': CARD_VALUES,
  'passesPage.cardDailyLimitLabel': CARD_VALUES,
  'passesPage.cardRefundSummary': CARD_VALUES,
  'passesPage.cardItemCountLabel': CARD_VALUES,
  'passesPage.extendNotice': [...CARD_VALUES, '{만료일}'],
  'passesPage.refundNotice': POLICY_VALUES,
  'passesPage.cautions': POLICY_VALUES,
  'passesPage.myStatusActive': ['{과목}', '{만료일}'],
  'passesPage.myStatusNext': ['{과목}', '{다음시작일}'],
  'passesPage.myStatusNextWaiting': ['{과목}', '{다음시작일}'],
  'result.completed': ['{과목}', '{만료일}'],
  'result.pending': ['{과목}'],
  'result.failed': ['{과목}'],
  'result.expired': ['{과목}'],
  'result.refunded': ['{과목}'],
  'itemDetail.passBanner': ITEM_VALUES,
  'itemDetail.todayCountLabel': TODAY_VALUES,
  'itemDetail.excludedItem': ITEM_VALUES,
  'itemDetail.promoLink': ['{과목}'],
  'itemDetail.onHoldNotice': ['{과목}'],
  'passBlock.PASS_DAILY_LIMIT': TODAY_VALUES,
  'mypage.periodListTitle': ['{과목}'],
  'mypage.refundGuide': ['{환불기간}'],
  'mypage.periodRefundInfo': PERIOD_VALUES,
  'mypage.refundConfirm': PERIOD_VALUES,
  'mypage.refundRequested': PERIOD_VALUES,
  'mypage.refundWithdrawConfirm': PERIOD_VALUES,
  'mypage.refundRequestRejected': [...PERIOD_VALUES, '{사유}'],
  'mypage.paymentsLineLabel': ['{과목}'],
  'email.fromName': EMAIL_VALUES,
  'email.subject': EMAIL_VALUES,
  'email.bodyText': EMAIL_VALUES,
}
// 숫자 하드코딩 검사(초안 글 — 계획서 글은 계획서 그대로라 뺀다): 숫자는 자리표시로만. 메뉴 이름 '1:1 문의'만 숫자를 허용한다.
const hardcodedDigits = (text) => text.replaceAll('1:1 문의', '').match(/[0-9]/g)

// ─── 거래 꼴(파일 머리·BEGIN…COMMIT·잠금 시간·VERIFY·실행 직전 채움) ─────────────────────────────────────────
test('두 스크립트: BEGIN 으로 시작해 COMMIT 하나로 끝나는 한 거래이고, 잠금·문장 시간 상한과 VERIFY 가 있다', () => {
  for (const [name, source] of [['시행', ON], ['끄기', OFF]]) {
    const body = source.split('\n').filter((line) => !line.startsWith('--')).join('\n')
    assert.ok(body.trimStart().startsWith('BEGIN;'), `${name}: 머리말 뒤 첫 문장이 BEGIN`)
    assert.equal(source.split('\nCOMMIT;').length, 2, `${name}: COMMIT 하나`)
    assert.doesNotMatch(source, /\nROLLBACK;/, `${name}: 실제 실행본은 COMMIT`)
    assert.match(source, /SET LOCAL lock_timeout = '3s';\nSET LOCAL statement_timeout = '30s';/, name)
    assert.match(source, /RAISE EXCEPTION 'VERIFY: /, name)
    assert.match(source, /RAISE EXCEPTION 'VERIFY: audit row'/, name)
    // 실행 직전 채움: c_mode 가 비어 있으면 멈춘다
    assert.match(source, /c_mode constant text := NULL;/, name)
    assert.match(source, /IF c_mode IS DISTINCT FROM 'apply' THEN\s+RAISE EXCEPTION/, name)
    // 서명할 대표 계정(선례 28번과 같은 조회)
    assert.match(source, /p\.is_admin IS TRUE AND p\.admin_role = 'owner' AND u\.last_sign_in_at IS NOT NULL/, name)
    // 모든 DO 블록이 BEGIN 뒤·COMMIT 앞
    for (const match of source.matchAll(/DO \$([a-z0-9_]+)\$/g)) {
      assert.ok(match.index > source.indexOf('BEGIN;') && match.index < source.indexOf('\nCOMMIT;'), `${name}: ${match[1]} 은 같은 거래 안`)
    }
  }
  // 시행은 32번 코드 2차 배포 커밋을 적어야 돈다(옛 코드면 모든 회원 알림이 멈춘다 — 계획 9-1·13-5 단계 5)
  assert.match(ON, /c_deployed_commit constant text := NULL;/)
  assert.match(ON, /IF c_deployed_commit IS NULL OR c_deployed_commit !~ '\^\[0-9a-f\]\{7,40\}\$' THEN\s+RAISE EXCEPTION/)
  assert.ok(ON.indexOf('DO $bundle32_content_draft$') < ON.indexOf('DO $bundle32_notifications_on$'), '배포 커밋 확인 블록이 알림 블록보다 앞')
  assert.match(ON, /단계 4/)
  assert.match(OFF, /13-3 ①'/)
})

test('두 스크립트가 확인하는 함수 지문 = M2 적용 뒤 값(VERIFY 목록) 또는 M2 가 그대로 두는 값', () => {
  const verifyFrom = M2.lastIndexOf('v_fn text[][] := ARRAY[')
  const m2After = pinnedFunctions(M2.slice(verifyFrom, M2.indexOf('];', verifyFrom)))
  const sameFrom = M2.indexOf('v_same text[][] := ARRAY[')
  const m2Same = pinnedFunctions(M2.slice(sameFrom, M2.indexOf('];', sameFrom)))
  const expected = { ...m2Same, ...m2After }
  for (const [name, source] of [['시행', ON], ['끄기', OFF]]) {
    const pins = pinnedFunctions(source)
    assert.ok(Object.keys(pins).length >= 2, name)
    for (const [fn, md5] of Object.entries(pins)) assert.equal(md5, expected[fn], `${name}: ${fn}`)
  }
  assert.equal(pinnedFunctions(ON)['public.member_notification_texts_problem(jsonb)'], m2After['public.member_notification_texts_problem(jsonb)'])
  assert.equal(pinnedFunctions(OFF)['public.member_notification_texts_problem(jsonb)'], m2After['public.member_notification_texts_problem(jsonb)'])
  assert.ok(pinnedFunctions(ON)['public.market_pass_content_valid(jsonb)'])
  assert.ok(pinnedFunctions(ON)['public.build_market_pass_checkout_notice(uuid)'])
})

// ─── 문구 초안(market_pass_content) ────────────────────────────────────────────────────────────────────
test('문구 초안: 키는 모두 MARKET_PASS_CONTENT_KEYS 안의 경로이고, 목록 키만 글 배열이다', () => {
  const known = new Set(passAdmin.MARKET_PASS_CONTENT_PATHS)
  const paths = Object.keys(DRAFTS)
  assert.ok(paths.length > 0)
  for (const path of paths) {
    assert.ok(known.has(path), `목록 밖 키 ${path}`)
    const group = path.slice(0, path.lastIndexOf('.'))
    const key = path.slice(path.lastIndexOf('.') + 1)
    assert.ok(content.MARKET_PASS_CONTENT_KEYS[group].includes(key), path)
    const value = DRAFTS[path]
    if (passAdmin.isMarketPassContentListPath(path)) {
      assert.ok(Array.isArray(value) && value.length > 0 && value.every((item) => typeof item === 'string' && item.trim() === item && item !== ''), path)
    } else {
      assert.ok(typeof value === 'string' && value.trim() === value && value !== '', path)
    }
  }
  // 화면이 빈칸 없이 보이게 모든 키에 초안이 있다(이메일 문구 포함 — 저장은 대표만이지만 이 스크립트는 postgres 로 넣는다)
  assert.deepEqual([...paths].sort(), [...passAdmin.MARKET_PASS_CONTENT_PATHS].sort())
})

test('문구 초안: 관리자 저장 경로(buildMarketPassContentValue)가 같은 키로 만드는 중첩 값과 같은 모양이고, 화면 읽기가 모두 읽는다', () => {
  const texts = {}
  const lists = {}
  for (const [path, value] of Object.entries(DRAFTS)) (Array.isArray(value) ? lists : texts)[path] = value
  const built = passAdmin.buildMarketPassContentValue({ texts, lists })
  assert.equal(built.ok, true, built.error)
  // 스크립트가 경로를 '.' 로 나눠 jsonb_set 으로 넣는 값
  const nested = {}
  for (const [path, value] of Object.entries(DRAFTS)) {
    const parts = path.split('.')
    let node = nested
    for (const part of parts.slice(0, -1)) node = node[part] ??= {}
    node[parts.at(-1)] = value
  }
  assert.deepEqual(nested, built.value)
  const parsed = content.parseMarketPassContent({ version: 2, ...nested })
  assert.equal(Object.keys(parsed.texts).length + Object.keys(parsed.lists).length, Object.keys(DRAFTS).length)
  // 스크립트의 경로 검사 정규식이 모든 초안 키를 받는다
  for (const path of Object.keys(DRAFTS)) assert.match(path, /^[A-Za-z]+(\.[A-Za-z]+)?\.[A-Za-z_]+$/, path)
})

test('문구 초안: 계획서에 초안이 있는 키는 계획서 글 그대로다(판 표시 \' — 8판\' 과 결제 고지 첫 줄의 \'원\' 만 다름)', () => {
  const plan = PLAN.replaceAll(' — 8판)', ')')
  assert.equal(new Set(PLAN_DRAFT_PATHS).size, PLAN_DRAFT_PATHS.length)
  for (const path of PLAN_DRAFT_PATHS) {
    assert.ok(path in DRAFTS, `계획서 초안 키가 스크립트에 없음: ${path}`)
    for (const text of [DRAFTS[path]].flat()) {
      const planText = planTextOf(text)
      assert.ok(plan.includes(`"${planText}"`) || plan.includes(`'${planText}'`), `${path}: 계획서에 따옴표로 둘러싼 초안 글이 없음: ${planText}`)
    }
  }
  // 바꾼 곳은 결제 고지 첫 줄 하나뿐이고, 바꾼 내용은 {가격} 뒤 '원' 하나다
  for (const [script, planned] of PLAN_DRAFT_EDITS) {
    assert.ok(DRAFTS['checkout.checkoutItems'].includes(script), script)
    assert.equal(script.replace('{가격}원', '{가격}'), planned)
  }
  // 결제 고지(12-5)는 다섯 항목 순서 그대로, 동의 문구는 agreeLabel
  const notice = PLAN.slice(PLAN.indexOf('### 12-5.'), PLAN.indexOf('\n## 13.'))
  const positions = DRAFTS['checkout.checkoutItems'].map((item) => notice.indexOf(`"${planTextOf(item)}"`))
  assert.ok(positions.every((at) => at >= 0), '12-5 안의 글')
  assert.deepEqual([...positions].sort((a, b) => a - b), positions, '12-5 순서')
  assert.equal(positions.length, 5)
  assert.ok(notice.includes(`"${DRAFTS['checkout.agreeLabel']}"`))
})

test('문구 초안: 키마다 화면·DB 가 채우는 자리표시만 쓰고, {가격} 뒤에는 \'원\', 계획서 밖 초안 글에는 숫자가 없다', () => {
  const allowedAll = new Set(content.MARKET_PASS_CONTENT_PLACEHOLDERS)
  for (const [path, tokens] of Object.entries(PATH_PLACEHOLDERS)) {
    assert.ok(passAdmin.MARKET_PASS_CONTENT_PATHS.includes(path), path)
    for (const token of tokens) assert.ok(allowedAll.has(token), `${path} ${token}`)
  }
  for (const [path, value] of Object.entries(DRAFTS)) {
    if (path === 'checkout.checkoutItems') continue // 아래 시험(DB 가 채우는 자리표시)
    const allowed = PATH_PLACEHOLDERS[path] ?? []
    for (const text of [value].flat()) {
      for (const token of text.match(TOKEN) ?? []) assert.ok(allowed.includes(token), `${path}: ${token} 은 이 키에서 채워지지 않음`)
    }
  }
  // DB(결제 고지)·화면(fillMarketPassText)은 {가격}을 숫자만 채운다 → 글마다 {가격} 뒤에 '원'
  const builder = m2Function('build_market_pass_checkout_notice')
  assert.match(builder, /replace\(v_text, '\{가격\}', to_char\(v_product\.price, 'FM999,999,999'\)\)/)
  assert.equal(content.fillMarketPassText('{가격}', { '{가격}': 300000 }), '300,000')
  for (const text of Object.values(DRAFTS).flat()) {
    for (const match of text.matchAll(/\{가격\}/g)) assert.equal(text[match.index + '{가격}'.length], '원', text)
  }
  // 숫자(일수·개수·가격·기간)는 자리표시로만 — 계획서 글이 아닌 초안에는 숫자가 없다
  const planPaths = new Set(PLAN_DRAFT_PATHS)
  for (const [path, value] of Object.entries(DRAFTS)) {
    if (planPaths.has(path)) continue
    for (const text of [value].flat()) assert.equal(hardcodedDigits(text), null, `${path}: ${text}`)
  }
  // 메일 본문은 DB 검사(market_pass_content_valid)와 같이 꺾쇠·주소를 쓰지 않는다. 만료 안내(메일)에 다시 구매 권유를 넣지 않는다(9-5).
  assert.doesNotMatch(DRAFTS['email.bodyText'], /[<>]/)
  assert.doesNotMatch(DRAFTS['email.bodyText'], /(https?:|www\.|\/\/)/i)
  for (const path of ['email.fromName', 'email.subject', 'email.bodyText']) assert.doesNotMatch(DRAFTS[path], /구매/, path)
})

test('문구 초안: 자리표시는 허용 목록 안이고, 결제 고지는 DB 가 채우는 자리표시만 쓰며, 과목 이름을 글자로 쓰지 않는다', () => {
  const allowed = new Set(content.MARKET_PASS_CONTENT_PLACEHOLDERS)
  for (const text of Object.values(DRAFTS).flat()) {
    for (const token of text.match(TOKEN) ?? []) assert.ok(allowed.has(token), `${token} in ${text}`)
  }
  const builder = m2Function('build_market_pass_checkout_notice')
  const filled = new Set([...builder.matchAll(/replace\(v_text, '(\{[^']+\})'/g)].map((m) => m[1]))
  assert.ok(filled.size >= 5)
  for (const item of DRAFTS['checkout.checkoutItems']) {
    for (const token of item.match(TOKEN) ?? []) assert.ok(filled.has(token), `결제 고지 ${token}`)
  }
  // M2 가 넣는 상품 행의 과목 이름(subject_label)
  const labels = [...M2.matchAll(/\('(?:korean|english)', '([^']+)'/g)].map((m) => m[1])
  assert.deepEqual(labels, ['국어', '영어'])
  for (const text of Object.values(DRAFTS).flat()) for (const label of labels) assert.ok(!text.includes(label), `${label} in ${text}`)
  // VERIFY 가 그 세 묶음을 본다
  assert.match(ON, /c_subject_groups constant text\[\] := ARRAY\['passesPage', 'checkout', 'itemDetail'\];/)
  assert.match(ON, /strpos\(v #>> '\{\}', p\.subject_label\) > 0/)
})

test('문구 시행: 값이 없는 경로에만 넣고(있는 글은 그대로), 더할 것이 없으면 쓰지 않고 끝나며, VERIFY 가 있던 글 보존·새 글 범위·고지 생성을 본다', () => {
  const body = block(ON, 'bundle32_content_draft')
  assert.match(body, /SELECT s\.value INTO v_before FROM public\.system_settings s WHERE s\.key = 'market_pass_content' FOR UPDATE;/)
  assert.match(body, /IF \(v_after #> v_path\) IS NULL THEN\s+v_after := jsonb_set\(v_after, v_path, c_drafts -> v_key\);\s+v_added := v_added \|\| v_key;\s+ELSE\s+v_kept := v_kept \|\| v_key;/)
  assert.match(body, /IF cardinality\(v_added\) = 0 THEN\s+RAISE NOTICE[^;]+;\s+RETURN;/)
  assert.ok(body.indexOf('RETURN;') < body.indexOf('UPDATE public.system_settings'), '쓰기 전에 끝냄')
  assert.match(body, /jsonb_set\(v_after, '\{version\}', to_jsonb\(\(v_before ->> 'version'\)::integer \+ 1\)\)/)
  assert.match(body, /public\.market_pass_content_valid\(v_after\) IS NOT NULL THEN\s+RAISE EXCEPTION/)
  assert.match(body, /member_facing_text_pii_hits/)
  assert.match(body, /RAISE EXCEPTION 'VERIFY: an existing text changed'/)
  assert.match(body, /RAISE EXCEPTION 'VERIFY: new texts must be exactly the added draft paths'/)
  assert.match(body, /public\.build_market_pass_checkout_notice\(v_product\)/)
  assert.match(body, /record_admin_audit\(v_actor, 'market_pass_content_update', 'system_setting', 'market_pass_content'/)
  // 문구 저장에 쓰는 길은 이 설정 행 하나뿐이다(다른 설정을 건드리지 않는다)
  assert.deepEqual([...body.matchAll(/UPDATE public\.system_settings SET value = (\w+)[^;]*WHERE key = '([a-z_]+)'/g)].map((m) => [m[1], m[2]]),
    [['v_after', 'market_pass_content']])
})

// ─── 알림 종류(member_notification_texts) ─────────────────────────────────────────────────────────────────
test('알림 종류: 시행·끄기의 종류 목록 = M2 v_kinds 끝 3개(같은 순서) = 코드 목록, 모두 값에 없어도 되는 종류', () => {
  const fn = m2Function('member_notification_texts_problem')
  const kinds = sqlArrayItems(fn.match(/v_kinds text\[\] := ARRAY\[([\s\S]*?)\];/)[1])
  const optional = sqlArrayItems(fn.match(/v_optional text\[\] := ARRAY\[([\s\S]*?)\];/)[1])
  const locked = sqlArrayItems(fn.match(/v_locked text\[\] := ARRAY\[([\s\S]*?)\];/)[1])
  assert.deepEqual(kinds.slice(-3), PASS_KINDS)
  assert.deepEqual(rules.MEMBER_NOTIFICATION_KIND_KEYS.slice(-3), PASS_KINDS)
  for (const kind of PASS_KINDS) assert.ok(optional.includes(kind), kind)
  assert.deepEqual(Object.keys(KINDS), kinds.slice(-3), '시행 c_kinds 순서')
  assert.deepEqual(Object.keys(PLACEHOLDERS), kinds.slice(-3), '시행 c_placeholders 순서')
  const keyList = (source) => sqlArrayItems(source.match(/c_kind_keys constant text\[\] := ARRAY\[([^\]]*)\];/)[1])
  assert.deepEqual(keyList(ON), kinds.slice(-3))
  assert.deepEqual(keyList(OFF), kinds.slice(-3))
  // 끌 수 없는 종류(v_locked)는 켜진 채 넣고 내용에 {사유} 가 있다
  for (const kind of PASS_KINDS.filter((k) => locked.includes(k))) {
    assert.equal(KINDS[kind].enabled, true, kind)
    assert.ok(KINDS[kind].message.includes('{사유}'), kind)
  }
  assert.deepEqual(PASS_KINDS.filter((k) => locked.includes(k)), ['marketPassRefundRejected'])
})

test('알림 글: 자리표시 목록 = 코드 규칙, 제목·내용이 모두 채워졌고(계획서 초안은 그대로), 숫자는 자리표시로만, 비면 멈추는 검사는 남아 있다', () => {
  for (const kind of PASS_KINDS) {
    assert.deepEqual(PLACEHOLDERS[kind], [...rules.MEMBER_NOTIFICATION_KINDS[kind].placeholders], kind)
    assert.deepEqual(Object.keys(KINDS[kind]).sort(), ['enabled', 'message', 'title'], kind)
    assert.equal(typeof KINDS[kind].enabled, 'boolean', kind)
    for (const field of ['title', 'message']) {
      const text = KINDS[kind][field]
      assert.ok(typeof text === 'string' && text.trim() === text && text !== '', `${kind}.${field} 비어 있음`)
      for (const token of text.match(TOKEN) ?? []) assert.ok(PLACEHOLDERS[kind].includes(token), `${kind}.${field} ${token}`)
      for (const token of rules.MEMBER_NOTIFICATION_KINDS[kind].required) assert.ok(field !== 'message' || text.includes(token), `${kind}.${field} 에 ${token} 필수`)
    }
  }
  // 계획서(7-2)에 초안이 있는 글은 거절 알림 내용 하나뿐이고 그 글 그대로다. 나머지는 초안 — 숫자는 자리표시로만({금액}원·{남은일수}일).
  assert.equal(KINDS.marketPassRefundRejected.message, '{과목} 회원권 환불 요청이 거절됐어요. 사유: {사유}')
  assert.ok(PLAN.includes(`"${KINDS.marketPassRefundRejected.message}"`))
  for (const kind of PASS_KINDS) {
    for (const field of ['title', 'message']) {
      if (kind === 'marketPassRefundRejected' && field === 'message') continue
      assert.equal(hardcodedDigits(KINDS[kind][field]), null, `${kind}.${field}`)
    }
  }
  assert.ok(KINDS.marketPassRefundCompleted.message.includes('{금액}원'))
  // 만료 안내에 다시 구매 권유를 넣지 않는다(계획 9-5 — 광고성 정보 소지)
  for (const field of ['title', 'message']) assert.doesNotMatch(KINDS.marketPassExpiring[field], /구매/)
  const body = block(ON, 'bundle32_notifications_on')
  assert.match(body, /RAISE EXCEPTION '%: fill c_kinds before running/)
  assert.match(body, /RAISE EXCEPTION '%: placeholder not allowed for the kind: %'/)
  // 스크립트 글 그대로 코드·DB 같은 규칙을 통과한다
  const seed = seedMemberNotificationTexts()
  const texts = { ...seed, kinds: { ...seed.kinds, ...Object.fromEntries(PASS_KINDS.map((kind) => [kind, KINDS[kind]])) } }
  assert.equal(rules.memberNotificationTextsProblem(texts), null)
  assert.equal(rules.validateMemberNotificationTextsInput(texts), null)
})

test('알림 시행: 아직 없는 종류만 더하고(있는 종류는 그대로) revision +1, 셋 다 있으면 쓰지 않고 끝나며, VERIFY 가 다른 종류·키 불변을 본다', () => {
  const body = block(ON, 'bundle32_notifications_on')
  assert.match(body, /SELECT s\.value INTO v_texts FROM public\.system_settings s WHERE s\.key = 'member_notification_texts' FOR UPDATE;/)
  assert.match(body, /FROM jsonb_each\(c_kinds\) k WHERE NOT \(v_texts -> 'kinds'\) \? k\.key;/)
  assert.match(body, /IF v_add = '\{\}'::jsonb THEN\s+RAISE NOTICE[^;]+;\s+RETURN;/)
  assert.ok(body.indexOf('RETURN;') < body.indexOf('UPDATE public.system_settings'))
  assert.match(body, /jsonb_set\(jsonb_set\(v_texts, '\{kinds\}', \(v_texts -> 'kinds'\) \|\| v_add\), '\{revision\}', to_jsonb\(v_revision \+ 1\)\)/)
  assert.match(body, /public\.member_notification_texts_problem\(v_texts_new\) IS NOT NULL THEN\s+RAISE EXCEPTION/)
  assert.match(body, /NOT \(\(v_saved -> 'kinds'\) \?& c_kind_keys\)/)
  assert.match(body, /\(\(v_saved -> 'kinds'\) - ARRAY\(SELECT jsonb_object_keys\(v_add\)\)\) IS DISTINCT FROM \(v_texts -> 'kinds'\)/)
  assert.match(body, /\(v_saved - 'kinds' - 'revision'\) IS DISTINCT FROM \(v_texts - 'kinds' - 'revision'\)/)
  assert.match(body, /record_admin_audit\(v_actor, 'member_notification_texts_update'/)
  assert.match(body, /'before', NULL, 'after', f\.value/)
})

// ─── 끄기(계획 13-1 끄기 행·13-3 ①'·14-1 ㉓) ────────────────────────────────────────────────────────────
test('끄기: 회원권 3종류만 빼고 revision +1, 지운 글은 작업 기록에, 없으면 NOTICE 만, VERIFY 는 3종류 없음·검사 통과·다른 것 불변', () => {
  const body = block(OFF, 'bundle32_notifications_off')
  assert.match(body, /SELECT s\.value INTO v_texts FROM public\.system_settings s WHERE s\.key = 'member_notification_texts' FOR UPDATE;/)
  // 빼는 것은 c_kind_keys(정확히 3종류)뿐이다
  assert.deepEqual([...body.matchAll(/\(v_texts -> 'kinds'\) - (\w+)/g)].map((m) => m[1]), ['c_kind_keys', 'c_kind_keys'])
  assert.match(body, /jsonb_set\(jsonb_set\(v_texts, '\{kinds\}', \(v_texts -> 'kinds'\) - c_kind_keys\), '\{revision\}', to_jsonb\(v_revision \+ 1\)\)/)
  assert.match(body, /IF v_removed = '\{\}'::jsonb THEN\s+RAISE NOTICE[^;]+;\s+RETURN;/)
  assert.ok(body.indexOf('RETURN;') < body.indexOf('UPDATE public.system_settings'))
  assert.match(body, /\(v_saved -> 'kinds'\) \?\| c_kind_keys/)
  assert.match(body, /public\.member_notification_texts_problem\(v_saved\) IS NOT NULL/)
  assert.match(body, /\(v_saved -> 'kinds'\) IS DISTINCT FROM \(\(v_texts -> 'kinds'\) - c_kind_keys\)/)
  assert.match(body, /\(v_saved - 'kinds' - 'revision'\) IS DISTINCT FROM \(v_texts - 'kinds' - 'revision'\)/)
  assert.match(body, /record_admin_audit\(v_actor, 'member_notification_texts_update', 'system_settings', 'member_notification_texts'/)
  assert.match(body, /'before', f\.value, 'after', NULL/)
  // 쓰는 설정은 알림 문구 한 행뿐(회원 문구·다른 설정은 건드리지 않는다)
  assert.deepEqual([...body.matchAll(/UPDATE public\.system_settings SET value = (\w+)[^;]*WHERE key = '([a-z_]+)'/g)].map((m) => [m[1], m[2]]),
    [['v_texts_new', 'member_notification_texts']])
  assert.doesNotMatch(body, /DELETE FROM/)
  // 계획서의 파일 이름·M2 down 사전 확인과 짝
  assert.match(PLAN, /20270101_bundle32_notifications_off\.sql/)
  assert.match(PLAN, /20270101_bundle32_content_draft\.sql/)
})

test('끄기 뒤 값: 시드 값에 회원권 3종류를 넣었다 빼면 코드 규칙상 원래 값과 같고(옛 코드가 읽는 모양), 다른 종류는 남는다', () => {
  const seed = seedMemberNotificationTexts()
  const item = (kind) => ({ enabled: true, title: '제목', message: PLACEHOLDERS[kind].join(' ') })
  const on = { ...seed, kinds: { ...seed.kinds, ...Object.fromEntries(PASS_KINDS.map((kind) => [kind, item(kind)])) } }
  assert.equal(rules.memberNotificationTextsProblem(on), null)
  const offKinds = Object.fromEntries(Object.entries(on.kinds).filter(([kind]) => !PASS_KINDS.includes(kind)))
  assert.deepEqual(offKinds, seed.kinds)
  assert.equal(rules.memberNotificationTextsProblem({ ...on, kinds: offKinds }), null)
})
