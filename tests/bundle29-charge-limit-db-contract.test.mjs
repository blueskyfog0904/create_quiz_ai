import assert from 'node:assert/strict'
import test from 'node:test'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import '../src/components/features/passages/node-test-register.mjs'

// 29번 계획(docs/plan-bundle29-charge-limit.md) 2절 1·3, 4절 1~5: 마이그레이션·down·문구 스크립트·리허설 생성기의 글자 계약.
// DB 동작은 리허설(supabase/scripts/bundle29_rehearsal)이 본다. 코드 쪽 한도는 tests/bundle29-charge-limit.test.mjs.
const consent = await import('../src/lib/checkout-consent.ts')
const { ADMIN_AUDIT_ACTIONS } = await import('../src/lib/admin-audit-log.ts')
const rehearsal = await import('../supabase/scripts/bundle29_rehearsal/generate.mjs')
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const md5 = (text) => createHash('md5').update(text, 'utf8').digest('hex')
const sha256 = (text) => createHash('sha256').update(text, 'utf8').digest('hex')

const migration = read('supabase/migrations/20261229100000_charge_limit_300000.sql')
const down = read('supabase/rollback/20261229100000_charge_limit_300000_down.sql')
const texts = read('supabase/scripts/20261229_bundle29_charge_limit_texts.sql')
const policyBefore = JSON.parse(read('tests/fixtures/bundle29-point-charge-policy-before.json'))

const PREPARE = 'public.prepare_payment_order(uuid,uuid,text,uuid,text,text,integer,integer,text,text,text,text,text,timestamp with time zone,integer,integer,text,text)'
const MANUAL = 'public.complete_manual_point_charge_refund(uuid,uuid,text,text,integer,integer)'
// 29번 전 운영 값(2026-12-01 pg_get_functiondef)과 숫자만 바꾼 새 값(계획 2절 1 — 로컬 Postgres 17.11)
const OLD_MD5 = { [PREPARE]: '93e0bd5e41969f66f296f4353f3feeb9', [MANUAL]: '97967251a6478441c18e748ba322a00c' }
const NEW_MD5 = { [PREPARE]: 'da88120a29d627b4777bf038beb97eb9', [MANUAL]: 'cb3000ac1d369700ba46b23dd97e56a3' }
const CONSTRAINTS = [
  ['public.refund_requests', 'refund_requests_refund_amount_check', 'CHECK (((refund_amount IS NULL) OR ((refund_amount >= 1) AND (refund_amount <= %))))'],
  ['public.payment_orders', 'payment_orders_expected_amount_check', 'CHECK (((expected_amount >= 1) AND (expected_amount <= %)))'],
  ['public.payment_provider_transactions', 'payment_provider_transactions_paid_amount_check', 'CHECK (((paid_amount IS NULL) OR ((paid_amount >= 1) AND (paid_amount <= %))))'],
  ['public.payment_provider_transactions', 'payment_provider_transactions_partial_cancel_amount_check',
    'CHECK (((partial_cancel_amount IS NULL) OR ((partial_cancel_amount >= 1) AND (partial_cancel_amount <= %))))'],
  ['public.payment_history', 'payment_history_amount_charge_limit', 'CHECK (((amount >= 0) AND (amount <= %)))'],
  ['public.pricing_plans', 'pricing_plans_price_charge_limit', 'CHECK (((price >= 1) AND (price <= %))) NOT VALID'],
]
const LOCKS = ['refund_requests', 'payment_orders', 'payment_provider_transactions', 'payment_history', 'pricing_plans']
  .map((table) => `LOCK TABLE public.${table} IN ACCESS EXCLUSIVE MODE;`).join('\n')

// 파일 안의 CREATE OR REPLACE FUNCTION 블록(끝의 ';' 까지). pg_get_functiondef 의 출력 = 블록에서 ';' 를 뗀 글 + 줄바꿈.
const functionBlocks = (sql) => [...sql.matchAll(/^CREATE OR REPLACE FUNCTION [\s\S]*?\n\$function\$;\n/gm)].map((m) => m[0])
const defOf = (block) => `${block.slice(0, -2)}\n`

test('마이그레이션: 함수 2개는 운영 정의에서 상한 한 곳만 300000, 지문은 계획의 새 값', () => {
  const blocks = functionBlocks(migration)
  assert.equal(blocks.length, 2)
  const [prepare, manual] = blocks
  assert.ok(prepare.startsWith('CREATE OR REPLACE FUNCTION public.prepare_payment_order('))
  assert.ok(manual.startsWith('CREATE OR REPLACE FUNCTION public.complete_manual_point_charge_refund('))
  assert.equal(md5(defOf(prepare)), NEW_MD5[PREPARE])
  assert.equal(md5(defOf(manual)), NEW_MD5[MANUAL])
  for (const block of blocks) {
    assert.equal(block.split('NOT BETWEEN 1 AND 300000').length, 2)
    assert.doesNotMatch(block, /100000/)
    assert.doesNotMatch(block, /\[29번\]/)
    assert.match(block, /\n SECURITY DEFINER\n SET search_path TO 'public', 'pg_temp'\n/)
  }
  // down 의 블록 = 29번 전 운영 정의(지문 그대로), 둘의 차이는 숫자 한 곳뿐
  const downBlocks = functionBlocks(down)
  assert.equal(downBlocks.length, 2)
  assert.equal(md5(defOf(downBlocks[0])), OLD_MD5[PREPARE])
  assert.equal(md5(defOf(downBlocks[1])), OLD_MD5[MANUAL])
  assert.equal(downBlocks[0].replace('NOT BETWEEN 1 AND 100000', 'NOT BETWEEN 1 AND 300000'), prepare)
  assert.equal(downBlocks[1].replace('NOT BETWEEN 1 AND 100000', 'NOT BETWEEN 1 AND 300000'), manual)
  // 권한·소유자는 CREATE OR REPLACE 로 남는다(GRANT·REVOKE·OWNER 를 다시 쓰지 않는다)
  assert.doesNotMatch(migration + down, /^\s*(GRANT|REVOKE|ALTER FUNCTION)/m)
})

test('마이그레이션: 사전 검사는 옛 값 또는 새 값, VERIFY 는 새 값·속성·권한·다른 제약 그대로', () => {
  for (const sig of [PREPARE, MANUAL]) {
    assert.ok(migration.includes(`ARRAY['${sig}', '${OLD_MD5[sig]}', '${NEW_MD5[sig]}']`), `precheck ${sig}`)
    assert.ok(migration.includes(`ARRAY['${sig}', '${NEW_MD5[sig]}']`), `verify ${sig}`)
    assert.ok(down.includes(`ARRAY['${sig}', '${NEW_MD5[sig]}', '${OLD_MD5[sig]}']`), `down precheck ${sig}`)
    assert.ok(down.includes(`ARRAY['${sig}', '${OLD_MD5[sig]}']`), `down verify ${sig}`)
  }
  assert.match(migration, /IF v_md5 IS DISTINCT FROM v_fn\[i\]\[2\] AND v_md5 IS DISTINCT FROM v_fn\[i\]\[3\] THEN/)
  assert.match(migration, /RAISE EXCEPTION 'VERIFY: % owner\/security\/config\/grants changed \(%\)'/)
  assert.match(migration, /has_function_privilege\('service_role', p\.oid, 'EXECUTE'\)/)
  assert.match(migration, /RAISE EXCEPTION 'VERIFY: other constraints on the five tables changed'/)
  assert.match(migration, /RAISE EXCEPTION 'VERIFY: a 100000 ceiling is still there'/)
  assert.match(migration, /has overloads/)
})

test('제약 6개: 같은 이름으로 상한만 바꾸고(요금제는 NOT VALID 그대로), 정의 글은 운영 꼴과 같다', () => {
  for (const [table, name, shape] of CONSTRAINTS) {
    const oldDef = shape.replace('%', '100000')
    const newDef = shape.replace('%', '300000')
    assert.ok(migration.includes(`ARRAY['${table}', '${name}',\n          '${oldDef}',\n          '${newDef}']`), `migration precheck ${name}`)
    assert.ok(migration.includes(`ARRAY['${table}', '${name}',\n          '${newDef}', '${name === 'pricing_plans_price_charge_limit' ? 'false' : 'true'}']`), `migration verify ${name}`)
    assert.ok(down.includes(`ARRAY['${table}', '${name}',\n          '${newDef}',\n          '${oldDef}']`), `down precheck ${name}`)
    assert.ok(down.includes(`ARRAY['${table}', '${name}',\n          '${oldDef}', '${name === 'pricing_plans_price_charge_limit' ? 'false' : 'true'}']`), `down verify ${name}`)
    assert.equal(migration.split(`DROP CONSTRAINT ${name},`).length, 2)
    assert.equal(down.split(`DROP CONSTRAINT ${name},`).length, 2)
  }
  const added = (sql) => [...sql.matchAll(/ADD CONSTRAINT (\S+) CHECK \((.*)\)( NOT VALID)?[;,]$/gm)].map((m) => [m[1], m[2], Boolean(m[3])])
  assert.deepEqual(added(migration), [
    ['refund_requests_refund_amount_check', 'refund_amount IS NULL OR refund_amount BETWEEN 1 AND 300000', false],
    ['payment_orders_expected_amount_check', 'expected_amount BETWEEN 1 AND 300000', false],
    ['payment_provider_transactions_paid_amount_check', 'paid_amount IS NULL OR paid_amount BETWEEN 1 AND 300000', false],
    ['payment_provider_transactions_partial_cancel_amount_check', 'partial_cancel_amount IS NULL OR partial_cancel_amount BETWEEN 1 AND 300000', false],
    ['payment_history_amount_charge_limit', 'amount BETWEEN 0 AND 300000', false],
    ['pricing_plans_price_charge_limit', 'price BETWEEN 1 AND 300000', true],
  ])
  assert.deepEqual(added(down), added(migration).map(([name, def, notValid]) => [name, def.replace('300000', '100000'), notValid]))
})

test('잠금: 맨 앞에서 앱이 행을 잡는 순서(환불 요청 → 주문 → 결제사 거래 → 결제내역 → 요금제), 시간 제한', () => {
  for (const sql of [migration, down]) {
    assert.ok(sql.includes(`SET LOCAL lock_timeout = '3s';\nSET LOCAL statement_timeout = '60s';\n`))
    assert.ok(sql.includes(LOCKS), 'lock order')
    assert.ok(sql.indexOf(LOCKS) < sql.indexOf('DO $'), 'locks before any block')
    assert.doesNotMatch(sql, /^\s*(INSERT|UPDATE|DELETE)[^\n]*schema_migrations/m)
    assert.doesNotMatch(sql, /^\s*(BEGIN|COMMIT)\s*;/m)
  }
})

test('down: 100,000 넘는 값이 6칸 가운데 하나라도 있으면 멈춘다(요금제는 price 를 직접), 머리말에 되돌리는 순서', () => {
  for (const [table, column] of [['payment_orders', 'expected_amount'], ['payment_provider_transactions', 'paid_amount'],
    ['payment_provider_transactions', 'partial_cancel_amount'], ['refund_requests', 'refund_amount'], ['payment_history', 'amount'], ['pricing_plans', 'price']]) {
    assert.ok(down.includes(`FROM public.${table} WHERE ${column} > 100000)`), `${table}.${column}`)
    assert.ok(down.includes(`'${table}.${column} ' ||`), `${table}.${column} message`)
  }
  assert.match(down, /RAISE EXCEPTION 'DOWN PRECHECK: amounts over 100000 exist \(%\) — cannot go back to the 100000 ceiling', v_over;/)
  assert.ok(down.indexOf('DOWN PRECHECK: amounts over 100000 exist') < down.indexOf('ALTER TABLE'), 'checks before changes')
  assert.match(down, /① 문구 되돌리기[\s\S]*② 코드 되돌리기\(MAX_POINT_CHARGE_AMOUNT 100_000[\s\S]*③ 이 파일/)
  assert.match(migration, /문구 되돌리기 → 코드 되돌리기\(상수 100_000 배포 확인\) → down/)
})

test('옛 되돌리기 파일과의 관계(계획 4절 5): 고치지 않고 머리말에 순서를 적는다', () => {
  const downB = read('supabase/rollback/20261126100000_member_withdrawal_down_b.sql')
  assert.ok(downB.includes(`'${OLD_MD5[PREPARE]}'`), '10번 down_b 는 29번 전 지문일 때만 돈다(29번 뒤에는 DOWN_B_BLOCKED)')
  assert.match(downB, /DOWN_B_BLOCKED: % is not the bundle 10 definition/)
  const downA = read('supabase/rollback/20261125100000_point_charge_policy_down_a.sql')
  assert.match(downA, /CREATE OR REPLACE FUNCTION public\.complete_manual_point_charge_refund\([\s\S]*?NOT BETWEEN 1 AND 100000/)
  assert.doesNotMatch(downA, new RegExp(OLD_MD5[MANUAL]))
  assert.match(migration, /20261126100000_member_withdrawal_down_b\.sql[\s\S]*DOWN_B_BLOCKED[\s\S]*이 묶음의 down 이 먼저다/)
  assert.match(migration, /20261125100000_point_charge_policy_down_a\.sql[\s\S]*함수 지문 사전 검사 없이/)
  assert.match(down, /10번 down_b[\s\S]*이 파일이 먼저다/)
  // 28번 약관 즉시 개정 되돌리기 블록은 문서 md5 가 28번 결과일 때만 돈다 — 29번 문구 뒤에는 'merge by hand' 로 멈춘다
  assert.match(read('supabase/scripts/20261201_bundle28_terms_immediate.sql'), /REVERT: documents changed after bundle28_terms_immediate — merge by hand/)
  // 10번 약관 스크립트의 문서 md5 상수는 10번 게시 때 맞춘다(문구 스크립트 머리말)
  assert.match(texts, /10번 스크립트의 문서 md5 상수는 이 파일의 결과 본문으로 다시 맞춰야 한다/)
})

// ── 문구 스크립트 ──────────────────────────────────────────────────────────────────────────────────────────
const block = rehearsal.extractDoBlock(texts, rehearsal.TEXTS_TAG, 'texts')
const constantOf = (name) => {
  const match = block.match(new RegExp(`\\n  ${name} constant text := '((?:[^']|'')*)';`))
  assert.ok(match, name)
  return match[1].replaceAll("''", "'")
}
const numberOf = (name) => {
  const match = block.match(new RegExp(`\\n  ${name} constant integer := (\\d+);`))
  assert.ok(match, name)
  return Number(match[1])
}
const fmt = (format, amount) => format.replace('%s', amount)

test('문구 스크립트: 한 거래·이름표 DO 블록 하나·COMMIT 은 밖, 실행 직전 채움 상수 셋은 비어 있다', () => {
  assert.match(texts, /\nBEGIN;\nSET LOCAL lock_timeout = '3s';\nSET LOCAL statement_timeout = '30s';\n\nDO \$bundle29_charge_limit_texts\$\n/)
  assert.match(texts, /\n\$bundle29_charge_limit_texts\$;\n\nCOMMIT;\n/)
  for (const line of Object.values(rehearsal.SCRIPT_LINES)) assert.equal(block.split(line).length, 2, line)
  assert.match(block, /IF c_mode IS DISTINCT FROM 'apply' THEN/)
  assert.match(block, /IF c_deployed_commit IS NULL OR c_deployed_commit !~ '\^\[0-9a-f\]\{7,40\}\$' THEN/)
  assert.match(block, /IF c_owner_instruction IS NULL OR btrim\(c_owner_instruction\) = '' THEN/)
  // 머리말: 대표 지시 원문, 실행 때 지킬 것(배포 확인 즉시·10번 게시 전·관리자 약관 창 저장 금지와 새로고침)
  assert.ok(texts.includes('"일단 30만원까지 결제 가능하게 변경해줘."'))
  assert.match(texts, /배포를 확인하는 즉시/)
  assert.match(texts, /10번 약관 개정\(supabase\/scripts\/20261126_bundle10_policy_text\.sql\)을 게시하기 전에 돌린다/)
  assert.match(texts, /관리자 화면에서 사이트 기본 정보\(약관 문서\)를 저장하지 않는다[\s\S]*열어 둔 창은 이 파일을 실행한 뒤 새로고침한다/)
  assert.match(texts, /가입 동의 항목\(terms\)의 판은 올리지 않는다/)
})

test('문구 스크립트: 사전 검사(게시 중 개정·29번 적용·조각 정확히 1번·문서 전체 개수 2/1/1)와 새 지문 값', () => {
  assert.equal(constantOf('c_amount_before'), '100,000')
  assert.equal(constantOf('c_amount_after'), '300,000')
  assert.equal(numberOf('c_count_terms'), 2)
  assert.equal(numberOf('c_count_refund'), 1)
  assert.equal(numberOf('c_count_point'), 1)
  assert.equal(constantOf('c_prepare_md5'), NEW_MD5[PREPARE])
  assert.equal(constantOf('c_manual_refund_md5'), NEW_MD5[MANUAL])
  assert.match(block, /\(v_upcoming ->> 'status'\) = 'upcoming' THEN/)
  assert.match(block, /RAISE EXCEPTION '%: bundle 29 migration \(20261229100000\) not applied', c_tag;/)
  assert.match(block, /pg_get_constraintdef\(c\.oid\) ~ '<= 300000\\\)'/)
  assert.ok(block.indexOf("'%: a policy revision is in its notice period") < block.indexOf('UPDATE public.system_settings'), 'prechecks before writes')
  // 두 문장의 띄어쓰기가 다르다
  assert.equal(constantOf('c_terms_a_format'), '1회 충전 금액은 %s원 이하입니다.')
  assert.equal(constantOf('c_terms_b_format'), '1회 충전금액은 %s원 이하이며')
  assert.equal(constantOf('c_refund_format'), '1회 충전금액은 %s원 이하로 제한됩니다.')
  assert.equal(constantOf('c_product_format'), '1회 최대 %s원까지 충전할 수 있습니다')
  // 충전 정책: 관리자 저장처럼 version +1 과 낙관적 잠금, 작업 기록은 관리자 저장의 action·details 키
  assert.match(block, /WHERE key = 'point_charge_policy' AND value ->> 'version' = v_version::text AND value ->> 'refundDays' = v_point ->> 'refundDays';/)
  assert.match(block, /jsonb_build_object\('version', v_version \+ 1\)/)
  for (const key of ['changed_keys', 'changed_texts', 'consent_format', 'version_before', 'version_after', 'refund_days', 'notice_sha256_before', 'notice_sha256_after']) {
    assert.ok(block.includes(`'${key}'`), key)
  }
  for (const action of ['site_footer_save', 'point_charge_policy_update']) {
    assert.ok(Object.hasOwn(ADMIN_AUDIT_ACTIONS, action), action)
    assert.ok(block.includes(`public.record_admin_audit(v_actor, '${action}'`), action)
  }
  // VERIFY: 사본 +2, 고친 곳 밖 그대로, 지문(충전 새 값·자료 그대로), 동의 항목 그대로, 작업 기록 종류마다 1건
  for (const message of ['VERIFY: saved documents differ', 'VERIFY: text outside the amount sentences changed', 'VERIFY: old amount left in documents',
    'VERIFY: policy document snapshots', 'VERIFY: point_charge_policy', 'VERIFY: checkout consent fingerprints', 'VERIFY: signup consent items changed', 'VERIFY: audit rows']) {
    assert.ok(block.includes(`RAISE EXCEPTION '${message}`), message)
  }
  assert.match(block, /\(SELECT count\(\*\) FROM public\.policy_document_snapshots\) - v_snap_before <> 2/)
  assert.doesNotMatch(block, /save_signup_consent_item|signup_consent_items SET/)
})

test('문구 스크립트: 되돌리기 블록은 지금 값이 결과와 같을 때만, 100,000원 넘는 요금제가 있으면 멈춘다', () => {
  const revert = rehearsal.extractRevertBlock(texts)
  assert.match(revert, /^DO \$revert29\$\n/)
  assert.match(revert, /IF EXISTS \(SELECT 1 FROM public\.pricing_plans WHERE price > 100000\) THEN\n\s+RAISE EXCEPTION 'REVERT: plans over 100000 exist/)
  assert.match(revert, /md5\(f #>> '\{policyDocuments,serviceTerms,content\}'\) <> a #>> '\{after_md5,serviceTerms\}'/)
  assert.match(revert, /\(p #>> '\{checkoutItems,product\}'\) IS DISTINCT FROM \(b ->> 'product_after'\)/)
  assert.match(revert, /jsonb_build_object\('version', \(value ->> 'version'\)::integer \+ 1\)/)
  // 되돌리기에 쓰는 값은 스크립트의 작업 기록에 실린다
  for (const key of ["'before'", "'before_md5'", "'after_md5'", "'product_before'", "'product_after'"]) assert.ok(block.includes(key), key)
})

test('고정 벡터: 운영 충전 정책(2026-12-01)의 TS 지문 = 리허설의 전 값, 스크립트가 만드는 값의 TS 지문 = 리허설의 뒤 값', () => {
  // 자료 파일은 운영 값의 value::text 그대로다(md5(value::text) = 0ae600a2…)
  const raw = read('tests/fixtures/bundle29-point-charge-policy-before.json').trimEnd()
  assert.equal(md5(raw), '0ae600a299c93d1fb37a55617b1b2a1d')
  assert.equal(policyBefore.version, 3)
  assert.equal(policyBefore.consentFormat, 2)
  assert.equal(raw.split(constantOf('c_amount_before')).length - 1, numberOf('c_count_point'))
  const fingerprintOf = (value) => {
    const draft = consent.buildCheckoutConsentDraft('point_charge', value, value.refundDays)
    return draft ? sha256(consent.buildCheckoutConsentText(draft)) : null
  }
  // 전 값 = 운영의 2026-12-01 충전 동의 기록 notice_sha256 = 로컬 Postgres 의 build_checkout_consent_v2
  assert.equal(fingerprintOf(policyBefore), rehearsal.POINT_FP_BEFORE)
  const product = policyBefore.checkoutItems.product
  const before = fmt(constantOf('c_product_format'), constantOf('c_amount_before'))
  assert.equal(product.split(before).length, 2)
  const after = {
    ...policyBefore,
    checkoutItems: { ...policyBefore.checkoutItems, product: product.replace(before, fmt(constantOf('c_product_format'), constantOf('c_amount_after'))) },
    version: policyBefore.version + 1,
  }
  assert.equal(fingerprintOf(after), rehearsal.POINT_FP_AFTER)
  // product 글은 2판 동의 항목의 재료다(지문이 바뀐다 — 그래서 changed_texts 에서 빠진다)
  assert.ok(policyBefore.consentItems.some((item) => (item.textKeys ?? []).includes('checkoutItems.product')))
})

test('리허설 생성기: 파일이 원본과 같고(--check), 모두 ROLLBACK 으로 끝나며 지문·함수 값이 마이그레이션과 같다', () => {
  execFileSync(process.execPath, ['supabase/scripts/bundle29_rehearsal/generate.mjs', '--check'], { cwd: new URL('..', import.meta.url) })
  const files = rehearsal.buildRehearsalFiles()
  assert.deepEqual(Object.keys(files), Object.keys(rehearsal.FILES))
  for (const [name, content] of Object.entries(files)) {
    assert.equal(content, read(`supabase/scripts/bundle29_rehearsal/${name}`), name)
    assert.doesNotMatch(content, /^\s*COMMIT\s*;/m, name)
    assert.ok(content.trimEnd().endsWith('ROLLBACK;'), name)
    assert.ok(content.includes("SET LOCAL transaction_timeout = '10s';"), name)
    assert.ok(content.includes("WHERE u.email LIKE '%@test.com'"), name)
    assert.doesNotMatch(content, /^\s*(INSERT|UPDATE|DELETE)[^\n]*schema_migrations/m, name)
  }
  for (const [sig, oldMd5, newMd5] of rehearsal.FUNCTIONS) {
    assert.equal(OLD_MD5[sig], oldMd5)
    assert.equal(NEW_MD5[sig], newMd5)
  }
  // 사본이 원본과 다른 곳은 시간 제한 두 줄뿐
  assert.equal(rehearsal.migrationCopy(), migration.replace(rehearsal.TIMEOUT_LINES[0], rehearsal.TIMEOUT_LINES[1]))
  assert.equal(rehearsal.downCopy(), down.replace(rehearsal.TIMEOUT_LINES[0], rehearsal.TIMEOUT_LINES[1]))
  // A: 경계와 down 멈춤(6칸), 서비스 키 역할 / B: 멈춤 조건·실행·되돌리기·NOTICE_CHANGED
  const a = files['a_limit.sql']
  for (const column of rehearsal.DOWN_COLUMNS) assert.ok(a.includes(`'ERR DOWN PRECHECK: amounts over 100000 exist (${column} 1)'`), column)
  for (const expected of ["'ERR PAYMENT_ORDER_INPUT_INVALID'", "'ERR MANUAL_REFUND_INPUT_INVALID'", 'SET LOCAL ROLE service_role;',
    'violates check constraint "payment_orders_expected_amount_check"', 'violates check constraint "refund_requests_refund_amount_check"',
    'violates check constraint "payment_provider_transactions_partial_cancel_amount_check"', 'violates check constraint "pricing_plans_price_charge_limit"',
    'violates check constraint "payment_history_amount_charge_limit"', 'violates check constraint "payment_provider_transactions_paid_amount_check"']) {
    assert.ok(a.includes(expected), expected)
  }
  const b = files['b_texts.sql']
  for (const expected of ["'ERR B29_TEXTS: serviceTerms sentences not found exactly once'", "'ERR B29_TEXTS: a policy revision is in its notice period'",
    "'ERR B29_TEXTS: bundle 29 migration (20261229100000) not applied'", '"code": "NOTICE_CHANGED"', "'ERR REVERT: plans over 100000 exist'",
    `= ${"'" + rehearsal.POINT_FP_AFTER + "'"}`]) {
    assert.ok(b.includes(expected), expected)
  }
})
