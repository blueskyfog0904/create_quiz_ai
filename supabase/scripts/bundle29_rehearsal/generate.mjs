// 29번 묶음 리허설 생성기(계획 docs/plan-bundle29-charge-limit.md 4절 1~4 — 실제 파일을 실행하고, 사본은 생성기로 만들어 계약 시험으로 고정).
//   node supabase/scripts/bundle29_rehearsal/generate.mjs           → 이 폴더의 *.sql 을 다시 쓴다
//   node supabase/scripts/bundle29_rehearsal/generate.mjs --check   → 다시 만든 값과 파일이 다르면 실패
// 실행(운영 DB, postgres — 작업 책임자): supabase db query --remote --yes -o json --file supabase/scripts/bundle29_rehearsal/<파일>
//   모든 파일은 BEGIN … 마지막 SELECT … ROLLBACK 이다(COMMIT 없음). 결과는 ON COMMIT DROP 임시 표 _rh_log 로 받는다.
//   경우마다 표지 예외(RH_ISOLATE)로 격리한다 — 경우 안에서 만든 행·바꾼 설정은 그 경우가 끝나면 되돌려진다(28번 리허설과 같은 방식, 도우미는 이 파일에 따로 둔다).
// 언제: 두 파일 모두 결제 표 다섯 개(환불 요청·주문·결제사 거래·결제내역·요금제)에 ROLLBACK 까지 ACCESS EXCLUSIVE 를 쥔다
//   (A 는 마이그레이션 사본을 적용하고, B 는 B1 에서 거래 안 29번 down 을 돌려 본다 — 운영에 29번이 아직 없으면 맨 앞에서 사본도 적용한다).
//   그동안 결제·환불·요금제 화면 읽기가 기다린다.
//   그래서 한 호출이 10초 안에 끝나게 했고(statement_timeout 8초·transaction_timeout 10초·lock_timeout 2초), 결제가 한가한 시간에 한 파일씩 돌린다.
//   사본이 원본과 다른 곳은 마이그레이션·down 의 시간 제한 두 줄뿐이다(TIMEOUT_LINES). 문구 스크립트는 DO 블록만 꺼내 쓴다(BEGIN·COMMIT·시간 제한은 싣지 않음).
// 역할: 서비스 키가 부르는 함수(prepare_payment_order·complete_manual_point_charge_refund·record_point_charge_checkout_ack)는 거래 안에서
//   SET LOCAL ROLE service_role 로 부른다. postgres 로만 돌린 결과는 통과로 치지 않는다.
// 계정: @test.com 시험 계정만 쓴다(실회원 id 를 쓰지 않음, 2개 미만이면 멈춤). 가짜 요금제·주문·결제사 거래·원천·환불 요청·결제내역은 그 계정에만,
//   거래 안에서만 만든다. 표지: 요금제 이름 'rh29 리허설 요금제', 주문·결제내역 order_id 'rh29-…', 환불 요청 reason 'rh29'. 관리자 역할(대표)은 id 만 읽는다.
// 이 생성기가 다루지 못하는 것(구현 보고의 '확인 못 함'): 페이앱이 실제로 100,000원 넘는 결제를 받는지(실제 결제), 결제 통보 route 의 실제 호출,
//   관리자 환불 route 의 금액 검사(TS 계약 시험이 본다).
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const ROOT = join(HERE, '../../..')
const read = (path) => readFileSync(join(ROOT, path), 'utf8')

export const SOURCES = {
  migration: 'supabase/migrations/20261229100000_charge_limit_300000.sql',
  down: 'supabase/rollback/20261229100000_charge_limit_300000_down.sql',
  texts: 'supabase/scripts/20261229_bundle29_charge_limit_texts.sql',
}
export const TEXTS_TAG = 'bundle29_charge_limit_texts'
export const REVERT_TAG = 'revert29'
// 사본이 원본과 다른 곳: 시간 제한 두 줄(리허설은 표 잠금을 쥔 채 오래 서 있으면 안 된다)
export const TIMEOUT_LINES = [
  "SET LOCAL lock_timeout = '3s';\nSET LOCAL statement_timeout = '60s';",
  "SET LOCAL lock_timeout = '2s';\nSET LOCAL statement_timeout = '8s';",
]
// 문구 스크립트 사본에서 바꾸는 상수 줄(각 줄은 원본에 정확히 1번 — 실행 때 pg_temp.subst_once 가 다시 확인한다)
export const SCRIPT_LINES = {
  mode: 'c_mode constant text := NULL;',
  deployedCommit: 'c_deployed_commit constant text := NULL;',
  ownerInstruction: 'c_owner_instruction constant text := NULL;',
}
// 함수 지문: {서명, 29번 전, 29번}(마이그레이션의 사전 점검 v_fn 과 같은 값 — 계약 시험이 대조)
export const FUNCTIONS = [
  ['public.prepare_payment_order(uuid,uuid,text,uuid,text,text,integer,integer,text,text,text,text,text,timestamp with time zone,integer,integer,text,text)',
    '93e0bd5e41969f66f296f4353f3feeb9', 'da88120a29d627b4777bf038beb97eb9'],
  ['public.complete_manual_point_charge_refund(uuid,uuid,text,text,integer,integer)', '97967251a6478441c18e748ba322a00c', 'cb3000ac1d369700ba46b23dd97e56a3'],
]
// 충전 동의 지문: 문구 스크립트 전(2026-12-01 운영 — 같은 날 충전 동의 기록의 notice_sha256)과 뒤. 두 값 모두 TS 고정 벡터
//   (tests/fixtures/bundle29-point-charge-policy-before.json → tests/bundle29-charge-limit-db-contract.test.mjs)와 같아야 한다.
//   운영 값이 그 뒤 바뀌었으면 B 가 B0 에서 멈춘다 — 고정 벡터를 다시 만든 뒤 돌린다.
export const POINT_FP_BEFORE = '86cfa14430d0213ac8479d280b32e7a2c1a26e1815a47a55f0f7db87dabd7f22'
export const POINT_FP_AFTER = '48b6ea7534e9ed4452f249adbf75246b8f14e919a6bbeecbd6ea6cca46ca14ce'
export const PLAN_NAME = 'rh29 리허설 요금제'

function dollar(tag, text) {
  if (text.includes(`$${tag}$`)) throw new Error(`source contains $${tag}$`)
  return `$${tag}$${text}$${tag}$`
}
const sqlString = (text) => `'${text.replaceAll("'", "''")}'`

function timeoutCopy(path, label) {
  const sql = read(path)
  if (sql.split(TIMEOUT_LINES[0]).length !== 2) throw new Error(`${label}: timeout lines not found once`)
  return sql.replace(TIMEOUT_LINES[0], TIMEOUT_LINES[1])
}
export const migrationCopy = () => timeoutCopy(SOURCES.migration, 'migration')
export const downCopy = () => timeoutCopy(SOURCES.down, 'down')

export function extractDoBlock(source, tag, label) {
  const re = new RegExp(`\\nDO \\$${tag}\\$\\n[\\s\\S]*?\\n\\$${tag}\\$;\\n`)
  const match = source.match(re)
  if (!match) throw new Error(`${label}: DO $${tag}$ block not found`)
  return match[0].slice(1, -1)
}
// 머리말 주석의 되돌리기 블록(DO $revert29$ … $revert29$;)을 주석 표시를 떼고 꺼낸다
export function extractRevertBlock(source) {
  const lines = source.split('\n')
  const start = lines.indexOf(`--   DO $${REVERT_TAG}$`)
  const end = lines.indexOf(`--   $${REVERT_TAG}$;`)
  if (start < 0 || end < start) throw new Error('texts: revert block not found')
  return lines.slice(start, end + 1).map((line) => {
    if (!line.startsWith('--   ')) throw new Error(`texts: revert block line without the comment prefix: ${line}`)
    return line.slice(5)
  }).join('\n')
}

// ── 공통 머리: 거래·시간 제한·임시 표·도우미(거래 안에서만 산다) ──────────────────────────────────────────────────────
function preludeHead({ title, when }) {
  return `-- 29번 묶음 리허설: ${title}
-- 생성 파일(손으로 고치지 않는다): node supabase/scripts/bundle29_rehearsal/generate.mjs 가 원본에서 만든다.
-- 실행: supabase db query --remote --yes -o json --file supabase/scripts/bundle29_rehearsal/<이 파일> (COMMIT 없음, 마지막 SELECT 가 결과)
-- 언제: ${when}
BEGIN;
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';
SET LOCAL transaction_timeout = '10s';
CREATE TEMP TABLE _rh_log (n serial PRIMARY KEY, test text NOT NULL, msg text NOT NULL, payload jsonb) ON COMMIT DROP;
CREATE TEMP TABLE _rh_ctx (k text PRIMARY KEY, v text) ON COMMIT DROP;
GRANT ALL ON _rh_log, _rh_ctx TO PUBLIC;
GRANT USAGE ON SEQUENCE _rh_log_n_seq TO PUBLIC;
`
}
const PRELUDE_HELPERS = `
CREATE FUNCTION pg_temp.ctx_set(p_k text, p_v text) RETURNS void LANGUAGE sql AS $f$
  INSERT INTO _rh_ctx (k, v) VALUES (p_k, p_v) ON CONFLICT (k) DO UPDATE SET v = EXCLUDED.v
$f$;
CREATE FUNCTION pg_temp.ctx(p_k text) RETURNS text LANGUAGE sql AS $f$ SELECT v FROM _rh_ctx WHERE k = p_k $f$;
CREATE FUNCTION pg_temp.uid(p_k text) RETURNS uuid LANGUAGE sql AS $f$ SELECT v::uuid FROM _rh_ctx WHERE k = p_k $f$;
CREATE FUNCTION pg_temp.fail(p_test text, p_msg text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  RAISE EXCEPTION 'RH FAIL [%] %', p_test, left(p_msg, 850);
END $f$;
-- 동적 SQL 을 실행하고 'OK' 또는 'ERR 메시지'(앞 300자)를 돌려준다. 실패하면 그 문장의 변경은 되돌려진다.
CREATE FUNCTION pg_temp.try_sql(p_sql text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  EXECUTE p_sql;
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR ' || left(SQLERRM, 300) || ' [' || SQLSTATE || ']';
END $f$;
CREATE FUNCTION pg_temp.try_json(p_sql text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v jsonb;
BEGIN
  EXECUTE p_sql INTO v;
  RETURN 'OK ' || coalesce(v::text, 'null');
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR ' || left(SQLERRM, 300) || ' [' || SQLSTATE || ']';
END $f$;
CREATE FUNCTION pg_temp.expect(p_actual text, p_prefix text, p_test text, p_msg text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF p_actual IS NULL OR p_actual NOT LIKE p_prefix || '%' THEN
    PERFORM pg_temp.fail(p_test, p_msg || ' — 기대 "' || p_prefix || '", 실제 "' || left(coalesce(p_actual, 'NULL'), 400) || '"');
  END IF;
  RETURN p_msg || ' → ' || left(p_actual, 160);
END $f$;
CREATE FUNCTION pg_temp.ensure(p_cond boolean, p_test text, p_msg text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF p_cond IS NOT TRUE THEN
    PERFORM pg_temp.fail(p_test, p_msg);
  END IF;
  RETURN p_msg;
END $f$;
CREATE FUNCTION pg_temp.subst_once(p_src text, p_from text, p_to text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF p_from = '' OR (length(p_src) - length(replace(p_src, p_from, ''))) / length(p_from) <> 1 THEN
    RAISE EXCEPTION 'RH FAIL copy line not found exactly once: %', left(p_from, 200);
  END IF;
  RETURN replace(p_src, p_from, p_to);
END $f$;
-- 스크립트 DO 블록의 상수 줄을 바꿔 실행한다. p_pairs = {줄, 바꿀 줄, 줄, 바꿀 줄, …}
CREATE FUNCTION pg_temp.run_script(p_src text, VARIADIC p_pairs text[]) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v_sql text := p_src;
  i integer := 1;
BEGIN
  WHILE i < cardinality(p_pairs) LOOP
    v_sql := pg_temp.subst_once(v_sql, p_pairs[i], p_pairs[i + 1]);
    i := i + 2;
  END LOOP;
  RETURN pg_temp.try_sql(v_sql);
END $f$;
CREATE FUNCTION pg_temp.md5_of(p_sig text) RETURNS text LANGUAGE sql AS $f$
  SELECT CASE WHEN to_regprocedure(p_sig) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(p_sig))) END
$f$;
-- 제약 6개의 상한과 검증 상태, 함수 2개의 지문을 한 줄로(상태 비교용)
CREATE FUNCTION pg_temp.limit_state() RETURNS text LANGUAGE sql AS $f$
  SELECT (SELECT string_agg(c.conname || ' ' || coalesce(substring(pg_get_constraintdef(c.oid) from '<= ([0-9]+)\\)'), '?') || ' ' || c.convalidated, ', ' ORDER BY c.conname)
            FROM pg_constraint c WHERE c.contype = 'c' AND c.conname IN ('refund_requests_refund_amount_check', 'payment_orders_expected_amount_check',
              'payment_provider_transactions_paid_amount_check', 'payment_provider_transactions_partial_cancel_amount_check', 'payment_history_amount_charge_limit',
              'pricing_plans_price_charge_limit'))
      || ' | ' || pg_temp.md5_of(${sqlString(FUNCTIONS[0][0])}) || ' ' || pg_temp.md5_of(${sqlString(FUNCTIONS[1][0])})
$f$;
CREATE FUNCTION pg_temp.state_new() RETURNS text LANGUAGE sql AS $f$
  SELECT 'payment_history_amount_charge_limit 300000 true, payment_orders_expected_amount_check 300000 true, payment_provider_transactions_paid_amount_check 300000 true, '
      || 'payment_provider_transactions_partial_cancel_amount_check 300000 true, pricing_plans_price_charge_limit 300000 false, refund_requests_refund_amount_check 300000 true | '
      || ${sqlString(`${FUNCTIONS[0][2]} ${FUNCTIONS[1][2]}`)}
$f$;
CREATE FUNCTION pg_temp.state_old() RETURNS text LANGUAGE sql AS $f$
  SELECT 'payment_history_amount_charge_limit 100000 true, payment_orders_expected_amount_check 100000 true, payment_provider_transactions_paid_amount_check 100000 true, '
      || 'payment_provider_transactions_partial_cancel_amount_check 100000 true, pricing_plans_price_charge_limit 100000 false, refund_requests_refund_amount_check 100000 true | '
      || ${sqlString(`${FUNCTIONS[0][1]} ${FUNCTIONS[1][1]}`)}
$f$;
-- 가짜 요금제(표지: 이름)
CREATE FUNCTION pg_temp.fake_plan(p_price integer, p_active boolean DEFAULT false) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO public.pricing_plans (name, credits, price, is_active, sort_order)
  VALUES (${sqlString(PLAN_NAME)}, p_price, p_price, p_active, 9999) RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
-- 충전 주문 만들기 호출문(결제 route 가 넘기는 꼴: 페이앱·live·부가세 = 금액/11 반올림·켜진 결제수단). 주문 번호 = 'rh29-' || p_key
CREATE FUNCTION pg_temp.prepare_sql(p_user uuid, p_plan uuid, p_amount integer, p_key uuid) RETURNS text LANGUAGE sql AS $f$
  SELECT format('SELECT public.prepare_payment_order(%L::uuid, %L::uuid, %L, %L::uuid, %L, %L, %s, %s, %L, %L, %L, %L, %L, now() + interval %L, 0, %s, NULL, %L)',
    p_user, p_key, 'payapp', p_plan, 'rh29-' || p_key, ${sqlString(PLAN_NAME)}, p_amount, greatest(p_amount, 1), 'live', 'rh29', 'rh29-' || p_key,
    'rh29-c-' || p_key, 'rh29-x-' || p_key, '30 minutes', round(p_amount::numeric / 11)::integer, pg_temp.ctx('pm'))
$f$;
CREATE FUNCTION pg_temp.order_id(p_key uuid) RETURNS uuid LANGUAGE sql AS $f$
  SELECT o.id FROM public.payment_orders o WHERE o.order_id = 'rh29-' || p_key
$f$;
-- 수동 환불을 기다리는 결제: 주문을 완료로 두고, 크레딧 원천(환불 대기)과 환불 요청(manual_review)을 만든다. 돌려주는 값은 환불 요청 id.
CREATE FUNCTION pg_temp.manual_refund_ready(p_order uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_order public.payment_orders%ROWTYPE;
  v_source uuid;
  v_request uuid;
BEGIN
  UPDATE public.payment_orders SET status = 'completed' WHERE id = p_order RETURNING * INTO v_order;
  INSERT INTO public.credit_sources (user_id, initial_credits, remaining_credits, status, source_category, payment_order_id)
  VALUES (v_order.user_id, v_order.expected_credits, v_order.expected_credits, 'pending_refund', 'plan_purchase', v_order.id) RETURNING id INTO v_source;
  INSERT INTO public.refund_requests (user_id, provider, source_id, payment_order_id, status, reason)
  VALUES (v_order.user_id, 'payapp', v_source, v_order.id, 'manual_review', 'rh29') RETURNING id INTO v_request;
  RETURN v_request;
END $f$;
-- 100,000 을 넘는 값이 한 칸에만 있을 때 down 이 멈추고 제약이 그대로인지(그 칸의 행을 만들고, down 을 돌리고, 결과와 상태를 적은 뒤 되돌린다)
CREATE FUNCTION pg_temp.down_blocked(p_column text, p_user uuid) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v_plan uuid;
  v_key uuid := gen_random_uuid();
  v_order uuid;
  v_source uuid;
  v_result text;
  v_state text;
BEGIN
  BEGIN
    v_plan := pg_temp.fake_plan(CASE WHEN p_column = 'pricing_plans.price' THEN 100001 ELSE 9900 END);
    IF p_column <> 'pricing_plans.price' THEN
      EXECUTE pg_temp.prepare_sql(p_user, v_plan, CASE WHEN p_column = 'payment_orders.expected_amount' THEN 100001 ELSE 9900 END, v_key);
      v_order := pg_temp.order_id(v_key);
    END IF;
    IF p_column = 'payment_provider_transactions.paid_amount' THEN
      INSERT INTO public.payment_provider_transactions (payment_order_id, provider, provider_merchant_id, paid_amount) VALUES (v_order, 'payapp', 'rh29', 100001);
    ELSIF p_column = 'payment_provider_transactions.partial_cancel_amount' THEN
      INSERT INTO public.payment_provider_transactions (payment_order_id, provider, provider_merchant_id, partial_cancel_amount) VALUES (v_order, 'payapp', 'rh29', 100001);
    ELSIF p_column = 'refund_requests.refund_amount' THEN
      INSERT INTO public.credit_sources (user_id, initial_credits, remaining_credits, status, source_category, payment_order_id)
      VALUES (p_user, 9900, 0, 'refunded', 'plan_purchase', v_order) RETURNING id INTO v_source;
      INSERT INTO public.refund_requests (user_id, provider, source_id, payment_order_id, status, refund_amount, reason)
      VALUES (p_user, 'payapp', v_source, v_order, 'rejected', 100001, 'rh29');
    ELSIF p_column = 'payment_history.amount' THEN
      INSERT INTO public.payment_history (user_id, amount, status, order_id) VALUES (p_user, 100001, 'completed', 'rh29-h-' || v_key);
    END IF;
    v_result := pg_temp.try_sql(pg_temp.ctx('src_down'));
    v_state := pg_temp.limit_state();
    RAISE EXCEPTION 'RH_SUB';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_SUB' THEN
      RAISE;
    END IF;
  END;
  RETURN v_result || ' || ' || v_state;
END $f$;
`
const APPLY_HEAD = `
-- ===== 29번 마이그레이션(원본 그대로 — 시간 제한 두 줄만 리허설 값) =====
`
const FOOT = `
SELECT n, test, msg, payload FROM _rh_log ORDER BY n;
ROLLBACK;
`

const SETUP = `
-- ===== 계정(@test.com 시험 계정 2개)·대표 id·결제수단(읽기만) =====
DO $rh_setup$
DECLARE
  v_pool uuid[];
  v_owner uuid;
  v_pm text;
BEGIN
  SELECT coalesce(array_agg(p.id ORDER BY u.created_at), '{}') INTO v_pool
    FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE u.email LIKE '%@test.com' AND p.withdrawn_at IS NULL AND p.is_admin IS NOT TRUE;
  IF cardinality(v_pool) < 2 THEN
    RAISE EXCEPTION 'RH FAIL [setup] @test.com 시험 계정이 모자람(%개, 필요 2) — 실회원 id 로 대신하지 않고 멈춘다', cardinality(v_pool);
  END IF;
  PERFORM pg_temp.ctx_set('U', v_pool[1]::text);
  PERFORM pg_temp.ctx_set('A', v_pool[2]::text);
  SELECT p.id INTO v_owner FROM public.profiles p WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND p.withdrawn_at IS NULL ORDER BY p.id LIMIT 1;
  IF v_owner IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] 대표 계정 없음';
  END IF;
  PERFORM pg_temp.ctx_set('owner', v_owner::text);
  SELECT pm.code INTO v_pm FROM public.payment_methods pm WHERE pm.provider = 'payapp' AND pm.is_enabled ORDER BY pm.code LIMIT 1;
  IF v_pm IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] 켜진 페이앱 결제수단 없음';
  END IF;
  PERFORM pg_temp.ctx_set('pm', v_pm);
  INSERT INTO _rh_log (test, msg) VALUES ('setup', '시험 계정 2개·대표 id·켜진 페이앱 결제수단(' || v_pm || ') 확인');
END
$rh_setup$;
`

function isolatedCase(tag, test, body) {
  return `
DO $${tag}$
DECLARE
  v_log text[] := '{}';
  v_r text;
  v_j jsonb;
  v_u uuid := pg_temp.uid('U');
  v_a uuid := pg_temp.uid('A');
  v_owner uuid := pg_temp.uid('owner');
  v_p1 uuid; v_p2 uuid;
  v_k1 uuid := gen_random_uuid();
  v_k2 uuid := gen_random_uuid();
  v_o1 uuid; v_o2 uuid;
  v_q1 uuid;
  v_s text; v_s2 text;
  v_n integer;
BEGIN
  BEGIN
${body}
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT ${sqlString(test)}, m FROM unnest(v_log) m;
END
$${tag}$;
`
}

// ── A: 마이그레이션 ─────────────────────────────────────────────────────────────────────────────────────────────
// A0: 적용 직후 상태 — 제약 6개 300000(요금제는 NOT VALID), 함수 지문, 속성·권한
const A0 = isolatedCase('rh_a0', 'A0', `
    v_log := v_log || pg_temp.ensure(pg_temp.limit_state() = pg_temp.state_new(), 'A0', '제약 6개 상한 300000(요금제만 NOT VALID)·함수 2개 새 지문: ' || pg_temp.limit_state());
    v_log := v_log || pg_temp.ensure((SELECT bool_and(p.prosecdef AND pg_get_userbyid(p.proowner) = 'postgres' AND p.proconfig = ARRAY['search_path=public, pg_temp']
        AND has_function_privilege('service_role', p.oid, 'EXECUTE') AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
        AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE'))
      FROM pg_proc p WHERE p.oid IN (to_regprocedure(${sqlString(FUNCTIONS[0][0])}), to_regprocedure(${sqlString(FUNCTIONS[1][0])}))), 'A0',
      '두 함수: SECURITY DEFINER·소유자 postgres·search_path 고정·실행은 service_role 만');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
        AND p.proname IN ('prepare_payment_order', 'complete_manual_point_charge_refund')) = 2, 'A0', '오버로드 없음');
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM pg_constraint c WHERE c.contype = 'c' AND pg_get_constraintdef(c.oid) ~ '<= 100000\\)'
        AND c.conrelid IN ('public.refund_requests'::regclass, 'public.payment_orders'::regclass, 'public.payment_provider_transactions'::regclass,
                           'public.payment_history'::regclass, 'public.pricing_plans'::regclass)), 'A0', '다섯 표에 상한 100000 인 CHECK 없음');`)

// A1: 경계 — 300,000 통과·300,001 거절·1 미만 거절(주문·결제사 거래·환불·결제내역·요금제). 함수는 서비스 키 역할로 부른다.
const A1 = isolatedCase('rh_a1', 'A1', `
    -- 요금제(관리자 저장이 쓰는 표) — postgres
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format('INSERT INTO public.pricing_plans (name, credits, price, is_active) VALUES (%L, 1, 300001, false)', ${sqlString(PLAN_NAME)})),
      'ERR new row for relation "pricing_plans" violates check constraint "pricing_plans_price_charge_limit"', 'A1', '요금제 300,001원 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format('INSERT INTO public.pricing_plans (name, credits, price, is_active) VALUES (%L, 1, 0, false)', ${sqlString(PLAN_NAME)})),
      'ERR new row for relation "pricing_plans" violates check constraint "pricing_plans_price_charge_limit"', 'A1', '요금제 0원 거절(하한 그대로)');
    v_p1 := pg_temp.fake_plan(300000);
    v_log := v_log || pg_temp.ensure(v_p1 IS NOT NULL, 'A1', '요금제 300,000원 저장');
    -- 주문 만들기(서비스 키)
    SET LOCAL ROLE service_role;
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.prepare_sql(v_u, v_p1, 300001, gen_random_uuid())), 'ERR PAYMENT_ORDER_INPUT_INVALID', 'A1',
      'service_role: prepare_payment_order 300,001원 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.prepare_sql(v_u, v_p1, 0, gen_random_uuid())), 'ERR PAYMENT_ORDER_INPUT_INVALID', 'A1',
      'service_role: prepare_payment_order 0원 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.prepare_sql(v_u, v_p1, 300000, v_k1)), 'OK', 'A1', 'service_role: prepare_payment_order 300,000원 통과');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.prepare_sql(v_a, v_p1, 300000, v_k2)), 'OK', 'A1', 'service_role: 두 번째 300,000원 주문(환불 경로용)');
    RESET ROLE;
    v_o1 := pg_temp.order_id(v_k1);
    v_o2 := pg_temp.order_id(v_k2);
    v_log := v_log || pg_temp.ensure((SELECT o.expected_amount = 300000 AND o.vat_amount = 27273 AND o.status = 'preparing' FROM public.payment_orders o WHERE o.id = v_o1), 'A1',
      '주문: 예정 금액 300,000·부가세 27,273·preparing');
    -- 주문 표 제약(같은 행을 금액만 바꿔 넣어 본다 — 다른 제약은 모두 맞는 꼴)
    v_s := 'INSERT INTO public.payment_orders SELECT (jsonb_populate_record(NULL::public.payment_orders, to_jsonb(o) || jsonb_build_object(''id'', gen_random_uuid(), '
      || '''order_id'', ''rh29-copy-'' || %s, ''confirm_idempotency_key'', ''rh29-cc-'' || %s, ''cancel_idempotency_key'', ''rh29-cx-'' || %s, ''checkout_attempt_id'', NULL, '
      || '''payment_key'', NULL, ''expected_amount'', %s, ''vat_amount'', round(%s::numeric / 11)::integer))).* FROM public.payment_orders o WHERE o.id = %L';
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format(v_s, 1, 1, 1, 300001, 300001, v_o1)),
      'ERR new row for relation "payment_orders" violates check constraint "payment_orders_expected_amount_check"', 'A1', '주문 표: 300,001 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format(v_s, 2, 2, 2, 0, 0, v_o1)),
      'ERR new row for relation "payment_orders" violates check constraint "payment_orders_expected_amount_check"', 'A1', '주문 표: 0 거절(하한 그대로)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format(v_s, 3, 3, 3, 300000, 300000, v_o1)), 'OK', 'A1', '주문 표: 300,000 통과');
    -- 결제사 거래(결제 금액은 한 번만 쓰이는 칸이라 INSERT 로, 부분 취소 금액은 UPDATE 로)
    v_s := 'INSERT INTO public.payment_provider_transactions (payment_order_id, provider, provider_merchant_id, paid_amount) VALUES (%L, %L, %L, %s)';
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format(v_s, v_o1, 'payapp', 'rh29', 300001)),
      'ERR new row for relation "payment_provider_transactions" violates check constraint "payment_provider_transactions_paid_amount_check"', 'A1', '결제사 거래 결제 금액 300,001 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format(v_s, v_o1, 'payapp', 'rh29', 0)),
      'ERR new row for relation "payment_provider_transactions" violates check constraint "payment_provider_transactions_paid_amount_check"', 'A1', '결제사 거래 결제 금액 0 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format(v_s, v_o1, 'payapp', 'rh29', 300000)), 'OK', 'A1', '결제사 거래 결제 금액 300,000 통과');
    v_s := 'UPDATE public.payment_provider_transactions SET partial_cancel_amount = %s WHERE payment_order_id = %L';
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format(v_s, 300001, v_o1)),
      'ERR new row for relation "payment_provider_transactions" violates check constraint "payment_provider_transactions_partial_cancel_amount_check"', 'A1',
      '부분 취소 금액 300,001 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format(v_s, 0, v_o1)),
      'ERR new row for relation "payment_provider_transactions" violates check constraint "payment_provider_transactions_partial_cancel_amount_check"', 'A1',
      '부분 취소 금액 0 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format(v_s, 300000, v_o1)), 'OK', 'A1', '부분 취소 금액 300,000 통과(페이앱 부분 취소 칸이 막히지 않음)');
    -- 결제내역
    v_s := 'INSERT INTO public.payment_history (user_id, amount, status, order_id) VALUES (%L, %s, %L, %L)';
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format(v_s, v_u, 300001, 'completed', 'rh29-h1')),
      'ERR new row for relation "payment_history" violates check constraint "payment_history_amount_charge_limit"', 'A1', '결제내역 300,001 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format(v_s, v_u, -1, 'completed', 'rh29-h2')),
      'ERR new row for relation "payment_history" violates check constraint "payment_history_amount_charge_limit"', 'A1', '결제내역 -1 거절(하한 0 그대로)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format(v_s, v_u, 300000, 'completed', 'rh29-h3')), 'OK', 'A1', '결제내역 300,000 통과');
    -- 수동 환불 완료(서비스 키): 300,000원 결제의 전액 환불 기록
    v_q1 := pg_temp.manual_refund_ready(v_o2);
    SET LOCAL ROLE service_role;
    v_s := 'SELECT public.complete_manual_point_charge_refund(%L::uuid, %L::uuid, %L, %L, %s, NULL)';
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format(v_s, v_q1, v_owner, 'rh29 리허설', 'bank_transfer', 300001)), 'ERR MANUAL_REFUND_INPUT_INVALID', 'A1',
      'service_role: 수동 환불 300,001 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format(v_s, v_q1, v_owner, 'rh29 리허설', 'bank_transfer', 0)), 'ERR MANUAL_REFUND_INPUT_INVALID', 'A1',
      'service_role: 수동 환불 0 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format(v_s, v_q1, v_owner, 'rh29 리허설', 'bank_transfer', 300000)), 'OK {"user_id"', 'A1',
      'service_role: 수동 환불 300,000 완료');
    RESET ROLE;
    v_log := v_log || pg_temp.ensure((SELECT r.status = 'completed' AND r.refund_amount = 300000 FROM public.refund_requests r WHERE r.id = v_q1)
      AND (SELECT o.status = 'refunded' FROM public.payment_orders o WHERE o.id = v_o2)
      AND (SELECT (a.details ->> 'refund_amount')::integer = 300000 FROM public.payment_admin_actions a WHERE a.refund_request_id = v_q1 AND a.action = 'manual_refund_completed'), 'A1',
      '환불 요청 completed·환불 금액 300,000, 주문 refunded, 처리 기록의 환불 금액 300,000');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format('UPDATE public.refund_requests SET refund_amount = 300001 WHERE id = %L', v_q1)),
      'ERR new row for relation "refund_requests" violates check constraint "refund_requests_refund_amount_check"', 'A1', '환불 요청 표: 300,001 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format('UPDATE public.refund_requests SET refund_amount = 0 WHERE id = %L', v_q1)),
      'ERR new row for relation "refund_requests" violates check constraint "refund_requests_refund_amount_check"', 'A1', '환불 요청 표: 0 거절');`)

// AD: down 멈춤(100,000 넘는 값이 한 칸에만 있을 때 — 여섯 칸 모두, 특히 요금제) → down → 다시 down → 다시 적용 → 다시 적용
const DOWN_COLUMNS = ['payment_orders.expected_amount', 'payment_provider_transactions.paid_amount', 'payment_provider_transactions.partial_cancel_amount',
  'refund_requests.refund_amount', 'payment_history.amount', 'pricing_plans.price']
export { DOWN_COLUMNS }
const AD = isolatedCase('rh_ad', 'AD', `
${DOWN_COLUMNS.map((column) => `    v_log := v_log || pg_temp.expect(pg_temp.down_blocked(${sqlString(column)}, v_u),
      ${sqlString(`ERR DOWN PRECHECK: amounts over 100000 exist (${column} 1)`)}, 'AD', ${sqlString(`${column} 에 100,001 이 있으면 down 이 멈춤`)});`).join('\n')}
    v_log := v_log || pg_temp.ensure(pg_temp.limit_state() = pg_temp.state_new(), 'AD', '멈춘 뒤 제약·함수는 29번 그대로');
    v_log := v_log || pg_temp.ensure(position(' || ' || pg_temp.state_new() IN pg_temp.down_blocked('pricing_plans.price', v_u)) > 0, 'AD',
      '요금제만 100,000원을 넘을 때도(NOT VALID 제약이라 다시 걸어도 기존 행을 보지 않는다) 멈춘 순간의 상태가 29번 그대로');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_down')), 'OK', 'AD', 'down(100,000 넘는 값 없음)');
    v_log := v_log || pg_temp.ensure(pg_temp.limit_state() = pg_temp.state_old(), 'AD', 'down 뒤: 제약 100000·함수 29번 전 지문(운영 원래 값): ' || pg_temp.limit_state());
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_down')), 'OK', 'AD', 'down 을 다시 돌려도 멈추지 않음(이미 되돌린 값을 받는다)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_migration')), 'OK', 'AD', 'down 뒤 다시 적용(VERIFY 통과)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_migration')), 'OK', 'AD', '적용된 채 다시 적용해도 멈추지 않음');
    v_log := v_log || pg_temp.ensure(pg_temp.limit_state() = pg_temp.state_new(), 'AD', '다시 적용 뒤 29번 상태');`)

const LEFTOVER_LIMIT = isolatedCase('rh_leftover', 'Z', `
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.pricing_plans WHERE name = ${sqlString(PLAN_NAME)}) = 0
      AND (SELECT count(*) FROM public.payment_orders WHERE order_id LIKE 'rh29-%') = 0
      AND (SELECT count(*) FROM public.payment_history WHERE order_id LIKE 'rh29-%') = 0
      AND (SELECT count(*) FROM public.refund_requests WHERE reason = 'rh29') = 0
      AND (SELECT count(*) FROM public.checkout_attempts WHERE request_fingerprint LIKE 'rh29-%') = 0, 'Z', '경우 밖에 남은 가짜 행 0(ROLLBACK 전)');
    v_log := v_log || pg_temp.ensure(pg_temp.limit_state() = pg_temp.state_new(), 'Z', '경우 밖 상태 = 적용 직후(ROLLBACK 전)');`)

// ── B: 문구 스크립트 ─────────────────────────────────────────────────────────────────────────────────────────────
const FILLED = `${sqlString(SCRIPT_LINES.mode)}, 'c_mode constant text := ''apply'';', `
  + `${sqlString(SCRIPT_LINES.deployedCommit)}, 'c_deployed_commit constant text := ''0123abc'';', `
  + `${sqlString(SCRIPT_LINES.ownerInstruction)}, 'c_owner_instruction constant text := ''rh29 리허설 — 대표 지시 원문 자리'';'`
// 회원·설정의 '흔적' 묶음: 경우 밖에서 이 값이 바뀌지 않아야 한다(사본 일련번호가 건너뛴 것은 세지 않는다)
const TEXTS_STATE = `concat_ws('|',
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'site_footer_content'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'point_charge_policy'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'market_purchase_policy'),
      (SELECT count(*) FROM public.system_settings WHERE key = 'policy_upcoming_documents'),
      (SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) FROM public.signup_consent_items i),
      (SELECT count(*) FROM public.policy_document_snapshots),
      (SELECT count(*) FROM public.point_charge_checkout_acks),
      (SELECT count(*) FROM public.pricing_plans),
      (SELECT count(*) FROM public.admin_audit_log))`
const APPLY_IF_NEEDED = `
-- ===== 29번 마이그레이션: 운영에 아직 없을 때만 사본을 적용한다(문구 스크립트의 사전 검사가 29번을 요구한다) =====
DO $rh_apply_if_needed$
BEGIN
  IF pg_temp.md5_of(${sqlString(FUNCTIONS[0][0])}) = ${sqlString(FUNCTIONS[0][1])} THEN
    EXECUTE pg_temp.ctx('src_migration');
    INSERT INTO _rh_log (test, msg) VALUES ('setup', '운영에 29번이 아직 없어 마이그레이션 사본을 거래 안에서 적용했다');
  ELSE
    INSERT INTO _rh_log (test, msg) VALUES ('setup', '운영에 29번이 이미 적용돼 있다(사본을 적용하지 않음)');
  END IF;
  IF pg_temp.limit_state() <> pg_temp.state_new() THEN
    RAISE EXCEPTION 'RH FAIL [setup] 29번 상태가 아님: %', pg_temp.limit_state();
  END IF;
END
$rh_apply_if_needed$;
`
const TEXTS_SETUP = `
-- ===== B0: 문구 스크립트 전 상태와 경우 밖 값(경우가 끝난 뒤 대조) =====
DO $rh_setup_texts$
DECLARE
  v_point jsonb := (SELECT value FROM public.system_settings WHERE key = 'point_charge_policy');
  v_fp text := public.build_checkout_consent_v2('point_charge', v_point, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256';
BEGIN
  IF v_fp IS DISTINCT FROM ${sqlString(POINT_FP_BEFORE)} THEN
    RAISE EXCEPTION 'RH FAIL [B0] 지금 충전 동의 지문(%)이 고정 벡터(%)와 다르다 — 운영 충전 정책이 바뀌었다. 고정 벡터를 다시 만든 뒤 돌린다', v_fp, ${sqlString(POINT_FP_BEFORE)};
  END IF;
  IF EXISTS (SELECT 1 FROM public.pricing_plans WHERE price > 100000) THEN
    RAISE EXCEPTION 'RH FAIL [B0] 100,000원을 넘는 요금제가 이미 있다(문구 스크립트 전에는 만들지 않는다 — 계획 3절 3)';
  END IF;
  PERFORM pg_temp.ctx_set('texts_state', ${TEXTS_STATE});
  PERFORM pg_temp.ctx_set('fp_market', public.build_checkout_consent_v2('market', (SELECT value FROM public.system_settings WHERE key = 'market_purchase_policy'),
    public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256');
  PERFORM pg_temp.ctx_set('docs_md5', (SELECT md5(value #>> '{policyDocuments,serviceTerms,content}') || ' / ' || md5(value #>> '{policyDocuments,refundPolicy,content}')
    FROM public.system_settings WHERE key = 'site_footer_content'));
  PERFORM pg_temp.ctx_set('point_version', v_point ->> 'version');
  PERFORM pg_temp.ctx_set('consent_items', (SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) FROM public.signup_consent_items i));
  INSERT INTO _rh_log (test, msg) VALUES ('B0', '충전 동의 지문 = 고정 벡터(' || left(v_fp, 8) || '…), 100,000원 넘는 요금제 없음, 문서 md5(이용약관 / 환불정책) ' || pg_temp.ctx('docs_md5')
    || ', 충전 정책 version ' || (v_point ->> 'version'));
END
$rh_setup_texts$;
`
// B1: 멈춤 조건(아무것도 바꾸지 않고 멈춘다 — 각 실행은 try_sql 안이라 실패하면 그 문장의 변경이 되돌려진다)
const B1 = isolatedCase('rh_b1', 'B1', `
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_texts')), 'ERR B29_TEXTS: set c_mode to apply', 'B1', '상수가 비어 있으면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), ${sqlString(SCRIPT_LINES.mode)}, 'c_mode constant text := ''apply'';'),
      'ERR B29_TEXTS: c_deployed_commit', 'B1', '배포 커밋이 없으면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), ${sqlString(SCRIPT_LINES.mode)}, 'c_mode constant text := ''apply'';',
      ${sqlString(SCRIPT_LINES.deployedCommit)}, 'c_deployed_commit constant text := ''0123abc'';'), 'ERR B29_TEXTS: c_owner_instruction is empty', 'B1', '대표 지시 원문이 없으면 멈춤');
    v_s := (SELECT string_agg(md5(value::text), '|' ORDER BY key) FROM public.system_settings WHERE key IN ('site_footer_content', 'point_charge_policy'));
    -- 문장 조각이 2번(이용약관 제6조① 문장을 하나 더) → 멈춤
    UPDATE public.system_settings SET value = jsonb_set(value, '{policyDocuments,serviceTerms,content}',
      to_jsonb((value #>> '{policyDocuments,serviceTerms,content}') || chr(10) || '1회 충전 금액은 100,000원 이하입니다.')) WHERE key = 'site_footer_content';
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), ${FILLED}), 'ERR B29_TEXTS: serviceTerms sentences not found exactly once', 'B1',
      '이용약관 문장 조각이 2번이면 멈춤');
    -- 환불정책에 다른 100,000 이 하나 더 → 멈춤(관리자가 고친 글을 덮지 않는다)
    UPDATE public.system_settings SET value = jsonb_set(jsonb_set(value, '{policyDocuments,serviceTerms,content}', to_jsonb(replace(value #>> '{policyDocuments,serviceTerms,content}',
        chr(10) || '1회 충전 금액은 100,000원 이하입니다.', ''))), '{policyDocuments,refundPolicy,content}',
      to_jsonb((value #>> '{policyDocuments,refundPolicy,content}') || chr(10) || '예: 100,000원')) WHERE key = 'site_footer_content';
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), ${FILLED}), 'ERR B29_TEXTS: refundPolicy sentence not found exactly once', 'B1',
      '환불정책의 100,000 개수가 다르면 멈춤');
    -- 결제 동의 product 글에 조각이 없음(0번) → 멈춤
    UPDATE public.system_settings SET value = jsonb_set(value, '{policyDocuments,refundPolicy,content}', to_jsonb(replace(value #>> '{policyDocuments,refundPolicy,content}',
      chr(10) || '예: 100,000원', ''))) WHERE key = 'site_footer_content';
    UPDATE public.system_settings SET value = jsonb_set(value, '{checkoutItems,product}', to_jsonb(replace(value #>> '{checkoutItems,product}',
      '1회 최대 100,000원까지 충전할 수 있습니다', '1회 최대 100,000원까지 충전 가능합니다'))) WHERE key = 'point_charge_policy';
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), ${FILLED}), 'ERR B29_TEXTS: point_charge_policy product sentence not found exactly once', 'B1',
      '결제 동의 글의 조각이 0번이면 멈춤');
    UPDATE public.system_settings SET value = jsonb_set(value, '{checkoutItems,product}', to_jsonb(replace(value #>> '{checkoutItems,product}',
      '1회 최대 100,000원까지 충전 가능합니다', '1회 최대 100,000원까지 충전할 수 있습니다'))) WHERE key = 'point_charge_policy';
    v_log := v_log || pg_temp.ensure((SELECT string_agg(md5(value::text), '|' ORDER BY key) FROM public.system_settings WHERE key IN ('site_footer_content', 'point_charge_policy')) IS NOT DISTINCT FROM v_s, 'B1', '(경우 안) 고쳐 본 글을 모두 되돌림 — 멈춘 실행은 문서·충전 정책을 바꾸지 않았다');
    -- 29번이 없으면(거래 안 down 뒤) → 멈춤
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_down')), 'OK', 'B1', '(경우 안) 29번 down');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), ${FILLED}), 'ERR B29_TEXTS: bundle 29 migration (20261229100000) not applied', 'B1',
      '29번 마이그레이션이 없으면 멈춤');
    -- 게시 중인 개정(고지 기간) → 멈춤(이 검사가 가장 먼저라 29번 down 상태여도 이 글로 멈춘다)
    IF EXISTS (SELECT 1 FROM public.system_settings WHERE key = 'policy_upcoming_documents') THEN
      UPDATE public.system_settings SET value = value || '{"status": "upcoming"}'::jsonb WHERE key = 'policy_upcoming_documents';
    ELSE
      INSERT INTO public.system_settings (key, value) VALUES ('policy_upcoming_documents', '{"status": "upcoming"}'::jsonb);
    END IF;
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), ${FILLED}), 'ERR B29_TEXTS: a policy revision is in its notice period', 'B1',
      '게시 중인 개정이 있으면 멈춤');`)
// B2: 실행과 판정 → 두 번째 실행 멈춤 → 되돌리기 블록(100,000원 넘는 요금제가 있으면 멈춤 → 가격을 고친 뒤 되돌림 → 다시 돌리면 멈춤)
const B2 = isolatedCase('rh_b2', 'B2', `
    v_p1 := pg_temp.fake_plan(300000, true);
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), ${FILLED}), 'OK', 'B2', '문구 스크립트 실행(VERIFY 통과)');
    v_r := (SELECT md5(value #>> '{policyDocuments,serviceTerms,content}') || ' / ' || md5(value #>> '{policyDocuments,refundPolicy,content}')
              FROM public.system_settings WHERE key = 'site_footer_content');
    v_log := v_log || ('새 문서 md5(이용약관 / 환불정책 — 실제 실행의 확인 조회와 대조): ' || v_r);
    v_log := v_log || pg_temp.ensure((SELECT strpos(value #>> '{policyDocuments,serviceTerms,content}', '100,000') = 0
        AND strpos(value #>> '{policyDocuments,refundPolicy,content}', '100,000') = 0
        AND strpos(value #>> '{policyDocuments,serviceTerms,content}', '1회 충전 금액은 300,000원 이하입니다.') > 0
        AND strpos(value #>> '{policyDocuments,serviceTerms,content}', '1회 충전금액은 300,000원 이하이며') > 0
        AND strpos(value #>> '{policyDocuments,refundPolicy,content}', '1회 충전금액은 300,000원 이하로 제한됩니다.') > 0
        FROM public.system_settings WHERE key = 'site_footer_content'), 'B2', '문서 두 개: 네 조각 가운데 세 조각이 300,000원, 100,000 없음');
    v_j := (SELECT value FROM public.system_settings WHERE key = 'point_charge_policy');
    v_log := v_log || pg_temp.ensure(strpos(v_j #>> '{checkoutItems,product}', '1회 최대 300,000원까지 충전할 수 있습니다') > 0 AND strpos(v_j::text, '100,000') = 0
      AND (v_j ->> 'version')::integer = pg_temp.ctx('point_version')::integer + 1, 'B2', '결제 동의 product 글 300,000원, version +1');
    v_s := public.build_checkout_consent_v2('point_charge', v_j, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256';
    v_log := v_log || pg_temp.ensure(v_s = ${sqlString(POINT_FP_AFTER)}, 'B2', '새 충전 동의 지문 = TS 고정 벡터: ' || coalesce(v_s, 'NULL'));
    v_log := v_log || pg_temp.ensure((public.build_checkout_consent_v2('market', (SELECT value FROM public.system_settings WHERE key = 'market_purchase_policy'),
        public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256') IS NOT DISTINCT FROM pg_temp.ctx('fp_market'), 'B2', '자료 동의 지문 그대로');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.admin_audit_log WHERE action = 'point_charge_policy_update' AND details ->> 'bundle' = ${sqlString(TEXTS_TAG)}
        AND details ->> 'notice_sha256_before' = ${sqlString(POINT_FP_BEFORE)} AND details ->> 'notice_sha256_after' = ${sqlString(POINT_FP_AFTER)}
        AND details -> 'changed_keys' = '["checkoutItems"]'::jsonb AND (details ->> 'consent_format')::integer = 2
        AND (details ->> 'version_after')::integer = (details ->> 'version_before')::integer + 1) = 1
      AND (SELECT count(*) FROM public.admin_audit_log WHERE action = 'site_footer_save' AND details ->> 'bundle' = ${sqlString(TEXTS_TAG)}
        AND details ->> 'deployed_commit' = '0123abc') = 1, 'B2', '작업 기록 두 건(관리자 저장과 같은 action·details 키, 전후 지문)');
    v_log := v_log || pg_temp.ensure((SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) FROM public.signup_consent_items i)
      = pg_temp.ctx('consent_items'), 'B2', '가입 동의 항목 판·본문 그대로(재동의 없음): ' || (SELECT string_agg(i.key || ' v' || i.version, ',' ORDER BY i.key) FROM public.signup_consent_items i));
    -- 결제 화면을 열어 둔 회원(옛 지문)은 NOTICE_CHANGED, 새 지문은 기록된다(서비스 키, 300,000원 요금제)
    SET LOCAL ROLE service_role;
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format('SELECT public.record_point_charge_checkout_ack(%L::uuid, %L::uuid, %L::uuid, 300000, 300000, %L) - %L',
      v_u, gen_random_uuid(), v_p1, ${sqlString(POINT_FP_BEFORE)}, 'details')), 'OK {"ok": false, "code": "NOTICE_CHANGED"', 'B2',
      'service_role: 옛 지문으로 충전 동의 → NOTICE_CHANGED');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format('SELECT public.record_point_charge_checkout_ack(%L::uuid, %L::uuid, %L::uuid, 300000, 300000, %L)',
      v_u, gen_random_uuid(), v_p1, ${sqlString(POINT_FP_AFTER)})), 'OK {"ok": true, "replay": false', 'B2', 'service_role: 새 지문으로 300,000원 요금제 충전 동의 기록');
    RESET ROLE;
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), ${FILLED}), 'ERR B29_TEXTS: serviceTerms sentences not found exactly once', 'B2',
      '두 번 돌리면 멈춤');
    -- 되돌리기 블록(머리말 주석)
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_revert')), 'ERR REVERT: plans over 100000 exist', 'B2', '되돌리기: 100,000원 넘는 요금제가 있으면 멈춤');
    UPDATE public.pricing_plans SET price = 9900, credits = 9900 WHERE id = v_p1;
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_revert')), 'OK', 'B2', '되돌리기 블록 실행');
    v_log := v_log || pg_temp.ensure((SELECT md5(value #>> '{policyDocuments,serviceTerms,content}') || ' / ' || md5(value #>> '{policyDocuments,refundPolicy,content}')
        FROM public.system_settings WHERE key = 'site_footer_content') = pg_temp.ctx('docs_md5'), 'B2', '되돌린 문서 md5 = 실행 전');
    v_j := (SELECT value FROM public.system_settings WHERE key = 'point_charge_policy');
    v_log := v_log || pg_temp.ensure((v_j ->> 'version')::integer = pg_temp.ctx('point_version')::integer + 2
      AND public.build_checkout_consent_v2('point_charge', v_j, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256' = ${sqlString(POINT_FP_BEFORE)}, 'B2',
      '되돌린 충전 정책: 지문이 실행 전과 같고 version 은 내리지 않고 +1');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_revert')), 'ERR REVERT: documents changed after bundle29_charge_limit_texts', 'B2',
      '되돌리기를 두 번 돌리면 멈춤(지금 값이 스크립트 결과와 다름)');`)
const LEFTOVER_TEXTS = isolatedCase('rh_leftover_texts', 'Z', `
    v_log := v_log || pg_temp.ensure((${TEXTS_STATE}) IS NOT DISTINCT FROM pg_temp.ctx('texts_state')
      AND (SELECT count(*) FROM public.pricing_plans WHERE name = ${sqlString(PLAN_NAME)}) = 0, 'Z',
      '문서·충전/자료 정책·게시 행·동의 항목·사본 수·충전 동의 기록·요금제·작업 기록은 경우 밖에서 바뀌지 않음(ROLLBACK 전, 사본 일련번호는 세지 않음)');`)

export const FILES = {
  'a_limit.sql': 'A — 적용 직후 상태(A0)·경계 300,000/300,001(A1, 서비스 키 역할)·down 멈춤과 되돌리기 → 다시 적용(AD)',
  'b_texts.sql': 'B — 문구 스크립트 멈춤 조건(B1)·실행과 판정·되돌리기 블록(B2)',
}

export function buildRehearsalFiles() {
  const files = {}
  const sources = (extra) => PRELUDE_HELPERS + `SELECT pg_temp.ctx_set('src_migration', ${dollar('rh_src_migration', migrationCopy())});
SELECT pg_temp.ctx_set('src_down', ${dollar('rh_src_down', downCopy())});
` + extra
  files['a_limit.sql'] = preludeHead({
    title: FILES['a_limit.sql'],
    when: '결제가 한가한 시간에(결제 표 다섯 개를 ROLLBACK 까지 잠근다 — 한 호출 10초 제한). 이력 표는 쓰지 않는다.',
  }) + sources('') + APPLY_HEAD + migrationCopy() + '\n' + SETUP + A0 + A1 + AD + LEFTOVER_LIMIT + FOOT

  const texts = read(SOURCES.texts)
  const block = extractDoBlock(texts, TEXTS_TAG, 'texts')
  for (const [key, line] of Object.entries(SCRIPT_LINES)) {
    if (block.split(line).length !== 2) throw new Error(`texts: ${key} line not found once`)
  }
  if (!/\n\$bundle29_charge_limit_texts\$;\n\nCOMMIT;\n/.test(texts)) throw new Error('texts: COMMIT must follow the DO block (outside it)')
  files['b_texts.sql'] = preludeHead({
    title: FILES['b_texts.sql'],
    when: '코드 push 전(실행용 사본을 준비할 때), 결제가 한가한 시간에(B1 이 거래 안에서 29번 down 을 돌려 보므로 결제 표 다섯 개를 ROLLBACK 까지 잠근다 — 한 호출 10초 제한). 이력 표는 쓰지 않는다.',
  }) + sources(`SELECT pg_temp.ctx_set('src_texts', ${dollar('rh_src_texts', block)});
SELECT pg_temp.ctx_set('src_revert', ${dollar('rh_src_revert', extractRevertBlock(texts))});
`) + APPLY_IF_NEEDED + SETUP + TEXTS_SETUP + B1 + B2 + LEFTOVER_TEXTS + FOOT

  for (const [name, content] of Object.entries(files)) {
    if (/^\s*COMMIT\s*;/m.test(content)) throw new Error(`${name} contains a COMMIT statement`)
    if (!content.trimEnd().endsWith('ROLLBACK;')) throw new Error(`${name} must end with ROLLBACK`)
  }
  return files
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const files = buildRehearsalFiles()
  const check = process.argv.includes('--check')
  let stale = 0
  for (const [name, content] of Object.entries(files)) {
    const path = join(HERE, name)
    if (check) {
      let current = ''
      try { current = readFileSync(path, 'utf8') } catch { /* 없음 */ }
      if (current !== content) { stale += 1; console.error(`stale: ${name}`) }
    } else {
      writeFileSync(path, content)
      console.log(`wrote ${name} (${content.split('\n').length} lines)`)
    }
  }
  if (stale) process.exit(1)
}
