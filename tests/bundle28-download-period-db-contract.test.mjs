import assert from 'node:assert/strict'
import test from 'node:test'
import { createHash } from 'node:crypto'
import { readdirSync, readFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import '../src/components/features/passages/node-test-register.mjs'

// 28번 계획(docs/plan-bundle28-download-period.md) 12-1·12-3: 마이그레이션·down·준비·시행·끄기·일괄 연장 스크립트·리허설 생성기의 글자 계약.
// DB 동작은 리허설(supabase/scripts/bundle28_rehearsal)이 본다. TS 쪽 동의 규칙은 tests/bundle28-download-period-consent.test.mjs.
const consent = await import('../src/lib/checkout-consent.ts')
const policy = await import('../src/lib/market-purchase-policy.ts')
const { ADMIN_AUDIT_ACTIONS } = await import('../src/lib/admin-audit-log.ts')
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const md5 = (text) => createHash('md5').update(text, 'utf8').digest('hex')
const sha256 = (text) => createHash('sha256').update(text, 'utf8').digest('hex')

const VERSION = '20261228100000'
const migration = read(`supabase/migrations/${VERSION}_market_download_period.sql`)
const down = read(`supabase/rollback/${VERSION}_market_download_period_down.sql`)
const popupMigration = read('supabase/migrations/20261224100000_site_notice_popup_body_limit.sql')
const popupDown = read('supabase/rollback/20261224100000_site_notice_popup_body_limit_down.sql')
const scripts = {
  prepare: read('supabase/scripts/20261228_bundle28_prepare.sql'),
  on: read('supabase/scripts/20261228_bundle28_periods_on.sql'),
  off: read('supabase/scripts/20261228_bundle28_periods_off.sql'),
  bulk: read('supabase/scripts/20261228_bundle28_bulk_extend.sql'),
}
const policyBefore = JSON.parse(read('tests/fixtures/bundle28-market-policy-before.json'))

// 28번 전 운영 값(2026-11-30 pg_get_functiondef — 계획 12-1 의 5)
const BASE_MD5 = {
  'public.build_checkout_consent_v2(text,jsonb,integer)': '3fd97051955741db213297804131c1e3',
  'public.record_purchase_notice_ack(uuid,uuid,text,text)': '9d2cb23a7aa16e45970525248bcc4435',
  'public.market_partial_refund_calc(uuid,timestamp with time zone)': 'fcead81dd4a7ca09a1da004b69bbd545',
  'public.admin_exception_market_refund(uuid,uuid,text,text,uuid[],integer,integer,text,uuid,uuid,timestamp with time zone,integer)': 'af93b0e327efbf8ccaaef88994a84785',
  'public.member_refund_deadlines(uuid)': 'ffa91d2e37f149d09e943000d238622b',
  'public.replace_admin_permission_grants(uuid,uuid,jsonb)': '2aec7f5608ff1245649fce57f2087a17',
}
const SAME_MD5 = ['0cda5ff7689d998cc6cf2fd213b0004d', '56f84c9673e7663b5f14c10d2bf890d9', '5039e98d8060a72f40b93e5f4db00417', 'b31aa97574df6a44a3be23e83bd10ecd',
  'c84efdd69d9bdb2e8562945e47cf885d', '5d4030e7bedbace6189cefed80c3d27b', 'c072455156280b1aa9631a9c78161a7a']
const TRIGGER_FUNCTIONS = ['market_purchase_orders_fill_periods', 'market_download_events_mark_first_download', 'guard_market_purchase_orders_periods',
  'market_refund_requests_extend_download']
const NEW_FUNCTIONS = ['market_purchase_download_hold_days', 'market_purchase_download_after_days', ...TRIGGER_FUNCTIONS, 'admin_extend_market_download']

// 파일에 적힌 함수 정의로 pg_get_functiondef 글을 다시 만들어 지문을 잰다(머리말은 pg_get_functiondef 꼴로 적어 둔다).
// 이 방식이 운영 지문과 같은 값을 내는지는 down 의 28번 전 정의로 본다(아래 시험 — 운영 값과 같아야 한다).
function functionsOf(sql) {
  const out = {}
  const re = /^(CREATE OR REPLACE FUNCTION public\.([a-z_0-9]+)\(([^\n]*)\)\n(?: [^\n]*\n)+)AS (\$[a-z_0-9]+\$)/gm
  for (const match of sql.matchAll(re)) {
    const [whole, head, name, , tag] = match
    const start = match.index + whole.length
    const body = sql.slice(start, sql.indexOf(tag, start))
    out[name] = { head, body, md5: md5(`${head}AS $function$${body}$function$\n`) }
  }
  return out
}
const migrationFunctions = functionsOf(migration)
const downFunctions = functionsOf(down)
const nameOf = (sig) => sig.slice('public.'.length, sig.indexOf('('))
const pinned = (sql, blockName) => {
  const start = sql.indexOf(`  ${blockName} `)
  assert.ok(start > 0, blockName)
  return [...sql.slice(start, sql.indexOf('  ];', start)).matchAll(/ARRAY\['([^']+)', '([0-9a-f]{32})'(?:, '([0-9a-f]{32})')?\]/g)].map((m) => m.slice(1))
}

test('파일 이름은 운영 최신 판(20261223100000) 뒤, 거래 문장 없음, 잠금 설정·순서·NOTIFY', () => {
  const versions = readdirSync(new URL('../supabase/migrations/', import.meta.url)).map((name) => name.split('_')[0]).filter((v) => /^\d{14}$/.test(v)).sort()
  // 팝업 한도(먼저 가는 작은 변경) → 28번 본 마이그레이션 순서
  assert.deepEqual(versions.filter((v) => v > '20261223100000').slice(0, 2), ['20261224100000', VERSION])
  for (const [name, sql] of [['migration', migration], ['down', down], ['popup', popupMigration], ['popup down', popupDown]]) {
    assert.doesNotMatch(sql, /^\s*(BEGIN|COMMIT|ROLLBACK)\s*;/m, name)
    assert.match(sql, /^SET LOCAL lock_timeout = '3s';\nSET LOCAL statement_timeout = '(60|30)s';$/m, name)
    assert.ok(sql.trimEnd().endsWith("NOTIFY pgrst, 'reload schema';"), name)
  }
  // 잠그는 순서: 자식 표(환불 요청 → 다운로드 기록 → 동의 기록) 다음에 주문, 사전 점검보다 먼저
  const locks = [...migration.matchAll(/^LOCK TABLE public\.([a-z_]+) IN ([A-Z ]+) MODE;$/gm)].map((m) => `${m[1]} ${m[2]}`)
  assert.deepEqual(locks, ['market_refund_requests SHARE ROW EXCLUSIVE', 'market_download_events SHARE ROW EXCLUSIVE',
    'market_purchase_notice_acks ACCESS EXCLUSIVE', 'market_purchase_orders ACCESS EXCLUSIVE'])
  assert.ok(migration.indexOf('LOCK TABLE') < migration.indexOf('DO $precheck_market_download_period$'))
  assert.match(migration, /-- \[28번\] 시작/)
  assert.match(migration, /-- \[28번\] 끝/)
  // down 은 열을 지우지 않고 이력 행도 지우지 않는다
  assert.doesNotMatch(down, /DROP COLUMN|ALTER TABLE|DELETE FROM supabase_migrations/)
  assert.match(down, /이 파일은 이력 행을 지우지 않는다/)
})

test('함수 지문: 파일의 정의로 다시 잰 값 = 사전 점검·VERIFY·down·스크립트에 적힌 값, 바탕 값은 계획서의 운영 값', () => {
  const precheck = pinned(migration, 'v_changed')
  assert.deepEqual(Object.fromEntries(precheck.map(([sig, base]) => [sig, base])), BASE_MD5)
  for (const [sig, , next] of precheck) {
    assert.equal(migrationFunctions[nameOf(sig)].md5, next, `precheck new ${sig}`)
  }
  const verify = pinned(migration.slice(migration.indexOf('DO $verify_market_download_period$')), 'v_md5')
  assert.equal(verify.length, 13)
  for (const [sig, value] of verify) {
    assert.equal(migrationFunctions[nameOf(sig)].md5, value, `verify ${sig}`)
  }
  assert.deepEqual(verify.map(([sig]) => nameOf(sig)).sort(), [...Object.keys(BASE_MD5).map(nameOf), ...NEW_FUNCTIONS].sort())
  // 그대로여야 할 함수: 계획 12-1 의 7 목록(결제·보유 판정·환불 승인·권리 다시 만들기·마감 식·환불 기간 설정·패키지 판정)이 사전 점검과 VERIFY 양쪽에
  for (const block of [migration.slice(0, migration.indexOf('-- [28번] 시작')), migration.slice(migration.indexOf('DO $verify_market_download_period$'))]) {
    for (const value of SAME_MD5) assert.ok(block.includes(`'${value}'`), value)
  }
  assert.deepEqual(pinned(migration, 'v_same'), pinned(migration.slice(migration.indexOf('DO $verify_market_download_period$')), 'v_same'))
  // down: 사전 검사는 28번 값일 때만, 되돌린 정의의 지문 = 28번 전 운영 값(파일에 적힌 정의로 다시 잰 값도 같다 — 지문 재는 방식의 대조)
  for (const [sig, value] of pinned(down, 'v_changed')) assert.equal(value, migrationFunctions[nameOf(sig)].md5, `down precheck ${sig}`)
  for (const [sig, value] of pinned(down, 'v_base')) {
    assert.equal(value, BASE_MD5[sig], `down verify ${sig}`)
    assert.equal(downFunctions[nameOf(sig)].md5, BASE_MD5[sig], `down definition ${sig}`)
  }
  // 스크립트의 함수 관문은 28번 값
  for (const [name, script] of Object.entries({ prepare: scripts.prepare, on: scripts.on, off: scripts.off })) {
    const gates = pinned(script, 'c_functions')
    assert.ok(gates.length >= 3, name)
    for (const [sig, value] of gates) {
      const expected = migrationFunctions[nameOf(sig)]?.md5 ?? pinned(migration, 'v_same').find(([same]) => same === sig)?.[1]
      assert.equal(value, expected, `${name} ${sig}`)
    }
  }
  assert.equal(pinned(scripts.on, 'c_functions').length, 7)
  // 11번 스크립트 3개는 11번 값과 28번 값을 모두 받는다(11번 down 은 11번 값 그대로 — 28번이 적용된 채 돌지 않아야 한다)
  for (const name of ['consent_keys', 'consent_format_2', 'consent_format_1']) {
    const script = read(`supabase/scripts/20261216_bundle11_${name}.sql`)
    for (const sig of ['public.record_purchase_notice_ack(uuid,uuid,text,text)', 'public.build_checkout_consent_v2(text,jsonb,integer)']) {
      assert.ok(script.includes(`ARRAY['${sig}', '${BASE_MD5[sig]}']`), `${name} base ${sig}`)
      assert.ok(script.includes(`'${sig} ${migrationFunctions[nameOf(sig)].md5}'`), `${name} bundle 28 ${sig}`)
    }
    assert.match(script, /= ANY \(c_functions_b28\)/)
  }
  const bundle11Down = read('supabase/rollback/20261216100000_checkout_consent_v2_down.sql')
  assert.ok(!bundle11Down.includes(migrationFunctions.build_checkout_consent_v2.md5) && !bundle11Down.includes(migrationFunctions.record_purchase_notice_ack.md5))
})

test('열·제약: NULL 허용·기본값 없음, 셋 다 NULL 이거나 셋 다 값, 기존 주문은 환불 기간만 채운다(숫자를 파일에 적지 않는다)', () => {
  assert.match(migration, /ALTER TABLE public\.market_purchase_orders\n {2}ADD COLUMN IF NOT EXISTS refund_period_days integer,\n {2}ADD COLUMN IF NOT EXISTS download_hold_days integer,\n {2}ADD COLUMN IF NOT EXISTS download_after_days integer,\n {2}ADD COLUMN IF NOT EXISTS download_first_at timestamptz,\n {2}ADD COLUMN IF NOT EXISTS download_expires_at timestamptz;/)
  assert.match(migration, /ALTER TABLE public\.market_purchase_notice_acks\n {2}ADD COLUMN IF NOT EXISTS download_hold_days integer,\n {2}ADD COLUMN IF NOT EXISTS download_after_days integer;/)
  assert.doesNotMatch(migration, /ADD COLUMN[^\n]*(DEFAULT|NOT NULL)/)
  assert.match(migration, /num_nonnulls\(download_hold_days, download_after_days, download_expires_at\) IN \(0, 3\)/)
  assert.match(migration, /num_nonnulls\(download_hold_days, download_after_days\) IN \(0, 2\)/)
  assert.equal((migration.match(/BETWEEN 1 AND 3650\)/g) ?? []).length >= 5, true)
  // 채우기: 동의 기록의 값 → 없으면 적용 시점의 설정 함수 값. 다운로드 열은 채우지 않는다.
  const backfill = migration.slice(migration.indexOf('-- 2. 기존 주문의 환불 기간 채우기'), migration.indexOf('-- 3. 새 함수'))
  assert.match(backfill, /SET refund_period_days = COALESCE\(\n\s+\(SELECT a\.refund_days/)
  assert.match(backfill, /public\.market_purchase_refund_days\(\)\)\n WHERE o\.refund_period_days IS NULL;/)
  assert.doesNotMatch(backfill, /download_/)
  assert.doesNotMatch(migration, /refund_period_days\s*=\s*\d|refundDays'\s*,\s*\d|downloadHoldDays'\s*,\s*\d/)
  // 채우기는 가드 트리거를 만들기 전에 한다
  assert.ok(migration.indexOf('SET refund_period_days = COALESCE(') < migration.indexOf('CREATE TRIGGER guard_market_purchase_orders_periods'))
  // 설정 값은 이 마이그레이션에서 바꾸지 않는다
  assert.doesNotMatch(migration, /UPDATE public\.system_settings|INSERT INTO public\.system_settings/)
})

test('새 트리거 함수 4개: SECURITY DEFINER·search_path 고정·실행 권한 회수, 트리거 4개의 표·때·조건(계획 3-8·12-1 의 4)', () => {
  for (const name of TRIGGER_FUNCTIONS) {
    const fn = migrationFunctions[name]
    assert.ok(fn, name)
    assert.equal(fn.head, `CREATE OR REPLACE FUNCTION public.${name}()\n RETURNS trigger\n LANGUAGE plpgsql\n SECURITY DEFINER\n SET search_path TO 'public', 'pg_temp'\n`, name)
    assert.ok(migration.includes(`REVOKE ALL ON FUNCTION public.${name}() FROM PUBLIC, anon, authenticated, service_role;`), name)
    assert.doesNotMatch(migration, new RegExp(`GRANT [A-Z ]+ ON FUNCTION public\\.${name}\\(`), name)
  }
  for (const name of ['market_purchase_download_hold_days', 'market_purchase_download_after_days']) {
    assert.match(migrationFunctions[name].head, / LANGUAGE sql\n STABLE\n SET search_path TO 'public', 'pg_temp'\n$/)
    assert.ok(migration.includes(`REVOKE ALL ON FUNCTION public.${name}() FROM PUBLIC, anon, authenticated, service_role;`), name)
  }
  assert.match(migrationFunctions.admin_extend_market_download.head, /\n SECURITY DEFINER\n SET search_path TO 'public', 'pg_temp'\n$/)
  const extendGrants = [...migration.matchAll(/GRANT EXECUTE ON FUNCTION public\.admin_extend_market_download\([^)]*\) TO ([^;]+);/g)].map((m) => m[1])
  assert.deepEqual(extendGrants, ['service_role'])
  assert.doesNotMatch(migration, /TO (anon|authenticated)\b/)
  // 트리거
  assert.match(migration, /CREATE TRIGGER trg_market_purchase_orders_fill_periods\n {2}BEFORE INSERT ON public\.market_purchase_orders\n {2}FOR EACH ROW EXECUTE FUNCTION public\.market_purchase_orders_fill_periods\(\);/)
  assert.match(migration, /CREATE TRIGGER guard_market_purchase_orders_periods\n {2}BEFORE UPDATE ON public\.market_purchase_orders\n {2}FOR EACH ROW EXECUTE FUNCTION public\.guard_market_purchase_orders_periods\(\);/)
  assert.match(migration, /CREATE TRIGGER trg_market_download_events_first_download\n {2}AFTER INSERT ON public\.market_download_events\n {2}FOR EACH ROW WHEN \(NEW\.event_target_type = 'subproduct_file' AND NEW\.order_id IS NOT NULL\)\n {2}EXECUTE FUNCTION public\.market_download_events_mark_first_download\(\);/)
  assert.match(migration, /CREATE TRIGGER trg_market_refund_requests_extend_download\n {2}AFTER UPDATE OF status ON public\.market_refund_requests\n {2}FOR EACH ROW WHEN \(OLD\.status = 'pending' AND NEW\.status IN \('rejected', 'canceled', 'failed'\) AND NEW\.order_id IS NOT NULL\)\n {2}EXECUTE FUNCTION public\.market_refund_requests_extend_download\(\);/)
  assert.equal((migration.match(/^DROP TRIGGER IF EXISTS /gm) ?? []).length, 4)
  // VERIFY 가 함수 이름별로 DEFINER·search_path·권한을 본다
  const verify = migration.slice(migration.indexOf('DO $verify_market_download_period$'))
  for (const name of TRIGGER_FUNCTIONS) assert.ok(verify.includes(`'public.${name}()'`), name)
  assert.match(verify, /p\.prosecdef FROM pg_proc p WHERE p\.oid = to_regprocedure\(v_fn\)\) IS NOT TRUE/)
  assert.match(verify, /'search_path=public, pg_temp' = ANY \(p\.proconfig\)/)
  assert.match(verify, /must not be executable by PUBLIC or API roles/)
  // down 은 트리거 4개와 새 함수 7개를 지운다
  for (const trigger of ['trg_market_purchase_orders_fill_periods', 'guard_market_purchase_orders_periods', 'trg_market_download_events_first_download',
    'trg_market_refund_requests_extend_download']) {
    assert.match(down, new RegExp(`DROP TRIGGER IF EXISTS ${trigger} ON public\\.`), trigger)
  }
  for (const name of NEW_FUNCTIONS) assert.match(down, new RegExp(`DROP FUNCTION IF EXISTS public\\.${name}\\(`), name)
})

test('트리거 함수 본문: 동의 기록 값 그대로·처음 받을 때 한 번·가드·거부 뒤 연장은 UPDATE 한 문장(계획 3-2~3-4·7-3)', () => {
  const fill = migrationFunctions.market_purchase_orders_fill_periods.body
  // 주문 → 결제 묶음 → 동의 기록. 기록의 일수를 지금 설정으로 메우지 않는다.
  assert.match(fill, /FROM public\.market_checkout_batches b\n\s+JOIN public\.market_purchase_notice_acks a ON a\.user_id = b\.user_id AND a\.idempotency_key = b\.idempotency_key\n\s+WHERE b\.id = NEW\.checkout_batch_id;\n\s+v_found := FOUND;/)
  assert.doesNotMatch(fill.replace(/--[^\n]*/g, ''), /COALESCE/)
  assert.match(fill, /IF NOT v_found THEN\n\s+v_refund := public\.market_purchase_refund_days\(\);\n\s+v_hold := public\.market_purchase_download_hold_days\(\);\n\s+v_after := public\.market_purchase_download_after_days\(\);/)
  assert.match(fill, /IF v_hold IS NULL OR v_after IS NULL THEN\n\s+v_hold := NULL;\n\s+v_after := NULL;/)
  assert.match(fill, /NEW\.download_expires_at := CASE WHEN v_hold IS NOT NULL THEN public\.market_refund_deadline\(NEW\.created_at, v_hold\) END;/)
  assert.match(fill, /NEW\.download_first_at := NULL;/)
  // 처음 받기: 조건 두 개가 붙은 UPDATE 하나
  const first = migrationFunctions.market_download_events_mark_first_download.body
  assert.match(first, /SET download_first_at = NEW\.created_at,\n\s+download_expires_at = public\.market_refund_deadline\(NEW\.created_at, o\.download_after_days\)\n\s+WHERE o\.id = NEW\.order_id\n\s+AND o\.download_first_at IS NULL\n\s+AND o\.download_after_days IS NOT NULL;/)
  assert.equal((first.match(/\bUPDATE\b/g) ?? []).length, 1)
  // 가드
  const guard = migrationFunctions.guard_market_purchase_orders_periods.body
  assert.equal((guard.match(/RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: /g) ?? []).length, 6)
  assert.match(guard, /NEW\.download_expires_at < public\.market_refund_deadline\(NEW\.download_first_at, NEW\.download_after_days\)/)
  assert.match(guard, /ELSIF NEW\.download_expires_at < OLD\.download_expires_at THEN/)
  // 거부 뒤 연장: 읽고 따로 쓰지 않는다(SELECT … INTO 없음), 그 행의 지금 기한으로 계산
  const extend = migrationFunctions.market_refund_requests_extend_download.body
  assert.equal((extend.match(/\bUPDATE\b/g) ?? []).length, 1)
  assert.doesNotMatch(extend, /\bINTO\b|DECLARE/)
  assert.match(extend, /o\.download_expires_at \+ GREATEST\(now\(\) - NEW\.created_at, interval '0'\)\) AT TIME ZONE 'Asia\/Seoul'\)::date \+ 1\)::timestamp/)
  // 4판(계획 7-3): 끝난 날부터 다시 센 기한보다 이르지 않게 — 받지 않은 주문은 보관 일수, 받은 주문은 받은 뒤 일수(그 주문에 고정된 값, 숫자 상수 없음).
  //   보관 일수 = 환불 기간이면 마지막 날에 신청해 기한 뒤에 거부된 주문에 '막혀 있던 시간'만으로는 몇 분~몇 시간만 남는다.
  assert.match(extend, /SET download_expires_at = GREATEST\(\n[\s\S]+?AT TIME ZONE 'Asia\/Seoul'\),\n\s+public\.market_refund_deadline\(now\(\), CASE WHEN o\.download_first_at IS NULL THEN o\.download_hold_days ELSE o\.download_after_days END\)\)\n\s+WHERE o\.id = NEW\.order_id/)
  assert.doesNotMatch(extend, /\b\d+\s*(?:days?|일)\b|make_interval/)
  assert.match(extend, /AND o\.status = 'completed'\n\s+AND o\.download_expires_at IS NOT NULL\n\s+AND NEW\.created_at < o\.download_expires_at;/)
  // 네 함수는 주문 표만 고친다
  for (const name of TRIGGER_FUNCTIONS) {
    const tables = [...migrationFunctions[name].body.matchAll(/\b(?:UPDATE|INSERT INTO|DELETE FROM) public\.([a-z_]+)/g)].map((m) => m[1])
    assert.ok(tables.every((table) => table === 'market_purchase_orders'), `${name}: ${tables}`)
  }
})

test('다시 정의한 함수: 운영 정의에서 [28번] 곳만 바꿨다 — 동의 묶음·동의 기록·환불 기간 세 곳·권한 이름', () => {
  const build = migrationFunctions.build_checkout_consent_v2.body
  assert.match(build, /v_roles := ARRAY\['downloadPeriod', 'refundPeriod', 'restriction', 'note'\];\n\s+v_required := ARRAY\[true, true, true, false\];\n\s+v_role_ph := ARRAY\['\{자료보관기간\}', '\{자료환불기간\}', '', ''\];\n\s+v_role_ph2 := ARRAY\['\{자료다운로드기간\}', '', '', ''\];/)
  assert.match(build, /IF p_kind = 'market' AND v_total > 340 THEN/)
  assert.doesNotMatch(build, /v_total > 220/)
  // 세 자리표시를 채우는 곳 7곳(요약·본문 검사·본문·항목 이름 2·한 줄 검사·제목), 숫자는 정수로 바꾼 뒤 글자로
  assert.equal((build.match(/'\{자료환불기간\}', v_days\), '\{자료보관기간\}', v_hold\), '\{자료다운로드기간\}', v_after\)/g) ?? []).length, 7)
  assert.match(build, /v_hold_days := v_hold_numeric::integer;\n\s+v_after_days := v_after_numeric::integer;\n\s+v_hold := v_hold_days::text;\n\s+v_after := v_after_days::text;/)
  assert.match(build, /IF v_hold_days IS NOT NULL THEN\n\s+v_details := v_details \|\| jsonb_build_object\('downloadHoldDays', v_hold_days, 'downloadAfterDays', v_after_days\);/)
  // 인자를 늘리지 않았다(충전 쪽 호출·스크립트의 호출문이 그대로 돈다)
  assert.match(migrationFunctions.build_checkout_consent_v2.head, /^CREATE OR REPLACE FUNCTION public\.build_checkout_consent_v2\(p_kind text, p_value jsonb, p_refund_days integer\)\n/)
  // 28번 표시를 걷어 내면 바탕 정의와 같은 줄 수 근처(큰 다시 쓰기가 아니다): 바탕 정의의 줄은 그대로 남아 있다
  const baseBuild = downFunctions.build_checkout_consent_v2.body.split('\n')
  const kept = baseBuild.filter((line) => build.includes(line)).length
  assert.ok(kept >= baseBuild.length - 12, `build keeps base lines (${kept}/${baseBuild.length})`)

  const record = migrationFunctions.record_purchase_notice_ack.body
  // ② 결제 묶음이 있으면 설정을 읽지 않고 통과(설정 읽기보다 앞), 없으면 ③ 뒤에서 세 숫자 비교(NULL 끼리는 같다)
  const batchCheck = record.indexOf('FROM public.market_checkout_batches b')
  const settingsRead = record.indexOf("WHERE s.key = 'market_purchase_policy'")
  const numbersCheck = record.indexOf('IF v_same_key AND v_existing_refund IS NOT DISTINCT FROM v_days AND v_existing_hold IS NOT DISTINCT FROM v_hold')
  assert.ok(batchCheck > 0 && batchCheck < settingsRead && settingsRead < numbersCheck)
  assert.match(record, /AND v_existing_after IS NOT DISTINCT FROM v_after THEN\n\s+RETURN jsonb_build_object\('ok', true, 'replay', true, 'consentFormat', v_existing_format\);/)
  assert.ok(numbersCheck < record.indexOf('-- ④'))
  assert.match(record, /consent_format, refund_policy_sha256, terms_policy_sha256, consent_details,\n\s+download_hold_days, download_after_days\)/)
  assert.match(record, /END,\n\s+v_hold, v_after\)\n\s+ON CONFLICT \(user_id, idempotency_key\) DO NOTHING/)
  // 1판 갈래: 두 일수가 있으면 체크 문구에 두 자리표시가 있어야 한다
  assert.match(record, /IF strpos\(v_value ->> 'checkboxLabel', '\{자료보관기간\}'\) = 0 OR strpos\(v_value ->> 'checkboxLabel', '\{자료다운로드기간\}'\) = 0 THEN\n\s+RETURN jsonb_build_object\('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', 1\);/)
  // 모든 응답에 consentFormat(11번 계약 그대로)
  const returns = record.match(/RETURN jsonb_build_object\([^;]*\);/g)
  assert.ok(returns.length >= 14)
  for (const statement of returns) assert.match(statement, /'consentFormat'/, statement)

  // 환불 기간: 주문에 고정된 값, 값이 빈 주문만 지금 설정
  const fixed = /v_days := COALESCE\(v_order\.refund_period_days, public\.market_purchase_refund_days\(\)\);/g
  assert.equal((migrationFunctions.market_partial_refund_calc.body.match(fixed) ?? []).length, 1)
  assert.equal((migrationFunctions.admin_exception_market_refund.body.match(fixed) ?? []).length, 2)
  for (const name of ['market_partial_refund_calc', 'admin_exception_market_refund']) {
    assert.doesNotMatch(migrationFunctions[name].body, /v_days := public\.market_purchase_refund_days\(\);/, name)
    // 그 밖의 줄은 바탕 정의 그대로(줄 수 차이 = 더한 주석 줄)
    const base = downFunctions[name].body.split('\n')
    assert.equal(base.filter((line) => !migrationFunctions[name].body.includes(line)).length, name === 'market_partial_refund_calc' ? 1 : 2, name)
  }
  const deadlines = migrationFunctions.member_refund_deadlines.body
  assert.equal((deadlines.match(/public\.market_refund_deadline\(o\.created_at, COALESCE\(o\.refund_period_days, v_days\)\)/g) ?? []).length, 2)
  assert.doesNotMatch(deadlines, /IF v_days IS NOT NULL THEN|market_refund_deadline\(o\.created_at, v_days\)/)

  // 권한 교체 함수: 이름 하나만 더했다(코드 목록과 같은지는 tests/admin-permission-grants-contract.test.mjs)
  assert.equal(migrationFunctions.replace_admin_permission_grants.body,
    downFunctions.replace_admin_permission_grants.body.replace("'members.memo', 'members.suspend'\n", "'members.memo', 'members.suspend', 'purchase.periods.manage'\n"))
  assert.match(migration, /AS \$fn_replace_admin_permission_grants\$/)
})

test('VERIFY·사전 점검: 지문 적용 전·뒤 대조, 다운로드 열을 채우지 않았음, 환불 기간 빈 주문 0건, 환불 마감 적용 전·뒤 같음', () => {
  const precheck = migration.slice(migration.indexOf('DO $precheck_market_download_period$'), migration.indexOf('$precheck_market_download_period$;'))
  assert.match(precheck, /IF public\.market_purchase_refund_days\(\) IS NULL THEN\n\s+RAISE EXCEPTION 'PRECHECK: market_purchase_policy\.refundDays is not readable';/)
  assert.match(precheck, /IF v_md5 IS DISTINCT FROM v_changed\[i\]\[2\] AND v_md5 IS DISTINCT FROM v_changed\[i\]\[3\] THEN/)
  const verify = migration.slice(migration.indexOf('DO $verify_market_download_period$'))
  assert.match(verify, /RAISE EXCEPTION 'VERIFY: market consent fingerprint changed';/)
  assert.match(verify, /RAISE EXCEPTION 'VERIFY: point charge consent fingerprint changed';/)
  // '모든 행이 NULL' 이 아니라 '값이 있는 행 수가 적용 전과 같음'(시행 뒤 down → 다시 적용에서 멈추지 않게)
  assert.match(verify, /IS DISTINCT FROM \(SELECT b\.v FROM _b28_before b WHERE b\.k = 'download_rows'\) THEN\n\s+RAISE EXCEPTION 'VERIFY: download columns were filled on existing orders';/)
  assert.match(verify, /IF EXISTS \(SELECT 1 FROM public\.market_purchase_orders WHERE refund_period_days IS NULL\) THEN/)
  assert.match(verify, /public\.market_refund_deadline\(o\.created_at, o\.refund_period_days\) IS DISTINCT FROM d\.deadline/)
  assert.match(verify, /<> 7 THEN\n\s+RAISE EXCEPTION 'VERIFY: columns';/)
  // down 사전 검사 세 가지(계획 12-1 의 10)
  for (const message of ['DOWN PRECHECK: download period is on', 'DOWN PRECHECK: consent summary total % > 220',
    'DOWN PRECHECK: downloadPeriod summary line or new placeholders remain', 'DOWN PRECHECK: refundDays % is shorter than the fixed refund period']) {
    assert.ok(down.includes(message), message)
  }
  assert.match(down, /o\.refund_period_days > v_days\n\s+AND public\.market_refund_deadline\(o\.created_at, o\.refund_period_days\) > now\(\)/)
  // 옛 되돌리기 파일과의 순서를 머리말에 적었다
  for (const file of ['20261123100000_market_purchase_notice_down.sql', '20261124100000_market_material_refund_down.sql',
    '20261117120000_admin_permission_grants_replace_down.sql']) {
    assert.ok(down.includes(file), file)
  }
})

test('기한 다시 열기 함수: 인자·권한 재확인·한도·작업 기록(계획 6-3)', () => {
  const fn = migrationFunctions.admin_extend_market_download
  assert.match(fn.head, /^CREATE OR REPLACE FUNCTION public\.admin_extend_market_download\(p_admin_id uuid, p_order_id uuid, p_expected_expires_at timestamp with time zone, p_new_last_day date, p_reason text, p_support_ticket_id uuid\)\n RETURNS jsonb\n/)
  const body = fn.body
  // 예외 환불 함수와 같은 방식의 권한 재확인: 대표, 아니면 refunds.market 권한 행
  assert.match(body, /SELECT \(p\.is_admin IS TRUE AND p\.admin_role = 'owner'\) INTO v_is_owner FROM public\.profiles p WHERE p\.id = p_admin_id;/)
  assert.match(body, /WHERE g\.user_id = p_admin_id AND g\.permission = 'refunds\.market' FOR UPDATE;/)
  const codes = [...body.matchAll(/'code', '([A-Z_]+)'/g)].map((m) => m[1])
  assert.deepEqual(codes, ['INPUT_INVALID', 'NOT_FOUND', 'SELF_TARGET', 'FORBIDDEN', 'NOT_ELIGIBLE', 'NO_DOWNLOAD_PERIOD', 'EXPIRES_CHANGED', 'TICKET_INVALID',
    'NEW_DAY_INVALID', 'LIMIT_EXCEEDED'])
  assert.match(body, /char_length\(v_reason\) < 5/)
  assert.match(body, /v_new := \(\(p_new_last_day \+ 1\)::timestamp AT TIME ZONE 'Asia\/Seoul'\);/)
  assert.match(body, /WHEN v_started THEN v_order\.download_after_days\n\s+ELSE v_order\.download_hold_days END;/)
  // 기한만 늦춘다
  assert.match(body, /UPDATE public\.market_purchase_orders SET download_expires_at = v_new WHERE id = v_order\.id;/)
  assert.doesNotMatch(body, /SET download_first_at/)
  assert.match(body, /record_admin_audit\(p_admin_id, 'market_download_extend', 'market_purchase_order', v_order\.id::text,/)
  for (const key of ['order_id', 'expires_before', 'expires_after', 'started', 'reason_length', 'support_ticket_id']) assert.ok(body.includes(`'${key}'`), key)
  assert.ok(Object.hasOwn(ADMIN_AUDIT_ACTIONS, 'market_download_extend'))
})

// ---------------------------------------------------------------------------------------------------------------
// 스크립트
// ---------------------------------------------------------------------------------------------------------------
const constantOf = (script, name) => {
  const match = script.match(new RegExp(`\\n  ${name} constant [a-z]+ := '((?:[^']|'')*)';`))
  assert.ok(match, name)
  return match[1].replaceAll("''", "'")
}
const numberOf = (script, name) => Number(script.match(new RegExp(`\\n  ${name} constant integer := (\\d+);`))[1])
const jsonOf = (script, tag) => JSON.parse(script.split(`$${tag}$`)[1])

test('스크립트 네 개: 거래·잠금, 상수 관문(비어 있으면 멈춤), 작업 기록 종류가 목록에 있음', () => {
  for (const [name, script] of Object.entries(scripts)) {
    assert.match(script, /^BEGIN;\nSET LOCAL lock_timeout = '3s';\nSET LOCAL statement_timeout = '30s';$/m, name)
    assert.match(script, /^COMMIT;$/m, name)
    assert.ok(script.includes('c_mode constant text := NULL;'), name)
    for (const match of script.matchAll(/record_admin_audit\(\s*[^,()]+,\s*'([a-z_]+)'/g)) {
      assert.ok(Object.hasOwn(ADMIN_AUDIT_ACTIONS, match[1]), `${name}: ${match[1]}`)
    }
    assert.match(script, /마이그레이션이 아니다/, name)
  }
  for (const name of ['prepare', 'on', 'off']) {
    const script = scripts[name]
    assert.ok(script.includes('c_market_policy_md5 constant text := NULL;'), name)
    assert.match(script, /IF c_mode IS DISTINCT FROM 'apply' THEN/, name)
    assert.match(script, /md5\(v_market::text\) IS DISTINCT FROM c_market_policy_md5/, name)
    assert.match(script, /'version', \(v_market ->> 'version'\)::integer \+ 1/, name)
    assert.match(script, /'before', v_market, 'after', v_market_new/, name)
    assert.match(script, /저장 금지/, name)
  }
  // 시행: 약관 방식·변호사 확인 근거·배포 커밋이 비어 있으면 멈춘다(약관 검사를 건너뛰는 값은 없다)
  for (const line of ['c_terms_mode constant text := NULL;', 'c_legal_basis constant text := NULL;', 'c_deployed_commit constant text := NULL;']) {
    assert.ok(scripts.on.includes(line), line)
  }
  assert.match(scripts.on, /IF c_terms_mode IS DISTINCT FROM '약관과 함께' THEN/)
  assert.equal((scripts.on.match(/c_terms_mode/g) ?? []).length, 3)
  assert.match(scripts.on, /IF EXISTS \(SELECT 1 FROM public\.market_purchases\) THEN/)
  assert.match(scripts.on, /IF \(v_market \? 'downloadHoldDays'\) OR \(v_market \? 'downloadAfterDays'\) THEN\n\s+RAISE EXCEPTION '%: download period is already on'/)
  assert.match(scripts.on, /public\.market_purchase_refund_days\(\) IS DISTINCT FROM c_refund_days_before/)
  assert.match(scripts.on, /IF c_download_hold_days < c_refund_days_after THEN/)
  // 약관 상태: 본문 두 곳이 본 검사, 게시 행은 system_settings 의 키 한 행이고 '아직 고지 중이 아님'만 본다
  assert.match(scripts.on, /FROM public\.system_settings WHERE key = 'policy_upcoming_documents';/)
  assert.match(scripts.on, /\(v_upcoming ->> 'status'\) = 'upcoming' AND strpos\(v_upcoming::text, c_terms_clause\) > 0/)
  assert.doesNotMatch(scripts.on, /FROM public\.policy_upcoming_documents|status'\) (IS DISTINCT FROM|<>) 'applied'/)
  assert.match(scripts.on, /pricing_page_content\.refund_items still has the old refund period phrase/)
  assert.match(scripts.on, /member_suspension_policy texts still have the old refund period phrase/)
  // 끄기: 환불 기간은 대표가 정하고, 바꿔 넣을 글은 확인해야 한다
  for (const line of ['c_refund_days_after constant integer := NULL;', 'c_texts_confirmed constant boolean := NULL;', 'c_old_code_compatible constant boolean := false;']) {
    assert.ok(scripts.off.includes(line), line)
  }
  assert.match(scripts.off, /IF v_total > 220 THEN/)
  assert.doesNotMatch(scripts.off, /UPDATE public\.market_purchase_orders/)
  // 일괄 연장: 세기 → 세어 둔 값으로 실행, 기한만 늦춘다
  assert.match(scripts.bulk, /IF c_mode = 'count' THEN/)
  assert.match(scripts.bulk, /SET download_expires_at = \(\(\(o\.download_expires_at AT TIME ZONE 'Asia\/Seoul'\) \+ make_interval\(days => c_extend_days\)\) AT TIME ZONE 'Asia\/Seoul'\)/)
  assert.doesNotMatch(scripts.bulk, /download_first_at\s*=|download_hold_days\s*=|download_after_days\s*=/)
  assert.match(scripts.bulk, /o\.status = 'completed' AND o\.download_expires_at IS NOT NULL/)
})

test('준비 스크립트: 숫자 없는 문구 한 키, 지문 세 개가 그대로', () => {
  const text = constantOf(scripts.prepare, 'c_cart_already_owned_notice')
  assert.equal(policy.checkMarketPurchaseExtraText('cartAlreadyOwnedNotice', text), null)
  assert.doesNotMatch(text, /\d/)
  assert.match(scripts.prepare, /\(v_market_new - ARRAY\['cartAlreadyOwnedNotice', 'version'\]\) IS DISTINCT FROM \(v_market - 'version'\)/)
  assert.match(scripts.prepare, /RAISE EXCEPTION 'VERIFY: consent \/ cart text fingerprints changed';/)
  assert.match(scripts.prepare, /build_market_cart_texts\(v_market_new\) ->> 'cartTextsSha256'\) IS DISTINCT FROM v_cart_before/)
})

// 시행 스크립트가 만드는 값을 JS 로 똑같이 조립한다(시행 전 운영 값 = tests/fixtures/bundle28-market-policy-before.json, md5 37851aa6…)
function launchedPolicy() {
  const on = scripts.on
  const texts = jsonOf(on, 'texts')
  const anchor = constantOf(on, 'c_detail_anchor')
  const partialOld = constantOf(on, 'c_partial_old')
  assert.equal(policyBefore.detailRefundNotice.split(anchor).length, 2)
  assert.equal(policyBefore.partialRefundConfirmNotice.split(partialOld).length, 2)
  return {
    ...policyBefore,
    cartAlreadyOwnedNotice: constantOf(scripts.prepare, 'c_cart_already_owned_notice'),
    ...texts,
    downloadHoldDays: numberOf(on, 'c_download_hold_days'),
    downloadAfterDays: numberOf(on, 'c_download_after_days'),
    refundDays: numberOf(on, 'c_refund_days_after'),
    confirmNotice: `${constantOf(on, 'c_confirm_prefix')} ${policyBefore.confirmNotice}`,
    detailRefundNotice: policyBefore.detailRefundNotice.replace(anchor, `${anchor} ${constantOf(on, 'c_detail_insert')}`),
    partialRefundConfirmNotice: policyBefore.partialRefundConfirmNotice.replace(partialOld, constantOf(on, 'c_partial_new')),
    consentSummary: { ...policyBefore.consentSummary, downloadPeriod: constantOf(on, 'c_summary_download_period') },
    consentItems: [JSON.parse(constantOf(on, 'c_consent_item')), ...policyBefore.consentItems],
    version: policyBefore.version + 2,
  }
}
const fingerprintOf = (value) => {
  const draft = consent.buildCheckoutConsentDraft('market', value, value.refundDays)
  return draft ? sha256(consent.buildCheckoutConsentText(draft)) : null
}

test('시행 전 값: TS 지문 = 운영 DB 에 기록된 지문(새 코드·새 함수는 지금 값에 지금과 같은 원문을 낸다)', () => {
  // 자료 파일은 운영 값의 value::text 그대로다(2026-11-30 읽기, md5(value::text) = 37851aa6…)
  assert.equal(md5(read('tests/fixtures/bundle28-market-policy-before.json').trimEnd()), '37851aa61ba99ed7386193044a739cc7')
  // 2026-11-28 동의 기록의 notice_sha256(운영 읽기) = 로컬 Postgres 17 에서 28번 전·뒤 build_checkout_consent_v2 가 낸 값
  assert.equal(fingerprintOf(policyBefore), '85b978c77af697d394009288ec666d299c37377d8795e6d28dc856254136126b')
  assert.equal(policy.readMarketDownloadPeriodSetting(policyBefore).status, 'none')
  // 끄기 스크립트가 바꿔 넣는 글 = 시행 전 운영 글 그대로(끈 뒤의 지문이 시행 전과 같아진다)
  const offTexts = jsonOf(scripts.off, 'texts')
  assert.deepEqual(Object.keys(offTexts).sort(), [...policy.MARKET_DOWNLOAD_PLACEHOLDER_ALLOWED].sort())
  for (const [key, text] of Object.entries(offTexts)) assert.equal(text, policyBefore[key], key)
})

test('시행 스크립트가 만드는 값: 세 숫자는 스크립트의 데이터, TS 저장 검사를 지나고, TS 지문 = SQL 지문(로컬 Postgres 실행 값)', () => {
  const value = launchedPolicy()
  // 4판(대표 결정 2026-11-30): 세 숫자가 모두 7이다 — 보관 일수 = 환불 기간이라 받기 전 기한과 환불 마감이 같은 시각에 끝난다
  assert.deepEqual([value.downloadHoldDays, value.downloadAfterDays, value.refundDays], [7, 7, 7])
  assert.equal(numberOf(scripts.on, 'c_refund_days_before'), policyBefore.refundDays)
  // 계획 8-3 초안의 글자 수
  const lengths = { downloadPeriodNotice: 456, purchaseCompleteNotice: 149, checkboxLabel: 211, confirmNotice: 535, detailRefundNotice: 464,
    partialRefundConfirmNotice: 210, purchaseCompleteDialogNotice: 140, libraryDownloadPeriodNotice: 97, downloadExpiredNotice: 43,
    firstDownloadConfirmNotice: 156, libraryHoldDeadlineNotice: 22, libraryRedownloadDeadlineNotice: 18, firstDownloadDeadlineNotice: 25 }
  for (const [key, length] of Object.entries(lengths)) assert.equal(consent.charLength(value[key]), length, key)
  assert.equal(consent.charLength(value.consentSummary.downloadPeriod), 116)
  assert.equal(Object.values(value.consentSummary).reduce((sum, line) => sum + consent.charLength(line), 0), 328)
  // TS 검사: 구매 고지 해석·저장 검사(두 일수 있음)·새 문구 키 8개·두 일수 관계
  const parsed = policy.parseMarketPurchasePolicy(value)
  assert.ok(parsed)
  const period = policy.toMarketDownloadPeriodDays(policy.readMarketDownloadPeriodSetting(value))
  assert.deepEqual(period, { downloadHoldDays: 7, downloadAfterDays: 7 })
  assert.equal(policy.validateMarketPurchasePolicyTexts(parsed, period), null)
  // 보관 일수 = 환불 기간(같은 값)은 받아들이고, 하루라도 짧으면 거절한다 — 스크립트의 사전 검사('<')·VERIFY 와 같은 규칙
  assert.equal(policy.validateMarketDownloadPeriodDays(period, value.refundDays), null)
  assert.match(policy.validateMarketDownloadPeriodDays({ ...period, downloadHoldDays: value.refundDays - 1 }, value.refundDays), /보관 일수는 환불 기간/)
  assert.match(scripts.on, /public\.market_purchase_download_hold_days\(\) < public\.market_purchase_refund_days\(\) THEN\n\s+RAISE EXCEPTION 'VERIFY: three numbers/)
  for (const key of policy.MARKET_PURCHASE_EXTRA_TEXT_KEYS) assert.equal(policy.checkMarketPurchaseExtraText(key, value[key]), null, key)
  assert.deepEqual(Object.keys(jsonOf(scripts.on, 'texts')).filter((key) => policy.MARKET_PURCHASE_EXTRA_TEXT_KEYS.includes(key)).sort(),
    [...policy.MARKET_DOWNLOAD_PERIOD_TEXT_KEYS].sort())
  // 새 자리표시를 쓸 수 있는 글 목록이 TS 와 같다
  const allowed = scripts.on.match(/c_placeholder_keys constant text\[\] := ARRAY\[([^\]]+)\];/)[1].split(',').map((key) => key.trim().replaceAll("'", ''))
  assert.deepEqual(allowed.sort(), [...policy.MARKET_DOWNLOAD_PLACEHOLDER_ALLOWED].sort())
  const dateKeys = scripts.on.match(/c_date_keys constant text\[\] := ARRAY\[([^\]]+)\];/)[1].split(',').map((key) => key.trim().replaceAll("'", ''))
  assert.deepEqual(dateKeys.sort(), [...policy.MARKET_DOWNLOAD_DATE_TEXT_KEYS].sort())
  // 2판 묶음: 다운로드 기간 줄이 맨 앞, 세부 항목 맨 앞, 중괄호 없음
  assert.deepEqual(consent.checkCheckoutConsentKeys('market', value), [])
  const draft = consent.buildCheckoutConsentDraft('market', value, value.refundDays)
  assert.equal(draft.consentSummary.length, 4)
  // 요약 첫 줄: 받기 전 기한은 '처음 받아야' 하는 날로 적는다(세 숫자가 같아도 '7일째까지 받을 수 있다 … 7일째까지만'으로 겹쳐 읽히지 않게)
  assert.equal(draft.consentSummary[0], '자료는 구매일 다음 날부터 7일째 되는 날까지 처음 받아야 해요. 하나라도 받으면 같은 주문의 받지 않은 자료까지 처음 받은 날 다음 날부터 7일째 되는 날까지만 받을 수 있어요.')
  assert.match(draft.consentSummary[1], /구매일 다음 날부터 7일째 되는 날까지/)
  assert.equal(draft.consentItems[0].label, '자료 다운로드 기간')
  assert.doesNotMatch(consent.buildCheckoutConsentText(draft), /[{}]/)
  assert.deepEqual([draft.downloadHoldDays, draft.downloadAfterDays], [7, 7])
  // SQL 지문: 로컬 Postgres 17.11 에서 준비 → 시행 스크립트를 실제로 돌려 얻은 값(리허설 D2 가 운영 DB 에서 같은 값을 출력한다 — 시행 직전 대조)
  assert.equal(fingerprintOf(value), '48fdcb09ae00c7f16b46361ffe332154bd19a4c31a1e8a5172d550122979a9f1')
  // 4판: 주문(자료·패키지)마다 기간을 따로 센다는 점을 구매 완료 창과 처음 받기 확인 창에 적는다 — 세 숫자가 같으면 '함께 결제한 자료도 같이 늦춰진다'고
  //   읽은 회원이 다른 자료를 받지 않은 채 기한(= 환불 마감)을 넘길 수 있다(계획 8-3·15절 25)
  assert.match(value.purchaseCompleteDialogNotice, /함께 결제했다면 기간은 자료마다\(전체 패키지는 패키지마다\) 따로/)
  assert.match(value.firstDownloadConfirmNotice, /함께 결제한 다른 자료의 기간은 자료마다 따로/)
  // 기간을 숫자로 직접 적은 글이 없다
  for (const key of [...policy.MARKET_DOWNLOAD_PLACEHOLDER_ALLOWED, ...policy.MARKET_PURCHASE_EXTRA_TEXT_KEYS]) assert.doesNotMatch(value[key], /\d\s*일/, key)
})

test('끄기 스크립트가 만드는 값: 시행 전 지문으로 돌아가고 옛 한도(220자)에도 들어간다', () => {
  const launched = launchedPolicy()
  const offTexts = jsonOf(scripts.off, 'texts')
  const value = { ...launched, ...offTexts, refundDays: policyBefore.refundDays, consentSummary: { ...launched.consentSummary },
    consentItems: launched.consentItems.filter((item) => item.key !== 'downloadPeriod') }
  delete value.downloadHoldDays
  delete value.downloadAfterDays
  delete value.consentSummary.downloadPeriod
  assert.equal(fingerprintOf(value), '85b978c77af697d394009288ec666d299c37377d8795e6d28dc856254136126b')
  assert.doesNotMatch(JSON.stringify(value), /\{자료보관기간\}|\{자료다운로드기간\}/)
  assert.ok(Object.values(value.consentSummary).reduce((sum, line) => sum + consent.charLength(line), 0) <= 220)
  // 시행 때 넣은 문구 키(기한이 찍힌 주문에 계속 보이는 글)는 남는다
  for (const key of policy.MARKET_PURCHASE_EXTRA_TEXT_KEYS) assert.equal(policy.checkMarketPurchaseExtraText(key, value[key]), null, key)
})

// ---------------------------------------------------------------------------------------------------------------
// push 직전 관문(계획 12-4 의 6단계)
// ---------------------------------------------------------------------------------------------------------------
test('push 직전 관문 조회: 읽기만 하고, 함수 지문·트리거·열 이름이 마이그레이션과 같다', () => {
  const gate = read('supabase/scripts/20261228_bundle28_push_gate.sql')
  const sql = gate.split('\n').filter((line) => !line.startsWith('--')).join('\n')
  // 읽기 조회 하나: 거래·쓰기·DDL·함수 실행이 없다
  assert.match(sql, /^WITH fn\(kind, sig, md5\) AS \(/)
  assert.equal((sql.match(/;/g) ?? []).length, 1)
  assert.doesNotMatch(sql, /\b(INSERT|UPDATE|DELETE|ALTER|CREATE|DROP|GRANT|REVOKE|TRUNCATE|BEGIN|COMMIT|DO|PERFORM|LOCK|SET)\b/)
  // 함수 지문 13개 = 마이그레이션 VERIFY 의 새 지문(다시 정의한 6개 + 새 함수 7개)
  const verify = pinned(migration.slice(migration.indexOf('DO $verify_market_download_period$')), 'v_md5')
  const gateFunctions = [...sql.matchAll(/\('(④ 다시 정의한 함수|② 새 함수)', '([^']+)', '([0-9a-f]{32})'\)/g)].map((m) => [m[1], m[2], m[3]])
  assert.deepEqual(gateFunctions.map(([, sig, value]) => [sig, value]), verify.map(([sig, value]) => [sig, value]))
  for (const [kind, sig] of gateFunctions) assert.equal(kind, BASE_MD5[sig] ? '④ 다시 정의한 함수' : '② 새 함수', sig)
  assert.deepEqual(gateFunctions.filter(([kind]) => kind === '② 새 함수').map(([, sig]) => nameOf(sig)), NEW_FUNCTIONS)
  // 트리거 4개: 표·이름·함수가 마이그레이션의 CREATE TRIGGER 와 같다
  const created = [...migration.matchAll(/^CREATE TRIGGER ([a-z_0-9]+)\n {2}(?:BEFORE|AFTER) [A-Z ]+?(?: OF status)? ON (public\.[a-z_]+)\n[\s\S]*?EXECUTE FUNCTION (public\.[a-z_0-9]+\(\));/gm)]
    .map((m) => [m[2], m[1], m[3]])
  const gateTriggers = [...sql.matchAll(/\('(public\.[a-z_]+)', '([a-z_0-9]+)', '(public\.[a-z_0-9]+\(\))'\)/g)].map((m) => [m[1], m[2], m[3]])
  assert.equal(created.length, 4)
  assert.deepEqual([...gateTriggers].sort(), [...created].sort())
  assert.deepEqual(gateTriggers.map(([, , fn]) => nameOf(fn)).sort(), [...TRIGGER_FUNCTIONS].sort())
  assert.match(sql, /t\.tgenabled = 'O' AND t\.tgfoid = to_regprocedure\(trg\.fn_sig\)/)
  // 열 7개(계획 12-4 의 뼈대와 같은 조건), 준비 스크립트의 문구 키, 환불 기간이 빈 주문, DEFINER
  assert.match(sql, /table_name = 'market_purchase_orders' AND column_name IN \('refund_period_days', 'download_hold_days', 'download_after_days',\s+'download_first_at', 'download_expires_at'\)/)
  assert.match(sql, /table_name = 'market_purchase_notice_acks' AND column_name IN \('download_hold_days', 'download_after_days'\)\)\)\) = 7 AS ok/)
  assert.match(sql, /s\.value -> 'cartAlreadyOwnedNotice'/)
  assert.ok(scripts.prepare.includes("'cartAlreadyOwnedNotice'"))
  // 열이 아직 없어도 조회가 오류로 끝나지 않게 주문 행은 to_jsonb 로 읽는다
  assert.match(sql, /NOT EXISTS \(SELECT 1 FROM public\.market_purchase_orders o WHERE \(to_jsonb\(o\) ->> 'refund_period_days'\) IS NULL\)/)
  assert.match(sql, /SELECT p\.prosecdef FROM pg_proc p WHERE p\.oid = to_regprocedure\(trg\.fn_sig\)/)
})

// ---------------------------------------------------------------------------------------------------------------
// 공지 팝업 본문 한도(먼저 가는 작은 마이그레이션 — 계획 10-5)
// ---------------------------------------------------------------------------------------------------------------
test('팝업 한도: 본문 한도 숫자 한 곳만 바꾸고, 코드 한도는 DB 의 새 한도와 같다', () => {
  const next = functionsOf(popupMigration).save_site_notice_popup
  const prev = functionsOf(popupDown).save_site_notice_popup
  assert.equal(prev.md5, 'c4087f5d50b51790fa494d928c279c57')
  assert.ok(popupMigration.includes(`'${prev.md5}', '${next.md5}'`))
  assert.ok(popupMigration.includes(`<> '${next.md5}' THEN\n    RAISE EXCEPTION 'VERIFY: save_site_notice_popup md5`))
  assert.ok(popupDown.includes(`<> '${next.md5}' THEN\n    RAISE EXCEPTION 'DOWN PRECHECK`))
  const limitOf = (body) => Number(body.match(/char_length\(v_body\) NOT BETWEEN 1 AND (\d+)/)[1])
  assert.equal(limitOf(prev.body), 1200)
  // 28번 내용을 모두 실은 전체 판(약 1461자 — 계획 10-5)에 여유를 둔 값
  assert.ok(limitOf(next.body) >= 1500)
  assert.equal(next.body, prev.body.replace(`NOT BETWEEN 1 AND ${limitOf(prev.body)}`, `NOT BETWEEN 1 AND ${limitOf(next.body)}`))
  assert.equal(next.head, prev.head)
  // 코드가 받는 길이를 DB 가 거절하면 안 되고, DB 만 올리고 코드가 옛 한도에서 막아도 안 된다(코드 상수 = DB 의 새 한도)
  const codeLimit = Number(read('src/lib/site-notice-popup.ts').match(/export const NOTICE_POPUP_BODY_MAX = (\d+)/)[1])
  assert.equal(codeLimit, limitOf(next.body))
  assert.match(popupDown, /char_length\(s\.value ->> 'body'\) > 1200/)
  assert.doesNotMatch(popupMigration + popupDown, /LOCK TABLE|ALTER TABLE/)
})

// ---------------------------------------------------------------------------------------------------------------
// 리허설
// ---------------------------------------------------------------------------------------------------------------
test('리허설: 생성 파일이 원본과 같고 BEGIN … ROLLBACK 이며, 짧은 시간 제한·서비스 키 역할 항목·시험 계정만', async () => {
  execFileSync(process.execPath, ['supabase/scripts/bundle28_rehearsal/generate.mjs', '--check'], { cwd: new URL('..', import.meta.url) })
  const generator = await import('../supabase/scripts/bundle28_rehearsal/generate.mjs')
  assert.deepEqual(Object.keys(generator.FILES), ['a_apply_roles.sql', 'b_orders_downloads.sql', 'c_refunds_extend.sql', 'd_scripts_down.sql'])
  const tagsByFile = {
    'a_apply_roles.sql': ['A0', 'A1', 'AD'],
    'b_orders_downloads.sql': ['FX', 'B1', 'B2', 'B3', 'B4', 'B5'],
    'c_refunds_extend.sql': ['C1', 'C2', 'C3', 'C4'],
    'd_scripts_down.sql': ['D1', 'D2', 'D3', 'D4'],
    'p_popup_limit.sql': ['P1'],
  }
  for (const [name, tags] of Object.entries(tagsByFile)) {
    const sql = read(`supabase/scripts/bundle28_rehearsal/${name}`)
    const body = sql.split('\n').filter((line) => !line.trimStart().startsWith('--')).join('\n')
    // 한 호출 10초 제한(주문·동의 기록 표를 ROLLBACK 까지 잠근다 — 계획 12-1 의 9)
    assert.match(sql, /\nBEGIN;\nSET LOCAL lock_timeout = '2s';\nSET LOCAL statement_timeout = '8s';\nSET LOCAL transaction_timeout = '10s';/, name)
    assert.ok(sql.trimEnd().endsWith('ROLLBACK;'), name)
    assert.doesNotMatch(body, /^\s*COMMIT\s*;/m, name)
    assert.doesNotMatch(body, /supabase_migrations/, name)
    for (const tag of tags) assert.ok(sql.includes(`'${tag}'`), `${name} ${tag}`)
    if (name !== 'p_popup_limit.sql') {
      // 사본이 원본과 다른 곳은 시간 제한 두 줄뿐
      assert.ok(sql.includes(migration.replace(generator.TIMEOUT_LINES[0], generator.TIMEOUT_LINES[1])), `${name} migration copy`)
      assert.match(sql, /WHERE u\.email LIKE '%@test\.com' AND p\.withdrawn_at IS NULL AND p\.is_admin IS NOT TRUE/, name)
      assert.match(sql, /RAISE EXCEPTION 'RH FAIL \[setup\] @test\.com 시험 계정이 모자람/)
    }
  }
  // 서비스 키 역할 항목(계획 3-8·12-3): 다운로드 기록 INSERT 두 가지·환불 거부 UPDATE·동의 기록 함수·주문 INSERT·기한 다시 열기
  const roles = read('supabase/scripts/bundle28_rehearsal/a_apply_roles.sql')
  const a1 = roles.slice(roles.indexOf('DO $rh_a1$'), roles.indexOf('$rh_a1$;'))
  const asService = a1.slice(a1.indexOf('SET LOCAL ROLE service_role;'), a1.indexOf('RESET ROLE;'))
  for (const piece of ['pg_temp.download_sql(v_o1', 'pg_temp.download_sql(v_o2', 'pg_temp.reject_sql(v_q1)', 'pg_temp.reject_sql(v_q2)',
    'public.record_purchase_notice_ack(', 'INSERT INTO public.market_purchase_orders', 'public.admin_extend_market_download(']) {
    assert.ok(asService.includes(piece), piece)
  }
  // 고정 벡터(TS 시험과 같은 묶음)의 지문이 리허설에 그대로 실린다
  const examples = JSON.parse(read('tests/fixtures/bundle28-consent-examples.json'))
  const orders = read('supabase/scripts/bundle28_rehearsal/b_orders_downloads.sql')
  for (const example of examples.cases.filter((c) => c.ok)) assert.ok(orders.includes(`'${example.noticeSha256}'`), example.name)
  // 스크립트 사본은 원본 DO 블록 그대로(상수 줄은 실행 때 바꾼다)
  const scriptsFile = read('supabase/scripts/bundle28_rehearsal/d_scripts_down.sql')
  for (const [key, tag] of Object.entries(generator.SCRIPT_TAGS)) {
    const source = { prepare: scripts.prepare, periodsOn: scripts.on, periodsOff: scripts.off, bulkExtend: scripts.bulk }[key]
    assert.ok(scriptsFile.includes(generator.extractDoBlock(source, tag, key)), key)
  }
  for (const line of Object.values(generator.SCRIPT_LINES)) {
    assert.ok(Object.values(scripts).some((script) => script.split(line).length === 2), line)
  }
})
