import assert from 'node:assert/strict'
import test from 'node:test'
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'

// 30번 묶음(쿠폰) 리허설 생성기 계약(계획 docs/plan-bundle30-coupon.md 8-4·9절 단계 2). 리허설 실행은 대표 승인 뒤 새벽(운영 BEGIN … ROLLBACK).
// 여기서는 생성 파일이 생성기 결과와 같고(--check), 사본이 원본과 다른 곳이 시간 제한 줄과 정한 구역뿐이며, 잠금 순서·시험 계정 조건·8-4 경우가 빠지지 않았는지 본다.
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const rehearsal = await import('../supabase/scripts/bundle30_rehearsal/generate.mjs')
const DIR = 'supabase/scripts/bundle30_rehearsal'
const NAMES = ['a_apply.sql', 'b_redeem.sql', 'c_distribution.sql', 'd1_revoke_refund.sql', 'd2_withdrawal.sql', 'e_reports.sql', 'f_down.sql']
const files = rehearsal.buildRehearsalFiles()
// 리허설이 직접 쓴 부분(사본 구역과 EXECUTE 로만 도는 사본 문자열을 뺀 나머지)
function authoredOf(sql) {
  const first = sql.indexOf('\n-- ===== 사본: ')
  const after = sql.indexOf('\nDO $rh_', sql.lastIndexOf('\n-- ===== 사본: '))
  return (sql.slice(0, first) + sql.slice(after)).replace(/\$rh_src_([a-z0-9_]+)\$[\s\S]*?\$rh_src_\1\$/g, '')
}

test('생성 파일 7개가 생성기 결과와 같다(--check)', () => {
  execFileSync(process.execPath, [`${DIR}/generate.mjs`, '--check'], { cwd: new URL('..', import.meta.url) })
  assert.deepEqual(Object.keys(files), NAMES)
  assert.deepEqual(Object.keys(rehearsal.FILES), NAMES)
  for (const name of NAMES) assert.equal(files[name], read(`${DIR}/${name}`), name)
})

test('사본은 원본과 시간 제한 줄·정한 light 구역만 다르다(되돌려 원본과 같아지는지)', () => {
  for (const [key, path] of Object.entries(rehearsal.SOURCES)) {
    const source = read(path)
    assert.equal(source.split(rehearsal.TIMEOUT_BLOCKS[key]).length, 2, `${key} timeout block once`)
    for (const light of [false, true]) {
      if (light && !rehearsal.LIGHT_CUTS[key]) continue
      let restored = rehearsal.copyOf(key, { light })
      assert.equal(restored.split(rehearsal.REHEARSAL_TIMEOUT).length, 2, `${key} rehearsal timeout once`)
      restored = restored.replace(rehearsal.REHEARSAL_TIMEOUT, rehearsal.TIMEOUT_BLOCKS[key])
      if (light) {
        for (const cut of rehearsal.LIGHT_CUTS[key]) {
          const marker = `-- [rh30 light 사본: ${cut.label} 뺌]\n`
          assert.equal(restored.split(marker).length, 2, `${key} marker ${cut.label}`)
          restored = restored.replace(marker, rehearsal.cutSegment(source, cut, key))
        }
      }
      assert.equal(restored, source, `${key}${light ? ' light' : ''}`)
    }
  }
})

test('light 사본: M1 의 설정 잠금 줄·정책 구역·정책 VERIFY 가 없고 CHECK 교체는 그대로(5회차 minor)', () => {
  const m1 = rehearsal.copyOf('M1', { light: true })
  assert.ok(!m1.includes('LOCK TABLE public.system_settings'))
  assert.ok(!m1.includes('CREATE POLICY'))
  assert.ok(!m1.includes("FOREACH v_key IN ARRAY ARRAY['coupon_policy', 'coupon_content'] LOOP"))
  assert.ok(m1.includes('LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;'))
  assert.ok(m1.includes("CHECK (source_category = ANY (ARRAY['plan_purchase', 'admin_grant', 'system_refund', 'bonus', 'legacy_unknown', 'coupon']))"))
  const m2 = rehearsal.copyOf('M2', { light: true })
  assert.ok(!m2.includes("PRECHECK: M1 (20261230100000) not applied"))
  const d1 = rehearsal.copyOf('D1', { light: true })
  assert.ok(!/LOCK TABLE public\.system_settings|DROP POLICY|pg_policies/.test(d1))
  assert.ok(d1.includes("CHECK (source_category = ANY (ARRAY['plan_purchase', 'admin_grant', 'system_refund', 'bonus', 'legacy_unknown']))"))
  assert.equal(rehearsal.policyDropSection(),
    'DROP POLICY system_settings_coupon_policy_no_client_write ON public.system_settings;\nDROP POLICY system_settings_coupon_content_no_client_write ON public.system_settings;\n')
  for (const name of NAMES.filter((n) => n !== 'a_apply.sql')) {
    assert.ok(!/CREATE POLICY|LOCK TABLE public\.system_settings/.test(files[name]), name)
  }
})

test('파일마다 거래 머리·시간 제한·ROLLBACK, COMMIT 없음, 잠금 순서(8-1 교착 분석)', () => {
  for (const name of NAMES) {
    const sql = files[name]
    assert.match(sql, /^-- 30번 묶음 리허설: /, name)
    assert.ok(sql.includes("BEGIN;\nSET LOCAL lock_timeout = '2s';\nSET LOCAL statement_timeout = '8s';\nSET LOCAL transaction_timeout = '10s';\n"), name)
    assert.equal(sql.split("SET LOCAL transaction_timeout = '10s';").length, 2, `${name} transaction_timeout once`)
    assert.ok(!/^\s*COMMIT\s*;/m.test(sql), name)
    assert.ok(sql.trimEnd().endsWith('SELECT n, test, msg, payload FROM _rh_log ORDER BY n;\nROLLBACK;'), name)
    assert.deepEqual(rehearsal.lockStatements(sql), rehearsal.LOCK_ORDER[name], name)
    assert.ok(sql.includes(`v_expected constant text := '${rehearsal.EXPECTED_LOCKS[name]}'`), name)
    assert.ok(sql.includes("IF v_ms > 10000 THEN"), name)
  }
  // f_down: 맨 앞(임시 표·도우미보다 먼저)에서 profiles → 원천 순서로 잡는다
  const f = files['f_down.sql']
  const head = f.slice(0, f.indexOf('CREATE TEMP TABLE _rh_log'))
  assert.ok(head.endsWith('LOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE;\nLOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;\n'))
  // a·d2 의 M4 사본은 M1 사본(원천) 뒤 — '원천 → profiles'
  for (const name of ['a_apply.sql', 'd2_withdrawal.sql']) {
    const sql = files[name]
    assert.ok(sql.indexOf('-- ===== 사본: M1') < sql.indexOf('-- ===== 사본: M4'), name)
  }
  assert.deepEqual(rehearsal.EXPECTED_LOCKS, {
    'a_apply.sql': 'credit_sources:AccessExclusiveLock, profiles:ShareRowExclusiveLock, system_settings:AccessExclusiveLock',
    'b_redeem.sql': 'credit_sources:AccessExclusiveLock',
    'c_distribution.sql': 'credit_sources:AccessExclusiveLock',
    'd1_revoke_refund.sql': 'credit_sources:AccessExclusiveLock',
    'd2_withdrawal.sql': 'credit_sources:AccessExclusiveLock, profiles:ShareRowExclusiveLock',
    'e_reports.sql': 'credit_sources:AccessExclusiveLock',
    'f_down.sql': 'credit_sources:AccessExclusiveLock, profiles:AccessExclusiveLock',
  })
})

test('profiles 를 바꾸는 문장은 @test.com 조건이 있는 도우미 안에만', () => {
  assert.throws(() => rehearsal.assertTestOnlyProfileWrites('UPDATE public.profiles SET credits = 0;', 'x'), /outside a pg_temp helper/)
  assert.throws(() => rehearsal.assertTestOnlyProfileWrites(
    'CREATE FUNCTION pg_temp.bad(p uuid) RETURNS void LANGUAGE sql AS $f$ UPDATE public.profiles SET credits = 0 WHERE id = p $f$;', 'x'), /without @test.com/)
  for (const name of NAMES) {
    const authored = authoredOf(files[name])
    assert.ok(!authored.includes('CREATE OR REPLACE FUNCTION public.'), `${name}: 사본 구역을 뺐다`)
    rehearsal.assertTestOnlyProfileWrites(authored, name)
  }
  const sql = files['c_distribution.sql']
  assert.ok(sql.includes("WHERE u.email LIKE '%@test.com' AND p.withdrawn_at IS NULL AND p.is_admin IS NOT TRUE"))
  assert.ok(sql.includes('실회원 id 로 대신하지 않고 멈춘다'))
})

test('setup: 필요한 시험 계정 수, d2 의 비결제 계정 N 조건(5회차 minor (9) 대상 조건)·SAVEPOINT 재사용', () => {
  assert.match(files['b_redeem.sql'], /필요 5\)/)
  assert.match(files['c_distribution.sql'], /필요 5\)/)
  assert.match(files['d1_revoke_refund.sql'], /필요 5\)/)
  const d2 = files['d2_withdrawal.sql']
  for (const part of ["(public.member_withdrawal_facts(x.id, true) ->> 'hadPayment') = 'false'", "(public.member_withdrawal_facts(x.id, true) ->> 'fullDeleteAllowed') = 'true'",
    'NOT EXISTS (SELECT 1 FROM public.payment_orders o WHERE o.user_id = x.id)', 'NOT EXISTS (SELECT 1 FROM public.checkout_attempts a WHERE a.user_id = x.id)',
    'WHERE x.n > 1']) {
    assert.ok(d2.includes(part), part)
  }
  // 세 경우(W1 익명화·W2 완전 삭제·W3 회수 전 탈퇴)가 모두 같은 N 을 쓰고, 경우마다 RH_ISOLATE 로 되돌린다
  for (const tag of ['rh_w1', 'rh_w2', 'rh_w3']) {
    const body = d2.slice(d2.indexOf(`DO $${tag}$`), d2.indexOf(`$${tag}$;`))
    assert.ok(body.includes("RAISE EXCEPTION 'RH_ISOLATE'"), tag)
    assert.ok(body.includes('pg_temp.redeem(v_n,'), tag)
  }
  assert.ok(d2.includes("pg_temp.svc_sql(format('DELETE FROM public.ai_question_generation_runs WHERE user_id = %L::uuid', v_n))"))
  assert.ok(d2.indexOf('scrub_member_admin_events') < d2.indexOf('pg_temp.delete_test_profile(v_n)'))
})

test('8-4 경우 표의 결과 코드가 모두 들어 있고, 마이그레이션·운영 함수에 있는 이름이다', () => {
  const expectations = {
    'a_apply.sql': ['ERR permission denied', 'src_m1_down_policy'],
    'b_redeem.sql': ['FAIL COUPON_EXHAUSTED', 'FAIL COUPON_ALREADY_REDEEMED', "'ALREADY'", 'FAIL COUPON_UNAVAILABLE', 'FAIL COUPON_RATE_LIMITED',
      'FAIL COUPON_CODE_FORMAT', 'FAIL COUPON_CODE_INVALID', 'FAIL COUPON_DISABLED', 'FAIL COUPON_MEMBER_NOT_ELIGIBLE', 'FAIL COUPON_MEMBER_WITHDRAWAL_PENDING',
      "(pg_temp.js(v_r) ->> 'revoked') = 'true'"],
    'c_distribution.sql': ['ERR COUPON_CODES_NOT_ENOUGH available=2', 'FAIL COUPON_CODE_USED', "'already_other_code:true'", 'ERR COUPON_ACTOR_FORBIDDEN',
      'ERR COUPON_CODE_NOT_YOURS', 'ERR COUPON_NOT_ACTIVE', 'ERR COUPON_RESUME_OWNER_ONLY', 'ERR COUPON_ONE_PER_MEMBER_OWNER_ONLY',
      'ERR COUPON_STAFF_DAILY_LIMIT remaining=0', 'ERR COUPON_ASSIGNEE_INVALID', 'ERR COUPON_ASSIGNMENT_REVISION_CONFLICT', 'ERR COUPON_ASSIGNMENT_FORBIDDEN',
      'ERR COUPON_DISTRIBUTION_APPEND_ONLY', 'ERR COUPON_POLICY_VERSION_CONFLICT', "e.kind = 'coupon_policy_changed'", "'coupons.limits.manage'",
      "action = 'coupon_codes_reveal'", 'LEFT JOIN public.coupon_distributions d ON d.id = r.distribution_id'],
    'd1_revoke_refund.sql': ['get_point_charge_refund_eligibility', 'ERR COUPON_NOT_ACTIVE', 'ERR COUPON_REVOKE_NOT_FOUND', 'ERR MARKET_REFUND_NEEDS_OWNER',
      'FAIL ITEMS_INVALID', "a.code = 'MARKET_REFUND_SHORTFALL'", 'latest_transaction_balance', 'revokeBatchSize', "'ALREADY'"],
    'd2_withdrawal.sql': ['pg_temp.anonymize(v_n', 'pg_temp.delete_test_profile(v_n)', 'r.credit_source_id IS NULL AND r.user_id = v_n',
      'r.user_id IS NULL AND r.credit_source_id IS NULL', "(pg_temp.js(v_r) ->> 'revoked')::integer = 0"],
    'e_reports.sql': ["pg_temp.ctx_set('flow_base'", "'coupon_reissue'", "'coupon_revoke'", 'revoke_count_mismatch', 'report_credit_usage_value',
      "'sourceId'", 'pg_temp.split(', 'pg_temp.preview(', "(v_j -> 'balance' ->> 'coupon')::bigint = 0", 'charged − committed'],
    'f_down.sql': ['ERR COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS', 'ERR PRECHECK: run M2 down (20261230101000) first', "g.permission = 'coupons.view'",
      "'aa41cfbf523fc1a4f93aac37641476a9'", "'3a630c89da13d32af5bab179d550369c'", "'2fcea147de00247be1a9043335a2cd51'"],
  }
  for (const [name, parts] of Object.entries(expectations)) {
    for (const part of parts) assert.ok(files[name].includes(part), `${name}: ${part}`)
  }
  // 'ERR CODE'·'FAIL CODE' 로 기다리는 이름은 30번 파일(마이그레이션·되돌리기)이나 아래 운영 함수에 있는 이름이어야 한다(오타 방지)
  const own = Object.values(rehearsal.SOURCES).map(read).join('\n')
  const prod = ['MARKET_REFUND_NEEDS_OWNER', 'ITEMS_INVALID']
  const authored = NAMES.map((name) => authoredOf(files[name])).join('\n')
  const codes = new Set([...authored.matchAll(/'(?:ERR|FAIL) ([A-Z][A-Z_]+)/g)].map((m) => m[1]))
  assert.ok(codes.size >= 25, `codes ${codes.size}`)
  for (const code of codes) {
    if (code === 'PRECHECK') continue
    assert.ok(own.includes(code) || prod.includes(code), code)
  }
})

test('운영 행위자·표지: 실제 대표·직원 계정을 행위자로 쓰지 않고, 표지 rh30 을 쓴다', () => {
  for (const name of NAMES) {
    const sql = files[name]
    assert.ok(!/admin_role = 'owner' AND p\.withdrawn_at IS NULL ORDER BY/.test(sql), `${name}: 실제 대표 id 를 읽지 않음`)
    assert.ok(sql.includes("'rh30 리허설 쿠폰'"), name)
  }
  assert.ok(files['d1_revoke_refund.sql'].includes("'rh30 리허설 요금제'"))
  assert.ok(files['b_redeem.sql'].includes("SET LOCAL ROLE service_role;"))
})
