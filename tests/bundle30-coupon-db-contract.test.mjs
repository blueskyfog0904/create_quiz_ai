import assert from 'node:assert/strict'
import test from 'node:test'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { load } from './helpers/market-images-harness.mjs'
import { COUPON_CODE_NORMALIZE_EXAMPLES } from './helpers/coupon-code-examples.mjs'

// 30번 묶음(쿠폰, 계획 docs/plan-bundle30-coupon.md 9절 단계 1 ①~㉔): 마이그레이션 4개·되돌리기 4개의 글자 계약.
// DB 동작은 리허설(8-4 — 대표 승인 뒤 새벽)이 본다. 함수 지문은 파일에 적힌 함수 글로 pg_get_functiondef 꼴을 다시 만들어 잰다(28번 계약 시험 방식).
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const md5 = (text) => createHash('md5').update(text, 'utf8').digest('hex')
const content = load('src/lib/coupon-content.ts')

const M1 = read('supabase/migrations/20261230100000_coupon_existing_ddl_1.sql')
const M2 = read('supabase/migrations/20261230101000_coupon_core.sql')
const M3 = read('supabase/migrations/20261230102000_coupon_reports.sql')
const M4 = read('supabase/migrations/20261230103000_coupon_existing_ddl_2.sql')
const D1 = read('supabase/rollback/20261230100000_coupon_existing_ddl_1_down.sql')
const D2 = read('supabase/rollback/20261230101000_coupon_core_down.sql')
const D3 = read('supabase/rollback/20261230102000_coupon_reports_down.sql')
const D4 = read('supabase/rollback/20261230103000_coupon_existing_ddl_2_down.sql')
const M28 = read('supabase/migrations/20261228100000_market_download_period.sql')
const PLAN = read('docs/plan-bundle30-coupon.md')
const ALL_FILES = { M1, M2, M3, M4, D1, D2, D3, D4 }

// 파일의 함수 정의 → { head, body, sig, md5, definer } (머리말은 pg_get_functiondef 꼴로 적혀 있다)
function functionsOf(sql) {
  const out = {}
  const re = /^(CREATE OR REPLACE FUNCTION public\.([a-z_0-9]+)\(([^\n]*)\)\n(?: [^\n]*\n)+)AS (\$[a-z_0-9]+\$)/gm
  for (const match of sql.matchAll(re)) {
    const [whole, head, name, args, tag] = match
    const start = match.index + whole.length
    const body = sql.slice(start, sql.indexOf(tag, start))
    const types = args.trim() ? args.split(', ').map((arg) => arg.trim().slice(arg.trim().indexOf(' ') + 1)).join(',') : ''
    out[name] = { head, body, sig: `public.${name}(${types})`, md5: md5(`${head}AS $function$${body}$function$\n`), definer: head.includes('SECURITY DEFINER') }
  }
  return out
}
const F2 = functionsOf(M2)
const F3 = functionsOf(M3)
const body = (name) => (F2[name] ?? F3[name]).body
const noComments = (sql) => sql.replace(/--[^\n]*/g, '')
const indexOrFail = (text, needle, label = needle) => {
  const at = text.indexOf(needle)
  assert.ok(at >= 0, `${label} 없음`)
  return at
}
// DO 블록 하나(이름 tag)
const doBlock = (sql, tag) => {
  const open = `DO $${tag}$`
  const start = indexOrFail(sql, open)
  return sql.slice(start, sql.indexOf(`$${tag}$;`, start + open.length) + tag.length + 3)
}
// VERIFY·사전 확인 배열의 ARRAY['public.…', '<md5>', …] 줄
const md5Rows = (block) => [...block.matchAll(/ARRAY\['(public\.[a-z_0-9]+\([^']*\))', '([0-9a-f]{32})'(?:, '([a-z_]+)', '([a-z_]+)')?\]/g)]
  .map(([, sig, hash, security, acl]) => ({ sig, hash, security, acl }))

// 관리자·회원 함수(service_role 실행) / 내부 도우미·트리거(postgres 만)
const API = ['create_coupon', 'generate_coupon_codes', 'take_coupon_codes', 'set_coupon_distribution_assignee', 'cancel_coupon_code_distribution',
  'reveal_taken_coupon_codes', 'redeem_coupon', 'set_coupon_status', 'revoke_coupon_credits', 'set_coupon_policy', 'save_coupon_content',
  'get_coupon_detail', 'list_coupon_distributions', 'list_coupon_codes', 'preview_coupon_revoke']
const HELPERS = ['coupon_normalize_code', 'coupon_generate_code', 'coupon_policy_valid', 'coupon_policy_value', 'coupon_revoke_batch_size',
  'coupon_content_value', 'coupon_content_valid', 'coupon_ledger_description', 'coupon_actor_allowed', 'coupon_actor_is_owner',
  'coupon_record_attempt', 'coupon_insert_codes', 'coupon_create_existing', 'coupon_take_existing', 'coupon_revoke_existing']
const TRIGGER_FUNCTIONS = ['guard_coupon_code_mutation', 'guard_coupon_distribution_mutation', 'guard_coupon_redemption_mutation', 'guard_coupon_append_only']
const M3_NEW = ['credit_source_origin_category', 'list_coupon_lineage_sources', 'market_order_credit_origin_split']
const TABLES = ['coupons', 'coupon_code_batches', 'coupon_distributions', 'coupon_distribution_assignments', 'coupon_codes',
  'coupon_redemptions', 'coupon_revocations', 'coupon_revocation_items', 'coupon_redeem_attempts']

test('M2·M3 함수 목록과 VERIFY 지문: 파일 글로 다시 잰 지문 = VERIFY 값, 성질·실행 권한 분류가 맞음', () => {
  assert.deepEqual(Object.keys(F2).sort(), [...API, ...HELPERS, ...TRIGGER_FUNCTIONS, 'replace_admin_permission_grants'].sort())
  assert.deepEqual(Object.keys(F3).sort(), [...M3_NEW, 'report_credit_flow', 'report_market_daily'].sort())
  for (const [sql, functions, tag] of [[M2, F2, 'verify_coupon_core'], [M3, F3, 'verify_coupon_reports']]) {
    const rows = md5Rows(doBlock(sql, tag))
    assert.equal(rows.length, Object.keys(functions).length, tag)
    for (const row of rows) {
      const fn = Object.values(functions).find((f) => f.sig === row.sig)
      assert.ok(fn, row.sig)
      assert.equal(row.hash, fn.md5, `${row.sig} 지문`)
      assert.equal(row.security, fn.definer ? 'definer' : 'invoker', row.sig)
    }
  }
})

test('① 새 함수: SECURITY DEFINER(도우미·트리거·계통 도우미 예외), search_path 고정, REVOKE ALL(PUBLIC·anon·authenticated·service_role) 뒤 service_role GRANT', () => {
  const invokerAllowed = [...HELPERS, ...TRIGGER_FUNCTIONS, 'credit_source_origin_category', 'list_coupon_lineage_sources']
  for (const [name, fn] of Object.entries({ ...F2, ...F3 })) {
    assert.match(fn.head, /\n SET search_path TO 'public', 'pg_temp'\n$/, name)
    if (['replace_admin_permission_grants', 'report_credit_flow', 'report_market_daily'].includes(name)) continue
    if (!invokerAllowed.includes(name)) assert.ok(fn.definer, `${name} 은 SECURITY DEFINER`)
    if (HELPERS.includes(name) || TRIGGER_FUNCTIONS.includes(name)) assert.ok(!fn.definer, `${name} 도우미는 INVOKER(소유자만 실행)`)
  }
  for (const [sql, names, all] of [[M2, API, [...API, ...HELPERS, ...TRIGGER_FUNCTIONS]], [M3, M3_NEW, M3_NEW]]) {
    const revoke = noComments(sql).match(/REVOKE ALL ON FUNCTION([\s\S]*?)FROM PUBLIC, anon, authenticated, service_role;/)
    assert.ok(revoke)
    for (const name of all) assert.match(revoke[1], new RegExp(`public\\.${name}\\(`), `REVOKE ${name}`)
    const grant = noComments(sql).match(/GRANT EXECUTE ON FUNCTION([\s\S]*?)TO service_role;/)
    assert.ok(grant)
    const granted = [...grant[1].matchAll(/public\.([a-z_0-9]+)\(/g)].map((m) => m[1])
    assert.deepEqual(granted.sort(), [...names].sort(), '실행 권한은 관리자·회원 함수만')
  }
  // VERIFY 의 실행 권한 분류: service_role 은 관리자·회원 함수와 재정의한 기존 함수, 나머지는 internal
  for (const row of md5Rows(doBlock(M2, 'verify_coupon_core'))) {
    const name = row.sig.slice('public.'.length, row.sig.indexOf('('))
    assert.equal(row.acl, [...API, 'replace_admin_permission_grants'].includes(name) ? 'service_role' : 'internal', name)
  }
  assert.match(doBlock(M2, 'verify_coupon_core'), /'\{postgres=X\/postgres,service_role=X\/postgres\}' ELSE '\{postgres=X\/postgres\}'/)
})

test('② 새 표 9개: RLS 켬·정책 없음·REVOKE ALL, 서비스 키는 읽기만, 번호 표(coupon_codes)는 서비스 키도 없음', () => {
  const sql = noComments(M2)
  for (const table of TABLES) {
    assert.match(sql, new RegExp(`CREATE TABLE public\\.${table} \\(`), table)
    assert.match(sql, new RegExp(`ALTER TABLE public\\.${table} ENABLE ROW LEVEL SECURITY;`), table)
  }
  const revoke = sql.match(/REVOKE ALL ON TABLE([\s\S]*?)FROM PUBLIC, anon, authenticated, service_role;/)
  assert.deepEqual([...revoke[1].matchAll(/public\.([a-z_]+)/g)].map((m) => m[1]).sort(), [...TABLES].sort())
  const grant = sql.match(/GRANT SELECT ON TABLE([\s\S]*?)TO service_role;/)
  assert.deepEqual([...grant[1].matchAll(/public\.([a-z_]+)/g)].map((m) => m[1]).sort(), TABLES.filter((t) => t !== 'coupon_codes').sort())
  assert.doesNotMatch(sql, /CREATE POLICY/)
  assert.match(doBlock(M2, 'verify_coupon_core'), /v_name = 'coupon_codes' THEN '\{postgres=arwdDxtm\/postgres\}'/)
})

test('③ 분류 CHECK 6개 값(M1), 되돌리기는 5개 값', () => {
  const six = "ARRAY['plan_purchase', 'admin_grant', 'system_refund', 'bonus', 'legacy_unknown', 'coupon']"
  const five = "ARRAY['plan_purchase', 'admin_grant', 'system_refund', 'bonus', 'legacy_unknown']"
  assert.ok(noComments(M1).includes(`CHECK (source_category = ANY (${six}))`))
  assert.ok(noComments(D1).includes(`CHECK (source_category = ANY (${five}))`))
  assert.ok(doBlock(M1, 'verify_coupon_existing_ddl_1').includes("''legacy_unknown''::text, ''coupon''::text])))'"))
  assert.ok(doBlock(D1, 'verify_coupon_existing_ddl_1_down').includes("''bonus''::text, ''legacy_unknown''::text])))'"))
})

test('④ 받기의 원천 INSERT: 분류 coupon·결제 주문 없음·만료 = 받은 시각 + 유효일수(반드시 있음)', () => {
  const redeem = body('redeem_coupon')
  assert.match(redeem, /v_expires_at := v_now \+ make_interval\(days => v_coupon\.validity_days\);/)
  assert.match(redeem, /INSERT INTO public\.credit_sources \(user_id, plan_id, initial_credits, remaining_credits, status, source_category, payment_order_id, expires_at\)\n  VALUES \(p_user_id, NULL, v_coupon\.credits_per_redemption, v_coupon\.credits_per_redemption, 'active', 'coupon', NULL, v_expires_at\)/)
  assert.match(redeem, /'coupon_redemption', v_redemption_id, 'coupon_redeem:' \|\| v_redemption_id::text/)
})

test('⑤ 받기 잠금 순서: advisory(30001) → 쿠폰 행 → 번호 행 → profiles', () => {
  const redeem = body('redeem_coupon')
  const advisory = indexOrFail(redeem, 'pg_advisory_xact_lock(30001, hashtext(p_user_id::text))')
  const coupon = indexOrFail(redeem, 'FROM public.coupons c WHERE c.id = v_coupon_id FOR UPDATE')
  const code = indexOrFail(redeem, 'FROM public.coupon_codes k WHERE k.id = v_code_id FOR UPDATE')
  const profile = indexOrFail(redeem, 'FROM public.profiles p WHERE p.id = p_user_id FOR UPDATE')
  assert.ok(advisory < coupon && coupon < code && code < profile)
  assert.equal(redeem.indexOf('FOR UPDATE'), coupon + 'FROM public.coupons c WHERE c.id = v_coupon_id '.length, '첫 잠금이 쿠폰 행')
  assert.equal((redeem.match(/FOR UPDATE/g) ?? []).length, 3)
})

test('⑥ 가져가기: SKIP LOCKED 로 미배포 번호만 고르고, 조건부 UPDATE 의 바뀐 수를 확인', () => {
  const take = body('take_coupon_codes')
  assert.match(take, /WHERE k\.coupon_id = p_coupon_id AND k\.status = 'available'\n\s+ORDER BY k\.id\n\s+LIMIT p_count\n\s+FOR UPDATE SKIP LOCKED/)
  assert.match(take, /WHERE id = ANY \(v_ids\) AND status = 'available';\n  GET DIAGNOSTICS v_rows = ROW_COUNT;\n  IF v_rows <> p_count THEN/)
  assert.match(take, /RAISE EXCEPTION 'COUPON_CODES_NOT_ENOUGH available=%'/)
})

test('⑦ 회수: 재지급 자손까지·status refunded·coupon_revoke, profiles 잠근 뒤 수령 id 로 다시 읽음, 잔액 재계산 → profiles → 거래 행(같은 최종 잔액)', () => {
  const revoke = body('revoke_coupon_credits')
  assert.match(revoke, /public\.credit_source_reissued_descendants\(v_redemption\.credit_source_id\)/)
  assert.match(revoke, /SET remaining_credits = remaining_credits - v_take, status = 'refunded'/)
  const lockProfile = indexOrFail(revoke, 'PERFORM 1 FROM public.profiles p WHERE p.id = v_member.user_id FOR UPDATE;')
  const reread = indexOrFail(revoke, 'WHERE r.id = ANY (v_member.ids) AND r.revoked_at IS NULL')
  const sources = indexOrFail(revoke, 'FROM public.credit_sources s\n           WHERE s.user_id = v_member.user_id')
  const sum = indexOrFail(revoke, 'SELECT COALESCE(SUM(s.remaining_credits), 0)::integer INTO v_member_balance')
  const profileUpdate = indexOrFail(revoke, 'UPDATE public.profiles SET credits = v_member_balance WHERE id = v_member.user_id;')
  const insert = indexOrFail(revoke, 'INSERT INTO public.credit_transactions')
  assert.ok(lockProfile < reread && reread < sources && sources < sum && sum < profileUpdate && profileUpdate < insert)
  assert.match(revoke, /VALUES \(v_member\.user_id, 'refund', -v_member_tx_amounts\[i\], v_member_balance,/, 'balance_after = 회원별 최종 잔액 하나')
  assert.match(revoke, /'coupon_revoke', v_member_tx_redemptions\[i\], 'coupon_revoke:' \|\| v_revocation_id::text \|\| ':' \|\| v_member_tx_sources\[i\]::text/)
  assert.match(revoke, /WHERE r\.id = p_redemption_id AND r\.coupon_id = p_coupon_id AND r\.revoked_at IS NULL\) THEN\n    RAISE EXCEPTION 'COUPON_REVOKE_NOT_FOUND'/)
  assert.match(revoke, /IF p_redemption_id IS NULL AND v_coupon\.status = 'active' THEN\n    RAISE EXCEPTION 'COUPON_NOT_ACTIVE'/)
  // 만료분은 회수하지 않고(remaining 그대로) 미만료·active/pending_refund 만
  assert.match(revoke, /v_take := CASE WHEN NOT v_expired AND v_source\.status IN \('active', 'pending_refund'\) THEN v_source\.remaining_credits ELSE 0 END;/)
})

test('⑧ FK 정책 표(4-2 ⑧): profiles·credit_sources 를 참조하는 새 FK 는 수령 표의 두 개(SET NULL, M4)뿐', () => {
  const m2 = noComments(M2)
  assert.doesNotMatch(m2, /REFERENCES public\.profiles/)
  assert.doesNotMatch(m2, /REFERENCES public\.credit_sources/)
  const targets = [...m2.matchAll(/REFERENCES public\.([a-z_]+)/g)].map((m) => m[1])
  assert.ok(targets.length > 0 && targets.every((name) => TABLES.includes(name)), '새 표끼리만')
  const fks = [...noComments(M4).matchAll(/ADD CONSTRAINT (\w+) FOREIGN KEY \((\w+)\) REFERENCES public\.(\w+)\(id\) ON DELETE (SET NULL);/g)].map((m) => m.slice(1).join(' '))
  assert.deepEqual(fks, [
    'coupon_redemptions_credit_source_id_fkey credit_source_id credit_sources SET NULL',
    'coupon_redemptions_user_id_fkey user_id profiles SET NULL',
  ])
  assert.equal((noComments(M4).match(/REFERENCES/g) ?? []).length, 2)
  // 회수 항목 source_id 는 FK 없는 스냅샷, 행위자 열(작업 기록 방식)도 FK 없음
  assert.match(m2, /\n  source_id uuid NOT NULL,\n/)
  for (const column of ['created_by uuid NOT NULL', 'actor_id uuid NOT NULL', 'distributed_by uuid', 'voided_by uuid', 'status_changed_by uuid',
    'assignee_admin_id uuid', 'assignment_changed_by uuid', 'before_admin_id uuid', 'after_admin_id uuid']) {
    for (const line of m2.split('\n').filter((l) => l.trim().startsWith(column))) assert.doesNotMatch(line, /REFERENCES/, line)
  }
  assert.match(m2, /\n  user_id uuid,\n  credit_source_id uuid,\n/, '수령 표의 두 열은 M2 에서 FK 없이')
  assert.match(m2, /\n  user_id uuid NOT NULL,\n  created_at timestamptz NOT NULL DEFAULT now\(\),\n  result_code/, '입력 기록 user_id FK 없음')
})

test('⑨ 권한 교체 함수 = 28번 본문 + coupons.* 4개(coupons.limits.manage 포함), 되돌리기는 28번 본문 그대로(aa41cfbf)', () => {
  const base = functionsOf(M28).replace_admin_permission_grants
  assert.equal(base.md5, 'aa41cfbf523fc1a4f93aac37641476a9')
  const fn = F2.replace_admin_permission_grants
  assert.equal(fn.head, base.head)
  assert.equal(fn.body.replace("'purchase.periods.manage',\n       'coupons.view', 'coupons.distribute', 'coupons.manage', 'coupons.limits.manage'\n", "'purchase.periods.manage'\n"), base.body)
  assert.equal(functionsOf(D2).replace_admin_permission_grants.md5, 'aa41cfbf523fc1a4f93aac37641476a9')
  assert.ok(doBlock(M2, 'precheck_coupon_core').includes("ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', 'aa41cfbf523fc1a4f93aac37641476a9']"))
  // 대표만 부여·자기 부여 금지는 바탕 그대로
  assert.match(fn.body, /'ADMIN_PERMISSION_SELF_NOT_ALLOWED'/)
  assert.match(fn.body, /p\.admin_role = 'owner'\n     FOR SHARE;/)
})

// plpgsql 호출의 최상위 쉼표로 인자 나누기
function splitArgs(text) {
  const args = []
  let depth = 0
  let quote = false
  let current = ''
  for (const ch of text) {
    if (ch === "'") quote = !quote
    if (!quote && ch === '(') depth += 1
    if (!quote && ch === ')') depth -= 1
    if (!quote && depth === 0 && ch === ',') {
      args.push(current.trim())
      current = ''
      continue
    }
    current += ch
  }
  args.push(current.trim())
  return args
}
function auditCalls(sql) {
  const calls = []
  let at = sql.indexOf('record_admin_audit(')
  while (at >= 0) {
    let depth = 0
    let end = at + 'record_admin_audit'.length
    for (; end < sql.length; end += 1) {
      if (sql[end] === '(') depth += 1
      if (sql[end] === ')') { depth -= 1; if (depth === 0) break }
    }
    calls.push(sql.slice(at + 'record_admin_audit('.length, end))
    at = sql.indexOf('record_admin_audit(', end)
  }
  return calls
}

test('⑩ 작업 기록: 모든 record_admin_audit 호출이 인자 9개(마지막 NULL)·대상 id 는 ::text 또는 설정 키, details 에 번호 원문 없음', () => {
  const calls = Object.entries(F2).filter(([name]) => API.includes(name)).flatMap(([, fn]) => auditCalls(fn.body))
  assert.equal(calls.length, 10)
  const actions = []
  for (const call of calls) {
    const args = splitArgs(call)
    assert.equal(args.length, 9, call)
    assert.equal(args[8], 'NULL', call)
    assert.ok(/::text$/.test(args[3]) || ["'coupon_policy'", "'coupon_content'"].includes(args[3]), args[3])
    assert.doesNotMatch(args[7], /'code'|v_code\b|k\.code\b|\bcode\b(?!_)/, `details 에 번호 원문: ${args[7]}`)
    actions.push(args[1])
  }
  assert.deepEqual([...new Set(actions)].sort(), ["'coupon_codes_distribution_cancel'", "'coupon_codes_generate'", "'coupon_codes_reveal'", "'coupon_codes_take'",
    "'coupon_content_update'", "'coupon_create'", "'coupon_distribution_assign'", "'coupon_policy_update'", "'coupon_revoke'", "'coupon_status_change'"])
  // 가져가기·다시 보기 응답의 번호 원문은 작업 기록이 아니라 반환 값에만
  assert.match(body('take_coupon_codes'), /RETURN jsonb_build_object\('ok', true, 'distribution_id', v_distribution_id, 'codes', v_codes/)
})

// 계획 6-1 표 14개(바꾸는 report_credit_flow 는 M3 사전 확인) + 그 아래 목록 + 5-0 잠금 순서 (나) + 8-2 나머지 + 5회차 minor(apply_payapp_feedback)
const SAME_REQUIRED = [
  'complete_manual_point_charge_refund', 'credit_source_paid_root', 'finalize_kakaopay_payment', 'get_manual_refund_recovery_preview',
  'get_point_charge_refund_eligibility', 'grant_admin_credits', 'market_refund_allocate', 'market_refund_settle', 'member_refund_deadlines',
  'member_withdrawal_facts', 'payapp_fulfill_order_internal', 'report_credit_usage_value', 'revoke_admin_credits',
  'consume_credits', 'checkout_market_selection', 'settle_market_refund_by_owner', 'approve_market_refund', 'refund_credits', 'anonymize_member',
  'guard_withdrawn_member_credit_source', 'get_credit_balance_snapshot', 'admin_exception_market_refund', 'approve_market_partial_refund',
  'guard_market_refund_reissued_sources_mutation',
  'request_point_charge_refund', 'claim_point_charge_refund', 'reject_point_charge_refund', 'resolve_payment_order_review', 'point_charge_hold_reissued',
  'finalize_point_charge_refund', 'process_payapp_cancellation', 'quarantine_external_provider_cancellation', 'quarantine_kakaopay_partial_cancellation',
  'quarantine_payapp_partial_cancellation',
  'point_charge_cash_value', 'add_withdrawn_member_event', 'record_admin_audit', 'member_active_suspension', 'credit_source_reissued_descendants',
  'point_charge_refund_days', 'point_charge_refund_deadline', 'market_refund_deadline', 'retry_payapp_fulfillment', 'keep_admin_owner',
  'apply_payapp_feedback',
]

test('⑪ 사전 확인: 그대로여야 하는 지문 배열 ⊇ 6-1·목록·(나)·8-2, 지문은 계획서 값, 새 함수는 이름별 pg_proc 건수 0', () => {
  const precheck = doBlock(M2, 'precheck_coupon_core')
  const same = md5Rows(precheck.slice(precheck.indexOf('v_same text[][]'), precheck.indexOf('v_con text[][]')))
  const names = same.map((row) => row.sig.slice('public.'.length, row.sig.indexOf('(')))
  for (const name of SAME_REQUIRED) assert.ok(names.includes(name), `그대로여야 하는 함수 ${name}`)
  for (const row of same) {
    if (row.sig.startsWith('public.apply_payapp_feedback(')) assert.equal(row.hash, '1859412411fc132dacfae4ca7a89eba4', '5회차 minor 지문')
    else assert.ok(PLAN.includes(row.hash) || PLAN.includes(row.hash.slice(0, 8)), `계획서에 없는 지문 ${row.sig}`)
  }
  // 새 함수는 이름별 건수(to_regprocedure 만 쓰지 않음 — 오버로드까지)
  assert.match(precheck, /SELECT count\(\*\) FROM pg_proc p JOIN pg_namespace n ON n\.oid = p\.pronamespace WHERE n\.nspname = 'public' AND p\.proname = v_name\) <> 0/)
  const listed = precheck.match(/v_new_fn text\[\] := ARRAY\[([\s\S]*?)\];/)[1]
  for (const name of [...API, ...HELPERS, ...TRIGGER_FUNCTIONS, ...M3_NEW]) assert.ok(listed.includes(`'${name}'`), `없어야 하는 함수 ${name}`)
  for (const check of ["s.key IN ('coupon_policy', 'coupon_content')", "s.source_category = 'coupon'", "g.permission LIKE 'coupons.%'",
    "e.kind = 'coupon_policy_changed'", "'credit_consumption:c,credit_transactions:n,market_refund_reissued_sources:c,payment_history:n,payment_orders:r,refund_requests:c'"]) {
    assert.ok(precheck.includes(check), check)
  }
  // M3 사전 확인: 바꾸는 두 보고 함수의 바탕 지문
  const m3 = doBlock(M3, 'precheck_coupon_reports')
  assert.ok(m3.includes("'3a630c89da13d32af5bab179d550369c'") && m3.includes("'2fcea147de00247be1a9043335a2cd51'"))
})

test('⑫ 시간 제한: M1·M4·M1 down·M4 down 은 lock 2s·statement 5s·transaction 10s, M2·M3 은 lock 3s·statement 60s. 정책은 M1 에만', () => {
  for (const sql of [M1, M4, D1, D4]) {
    assert.match(sql, /\nSET LOCAL lock_timeout = '2s';\nSET LOCAL statement_timeout = '5s';\nSET LOCAL transaction_timeout = '10s';\n/)
  }
  for (const sql of [M2, M3, D2, D3]) {
    assert.match(sql, /\nSET LOCAL lock_timeout = '3s';\nSET LOCAL statement_timeout = '60s';\n/)
    assert.doesNotMatch(noComments(sql), /LOCK TABLE/)
  }
  assert.equal((noComments(M1).match(/CREATE POLICY/g) ?? []).length, 2)
  assert.match(noComments(M1), /CREATE POLICY system_settings_coupon_policy_no_client_write\n  ON public\.system_settings\n  AS RESTRICTIVE\n  FOR UPDATE\n  USING \(key <> 'coupon_policy'\)\n  WITH CHECK \(key <> 'coupon_policy'\);/)
  assert.match(noComments(M1), /CREATE POLICY system_settings_coupon_content_no_client_write\n  ON public\.system_settings\n  AS RESTRICTIVE\n  FOR UPDATE\n  USING \(key <> 'coupon_content'\)\n  WITH CHECK \(key <> 'coupon_content'\);/)
  assert.doesNotMatch(noComments(M2), /CREATE POLICY|ALTER TABLE public\.system_settings/)
})

test('⑬ 직원 제한: 회원당 1번 끄기는 대표만, 공용 만들기·가져가기는 행위자 advisory(30002) 뒤 하루 합, 번호 추가는 세지 않음, 설정 FOR SHARE 가 먼저', () => {
  const create = body('create_coupon')
  assert.match(create, /IF NOT v_is_owner AND NOT v_one_per_member THEN\n    RAISE EXCEPTION 'COUPON_ONE_PER_MEMBER_OWNER_ONLY';/)
  const dailySum = /SELECT COALESCE\(sum\(a\.amount\), 0\) INTO v_used\n\s+FROM public\.admin_audit_log a\n\s+WHERE a\.actor_id = p_actor\n\s+AND \(\(a\.action = 'coupon_create' AND a\.details ->> 'kind' = 'shared'\) OR a\.action = 'coupon_codes_take'\)\n\s+AND a\.created_at >= \(date_trunc\('day', now\(\) AT TIME ZONE 'Asia\/Seoul'\) AT TIME ZONE 'Asia\/Seoul'\);/
  for (const name of ['create_coupon', 'take_coupon_codes']) {
    const text = body(name)
    assert.match(text, /PERFORM pg_advisory_xact_lock\(30002, hashtext\(p_actor::text\)\);/, name)
    assert.match(text, dailySum, name)
    assert.match(text, /RAISE EXCEPTION 'COUPON_STAFF_DAILY_LIMIT remaining=%', GREATEST\(v_limit - v_used, 0\);/, name)
  }
  assert.match(create, /IF NOT v_is_owner AND p_kind = 'shared' THEN\n    PERFORM pg_advisory_xact_lock\(30002/)
  assert.match(create, /'kind', p_kind/, '작업 기록 details 에 kind')
  const take = body('take_coupon_codes')
  assert.match(take, /v_amount := v_coupon\.credits_per_redemption::bigint \* p_count;/)
  assert.match(take, /'coupon_codes_take', 'coupon', p_coupon_id::text, NULL, v_amount::integer, NULL,/)
  assert.doesNotMatch(body('generate_coupon_codes'), /pg_advisory_xact_lock/)
  assert.match(body('redeem_coupon'), /pg_advisory_xact_lock\(30001,/)
  for (const sql of Object.values(ALL_FILES)) assert.doesNotMatch(sql, /hashtext\('coupon_/)
  for (const name of ['create_coupon', 'generate_coupon_codes', 'take_coupon_codes']) {
    const text = body(name)
    const share = indexOrFail(text, "FROM public.system_settings s WHERE s.key = 'coupon_policy' FOR SHARE", name)
    const couponLock = text.indexOf('FROM public.coupons c WHERE c.id = p_coupon_id FOR UPDATE')
    const advisory = text.indexOf('pg_advisory_xact_lock(30002')
    if (advisory >= 0) assert.ok(share < advisory, name)
    if (couponLock >= 0) assert.ok(share < couponLock && (advisory < 0 || advisory < couponLock), name)
  }
})

test('⑭ 멱등 키 재조회: 가져가기·번호 추가·회수는 쿠폰 행 FOR UPDATE 뒤, 만들기는 설정 FOR SHARE·advisory 뒤 + unique_violation 블록', () => {
  const after = (name, lock, lookup) => {
    const text = body(name)
    const at = indexOrFail(text, lock, `${name} ${lock}`)
    assert.ok(text.indexOf(lookup, at) > at, `${name}: ${lookup} 재조회`)
  }
  after('take_coupon_codes', 'FROM public.coupons c WHERE c.id = p_coupon_id FOR UPDATE', 'public.coupon_take_existing(')
  after('generate_coupon_codes', 'FROM public.coupons c WHERE c.id = p_coupon_id FOR UPDATE', 'WHERE b.operation_key = v_key')
  after('revoke_coupon_credits', 'FROM public.coupons c WHERE c.id = p_coupon_id FOR UPDATE', 'public.coupon_revoke_existing(')
  after('create_coupon', 'PERFORM pg_advisory_xact_lock(30002', 'public.coupon_create_existing(')
  after('create_coupon', "s.key = 'coupon_policy' FOR SHARE", 'public.coupon_create_existing(')
  // 5회차 minor 5-1: coupons INSERT 만 unique_violation 블록으로 감싸고, 번호·묶음·작업 기록은 그 뒤
  const create = body('create_coupon')
  const block = create.match(/  BEGIN\n    INSERT INTO public\.coupons [\s\S]*?  EXCEPTION WHEN unique_violation THEN\n([\s\S]*?)  END;\n/)
  assert.ok(block, 'unique_violation 블록')
  assert.match(block[1], /public\.coupon_create_existing\(/)
  assert.ok(create.indexOf('coupon_insert_codes') > create.indexOf('EXCEPTION WHEN unique_violation'))
  assert.ok(create.indexOf('record_admin_audit') > create.indexOf('EXCEPTION WHEN unique_violation'))
})

test('⑮ 만료 상한: validity_days CHECK 1~300, 설정 검사가 충전 환불 일수 + 1 < 365, 유출 대응·읽기 함수는 설정 검사에 묶이지 않음', () => {
  assert.match(M2, /CONSTRAINT coupons_validity_days_check CHECK \(validity_days BETWEEN 1 AND 300\)/)
  const valid = body('coupon_policy_valid')
  assert.match(valid, /\(p_value ->> 'maxValidityDays'\)::numeric \+ COALESCE\(public\.point_charge_refund_days\(\), 7\) \+ 1 < 365/)
  assert.match(valid, /\(p_value ->> 'maxValidityDays'\)::numeric <= 300/)
  for (const name of ['set_coupon_status', 'revoke_coupon_credits', 'cancel_coupon_code_distribution', 'reveal_taken_coupon_codes',
    'get_coupon_detail', 'list_coupon_distributions', 'list_coupon_codes', 'preview_coupon_revoke', 'set_coupon_distribution_assignee']) {
    assert.doesNotMatch(body(name), /coupon_policy_value\(/, name)
  }
  assert.match(body('revoke_coupon_credits'), /v_batch := public\.coupon_revoke_batch_size\(\);/)
  assert.match(body('preview_coupon_revoke'), /public\.coupon_revoke_batch_size\(\)/)
  assert.match(body('redeem_coupon'), /EXCEPTION WHEN raise_exception THEN\n    IF SQLERRM = 'COUPON_POLICY_INVALID' THEN\n      RETURN jsonb_build_object\('ok', false, 'code', 'COUPON_DISABLED'\);/)
  for (const name of ['create_coupon', 'generate_coupon_codes', 'take_coupon_codes']) assert.match(body(name), /v_policy := public\.coupon_policy_value\(\);/, name)
})

test('⑯ 입력 기록 시퀀스도 REVOKE(운영 기본 권한이 anon·authenticated 에 rwU 를 줌)', () => {
  assert.match(noComments(M2), /REVOKE ALL ON SEQUENCE public\.coupon_redeem_attempts_id_seq FROM PUBLIC, anon, authenticated, service_role;/)
  assert.match(doBlock(M2, 'verify_coupon_core'), /coupon_redeem_attempts_id_seq'::regclass\) IS DISTINCT FROM '\{postgres=rwU\/postgres\}'/)
})

test('⑰ 잠금 순서 문자열: M1·M1 down 은 원천 → 설정, M4 는 원천 → profiles(FK 도), M4 down 은 profiles → 원천', () => {
  for (const sql of [M1, D1]) {
    const text = noComments(sql)
    assert.ok(indexOrFail(text, 'LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;') < indexOrFail(text, 'LOCK TABLE public.system_settings IN ACCESS EXCLUSIVE MODE;'))
  }
  const m4 = noComments(M4)
  assert.ok(indexOrFail(m4, 'LOCK TABLE public.credit_sources IN SHARE ROW EXCLUSIVE MODE;') < indexOrFail(m4, 'LOCK TABLE public.profiles IN SHARE ROW EXCLUSIVE MODE;'))
  assert.ok(indexOrFail(m4, 'REFERENCES public.credit_sources(id)') < indexOrFail(m4, 'REFERENCES public.profiles(id)'))
  const d4 = noComments(D4)
  assert.ok(indexOrFail(d4, 'LOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE;') < indexOrFail(d4, 'LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;'))
  assert.ok(indexOrFail(d4, 'DROP CONSTRAINT coupon_redemptions_user_id_fkey') < indexOrFail(d4, 'DROP CONSTRAINT coupon_redemptions_credit_source_id_fkey'))
})

test('⑱ 받기 판정 순서(번호 상태 → 같은 공용 번호 → 쿠폰 상태 → 소진 → 같은 쿠폰의 다른 번호), counted CHECK, 탈퇴 요청 대기, 가져가기·다시 보기·재개 규칙', () => {
  const redeem = body('redeem_coupon')
  const order = ["'not_distributed', v_coupon.id", "IF v_coupon.kind = 'shared'\n     AND EXISTS", "'paused', v_coupon.id", "'exhausted', v_coupon.id", "'already_other_code', v_coupon.id"]
    .map((needle) => indexOrFail(redeem, needle))
  assert.deepEqual([...order].sort((a, b) => a - b), order)
  // 자기 번호 재입력·같은 공용 번호 재입력은 기록하지 않는다
  assert.match(redeem, /IF v_owner = p_user_id THEN\n      RETURN jsonb_build_object\('ok', false, 'code', 'COUPON_ALREADY_REDEEMED'\);/)
  assert.match(redeem, /AND EXISTS \(SELECT 1 FROM public\.coupon_redemptions r WHERE r\.coupon_id = v_coupon\.id AND r\.user_id = p_user_id\) THEN\n    RETURN jsonb_build_object\('ok', false, 'code', 'COUPON_ALREADY_REDEEMED'\);/)
  const counted = "('format', 'not_found', 'not_distributed', 'void', 'used', 'already_other_code')"
  assert.ok(M2.includes(`CHECK (counted = (reason IN ${counted}))`))
  assert.ok(body('coupon_record_attempt').includes(`p_reason IN ${counted}`))
  assert.match(redeem, /FROM public\.member_withdrawal_requests w WHERE w\.user_id = p_user_id AND w\.status = 'pending'\) THEN\n    RETURN jsonb_build_object\('ok', false, 'code', 'COUPON_MEMBER_WITHDRAWAL_PENDING'\);/)
  // 5회차 minor 5-6 10번: 잠근 뒤 회원이 없으면 결과(세지 않음)
  assert.match(redeem, /WHERE p\.id = p_user_id FOR UPDATE;\n  IF NOT FOUND OR v_withdrawn_at IS NOT NULL THEN\n    RETURN jsonb_build_object\('ok', false, 'code', 'COUPON_MEMBER_NOT_ELIGIBLE'\);/)
  // 5회차 minor 5-6 15번: 원장 설명은 문구가 없으면 NULL(지급은 그대로)
  assert.match(body('coupon_ledger_description'), /SELECT CASE WHEN jsonb_typeof\(c\.value -> 'ledger' -> p_key\) = 'string'/)
  assert.doesNotMatch(body('coupon_ledger_description'), /RAISE/)
  const take = body('take_coupon_codes')
  assert.match(take, /IF v_coupon\.status <> 'active' OR \(v_coupon\.redeem_ends_at IS NOT NULL AND v_coupon\.redeem_ends_at <= now\(\)\) THEN\n    RAISE EXCEPTION 'COUPON_NOT_ACTIVE';/)
  assert.doesNotMatch(body('coupon_take_existing'), /'codes'/, '멱등 재요청 응답에 번호 원문 없음')
  assert.match(body('reveal_taken_coupon_codes'), /k\.status = 'distributed' AND k\.distributed_by = p_actor/)
  assert.match(body('set_coupon_status'), /IF p_action = 'resume' AND NOT public\.coupon_actor_is_owner\(p_actor\)\n     AND v_coupon\.status_changed_by IS NOT NULL AND public\.coupon_actor_is_owner\(v_coupon\.status_changed_by\) THEN\n    RAISE EXCEPTION 'COUPON_RESUME_OWNER_ONLY';/)
})

test('⑲ 회수: 수령 id 목록(= ANY)으로 다시 읽고, 반환에 회원별 회수량(0 인 회원 제외)', () => {
  const revoke = body('revoke_coupon_credits')
  assert.match(revoke, /WHERE r\.id = ANY \(v_member\.ids\) AND r\.revoked_at IS NULL/)
  assert.match(revoke, /IF v_member_revoked > 0 THEN\n        v_affected := v_affected \|\| jsonb_build_array\(jsonb_build_object\('userId', v_member\.user_id, 'revoked', v_member_revoked\)\);/)
  assert.match(revoke, /'affected', v_affected\);/)
  assert.match(body('coupon_revoke_existing'), /HAVING sum\(d\.revoked_credits\) > 0/)
})

test('⑳ 원천 id 식은 두 키(source_id·sourceId), 끊긴 연결은 마지막으로 찾은 원천의 분류', () => {
  const sourceExpression = "NULLIF(COALESCE(e ->> 'source_id', e ->> 'sourceId'), '')::uuid"
  assert.ok(body('report_market_daily').includes(sourceExpression))
  assert.ok(body('market_order_credit_origin_split').includes(sourceExpression))
  const origin = body('credit_source_origin_category')
  assert.match(origin, /SELECT s\.source_category INTO v_category FROM public\.credit_sources s WHERE s\.id = p_source_id;\n  IF NOT FOUND THEN\n    RETURN NULL;/)
  assert.match(origin, /SELECT s\.source_category INTO v_parent_category FROM public\.credit_sources s WHERE s\.id = v_parent;\n    EXIT WHEN NOT FOUND;\n    v_category := v_parent_category;/)
  assert.match(origin, /WHILE v_depth < 20 LOOP/)
  // 6-6: 연결 없는 system_refund 는 otherFree(5회차 minor), 원천이 없으면 unknown
  assert.match(body('market_order_credit_origin_split'), /CASE WHEN k\.category IS NULL THEN 'unknown' WHEN k\.category = 'plan_purchase' THEN 'paid'\n\s+WHEN k\.category = 'coupon' THEN 'coupon' ELSE 'otherFree' END AS bucket/)
  // 대시보드 환불 couponC 는 복구 + 재지급(미지급 제외)
  assert.match(body('report_market_daily'), /COALESCE\(\(x ->> 'restored'\)::integer, 0\) \+ COALESCE\(\(x ->> 'reissued'\)::integer, 0\)/)
  assert.doesNotMatch(body('report_market_daily'), /unrecovered/)
})

test('㉑ M1·M4·down 파일 순서: 시간 제한 → 사전 확인 → LOCK → 재확인 → DDL → VERIFY, down 은 바꾸기 전에 새 지문 확인(4-1 순서도 같음)', () => {
  const order = (sql, tag, ddl) => {
    const text = noComments(sql)
    const points = [text.indexOf('SET LOCAL lock_timeout'), text.indexOf(`DO $precheck_${tag}$`), text.indexOf('LOCK TABLE'),
      text.indexOf(`DO $recheck_${tag}$`), text.indexOf(ddl), text.indexOf(`DO $verify_${tag}$`)]
    assert.ok(points.every((p) => p >= 0), tag)
    assert.deepEqual([...points].sort((a, b) => a - b), points, tag)
  }
  order(M1, 'coupon_existing_ddl_1', 'ALTER TABLE public.credit_sources')
  order(M4, 'coupon_existing_ddl_2', 'ALTER TABLE public.coupon_redemptions')
  order(D1, 'coupon_existing_ddl_1_down', 'ALTER TABLE public.credit_sources')
  order(D4, 'coupon_existing_ddl_2_down', 'ALTER TABLE public.coupon_redemptions')
  // M2·M3 down: 사전 확인이 모든 바꾸기 앞, 지문 = 이 묶음이 만든 값
  for (const [sql, tag, made] of [[D2, 'precheck_coupon_core_down', F2], [D3, 'precheck_coupon_reports_down', F3]]) {
    const precheck = doBlock(sql, tag)
    const end = sql.indexOf(precheck) + precheck.length
    assert.ok(noComments(sql.slice(0, sql.indexOf(precheck))).search(/CREATE OR REPLACE|DROP |DELETE /) < 0, tag)
    assert.ok(sql.indexOf('CREATE OR REPLACE') > end || sql.indexOf('CREATE OR REPLACE') < 0)
    const rows = md5Rows(precheck)
    assert.equal(rows.length, Object.keys(made).length, tag)
    for (const row of rows) assert.equal(row.hash, Object.values(made).find((f) => f.sig === row.sig)?.md5, row.sig)
  }
  // M3 down 이 되돌리는 정의 = 바탕 운영 지문
  const base = functionsOf(D3)
  assert.equal(base.report_credit_flow.md5, '3a630c89da13d32af5bab179d550369c')
  assert.equal(base.report_market_daily.md5, '2fcea147de00247be1a9043335a2cd51')
  // M4 down 사전 확인은 M4 가 만든 FK 그대로인지, M2 down 은 M4 FK 가 이미 없는지(5회차 minor)·지급 0건
  assert.ok(doBlock(D4, 'precheck_coupon_existing_ddl_2_down').includes("'coupon_redemptions_credit_source_id_fkey:credit_sources:credit_source_id:n:true,'"))
  const d2 = doBlock(D2, 'precheck_coupon_core_down')
  assert.match(d2, /RAISE EXCEPTION 'COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS'/)
  assert.match(d2, /RAISE EXCEPTION 'PRECHECK: run M4 down \(20261230103000\) first'/)
  assert.match(doBlock(D1, 'precheck_coupon_existing_ddl_1_down'), /RAISE EXCEPTION 'COUPON_DOWN_BLOCKED_HAS_COUPON_SOURCES'/)
  // M2 down 은 coupons.* 권한 행·관리자 알림을 지우지 않는다
  const d2Statements = noComments(D2).replace(/AS (\$fn_[a-z_0-9]+\$)[\s\S]*?\1;/g, '')
  assert.doesNotMatch(d2Statements, /DELETE FROM public\.(admin_permission_grants|admin_events|admin_audit_log)/)
  // 서로 참조하는 FK 를 먼저 끊고, 배정 이력을 배포보다 먼저 지운다
  const d2text = noComments(D2)
  assert.ok(d2text.indexOf('DROP CONSTRAINT coupon_codes_redemption_id_fkey') < d2text.indexOf('DROP TABLE'))
  assert.ok(d2text.indexOf('DROP TABLE public.coupon_distribution_assignments;') < d2text.indexOf('DROP TABLE public.coupon_distributions;'))
})

test('㉒ 마이그레이션·되돌리기 파일에 거래 줄·이력 표 쓰기가 없음(실행용 사본에서만 붙인다)', () => {
  for (const [name, sql] of Object.entries(ALL_FILES)) {
    assert.doesNotMatch(sql, /^\s*(BEGIN|COMMIT|ROLLBACK)\s*;\s*$/m, name)
    assert.doesNotMatch(sql, /INSERT INTO supabase_migrations/i, name)
    assert.match(sql, /이력 표\(supabase_migrations\.schema_migrations\)/, name)
  }
})

test('㉓ 담당 배정(6판): 배정 CHECK·트리거, 이력 추가 전용·UNIQUE, 가져가기 인자·멱등, 배정 변경은 배포 행만 잠금, 배정은 권한·셈에 끼지 않음', () => {
  for (const check of [
    'CONSTRAINT coupon_distributions_assignee_login_check CHECK ((assignee_admin_id IS NULL) = (assignee_admin_login IS NULL))',
    'CONSTRAINT coupon_distributions_assignee_one_check CHECK (NOT (assignee_admin_id IS NOT NULL AND assignee_name IS NOT NULL))',
    "OR (char_length(assignee_name) BETWEEN 1 AND 40 AND assignee_name = btrim(assignee_name) AND assignee_name !~ '[[:cntrl:]]')),",
    'CONSTRAINT coupon_distributions_assignment_change_check CHECK ((assignment_revision = 0) = (assignment_changed_at IS NULL)',
    'CONSTRAINT coupon_distribution_assignments_revision_key UNIQUE (distribution_id, revision)',
  ]) assert.ok(M2.includes(check), check)
  const guard = body('guard_coupon_distribution_mutation')
  assert.match(guard, /IF TG_OP = 'DELETE' THEN\n    RAISE EXCEPTION 'COUPON_DISTRIBUTION_APPEND_ONLY';/)
  for (const column of ['actor_id', 'actor_login', 'count', 'note', 'operation_key', 'audit_id', 'created_at', 'coupon_id']) {
    assert.ok(guard.includes(`NEW.${column} IS DISTINCT FROM OLD.${column}`), column)
  }
  assert.match(guard, /NEW\.assignment_revision IS DISTINCT FROM OLD\.assignment_revision \+ 1/)
  assert.match(M2, /CREATE TRIGGER coupon_distribution_assignments_append_only BEFORE UPDATE OR DELETE ON public\.coupon_distribution_assignments/)
  assert.ok(F2.take_coupon_codes.head.includes('p_assignee_admin_id uuid, p_assignee_name text'))
  assert.match(body('coupon_take_existing'), /v_first_admin_id IS DISTINCT FROM p_assignee_admin_id OR v_first_name IS DISTINCT FROM p_assignee_name/)
  const assign = body('set_coupon_distribution_assignee')
  assert.equal((assign.match(/FOR UPDATE/g) ?? []).length, 1)
  assert.match(assign, /FROM public\.coupon_distributions d WHERE d\.id = p_distribution_id FOR UPDATE;/)
  assert.doesNotMatch(assign, /FOR SHARE|pg_advisory/)
  assert.match(assign, /IF NOT \(\(v_distribution\.actor_id = p_actor AND public\.coupon_actor_allowed\(p_actor, 'coupons\.distribute'\)\)\n\s+OR public\.coupon_actor_allowed\(p_actor, 'coupons\.manage'\)\) THEN\n    RAISE EXCEPTION 'COUPON_ASSIGNMENT_FORBIDDEN';/)
  assert.match(assign, /'already', true/)
  assert.match(assign, /RAISE EXCEPTION 'COUPON_ASSIGNMENT_REVISION_CONFLICT revision=%'/)
  assert.match(assign, /INSERT INTO public\.coupon_distribution_assignments/)
  assert.match(assign, /'coupon_distribution_assign', 'coupon', v_distribution\.coupon_id::text, NULL, NULL, v_reason,/)
  // 배정은 다시 보기·배포 취소·하루 합에 끼지 않는다
  for (const name of ['reveal_taken_coupon_codes', 'cancel_coupon_code_distribution']) assert.doesNotMatch(body(name), /assignee/, name)
  for (const name of ['create_coupon', 'take_coupon_codes']) {
    const text = body(name)
    const sum = text.slice(text.indexOf('SELECT COALESCE(sum(a.amount), 0) INTO v_used'), text.indexOf('RAISE EXCEPTION \'COUPON_STAFF_DAILY_LIMIT'))
    assert.ok(sum.length > 0 && !sum.includes('assignee'), name)
  }
  // 담당 계정은 활성 관리자만(잠그지 않고 읽음), 이름은 1~40자
  for (const name of ['take_coupon_codes', 'set_coupon_distribution_assignee']) {
    assert.match(body(name), /WHERE p\.id = p_assignee_admin_id AND p\.is_admin IS TRUE AND p\.withdrawn_at IS NULL;\n    IF NOT FOUND THEN\n      RAISE EXCEPTION 'COUPON_ASSIGNEE_INVALID';/, name)
    assert.match(body(name), /char_length\(v_assignee_name\) > 40/, name)
  }
})

test('㉔ 상한 설정 권한(6판): coupons.limits.manage 판정·판 번호·전후 작업 기록, 직원이면 대표 알림, 문구 저장은 그대로 coupons.manage', () => {
  const policy = body('set_coupon_policy')
  assert.match(policy, /IF NOT public\.coupon_actor_allowed\(p_actor, 'coupons\.limits\.manage'\) THEN\n    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';/)
  assert.doesNotMatch(policy, /admin_role = 'owner'/, '대표 전용 조건만 있지 않음')
  assert.match(policy, /FROM public\.system_settings s WHERE s\.key = 'coupon_policy' FOR UPDATE;/)
  assert.match(policy, /RAISE EXCEPTION 'COUPON_POLICY_VERSION_CONFLICT version=%'/)
  assert.match(policy, /'coupon_policy_update', 'system_setting', 'coupon_policy', NULL, NULL, v_reason,\n\s+jsonb_build_object\('before', v_before, 'after', v_after, 'changed_keys', to_jsonb\(v_changed\),\n\s+'actor_role'/)
  const alert = indexOrFail(policy, 'INSERT INTO public.admin_events')
  assert.ok(policy.lastIndexOf('IF NOT v_is_owner THEN', alert) > policy.indexOf('record_admin_audit'), '대표가 아닐 때만 알림')
  assert.match(policy, /VALUES \('coupon_policy_changed', 'warning', '쿠폰 상한 설정 변경\(직원\)',[\s\S]*?'\/admin\/coupons\/settings', 'system_settings', NULL, 'owner', 'coupon_policy:' \|\| v_audit_id::text\);/)
  assert.doesNotMatch(policy, /EXCEPTION WHEN/, '알림을 못 남기면 변경도 롤백(잡지 않음)')
  assert.match(body('save_coupon_content'), /IF NOT public\.coupon_actor_allowed\(p_actor, 'coupons\.manage'\) THEN/)
  const allowed = body('coupon_actor_allowed')
  assert.match(allowed, /WHEN 'coupons\.view' THEN ARRAY\['coupons\.view', 'members\.view'\]/)
  for (const key of ['distribute', 'manage', 'limits.manage']) {
    assert.ok(allowed.includes(`WHEN 'coupons.${key}' THEN ARRAY['coupons.${key}', 'members.view', 'coupons.view']`), key)
  }
  assert.match(allowed, /WHERE p\.id = p_actor AND p\.is_admin IS TRUE AND p\.withdrawn_at IS NULL;/, '탈퇴 관리자 거부')
})

test('번호 정규화(DB) = 코드 정규화: 같은 예시 표', () => {
  const sql = body('coupon_normalize_code')
  const klass = sql.match(/regexp_replace\(p_input, '(\[[^']+\])', '', 'g'\)/)[1]
  const jsClass = klass.replace(/\\u([0-9a-f]{4})/g, (_, hex) => `\\u${hex}`)
  const strip = new RegExp(jsClass, 'gu')
  assert.match(sql, /'abcdefghijklmnopqrstuvwxyz', 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'/)
  const pattern = new RegExp(sql.match(/v\.value ~ '([^']+)'/)[1])
  const normalize = (input) => {
    const value = input.replace(strip, '').replace(/[a-z]/g, (letter) => letter.toUpperCase())
    return pattern.test(value) ? value : null
  }
  for (const [input, expected, label] of COUPON_CODE_NORMALIZE_EXAMPLES) assert.equal(normalize(input), expected, label)
  // 번호 표 CHECK·생성 글자도 같은 30자
  assert.ok(M2.includes("CHECK (code ~ '^[23456789ABCDEFGHJKMNPQRSTVWXYZ]{12}$')"))
  assert.match(body('coupon_generate_code'), /v_alphabet constant text := '23456789ABCDEFGHJKMNPQRSTVWXYZ';/)
  assert.match(body('coupon_generate_code'), /IF v_byte < 240 AND/)
})

test('설정 2키: 상한 기본값 = 계획 4-4(redeemEnabled false), 문구 검사 규칙 = 코드(키 목록·자리표시·300자)', () => {
  const planPolicy = JSON.parse(PLAN.slice(PLAN.indexOf('**`coupon_policy`**')).match(/```json\n([\s\S]*?)```/)[1])
  const value = JSON.parse(M2.match(/'coupon_policy',\n  '(\{[^']*\})'::jsonb/)[1])
  assert.deepEqual(value, planPolicy)
  assert.equal(value.redeemEnabled, false)
  const valid = body('coupon_content_valid')
  const list = (name) => [...valid.match(new RegExp(`${name} constant text\\[\\] := ARRAY\\[([\\s\\S]*?)\\];`))[1].matchAll(/'([^']+)'/g)].map((m) => m[1])
  for (const group of ['member', 'ledger', 'admin', 'errors']) assert.deepEqual(list(`v_${group}`), [...content.COUPON_CONTENT_KEYS[group]], group)
  assert.deepEqual(JSON.parse(valid.match(/v_placeholders constant jsonb := '([^']+)';/)[1]), content.COUPON_CONTENT_ALLOWED_PLACEHOLDERS)
  assert.match(valid, /char_length\(v_trimmed\) > 300/)
  assert.equal(content.COUPON_CONTENT_MAX_LENGTH, 300)
  // 회원 결과 코드(받기 반환) = 코드의 결과 코드 목록
  const returned = [...new Set([...body('redeem_coupon').matchAll(/'code', '(COUPON_[A-Z_]+)'/g)].map((m) => m[1]))].sort()
  assert.deepEqual(returned, [...content.COUPON_REDEEM_RESULT_CODES].sort())
})

test('예외 이름: 계획 5-0 관리자 예외 이름을 모두 쓰고(COUPON_SELF_TARGET 은 쓸 곳 없음 — 구현 기록), 그 밖에는 보호 트리거·down 이름만', () => {
  const planNames = PLAN.slice(PLAN.indexOf('- **예외 이름**'), PLAN.indexOf('- **회원 결과 코드**')).match(/COUPON_[A-Z_]+/g)
  const raised = new Set([...noComments(M2 + M3).matchAll(/RAISE EXCEPTION '(COUPON_[A-Z_]+)/g)].map((m) => m[1]))
  for (const name of planNames) {
    if (name === 'COUPON_SELF_TARGET') continue
    assert.ok(raised.has(name), name)
  }
  const extra = [...raised].filter((name) => !planNames.includes(name)).sort()
  assert.deepEqual(extra, ['COUPON_APPEND_ONLY', 'COUPON_CODE_APPEND_ONLY', 'COUPON_CODE_STATE_CHANGED', 'COUPON_DISTRIBUTION_APPEND_ONLY',
    'COUPON_REDEMPTION_APPEND_ONLY'])
})

test('보고(M3): 쿠폰 계통 재지급 줄·쿠폰 회수 줄(0건이면 없음)·잔액 coupon 키, 기존 줄은 그대로', () => {
  const flow = body('report_credit_flow')
  assert.equal((flow.match(/WHEN public\.credit_source_origin_category\(s\.id\) = 'coupon' THEN 'coupon_reissue'/g) ?? []).length, 2, '지급·만료 줄')
  assert.match(flow, /'line', 'coupon_revoke'[\s\S]*?t\.resource_type = 'coupon_revoke' AND t\.amount < 0[\s\S]*?HAVING count\(\*\) > 0\), '\[\]'::jsonb\);/)
  assert.match(flow, /'coupon', COALESCE\(sum\(s\.remaining_credits\) FILTER \(/)
  assert.match(flow, /WHERE t\.type = 'refund' AND t\.resource_type IS NULL AND t\.amount < 0/, 'revoke_count_mismatch 는 그대로')
  const daily = body('report_market_daily')
  assert.match(daily, /'couponC', COALESCE\(sp\.cc, 0\)/)
  assert.match(daily, /'couponC', COALESCE\(x\.cc, 0\)/)
  // 재정의한 두 함수의 머리말(서명·INVOKER·STABLE)은 바탕 그대로
  const base = functionsOf(D3)
  assert.equal(F3.report_credit_flow.head, base.report_credit_flow.head)
  assert.equal(F3.report_market_daily.head, base.report_market_daily.head)
  assert.ok(F3.market_order_credit_origin_split.definer, '현금 정산 기록 표를 읽으려고 DEFINER')
})
