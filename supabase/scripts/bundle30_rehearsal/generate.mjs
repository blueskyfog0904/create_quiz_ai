// 30번 묶음 리허설 생성기(계획 docs/plan-bundle30-coupon.md 8-4 — 실제 파일을 실행하고, 사본은 생성기로 만들어 계약 시험으로 고정).
//   node supabase/scripts/bundle30_rehearsal/generate.mjs           → 이 폴더의 *.sql 7개를 다시 쓴다
//   node supabase/scripts/bundle30_rehearsal/generate.mjs --check   → 다시 만든 값과 파일이 다르면 실패(계약 시험 tests/bundle30-coupon-rehearsal-contract.test.mjs 가 부른다)
// 실행(운영 DB, postgres — 작업 책임자, 대표 승인 뒤 새벽): supabase db query --remote --yes -o json --file supabase/scripts/bundle30_rehearsal/<파일>
//   모든 파일은 BEGIN … 마지막 SELECT … ROLLBACK 이다(COMMIT 없음). 결과는 ON COMMIT DROP 임시 표 _rh_log 로 받는다.
//   경우마다 표지 예외(RH_ISOLATE)로 격리한다 — 경우 안에서 만든 행·바꾼 역할·설정은 그 경우가 끝나면 되돌려진다(PL/pgSQL 예외 블록 = SAVEPOINT).
// 언제(계획 8-4): 모든 파일이 맨 앞에서 M1 의 CHECK 교체를 사본으로 적용하므로 ROLLBACK 까지 credit_sources 에 ACCESS EXCLUSIVE 를 쥔다 —
//   그동안 잔액 조회·구매·결제 반영이 기다린다. 그래서 파일마다 transaction_timeout 10초·statement_timeout 8초·lock_timeout 2초,
//   결제가 한가한 시간(KST 01:00~03:00, pg_cron 시각을 비켜)에 한 파일씩, 바로 앞에 8-5 2 의 한가한지 조회를 보고 돌린다.
// 사본(계획 8-4): 원본과 다른 곳은 시간 제한 줄과 빠진 구역뿐이다(TIMEOUT_BLOCKS·LIGHT_CUTS — 계약 시험이 고정).
//   light 사본 = M1 의 system_settings 잠금 줄·정책 2개 구역·정책 VERIFY 를 뺀 것(5회차 minor: LOCK TABLE system_settings 줄도 뺀다).
//   그래서 M2 사전 확인의 'M1 정책 2개 있음' 구역도 light 사본에서 뺀다(그 정책은 a_apply 만 만든다 — 구현 기록 U3).
//   M1 down 의 light 사본은 정책 사전 확인·system_settings 잠금·정책 DROP·정책 VERIFY 를 뺀다. 정책 DROP 구역은 a_apply 맨 끝에서 따로 확인한다.
// 잠금(계획 8-4 기대 잠금 목록): 파일 끝에서 '기존 표(이 파일이 시작할 때 있던 public 표)에 걸린 ShareUpdateExclusive 이상'을 표별 가장 강한 단계로
//   EXPECTED_LOCKS 와 대조한다. 경우 안에서 잡았다 놓은 잠금도 경우가 끝나기 직전에 모아 둔다(_rh_locks). 순서는 pg_locks 에 남지 않으므로
//   이 생성기가 파일의 LOCK 문 순서(LOCK_ORDER)로 확인한다.
// 역할: 서비스 키가 부르는 함수는 pg_temp.svc(SET LOCAL ROLE service_role)로 부른다. postgres 로만 돌린 결과는 통과로 치지 않는다.
// 계정: @test.com 시험 계정만 쓴다(실회원 id 를 쓰지 않음, 모자라면 멈춤). 관리자 역할(대표·직원)은 시험 계정의 역할을 거래 안에서 바꿔 쓴다
//   (실제 대표·직원 계정은 행위자로 쓰지 않는다). profiles 를 바꾸는 문장은 @test.com 조건이 있는 도우미 안에만 둔다(이 생성기가 확인).
//   표지: 쿠폰 이름 'rh30 리허설 쿠폰', 사유·메모 'rh30…', 멱등 키·주문 번호 'rh30-…', 요금제 이름 'rh30 리허설 요금제', 자료 환불 요청 reason 'rh30'.
// 이 생성기가 다루지 못하는 것(구현 보고의 '확인 못 함'): 두 세션 동시 실행(C1·C3·C4·C12·C13 — 계약 시험과 운영 적용 뒤 시험 쿠폰으로),
//   checkout_market_selection 의 실제 호출(상품·가격·동의 상태에 묶여 거래 안에서 고정할 수 없다 — 같은 차감 함수 consume_credits 와 주문 행으로 대신),
//   자료 부분 환불 함수의 실제 호출(e 의 계통 나눔은 승인된 부분 환불 요청 행을 직접 넣어 본다).
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const ROOT = join(HERE, '../../..')
const read = (path) => readFileSync(join(ROOT, path), 'utf8')

export const SOURCES = {
  M1: 'supabase/migrations/20261230100000_coupon_existing_ddl_1.sql',
  M2: 'supabase/migrations/20261230101000_coupon_core.sql',
  M3: 'supabase/migrations/20261230102000_coupon_reports.sql',
  M4: 'supabase/migrations/20261230103000_coupon_existing_ddl_2.sql',
  D1: 'supabase/rollback/20261230100000_coupon_existing_ddl_1_down.sql',
  D2: 'supabase/rollback/20261230101000_coupon_core_down.sql',
  D3: 'supabase/rollback/20261230102000_coupon_reports_down.sql',
  D4: 'supabase/rollback/20261230103000_coupon_existing_ddl_2_down.sql',
}

// 사본이 원본과 다른 곳 ①: 시간 제한 줄(원본마다 정확히 1번). 리허설 값은 파일 머리의 세 줄이 정하고, 사본은 lock 2초·statement 8초만 다시 건다
//   (transaction_timeout 은 머리에서 한 번만 — 거래 중간에 다시 걸지 않는다).
const SHORT_TIMEOUT = "SET LOCAL lock_timeout = '2s';\nSET LOCAL statement_timeout = '5s';\nSET LOCAL transaction_timeout = '10s';\n"
const CORE_TIMEOUT = "SET LOCAL lock_timeout = '3s';\nSET LOCAL statement_timeout = '60s';\n"
export const TIMEOUT_BLOCKS = {
  M1: SHORT_TIMEOUT, M2: CORE_TIMEOUT, M3: CORE_TIMEOUT, M4: SHORT_TIMEOUT,
  D1: SHORT_TIMEOUT, D2: CORE_TIMEOUT, D3: CORE_TIMEOUT, D4: SHORT_TIMEOUT,
}
export const REHEARSAL_TIMEOUT = "SET LOCAL lock_timeout = '2s';\nSET LOCAL statement_timeout = '8s';\n"

// 사본이 원본과 다른 곳 ②: light 사본에서 빼는 구역. from 은 원본에 정확히 1번, to 는 from 뒤 처음 나오는 곳(포함). to 가 null 이면 from 한 줄만.
export const LIGHT_CUTS = {
  M1: [
    { label: 'system_settings 잠금', from: 'LOCK TABLE public.system_settings IN ACCESS EXCLUSIVE MODE;\n', to: null },
    { label: '정책 2개 만들기', from: '-- 3-2. 화면 세션 직접 쓰기 차단', to: "  WITH CHECK (key <> 'coupon_content');\n" },
    { label: '정책 VERIFY', from: "  FOREACH v_key IN ARRAY ARRAY['coupon_policy', 'coupon_content'] LOOP\n", to: '  END LOOP;\n' },
  ],
  M2: [
    { label: 'M1 정책 2개 있음 확인', from: '  -- 앞 파일(M1) 적용됨: 설정 쓰기 막기 정책 2개\n',
      to: "    RAISE EXCEPTION 'PRECHECK: M1 (20261230100000) not applied';\n  END IF;\n" },
  ],
  D1: [
    { label: '정책 사전 확인', from: "  FOREACH v_key IN ARRAY ARRAY['coupon_policy', 'coupon_content'] LOOP\n", to: '  END LOOP;\n' },
    { label: 'system_settings 잠금', from: 'LOCK TABLE public.system_settings IN ACCESS EXCLUSIVE MODE;\n', to: null },
    { label: '정책 DROP', from: 'DROP POLICY system_settings_coupon_policy_no_client_write ON public.system_settings;\n',
      to: 'DROP POLICY system_settings_coupon_content_no_client_write ON public.system_settings;\n' },
    { label: '정책 VERIFY', from: '  IF EXISTS (SELECT 1 FROM pg_policies p\n',
      to: "    RAISE EXCEPTION 'VERIFY: coupon setting policies still exist';\n  END IF;\n" },
  ],
}

// 파일별 기대 잠금(계획 8-4): 기존 표에 걸린 ShareUpdateExclusive 이상을 표별 가장 강한 단계로(표 이름 순)
const AE = 'AccessExclusiveLock'
const SRE = 'ShareRowExclusiveLock'
export const EXPECTED_LOCKS = {
  'a_apply.sql': `credit_sources:${AE}, profiles:${SRE}, system_settings:${AE}`,
  'b_redeem.sql': `credit_sources:${AE}`,
  'c_distribution.sql': `credit_sources:${AE}`,
  'd1_revoke_refund.sql': `credit_sources:${AE}`,
  'd2_withdrawal.sql': `credit_sources:${AE}, profiles:${SRE}`,
  'e_reports.sql': `credit_sources:${AE}`,
  'f_down.sql': `credit_sources:${AE}, profiles:${AE}`,
}
// 파일에 적힌 LOCK 문 순서(EXECUTE 로만 도는 사본 문자열은 빼고 센다) — 교착 분석(8-1)의 '원천 → 설정 → profiles', f 는 'profiles → 원천'
export const LOCK_ORDER = {
  'a_apply.sql': ['credit_sources ACCESS EXCLUSIVE', 'system_settings ACCESS EXCLUSIVE', 'credit_sources SHARE ROW EXCLUSIVE', 'profiles SHARE ROW EXCLUSIVE'],
  'b_redeem.sql': ['credit_sources ACCESS EXCLUSIVE'],
  'c_distribution.sql': ['credit_sources ACCESS EXCLUSIVE'],
  'd1_revoke_refund.sql': ['credit_sources ACCESS EXCLUSIVE'],
  'd2_withdrawal.sql': ['credit_sources ACCESS EXCLUSIVE', 'credit_sources SHARE ROW EXCLUSIVE', 'profiles SHARE ROW EXCLUSIVE'],
  'e_reports.sql': ['credit_sources ACCESS EXCLUSIVE'],
  'f_down.sql': ['profiles ACCESS EXCLUSIVE', 'credit_sources ACCESS EXCLUSIVE', 'credit_sources ACCESS EXCLUSIVE',
    'credit_sources SHARE ROW EXCLUSIVE', 'profiles SHARE ROW EXCLUSIVE'],
}

export const FILES = {
  'a_apply.sql': 'a — M1(정책 포함)→M2→M3→M4 사본 적용·VERIFY, 서비스 키 권한, M1 down 의 정책 DROP 구역',
  'b_redeem.sql': 'b — 회원 받기: 공용 소진·이미 받음·재전송·중지 중 입력·회수 뒤 재전송·실패 제한·스위치·자격',
  'c_distribution.sql': 'c — 1회용 가져가기·배포 취소·다시 보기·권한·직원 하루 총량·담당 배정(6판)·상한 설정 권한(6판)',
  'd1_revoke_refund.sql': 'd1 — 회수와 자료 환불(재지급·NEEDS_OWNER·대표 정산·S·D 회수 잔액)·회수 시간',
  'd2_withdrawal.sql': 'd2 — 탈퇴(비결제 익명화·완전 삭제·회수 전 탈퇴)와 수령 행 FK SET NULL',
  'e_reports.sql': 'e — 보고(크레딧 흐름 회귀·쿠폰 줄·사용 가치·대시보드 couponC·계통 나눔·회수 미리보기)',
  'f_down.sql': 'f — 되돌리기 M4→M3→M2→M1(쿠폰 행이 있으면 멈춤, 없으면 성공·권한 행은 남음)',
}

function dollar(tag, text) {
  if (text.includes(`$${tag}$`)) throw new Error(`source contains $${tag}$`)
  return `$${tag}$${text}$${tag}$`
}

function countOf(text, part) {
  return text.split(part).length - 1
}

// 사본 만들기: 시간 제한 줄 바꿈 + (light 면) 구역 빼기
export function copyOf(key, { light = false } = {}) {
  let sql = read(SOURCES[key])
  const timeout = TIMEOUT_BLOCKS[key]
  if (countOf(sql, timeout) !== 1) throw new Error(`${key}: timeout block not found exactly once`)
  sql = sql.replace(timeout, REHEARSAL_TIMEOUT)
  if (light) {
    for (const cut of LIGHT_CUTS[key] ?? []) sql = sql.replace(cutSegment(sql, cut, key), `-- [rh30 light 사본: ${cut.label} 뺌]\n`)
  }
  return sql
}

export function cutSegment(sql, cut, key) {
  if (countOf(sql, cut.from) !== 1) throw new Error(`${key}: light cut '${cut.label}' start not found exactly once`)
  const start = sql.indexOf(cut.from)
  if (cut.to === null) return cut.from
  const end = sql.indexOf(cut.to, start + cut.from.length)
  if (end < 0) throw new Error(`${key}: light cut '${cut.label}' end not found`)
  return sql.slice(start, end + cut.to.length)
}

// M1 down 의 정책 DROP 구역(a_apply 맨 끝에서 따로 실행)
export const policyDropSection = () => cutSegment(read(SOURCES.D1), LIGHT_CUTS.D1.find((cut) => cut.label === '정책 DROP'), 'D1')

// ── 공통 머리: 거래·시간 제한·(f 는 잠금 먼저)·임시 표 ──────────────────────────────────────────────────────────────
function preludeHead({ title, when, lockFirst }) {
  return `-- 30번 묶음 리허설: ${title}
-- 생성 파일(손으로 고치지 않는다): node supabase/scripts/bundle30_rehearsal/generate.mjs 가 원본에서 만든다.
-- 실행: supabase db query --remote --yes -o json --file supabase/scripts/bundle30_rehearsal/<이 파일> (COMMIT 없음, 마지막 SELECT 가 결과)
-- 언제: ${when}
BEGIN;
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';
SET LOCAL transaction_timeout = '10s';
${lockFirst ? 'LOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE;\nLOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;\n' : ''}CREATE TEMP TABLE _rh_log (n serial PRIMARY KEY, test text NOT NULL, msg text NOT NULL, payload jsonb) ON COMMIT DROP;
CREATE TEMP TABLE _rh_ctx (k text PRIMARY KEY, v text) ON COMMIT DROP;
CREATE TEMP TABLE _rh_locks (n serial PRIMARY KEY, test text NOT NULL, lock text NOT NULL) ON COMMIT DROP;
-- 기존 표 = 이 파일이 시작할 때 있던 public 표(새 쿠폰 표·임시 표는 잠금 대조에서 빠진다)
CREATE TEMP TABLE _rh_rel0 ON COMMIT DROP AS SELECT c.oid FROM pg_class c WHERE c.relkind IN ('r', 'p') AND c.relnamespace = 'public'::regnamespace;
GRANT ALL ON _rh_log, _rh_ctx, _rh_locks, _rh_rel0 TO PUBLIC;
GRANT USAGE ON SEQUENCE _rh_log_n_seq, _rh_locks_n_seq TO PUBLIC;
`
}

// ── 도우미(거래 안에서만 산다). 쿠폰 표를 읽는 도우미는 PL/pgSQL(만들 때 표를 확인하지 않는다 — 표는 사본 적용 뒤에 생긴다) ─────────────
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
-- 동적 SQL 을 실행하고 'OK' 또는 'ERR 메시지 [SQLSTATE]' 를 돌려준다. 실패하면 그 문장의 변경은 되돌려진다.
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
-- 서비스 키 역할로 부르기(route 가 서비스 키로 부르는 함수 — 계획 8-4 역할)
CREATE FUNCTION pg_temp.svc(p_sql text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v text;
BEGIN
  SET LOCAL ROLE service_role;
  v := pg_temp.try_json(p_sql);
  RESET ROLE;
  RETURN v;
END $f$;
CREATE FUNCTION pg_temp.svc_sql(p_sql text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v text;
BEGIN
  SET LOCAL ROLE service_role;
  v := pg_temp.try_sql(p_sql);
  RESET ROLE;
  RETURN v;
END $f$;
CREATE FUNCTION pg_temp.js(p text) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN p LIKE 'OK %' THEN substr(p, 4)::jsonb END $f$;
-- 결과 요약: 'ERR …' 그대로, {ok:false, code} → 'FAIL code', {already:true} → 'ALREADY', {ok:true} → 'OK', 그 밖의 값은 원문
CREATE FUNCTION pg_temp.oc(p text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v jsonb;
BEGIN
  IF p IS NULL OR p NOT LIKE 'OK %' THEN
    RETURN p;
  END IF;
  v := substr(p, 4)::jsonb;
  IF jsonb_typeof(v) <> 'object' THEN
    RETURN p;
  ELSIF v ->> 'ok' = 'false' THEN
    RETURN 'FAIL ' || coalesce(v ->> 'code', '?');
  ELSIF v ->> 'already' = 'true' THEN
    RETURN 'ALREADY';
  ELSIF v ->> 'ok' = 'true' THEN
    RETURN 'OK';
  END IF;
  RETURN p;
END $f$;
CREATE FUNCTION pg_temp.want(p_raw text, p_prefix text, p_test text, p_msg text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v text := pg_temp.oc(p_raw);
BEGIN
  IF v IS NULL OR v NOT LIKE p_prefix || '%' THEN
    PERFORM pg_temp.fail(p_test, p_msg || ' — 기대 "' || p_prefix || '", 실제 "' || left(coalesce(p_raw, 'NULL'), 400) || '"');
  END IF;
  RETURN p_msg || ' → ' || CASE WHEN v LIKE 'OK {%' OR v LIKE 'OK [%' THEN 'OK' ELSE left(v, 120) END;
END $f$;
CREATE FUNCTION pg_temp.ensure(p_cond boolean, p_test text, p_msg text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF p_cond IS NOT TRUE THEN
    PERFORM pg_temp.fail(p_test, p_msg);
  END IF;
  RETURN p_msg;
END $f$;
CREATE FUNCTION pg_temp.md5_of(p_sig text) RETURNS text LANGUAGE sql AS $f$
  SELECT CASE WHEN to_regprocedure(p_sig) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(p_sig))) END
$f$;
-- 이 거래가 지금 쥔 기존 표 잠금(ShareUpdateExclusive 이상)
CREATE FUNCTION pg_temp.lock_list() RETURNS text[] LANGUAGE sql AS $f$
  SELECT COALESCE(array_agg(DISTINCT c.relname || ':' || l.mode), '{}')
    FROM pg_locks l JOIN pg_class c ON c.oid = l.relation
   WHERE l.pid = pg_backend_pid() AND l.locktype = 'relation' AND l.granted
     AND l.mode IN ('ShareUpdateExclusiveLock', 'ShareLock', 'ShareRowExclusiveLock', 'ExclusiveLock', 'AccessExclusiveLock')
     AND l.relation IN (SELECT r.oid FROM _rh_rel0 r)
$f$;
CREATE FUNCTION pg_temp.mode_rank(p_mode text) RETURNS integer LANGUAGE sql IMMUTABLE AS $f$
  SELECT CASE p_mode WHEN 'ShareUpdateExclusiveLock' THEN 4 WHEN 'ShareLock' THEN 5 WHEN 'ShareRowExclusiveLock' THEN 6
                     WHEN 'ExclusiveLock' THEN 7 WHEN 'AccessExclusiveLock' THEN 8 ELSE 0 END
$f$;
CREATE FUNCTION pg_temp.strip_key(p jsonb, p_key text) RETURNS jsonb LANGUAGE plpgsql IMMUTABLE AS $f$
BEGIN
  IF jsonb_typeof(p) = 'object' THEN
    RETURN COALESCE((SELECT jsonb_object_agg(e.k, pg_temp.strip_key(e.v, p_key)) FROM jsonb_each(p) AS e(k, v) WHERE e.k <> p_key), '{}'::jsonb);
  ELSIF jsonb_typeof(p) = 'array' THEN
    RETURN COALESCE((SELECT jsonb_agg(pg_temp.strip_key(a.v, p_key) ORDER BY a.i) FROM jsonb_array_elements(p) WITH ORDINALITY AS a(v, i)), '[]'::jsonb);
  END IF;
  RETURN p;
END $f$;

-- 시험 계정 역할·상태(이 도우미 밖에서 profiles 를 바꾸지 않는다 — 생성기가 확인)
CREATE FUNCTION pg_temp.set_admin(p_user uuid, p_role text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.profiles p SET is_admin = (p_role IS NOT NULL), admin_role = p_role
   WHERE p.id = p_user AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p.id AND u.email LIKE '%@test.com');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [role] @test.com 시험 계정이 아님: %', p_user;
  END IF;
END $f$;
CREATE FUNCTION pg_temp.mark_withdrawn(p_user uuid) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.profiles p SET withdrawn_at = now()
   WHERE p.id = p_user AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p.id AND u.email LIKE '%@test.com');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [role] @test.com 시험 계정이 아님: %', p_user;
  END IF;
END $f$;
CREATE FUNCTION pg_temp.set_perms(p_user uuid, p_perms text[]) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p_user AND u.email LIKE '%@test.com') THEN
    RAISE EXCEPTION 'RH FAIL [role] @test.com 시험 계정이 아님: %', p_user;
  END IF;
  DELETE FROM public.admin_permission_grants WHERE user_id = p_user;
  INSERT INTO public.admin_permission_grants (user_id, permission, granted_by)
  SELECT p_user, x, pg_temp.uid('T1') FROM unnest(p_perms) AS x;
END $f$;
CREATE FUNCTION pg_temp.staff(p_user uuid, p_perms text[]) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  PERFORM pg_temp.set_admin(p_user, 'staff');
  PERFORM pg_temp.set_perms(p_user, p_perms);
END $f$;
-- 거래 행 하나 + 잔액 재계산(가짜 충전·가짜 구매가 원장과 profiles.credits 를 맞춰 두게)
CREATE FUNCTION pg_temp.ledger(p_user uuid, p_type text, p_amount integer, p_source uuid, p_resource text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE
  v_balance integer;
BEGIN
  SELECT COALESCE(sum(s.remaining_credits), 0)::integer INTO v_balance
    FROM public.credit_sources s
   WHERE s.user_id = p_user AND s.status IN ('active', 'pending_refund') AND (s.expires_at IS NULL OR s.expires_at > now());
  UPDATE public.profiles p SET credits = v_balance
   WHERE p.id = p_user AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p.id AND u.email LIKE '%@test.com');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [ledger] @test.com 시험 계정이 아님: %', p_user;
  END IF;
  INSERT INTO public.credit_transactions (user_id, type, amount, balance_after, description, source_id, resource_type)
  VALUES (p_user, p_type, p_amount, v_balance, 'rh30 리허설', p_source, p_resource);
END $f$;
CREATE FUNCTION pg_temp.delete_test_profile(p_user uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p_user AND u.email LIKE '%@test.com') THEN
    RAISE EXCEPTION 'RH FAIL [delete] @test.com 시험 계정이 아님: %', p_user;
  END IF;
  RETURN pg_temp.svc_sql(format('DELETE FROM public.profiles WHERE id = %L::uuid', p_user));
END $f$;

-- 쿠폰 설정(거래 안에서 postgres 로 — 기존 키만 바꾼다)
CREATE FUNCTION pg_temp.policy() RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT s.value FROM public.system_settings s WHERE s.key = 'coupon_policy');
END $f$;
CREATE FUNCTION pg_temp.policy_patch(p jsonb) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.system_settings SET value = value || p WHERE key = 'coupon_policy';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [policy] coupon_policy 없음';
  END IF;
END $f$;

-- 쿠폰 함수 부르기(서비스 키 역할, 메타 {"rh":"rh30"})
CREATE FUNCTION pg_temp.create_sql(p_actor uuid, p_kind text, p_credits integer, p_max integer, p_count integer, p_validity integer, p_once boolean, p_key text)
RETURNS text LANGUAGE sql AS $f$
  SELECT format('SELECT public.create_coupon(%L::uuid, %L, %L, %s, %s, %s, %s, %s, NULL, NULL, %L, %L, %L::jsonb)',
    p_actor, p_kind, 'rh30 리허설 쿠폰', p_credits, COALESCE(p_max::text, 'NULL'), COALESCE(p_count::text, 'NULL'),
    COALESCE(p_validity::text, 'NULL'), COALESCE(p_once::text, 'NULL'), 'rh30', p_key, '{"rh": "rh30"}')
$f$;
CREATE FUNCTION pg_temp.new_coupon(p_actor uuid, p_kind text, p_credits integer, p_n integer, p_validity integer DEFAULT 30, p_once boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v text;
BEGIN
  v := pg_temp.svc(pg_temp.create_sql(p_actor, p_kind, p_credits, CASE WHEN p_kind = 'shared' THEN p_n END,
                                      CASE WHEN p_kind = 'single_use' THEN p_n END, p_validity, p_once, 'rh30-c-' || gen_random_uuid()));
  IF pg_temp.oc(v) IS DISTINCT FROM 'OK' THEN
    PERFORM pg_temp.fail('coupon', '쿠폰 만들기 실패: ' || left(v, 300));
  END IF;
  RETURN (pg_temp.js(v) ->> 'coupon_id')::uuid;
END $f$;
CREATE FUNCTION pg_temp.shared_code(p_coupon uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT k.code FROM public.coupon_codes k WHERE k.coupon_id = p_coupon AND k.status = 'shared');
END $f$;
CREATE FUNCTION pg_temp.unused_code() RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v text;
BEGIN
  LOOP
    v := public.coupon_generate_code();
    EXIT WHEN NOT EXISTS (SELECT 1 FROM public.coupon_codes k WHERE k.code = v);
  END LOOP;
  RETURN v;
END $f$;
CREATE FUNCTION pg_temp.redeem(p_user uuid, p_code text, p_key uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.redeem_coupon(%L::uuid, %L, %L::uuid, %L::jsonb)', p_user, p_code, p_key, '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.take(p_actor uuid, p_coupon uuid, p_count integer, p_key text, p_admin uuid DEFAULT NULL, p_name text DEFAULT NULL)
RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.take_coupon_codes(%L::uuid, %L::uuid, %s, %L, %L::uuid, %L, %L, %L::jsonb)',
    p_actor, p_coupon, p_count, 'rh30 배포 메모', p_admin, p_name, p_key, '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.gen(p_actor uuid, p_coupon uuid, p_count integer) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.generate_coupon_codes(%L::uuid, %L::uuid, %s, %L, %L, %L::jsonb)',
    p_actor, p_coupon, p_count, 'rh30', 'rh30-g-' || gen_random_uuid(), '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.cancel(p_actor uuid, p_ids uuid[]) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.cancel_coupon_code_distribution(%L::uuid, %L::uuid[], %L, %L::jsonb)',
    p_actor, p_ids, 'rh30 배포 취소', '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.reveal(p_actor uuid, p_coupon uuid, p_distribution uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.reveal_taken_coupon_codes(%L::uuid, %L::uuid, %L::uuid, %L::jsonb)',
    p_actor, p_coupon, p_distribution, '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.assign(p_actor uuid, p_distribution uuid, p_revision integer, p_admin uuid, p_name text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.set_coupon_distribution_assignee(%L::uuid, %L::uuid, %s, %L::uuid, %L, %L, %L::jsonb)',
    p_actor, p_distribution, p_revision, p_admin, p_name, 'rh30 담당 변경', '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.status(p_actor uuid, p_coupon uuid, p_action text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.set_coupon_status(%L::uuid, %L::uuid, %L, %L, %L::jsonb)',
    p_actor, p_coupon, p_action, 'rh30', '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.revoke(p_actor uuid, p_coupon uuid, p_redemption uuid, p_key text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.revoke_coupon_credits(%L::uuid, %L::uuid, %L::uuid, %L, %L, %L::jsonb)',
    p_actor, p_coupon, p_redemption, 'rh30 회수', p_key, '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.preview(p_actor uuid, p_coupon uuid, p_redemption uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.preview_coupon_revoke(%L::uuid, %L::uuid, %L::uuid)', p_actor, p_coupon, p_redemption));
END $f$;
CREATE FUNCTION pg_temp.set_policy(p_actor uuid, p_version integer, p_value jsonb) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.set_coupon_policy(%L::uuid, %s, %L::jsonb, %L, %L::jsonb)',
    p_actor, p_version, p_value, 'rh30 상한 변경', '{"rh": "rh30"}'));
END $f$;
-- 직원 하루 내보내기 합(쿠폰 함수와 같은 식)
CREATE FUNCTION pg_temp.day_used(p_actor uuid) RETURNS bigint LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT COALESCE(sum(a.amount), 0) FROM public.admin_audit_log a
           WHERE a.actor_id = p_actor
             AND ((a.action = 'coupon_create' AND a.details ->> 'kind' = 'shared') OR a.action = 'coupon_codes_take')
             AND a.created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Seoul') AT TIME ZONE 'Asia/Seoul'));
END $f$;
CREATE FUNCTION pg_temp.redemption(p_coupon uuid, p_user uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT r.id FROM public.coupon_redemptions r WHERE r.coupon_id = p_coupon AND r.user_id = p_user ORDER BY r.redeemed_at, r.id LIMIT 1);
END $f$;
CREATE FUNCTION pg_temp.src(p_redemption uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT r.credit_source_id FROM public.coupon_redemptions r WHERE r.id = p_redemption);
END $f$;
CREATE FUNCTION pg_temp.rem(p_source uuid) RETURNS integer LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT s.remaining_credits FROM public.credit_sources s WHERE s.id = p_source);
END $f$;
CREATE FUNCTION pg_temp.reissued_of(p_source uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT l.source_id FROM public.market_refund_reissued_sources l WHERE l.original_source_id = p_source ORDER BY l.created_at, l.source_id LIMIT 1);
END $f$;

-- 가짜 충전(유료 원천 365일): 가짜 요금제 → 주문 만들기(서비스 키) → 완료·결제사 결제 통보 표시 → 원천·거래 행. 표지: 요금제 이름·주문 번호 'rh30-…'
CREATE FUNCTION pg_temp.fake_charge(p_user uuid, p_credits integer) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_plan uuid;
  v_key uuid := gen_random_uuid();
  v_order uuid;
  v_source uuid;
  v_r text;
BEGIN
  INSERT INTO public.pricing_plans (name, credits, price, is_active, sort_order)
  VALUES ('rh30 리허설 요금제', p_credits, p_credits, false, 9999) RETURNING id INTO v_plan;
  v_r := pg_temp.svc_sql(format('SELECT public.prepare_payment_order(%L::uuid, %L::uuid, %L, %L::uuid, %L, %L, %s, %s, %L, %L, %L, %L, %L, now() + interval %L, 0, %s, NULL, %L)',
    p_user, v_key, 'payapp', v_plan, 'rh30-' || v_key, 'rh30 리허설 요금제', p_credits, p_credits, 'live', 'rh30', 'rh30-' || v_key,
    'rh30-c-' || v_key, 'rh30-x-' || v_key, '30 minutes', round(p_credits::numeric / 11)::integer, pg_temp.ctx('pm')));
  IF v_r <> 'OK' THEN
    PERFORM pg_temp.fail('charge', '가짜 충전 주문 만들기 실패: ' || v_r);
  END IF;
  SELECT o.id INTO v_order FROM public.payment_orders o WHERE o.order_id = 'rh30-' || v_key;
  UPDATE public.payment_orders SET status = 'completed', approved_at = now() WHERE id = v_order;
  INSERT INTO public.payment_provider_transactions (payment_order_id, provider, provider_merchant_id, provider_transaction_id, paid_amount, paid_feedback_recorded_at)
  VALUES (v_order, 'payapp', 'rh30', 'rh30-' || v_key, p_credits, now());
  INSERT INTO public.credit_sources (user_id, plan_id, initial_credits, remaining_credits, status, source_category, payment_order_id, expires_at)
  VALUES (p_user, v_plan, p_credits, p_credits, 'active', 'plan_purchase', v_order, now() + interval '365 days') RETURNING id INTO v_source;
  PERFORM pg_temp.ledger(p_user, 'purchase', p_credits, v_source, 'rh30_charge');
  RETURN v_source;
END $f$;
-- 자료 구매: 실제 차감 함수 consume_credits(만료 빠른 원천부터) + 주문 행(credit_consumptions = 차감 결과). 상품은 setup 이 고른 기존 상품.
CREATE FUNCTION pg_temp.buy(p_user uuid, p_amount integer) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v jsonb;
  v_id uuid := gen_random_uuid();
BEGIN
  v := public.consume_credits(p_user, p_amount, 'market_purchase_subproduct_v2', pg_temp.uid('item'), 'rh30 리허설 구매');
  INSERT INTO public.market_purchase_orders (id, workspace_subject, user_id, item_id, purchase_type, idempotency_key, original_price_credits,
                                             charged_credits, credit_consumptions, status)
  VALUES (v_id, pg_temp.ctx('subject'), p_user, pg_temp.uid('item'), 'subproduct', 'rh30-' || v_id, p_amount, p_amount, v -> 'consumptions', 'completed');
  RETURN v_id;
END $f$;
-- 원천을 정해 차감한 주문(보고 시험용 — 차감 순서와 무관하게 몫을 고정). p_parts = [{"s": 원천, "a": 양}], p_key = 'source_id' | 'sourceId'
CREATE FUNCTION pg_temp.buy_from(p_user uuid, p_parts jsonb, p_key text) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_id uuid := gen_random_uuid();
  v_part jsonb;
  v_total integer := 0;
  v_cons jsonb := '[]'::jsonb;
BEGIN
  FOR v_part IN SELECT x FROM jsonb_array_elements(p_parts) AS x LOOP
    UPDATE public.credit_sources SET remaining_credits = remaining_credits - (v_part ->> 'a')::integer WHERE id = (v_part ->> 's')::uuid;
    INSERT INTO public.credit_consumption (user_id, source_id, amount, resource_type, resource_id, description)
    VALUES (p_user, (v_part ->> 's')::uuid, (v_part ->> 'a')::integer, 'market_purchase_subproduct_v2', pg_temp.uid('item'), 'rh30 리허설 구매');
    v_cons := v_cons || jsonb_build_array(jsonb_build_object(p_key, v_part ->> 's', 'amount', (v_part ->> 'a')::integer));
    v_total := v_total + (v_part ->> 'a')::integer;
  END LOOP;
  INSERT INTO public.market_purchase_orders (id, workspace_subject, user_id, item_id, purchase_type, idempotency_key, original_price_credits,
                                             charged_credits, credit_consumptions, status)
  VALUES (v_id, pg_temp.ctx('subject'), p_user, pg_temp.uid('item'), 'subproduct', 'rh30-' || v_id, v_total, v_total, v_cons, 'completed');
  PERFORM pg_temp.ledger(p_user, 'consume', -v_total, NULL, 'market_purchase_subproduct_v2');
  RETURN v_id;
END $f$;
CREATE FUNCTION pg_temp.refund_req(p_order uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO public.market_refund_requests (workspace_subject, user_id, item_id, target_kind, order_id, requested_refund_credits, status, refund_kind, reason)
  SELECT o.workspace_subject, o.user_id, o.item_id, 'v2_order', o.id, o.charged_credits, 'pending', 'full', 'rh30'
    FROM public.market_purchase_orders o WHERE o.id = p_order
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
CREATE FUNCTION pg_temp.approve(p_request uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.approve_market_refund(%L::uuid, %L::uuid, %L, NULL)', p_request, pg_temp.uid('T1'), 'rh30'));
END $f$;
CREATE FUNCTION pg_temp.settle(p_request uuid, p_items jsonb) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.settle_market_refund_by_owner(%L::uuid, %L::uuid, %L::jsonb, %L, NULL)',
    p_request, pg_temp.uid('T1'), p_items, 'rh30'));
END $f$;
CREATE FUNCTION pg_temp.split(p_order uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.market_order_credit_origin_split(%L::uuid)', p_order));
END $f$;
CREATE FUNCTION pg_temp.flow(p_from timestamptz, p_to timestamptz) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE
  v text := pg_temp.svc(format('SELECT public.report_credit_flow(%L::timestamptz, %L::timestamptz)', p_from, p_to));
BEGIN
  IF v NOT LIKE 'OK %' THEN
    PERFORM pg_temp.fail('flow', 'report_credit_flow 실패: ' || v);
  END IF;
  RETURN pg_temp.js(v);
END $f$;
CREATE FUNCTION pg_temp.flow_line(p_flow jsonb, p_line text, p_category text) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$
  SELECT x FROM jsonb_array_elements(p_flow -> 'lines') AS x
   WHERE x ->> 'line' = p_line AND (x ->> 'category') IS NOT DISTINCT FROM p_category LIMIT 1
$f$;
-- 대시보드(report_market_daily) 기간 합: 구매 n·c·couponC, 환불 n·c·couponC(두 과목·모든 날)
CREATE FUNCTION pg_temp.daily_tot(p_from timestamptz, p_to timestamptz) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE
  v text;
BEGIN
  v := pg_temp.svc(format('WITH r AS (SELECT * FROM public.report_market_daily(%L::timestamptz, %L::timestamptz, NULL)), '
    || 'p AS (SELECT k.v FROM r, jsonb_each(r.purchases) AS s(code, body), jsonb_each(s.body) AS k(kind, v)), '
    || 'f AS (SELECT s.body AS v FROM r, jsonb_each(r.refunds) AS s(code, body)) '
    || 'SELECT jsonb_build_object(''pn'', (SELECT COALESCE(sum((p.v ->> ''n'')::bigint), 0) FROM p), ''pc'', (SELECT COALESCE(sum((p.v ->> ''c'')::bigint), 0) FROM p), '
    || '''pcc'', (SELECT COALESCE(sum((p.v ->> ''couponC'')::bigint), 0) FROM p), ''rn'', (SELECT COALESCE(sum((f.v ->> ''n'')::bigint), 0) FROM f), '
    || '''rc'', (SELECT COALESCE(sum((f.v ->> ''c'')::bigint), 0) FROM f), ''rcc'', (SELECT COALESCE(sum((f.v ->> ''couponC'')::bigint), 0) FROM f))',
    p_from, p_to));
  IF v NOT LIKE 'OK %' THEN
    PERFORM pg_temp.fail('daily', 'report_market_daily 실패: ' || v);
  END IF;
  RETURN pg_temp.js(v);
END $f$;
-- 탈퇴(비결제): 대표가 기록한 이메일 요청(동의 금액 = 지금 소멸 대상) → 대표 익명화(서비스 키)
CREATE FUNCTION pg_temp.withdraw_request(p_user uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_total integer := (public.member_withdrawal_facts(p_user, false) -> 'balance' ->> 'forfeitTotal')::integer;
  v_id uuid;
BEGIN
  INSERT INTO public.member_withdrawal_requests (user_id, channel, requester_kind, notice_text, notice_sha256, expected_balance,
                                                 expected_forfeit_paid, expected_forfeit_free, recorded_by, status)
  VALUES (p_user, 'email', 'self', 'rh30 리허설 탈퇴 고지', repeat('0', 64), v_total, 0, v_total, pg_temp.uid('T1'), 'pending')
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
CREATE FUNCTION pg_temp.anonymize(p_user uuid, p_request uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.anonymize_member(%L::uuid, %L::uuid, %L, %L::uuid, NULL, NULL, false, %L, %L, NULL, true)',
    pg_temp.uid('T1'), p_user, 'owner', p_request, 'rh30', 'rh30-wd-' || gen_random_uuid()));
END $f$;
`

// ── 계정·상품·결제수단(읽기만) ─────────────────────────────────────────────────────────────────────────────────────
function setupBlock({ need, needN = false, needU = false, needItem = false, needPm = false }) {
  return `
-- ===== 계정(@test.com 시험 계정)${needN ? '·비결제 계정 N' : ''}${needU ? '·회원 U' : ''}${needItem ? '·상품' : ''}${needPm ? '·결제수단' : ''}(읽기만) =====
DO $rh_setup$
DECLARE
  v_pool uuid[];
  v_n uuid;
  v_u uuid;
  v_item record;
  v_pm text;
  i integer;
BEGIN
  -- 비관리자·탈퇴 안 한 @test.com 계정. 결제·결제 시도가 없는 계정을 뒤로 둔다(대표 역할 T1 이 비결제 계정이 되지 않게).
  SELECT COALESCE(array_agg(x.id ORDER BY x.nonpay, x.created_at, x.id), '{}') INTO v_pool
    FROM (SELECT p.id, u.created_at,
                 (NOT EXISTS (SELECT 1 FROM public.payment_orders o WHERE o.user_id = p.id)
                  AND NOT EXISTS (SELECT 1 FROM public.checkout_attempts a WHERE a.user_id = p.id)) AS nonpay
            FROM public.profiles p JOIN auth.users u ON u.id = p.id
           WHERE u.email LIKE '%@test.com' AND p.withdrawn_at IS NULL AND p.is_admin IS NOT TRUE) x;
  IF cardinality(v_pool) < ${need} THEN
    RAISE EXCEPTION 'RH FAIL [setup] @test.com 시험 계정이 모자람(%개, 필요 ${need}) — 실회원 id 로 대신하지 않고 멈춘다', cardinality(v_pool);
  END IF;
  FOR i IN 1 .. LEAST(cardinality(v_pool), 5) LOOP
    PERFORM pg_temp.ctx_set('T' || i, v_pool[i]::text);
  END LOOP;
${needN ? `  -- 비결제 계정 N(5회차 minor (9) 대상 조건): 결제 주문·결제 시도 0, 탈퇴 판정이 비결제·완전 삭제 가능. T1(대표 역할)과 다른 계정.
  --   운영 시험 계정 중 이 조건을 맞는 계정은 1개뿐이라(2026-12-03 건수 조회) d2 의 세 경우가 경우마다 되돌려(SAVEPOINT) 같은 계정을 다시 쓴다.
  SELECT x.id INTO v_n
    FROM unnest(v_pool) WITH ORDINALITY AS x(id, n)
   WHERE x.n > 1
     AND NOT EXISTS (SELECT 1 FROM public.payment_orders o WHERE o.user_id = x.id)
     AND NOT EXISTS (SELECT 1 FROM public.checkout_attempts a WHERE a.user_id = x.id)
     AND (public.member_withdrawal_facts(x.id, true) ->> 'hadPayment') = 'false'
     AND (public.member_withdrawal_facts(x.id, true) ->> 'fullDeleteAllowed') = 'true'
     AND NOT EXISTS (SELECT 1 FROM public.member_withdrawal_requests w WHERE w.user_id = x.id AND w.status = 'pending')
   ORDER BY x.n DESC
   LIMIT 1;
  IF v_n IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] 결제·결제 시도가 없는 @test.com 시험 계정이 없음(T1 제외) — 탈퇴 경우를 돌릴 수 없다';
  END IF;
  PERFORM pg_temp.ctx_set('N', v_n::text);
  -- 2026-12-03 첫 운영 리허설: N 에 2026-04-17 부터 'running' 으로 멈춘 생성 작업 1건이 있어 anonymize_member 가
  --   MEMBER_WITHDRAW_IN_PROGRESS(generationJobs) 로 거절했다(쿠폰과 무관한 기존 시험 데이터). 이 거래 안에서만 'cancelled' 로 두고
  --   (ROLLBACK 으로 원래대로) 탈퇴 판정의 진행 중 합이 0 인지 확인한다. 대상은 @test.com 시험 계정 N 의 행뿐이다.
  UPDATE public.generate_listboard_generation_jobs j SET status = 'cancelled'
   WHERE j.user_id = v_n AND j.status IN ('queued', 'running')
     AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id = v_n AND u.email LIKE '%@test.com');
  IF (public.member_withdrawal_facts(v_n, true) ->> 'inProgressTotal')::integer <> 0 THEN
    RAISE EXCEPTION 'RH FAIL [setup] 시험 계정 N 에 진행 중 항목이 남음: %', public.member_withdrawal_facts(v_n, true) -> 'inProgress';
  END IF;
` : ''}${needU ? `  -- 회원 U: T2~T5 중 이틀 안에 끝나는 쓸 수 있는 원천이 없는 계정(쿠폰 원천 유효기간 1일이 가장 먼저 쓰이게 — consume_credits 는 만료 빠른 원천부터)
  SELECT x.id INTO v_u
    FROM unnest(v_pool) WITH ORDINALITY AS x(id, n)
   WHERE x.n BETWEEN 2 AND 5
     AND NOT EXISTS (SELECT 1 FROM public.credit_sources s
                      WHERE s.user_id = x.id AND s.status = 'active' AND s.remaining_credits > 0
                        AND s.expires_at IS NOT NULL AND s.expires_at <= now() + interval '2 days')
   ORDER BY x.n
   LIMIT 1;
  IF v_u IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] 이틀 안에 끝나는 크레딧이 없는 시험 계정(T2~T5)이 없음';
  END IF;
  PERFORM pg_temp.ctx_set('U', v_u::text);
` : ''}${needItem ? `  -- 가짜 주문이 가리킬 기존 상품(주문 FK — 상품은 읽기만)
  SELECT i.id, i.workspace_subject INTO v_item FROM public.market_items i ORDER BY i.id LIMIT 1;
  IF v_item.id IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] 상품 행 없음(가짜 주문의 FK)';
  END IF;
  PERFORM pg_temp.ctx_set('item', v_item.id::text);
  PERFORM pg_temp.ctx_set('subject', v_item.workspace_subject);
` : ''}${needPm ? `  SELECT pm.code INTO v_pm FROM public.payment_methods pm WHERE pm.provider = 'payapp' AND pm.is_enabled ORDER BY pm.code LIMIT 1;
  IF v_pm IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] 켜진 페이앱 결제수단 없음(가짜 충전 주문)';
  END IF;
  PERFORM pg_temp.ctx_set('pm', v_pm);
` : ''}  INSERT INTO _rh_log (test, msg) VALUES ('setup', '시험 계정 ' || cardinality(v_pool) || '개(필요 ${need})${needN ? '·비결제 계정 N' : ''}${needU ? '·회원 U' : ''}${needItem ? '·상품' : ''}${needPm ? '·결제수단' : ''} 확인');
END
$rh_setup$;
`
}

function isolatedCase(tag, test, body) {
  return `
DO $${tag}$
DECLARE
  v_log text[] := '{}';
  v_locks text[] := '{}';
  v_r text; v_r2 text;
  v_j jsonb; v_j2 jsonb; v_j3 jsonb;
  v_t1 uuid := pg_temp.uid('T1'); v_t2 uuid := pg_temp.uid('T2'); v_t3 uuid := pg_temp.uid('T3');
  v_t4 uuid := pg_temp.uid('T4'); v_t5 uuid := pg_temp.uid('T5');
  v_u uuid := pg_temp.uid('U'); v_n uuid := pg_temp.uid('N');
  v_c1 uuid; v_c2 uuid; v_c3 uuid;
  v_d1 uuid; v_d2 uuid; v_d3 uuid;
  v_k1 uuid := gen_random_uuid(); v_k2 uuid := gen_random_uuid();
  v_key text; v_code text; v_code2 text;
  v_id1 uuid; v_id2 uuid; v_id3 uuid;
  v_s1 uuid; v_s2 uuid; v_s3 uuid; v_sp uuid;
  v_o1 uuid; v_o2 uuid; v_o3 uuid; v_o4 uuid;
  v_q1 uuid; v_q2 uuid;
  v_x bigint; v_x2 bigint; v_i integer;
  v_at timestamptz;
  v_from timestamptz := now() - interval '2 days';
  v_to timestamptz := now() + interval '1 day';
BEGIN
  BEGIN
${body}
    RESET ROLE;
    v_locks := pg_temp.lock_list();
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT ${sqlString(test)}, m FROM unnest(v_log) m;
  INSERT INTO _rh_locks (test, lock) SELECT ${sqlString(test)}, x FROM unnest(v_locks) x;
END
$${tag}$;
`
}
const sqlString = (text) => `'${text.replaceAll("'", "''")}'`

// ── 파일 끝: 경우 밖 흔적·잠금·시간 ─────────────────────────────────────────────────────────────────────────────────
const LEFTOVER = `
-- ===== Z: 경우 밖에 남은 리허설 흔적 없음(ROLLBACK 전) =====
DO $rh_leftover$
BEGIN
  IF (SELECT count(*) FROM public.coupons) <> 0 OR (SELECT count(*) FROM public.coupon_redemptions) <> 0
     OR (SELECT count(*) FROM public.credit_sources s WHERE s.source_category = 'coupon') <> 0
     OR (SELECT count(*) FROM public.admin_permission_grants g WHERE left(g.permission, 8) = 'coupons.') <> 0
     OR (SELECT count(*) FROM public.profiles p
          WHERE p.id IN (SELECT c.v::uuid FROM _rh_ctx c WHERE c.k IN ('T1', 'T2', 'T3', 'T4', 'T5', 'N', 'U'))
            AND (p.is_admin IS TRUE OR p.withdrawn_at IS NOT NULL)) <> 0
     OR (SELECT count(*) FROM public.pricing_plans pp WHERE pp.name = 'rh30 리허설 요금제') <> 0
     OR (SELECT count(*) FROM public.payment_orders o WHERE o.order_id LIKE 'rh30-%') <> 0
     OR (SELECT count(*) FROM public.market_refund_requests r WHERE r.reason = 'rh30') <> 0
     OR (SELECT count(*) FROM public.admin_events e WHERE e.kind = 'coupon_policy_changed') <> 0
     OR (SELECT s.value -> 'redeemEnabled' FROM public.system_settings s WHERE s.key = 'coupon_policy') IS DISTINCT FROM 'false'::jsonb THEN
    RAISE EXCEPTION 'RH FAIL [Z] 경우 밖에 남은 리허설 행·바뀐 역할·설정이 있다';
  END IF;
  INSERT INTO _rh_log (test, msg) VALUES ('Z', '경우 밖 흔적 없음: 쿠폰·수령·쿠폰 원천·coupons.* 권한 행 0, 시험 계정 역할 그대로, 가짜 요금제·주문·환불 요청·대표 알림 0, 회원 입력 꺼짐');
END
$rh_leftover$;
`
function finishBlock(name) {
  return `
-- ===== 잠금·시간(계획 8-4 통과 기준: 기존 표 잠금 = 기대 목록, 걸린 시간 ≤ 10초) =====
DO $rh_finish$
DECLARE
  v_expected constant text := ${sqlString(EXPECTED_LOCKS[name])};
  v_raw text;
  v_eff text;
  v_ms numeric;
BEGIN
  INSERT INTO _rh_locks (test, lock) SELECT 'top', x FROM unnest(pg_temp.lock_list()) x;
  SELECT string_agg(DISTINCT l.lock, ', ' ORDER BY l.lock) INTO v_raw FROM _rh_locks l;
  SELECT string_agg(t.rel || ':' || t.mode, ', ' ORDER BY t.rel) INTO v_eff
    FROM (SELECT split_part(l.lock, ':', 1) AS rel,
                 (array_agg(split_part(l.lock, ':', 2) ORDER BY pg_temp.mode_rank(split_part(l.lock, ':', 2)) DESC))[1] AS mode
            FROM _rh_locks l GROUP BY 1) t;
  v_ms := round(extract(epoch FROM clock_timestamp() - now()) * 1000);
  INSERT INTO _rh_log (test, msg, payload) VALUES ('locks', '기존 표 잠금(표별 가장 강한 단계): ' || COALESCE(v_eff, '없음'),
    jsonb_build_object('raw', v_raw, 'effective', v_eff, 'expected', v_expected));
  INSERT INTO _rh_log (test, msg, payload) VALUES ('time', '걸린 시간 ' || v_ms || 'ms(ROLLBACK 전)', jsonb_build_object('ms', v_ms));
  IF v_eff IS DISTINCT FROM v_expected THEN
    PERFORM pg_temp.fail('locks', '기존 표 잠금이 기대와 다름: ' || COALESCE(v_eff, '없음') || ' / 기대 ' || v_expected || ' / 전체 ' || COALESCE(v_raw, ''));
  END IF;
  IF v_ms > 10000 THEN
    PERFORM pg_temp.fail('time', '10초 넘음(' || v_ms || 'ms) — 경우를 나눈다');
  END IF;
END
$rh_finish$;
`
}
const FOOT = `
SELECT n, test, msg, payload FROM _rh_log ORDER BY n;
ROLLBACK;
`
const ENABLE = `    PERFORM pg_temp.set_admin(v_t1, 'owner');
    PERFORM pg_temp.policy_patch('{"redeemEnabled": true}');`

// ── a: 적용 ────────────────────────────────────────────────────────────────────────────────────────────────────
const A1 = isolatedCase('rh_a1', 'A1', `
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM pg_policies p WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
        AND p.policyname IN ('system_settings_coupon_policy_no_client_write', 'system_settings_coupon_content_no_client_write')) = 2, 'A1',
      '설정 쓰기 막기 정책 2개(M1 전체 사본)');
    v_log := v_log || pg_temp.ensure((pg_temp.policy() ->> 'redeemEnabled') = 'false' AND (pg_temp.policy() ->> 'version') = '1'
      AND (pg_temp.policy() ->> 'staffDailyTotalCredits') = '50000', 'A1', '상한 설정: 판 1·회원 입력 꺼짐·직원 하루 총량 50,000(4-4 기본값)');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM pg_constraint c WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
        AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass) AND c.confdeltype = 'n') = 2, 'A1',
      '수령 표 → 원천·회원 FK 2개(SET NULL — M4 사본)');
    v_log := v_log || pg_temp.want(pg_temp.svc_sql('SELECT count(*) FROM public.coupon_codes'), 'ERR permission denied', 'A1',
      'service_role: 번호 표 직접 읽기 → 권한 오류');
    v_log := v_log || pg_temp.want(pg_temp.svc_sql('SELECT count(*) FROM public.coupons, public.coupon_redemptions, public.coupon_distributions'), 'OK', 'A1',
      'service_role: 쿠폰·수령·배포 표 읽기');
    v_log := v_log || pg_temp.want(pg_temp.svc_sql('SELECT public.coupon_policy_value()'), 'ERR permission denied', 'A1',
      'service_role: 내부 도우미 실행 권한 없음');
    v_log := v_log || pg_temp.want(pg_temp.svc_sql('INSERT INTO public.coupon_redeem_attempts (user_id, result_code, reason, counted) VALUES (gen_random_uuid(), ''X'', ''format'', true)'),
      'ERR permission denied', 'A1', 'service_role: 입력 기록 표 직접 쓰기 → 권한 오류');`)
const AZ = isolatedCase('rh_az', 'AZ', `
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_m1_down_policy')), 'OK', 'AZ', 'M1 down 의 정책 DROP 구역(설정 잠금은 이 파일이 이미 쥠)');
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM pg_policies p WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
        AND p.policyname IN ('system_settings_coupon_policy_no_client_write', 'system_settings_coupon_content_no_client_write'))
      AND (SELECT count(*) FROM pg_policies p WHERE p.schemaname = 'public' AND p.tablename = 'system_settings' AND p.policyname LIKE 'system%no_client_write') = 12,
      'AZ', '쿠폰 정책 2개만 사라지고 기존 정책 12개는 그대로');`)

// ── b: 회원 받기 ───────────────────────────────────────────────────────────────────────────────────────────────
const B1 = isolatedCase('rh_b1', 'B1', `
${ENABLE}
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 1000, 2);
    v_code := pg_temp.shared_code(v_c1);
    v_log := v_log || pg_temp.ensure(v_code ~ '^[23456789ABCDEFGHJKMNPQRSTVWXYZ]{12}$', 'B1', '공용 쿠폰(2명) 번호 12자');
    -- (1) A·B 받기 → C 소진
    v_r := pg_temp.redeem(v_t2, lower(substr(v_code, 1, 4)) || '-' || substr(v_code, 5, 4) || ' ' || substr(v_code, 9), v_k1);
    v_log := v_log || pg_temp.want(v_r, 'OK', 'B1', 'A 받기(소문자·하이픈·공백 섞어 입력 — 정규화)');
    v_id1 := (pg_temp.js(v_r) ->> 'redemption_id')::uuid;
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t3, v_code, v_k2), 'OK', 'B1', 'B 받기');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t4, v_code, gen_random_uuid()), 'FAIL COUPON_EXHAUSTED', 'B1', 'C 받기 → 소진');
    v_log := v_log || pg_temp.ensure((SELECT string_agg(a.reason || ':' || a.counted, ',') FROM public.coupon_redeem_attempts a WHERE a.user_id = v_t4) = 'exhausted:false',
      'B1', 'C 실패 기록 1건(exhausted, 세지 않음)');
    -- (2) A 새 요청 키 → 이미 받음·기록 없음, 같은 요청 키 → already
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t2, v_code, gen_random_uuid()), 'FAIL COUPON_ALREADY_REDEEMED', 'B1',
      'A 새 요청 키로 다시 → 이미 받음(소진 뒤라도 EXHAUSTED 아님 — 5-6 9 (b))');
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM public.coupon_redeem_attempts a WHERE a.user_id = v_t2), 'B1', 'A 실패 기록 없음');
    v_r := pg_temp.redeem(v_t2, v_code, v_k1);
    v_log := v_log || pg_temp.want(v_r, 'ALREADY', 'B1', 'A 같은 요청 키 재전송 → already');
    v_log := v_log || pg_temp.ensure((pg_temp.js(v_r) ->> 'redemption_id')::uuid = v_id1 AND (pg_temp.js(v_r) ->> 'revoked') = 'false', 'B1',
      '재전송 결과: 같은 수령 id·회수 아님');
    -- (2-1) 중지 중 D 6번 → 모두 UNAVAILABLE(세지 않음), RATE_LIMITED 아님 → 재개
    v_log := v_log || pg_temp.want(pg_temp.status(v_t1, v_c1, 'pause'), 'OK', 'B1', '대표 중지');
    FOR v_i IN 1 .. 6 LOOP
      v_r := pg_temp.redeem(v_t5, v_code, gen_random_uuid());
      IF pg_temp.oc(v_r) IS DISTINCT FROM 'FAIL COUPON_UNAVAILABLE' THEN
        PERFORM pg_temp.fail('B1', 'D ' || v_i || '번째 입력: ' || v_r);
      END IF;
    END LOOP;
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.coupon_redeem_attempts a WHERE a.user_id = v_t5 AND a.reason = 'paused' AND NOT a.counted) = 6
      AND NOT EXISTS (SELECT 1 FROM public.coupon_redeem_attempts a WHERE a.user_id = v_t5 AND a.reason = 'rate_limited'), 'B1',
      '중지된 쿠폰: D 6번 모두 COUPON_UNAVAILABLE(세지 않음 6건), RATE_LIMITED 아님');
    v_log := v_log || pg_temp.want(pg_temp.status(v_t1, v_c1, 'resume'), 'OK', 'B1', '대표 재개');
    -- (6) B 원천·잔액·거래 행 모양
    v_s1 := pg_temp.src(pg_temp.redemption(v_c1, v_t3));
    v_log := v_log || pg_temp.ensure((SELECT s.source_category = 'coupon' AND s.expires_at = now() + interval '30 days' AND s.initial_credits = 1000
        AND s.remaining_credits = 1000 AND s.status = 'active' AND s.payment_order_id IS NULL FROM public.credit_sources s WHERE s.id = v_s1), 'B1',
      'B 원천: 분류 coupon·만료 = 받은 시각 + 30일(NOT NULL)·1,000·active');
    v_j := public.get_credit_balance_snapshot(v_t3);
    v_log := v_log || pg_temp.ensure((v_j ->> 'profile_balance')::integer = (v_j ->> 'ledger_balance')::integer
      AND (v_j ->> 'latest_transaction_balance')::integer = (v_j ->> 'ledger_balance')::integer, 'B1',
      'B 잔액: profiles.credits = 원장 = 마지막 거래 잔액(' || (v_j ->> 'ledger_balance') || ')');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.credit_transactions t WHERE t.user_id = v_t3 AND t.type = 'purchase' AND t.amount = 1000
        AND t.source_id = v_s1 AND t.resource_type = 'coupon_redemption' AND t.operation_key LIKE 'coupon_redeem:%'
        AND t.description = '쿠폰으로 크레딧 1,000개 받음') = 1, 'B1', 'B 거래 행: purchase·+1,000·원천·resource_type coupon_redemption·설명(문구 초안)');
    -- (2-2) A 의 수령 회수 → 같은 요청 키 재전송 → already·revoked
    v_log := v_log || pg_temp.want(pg_temp.revoke(v_t1, v_c1, v_id1, 'rh30-rv-' || gen_random_uuid()), 'OK', 'B1', 'A 의 수령 1건 회수(진행 중 쿠폰도 1건 회수는 됨)');
    v_r := pg_temp.redeem(v_t2, v_code, v_k1);
    v_log := v_log || pg_temp.want(v_r, 'ALREADY', 'B1', '회수 뒤 A 같은 요청 키 재전송 → already');
    v_log := v_log || pg_temp.ensure((pg_temp.js(v_r) ->> 'revoked') = 'true', 'B1', '재전송 결과 revoked:true');`)
const B2 = isolatedCase('rh_b2', 'B2', `
${ENABLE}
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 1000, 5);
    v_code := pg_temp.shared_code(v_c1);
    v_code2 := pg_temp.unused_code();
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t2, 'ABC', gen_random_uuid()), 'FAIL COUPON_CODE_FORMAT', 'B2', '형식 오류 1(짧음)');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t2, 'ABCD-EFGH-IJKL', gen_random_uuid()), 'FAIL COUPON_CODE_FORMAT', 'B2', '형식 오류 2(쓰지 않는 글자 I·L)');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t2, '', gen_random_uuid()), 'FAIL COUPON_CODE_FORMAT', 'B2', '형식 오류 3(빈 값)');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t2, v_code2, gen_random_uuid()), 'FAIL COUPON_CODE_INVALID', 'B2', '없는 번호 1');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t2, v_code2, gen_random_uuid()), 'FAIL COUPON_CODE_INVALID', 'B2', '없는 번호 2');
    v_r := pg_temp.redeem(v_t2, v_code, gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'FAIL COUPON_RATE_LIMITED', 'B2', '6번째(정상 번호여도) → 실패 제한');
    v_log := v_log || pg_temp.ensure((pg_temp.js(v_r) ->> 'retryAfterMinutes')::integer BETWEEN 1 AND 15, 'B2', '다시 시도 분 = ' || (pg_temp.js(v_r) ->> 'retryAfterMinutes'));
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.coupon_redeem_attempts a WHERE a.user_id = v_t2 AND a.counted) = 5
      AND (SELECT count(*) FROM public.coupon_redeem_attempts a WHERE a.user_id = v_t2 AND a.reason = 'rate_limited' AND NOT a.counted) = 1
      AND (SELECT redeemed_count FROM public.coupons WHERE id = v_c1) = 0, 'B2', '실패 기록: 센 것 5(format 3·not_found 2)·제한 1(세지 않음), 지급 0');`)
const B3 = isolatedCase('rh_b3', 'B3', `
    PERFORM pg_temp.set_admin(v_t1, 'owner');
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 1000, 5);
    v_code := pg_temp.shared_code(v_c1);
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t2, v_code, gen_random_uuid()), 'FAIL COUPON_DISABLED', 'B3', 'redeemEnabled=false(처음 값) → COUPON_DISABLED');
    PERFORM pg_temp.policy_patch('{"redeemEnabled": true, "failLimit": 0}');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t2, v_code, gen_random_uuid()), 'FAIL COUPON_DISABLED', 'B3', '설정 검사 실패(failLimit 0) → COUPON_DISABLED');
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM public.coupon_redeem_attempts a WHERE a.user_id = v_t2)
      AND (SELECT redeemed_count FROM public.coupons WHERE id = v_c1) = 0, 'B3', '실패 기록·지급 없음');`)
const B4 = isolatedCase('rh_b4', 'B4', `
${ENABLE}
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 1000, 5);
    v_code := pg_temp.shared_code(v_c1);
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t1, v_code, gen_random_uuid()), 'FAIL COUPON_MEMBER_NOT_ELIGIBLE', 'B4', '관리자 계정 → NOT_ELIGIBLE');
    PERFORM pg_temp.mark_withdrawn(v_t3);
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t3, v_code, gen_random_uuid()), 'FAIL COUPON_MEMBER_NOT_ELIGIBLE', 'B4', '탈퇴 표시 계정 → NOT_ELIGIBLE');
    v_r := pg_temp.try_sql(format('INSERT INTO public.member_withdrawal_requests (user_id, channel, requester_kind, notice_text, notice_sha256, expected_balance, '
      || 'expected_forfeit_paid, expected_forfeit_free, recorded_by, status) VALUES (%L::uuid, %L, %L, %L, %L, 0, 0, 0, %L::uuid, %L)',
      v_t4, 'screen', 'self', 'rh30 리허설 탈퇴 요청', repeat('0', 64), v_t4, 'pending'));
    IF v_r = 'OK' THEN
      v_log := v_log || pg_temp.want(pg_temp.redeem(v_t4, v_code, gen_random_uuid()), 'FAIL COUPON_MEMBER_WITHDRAWAL_PENDING', 'B4',
        '탈퇴 요청 대기 계정 → WITHDRAWAL_PENDING(구현 기록 U1 3번 — 문구를 따로 두려고 코드를 나눔)');
    ELSE
      v_log := v_log || ('탈퇴 요청 대기 행을 거래 안에서 넣지 못함(' || left(v_r, 200) || ') — 계약 시험의 조건 문자열 확인으로 대신');
    END IF;
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM public.coupon_redeem_attempts a WHERE a.user_id IN (v_t1, v_t3, v_t4))
      AND (SELECT redeemed_count FROM public.coupons WHERE id = v_c1) = 0, 'B4', '자격 거절은 실패 기록·지급 없음');`)

// ── c: 1회용·권한·하루 총량·담당 배정·상한 설정 ────────────────────────────────────────────────────────────────────
const DIST = "ARRAY['coupons.distribute', 'coupons.view', 'members.view']"
const MANAGE = "ARRAY['coupons.manage', 'coupons.view', 'members.view']"
const C1 = isolatedCase('rh_c1', 'C1', `
${ENABLE}
    PERFORM pg_temp.staff(v_t2, ${DIST});
    PERFORM pg_temp.staff(v_t3, ${DIST});
    v_c1 := pg_temp.new_coupon(v_t1, 'single_use', 1000, 5);
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.coupon_codes k WHERE k.coupon_id = v_c1 AND k.status = 'available') = 5, 'C1', '1회용 5개 생성(미배포)');
    v_r := pg_temp.take(v_t2, v_c1, 3, 'rh30-tk-x');
    v_log := v_log || pg_temp.want(v_r, 'OK', 'C1', 'X 3개 가져가기');
    v_d1 := (pg_temp.js(v_r) ->> 'distribution_id')::uuid;
    v_j := pg_temp.js(v_r) -> 'codes';
    v_log := v_log || pg_temp.ensure(jsonb_array_length(v_j) = 3, 'C1', '응답에 번호 원문 3개');
    v_log := v_log || pg_temp.want(pg_temp.take(v_t3, v_c1, 3, 'rh30-tk-y1'), 'ERR COUPON_CODES_NOT_ENOUGH available=2', 'C1', 'Y 3개 요청 → NOT_ENOUGH(available=2)');
    v_r := pg_temp.take(v_t3, v_c1, 2, 'rh30-tk-y2');
    v_log := v_log || pg_temp.want(v_r, 'OK', 'C1', 'Y 2개 가져가기');
    v_d2 := (pg_temp.js(v_r) ->> 'distribution_id')::uuid;
    v_j2 := pg_temp.js(v_r) -> 'codes';
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.coupon_codes k WHERE k.coupon_id = v_c1 AND k.status = 'available') = 0
      AND (SELECT count(DISTINCT k.id) FROM public.coupon_codes k WHERE k.distribution_id IN (v_d1, v_d2)) = 5
      AND (SELECT count(*) FROM public.coupon_codes k WHERE k.distribution_id = v_d1) = 3
      AND (SELECT count(*) FROM public.coupon_codes k WHERE k.distribution_id = v_d2) = 2, 'C1', '미배포 0, 같은 번호가 두 배포에 없음(3·2, 서로 다른 번호 5)');
    -- X 의 1개 배포 취소 → 그 번호 입력
    v_id1 := (v_j -> 0 ->> 'id')::uuid;
    v_log := v_log || pg_temp.want(pg_temp.cancel(v_t2, ARRAY[v_id1]), 'OK', 'C1', 'X 가 자기 번호 1개 배포 취소(폐기)');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t4, v_j -> 0 ->> 'code', gen_random_uuid()), 'FAIL COUPON_CODE_INVALID', 'C1', '폐기 번호 입력 → CODE_INVALID');
    -- 미배포 번호(새로 1개) 입력
    v_log := v_log || pg_temp.want(pg_temp.gen(v_t1, v_c1, 1), 'OK', 'C1', '대표 번호 1개 추가');
    v_code := (SELECT k.code FROM public.coupon_codes k WHERE k.coupon_id = v_c1 AND k.status = 'available');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t4, v_code, gen_random_uuid()), 'FAIL COUPON_CODE_INVALID', 'C1', '미배포 번호 입력 → CODE_INVALID');
    v_log := v_log || pg_temp.ensure((SELECT string_agg(a.reason || ':' || a.counted, ',' ORDER BY a.id) FROM public.coupon_redeem_attempts a WHERE a.user_id = v_t4)
      = 'void:true,not_distributed:true', 'C1', 'P 실패 기록: void·not_distributed(둘 다 셈)');
    -- P 성공 → Q 사용됨 → P 같은 번호 다시 → P 다른 번호
    v_code2 := v_j -> 1 ->> 'code';
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t4, v_code2, gen_random_uuid()), 'OK', 'C1', '회원 P 가 배포 번호 입력 → 받음');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t5, v_code2, gen_random_uuid()), 'FAIL COUPON_CODE_USED', 'C1', '다른 회원 Q 가 같은 번호 → CODE_USED');
    v_log := v_log || pg_temp.ensure((SELECT string_agg(a.reason || ':' || a.counted, ',') FROM public.coupon_redeem_attempts a WHERE a.user_id = v_t5) = 'used:true',
      'C1', 'Q 실패 기록 used(셈)');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t4, v_code2, gen_random_uuid()), 'FAIL COUPON_ALREADY_REDEEMED', 'C1', '같은 회원 P 가 같은 번호를 새 요청 키로 → 이미 받음');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.coupon_redeem_attempts a WHERE a.user_id = v_t4) = 2, 'C1', 'P 의 같은 번호 재입력은 실패 기록 없음');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t4, v_j2 -> 0 ->> 'code', gen_random_uuid()), 'FAIL COUPON_ALREADY_REDEEMED', 'C1', 'P 가 Y 의 다른 번호 → 이미 받음(회원당 1번)');
    v_log := v_log || pg_temp.ensure((SELECT a.reason || ':' || a.counted FROM public.coupon_redeem_attempts a WHERE a.user_id = v_t4 ORDER BY a.id DESC LIMIT 1)
      = 'already_other_code:true', 'C1', 'P 실패 기록 already_other_code(셈)');
    -- 권한: 권한 없는 직원 가져가기, distribute 만 있는 Z 가 X 의 번호 취소, manage 만 있는 직원이 X 의 번호 취소
    PERFORM pg_temp.staff(v_t5, ARRAY['coupons.view', 'members.view']);
    v_log := v_log || pg_temp.want(pg_temp.take(v_t5, v_c1, 1, 'rh30-tk-w'), 'ERR COUPON_ACTOR_FORBIDDEN', 'C1', 'distribute 없는 직원 가져가기 → ACTOR_FORBIDDEN');
    PERFORM pg_temp.set_perms(v_t5, ${DIST});
    v_id2 := (v_j -> 2 ->> 'id')::uuid;
    v_log := v_log || pg_temp.want(pg_temp.cancel(v_t5, ARRAY[v_id2]), 'ERR COUPON_CODE_NOT_YOURS', 'C1', 'distribute 만 있는 Z 가 X 의 번호 취소 → CODE_NOT_YOURS');
    PERFORM pg_temp.set_perms(v_t3, ${MANAGE});
    v_log := v_log || pg_temp.want(pg_temp.cancel(v_t3, ARRAY[v_id2]), 'OK', 'C1', 'manage 만 있는 직원이 X 의 번호 배포 취소');
    -- 같은 멱등 키 두 번 → already·번호 원문 없음·같은 배포
    v_r := pg_temp.take(v_t2, v_c1, 1, 'rh30-tk-x2');
    v_log := v_log || pg_temp.want(v_r, 'OK', 'C1', 'X 1개 더(새로 만든 번호)');
    v_d3 := (pg_temp.js(v_r) ->> 'distribution_id')::uuid;
    v_code := pg_temp.js(v_r) -> 'codes' -> 0 ->> 'code';
    v_r2 := pg_temp.take(v_t2, v_c1, 1, 'rh30-tk-x2');
    v_log := v_log || pg_temp.want(v_r2, 'ALREADY', 'C1', '같은 멱등 키로 다시 → already');
    v_log := v_log || pg_temp.ensure(NOT (pg_temp.js(v_r2) ? 'codes') AND (pg_temp.js(v_r2) ->> 'distribution_id')::uuid = v_d3, 'C1', '두 번째 응답: 번호 원문 없음·같은 배포 id');
    -- 다시 보기(본인·대표)
    v_x := (SELECT count(*) FROM public.admin_audit_log a WHERE a.actor_id = v_t2 AND a.action = 'coupon_codes_reveal');
    v_r := pg_temp.reveal(v_t2, v_c1, v_d3);
    v_log := v_log || pg_temp.want(v_r, 'OK', 'C1', 'X 가 그 배포로 다시 보기');
    v_log := v_log || pg_temp.ensure(jsonb_array_length(pg_temp.js(v_r) -> 'codes') = 1 AND pg_temp.js(v_r) -> 'codes' -> 0 ->> 'code' = v_code
      AND (SELECT count(*) FROM public.admin_audit_log a WHERE a.actor_id = v_t2 AND a.action = 'coupon_codes_reveal') = v_x + 1, 'C1',
      '번호 1개 나옴·작업 기록 coupon_codes_reveal 1행');
    v_r := pg_temp.reveal(v_t1, v_c1, NULL);
    v_log := v_log || pg_temp.ensure(pg_temp.oc(v_r) = 'OK' AND jsonb_array_length(pg_temp.js(v_r) -> 'codes') = 0, 'C1', '대표가 X 가 가져간 번호 다시 보기 → 빈 목록(Q17)');
    -- 사용 기간이 끝난 active 1회용 쿠폰에서 가져가기 → NOT_ACTIVE·하루 합 그대로
    v_c2 := pg_temp.new_coupon(v_t1, 'single_use', 1000, 2);
    UPDATE public.coupons SET redeem_starts_at = now() - interval '2 days', redeem_ends_at = now() - interval '1 day' WHERE id = v_c2;
    v_x := pg_temp.day_used(v_t2);
    v_log := v_log || pg_temp.want(pg_temp.take(v_t2, v_c2, 1, 'rh30-tk-x3'), 'ERR COUPON_NOT_ACTIVE', 'C1', '사용 기간이 끝난 쿠폰 가져가기 → NOT_ACTIVE');
    v_log := v_log || pg_temp.ensure(pg_temp.day_used(v_t2) = v_x, 'C1', '하루 합 그대로(' || v_x || ')');
    -- 중지·재개(Q19), 회원당 1번 끄기는 대표만
    v_log := v_log || pg_temp.want(pg_temp.status(v_t1, v_c1, 'pause'), 'OK', 'C1', '대표 중지');
    v_log := v_log || pg_temp.want(pg_temp.status(v_t3, v_c1, 'resume'), 'ERR COUPON_RESUME_OWNER_ONLY', 'C1', 'manage 직원 재개 → RESUME_OWNER_ONLY');
    v_log := v_log || pg_temp.want(pg_temp.status(v_t1, v_c1, 'resume'), 'OK', 'C1', '대표 재개');
    v_log := v_log || pg_temp.want(pg_temp.svc(pg_temp.create_sql(v_t3, 'single_use', 1000, NULL, 2, NULL, false, 'rh30-c-' || gen_random_uuid())),
      'ERR COUPON_ONE_PER_MEMBER_OWNER_ONLY', 'C1', '직원이 one_per_member=false 로 만들기 → 대표만');
    v_log := v_log || pg_temp.want(pg_temp.svc(pg_temp.create_sql(v_t1, 'single_use', 1000, NULL, 2, NULL, false, 'rh30-c-' || gen_random_uuid())),
      'OK', 'C1', '대표는 one_per_member=false 1회용 만들기 성공');`)
const C2 = isolatedCase('rh_c2', 'C2', `
    PERFORM pg_temp.set_admin(v_t1, 'owner');
    PERFORM pg_temp.staff(v_t2, ARRAY['coupons.manage', 'coupons.distribute', 'coupons.view', 'members.view']);
    v_log := v_log || pg_temp.ensure((pg_temp.policy() ->> 'staffDailyTotalCredits') = '50000', 'C2', '직원 하루 총량 50,000(시험 설정 그대로)');
    v_log := v_log || pg_temp.want(pg_temp.svc(pg_temp.create_sql(v_t2, 'shared', 10000, 3, NULL, NULL, NULL, 'rh30-c-' || gen_random_uuid())), 'OK', 'C2',
      '직원 S 공용 쿠폰(10,000 × 3명 = 30,000) 만들기');
    v_c2 := pg_temp.new_coupon(v_t1, 'single_use', 10000, 5, 30, false);
    v_log := v_log || pg_temp.want(pg_temp.take(v_t2, v_c2, 2, 'rh30-tk-s1'), 'OK', 'C2', '대표가 만든 one_per_member=false 1회용에서 S 가 2개(합 50,000)');
    v_log := v_log || pg_temp.ensure(pg_temp.day_used(v_t2) = 50000, 'C2', 'S 하루 합 50,000');
    v_log := v_log || pg_temp.want(pg_temp.take(v_t2, v_c2, 1, 'rh30-tk-s2'), 'ERR COUPON_STAFF_DAILY_LIMIT remaining=0', 'C2', 'S 1개 더 → STAFF_DAILY_LIMIT(remaining=0)');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.coupon_codes k WHERE k.coupon_id = v_c2 AND k.status = 'available') = 3, 'C2', '번호 상태 그대로(미배포 3)');
    v_r := pg_temp.svc(pg_temp.create_sql(v_t2, 'single_use', 10000, NULL, 1, NULL, true, 'rh30-c-' || gen_random_uuid()));
    v_log := v_log || pg_temp.want(v_r, 'OK', 'C2', 'S 1회용 만들기(세지 않음)');
    v_log := v_log || pg_temp.want(pg_temp.gen(v_t2, (pg_temp.js(v_r) ->> 'coupon_id')::uuid, 1), 'OK', 'C2', 'S 번호 추가(세지 않음)');
    v_log := v_log || pg_temp.ensure(pg_temp.day_used(v_t2) = 50000, 'C2', '1회용 만들기·번호 추가 뒤에도 하루 합 50,000');
    v_log := v_log || pg_temp.want(pg_temp.take(v_t2, v_c2, 2, 'rh30-tk-s1'), 'ALREADY', 'C2', '같은 멱등 키로 가져가기 재요청 → already');
    v_log := v_log || pg_temp.ensure(pg_temp.day_used(v_t2) = 50000, 'C2', '재요청 뒤 하루 합 그대로');
    v_log := v_log || pg_temp.want(pg_temp.take(v_t1, v_c2, 1, 'rh30-tk-o1'), 'OK', 'C2', '대표는 같은 쿠폰에서 가져가기 성공(세지 않음)');`)
const C3 = isolatedCase('rh_c3', 'C3', `
${ENABLE}
    PERFORM pg_temp.staff(v_t2, ${DIST});
    PERFORM pg_temp.staff(v_t3, ${DIST});
    PERFORM pg_temp.staff(v_t5, ${DIST});
    v_c1 := pg_temp.new_coupon(v_t1, 'single_use', 1000, 6);
    -- 담당 = 관리자 계정(Y)
    v_r := pg_temp.take(v_t2, v_c1, 1, 'rh30-as-1', v_t3, NULL);
    v_log := v_log || pg_temp.want(v_r, 'OK', 'C3', 'X 가 담당 = Y 계정으로 가져가기');
    v_d1 := (pg_temp.js(v_r) ->> 'distribution_id')::uuid;
    v_log := v_log || pg_temp.ensure((SELECT d.assignee_admin_id = v_t3 AND d.assignee_admin_login IS NOT NULL AND d.assignee_name IS NULL
        AND d.assignment_revision = 0 AND d.actor_id = v_t2 FROM public.coupon_distributions d WHERE d.id = v_d1)
      AND (SELECT a.details -> 'assignee' ->> 'admin_id' FROM public.admin_audit_log a
            WHERE a.action = 'coupon_codes_take' AND a.details ->> 'distribution_id' = v_d1::text) = v_t3::text, 'C3',
      '배포 행: 담당 계정·로그인 스냅샷·판 0·실행자 X, 작업 기록 details.assignee');
    -- 담당 = 이름
    v_r := pg_temp.take(v_t2, v_c1, 1, 'rh30-as-2', NULL, '시험담당');
    v_log := v_log || pg_temp.want(v_r, 'OK', 'C3', 'X 가 담당 = 이름(시험담당)으로 가져가기');
    v_d2 := (pg_temp.js(v_r) ->> 'distribution_id')::uuid;
    v_log := v_log || pg_temp.ensure((SELECT d.assignee_name = '시험담당' AND d.assignee_admin_id IS NULL FROM public.coupon_distributions d WHERE d.id = v_d2), 'C3', '배포 행 assignee_name');
    v_log := v_log || pg_temp.want(pg_temp.take(v_t2, v_c1, 1, 'rh30-as-3', v_t3, '시험담당'), 'ERR COUPON_ASSIGNEE_INVALID', 'C3', '계정과 이름을 함께 → ASSIGNEE_INVALID');
    v_log := v_log || pg_temp.want(pg_temp.take(v_t2, v_c1, 1, 'rh30-as-4', v_t4, NULL), 'ERR COUPON_ASSIGNEE_INVALID', 'C3', '비관리자 계정 → ASSIGNEE_INVALID');
    v_log := v_log || pg_temp.want(pg_temp.take(v_t2, v_c1, 1, 'rh30-as-5', NULL, repeat('가', 41)), 'ERR COUPON_ASSIGNEE_INVALID', 'C3', '41자 이름 → ASSIGNEE_INVALID');
    -- 배정된 관리자 Y 는 다시 보기·배포 취소 권한을 받지 않는다(3-7 4-1)
    v_r := pg_temp.reveal(v_t3, v_c1, v_d1);
    v_log := v_log || pg_temp.ensure(pg_temp.oc(v_r) = 'OK' AND jsonb_array_length(pg_temp.js(v_r) -> 'codes') = 0, 'C3', 'Y(배정된 관리자)가 그 배포로 다시 보기 → 빈 목록');
    v_id1 := (SELECT k.id FROM public.coupon_codes k WHERE k.distribution_id = v_d1);
    v_log := v_log || pg_temp.want(pg_temp.cancel(v_t3, ARRAY[v_id1]), 'ERR COUPON_CODE_NOT_YOURS', 'C3', 'Y(manage 없음)가 그 번호 배포 취소 → CODE_NOT_YOURS');
    -- 담당 변경: 판 번호·이력·작업 기록
    v_x := (SELECT count(*) FROM public.admin_audit_log a WHERE a.action = 'coupon_distribution_assign');
    v_log := v_log || pg_temp.want(pg_temp.assign(v_t2, v_d1, 0, NULL, '시험담당2'), 'OK', 'C3', 'X 가 담당을 이름으로 변경(판 0 → 1)');
    v_log := v_log || pg_temp.ensure((SELECT d.assignment_revision FROM public.coupon_distributions d WHERE d.id = v_d1) = 1
      AND (SELECT count(*) FROM public.coupon_distribution_assignments h WHERE h.distribution_id = v_d1) = 1
      AND (SELECT h.before_admin_id = v_t3 AND h.after_name = '시험담당2' AND h.after_admin_id IS NULL FROM public.coupon_distribution_assignments h
            WHERE h.distribution_id = v_d1 AND h.revision = 1)
      AND (SELECT count(*) FROM public.admin_audit_log a WHERE a.action = 'coupon_distribution_assign') = v_x + 1, 'C3',
      '이력 1행(before = Y 계정·after = 이름)·작업 기록 coupon_distribution_assign 1행');
    v_log := v_log || pg_temp.want(pg_temp.assign(v_t2, v_d1, 1, NULL, '시험담당2'), 'ALREADY', 'C3', '같은 값으로 다시 → already');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.coupon_distribution_assignments h WHERE h.distribution_id = v_d1) = 1
      AND (SELECT count(*) FROM public.admin_audit_log a WHERE a.action = 'coupon_distribution_assign') = v_x + 1, 'C3', '이력·작업 기록 그대로');
    v_log := v_log || pg_temp.want(pg_temp.assign(v_t2, v_d1, 0, NULL, '시험담당3'), 'ERR COUPON_ASSIGNMENT_REVISION_CONFLICT', 'C3', '옛 판 번호(0)로 다른 값 → REVISION_CONFLICT');
    v_log := v_log || pg_temp.want(pg_temp.assign(v_t5, v_d1, 1, NULL, '시험담당3'), 'ERR COUPON_ASSIGNMENT_FORBIDDEN', 'C3', 'distribute 만 있는 Z 가 X 의 배포 담당 변경 → FORBIDDEN');
    PERFORM pg_temp.set_perms(v_t3, ${MANAGE});
    v_log := v_log || pg_temp.want(pg_temp.assign(v_t3, v_d1, 1, NULL, '시험담당3'), 'OK', 'C3', 'manage 직원은 담당 변경 성공(판 2)');
    -- 보호 트리거
    v_log := v_log || pg_temp.want(pg_temp.try_sql(format('UPDATE public.coupon_distributions SET actor_login = %L WHERE id = %L::uuid', 'rh30', v_d1)),
      'ERR COUPON_DISTRIBUTION_APPEND_ONLY', 'C3', 'postgres 로 actor_login UPDATE → APPEND_ONLY');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(format('UPDATE public.coupon_distributions SET note = %L WHERE id = %L::uuid', 'rh30', v_d1)),
      'ERR COUPON_DISTRIBUTION_APPEND_ONLY', 'C3', 'postgres 로 note UPDATE → APPEND_ONLY');
    v_log := v_log || pg_temp.ensure(pg_temp.day_used(v_t2) = 2000 AND pg_temp.day_used(v_t3) = 0, 'C3', '하루 합은 담당과 무관하게 실행자 X 에게(2,000), 배정된 Y 는 0');
    -- 사용 기록 조회(서비스 역할로 수령 ⟕ 배포)
    v_code := (SELECT k.code FROM public.coupon_codes k WHERE k.distribution_id = v_d2);
    v_r := pg_temp.redeem(v_t4, v_code, gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'OK', 'C3', '회원 P 가 이름 담당 배포의 번호 입력');
    v_id2 := (pg_temp.js(v_r) ->> 'redemption_id')::uuid;
    v_r := pg_temp.svc(format('SELECT jsonb_build_object(''hint'', r.code_hint, ''assignee'', d.assignee_name, ''actor'', d.actor_login, ''note'', d.note) '
      || 'FROM public.coupon_redemptions r LEFT JOIN public.coupon_distributions d ON d.id = r.distribution_id WHERE r.id = %L::uuid', v_id2));
    v_log := v_log || pg_temp.ensure(pg_temp.js(v_r) ->> 'hint' = right(v_code, 4) AND pg_temp.js(v_r) ->> 'assignee' = '시험담당'
      AND pg_temp.js(v_r) ->> 'actor' = (SELECT COALESCE(p.email, p.id::text) FROM public.profiles p WHERE p.id = v_t2)
      AND pg_temp.js(v_r) ->> 'note' = 'rh30 배포 메모', 'C3', '사용 기록(서비스 역할): 끝 4자리·담당·가져간 관리자(X 로그인 ID)·메모가 함께 나옴 — ' || left(v_r, 300));`)
const C4 = isolatedCase('rh_c4', 'C4', `
    PERFORM pg_temp.set_admin(v_t1, 'owner');
    PERFORM pg_temp.staff(v_t3, ARRAY['coupons.view', 'members.view']);
    v_j := pg_temp.policy();
    v_log := v_log || pg_temp.want(pg_temp.set_policy(v_t3, 1, v_j || '{"staffDailyTotalCredits": 60000}'), 'ERR COUPON_ACTOR_FORBIDDEN', 'C4',
      '권한 없는 직원 set_coupon_policy → ACTOR_FORBIDDEN');
    PERFORM pg_temp.staff(v_t2, ARRAY['coupons.limits.manage', 'coupons.view', 'members.view']);
    v_r := pg_temp.set_policy(v_t2, 1, v_j || '{"staffDailyTotalCredits": 60000}');
    v_log := v_log || pg_temp.want(v_r, 'OK', 'C4', 'coupons.limits.manage 직원이 staffDailyTotalCredits 60,000 으로');
    v_id1 := (SELECT a.id FROM public.admin_audit_log a WHERE a.action = 'coupon_policy_update' AND a.actor_id = v_t2 ORDER BY a.created_at DESC, a.id LIMIT 1);
    v_log := v_log || pg_temp.ensure((pg_temp.js(v_r) ->> 'version') = '2'
      AND (SELECT a.details -> 'before' ->> 'staffDailyTotalCredits' = '50000' AND a.details -> 'after' ->> 'staffDailyTotalCredits' = '60000'
             AND a.details ->> 'actor_role' = 'staff' AND a.details -> 'changed_keys' = '["staffDailyTotalCredits"]'::jsonb
           FROM public.admin_audit_log a WHERE a.id = v_id1), 'C4', '판 2·작업 기록 before/after·changed_keys·actor_role staff');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.admin_events e WHERE e.kind = 'coupon_policy_changed' AND e.required_permission = 'owner'
        AND e.dedupe_key = 'coupon_policy:' || v_id1::text) = 1, 'C4', '대표 알림 admin_events 1행(kind coupon_policy_changed·required_permission owner)');
    v_log := v_log || pg_temp.want(pg_temp.set_policy(v_t2, 1, v_j || '{"failLimit": 6}'), 'ERR COUPON_POLICY_VERSION_CONFLICT', 'C4', '옛 version(1)으로 저장 → VERSION_CONFLICT');
    v_log := v_log || pg_temp.want(pg_temp.set_policy(v_t1, 2, pg_temp.policy() || '{"failLimit": 6}'), 'OK', 'C4', '대표 변경');
    v_id2 := (SELECT a.id FROM public.admin_audit_log a WHERE a.action = 'coupon_policy_update' AND a.actor_id = v_t1 ORDER BY a.created_at DESC, a.id LIMIT 1);
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM public.admin_events e WHERE e.dedupe_key = 'coupon_policy:' || v_id2::text)
      AND (SELECT count(*) FROM public.admin_events e WHERE e.kind = 'coupon_policy_changed') = 1, 'C4', '대표 변경은 알림 없음, 쿠폰 알림 행 = 직원 변경 수(1)');
    -- 직원이 바꾼 새 값(60,000)으로 직원 하루 총량을 센다
    PERFORM pg_temp.staff(v_t5, ARRAY['coupons.manage', 'coupons.distribute', 'coupons.view', 'members.view']);
    v_log := v_log || pg_temp.want(pg_temp.svc(pg_temp.create_sql(v_t5, 'shared', 10000, 5, NULL, NULL, NULL, 'rh30-c-' || gen_random_uuid())), 'OK', 'C4', 'S 공용 50,000');
    v_log := v_log || pg_temp.want(pg_temp.svc(pg_temp.create_sql(v_t5, 'shared', 10000, 1, NULL, NULL, NULL, 'rh30-c-' || gen_random_uuid())), 'OK', 'C4',
      'S 공용 10,000 더(합 60,000 — 옛 값 50,000 이면 거절)');
    v_log := v_log || pg_temp.want(pg_temp.svc(pg_temp.create_sql(v_t5, 'shared', 10000, 1, NULL, NULL, NULL, 'rh30-c-' || gen_random_uuid())),
      'ERR COUPON_STAFF_DAILY_LIMIT remaining=0', 'C4', 'S 10,000 더 → 새 값 60,000 에서 거절');`)

// ── d1: 회수·자료 환불 ────────────────────────────────────────────────────────────────────────────────────────────
const D1 = isolatedCase('rh_d1', 'D1', `
${ENABLE}
    -- (1) 충전 원천(가짜 결제 주문, 365일) + 쿠폰 2,000(1일) → 자료 1,000 두 번 구매
    v_sp := pg_temp.fake_charge(v_u, 1000);
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 2000, 3, 1);
    v_r := pg_temp.redeem(v_u, pg_temp.shared_code(v_c1), v_k1);
    v_log := v_log || pg_temp.want(v_r, 'OK', 'D1', '회원 U 쿠폰 2,000(유효 1일) 받기');
    v_id1 := (pg_temp.js(v_r) ->> 'redemption_id')::uuid;
    v_s1 := pg_temp.src(v_id1);
    v_o1 := pg_temp.buy(v_u, 1000);
    v_o2 := pg_temp.buy(v_u, 1000);
    v_log := v_log || pg_temp.ensure(pg_temp.rem(v_s1) = 0 AND pg_temp.rem(v_sp) = 1000
      AND (SELECT o.credit_consumptions FROM public.market_purchase_orders o WHERE o.id = v_o1) = jsonb_build_array(jsonb_build_object('source_id', v_s1, 'amount', 1000)),
      'D1', '자료 1,000 × 2 구매(consume_credits): 쿠폰 원천 0·충전 원천 미사용');
    v_r := pg_temp.svc(format('SELECT public.get_point_charge_refund_eligibility(%L::uuid, %L::uuid)', v_u, v_sp));
    v_log := v_log || pg_temp.ensure(pg_temp.js(v_r) ->> 'allowed' = 'true', 'D1', '충전 원천 결제 취소 자격 allowed(쿠폰을 먼저 써서 충전분이 그대로): ' || left(v_r, 200));
    -- (2) 첫 주문 자료 환불 → 쿠폰분 재지급(유효기간이 짧아져 — 구매 시각을 하루 앞으로 옮겨 '남은 기간 < 구매 때 남은 기간'을 만든다)
    UPDATE public.market_purchase_orders SET created_at = now() - interval '1 day' WHERE id = v_o1;
    v_q1 := pg_temp.refund_req(v_o1);
    v_log := v_log || pg_temp.want(pg_temp.approve(v_q1), 'OK', 'D1', '자료 환불 승인(서비스 키)');
    v_s2 := pg_temp.reissued_of(v_s1);
    v_log := v_log || pg_temp.ensure(v_s2 IS NOT NULL AND (SELECT s.source_category = 'system_refund' AND s.remaining_credits = 1000 FROM public.credit_sources s WHERE s.id = v_s2)
      AND (SELECT r.allocated_items -> 0 ->> 'reissued' FROM public.market_refund_requests r WHERE r.id = v_q1) = '1000'
      AND public.credit_source_origin_category(v_s2) = 'coupon', 'D1', '쿠폰분 재지급: system_refund 1,000 + 연결, 계통 = coupon');
    -- (6) 진행 중 쿠폰 전체 회수 → NOT_ACTIVE, (6-1) 다른 쿠폰의 수령 id → REVOKE_NOT_FOUND
    v_log := v_log || pg_temp.want(pg_temp.revoke(v_t1, v_c1, NULL, 'rh30-rv-' || gen_random_uuid()), 'ERR COUPON_NOT_ACTIVE', 'D1', '중지 전 전체 회수 → NOT_ACTIVE');
    v_c2 := pg_temp.new_coupon(v_t1, 'shared', 1000, 2);
    v_r := pg_temp.redeem(v_t3, pg_temp.shared_code(v_c2), gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'OK', 'D1', '다른 쿠폰 수령(T3)');
    v_log := v_log || pg_temp.want(pg_temp.revoke(v_t1, v_c1, (pg_temp.js(v_r) ->> 'redemption_id')::uuid, 'rh30-rv-' || gen_random_uuid()),
      'ERR COUPON_REVOKE_NOT_FOUND', 'D1', '다른 쿠폰의 수령 id 로 1건 회수 → REVOKE_NOT_FOUND');
    -- (3) 중지 후 전체 회수 → 재지급 자손까지 0·refunded
    v_log := v_log || pg_temp.want(pg_temp.status(v_t1, v_c1, 'pause'), 'OK', 'D1', '대표 중지');
    v_key := 'rh30-rv-' || gen_random_uuid();
    v_r := pg_temp.revoke(v_t1, v_c1, NULL, v_key);
    v_log := v_log || pg_temp.want(v_r, 'OK', 'D1', '쿠폰 전체 회수');
    v_j := pg_temp.js(v_r);
    v_log := v_log || pg_temp.ensure((v_j ->> 'revoked')::integer = 1000 AND (v_j ->> 'unrecoverable')::integer = 1000 AND (v_j ->> 'expired')::integer = 0
      AND (v_j ->> 'redemptions')::integer = 1 AND v_j -> 'affected' = jsonb_build_array(jsonb_build_object('userId', v_u, 'revoked', 1000)), 'D1',
      '회수 결과: 회수 1,000(재지급분)·회수 못 함 1,000(구매에 쓴 몫)·affected U 1,000: ' || v_j::text);
    v_log := v_log || pg_temp.ensure((SELECT bool_and(s.status = 'refunded' AND s.remaining_credits = 0) FROM public.credit_sources s WHERE s.id IN (v_s1, v_s2))
      AND (SELECT count(*) FROM public.credit_transactions t WHERE t.user_id = v_u AND t.type = 'refund' AND t.resource_type = 'coupon_revoke'
            AND t.amount = -1000 AND t.source_id = v_s2) = 1
      AND (SELECT count(*) FROM public.coupon_revocation_items i WHERE i.revocation_id = (v_j ->> 'revocation_id')::uuid) = 2, 'D1',
      '쿠폰 원천·재지급 자손 모두 0·refunded, 원장 resource_type coupon_revoke 1행, 회수 항목 2행');
    -- (7) 같은 멱등 키로 다시 → 저장된 결과
    v_r2 := pg_temp.revoke(v_t1, v_c1, NULL, v_key);
    v_log := v_log || pg_temp.want(v_r2, 'ALREADY', 'D1', '같은 멱등 키로 회수 다시 → 저장된 결과');
    v_log := v_log || pg_temp.ensure(pg_temp.js(v_r2) ->> 'revocation_id' = v_j ->> 'revocation_id' AND (pg_temp.js(v_r2) ->> 'revoked')::integer = 1000, 'D1', '같은 회수 id·같은 회수량');
    -- (4) 회수 뒤 다른 쿠폰 구매 주문의 자료 환불 → NEEDS_OWNER
    v_q2 := pg_temp.refund_req(v_o2);
    v_log := v_log || pg_temp.want(pg_temp.approve(v_q2), 'ERR MARKET_REFUND_NEEDS_OWNER', 'D1', '회수된 쿠폰으로 산 주문 환불 → NEEDS_OWNER(되살아나지 않음)');
    -- (5) 대표 정산: 복구 지정 → ITEMS_INVALID, 미지급 지정 → 성공·MARKET_REFUND_SHORTFALL 경보
    v_log := v_log || pg_temp.want(pg_temp.settle(v_q2, jsonb_build_array(jsonb_build_object('source_id', v_s1, 'restored', 1000, 'reason', 'rh30'))),
      'FAIL ITEMS_INVALID', 'D1', '대표 정산에서 회수된 원천에 복구 지정 → ITEMS_INVALID');
    v_log := v_log || pg_temp.want(pg_temp.settle(v_q2, jsonb_build_array(jsonb_build_object('source_id', v_s1, 'unrecovered', 1000, 'reason', 'rh30'))),
      'OK', 'D1', '대표 정산 미지급 지정 → 성공');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.payment_reconciliation_alerts a WHERE a.code = 'MARKET_REFUND_SHORTFALL'
        AND a.details ->> 'user_id' = v_u::text AND a.details ->> 'request_id' = v_q2::text) = 1
      AND pg_temp.rem(v_s1) = 0 AND (SELECT s.status FROM public.credit_sources s WHERE s.id = v_s1) = 'refunded', 'D1',
      'MARKET_REFUND_SHORTFALL 경보(user_id) 1건, 쿠폰 원천은 0·refunded 그대로');`)
const D2 = isolatedCase('rh_d2', 'D2', `
${ENABLE}
    -- (6-2) 쿠폰 원천 S 와 재지급 자손 D 둘 다 남은 몫이 있는 수령 1건 회수
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 2000, 3, 1);
    v_r := pg_temp.redeem(v_u, pg_temp.shared_code(v_c1), gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'OK', 'D2', '회원 U 쿠폰 2,000(유효 1일) 받기');
    v_id1 := (pg_temp.js(v_r) ->> 'redemption_id')::uuid;
    v_s1 := pg_temp.src(v_id1);
    v_o1 := pg_temp.buy(v_u, 1000);
    v_o2 := pg_temp.buy(v_u, 1000);
    UPDATE public.market_purchase_orders SET created_at = now() - interval '1 day' WHERE id = v_o1;
    v_log := v_log || pg_temp.want(pg_temp.approve(pg_temp.refund_req(v_o1)), 'OK', 'D2', '첫 주문 환불 → 재지급 D');
    v_s2 := pg_temp.reissued_of(v_s1);
    UPDATE public.credit_sources SET expires_at = now() + interval '60 days' WHERE id = v_s1;
    v_q2 := pg_temp.refund_req(v_o2);
    v_log := v_log || pg_temp.want(pg_temp.approve(v_q2), 'OK', 'D2', 'S 의 만료를 늘린 뒤 둘째 주문 환불 → S 에 복구');
    v_log := v_log || pg_temp.ensure(pg_temp.rem(v_s1) = 1000 AND pg_temp.rem(v_s2) = 1000
      AND (SELECT r.allocated_items -> 0 ->> 'restored' FROM public.market_refund_requests r WHERE r.id = v_q2) = '1000', 'D2', 'S·D 모두 남은 몫 1,000');
    v_r := pg_temp.revoke(v_t1, v_c1, v_id1, 'rh30-rv-' || gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'OK', 'D2', '그 수령 1건 회수(쿠폰 진행 중)');
    v_log := v_log || pg_temp.ensure((pg_temp.js(v_r) ->> 'revoked')::integer = 2000, 'D2', '회수 2,000(S 1,000 + D 1,000)');
    -- 한 거래 안에서는 now() 가 같아 '마지막 거래 행'을 가릴 수 없으므로, 이 경우가 앞서 만든(회수 아닌) 거래 행만 1초 앞으로 옮겨 본다
    UPDATE public.credit_transactions SET created_at = created_at - interval '1 second'
     WHERE user_id = v_u AND created_at = now() AND resource_type IS DISTINCT FROM 'coupon_revoke';
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.credit_transactions t WHERE t.user_id = v_u AND t.resource_type = 'coupon_revoke') = 2
      AND (SELECT count(DISTINCT t.balance_after) FROM public.credit_transactions t WHERE t.user_id = v_u AND t.resource_type = 'coupon_revoke') = 1
      AND (SELECT min(t.balance_after) FROM public.credit_transactions t WHERE t.user_id = v_u AND t.resource_type = 'coupon_revoke')
          = (SELECT p.credits FROM public.profiles p WHERE p.id = v_u), 'D2', '회수 거래 행 2개의 balance_after 가 같고 = 회수 뒤 profiles.credits');
    v_j := public.get_credit_balance_snapshot(v_u);
    v_log := v_log || pg_temp.ensure((v_j ->> 'latest_transaction_balance')::integer = (v_j ->> 'ledger_balance')::integer
      AND (v_j ->> 'ledger_balance')::integer = (v_j ->> 'profile_balance')::integer, 'D2',
      'get_credit_balance_snapshot: latest_transaction_balance = ledger_balance = profile_balance(' || (v_j ->> 'ledger_balance') || ')');`)
const D3 = isolatedCase('rh_d3', 'D3', `
${ENABLE}
    -- (8) 회수 시간: 회원당 1번이 아닌 1회용 번호 50개를 회원 1명이 받은 쿠폰
    v_c1 := pg_temp.new_coupon(v_t1, 'single_use', 100, 50, 30, false);
    v_r := pg_temp.take(v_t1, v_c1, 50, 'rh30-tk-50');
    v_log := v_log || pg_temp.want(v_r, 'OK', 'D3', '대표가 번호 50개 가져가기');
    v_j := pg_temp.js(v_r) -> 'codes';
    FOR v_i IN 0 .. 49 LOOP
      v_r2 := pg_temp.redeem(v_u, v_j -> v_i ->> 'code', gen_random_uuid());
      IF pg_temp.oc(v_r2) IS DISTINCT FROM 'OK' THEN
        PERFORM pg_temp.fail('D3', (v_i + 1) || '번째 번호 받기: ' || v_r2);
      END IF;
    END LOOP;
    v_log := v_log || pg_temp.want(pg_temp.status(v_t1, v_c1, 'pause'), 'OK', 'D3', '받기 50건 뒤 중지');
    v_at := clock_timestamp();
    v_r := pg_temp.revoke(v_t1, v_c1, NULL, 'rh30-rv-' || gen_random_uuid());
    v_x := round(extract(epoch FROM clock_timestamp() - v_at) * 1000);
    v_log := v_log || pg_temp.want(v_r, 'OK', 'D3', '50건 전체 회수');
    v_log := v_log || pg_temp.ensure((pg_temp.js(v_r) ->> 'redemptions')::integer = 50
      AND pg_temp.js(v_r) -> 'affected' = jsonb_build_array(jsonb_build_object('userId', v_u, 'revoked', 5000)), 'D3', '회수 50건·affected = U 5,000');
    v_log := v_log || ('회수 시간(1회용 50건·회원 1명): ' || v_x || 'ms, 1건당 ' || round(v_x / 50.0, 2) || 'ms × 500 = ' || round(v_x * 10.0) || 'ms — '
      || CASE WHEN v_x * 10 <= 4000 THEN '기준(4초) 안' ELSE '기준(4초) 넘음 → revokeBatchSize 기본값을 낮춰 계획서에 기록' END);
    -- 공용 쿠폰을 시험 계정 4명이 받고, 그중 T3 의 쿠폰 원천은 다 쓴 것으로(남은 몫 0) → affected 에서 빠짐
    v_c2 := pg_temp.new_coupon(v_t1, 'shared', 100, 10);
    v_code := pg_temp.shared_code(v_c2);
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t2, v_code, gen_random_uuid()), 'OK', 'D3', 'T2 받기');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t3, v_code, gen_random_uuid()), 'OK', 'D3', 'T3 받기');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t4, v_code, gen_random_uuid()), 'OK', 'D3', 'T4 받기');
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t5, v_code, gen_random_uuid()), 'OK', 'D3', 'T5 받기');
    UPDATE public.credit_sources SET remaining_credits = 0 WHERE id = pg_temp.src(pg_temp.redemption(v_c2, v_t3));
    v_log := v_log || pg_temp.want(pg_temp.status(v_t1, v_c2, 'pause'), 'OK', 'D3', '중지');
    v_at := clock_timestamp();
    v_r := pg_temp.revoke(v_t1, v_c2, NULL, 'rh30-rv-' || gen_random_uuid());
    v_x := round(extract(epoch FROM clock_timestamp() - v_at) * 1000);
    v_log := v_log || pg_temp.want(v_r, 'OK', 'D3', '공용 4건 전체 회수');
    v_log := v_log || pg_temp.ensure((pg_temp.js(v_r) ->> 'redemptions')::integer = 4 AND jsonb_array_length(pg_temp.js(v_r) -> 'affected') = 3
      AND NOT (pg_temp.js(v_r) -> 'affected' @> jsonb_build_array(jsonb_build_object('userId', v_t3))), 'D3', 'affected 3명(회수 0 인 T3 은 빠짐)');
    v_log := v_log || ('회수 시간(공용 4건·회원 4명): ' || v_x || 'ms, 1건당 ' || round(v_x / 4.0, 2) || 'ms');`)

// ── d2: 탈퇴 ──────────────────────────────────────────────────────────────────────────────────────────────────
const NONPAYER = `    v_log := v_log || pg_temp.ensure((public.member_withdrawal_facts(v_n, true) ->> 'hadPayment') = 'false'
      AND (public.member_withdrawal_facts(v_n, true) ->> 'fullDeleteAllowed') = 'true', 'W', '대상 N: 비결제(결제·결제 시도 없음)·완전 삭제 가능 판정');`
const W1 = isolatedCase('rh_w1', 'W1', `
${ENABLE}
${NONPAYER}
    -- (8) 받기 → 쿠폰으로 자료 구매 → 자료 환불(재지급 연결) → 쿠폰 회수(회수 항목) → 비결제 익명화
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 1000, 3, 1);
    v_r := pg_temp.redeem(v_n, pg_temp.shared_code(v_c1), gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'OK', 'W1', 'N 쿠폰 1,000(유효 1일) 받기');
    v_id1 := (pg_temp.js(v_r) ->> 'redemption_id')::uuid;
    v_s1 := pg_temp.src(v_id1);
    v_o1 := pg_temp.buy(v_n, 1000);
    v_log := v_log || pg_temp.ensure((SELECT o.credit_consumptions FROM public.market_purchase_orders o WHERE o.id = v_o1)
      = jsonb_build_array(jsonb_build_object('source_id', v_s1, 'amount', 1000)), 'W1', '쿠폰 크레딧으로 자료 구매');
    UPDATE public.market_purchase_orders SET created_at = now() - interval '1 day' WHERE id = v_o1;
    v_log := v_log || pg_temp.want(pg_temp.approve(pg_temp.refund_req(v_o1)), 'OK', 'W1', '자료 환불 승인 → 재지급');
    v_s2 := pg_temp.reissued_of(v_s1);
    v_log := v_log || pg_temp.ensure(v_s2 IS NOT NULL, 'W1', '재지급 연결 생김');
    v_log := v_log || pg_temp.want(pg_temp.status(v_t1, v_c1, 'pause'), 'OK', 'W1', '중지');
    v_r := pg_temp.revoke(v_t1, v_c1, NULL, 'rh30-rv-' || gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'OK', 'W1', '쿠폰 회수');
    v_id2 := (pg_temp.js(v_r) ->> 'revocation_id')::uuid;
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.coupon_revocation_items i WHERE i.revocation_id = v_id2) = 2, 'W1', '회수 항목 2행(쿠폰 원천·재지급 자손)');
    v_q1 := pg_temp.withdraw_request(v_n);
    v_r := pg_temp.anonymize(v_n, v_q1);
    v_log := v_log || pg_temp.want(v_r, 'OK', 'W1', 'anonymize_member(대표·이메일 요청·비결제) 성공');
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.id IN (v_s1, v_s2))
      AND NOT EXISTS (SELECT 1 FROM public.market_refund_reissued_sources l WHERE l.source_id = v_s2), 'W1', '원천·재지급 연결 삭제(CASCADE·보호 트리거 통과)');
    v_log := v_log || pg_temp.ensure((SELECT r.credit_source_id IS NULL AND r.user_id = v_n AND r.revoked_at IS NOT NULL FROM public.coupon_redemptions r WHERE r.id = v_id1)
      AND (SELECT count(*) FROM public.coupon_revocation_items i WHERE i.revocation_id = v_id2 AND i.source_id IN (v_s1, v_s2)) = 2, 'W1',
      '수령 행 credit_source_id NULL·user_id 그대로(익명화된 프로필), 회수 항목 그대로(source_id 스냅샷)');`)
const W2 = isolatedCase('rh_w2', 'W2', `
${ENABLE}
${NONPAYER}
    -- (9) 같은 조건의 계정에서 완전 삭제 경로(fullDeleteMember 와 같은 순서: 관리자 이벤트 정리 → 거래 행 등 삭제 → profiles DELETE, 서비스 키)
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 1000, 3);
    v_r := pg_temp.redeem(v_n, pg_temp.shared_code(v_c1), gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'OK', 'W2', 'N 쿠폰 받기');
    v_id1 := (pg_temp.js(v_r) ->> 'redemption_id')::uuid;
    v_log := v_log || pg_temp.want(pg_temp.svc(format('SELECT public.scrub_member_admin_events(%L::uuid)', v_n)), 'OK', 'W2', '관리자 이벤트 정리');
    v_log := v_log || pg_temp.want(pg_temp.svc_sql(format('DELETE FROM public.exam_papers WHERE user_id = %L::uuid', v_n)), 'OK', 'W2', 'exam_papers 삭제');
    v_log := v_log || pg_temp.want(pg_temp.svc_sql(format('DELETE FROM public.questions WHERE user_id = %L::uuid', v_n)), 'OK', 'W2', 'questions 삭제');
    v_log := v_log || pg_temp.want(pg_temp.svc_sql(format('DELETE FROM public.support_tickets WHERE user_id = %L::uuid', v_n)), 'OK', 'W2', 'support_tickets 삭제');
    v_log := v_log || pg_temp.want(pg_temp.svc_sql(format('DELETE FROM public.credit_transactions WHERE user_id = %L::uuid', v_n)), 'OK', 'W2', 'credit_transactions 삭제');
    v_log := v_log || pg_temp.want(pg_temp.svc_sql(format('DELETE FROM public.ai_question_generation_runs WHERE user_id = %L::uuid', v_n)), 'OK', 'W2', 'ai_question_generation_runs 삭제');
    v_log := v_log || pg_temp.want(pg_temp.delete_test_profile(v_n), 'OK', 'W2', 'profiles DELETE 성공');
    v_log := v_log || pg_temp.ensure((SELECT r.user_id IS NULL AND r.credit_source_id IS NULL FROM public.coupon_redemptions r WHERE r.id = v_id1), 'W2',
      '수령 행 user_id·credit_source_id NULL(FK SET NULL 을 보호 트리거가 허용)');`)
const W3 = isolatedCase('rh_w3', 'W3', `
${ENABLE}
${NONPAYER}
    -- (10) 회수 전에 탈퇴: 받기 → 비결제 익명화 → 그 수령 1건 회수 → 회수량 0·RAISE 없음·수령 행만 회수 표시
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 1000, 3);
    v_r := pg_temp.redeem(v_n, pg_temp.shared_code(v_c1), gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'OK', 'W3', 'N 쿠폰 받기');
    v_id1 := (pg_temp.js(v_r) ->> 'redemption_id')::uuid;
    v_s1 := pg_temp.src(v_id1);
    v_log := v_log || pg_temp.want(pg_temp.anonymize(v_n, pg_temp.withdraw_request(v_n)), 'OK', 'W3', '비결제 익명화(쿠폰 잔액 포함 소멸)');
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.id = v_s1) AND pg_temp.src(v_id1) IS NULL, 'W3', '원천 삭제·수령 행 원천 NULL');
    v_r := pg_temp.revoke(v_t1, v_c1, v_id1, 'rh30-rv-' || gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'OK', 'W3', '그 수령 1건 회수 → RAISE 없음');
    v_log := v_log || pg_temp.ensure((pg_temp.js(v_r) ->> 'revoked')::integer = 0 AND pg_temp.js(v_r) -> 'affected' = '[]'::jsonb
      AND (SELECT r.revoked_at IS NOT NULL AND r.revoked_credits = 0 FROM public.coupon_redemptions r WHERE r.id = v_id1), 'W3', '회수량 0·affected 없음·수령 행만 회수 표시');`)

// ── e: 보고 ──────────────────────────────────────────────────────────────────────────────────────────────────
const E0 = `
-- ===== E0: 사본 적용 전 바탕 정의(30번 전)의 보고 결과를 남긴다(같은 거래라 now() 가 같다) =====
DO $rh_e0$
DECLARE
  v text;
BEGIN
  PERFORM pg_temp.ctx_set('flow_from', (now() - interval '90 days')::text);
  PERFORM pg_temp.ctx_set('flow_to', (now() + interval '1 hour')::text);
  PERFORM pg_temp.ctx_set('flow_base', pg_temp.flow(pg_temp.ctx('flow_from')::timestamptz, pg_temp.ctx('flow_to')::timestamptz)::text);
  v := pg_temp.svc(format('SELECT jsonb_agg(to_jsonb(x) ORDER BY x.day) FROM public.report_market_daily(%L::timestamptz, %L::timestamptz, NULL) x',
    now() - interval '30 days', now() + interval '1 hour'));
  IF v NOT LIKE 'OK %' THEN
    PERFORM pg_temp.fail('E0', '바탕 report_market_daily 실패: ' || v);
  END IF;
  PERFORM pg_temp.ctx_set('daily_base', substr(v, 4));
  INSERT INTO _rh_log (test, msg) VALUES ('E0', '바탕 정의 지문 report_credit_flow ' || pg_temp.md5_of('public.report_credit_flow(timestamp with time zone,timestamp with time zone)')
    || ' · report_market_daily ' || pg_temp.md5_of('public.report_market_daily(timestamp with time zone,timestamp with time zone,text)') || ' — 결과를 남김(최근 90일·30일)');
END
$rh_e0$;
`
const E1 = isolatedCase('rh_e1', 'E1', `
    -- 회귀: 쿠폰 데이터 없이 같은 기간으로 새 정의 = 바탕 정의(쿠폰 키만 더해짐)
    v_j := pg_temp.flow(pg_temp.ctx('flow_from')::timestamptz, pg_temp.ctx('flow_to')::timestamptz);
    v_j2 := pg_temp.ctx('flow_base')::jsonb;
    v_log := v_log || pg_temp.ensure(v_j -> 'lines' = v_j2 -> 'lines' AND v_j -> 'warnings' = v_j2 -> 'warnings', 'E1',
      'report_credit_flow 90일: 기존 줄(grant·expire·market_*·withdrawal_forfeit 등) 건수·합과 경고가 바탕 정의와 같음(' || jsonb_array_length(v_j -> 'lines') || '줄)');
    v_log := v_log || pg_temp.ensure((v_j -> 'balance') - 'at' - 'coupon' = (v_j2 -> 'balance') - 'at' AND (v_j -> 'balance' ->> 'coupon')::bigint = 0, 'E1',
      '잔액 active·pendingRefund 같음, 새 키 coupon = 0');
    v_r := pg_temp.svc(format('SELECT jsonb_agg(to_jsonb(x) ORDER BY x.day) FROM public.report_market_daily(%L::timestamptz, %L::timestamptz, NULL) x',
      now() - interval '30 days', now() + interval '1 hour'));
    v_log := v_log || pg_temp.ensure(pg_temp.strip_key(pg_temp.js(v_r), 'couponC') = pg_temp.ctx('daily_base')::jsonb
      AND NOT jsonb_path_exists(pg_temp.js(v_r), '$.**.couponC ? (@ != 0)'), 'E1',
      'report_market_daily 30일: 기존 n·c 불변, couponC 는 모두 0');`)
const E2 = isolatedCase('rh_e2', 'E2', `
${ENABLE}
    v_j3 := pg_temp.daily_tot(v_from, v_to);
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 3000, 3, 1);
    v_r := pg_temp.redeem(v_u, pg_temp.shared_code(v_c1), gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'OK', 'E2', '회원 U 쿠폰 3,000(유효 1일) 받기');
    v_s1 := pg_temp.src((pg_temp.js(v_r) ->> 'redemption_id')::uuid);
    v_o1 := pg_temp.buy(v_u, 1000);
    v_o2 := pg_temp.buy(v_u, 1000);
    UPDATE public.market_purchase_orders SET created_at = now() - interval '1 day' WHERE id = v_o1;
    v_log := v_log || pg_temp.want(pg_temp.approve(pg_temp.refund_req(v_o1)), 'OK', 'E2', '첫 주문 환불 → 재지급');
    v_s2 := pg_temp.reissued_of(v_s1);
    v_log := v_log || pg_temp.ensure(public.credit_source_origin_category(v_s2) = 'coupon', 'E2', '재지급 원천의 계통 = coupon');
    -- 끊긴 연결: 위 원천을 지우면 마지막으로 찾은(존재하는) 원천의 분류
    BEGIN
      DELETE FROM public.credit_sources WHERE id = v_s1;
      v_r2 := public.credit_source_origin_category(v_s2);
      RAISE EXCEPTION 'RH_SUB';
    EXCEPTION WHEN raise_exception THEN
      IF SQLERRM <> 'RH_SUB' THEN
        RAISE;
      END IF;
    END;
    v_log := v_log || pg_temp.ensure(v_r2 = 'system_refund' AND pg_temp.rem(v_s1) = 1000, 'E2', '위쪽 원천이 없는 연결 → 마지막으로 찾은 원천 분류(system_refund), 지운 것은 되돌림');
    -- 원소 키가 sourceId 인 주문, 쿠폰 계통 재지급 원천을 쓴 주문
    v_c2 := pg_temp.new_coupon(v_t1, 'shared', 500, 3);
    v_r := pg_temp.redeem(v_u, pg_temp.shared_code(v_c2), gen_random_uuid());
    v_s3 := pg_temp.src((pg_temp.js(v_r) ->> 'redemption_id')::uuid);
    v_o3 := pg_temp.buy_from(v_u, jsonb_build_array(jsonb_build_object('s', v_s3, 'a', 500)), 'sourceId');
    v_o4 := pg_temp.buy_from(v_u, jsonb_build_array(jsonb_build_object('s', v_s2, 'a', 500)), 'source_id');
    v_r := pg_temp.split(v_o4);
    v_log := v_log || pg_temp.ensure((pg_temp.js(v_r) -> 'coupon' ->> 'consumed')::integer = 500 AND (pg_temp.js(v_r) -> 'paid' ->> 'consumed')::integer = 0, 'E2',
      '계통 나눔: 쿠폰 계통 재지급 원천을 쓴 주문은 coupon 쪽(서비스 역할)');
    v_r := pg_temp.split(v_o3);
    v_log := v_log || pg_temp.ensure((pg_temp.js(v_r) -> 'coupon' ->> 'consumed')::integer = 500, 'E2', '계통 나눔: 원소 키 sourceId 도 읽음');
    -- 회수 전 보고: 쿠폰 지급·재지급 줄·잔액 coupon
    v_j := pg_temp.flow(v_from, v_to);
    v_log := v_log || pg_temp.ensure((pg_temp.flow_line(v_j, 'grant', 'coupon') ->> 'count')::integer = 2 AND (pg_temp.flow_line(v_j, 'grant', 'coupon') ->> 'credits')::integer = 3500
      AND (pg_temp.flow_line(v_j, 'grant', 'coupon_reissue') ->> 'count')::integer = 1 AND (pg_temp.flow_line(v_j, 'grant', 'coupon_reissue') ->> 'credits')::integer = 1000
      AND (v_j -> 'balance' ->> 'coupon')::integer = 1500, 'E2', 'report_credit_flow: 지급 coupon 2건 3,500·coupon_reissue 1건 1,000·잔액 coupon 1,500(S 1,000 + D 500)');
    -- 회수 미리보기 = 바로 뒤 회수 결과
    v_log := v_log || pg_temp.want(pg_temp.status(v_t1, v_c1, 'pause'), 'OK', 'E2', '중지');
    v_j2 := pg_temp.js(pg_temp.preview(v_t1, v_c1, NULL));
    v_r := pg_temp.revoke(v_t1, v_c1, NULL, 'rh30-rv-' || gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'OK', 'E2', '전체 회수');
    v_log := v_log || pg_temp.ensure((v_j2 ->> 'recoverable')::integer = (pg_temp.js(v_r) ->> 'revoked')::integer
      AND (v_j2 ->> 'unrecoverable')::integer = (pg_temp.js(v_r) ->> 'unrecoverable')::integer AND (v_j2 ->> 'expired')::integer = (pg_temp.js(v_r) ->> 'expired')::integer
      AND (v_j2 ->> 'recoverable')::integer = 1500 AND (v_j2 ->> 'recoverableReissued')::integer = 500, 'E2',
      'preview_coupon_revoke = 회수 결과(회수 1,500·그중 재지급 500·회수 못 함 ' || (v_j2 ->> 'unrecoverable') || ')');
    -- 회수된 쿠폰 주문 환불 → 대표 정산 미지급
    v_q2 := pg_temp.refund_req(v_o2);
    v_log := v_log || pg_temp.want(pg_temp.approve(v_q2), 'ERR MARKET_REFUND_NEEDS_OWNER', 'E2', '회수 뒤 환불 → NEEDS_OWNER');
    v_log := v_log || pg_temp.want(pg_temp.settle(v_q2, jsonb_build_array(jsonb_build_object('source_id', v_s1, 'unrecovered', 1000, 'reason', 'rh30'))),
      'OK', 'E2', '대표 정산 미지급');
    -- 보고
    v_j := pg_temp.flow(v_from, v_to);
    v_log := v_log || pg_temp.ensure((pg_temp.flow_line(v_j, 'coupon_revoke', NULL) ->> 'credits')::integer = 1500
      AND NOT jsonb_path_exists(v_j -> 'warnings', '$[*] ? (@.code == "revoke_count_mismatch")'), 'E2',
      'report_credit_flow: coupon_revoke 줄 1,500(양수), revoke_count_mismatch 경고 없음');
    v_r := pg_temp.svc(format('SELECT public.report_credit_usage_value(%L::timestamptz, %L::timestamptz)', v_from, v_to));
    v_log := v_log || pg_temp.ensure(jsonb_path_exists(pg_temp.js(v_r), '$.gross.rows[*] ? (@.category == "coupon" && @.credits > 0)')
      AND NOT jsonb_path_exists(pg_temp.js(v_r), '$.*.rows[*] ? (@.category == "coupon" && @.won != 0)'), 'E2', 'report_credit_usage_value: coupon 줄 0원');
    v_j2 := pg_temp.daily_tot(v_from, v_to);
    v_log := v_log || pg_temp.ensure((v_j2 ->> 'pn')::bigint - (v_j3 ->> 'pn')::bigint = 4 AND (v_j2 ->> 'pc')::bigint - (v_j3 ->> 'pc')::bigint = 3000
      AND (v_j2 ->> 'pcc')::bigint - (v_j3 ->> 'pcc')::bigint = 3000, 'E2', 'report_market_daily 구매: 4건·3,000, couponC 3,000(쿠폰 사용분 — sourceId 주문·재지급 원천 주문 포함)');
    v_log := v_log || pg_temp.ensure((v_j2 ->> 'rn')::bigint - (v_j3 ->> 'rn')::bigint = 2 AND (v_j2 ->> 'rc')::bigint - (v_j3 ->> 'rc')::bigint = 1000
      AND (v_j2 ->> 'rcc')::bigint - (v_j3 ->> 'rcc')::bigint = 1000
      AND (v_j2 ->> 'rcc')::bigint - (v_j3 ->> 'rcc')::bigint <= (v_j2 ->> 'rc')::bigint - (v_j3 ->> 'rc')::bigint, 'E2',
      'report_market_daily 환불: 2건 c 1,000, couponC 1,000(미지급 1,000 은 빠짐) ≤ c');`)
const E3 = isolatedCase('rh_e3', 'E3', `
${ENABLE}
    -- 6-6: 충전 5,000 + 쿠폰 5,000 주문 → 계통별 consumed, 충전분 먼저 복구한 부분 환불 뒤 remaining
    v_sp := pg_temp.fake_charge(v_u, 5000);
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 5000, 3);
    v_r := pg_temp.redeem(v_u, pg_temp.shared_code(v_c1), gen_random_uuid());
    v_log := v_log || pg_temp.want(v_r, 'OK', 'E3', '쿠폰 5,000 받기');
    v_s1 := pg_temp.src((pg_temp.js(v_r) ->> 'redemption_id')::uuid);
    v_o1 := pg_temp.buy_from(v_u, jsonb_build_array(jsonb_build_object('s', v_s1, 'a', 5000), jsonb_build_object('s', v_sp, 'a', 5000)), 'source_id');
    v_r := pg_temp.split(v_o1);
    v_log := v_log || pg_temp.want(v_r, 'OK', 'E3', 'market_order_credit_origin_split(서비스 역할) 권한 오류 없음');
    v_j := pg_temp.js(v_r);
    v_log := v_log || pg_temp.ensure((v_j -> 'paid' ->> 'consumed')::integer = 5000 AND (v_j -> 'coupon' ->> 'consumed')::integer = 5000
      AND (v_j -> 'paid' ->> 'consumed')::integer + (v_j -> 'coupon' ->> 'consumed')::integer + (v_j -> 'otherFree' ->> 'consumed')::integer
          + (v_j -> 'unknown' ->> 'consumed')::integer = 10000, 'E3', '섞인 주문: 계통별 consumed 합 = 주문 차감 합(유상 5,000·쿠폰 5,000)');
    -- 충전분 먼저 복구한 부분 환불(승인된 부분 환불 요청 행·주문 환불 합·원천 복구를 그 꼴로 넣는다 — 부분 환불 함수의 실제 호출은 범위 밖)
    INSERT INTO public.market_refund_requests (workspace_subject, user_id, item_id, target_kind, order_id, requested_refund_credits, approved_refund_credits,
                                               status, refund_kind, reason, allocated_items, processed_at, processed_by)
    SELECT o.workspace_subject, o.user_id, o.item_id, 'v2_order', o.id, 5000, 5000, 'approved', 'partial', 'rh30',
           jsonb_build_array(jsonb_build_object('source_id', v_sp, 'taken', 5000, 'restored', 5000, 'reissued', 0, 'unrecovered', 0, 'reason', NULL)), now(), v_t1
      FROM public.market_purchase_orders o WHERE o.id = v_o1;
    UPDATE public.market_purchase_orders SET refund_committed_credits = 5000, refunded_credits = 5000 WHERE id = v_o1;
    UPDATE public.credit_sources SET remaining_credits = remaining_credits + 5000 WHERE id = v_sp;
    v_j := pg_temp.js(pg_temp.split(v_o1));
    v_log := v_log || pg_temp.ensure((v_j -> 'paid' ->> 'remaining')::integer = 0 AND (v_j -> 'coupon' ->> 'remaining')::integer = 5000
      AND (v_j -> 'paid' ->> 'refunded')::integer = 5000
      AND (v_j -> 'paid' ->> 'remaining')::integer + (v_j -> 'coupon' ->> 'remaining')::integer + (v_j -> 'otherFree' ->> 'remaining')::integer
          + (v_j -> 'unknown' ->> 'remaining')::integer = 5000, 'E3', '부분 환불(충전분 먼저 복구) 뒤 remaining 유상 0·쿠폰 5,000, 합 = charged − committed(5,000)');`)

// ── f: 되돌리기 ────────────────────────────────────────────────────────────────────────────────────────────────
const F1 = isolatedCase('rh_f1', 'F1', `
${ENABLE}
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 1000, 3);
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t2, pg_temp.shared_code(v_c1), gen_random_uuid()), 'OK', 'F1', '쿠폰 지급 1건');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d4')), 'OK', 'F1', 'M4 down(FK 2개)');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d3')), 'OK', 'F1', 'M3 down(보고 바탕 정의)');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d2')), 'ERR COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS', 'F1', '쿠폰 행이 있으면 M2 down 이 멈춤');
    v_log := v_log || pg_temp.ensure(to_regclass('public.coupons') IS NOT NULL AND (SELECT count(*) FROM public.coupon_redemptions) = 1, 'F1', '멈춘 뒤 쿠폰 표·수령 그대로');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d1')), 'ERR PRECHECK: run M2 down (20261230101000) first', 'F1', 'M2 down 전이면 M1 down 도 멈춤');`)
const F2 = isolatedCase('rh_f2', 'F2', `
    PERFORM pg_temp.set_admin(v_t1, 'owner');
    PERFORM pg_temp.staff(v_t2, ARRAY['coupons.view', 'members.view']);
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d4')), 'OK', 'F2', 'M4 down');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d3')), 'OK', 'F2', 'M3 down');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d2')), 'OK', 'F2', 'M2 down(쿠폰 행 없음)');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d1')), 'OK', 'F2', 'M1 down(CHECK 구역 — light)');
    v_log := v_log || pg_temp.ensure(to_regclass('public.coupons') IS NULL AND to_regclass('public.coupon_redemptions') IS NULL
      AND NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
                       AND p.proname IN ('redeem_coupon', 'credit_source_origin_category', 'set_coupon_policy', 'coupon_normalize_code'))
      AND NOT EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('coupon_policy', 'coupon_content')), 'F2', '쿠폰 표·함수·설정 키 없음');
    v_log := v_log || pg_temp.ensure((SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c WHERE c.conrelid = 'public.credit_sources'::regclass
        AND c.conname = 'credit_sources_source_category_check') NOT LIKE '%coupon%'
      AND pg_temp.md5_of('public.report_credit_flow(timestamp with time zone,timestamp with time zone)') = '3a630c89da13d32af5bab179d550369c'
      AND pg_temp.md5_of('public.report_market_daily(timestamp with time zone,timestamp with time zone,text)') = '2fcea147de00247be1a9043335a2cd51'
      AND pg_temp.md5_of('public.replace_admin_permission_grants(uuid,uuid,jsonb)') = 'aa41cfbf523fc1a4f93aac37641476a9', 'F2',
      '분류 CHECK·보고 함수 2개·권한 교체 함수가 바탕 값으로');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.admin_permission_grants g WHERE g.user_id = v_t2 AND g.permission = 'coupons.view') = 1, 'F2',
      'coupons.* 권한 행은 남음(28번 down 관례)');`)

// ── 파일 조립 ──────────────────────────────────────────────────────────────────────────────────────────────────
const copyBlock = (label, sql) => `
-- ===== 사본: ${label} =====
${sql}
`
const LIGHT_APPLY = () => copyBlock('M1 light', copyOf('M1', { light: true })) + copyBlock('M2 light', copyOf('M2', { light: true })) + copyBlock('M3', copyOf('M3'))
const WHEN = '결제가 한가한 새벽(KST 01:00~03:00, pg_cron 시각을 비켜), 8-5 2 의 한가한지 조회 바로 뒤에 한 파일씩(credit_sources 를 ROLLBACK 까지 ACCESS EXCLUSIVE — 10초 상한).'

function srcLines(sources) {
  return Object.entries(sources).map(([key, text]) => `SELECT pg_temp.ctx_set('${key}', ${dollar(`rh_src_${key}`, text)});\n`).join('')
}

// 생성기 검사: profiles 를 바꾸는 문장은 @test.com 조건이 있는 pg_temp 도우미 안에만
export function assertTestOnlyProfileWrites(authored, name) {
  const re = /UPDATE public\.profiles|DELETE FROM public\.profiles/g
  for (const match of authored.matchAll(re)) {
    const start = authored.lastIndexOf('CREATE FUNCTION pg_temp.', match.index)
    const end = authored.indexOf('$f$;', match.index)
    if (start < 0 || end < 0 || authored.lastIndexOf('$f$;', match.index) > start) {
      throw new Error(`${name}: profiles write outside a pg_temp helper`)
    }
    if (!authored.slice(start, end).includes("u.email LIKE '%@test.com'")) throw new Error(`${name}: profiles write without @test.com condition`)
  }
}

// 생성기 검사: 파일의 LOCK 문 순서(EXECUTE 로만 도는 사본 문자열 $rh_src_…$ 는 빼고)
export function lockStatements(content) {
  const top = content.replace(/\$rh_src_([a-z0-9_]+)\$[\s\S]*?\$rh_src_\1\$/g, '')
  return [...top.matchAll(/^LOCK TABLE public\.([a-z_]+) IN ([A-Z ]+) MODE;$/gm)].map((m) => `${m[1]} ${m[2]}`)
}

function assemble(name, { lockFirst = false, setup, sources = {}, before = '', copies, cases }) {
  const authored = preludeHead({ title: FILES[name], when: WHEN, lockFirst }) + PRELUDE_HELPERS
  const authoredTail = setupBlock(setup) + before
  assertTestOnlyProfileWrites(authored + authoredTail + cases, name)
  return authored + srcLines(sources) + authoredTail + copies + cases + LEFTOVER + finishBlock(name) + FOOT
}

export function buildRehearsalFiles() {
  const files = {}
  files['a_apply.sql'] = assemble('a_apply.sql', {
    setup: { need: 0 },
    sources: { src_m1_down_policy: policyDropSection() },
    copies: copyBlock('M1(정책 포함)', copyOf('M1')) + copyBlock('M2', copyOf('M2')) + copyBlock('M3', copyOf('M3')) + copyBlock('M4', copyOf('M4')),
    cases: A1 + AZ,
  })
  files['b_redeem.sql'] = assemble('b_redeem.sql', { setup: { need: 5 }, copies: LIGHT_APPLY(), cases: B1 + B2 + B3 + B4 })
  files['c_distribution.sql'] = assemble('c_distribution.sql', { setup: { need: 5 }, copies: LIGHT_APPLY(), cases: C1 + C2 + C3 + C4 })
  files['d1_revoke_refund.sql'] = assemble('d1_revoke_refund.sql', {
    setup: { need: 5, needU: true, needItem: true, needPm: true }, copies: LIGHT_APPLY(), cases: D1 + D2 + D3,
  })
  files['d2_withdrawal.sql'] = assemble('d2_withdrawal.sql', {
    setup: { need: 2, needN: true, needItem: true }, copies: LIGHT_APPLY() + copyBlock('M4', copyOf('M4')), cases: W1 + W2 + W3,
  })
  files['e_reports.sql'] = assemble('e_reports.sql', {
    setup: { need: 2, needU: true, needItem: true, needPm: true }, before: E0, copies: LIGHT_APPLY(), cases: E1 + E2 + E3,
  })
  files['f_down.sql'] = assemble('f_down.sql', {
    lockFirst: true,
    setup: { need: 2 },
    sources: { src_d4: copyOf('D4'), src_d3: copyOf('D3'), src_d2: copyOf('D2'), src_d1: copyOf('D1', { light: true }) },
    copies: LIGHT_APPLY() + copyBlock('M4', copyOf('M4')),
    cases: F1 + F2,
  })

  for (const [name, content] of Object.entries(files)) {
    if (/^\s*COMMIT\s*;/m.test(content)) throw new Error(`${name} contains a COMMIT statement`)
    if (!content.trimEnd().endsWith('ROLLBACK;')) throw new Error(`${name} must end with ROLLBACK`)
    const locks = lockStatements(content)
    if (JSON.stringify(locks) !== JSON.stringify(LOCK_ORDER[name])) throw new Error(`${name}: LOCK order ${JSON.stringify(locks)}`)
    if (name !== 'a_apply.sql' && /CREATE POLICY|LOCK TABLE public\.system_settings/.test(content)) throw new Error(`${name}: light copy still touches system_settings policies`)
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
