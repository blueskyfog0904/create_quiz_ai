import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import '../src/components/features/passages/node-test-register.mjs'

// 28번 계획(docs/plan-bundle28-download-period.md) 16절 '즉시 시행': 약관 즉시 개정 스크립트(A)와 리허설 F 의 글자 계약.
// DB 동작(A 적용·VERIFY·두 번째 실행 멈춤·되돌리기 네 경우·시행 스크립트 사전 검사)은 로컬 Postgres 와 리허설 F 가 본다(계획 구현 기록 13).
const { ADMIN_AUDIT_ACTIONS } = await import('../src/lib/admin-audit-log.ts')
const { SIGNUP_CONSENT_TEXT_MAX_LENGTH } = await import('../src/lib/signup-consent.ts')
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')

const A_PATH = 'supabase/scripts/20261201_bundle28_terms_immediate.sql'
const A = read(A_PATH)
const ON = read('supabase/scripts/20261228_bundle28_periods_on.sql')
const OFF = read('supabase/scripts/20261228_bundle28_periods_off.sql')
const BUNDLE10 = read('supabase/scripts/20261126_bundle10_policy_text.sql')
const DATE = '2026년 12월 1일'
// 주석을 뺀 실행 글(머리말·되돌리기 주석 블록 제외)
const body = (sql) => sql.split('\n').filter((line) => !line.trimStart().startsWith('--')).join('\n')

// SQL 상수 읽기: '…'(작은따옴표 두 번은 하나로), E'…'(\n 은 줄바꿈), 정수, concat_ws(E'\n', $q$…$q$, …)
function textConst(sql, name) {
  const plain = sql.match(new RegExp(`\\n  ${name} constant text := '((?:[^']|'')*)';`))
  if (plain) return plain[1].replaceAll("''", "'")
  const escaped = sql.match(new RegExp(`\\n  ${name} constant text := E'((?:[^']|'')*)';`))
  if (escaped) return escaped[1].replaceAll("''", "'").replaceAll('\\n', '\n')
  const joined = sql.match(new RegExp(`\\n  ${name} constant text := concat_ws\\(E'\\\\n',\\n([\\s\\S]*?)\\);\\n`))
  assert.ok(joined, name)
  return [...joined[1].matchAll(/\$q\$([\s\S]*?)\$q\$/g)].map((match) => match[1]).join('\n')
}
const intConst = (sql, name) => Number(sql.match(new RegExp(`\\n  ${name} constant integer := (\\d+);`))[1])
// PostgreSQL format() 의 %s·%N$s 만(이 스크립트가 쓰는 꼴)
function sqlFormat(fmt, ...args) {
  let next = 0
  return fmt.replace(/%(?:(\d+)\$)?s/g, (_, position) => String(position ? args[Number(position) - 1] : args[next++]))
}

const C = {
  article: textConst(A, 'c_terms_article'),
  anchor: textConst(A, 'c_terms_anchor'),
  oldEffective: textConst(A, 'c_terms_old_effective'),
  effective: sqlFormat(textConst(A, 'c_terms_effective_format'), DATE),
  refundFirst: sqlFormat(textConst(A, 'c_refund_clause_format'), intConst(A, 'c_refund_days_after'))
    + sqlFormat(textConst(A, 'c_refund_rest_format'), DATE, intConst(A, 'c_refund_days_before')),
  refund3New: textConst(A, 'c_refund3_new'),
  itemLine: sqlFormat(textConst(A, 'c_item_line_format'), intConst(A, 'c_refund_days_after')),
  note: sqlFormat(textConst(A, 'c_note_format'), DATE, intConst(A, 'c_hold_days'), intConst(A, 'c_after_days'),
    intConst(A, 'c_refund_days_before'), intConst(A, 'c_refund_days_after')),
  pricingNew: textConst(A, 'c_pricing_new'),
  suspensionNew: textConst(A, 'c_suspension_new'),
  suspensionLine: textConst(A, 'c_suspension_line'),
  declineNew: textConst(A, 'c_decline_new'),
  templateNew: textConst(A, 'c_template_new'),
}
const revertBlock = (() => {
  const lines = A.split('\n')
  const start = lines.indexOf('--   BEGIN;')
  const end = lines.indexOf('--   COMMIT;', start)
  assert.ok(start > 0 && end > start, 'revert block')
  return lines.slice(start, end + 1).map((line) => line.slice(5)).join('\n')
})()
const revertNote = sqlFormat(revertBlock.match(/c_revert_note_format constant text := '((?:[^']|'')*)';/)[1].replaceAll("''", "'"), DATE,
  intConst(A, 'c_refund_days_before'))
const NEW_TEXTS = { ...C, revertNote }
delete NEW_TEXTS.anchor
delete NEW_TEXTS.oldEffective

test('스크립트 A: 한 거래·이름표 DO 블록 하나·COMMIT 은 블록 밖·시간 제한·실행 직전 채움 상수 셋', async () => {
  assert.match(A, /\nBEGIN;\nSET LOCAL lock_timeout = '3s';\nSET LOCAL statement_timeout = '30s';\n\nDO \$bundle28_terms_immediate\$\n/)
  assert.match(A, /\n\$bundle28_terms_immediate\$;\n\nCOMMIT;\n/)
  assert.equal(body(A).match(/^\s*COMMIT\s*;/gm).length, 1)
  assert.equal(body(A).match(/^DO \$/gm).length, 1)
  const generator = await import('../supabase/scripts/bundle28_rehearsal/generate.mjs')
  for (const line of [generator.SCRIPT_LINES.mode, ...Object.values(generator.TERMS_SCRIPT_LINES)]) assert.equal(A.split(line).length, 2, line)
  // A 의 줄은 준비·시행·끄기·일괄 연장 스크립트의 줄 목록과 따로 둔다(그 목록의 계약 시험을 풀지 않는다)
  for (const line of Object.values(generator.TERMS_SCRIPT_LINES)) assert.ok(!Object.values(generator.SCRIPT_LINES).includes(line), line)
  assert.match(A, /c_mode IS DISTINCT FROM 'apply' THEN\n\s+RAISE EXCEPTION '%: set c_mode to apply'/)
  assert.match(A, /IF c_effective_date IS NULL OR c_effective_date <> v_today THEN/)
  assert.match(A, /v_today date := \(now\(\) AT TIME ZONE 'Asia\/Seoul'\)::date;/)
  assert.match(A, /IF c_owner_instruction IS NULL OR btrim\(c_owner_instruction\) = '' THEN/)
  // 시행일을 적는 글은 상수로 만든다(실행한 날이 아님 — 10번과 같은 식)
  assert.match(A, /v_date := to_char\(c_effective_date, 'YYYY"년" FMMM"월" FMDD"일"'\);/)
  // 마이그레이션이 아니다 — 이력 표를 쓰지도 읽지도 않고, 게시 행은 만들지 않고 읽기만 한다
  assert.doesNotMatch(body(A), /supabase_migrations/)
  for (const line of body(A).split('\n').filter((l) => l.includes("'policy_upcoming_documents'"))) assert.match(line, /SELECT/, line)
  assert.doesNotMatch(body(A), /(INSERT INTO|UPDATE) public\.system_settings[^;]*'policy_upcoming_documents'/)
})

test('사전 검사: 운영 md5·판(10번 스크립트의 사전 점검 값과 같은 값)·게시 중 아님·28번 적용·처리 대기 탈퇴 0·환불 기간·대표 계정·자리 1번', () => {
  for (const name of ['c_terms_md5', 'c_refund_md5', 'c_item_terms_md5']) assert.equal(textConst(A, name), textConst(BUNDLE10, name), name)
  assert.equal(intConst(A, 'c_item_terms_version'), intConst(BUNDLE10, 'c_item_terms_version'))
  for (const pattern of [
    /v_upcoming IS NOT NULL AND \(v_upcoming ->> 'status'\) = 'upcoming' THEN\n\s+RAISE EXCEPTION/,
    /to_regprocedure\('public\.market_purchase_download_hold_days\(\)'\) IS NULL/,
    /RAISE EXCEPTION '%: bundle 28 migration \(20261228100000\) not applied'/,
    /FROM public\.member_withdrawal_requests r WHERE r\.status = 'pending'\) THEN\n\s+RAISE EXCEPTION/,
    /IF public\.market_purchase_refund_days\(\) IS DISTINCT FROM c_refund_days_before THEN/,
    /RAISE EXCEPTION '%: signed-in owner account not found'/,
    /md5\(v_terms\) IS DISTINCT FROM c_terms_md5 OR md5\(v_refund\) IS DISTINCT FROM c_refund_md5/,
    /v_item\.version <> c_item_terms_version OR md5\(v_item\.content\) <> c_item_terms_md5/,
    /'%: serviceTerms article 5 ③ \/ 부칙 not found exactly once/,
    /'%: refundPolicy 3-2 ① \/ ③ not found exactly once'/,
    /'%: terms consent item anchor line not found exactly once'/,
    /'%: pricing_page_content\.refund_items old phrase not found in exactly one line'/,
    /'%: member_suspension_policy texts changed since the draft'/,
    /'%: signup_consent_texts\.declineConfirm changed since the draft'/,
    /'%: support reply templates with the old phrase: % \(expected 1\)'/,
  ]) assert.match(A, pattern)
  // 사전 검사가 모두 저장보다 먼저
  const firstWrite = A.indexOf('\n  UPDATE public.system_settings', A.indexOf('DO $bundle28_terms_immediate$'))
  assert.ok(A.indexOf("'%: support reply template old phrase appears more than once'") < firstWrite)
  // 답변 템플릿은 id 를 박지 않는다
  assert.doesNotMatch(body(A), /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/)
})

test('시행 스크립트와 같은 글 조각·숫자: 새 조항과 환불 문장이 시행 스크립트의 약관 사전 검사를 지난다', () => {
  for (const name of ['c_terms_clause', 'c_refund_clause_format', 'c_old_pricing_phrase', 'c_old_suspension_phrase']) {
    assert.equal(textConst(A, name), textConst(ON, name), name)
  }
  assert.equal(intConst(A, 'c_refund_days_before'), intConst(ON, 'c_refund_days_before'))
  assert.equal(intConst(A, 'c_refund_days_after'), intConst(ON, 'c_refund_days_after'))
  // 변경 안내에 적는 보관·받은 뒤 일수 = 시행 스크립트가 넣는 값
  assert.equal(intConst(A, 'c_hold_days'), intConst(ON, 'c_download_hold_days'))
  assert.equal(intConst(A, 'c_after_days'), intConst(ON, 'c_download_after_days'))
  // ④는 '④ '로 시작하고 첫 문장에 시행 스크립트의 조각, 1~5번은 줄마다
  const lines = C.article.split('\n')
  assert.equal(lines.length, 6)
  assert.ok(lines[0].startsWith('④ ') && lines[0].includes(textConst(ON, 'c_terms_clause')))
  lines.slice(1).forEach((line, index) => assert.ok(line.startsWith(`${index + 1}. `), line))
  // 환불정책 3-2절 ①: 새 첫 문장이 시행 스크립트의 '새 문장'이고 옛 문장 전체는 남지 않는다, 시행 날짜는 한 곳
  const fmt = textConst(ON, 'c_refund_clause_format')
  assert.ok(C.refundFirst.startsWith(sqlFormat(fmt, intConst(ON, 'c_refund_days_after'))))
  assert.ok(!C.refundFirst.includes(sqlFormat(fmt, intConst(ON, 'c_refund_days_before'))))
  assert.equal(C.refundFirst.split(`이 조항 시행(${DATE}) 전에 구매한 자료는`).length, 2)
  assert.match(A, /v_refund1_old := '① ' \|\| format\(c_refund_clause_format, c_refund_days_before\);/)
  // 3-2절 ③은 기한 없는 기존 구매자에게도 맞는 글(8-3 원칙 ⑥)
  assert.equal(textConst(A, 'c_refund3_new'), '환불 뒤에는 이미 받은 자료만 받을 수 있습니다(다운로드 기간이 있는 자료는 그 기간 안에서).')
  // 시행 스크립트의 옛 표현 검사에 걸리지 않는 새 조각
  for (const text of [C.pricingNew]) assert.ok(!text.includes(textConst(ON, 'c_old_pricing_phrase')))
  for (const text of [C.suspensionNew, C.suspensionLine]) assert.ok(!text.includes(textConst(ON, 'c_old_suspension_phrase')))
})

test('새 글: 글자 수(계획 16-2·16-6 의 값), ** 규칙, 고지용 표현 없음, 숫자는 상수로 만든다', () => {
  assert.equal(C.article.length, 559)
  assert.equal(C.itemLine.length, 345)
  assert.equal(C.note.length, 478)
  assert.equal(revertNote.length, 155)
  // 문서 본문에는 ** 를 넣지 않는다(약관 화면은 글자 그대로 찍는다). 동의 항목 새 줄은 한 줄 안에 ** 강조(늘 보이는 줄)
  for (const text of [C.article, C.effective, C.refundFirst, C.refund3New]) assert.ok(!text.includes('**'), text.slice(0, 30))
  assert.match(C.itemLine, /^- \*\*[^*\n]+\*\* [^\n]+$/)
  assert.match(A, /strpos\(v_terms_new, '\*\*'\) > 0 OR strpos\(v_refund_new, '\*\*'\) > 0/)
  // '예정'·'30일 뒤'·'시행일 기준' 같은 고지용 표현이 없다(오늘부터 바뀌었다)
  for (const [name, text] of Object.entries(NEW_TEXTS)) {
    for (const phrase of ['예정', '바뀔', '바뀝니다', '줄어듭니다', '30일 뒤', '시행일 기준', '시행일부터', '시행일 전']) {
      assert.ok(!text.includes(phrase), `${name}: ${phrase}`)
    }
  }
  // 변경 안내·동의 줄: 시행 전 구매는 기한 없음·종전 환불, 더 긴 환불 기간이 표시된 구매의 예외, '한 주문의 자료를'
  assert.ok(C.note.includes(`(${DATE} 기준 보관 7일, 받은 뒤 7일)`) && C.note.includes('줄였습니다') && C.note.includes('종전(30일) 그대로'))
  assert.ok(C.note.includes('더 긴 환불 기간이 표시되었던 구매는 그 기간까지'))
  assert.ok(C.note.startsWith('이용약관 제5조에 구매 자료의 다운로드 기간 조항(④)을 더했습니다. 구매할 때 다운로드 기간이 표시된 자료는'))
  assert.ok(C.itemLine.includes('한 주문의 자료를 하나라도 받으면') && C.itemLine.includes('구매할 때 더 긴 기간이 표시되었으면 그 기간까지'))
  assert.ok(C.refundFirst.includes('이보다 긴 환불 기간이 표시되었던 구매는 그 표시된 기간까지'))
  // 숫자는 글에 박지 않고 상수로 만든다(조항·부칙·안내 틀에 일수 숫자가 없다)
  for (const name of ['c_refund_rest_format', 'c_item_line_format', 'c_note_format', 'c_terms_effective_format']) {
    assert.doesNotMatch(textConst(A, name), /[0-9]+일/, name)
  }
  assert.doesNotMatch(C.article, /[0-9]+일/)
  // 회원·직원 화면의 새 조각도 숫자를 다시 박지 않는다
  for (const text of [C.pricingNew, C.suspensionNew, C.templateNew]) assert.ok(text.includes('구매할 때 안내된 환불 기간'), text)
  assert.equal(C.declineNew, '자료 보관함에서 받을 수 있습니다(다운로드 기간이 있는 자료는 그 기간 안에서).')
})

test('10번 약관 스크립트와 부딪히지 않는다: 부칙 옛 문장 그대로·11월 23일을 다시 쓰지 않음·동의 줄 자리·옛 표현·숫자 대조 식', () => {
  // 부칙 옛 문장은 10번의 교체 쌍이 찾는 글과 같고, A 는 그 문장을 그대로 두고 다음 줄에 더한다
  assert.ok(BUNDLE10.includes(`ARRAY[$q$${C.oldEffective}$q$,`))
  assert.match(A, /E'## 부칙\\n' \|\| c_terms_old_effective, E'## 부칙\\n' \|\| c_terms_old_effective \|\| E'\\n' \|\| format\(c_terms_effective_format, v_date\)\)/)
  assert.ok(!C.effective.includes('2026년 11월 23일'))
  // 10번 동의 항목 쌍의 자리('- 학습 자료를 …')는 건드리지 않는다
  const it10 = BUNDLE10.match(/it_pairs := ARRAY\[\n\s+ARRAY\[\$q\$([^$]+)\$q\$,/)[1]
  assert.ok(it10.startsWith('- 학습 자료를'))
  assert.notEqual(textConst(A, 'c_item_anchor'), it10)
  // 10번 VERIFY 의 옛 표현 목록·숫자 대조 식에 새 글이 걸리지 않는다
  const oldPhrases = [...BUNDLE10.match(/c_old_phrases constant text\[\] := ARRAY\[([\s\S]*?)\];/)[1].matchAll(/'([^']+)'/g)].map((m) => m[1])
  assert.ok(oldPhrases.includes('2026년 11월 23일'))
  const numChecks = [...BUNDLE10.match(/c_num_checks constant text\[\]\[\] := ARRAY\[([\s\S]*?)\n  \];/)[1].matchAll(/\$r\$([\s\S]*?)\$r\$/g)].map((m) => new RegExp(m[1]))
  assert.equal(numChecks.length, 10)
  for (const [name, text] of Object.entries(NEW_TEXTS)) {
    for (const phrase of oldPhrases) assert.ok(!text.includes(phrase), `${name}: ${phrase}`)
    for (const re of numChecks) assert.doesNotMatch(text, re, `${name}: ${re}`)
  }
})

test('저장 방법·작업 기록: 관리자 화면과 같은 기록 종류·저장 함수, 기록에는 사전 고지 없음·변호사 확인 없음(확인이 있는 것처럼 적지 않는다)', () => {
  for (const action of ['site_footer_save', 'signup_consent_item_save', 'member_suspension_policy_update', 'pricing_page_content_update',
    'signup_consent_texts_update', 'support_reply_template_save']) {
    assert.ok(Object.hasOwn(ADMIN_AUDIT_ACTIONS, action), action)
    assert.ok(A.includes(`'${action}'`), action)
  }
  assert.match(A, /v_save := public\.save_signup_consent_item\(v_actor, v_item\.id, v_item\.version, v_item\.label, v_item_content,/)
  assert.match(A, /v_save := public\.save_member_suspension_policy\(v_actor, \(v_susp ->> 'revision'\)::integer, v_susp_new\);/)
  // 답변 템플릿: 관리자 화면 저장과 같게 revision +1·고친 사람·고친 시각(src/app/(admin)/admin/support/actions.ts)
  assert.match(A, /UPDATE public\.support_reply_templates SET body = v_tpl_body_new, revision = revision \+ 1, updated_by = v_actor, updated_at = now\(\)/)
  assert.equal(textConst(A, 'c_advance_notice'), '사전 고지 없음(시행일 7일 전 화면 알림·30일 전 고지 모두 하지 않음)')
  assert.equal(textConst(A, 'c_lawyer_review'), '변호사 확인 없음')
  for (const key of ['bundle', 'before', 'before_md5', 'after_md5', 'consent_item', 'texts', 'refund_days_before', 'refund_days_after', 'effective_date',
    'owner_instruction', 'advance_notice', 'lawyer_review']) assert.ok(A.includes(`'${key}', `), key)
  assert.match(A, /'bundle', c_bundle,/)
  assert.equal(textConst(A, 'c_bundle'), 'bundle28_terms_immediate')
  // 변호사 확인이 있는 것처럼 읽히는 글이 없다
  for (const line of A.split('\n').filter((l) => l.includes('변호사'))) {
    assert.match(line, /변호사 확인 없음|변호사 확인도 받지 않았다|변호사 확인 받지 않음/, line)
  }
  // 대표 지시 원문은 머리말에 말 그대로
  assert.ok(A.includes('"1. 바로 고치고 시행해줘. 변호사 확인 없음, 대표지시로 시행."'))
})

test('VERIFY: 저장 값·고친 곳 밖·사본·재동의·결제 지문·시행 스크립트 검사·글자 수 한도(TS 와 같은 값)·작업 기록', () => {
  for (const message of ['VERIFY: saved documents differ', 'VERIFY: unrelated footer content changed', 'VERIFY: policy document snapshots',
    'VERIFY: periods_on terms prechecks would fail', 'VERIFY: new clause shape', 'VERIFY: terms consent item', 'VERIFY: privacy/age14/marketing consent items changed',
    'still pass the consent gate', 'VERIFY: checkout consent fingerprints changed', 'VERIFY: pricing_page_content.refund_items', 'VERIFY: member_suspension_policy',
    'VERIFY: signup_consent_texts.declineConfirm', 'VERIFY: support reply template', 'VERIFY: audit rows']) assert.ok(A.includes(message), message)
  // 사본: 바뀐 문서 2개만 +1
  assert.match(A, /FROM public\.policy_document_snapshots\) - v_snap_before <> 2/)
  // 한도 = TS·저장 함수의 값
  const pricing = read('src/lib/pricing-page-content.ts')
  assert.equal(intConst(A, 'c_pricing_line_max'), Number(pricing.match(/const PARAGRAPH_MAX = (\d+)/)[1]))
  assert.equal(intConst(A, 'c_pricing_items_max'), Number(pricing.match(/const REFUND_ITEMS_MAX = (\d+)/)[1]))
  assert.equal(intConst(A, 'c_decline_max'), SIGNUP_CONSENT_TEXT_MAX_LENGTH)
  const suspension = read('supabase/migrations/20261214100000_member_suspension.sql')
  assert.match(suspension, new RegExp(`char_length\\(v_text\\) NOT BETWEEN 1 AND ${intConst(A, 'c_suspension_text_max')} THEN`))
  // 정지 정책은 저장 함수가 정리해 저장한 값을 기준으로 본다
  assert.match(A, /v_susp_new IS DISTINCT FROM v_susp_saved/)
})

test('되돌리기 블록: 가드 두 가지가 바꾸는 일보다 먼저, 끄기 스크립트(환불 30)가 먼저, 3판 저장의 변경 안내', () => {
  const guard1 = revertBlock.indexOf("RAISE EXCEPTION 'REVERT: download period is on or refundDays is not %")
  const guard2 = revertBlock.indexOf("RAISE EXCEPTION 'REVERT: orders or consent records made under the new clauses exist")
  const firstWrite = Math.min(...['UPDATE public.', 'save_member_suspension_policy(', 'save_signup_consent_item(', 'record_admin_audit(']
    .map((piece) => revertBlock.indexOf(piece)).filter((index) => index >= 0))
  assert.ok(guard1 > 0 && guard2 > guard1 && firstWrite > guard2)
  assert.match(revertBlock, /OR o\.download_expires_at IS NOT NULL OR o\.refund_period_days < v_before\)/)
  assert.match(revertBlock, /FROM public\.market_purchase_notice_acks k WHERE k\.download_hold_days IS NOT NULL OR k\.download_after_days IS NOT NULL\n\s+OR k\.refund_days < v_before\)/)
  assert.match(revertBlock, /v_before := \(a ->> 'refund_days_before'\)::integer;/)
  // 지금 값이 A 의 결과와 같을 때만 되돌린다
  for (const message of ['documents changed after bundle28_terms_immediate', 'pricing_page_content.refund_items changed', 'member_suspension_policy texts changed',
    'signup_consent_texts.declineConfirm changed', 'support reply template changed', 'terms consent item changed']) assert.ok(revertBlock.includes(message), message)
  assert.match(revertBlock, /format\(c_revert_note_format, a ->> 'effective_date', v_before\)/)
  assert.match(A, /supabase\/scripts\/20261228_bundle28_periods_off\.sql, c_refund_days_after = 30/)
  // 끄기 스크립트는 환불 기간을 바꿀 때 근거 상수를 받는다(되돌리기 순서의 첫 단계)
  assert.match(OFF, /c_refund_days_after constant integer := NULL;/)
  assert.ok(revertNote.startsWith(`${DATE}에 더했던 이용약관 제5조 ④`) && revertNote.endsWith('30일째 되는 날까지입니다.'))
})

test('리허설 F: 생성기가 만들고 마이그레이션 사본 없이 세 블록을 원본 그대로 싣고 ROLLBACK 으로 끝난다(다른 리허설 파일은 그대로)', async () => {
  execFileSync(process.execPath, ['supabase/scripts/bundle28_rehearsal/generate.mjs', '--check'], { cwd: new URL('..', import.meta.url) })
  const generator = await import('../supabase/scripts/bundle28_rehearsal/generate.mjs')
  assert.equal(generator.TERMS_FILE, 'f_terms_immediate.sql')
  assert.deepEqual(Object.keys(generator.FILES), ['a_apply_roles.sql', 'b_orders_downloads.sql', 'c_refunds_extend.sql', 'd_scripts_down.sql'])
  const files = generator.buildRehearsalFiles()
  assert.deepEqual(Object.keys(files).sort(), ['a_apply_roles.sql', 'b_orders_downloads.sql', 'c_refunds_extend.sql', 'd_scripts_down.sql',
    'e_reminder.sql', 'f_terms_immediate.sql', 'p_popup_limit.sql'])
  const sql = read(`supabase/scripts/bundle28_rehearsal/${generator.TERMS_FILE}`)
  assert.equal(sql, files[generator.TERMS_FILE], '생성기로 다시 만든 값과 같다')
  assert.match(sql, /\nBEGIN;\nSET LOCAL lock_timeout = '2s';\nSET LOCAL statement_timeout = '8s';\nSET LOCAL transaction_timeout = '10s';/)
  assert.ok(sql.trimEnd().endsWith('ROLLBACK;'))
  assert.doesNotMatch(sql, /^\s*COMMIT\s*;/m)
  assert.doesNotMatch(body(sql), /supabase_migrations/)
  // 마이그레이션 사본을 싣지 않는다
  assert.ok(!sql.includes("ctx_set('src_migration'") && !sql.includes('CREATE OR REPLACE FUNCTION public.market_purchase_download_hold_days'))
  // 세 블록이 원본 그대로
  assert.ok(sql.includes(generator.extractDoBlock(A, generator.TERMS_SCRIPT_TAG, 'terms')))
  assert.ok(sql.includes(generator.extractDoBlock(ON, generator.SCRIPT_TAGS.periodsOn, 'on')))
  assert.ok(sql.includes(generator.extractDoBlock(ON, generator.REMINDER_SCRIPT_TAGS.reminderOn, 'reminder on')))
  // 시행일 상수는 고정 날짜가 아니라 실행하는 한국 날짜를 내는 식으로 바꿔 넣는다
  assert.ok(sql.includes("'c_effective_date constant date := (now() AT TIME ZONE ''Asia/Seoul'')::date;'"))
  for (const tag of ['rh_f1', 'rh_leftover_terms', 'rh_setup_terms']) assert.ok(sql.includes(`DO $${tag}$`), tag)
  assert.match(sql, /WHERE u\.email LIKE '%@test\.com' AND p\.withdrawn_at IS NULL AND p\.is_admin IS NOT TRUE/)
  // 새 지문 = TS 고정 벡터(28번 계약 시험의 값)
  const vector = read('tests/bundle28-download-period-db-contract.test.mjs').match(/assert\.equal\(fingerprintOf\(value\), '([0-9a-f]{64})'\)/)[1]
  assert.equal(generator.LAUNCH_FINGERPRINT, vector)
  assert.ok(sql.includes(`'${vector}'`))
  // 판정: A 없이 멈춤·A·두 번째 A 멈춤·시행 두 블록·세 숫자·새 주문 7·7·7·옛 주문 그대로·재동의 수·알림·변경 안내의 일수
  for (const piece of ["'ERR B28_PERIODS_ON: service terms do not contain the download period clause yet'", "'ERR B28_TERMS_NOW: c_effective_date'",
    "'ERR B28_TERMS_NOW: c_owner_instruction is empty'", "'ERR B28_TERMS_NOW: policy documents changed'", "'NOTICE_CHANGED'",
    "v_o.refund_period_days = 7 AND v_o.download_hold_days = 7 AND v_o.download_after_days = 7", 'public.consent_eligible_member_count()',
    "public.market_download_reminder_days_before() = 1", "(v_p2 -> 'download_hold_days') = (v_p1 -> 'downloadHoldDays')"]) assert.ok(sql.includes(piece), piece)
})
