// 28번 묶음 리허설 생성기(계획 docs/plan-bundle28-download-period.md 12-1 의 9·12-3: 실제 파일을 실행하고, 사본은 생성기로 만들어 계약 시험으로 고정).
//   node supabase/scripts/bundle28_rehearsal/generate.mjs           → 이 폴더의 *.sql 을 다시 쓴다
//   node supabase/scripts/bundle28_rehearsal/generate.mjs --check   → 다시 만든 값과 파일이 다르면 실패
// 실행(운영 DB, postgres): supabase db query --remote --yes -o json --file supabase/scripts/bundle28_rehearsal/<파일>
//   모든 파일은 BEGIN … 마지막 SELECT … ROLLBACK 이다(COMMIT 없음). 결과는 ON COMMIT DROP 임시 표 _rh_log 로 받는다.
//   경우마다 표지 예외(RH_ISOLATE)로 격리한다 — 경우 안에서 만든 행·바꾼 설정은 그 경우가 끝나면 되돌려진다.
// 언제: 28번은 주문·동의 기록 표에 열을 더하므로 light 사본이 없다. 모든 파일이 거래가 끝날 때까지 두 표에 ACCESS EXCLUSIVE 를 쥔다
//   (그동안 보관함·결제·관리자 주문 읽기가 기다린다). 그래서 판정표를 네 파일로 나눠 한 번의 호출이 10초 안에 끝나게 했고
//   (statement_timeout 8초·transaction_timeout 10초·lock_timeout 2초), 결제가 한가한 시간에 한 파일씩 돌린다.
//   호출마다 열·함수·트리거를 다시 만들고 롤백한다. 사본이 원본과 다른 곳은 그 시간 제한 두 줄뿐이다(TIMEOUT_LINES).
// 역할: SQL 편집기(postgres)로만 돌리면 권한 문제가 보이지 않는다. 서비스 키의 쓰기에서 도는 항목은 거래 안에서 SET LOCAL ROLE service_role 로
//   돌린다(A1 — 계획 3-8). postgres 로만 돌린 결과는 통과로 치지 않는다.
// 계정: @test.com 시험 계정만 쓴다(실회원 id 를 쓰지 않음, 3개 미만이면 멈춤). 가짜 주문·동의 기록·다운로드 기록·환불 요청은 그 계정에만 만든다.
//   관리자 역할(대표)은 id 만 읽는다. 가짜 주문의 idempotency_key 는 'rh28-' 로 시작한다(롤백 전 남은 행 0 확인).
// 숫자(4판): 시행 값은 보관 7·받은 뒤 7·환불 7 이다(세 숫자가 같다). 시행 스크립트를 실제로 돌리는 경우(D2·D3)와 '세 숫자가 같을 때' 경우
//   (B2·B4·C1·C2·C3 의 '시행 값' 줄, D4)는 그 값으로 본다. 그 밖의 가짜 주문·가짜 설정은 일부러 보관 30·받은 뒤 7 처럼 서로 다른 값을 쓴다 —
//   두 값이 같으면 트리거·함수가 어느 열(보관 일수인지 받은 뒤 일수인지)로 계산했는지 가려낼 수 없다. 그 30 은 시험용 값이고 시행 값이 아니다.
// 이 생성기가 다루지 못하는 판정표 줄(계획 12-3 — 구현 보고의 '확인 못 함'에 적었다):
//   · 동시에 처음 받는 경우(한 거래로는 재현할 수 없다 — 순서대로 두 번으로 본다)
//   · 패키지 구성 기록이 있어야 하는 줄(두 주문이 같은 파일을 덮는 다섯 줄의 '받은 자료'·부분 환불 금액 변화, 일부 환불 뒤 새 권리, 구성 기록에 없는 분류)
//   · checkout_market_selection 의 실제 호출(크레딧·상품이 있어야 한다 — 주문 값 채우기 트리거는 서비스 키 역할의 주문 INSERT 로 본다)
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const ROOT = join(HERE, '../../..')
const read = (path) => readFileSync(join(ROOT, path), 'utf8')

export const SOURCES = {
  migration: 'supabase/migrations/20261228100000_market_download_period.sql',
  down: 'supabase/rollback/20261228100000_market_download_period_down.sql',
  prepare: 'supabase/scripts/20261228_bundle28_prepare.sql',
  periodsOn: 'supabase/scripts/20261228_bundle28_periods_on.sql',
  periodsOff: 'supabase/scripts/20261228_bundle28_periods_off.sql',
  bulkExtend: 'supabase/scripts/20261228_bundle28_bulk_extend.sql',
  examples: 'tests/fixtures/bundle28-consent-examples.json',
  popupMigration: 'supabase/migrations/20261224100000_site_notice_popup_body_limit.sql',
  popupDown: 'supabase/rollback/20261224100000_site_notice_popup_body_limit_down.sql',
  // 기한 하루 전 알림(계획 11절) — E 파일만 쓴다(A~D 사본은 이 파일들을 싣지 않는다)
  reminderMigration: 'supabase/migrations/20261228101000_market_download_reminder.sql',
  reminderDown: 'supabase/rollback/20261228101000_market_download_reminder_down.sql',
  reminderCron: 'supabase/migrations/20261228110000_market_download_reminder_cron.sql',
  reminderCronDown: 'supabase/rollback/20261228110000_market_download_reminder_cron_down.sql',
  // 약관 즉시 개정(계획 16절) — F 파일만 쓴다(마이그레이션 사본은 싣지 않는다)
  termsImmediate: 'supabase/scripts/20261201_bundle28_terms_immediate.sql',
}
export const SCRIPT_TAGS = { prepare: 'bundle28_prepare', periodsOn: 'bundle28_periods_on', periodsOff: 'bundle28_periods_off', bulkExtend: 'bundle28_bulk_extend' }
// 시행·끄기 스크립트의 두 번째 DO 블록(기한 하루 전 알림 — E 파일만 쓴다)
export const REMINDER_SCRIPT_TAGS = { reminderOn: 'bundle28_reminder_on', reminderOff: 'bundle28_reminder_off' }
// 사본이 원본과 다른 곳: 시간 제한 두 줄(리허설은 표 잠금을 쥔 채 오래 서 있으면 안 된다)
export const TIMEOUT_LINES = [
  "SET LOCAL lock_timeout = '3s';\nSET LOCAL statement_timeout = '60s';",
  "SET LOCAL lock_timeout = '2s';\nSET LOCAL statement_timeout = '8s';",
]
// 스크립트 사본에서 바꾸는 상수 줄(각 줄은 원본에 정확히 1번 — 실행 때 pg_temp.subst_once 가 다시 확인한다)
export const SCRIPT_LINES = {
  mode: 'c_mode constant text := NULL;',
  policyMd5: 'c_market_policy_md5 constant text := NULL;',
  termsMode: 'c_terms_mode constant text := NULL;',
  legalBasis: 'c_legal_basis constant text := NULL;',
  deployedCommit: 'c_deployed_commit constant text := NULL;',
  refundDaysAfter: 'c_refund_days_after constant integer := NULL;',
  textsConfirmed: 'c_texts_confirmed constant boolean := NULL;',
  oldCodeCompatible: 'c_old_code_compatible constant boolean := false;',
  windowStart: 'c_window_start constant timestamptz := NULL;',
  windowEnd: 'c_window_end constant timestamptz := NULL;',
  extendDays: 'c_extend_days constant integer := NULL;',
  reason: 'c_reason constant text := NULL;',
  expectedCount: 'c_expected_count constant integer := NULL;',
  expectedIdsMd5: 'c_expected_ids_md5 constant text := NULL;',
}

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
  const block = match[0].slice(1, -1)
  for (const [key, line] of Object.entries(SCRIPT_LINES)) {
    if (block.split(line).length > 2) throw new Error(`${label}: ${key} line appears more than once`)
  }
  return block
}

// 마이그레이션의 '그대로' 목록(사전 점검 v_same)과 새 값 목록(VERIFY v_md5)을 원본에서 읽는다 — A0 이 같은 값을 다시 본다.
export function pinnedFunctions() {
  const migration = read(SOURCES.migration)
  const verify = migration.slice(migration.indexOf('DO $verify_market_download_period$'))
  const block = (name) => {
    const start = verify.indexOf(`  ${name} text[][] := ARRAY[`)
    return [...verify.slice(start, verify.indexOf('  ];', start)).matchAll(/ARRAY\['([^']+)', '([0-9a-f]{32})'\]/g)].map((m) => [m[1], m[2]])
  }
  const changed = block('v_md5')
  const same = block('v_same')
  if (changed.length !== 13 || same.length !== 10) throw new Error(`pinned functions: ${changed.length} new, ${same.length} same`)
  return { changed, same }
}

// ── 공통 머리: 임시 표·도우미(거래 안에서만 산다) ─────────────────────────────────────────────────────────────
// 공통 머리는 세 조각이다: 거래·시간 제한·임시 표(preludeHead), 도우미 함수(PRELUDE_HELPERS), 28번 원본 사본(prelude 끝의 ctx_set 줄).
//   F(약관 즉시 개정)는 마이그레이션 사본을 싣지 않으므로 앞의 두 조각만 쓴다. A~E·P 의 결과 글은 나누기 전과 같다.
function preludeHead({ title, when }) {
  return `-- 28번 묶음 리허설: ${title}
-- 생성 파일(손으로 고치지 않는다): node supabase/scripts/bundle28_rehearsal/generate.mjs 가 원본에서 만든다.
-- 실행: supabase db query --remote --yes -o json --file supabase/scripts/bundle28_rehearsal/<이 파일> (COMMIT 없음, 마지막 SELECT 가 결과)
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
-- 함수 응답(jsonb)의 code 가 기대와 같은지
CREATE FUNCTION pg_temp.code(p_result jsonb, p_code text, p_test text, p_msg text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF COALESCE(p_result ->> 'code', CASE WHEN (p_result ->> 'ok') = 'true' THEN 'OK' END) IS DISTINCT FROM p_code THEN
    PERFORM pg_temp.fail(p_test, p_msg || ' — 기대 ' || p_code || ', 실제 ' || left(coalesce(p_result::text, 'NULL'), 400));
  END IF;
  RETURN p_msg || ' → ' || p_code;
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
CREATE FUNCTION pg_temp.policy() RETURNS jsonb LANGUAGE sql AS $f$ SELECT value FROM public.system_settings WHERE key = 'market_purchase_policy' $f$;
CREATE FUNCTION pg_temp.set_policy(p_value jsonb) RETURNS void LANGUAGE sql AS $f$
  UPDATE public.system_settings SET value = p_value WHERE key = 'market_purchase_policy'
$f$;
CREATE FUNCTION pg_temp.policy_md5() RETURNS text LANGUAGE sql AS $f$ SELECT md5(value::text) FROM public.system_settings WHERE key = 'market_purchase_policy' $f$;
-- 자료 동의 지문(2판 묶음) — 닫혀 있으면 NULL
CREATE FUNCTION pg_temp.fp(p_value jsonb) RETURNS text LANGUAGE sql AS $f$
  SELECT public.build_checkout_consent_v2('market', p_value, (p_value ->> 'refundDays')::integer) -> 'details' ->> 'noticeSha256'
$f$;
-- 두 일수를 켠 정책 값(시험용): 지금 값에 두 일수와 다운로드 기간 요약 줄만 더한다
CREATE FUNCTION pg_temp.policy_on(p_hold jsonb, p_after jsonb) RETURNS jsonb LANGUAGE sql AS $f$
  SELECT v || jsonb_build_object('downloadHoldDays', p_hold, 'downloadAfterDays', p_after,
    'consentSummary', (v -> 'consentSummary') || jsonb_build_object('downloadPeriod', '보관 {자료보관기간} 받은 뒤 {자료다운로드기간}'))
    FROM (SELECT pg_temp.policy() AS v) s
$f$;
-- 마감 식(환불과 같은 식): 기준 시각의 한국 날짜 다음 날부터 N 일째 되는 날 24:00
CREATE FUNCTION pg_temp.deadline(p_at timestamptz, p_days integer) RETURNS timestamptz LANGUAGE sql AS $f$
  SELECT ((((p_at AT TIME ZONE 'Asia/Seoul')::date + p_days + 1)::timestamp) AT TIME ZONE 'Asia/Seoul')
$f$;
-- 고른 날의 24:00(한국 시간)
CREATE FUNCTION pg_temp.day_end(p_day date) RETURNS timestamptz LANGUAGE sql AS $f$ SELECT ((p_day + 1)::timestamp AT TIME ZONE 'Asia/Seoul') $f$;
CREATE FUNCTION pg_temp.ord(p_id uuid) RETURNS public.market_purchase_orders LANGUAGE sql AS $f$
  SELECT o FROM public.market_purchase_orders o WHERE o.id = p_id
$f$;
-- 가짜 주문: 결제 묶음 + (p_ack 이면) 동의 기록 + 주문. 세 숫자는 주문 값 채우기 트리거가 동의 기록에서 읽어 넣는다.
CREATE FUNCTION pg_temp.fake_order(p_user uuid, p_type text, p_created timestamptz, p_refund integer, p_hold integer, p_after integer,
                                   p_ack boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_key uuid := gen_random_uuid();
  v_batch uuid;
  v_id uuid;
BEGIN
  INSERT INTO public.market_checkout_batches (user_id, mode, idempotency_key, request_payload, total_credits, result_payload, created_at)
  VALUES (p_user, 'cart', v_key, '{}'::jsonb, 10, '{}'::jsonb, p_created) RETURNING id INTO v_batch;
  IF p_ack THEN
    INSERT INTO public.market_purchase_notice_acks (user_id, idempotency_key, notice_sha256, notice_text, refund_days,
                                                    download_hold_days, download_after_days)
    VALUES (p_user, v_key, repeat('a', 64), 'rh28', p_refund, p_hold, p_after);
  END IF;
  INSERT INTO public.market_purchase_orders (workspace_subject, user_id, item_id, purchase_type, idempotency_key, original_price_credits,
                                             charged_credits, checkout_batch_id, created_at)
  VALUES (pg_temp.ctx('subject'), p_user, pg_temp.uid('item'), p_type, 'rh28-' || v_key::text, 10, 10, v_batch, p_created)
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
-- 가짜 다운로드 기록(유료 파일 기록 꼴). 권리 행은 active 가 아닌 것으로 만들어 유일 색인과 부딪치지 않는다.
CREATE FUNCTION pg_temp.fake_entitlement(p_order uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO public.market_entitlements (workspace_subject, user_id, item_id, scope, source_order_id, status)
  SELECT o.workspace_subject, o.user_id, o.item_id, 'item', o.id, 'refunded' FROM public.market_purchase_orders o WHERE o.id = p_order
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
CREATE FUNCTION pg_temp.download_sql(p_order uuid, p_entitlement uuid, p_at timestamptz) RETURNS text LANGUAGE sql AS $f$
  SELECT format('INSERT INTO public.market_download_events (user_id, item_id, asset_kind, workspace_subject, event_target_type, order_id, '
    || 'entitlement_id, subproduct_file_id, created_at) SELECT o.user_id, o.item_id, %L, o.workspace_subject, %L, o.id, %L::uuid, %L::uuid, %L::timestamptz '
    || 'FROM public.market_purchase_orders o WHERE o.id = %L::uuid', 'subproduct_file', 'subproduct_file', p_entitlement, pg_temp.ctx('file'), p_at, p_order)
$f$;
CREATE FUNCTION pg_temp.fake_request(p_order uuid, p_created timestamptz) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO public.market_refund_requests (workspace_subject, user_id, item_id, target_kind, order_id, requested_refund_credits, status,
                                             reason, created_at)
  SELECT o.workspace_subject, o.user_id, o.item_id, 'v2_order', o.id, 10, 'pending', 'rh28', p_created
    FROM public.market_purchase_orders o WHERE o.id = p_order
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
-- 환불 거부 UPDATE(TS 가 서비스 키로 하는 꼴 그대로 — src/lib/market-refunds.ts rejectMarketRefund)
CREATE FUNCTION pg_temp.reject_sql(p_request uuid, p_status text DEFAULT 'rejected') RETURNS text LANGUAGE sql AS $f$
  SELECT format('UPDATE public.market_refund_requests SET status = %L, reject_code = %L, admin_note = %L, processed_by = %L::uuid, processed_at = now() '
    || 'WHERE id = %L::uuid AND status = %L', p_status, 'OTHER', 'rh28', pg_temp.ctx('owner'), p_request, 'pending')
$f$;

-- 시행 스크립트가 보는 약관 상태·옛 환불 기간 표현을 거래 안에서만 맞춘다(약관 개정이 시행되고 대표가 글을 고친 뒤의 모습).
--   조항 글 조각은 시행 스크립트 상수와 같은 글이다. 약관 고지 기간이라 본문이 잠겨 있으면 'ERR …'를 돌려주고, 그 경우는 건너뛴다.
CREATE FUNCTION pg_temp.terms_ready(p_days integer) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.system_settings SET value = jsonb_set(jsonb_set(value, '{policyDocuments,serviceTerms,content}',
      to_jsonb((value -> 'policyDocuments' -> 'serviceTerms' ->> 'content') || chr(10) || '구매 자료를 받을 수 있는 기간은 다음과 같으며, 일수는 상품 화면과 결제 화면에 표시합니다.')),
      '{policyDocuments,refundPolicy,content}', to_jsonb(replace(value -> 'policyDocuments' -> 'refundPolicy' ->> 'content',
        format('받지 않은 자료는 구매일 다음 날부터 %s일째 되는 날 24시까지 환불을 신청할 수 있습니다.', p_days),
        '받지 않은 자료는 구매일 다음 날부터 7일째 되는 날 24시까지 환불을 신청할 수 있습니다.')))
   WHERE key = 'site_footer_content';
  UPDATE public.system_settings SET value = jsonb_set(value, '{refund_items}', replace((value -> 'refund_items')::text, '30일째 되는 날까지', '안내된 환불 기간까지')::jsonb)
   WHERE key = 'pricing_page_content';
  UPDATE public.system_settings SET value = jsonb_set(value, '{texts}', replace((value -> 'texts')::text, '구매 뒤 30일 안', '구매할 때 안내된 환불 기간 안')::jsonb)
   WHERE key = 'member_suspension_policy';
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR ' || left(SQLERRM, 300);
END $f$;

`
function prelude({ title, when }) {
  const sources = read
  return preludeHead({ title, when }) + PRELUDE_HELPERS + `SELECT pg_temp.ctx_set('src_migration', ${dollar('rh_src_migration', migrationCopy())});
SELECT pg_temp.ctx_set('src_down', ${dollar('rh_src_down', downCopy())});
SELECT pg_temp.ctx_set('src_prepare', ${dollar('rh_src_prepare', extractDoBlock(sources(SOURCES.prepare), SCRIPT_TAGS.prepare, 'prepare'))});
SELECT pg_temp.ctx_set('src_on', ${dollar('rh_src_on', extractDoBlock(sources(SOURCES.periodsOn), SCRIPT_TAGS.periodsOn, 'periods on'))});
SELECT pg_temp.ctx_set('src_off', ${dollar('rh_src_off', extractDoBlock(sources(SOURCES.periodsOff), SCRIPT_TAGS.periodsOff, 'periods off'))});
SELECT pg_temp.ctx_set('src_popup_migration', ${dollar('rh_src_popup', sources(SOURCES.popupMigration))});
SELECT pg_temp.ctx_set('src_popup_down', ${dollar('rh_src_popup_down', sources(SOURCES.popupDown))});
SELECT pg_temp.ctx_set('src_bulk', ${dollar('rh_src_bulk', extractDoBlock(sources(SOURCES.bulkExtend), SCRIPT_TAGS.bulkExtend, 'bulk extend'))});
`
}

const BEFORE_APPLY = `
-- ===== 적용 전 값(적용 뒤와 대조): 자료 동의 지문, 완료 주문의 환불 마감(지금 설정 값으로 센 것) =====
SELECT pg_temp.ctx_set('fp_before', pg_temp.fp(pg_temp.policy()));
SELECT pg_temp.ctx_set('deadlines_before', (SELECT coalesce(md5(string_agg(o.id::text || public.market_refund_deadline(o.created_at, public.market_purchase_refund_days())::text, ',' ORDER BY o.id)), '')
  FROM public.market_purchase_orders o WHERE o.status = 'completed'));
`

const SETUP = `
-- ===== 계정(@test.com 시험 계정 3개)·대표 id·상품·파일(읽기만) =====
DO $rh_setup$
DECLARE
  v_pool uuid[];
  v_owner uuid;
  v_file record;
BEGIN
  SELECT coalesce(array_agg(p.id ORDER BY u.created_at), '{}') INTO v_pool
    FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE u.email LIKE '%@test.com' AND p.withdrawn_at IS NULL AND p.is_admin IS NOT TRUE;
  IF cardinality(v_pool) < 3 THEN
    RAISE EXCEPTION 'RH FAIL [setup] @test.com 시험 계정이 모자람(%개, 필요 3) — 실회원 id 로 대신하지 않고 멈춘다', cardinality(v_pool);
  END IF;
  PERFORM pg_temp.ctx_set('U', v_pool[1]::text);
  PERFORM pg_temp.ctx_set('A', v_pool[2]::text);
  PERFORM pg_temp.ctx_set('B', v_pool[3]::text);
  SELECT p.id INTO v_owner FROM public.profiles p WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND p.withdrawn_at IS NULL ORDER BY p.id LIMIT 1;
  IF v_owner IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] 대표 계정 없음';
  END IF;
  PERFORM pg_temp.ctx_set('owner', v_owner::text);
  SELECT f.id, f.item_id, f.workspace_subject INTO v_file FROM public.market_subproduct_files f ORDER BY f.created_at, f.id LIMIT 1;
  IF v_file.id IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] 서브상품 파일 행 없음(가짜 다운로드 기록의 FK)';
  END IF;
  PERFORM pg_temp.ctx_set('file', v_file.id::text);
  PERFORM pg_temp.ctx_set('item', v_file.item_id::text);
  PERFORM pg_temp.ctx_set('subject', v_file.workspace_subject);
  IF public.market_purchase_download_hold_days() IS NOT NULL OR public.market_purchase_download_after_days() IS NOT NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] 이 리허설은 시행 전(두 일수 없음) 상태에서 돌린다';
  END IF;
  INSERT INTO _rh_log (test, msg) VALUES ('setup', '시험 계정 3개·대표 id·상품 파일 확인, 두 일수 없음(시행 전)');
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
  v_p jsonb;
  v_p1 jsonb;
  v_p2 jsonb;
  v_fp0 text; v_fp1 text; v_fp2 text;
  v_t timestamptz;
  v_before timestamptz;
  v_expect timestamptz;
  v_days integer := public.market_purchase_refund_days();
  v_today date := (now() AT TIME ZONE 'Asia/Seoul')::date;
  v_u uuid := pg_temp.uid('U');
  v_a uuid := pg_temp.uid('A');
  v_b uuid := pg_temp.uid('B');
  v_owner uuid := pg_temp.uid('owner');
  v_o public.market_purchase_orders;
  v_o1 uuid; v_o2 uuid; v_o3 uuid; v_o4 uuid; v_o5 uuid;
  v_e1 uuid; v_e2 uuid; v_e3 uuid;
  v_q1 uuid; v_q2 uuid; v_q3 uuid; v_q4 uuid;
  v_key uuid;
  v_ids text;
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

const { changed: PIN_CHANGED, same: PIN_SAME } = pinnedFunctions()
const valuesList = (pairs) => pairs.map(([sig, md5]) => `(${sqlString(sig)}, ${sqlString(md5)})`).join(',\n        ')

// A0: 적용 직후 상태 — 열·트리거·함수 지문, 지문·환불 마감이 적용 전과 같음, 기존 주문에 다운로드 값 없음
const A0 = isolatedCase('rh_a0', 'A0', `
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
        AND ((table_name = 'market_purchase_orders' AND column_name IN ('refund_period_days', 'download_hold_days', 'download_after_days', 'download_first_at', 'download_expires_at'))
          OR (table_name = 'market_purchase_notice_acks' AND column_name IN ('download_hold_days', 'download_after_days')))) = 7, 'A0', '새 열 7개');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid WHERE NOT t.tgisinternal AND t.tgenabled = 'O'
        AND p.prosecdef AND t.tgname IN ('trg_market_purchase_orders_fill_periods', 'guard_market_purchase_orders_periods',
          'trg_market_download_events_first_download', 'trg_market_refund_requests_extend_download')) = 4, 'A0', '트리거 4개(함수는 SECURITY DEFINER)');
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM (VALUES
        ${valuesList(PIN_CHANGED)}) x(sig, md5) WHERE pg_temp.md5_of(x.sig) <> x.md5), 'A0', '새 함수·다시 정의한 함수 13개 지문');
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM (VALUES
        ${valuesList(PIN_SAME)}) x(sig, md5) WHERE pg_temp.md5_of(x.sig) <> x.md5), 'A0', '그대로여야 할 함수 10개 지문(결제·환불 승인 함수 포함)');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(pg_temp.policy()) IS NOT DISTINCT FROM pg_temp.ctx('fp_before'), 'A0',
      '자료 동의 지문이 적용 전과 같음: ' || coalesce(pg_temp.ctx('fp_before'), 'NULL(닫힘)'));
    v_log := v_log || pg_temp.ensure(NOT ((public.build_checkout_consent_v2('market', pg_temp.policy(), v_days) -> 'details') ? 'downloadHoldDays'), 'A0',
      '두 일수가 없으면 묶음에 일수 키가 없다(28번 전과 같은 모양)');
    v_log := v_log || pg_temp.ensure((SELECT coalesce(md5(string_agg(o.id::text || public.market_refund_deadline(o.created_at, o.refund_period_days)::text, ',' ORDER BY o.id)), '')
        FROM public.market_purchase_orders o WHERE o.status = 'completed') = pg_temp.ctx('deadlines_before'), 'A0', '완료 주문의 환불 마감이 적용 전과 같음(주문 값으로 셈)');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.market_purchase_orders WHERE refund_period_days IS NULL) = 0, 'A0', '환불 기간이 빈 주문 0건');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.market_purchase_orders WHERE download_hold_days IS NOT NULL OR download_after_days IS NOT NULL
        OR download_first_at IS NOT NULL OR download_expires_at IS NOT NULL) = 0, 'A0', '기존 주문의 다운로드 열은 모두 비어 있음(기한 없음)');
    v_log := v_log || pg_temp.ensure(public.market_purchase_refund_days() = v_days AND NOT (pg_temp.policy() ? 'downloadHoldDays'), 'A0', '설정 값은 바뀌지 않음');`)

// A1: 서비스 키 역할(service_role)로 하는 항목 — 계획 3-8·12-3. postgres 로만 돌린 결과는 통과로 치지 않는다.
const A1 = isolatedCase('rh_a1', 'A1', `
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '1 day', v_days, NULL, NULL);   -- 기간 없는 주문
    v_o2 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '1 day', 7, 30, 7);              -- 기간 있는 주문(시험용 값: 보관 30 ≠ 받은 뒤 7)
    v_o3 := pg_temp.fake_order(v_a, 'bundle', now() - interval '1 day', 7, 30, 7);                  -- 거부 뒤 연장·기한 다시 열기용
    v_e1 := pg_temp.fake_entitlement(v_o1);
    v_e2 := pg_temp.fake_entitlement(v_o2);
    v_q1 := pg_temp.fake_request(v_o3, now() - interval '3 hours');
    v_q2 := pg_temp.fake_request(v_o1, now() - interval '3 hours');
    v_before := (pg_temp.ord(v_o3)).download_expires_at;
    v_t := date_trunc('second', now());
    -- 지문은 내부 함수라 postgres 로 미리 읽는다
    v_fp0 := pg_temp.fp(pg_temp.policy());
    v_key := gen_random_uuid();
    SET LOCAL ROLE service_role;
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o1, v_e1, v_t)), 'OK', 'A1', 'service_role: 기간 없는 주문에 다운로드 기록 INSERT(조건에 맞는 주문이 없어도 오류 없음)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o2, v_e2, v_t)), 'OK', 'A1', 'service_role: 기간 있는 주문의 첫 다운로드 기록 INSERT');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.reject_sql(v_q1)), 'OK', 'A1', 'service_role: 환불 요청 거부 UPDATE(기한 있는 주문)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.reject_sql(v_q2)), 'OK', 'A1', 'service_role: 환불 요청 거부 UPDATE(기한 없는 주문)');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format('SELECT public.record_purchase_notice_ack(%L::uuid, %L::uuid, %L, NULL)', v_b, v_key, repeat('0', 64))),
      'OK {"ok": false, "code": "NOTICE_CHANGED"', 'A1', 'service_role: 동의 기록 함수 호출(틀린 지문은 거절)');
    IF v_fp0 IS NOT NULL THEN
      v_log := v_log || pg_temp.expect(pg_temp.try_json(format('SELECT public.record_purchase_notice_ack(%L::uuid, %L::uuid, %L, NULL) - %L', v_b, v_key, v_fp0, 'consentFormat')),
        'OK {"ok": true, "replay": false}', 'A1', 'service_role: 동의 기록 함수 호출(지금 지문으로 기록)');
    END IF;
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format('INSERT INTO public.market_purchase_orders (workspace_subject, user_id, item_id, purchase_type, idempotency_key) '
      || 'VALUES (%L, %L::uuid, %L::uuid, %L, %L)', pg_temp.ctx('subject'), v_b, pg_temp.ctx('item'), 'subproduct', 'rh28-direct')), 'OK', 'A1',
      'service_role: 주문 INSERT(주문 값 채우기 트리거가 권한 오류 없이 돈다)');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format('SELECT public.admin_extend_market_download(%L::uuid, %L::uuid, %L::timestamptz, %L::date, %L, NULL) - %L - %L - %L',
      v_owner, v_o2, pg_temp.deadline(v_t, 7), v_today + 20, 'rh28 기한 다시 열기', 'expires_before', 'expires_after', 'order_id')),
      'OK {"ok": true, "started": true}', 'A1', 'service_role: 기한 다시 열기 함수 호출');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('SELECT public.market_refund_deadline(now(), 7)'), 'ERR permission denied', 'A1',
      'service_role 은 날짜 계산 함수를 직접 실행할 수 없다(그대로 — 그래서 트리거 함수가 SECURITY DEFINER)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('SELECT public.guard_market_purchase_orders_periods()'), 'ERR', 'A1', 'service_role 은 트리거 함수를 직접 부를 수 없다');
    RESET ROLE;
    v_o := pg_temp.ord(v_o1);
    v_log := v_log || pg_temp.ensure(v_o.download_first_at IS NULL AND v_o.download_expires_at IS NULL AND v_o.download_hold_days IS NULL, 'A1',
      '기간 없는 주문은 받아도·거부돼도 아무것도 바뀌지 않음');
    v_o := pg_temp.ord(v_o2);
    v_log := v_log || pg_temp.ensure(v_o.download_first_at = v_t AND v_o.download_expires_at = pg_temp.day_end(v_today + 20), 'A1',
      '기간 있는 주문: 처음 받은 시각이 찍혔고 기한이 고른 날 24:00 으로 늦춰짐');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o3)).download_expires_at > v_before, 'A1', '거부 뒤 연장: 기한이 늦춰짐');
    v_o := (SELECT o FROM public.market_purchase_orders o WHERE o.idempotency_key = 'rh28-direct');
    v_log := v_log || pg_temp.ensure(v_o.refund_period_days = v_days AND v_o.download_expires_at IS NULL, 'A1',
      '동의 기록 없는 주문: 환불 기간 = 그때 설정, 다운로드 열 NULL(시행 전)');
    IF v_fp0 IS NOT NULL THEN
      v_log := v_log || pg_temp.ensure((SELECT a.refund_days = v_days AND a.download_hold_days IS NULL AND a.download_after_days IS NULL
        FROM public.market_purchase_notice_acks a WHERE a.user_id = v_b AND a.idempotency_key = v_key), 'A1', '시행 전 동의 기록: 환불 기간 = 설정, 두 일수 NULL');
    END IF;
    SET LOCAL ROLE authenticated;
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format('SELECT public.admin_extend_market_download(%L::uuid, %L::uuid, now(), %L::date, %L, NULL)',
      v_owner, v_o2, v_today + 21, 'rh28 기한 다시 열기')), 'ERR permission denied', 'A1', 'authenticated 는 기한 다시 열기를 부를 수 없다');
    RESET ROLE;
    SET LOCAL ROLE anon;
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('SELECT public.market_purchase_download_hold_days()'), 'ERR permission denied', 'A1', 'anon 은 설정 읽기 함수를 부를 수 없다');
    RESET ROLE;`)

// AD: down → 남는 것 → 다시 적용(VERIFY 통과). 이력 표는 쓰지 않는다.
const AD = isolatedCase('rh_ad', 'AD', `
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_down')), 'OK', 'AD', 'down(시행 전 상태)');
    v_log := v_log || pg_temp.ensure(pg_temp.md5_of('public.build_checkout_consent_v2(text,jsonb,integer)') = '3fd97051955741db213297804131c1e3'
      AND pg_temp.md5_of('public.record_purchase_notice_ack(uuid,uuid,text,text)') = '9d2cb23a7aa16e45970525248bcc4435'
      AND pg_temp.md5_of('public.admin_extend_market_download(uuid,uuid,timestamp with time zone,date,text,uuid)') = 'missing', 'AD', '함수가 28번 전 값으로 돌아가고 새 함수는 지워짐');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.market_purchase_orders WHERE refund_period_days IS NULL) = 0, 'AD', '열과 찍힌 값은 남음');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(pg_temp.policy()) IS NOT DISTINCT FROM pg_temp.ctx('fp_before'), 'AD', '옛 함수로도 지문이 같음');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_down')), 'ERR DOWN PRECHECK', 'AD', '두 번째 down 은 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_migration')), 'OK', 'AD', 'down 뒤 다시 적용(VERIFY 통과)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_migration')), 'OK', 'AD', '적용된 채 다시 적용해도 멈추지 않음');`)

// B1: 지문 — 두 일수가 원문에 들어가고, 틀린 값·하나만 있음·요약 줄 없음은 닫힌다
const B1 = isolatedCase('rh_b1', 'B1', `
    v_p := pg_temp.policy();
    v_fp0 := pg_temp.fp(v_p);
    v_log := v_log || pg_temp.ensure(v_fp0 IS NOT NULL, 'B1', '지금 값의 2판 묶음이 만들어짐');
    v_p1 := pg_temp.policy_on('30', '7');
    v_p2 := pg_temp.policy_on('60', '14');
    v_fp1 := pg_temp.fp(v_p1);
    v_fp2 := pg_temp.fp(v_p2);
    v_log := v_log || pg_temp.ensure(v_fp1 IS NOT NULL AND v_fp1 <> v_fp0 AND v_fp2 IS NOT NULL AND v_fp2 <> v_fp1, 'B1', '두 일수를 켜면·바꾸면 지문이 바뀜');
    v_j := public.build_checkout_consent_v2('market', v_p1, v_days);
    v_log := v_log || pg_temp.ensure(v_j -> 'details' -> 'downloadHoldDays' = '30' AND v_j -> 'details' -> 'downloadAfterDays' = '7'
      AND v_j -> 'details' -> 'consentSummary' ->> 0 = '보관 30 받은 뒤 7' AND strpos(v_j ->> 'text', '{') = 0, 'B1', '다운로드 기간 줄이 요약 맨 앞이고 숫자로 채워짐, 묶음에 두 일수');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(pg_temp.policy_on('30.0', '7.0')) = v_fp1, 'B1', '30.0·7.0 은 30·7 과 같은 글자로 채워짐');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(pg_temp.policy_on('"30"', '7')) IS NULL AND pg_temp.fp(pg_temp.policy_on('30', '7.5')) IS NULL
      AND pg_temp.fp(pg_temp.policy_on('0', '7')) IS NULL AND pg_temp.fp(pg_temp.policy_on('30', '3651')) IS NULL
      AND pg_temp.fp(pg_temp.policy_on('30', 'null')) IS NULL, 'B1', '글자 "30"·7.5·0·3651·null 은 닫힘');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(v_p1 - 'downloadAfterDays') IS NULL AND pg_temp.fp(v_p1 - 'downloadHoldDays') IS NULL, 'B1', '두 일수 중 하나만 있으면 닫힘');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(jsonb_set(v_p1, '{consentSummary}', v_p -> 'consentSummary')) IS NULL, 'B1', '두 일수가 있는데 다운로드 기간 요약 줄이 없으면 닫힘');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(jsonb_set(v_p1, '{consentSummary,downloadPeriod}', '"보관 {자료보관기간}"')) IS NULL
      AND pg_temp.fp(jsonb_set(v_p1, '{consentSummary,downloadPeriod}', '"받은 뒤 {자료다운로드기간}"')) IS NULL, 'B1', '요약 줄에 자리표시가 하나 빠지면 닫힘');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(jsonb_set(v_p, '{consentSummary,downloadPeriod}', '"보관"')) IS NULL
      AND pg_temp.fp(jsonb_set(v_p, '{confirmNotice}', to_jsonb((v_p ->> 'confirmNotice') || ' {자료보관기간}'))) IS NULL, 'B1',
      '두 일수가 없는데 다운로드 기간 줄이나 새 자리표시가 있으면 닫힘');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(jsonb_set(v_p1, '{consentSummary,downloadPeriod}',
      to_jsonb('{자료보관기간}{자료다운로드기간}' || repeat('가', 120 - char_length('{자료보관기간}{자료다운로드기간}'))))) IS NOT NULL, 'B1', '요약 합계 한도 340(한 줄 120자까지 더해도 만들어짐)');
    -- 동의 기록 함수: 정책이 바뀌면 옛 지문은 NOTICE_CHANGED, 하나만 있거나 틀리면 NOTICE_POLICY_UNAVAILABLE
    PERFORM pg_temp.set_policy(v_p2);
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_u, gen_random_uuid(), v_fp1, NULL), 'NOTICE_CHANGED', 'B1', '30·7 지문을 60·14 설정에 보내면');
    PERFORM pg_temp.set_policy(v_p1 - 'downloadAfterDays');
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_u, gen_random_uuid(), v_fp1, NULL), 'NOTICE_POLICY_UNAVAILABLE', 'B1', '두 일수 중 하나만 있으면');
    PERFORM pg_temp.set_policy(pg_temp.policy_on('30', '"7"'));
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_u, gen_random_uuid(), v_fp1, NULL), 'NOTICE_POLICY_UNAVAILABLE', 'B1', '틀린 값이면');
    -- 1판 갈래: 두 일수가 있으면 체크 문구에 두 자리표시가 있어야 한다
    PERFORM pg_temp.set_policy(v_p1 || '{"consentFormat": 1}');
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_u, gen_random_uuid(), v_fp1, NULL), 'NOTICE_POLICY_UNAVAILABLE', 'B1', '1판: 체크 문구에 두 자리표시가 없으면');
    PERFORM pg_temp.set_policy(v_p1 || jsonb_build_object('consentFormat', 1, 'checkboxLabel', '보관 {자료보관기간} 받은 뒤 {자료다운로드기간} 환불 {자료환불기간}'));
    v_j := public.record_purchase_notice_ack(v_u, gen_random_uuid(), repeat('0', 64), NULL);
    v_log := v_log || pg_temp.ensure(v_j ->> 'code' = 'NOTICE_CHANGED' AND v_j -> 'details' ->> 'checkboxLabel' = '보관 30 받은 뒤 7 환불 ' || v_days
      AND v_j -> 'details' -> 'downloadHoldDays' = '30', 'B1', '1판: 체크 문구의 세 자리표시가 채워지고 묶음에 두 일수');`)

// B2: 주문 생성 — 동의 기록의 값이 그대로 고정된다. 옛 키 다시 쓰기 막기.
const B2 = isolatedCase('rh_b2', 'B2', `
    v_t := now() - interval '2 days';
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', v_t, v_days, NULL, NULL);
    v_o := pg_temp.ord(v_o1);
    v_log := v_log || pg_temp.ensure(v_o.refund_period_days = v_days AND num_nonnulls(v_o.download_hold_days, v_o.download_after_days, v_o.download_first_at, v_o.download_expires_at) = 0,
      'B2', '시행 전 동의(두 일수 NULL) → 다운로드 열 NULL, 환불 기간 = 동의한 값');
    v_o2 := pg_temp.fake_order(v_u, 'bundle', v_t, 7, 30, 7);
    v_o := pg_temp.ord(v_o2);
    v_log := v_log || pg_temp.ensure(v_o.refund_period_days = 7 AND v_o.download_hold_days = 30 AND v_o.download_after_days = 7 AND v_o.download_first_at IS NULL
      AND v_o.download_expires_at = pg_temp.deadline(v_t, 30)
      AND v_o.download_expires_at = (((v_t AT TIME ZONE 'Asia/Seoul')::date + 31)::timestamp AT TIME ZONE 'Asia/Seoul'), 'B2',
      '두 일수가 든 동의(시험용 값 환불 7·보관 30·받은 뒤 7) → 세 숫자가 열마다 고정, 기한 = 구매일 + 31일 00:00 KST(보관 일수로 셈)');
    -- 시행 값(세 숫자가 모두 7): 받기 전 기한과 환불 마감이 같은 시각이다
    v_o2 := pg_temp.fake_order(v_b, 'subproduct', v_t, 7, 7, 7);
    v_o := pg_temp.ord(v_o2);
    v_log := v_log || pg_temp.ensure(v_o.refund_period_days = 7 AND v_o.download_hold_days = 7 AND v_o.download_after_days = 7 AND v_o.download_first_at IS NULL
      AND v_o.download_expires_at = (((v_t AT TIME ZONE 'Asia/Seoul')::date + 8)::timestamp AT TIME ZONE 'Asia/Seoul')
      AND v_o.download_expires_at = public.market_refund_deadline(v_o.created_at, v_o.refund_period_days), 'B2',
      '시행 값(7·7·7)으로 동의 → 기한 = 구매일 + 8일 00:00 KST(7일째 24시) = 환불 마감과 같은 시각');
    -- 동의한 뒤 결제 전에 설정이 바뀌어도 주문에는 동의한 값
    PERFORM pg_temp.set_policy(pg_temp.policy_on('60', '14') || '{"refundDays": 14}');
    v_o3 := pg_temp.fake_order(v_a, 'subproduct', v_t, 7, 30, 7);
    v_o := pg_temp.ord(v_o3);
    v_log := v_log || pg_temp.ensure(v_o.refund_period_days = 7 AND v_o.download_hold_days = 30 AND v_o.download_after_days = 7, 'B2', '보관 30·받은 뒤 7 로 동의하고 설정이 60·14 로 바뀜 → 주문은 30·7(시험용 값)');
    -- 동의 기록이 NULL 이면 지금 설정(60·14)으로 메우지 않는다
    v_o4 := pg_temp.fake_order(v_a, 'subproduct', v_t, v_days, NULL, NULL);
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o4)).download_expires_at IS NULL AND (pg_temp.ord(v_o4)).refund_period_days = v_days, 'B2',
      '기록의 두 일수가 NULL 이면 설정이 켜져 있어도 NULL(메우지 않음)');
    -- 동의 기록 없는 주문 → 그때 설정
    v_o5 := pg_temp.fake_order(v_b, 'subproduct', v_t, NULL, NULL, NULL, false);
    v_o := pg_temp.ord(v_o5);
    v_log := v_log || pg_temp.ensure(v_o.refund_period_days = 14 AND v_o.download_hold_days = 60 AND v_o.download_after_days = 14
      AND v_o.download_expires_at = pg_temp.deadline(v_t, 60), 'B2', '동의 기록 없는 주문 → 그때 설정(60·14·14)');
    PERFORM pg_temp.set_policy(pg_temp.policy() - 'downloadAfterDays');
    v_o5 := pg_temp.fake_order(v_b, 'subproduct', v_t, NULL, NULL, NULL, false);
    v_o := pg_temp.ord(v_o5);
    v_log := v_log || pg_temp.ensure(v_o.refund_period_days = 14 AND num_nonnulls(v_o.download_hold_days, v_o.download_after_days, v_o.download_expires_at) = 0, 'B2',
      '동의 기록 없는 주문인데 설정에 두 일수 중 하나만 있음 → 다운로드 세 열 NULL, INSERT 성공');`)

// B3: 옛 동의 키를 다시 쓰는 길 — 같은 키·같은 지문이라도 결제 묶음이 없고 세 숫자가 달라졌으면 통과시키지 않는다
const B3 = isolatedCase('rh_b3', 'B3', `
    v_p := pg_temp.policy();
    v_fp0 := pg_temp.fp(v_p);
    v_key := gen_random_uuid();
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_u, v_key, v_fp0, NULL), 'OK', 'B3', '시행 전 동의 기록');
    v_j := public.record_purchase_notice_ack(v_u, v_key, v_fp0, NULL);
    v_log := v_log || pg_temp.ensure(v_j = jsonb_build_object('ok', true, 'replay', true, 'consentFormat', (v_p -> 'consentFormat')::integer), 'B3',
      '같은 키·같은 지문, 설정 그대로 → 지금처럼 다시 통과(결제 묶음 없음)');
    PERFORM pg_temp.set_policy(pg_temp.policy_on('30', '7'));
    v_j := public.record_purchase_notice_ack(v_u, v_key, v_fp0, NULL);
    v_log := v_log || pg_temp.ensure(v_j ->> 'code' = 'NOTICE_KEY_CONFLICT' AND v_j -> 'details' -> 'downloadHoldDays' = '30' AND v_j ? 'cartTexts', 'B3',
      '시행 전 키를 시행 뒤 다시 씀(결제 묶음 없음) → NOTICE_KEY_CONFLICT + 지금 글');
    PERFORM pg_temp.set_policy(v_p || jsonb_build_object('refundDays', v_days + 1));
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_u, v_key, v_fp0, NULL), 'NOTICE_KEY_CONFLICT', 'B3', '환불 기간만 바뀌어도 통과시키지 않음');
    PERFORM pg_temp.set_policy(v_p - 'refundDays');
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_u, v_key, v_fp0, NULL), 'NOTICE_POLICY_UNAVAILABLE', 'B3',
      '결제 묶음이 없는데 설정이 읽히지 않으면 닫음(새 구매와 같게)');
    -- 이미 끝난 결제의 재시도(결제 묶음이 있음)는 설정을 읽지 않고 통과
    INSERT INTO public.market_checkout_batches (user_id, mode, idempotency_key, request_payload, total_credits, result_payload)
    VALUES (v_u, 'cart', v_key, '{}'::jsonb, 10, '{}'::jsonb);
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_u, v_key, v_fp0, NULL), 'OK', 'B3', '결제 묶음이 있으면 설정이 깨져 있어도 다시 통과');
    PERFORM pg_temp.set_policy(v_p);
    PERFORM pg_temp.set_policy(pg_temp.policy_on('30', '7'));
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_u, v_key, v_fp0, NULL), 'OK', 'B3', '결제 묶음이 있으면 설정이 바뀌어도 다시 통과');
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_u, v_key, repeat('0', 64), NULL), 'NOTICE_KEY_CONFLICT', 'B3', '같은 키를 다른 지문으로 쓰면 거절(그대로)');
    -- 시행 뒤 동의 기록에는 세 숫자가 남는다
    v_key := gen_random_uuid();
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_a, v_key, pg_temp.fp(pg_temp.policy()), NULL), 'OK', 'B3', '시행 뒤 동의 기록');
    v_log := v_log || pg_temp.ensure((SELECT a.refund_days = v_days AND a.download_hold_days = 30 AND a.download_after_days = 7
        AND a.consent_details -> 'consent' -> 'downloadHoldDays' = '30'
      FROM public.market_purchase_notice_acks a WHERE a.user_id = v_a AND a.idempotency_key = v_key), 'B3', '동의 기록에 환불 기간·두 일수가 남음');`)

// B4: 처음 받기 — 주문에 시각과 '받은 날 + 받은 뒤 일수' 기한을 찍는다(앞의 줄들은 시험용 값 보관 30·받은 뒤 7 — 받은 뒤 일수로 세는지 가려낸다. 끝의 줄들은 시행 값)
const B4 = isolatedCase('rh_b4', 'B4', `
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '3 days', 7, 30, 7);
    v_o2 := pg_temp.fake_order(v_u, 'bundle', now() - interval '29 days', 7, 30, 7);
    v_o3 := pg_temp.fake_order(v_a, 'subproduct', now() - interval '3 days', v_days, NULL, NULL);
    v_e1 := pg_temp.fake_entitlement(v_o1);
    v_e2 := pg_temp.fake_entitlement(v_o2);
    v_e3 := pg_temp.fake_entitlement(v_o3);
    v_t := date_trunc('second', now() - interval '2 hours');
    v_before := (pg_temp.ord(v_o1)).download_expires_at;
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o1, v_e1, v_t)), 'OK', 'B4', '받지 않은 주문에 다운로드 기록 1줄');
    v_o := pg_temp.ord(v_o1);
    v_log := v_log || pg_temp.ensure(v_o.download_first_at = v_t AND v_o.download_expires_at = pg_temp.deadline(v_t, 7)
      AND v_o.download_expires_at = (((v_t AT TIME ZONE 'Asia/Seoul')::date + 8)::timestamp AT TIME ZONE 'Asia/Seoul') AND v_o.download_expires_at < v_before, 'B4',
      '처음 받은 시각 = 기록 시각, 기한 = 받은 날 + 8일 00:00 KST(보관 일수가 받은 뒤 일수보다 긴 설정에서는 앞당겨짐 — 가드가 통과시킨다)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o1, v_e1, v_t + interval '1 hour')), 'OK', 'B4', '같은 주문에 기록을 한 번 더(순서대로 두 번)');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_first_at = v_t AND (pg_temp.ord(v_o1)).download_expires_at = pg_temp.deadline(v_t, 7), 'B4', '둘째 기록은 아무것도 바꾸지 않음');
    v_before := (pg_temp.ord(v_o2)).download_expires_at;
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o2, v_e2, v_t)), 'OK', 'B4', '패키지 주문(시험용 보관 30일의 29일째)의 자료 하나를 받음');
    v_o := pg_temp.ord(v_o2);
    v_log := v_log || pg_temp.ensure(v_o.download_first_at = v_t AND v_o.download_expires_at = pg_temp.deadline(v_t, 7) AND v_o.download_expires_at > v_before, 'B4',
      '주문 전체의 기한이 바뀜 — 막바지에 받으면 늦춰짐(7일을 다 줌)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o3, v_e3, v_t)), 'OK', 'B4', '기간 없는 주문의 기록');
    v_o := pg_temp.ord(v_o3);
    v_log := v_log || pg_temp.ensure(v_o.download_first_at IS NULL AND v_o.download_expires_at IS NULL, 'B4', '기간 없는 주문은 받아도 찍지 않음(오류 없음)');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.market_download_events d WHERE d.order_id IN (v_o1, v_o2, v_o3)) = 4, 'B4', '다운로드 기록은 지금처럼 남음');
    -- 시행 값(7·7·7): 산 날 받으면 기한이 그대로이고(앞당겨지지 않는다), 구매 뒤 7일째(받기 전 마지막 날)에 처음 받으면 구매 뒤 14일째 24시까지다
    v_o1 := pg_temp.fake_order(v_b, 'subproduct', now(), 7, 7, 7);
    v_e1 := pg_temp.fake_entitlement(v_o1);
    v_before := (pg_temp.ord(v_o1)).download_expires_at;
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o1, v_e1, now())), 'OK', 'B4', '시행 값 주문을 산 날 처음 받음');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_first_at = now() AND (pg_temp.ord(v_o1)).download_expires_at = v_before
      AND v_before = pg_temp.day_end(v_today + 7), 'B4', '산 날 받으면 기한은 구매일 + 7일째 24:00 그대로(받기 전 기한과 같은 날)');
    v_o2 := pg_temp.fake_order(v_b, 'bundle', now() - interval '7 days', 7, 7, 7);
    v_e2 := pg_temp.fake_entitlement(v_o2);
    v_before := (pg_temp.ord(v_o2)).download_expires_at;
    v_t := date_trunc('second', now());
    v_log := v_log || pg_temp.ensure(v_before = pg_temp.day_end(v_today) AND v_before > now()
      AND v_before = public.market_refund_deadline((pg_temp.ord(v_o2)).created_at, (pg_temp.ord(v_o2)).refund_period_days), 'B4',
      '시행 값 주문의 7일째: 받기 전 기한 = 오늘 24:00 KST = 환불 마감(같은 시각), 아직 받을 수 있다');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o2, v_e2, v_t)), 'OK', 'B4', '시행 값 주문을 7일째에 처음 받음');
    v_o := pg_temp.ord(v_o2);
    v_log := v_log || pg_temp.ensure(v_o.download_first_at = v_t AND v_o.download_expires_at = pg_temp.day_end(v_today + 7)
      AND v_o.download_expires_at = pg_temp.deadline(v_o.created_at, 14) AND v_o.download_expires_at > v_before, 'B4',
      '기한 = 받은 날 다음 날부터 7일째 24:00 = 구매 뒤 14일째 24:00(늦춰짐 — 7일을 다 줌)');
    -- 유료 파일 기록이 아닌 것(옛 방식)은 트리거 조건에 들지 않는다
    v_log := v_log || pg_temp.ensure((SELECT pg_get_triggerdef(t.oid) LIKE '%subproduct_file%' FROM pg_trigger t WHERE t.tgname = 'trg_market_download_events_first_download'), 'B4',
      '트리거 조건: subproduct_file 기록이고 order_id 가 있을 때만');`)

// B5: 가드 — 찍힌 값은 줄이지 못한다. 새 열을 건드리지 않는 UPDATE 는 통과
const B5 = isolatedCase('rh_b5', 'B5', `
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '3 days', 7, 30, 7);
    v_o2 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '3 days', v_days, NULL, NULL);
    v_ids := format('WHERE id = %L::uuid', v_o1);
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET download_hold_days = 60 ' || v_ids), 'ERR MARKET_ORDER_PERIOD_LOCKED', 'B5', '보관 일수 바꾸기 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET download_after_days = 3 ' || v_ids), 'ERR MARKET_ORDER_PERIOD_LOCKED', 'B5', '받은 뒤 일수 바꾸기 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET refund_period_days = 30 ' || v_ids), 'ERR MARKET_ORDER_PERIOD_LOCKED', 'B5', '환불 기간 바꾸기 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET refund_period_days = NULL ' || v_ids), 'ERR MARKET_ORDER_PERIOD_LOCKED', 'B5', '환불 기간 비우기 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET download_expires_at = download_expires_at - interval ''1 day'' ' || v_ids),
      'ERR MARKET_ORDER_PERIOD_LOCKED', 'B5', '처음 받기가 아닌데 기한 앞당기기 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET download_expires_at = NULL ' || v_ids), 'ERR', 'B5', '기한만 NULL 로 바꾸기 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET download_first_at = now(), download_expires_at = now() ' || v_ids),
      'ERR MARKET_ORDER_PERIOD_LOCKED', 'B5', '처음 받는 UPDATE 라도 받은 날 기준 기한보다 이르면 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET download_expires_at = download_expires_at + interval ''5 days'' ' || v_ids), 'OK', 'B5', '기한 늦추기 허용');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET download_first_at = now() ' || v_ids), 'OK', 'B5', '처음 받은 시각 NULL → 값 한 번 허용');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET download_first_at = now() - interval ''1 hour'' ' || v_ids),
      'ERR MARKET_ORDER_PERIOD_LOCKED', 'B5', '처음 받은 시각 다시 바꾸기 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET download_first_at = NULL ' || v_ids), 'ERR MARKET_ORDER_PERIOD_LOCKED', 'B5', '처음 받은 시각 비우기 거절');
    -- 옛 코드가 하는 주문 UPDATE(환불 누계·상태)는 새 열을 건드리지 않아 통과
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET refund_committed_credits = 10, refunded_credits = 10 ' || v_ids), 'OK', 'B5', '환불 누계 UPDATE 통과');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET status = ''refunded'' ' || v_ids), 'OK', 'B5', '상태 변경 UPDATE 통과');
    -- 세 열을 함께 NULL 로 푸는 것(끄기 뒤 대표 승인 UPDATE)은 허용, 처음 받은 시각은 기록으로 남는다
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET download_hold_days = NULL, download_after_days = NULL, download_expires_at = NULL ' || v_ids),
      'OK', 'B5', '세 열을 함께 NULL 로 풀기 허용');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_first_at IS NOT NULL AND (pg_temp.ord(v_o1)).download_expires_at IS NULL, 'B5', '푼 주문에도 처음 받은 시각은 남음');
    -- 기간 없는 주문에 값 넣기 거절
    v_ids := format('WHERE id = %L::uuid', v_o2);
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET download_hold_days = 30, download_after_days = 7, download_expires_at = now() + interval ''30 days'' ' || v_ids),
      'ERR MARKET_ORDER_PERIOD_LOCKED', 'B5', '기간 없는 주문에 값 넣기 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET download_expires_at = now() + interval ''30 days'' ' || v_ids), 'ERR', 'B5', '기간 없는 주문에 기한만 넣기 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql('UPDATE public.market_purchase_orders SET status = ''refunded'', refund_committed_credits = 10 ' || v_ids), 'OK', 'B5', '기간 없는 주문의 상태·누계 UPDATE 통과');`)

// C1: 환불 기간 — 그 주문에 고정된 값으로 센다(설정 값과 다를 때)
const C1 = isolatedCase('rh_c1', 'C1', `
    v_o1 := pg_temp.fake_order(v_u, 'bundle', now() - interval '10 days', 30, NULL, NULL);       -- 고정 30
    v_o2 := pg_temp.fake_order(v_u, 'bundle', now() - interval '10 days', 7, 7, 7);               -- 시행 값(7·7·7): 환불 고정 7(8일째를 넘김 — 받기 전 기한도 함께 지남)
    v_o3 := pg_temp.fake_order(v_a, 'subproduct', now() - interval '10 days', 30, NULL, NULL);    -- 고정 30
    v_o4 := pg_temp.fake_order(v_a, 'subproduct', now() - interval '10 days', 7, 7, 7);           -- 시행 값: 환불 고정 7
    v_o5 := pg_temp.fake_order(v_b, 'subproduct', now() - interval '1 day', 7, 7, 7);             -- 시행 값: 환불 고정 7(기간 안)
    PERFORM pg_temp.set_policy(pg_temp.policy() || '{"refundDays": 7}');
    v_log := v_log || pg_temp.ensure(public.market_partial_refund_calc(v_o1, now()) ->> 'code' <> 'REFUND_PERIOD_EXPIRED', 'C1',
      '부분 환불 판정: 주문 고정 30 + 설정 7 → 기간 안(' || (public.market_partial_refund_calc(v_o1, now()) ->> 'code') || ')');
    v_log := v_log || pg_temp.code(public.admin_exception_market_refund(v_owner, v_o3, 'withdrawal', 'email', NULL, -1, 0, 'rh28 환불 기간 확인', NULL, NULL, now() - interval '1 minute', NULL),
      'AMOUNT_CHANGED', 'C1', '예외 환불(단순 변심): 주문 고정 30 + 설정 7 → 기간 검사를 지남(금액 대조에서 멈춤)');
    PERFORM pg_temp.set_policy(pg_temp.policy() || '{"refundDays": 30}');
    v_j := public.market_partial_refund_calc(v_o2, now());
    v_log := v_log || pg_temp.ensure(v_j ->> 'code' = 'REFUND_PERIOD_EXPIRED' AND (v_j ->> 'deadline')::timestamptz = pg_temp.deadline((pg_temp.ord(v_o2)).created_at, 7), 'C1',
      '부분 환불 판정: 주문 고정 7 + 설정 30 → 8일째부터 REFUND_PERIOD_EXPIRED');
    v_log := v_log || pg_temp.code(public.admin_exception_market_refund(v_owner, v_o4, 'withdrawal', 'email', NULL, -1, 0, 'rh28 환불 기간 확인', NULL, NULL, now() - interval '1 minute', NULL),
      'REFUND_PERIOD_EXPIRED', 'C1', '예외 환불(단순 변심): 주문 고정 7 + 설정 30 → REFUND_PERIOD_EXPIRED');
    v_log := v_log || pg_temp.code(public.admin_exception_market_refund(v_owner, v_o4, 'withdrawal', 'email', NULL, -1, 0, 'rh28 환불 기간 확인', NULL, NULL,
      (pg_temp.ord(v_o4)).created_at + interval '1 hour', NULL), 'AMOUNT_CHANGED', 'C1', '예외 환불: 접수 시각이 7일 안이면 늦게 처리해도 통과');
    -- 정지 안내의 자료 환불 마감: 주문마다 그 주문의 값
    v_j := public.member_refund_deadlines(v_b);
    v_log := v_log || pg_temp.ensure((v_j ->> 'materialRefundUntil')::timestamptz <= pg_temp.deadline((pg_temp.ord(v_o5)).created_at, 7), 'C1',
      '정지 안내 마감: 주문 고정 7 + 설정 30 → 7일 기준(' || coalesce(v_j ->> 'materialRefundUntil', 'NULL') || ')');`)

// C2: 거부 뒤 연장 — ⓐ 심사로 막혀 있던 시간만큼 늦춘 기한과 ⓑ 끝난 날부터 다시 센 기한(받지 않은 주문은 보관 일수, 받은 주문은 받은 뒤 일수) 가운데 늦은 쪽.
//   TS 길(service_role 직접 UPDATE)은 A1, 여기는 DB 함수 길(함수 소유자의 UPDATE)과 조건들. 앞의 줄들은 시험용 값(보관 30·받은 뒤 7), 끝의 줄들은 시행 값(7·7·7)
const C2 = isolatedCase('rh_c2', 'C2', `
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '2 days', 7, 30, 7);     -- 받지 않은 주문(시험용 값: 보관 30 ≠ 받은 뒤 7)
    v_o2 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '40 days', 7, 30, 7);    -- 보관 기한이 이미 지남
    v_o3 := pg_temp.fake_order(v_a, 'subproduct', now() - interval '2 days', 7, 30, 7);     -- 승인으로 끝남
    v_o4 := pg_temp.fake_order(v_a, 'bundle', now() - interval '5 days', 7, 30, 7);         -- 처음 받은 뒤 연장
    v_o5 := pg_temp.fake_order(v_b, 'subproduct', now() - interval '2 days', v_days, NULL, NULL);  -- 기한 없는 주문
    v_q1 := pg_temp.fake_request(v_o1, now() - interval '30 hours');
    v_before := (pg_temp.ord(v_o1)).download_expires_at;
    v_expect := GREATEST((((v_before + (now() - (now() - interval '30 hours'))) AT TIME ZONE 'Asia/Seoul')::date + 1)::timestamp AT TIME ZONE 'Asia/Seoul',
      pg_temp.deadline(now(), 30));
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.reject_sql(v_q1)), 'OK', 'C2', '환불 요청 거부(함수 소유자의 UPDATE — DB 함수가 스스로 거부하는 길과 같은 권한)');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_expires_at = v_expect AND v_expect > v_before AND v_expect <= v_before + interval '3 days'
      AND v_expect = pg_temp.deadline(now(), 30) AND v_expect <> pg_temp.deadline(now(), 7), 'C2',
      '받지 않은 주문: ⓐ (지금 기한 + 막혀 있던 30시간)이 든 한국 날짜의 24:00 과 ⓑ 끝난 날부터 보관 일수로 다시 센 날 가운데 늦은 쪽(받은 뒤 일수로 세지 않는다)');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_first_at IS NULL, 'C2', '연장은 처음 받은 시각을 건드리지 않음');
    -- 연장 뒤 처음 받으면 받은 날 기준으로 다시 찍힌다
    v_e1 := pg_temp.fake_entitlement(v_o1);
    v_t := date_trunc('second', now());
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o1, v_e1, v_t)), 'OK', 'C2', '연장한 주문을 처음 받음');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_expires_at = pg_temp.deadline(v_t, 7), 'C2', '받은 날 + 받은 뒤 일수로 다시 찍힘');
    -- 기한이 지난 뒤의 신청은 늦추지 않는다
    v_q2 := pg_temp.fake_request(v_o2, now() - interval '1 hour');
    v_before := (pg_temp.ord(v_o2)).download_expires_at;
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.reject_sql(v_q2)), 'OK', 'C2', '기한이 지난 뒤 신청한 요청의 거부');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o2)).download_expires_at = v_before AND v_before < now(), 'C2', '신청할 때 이미 기한이 지났으면 연장 없음');
    -- 승인은 연장하지 않는다
    v_q3 := pg_temp.fake_request(v_o3, now() - interval '30 hours');
    v_before := (pg_temp.ord(v_o3)).download_expires_at;
    UPDATE public.market_refund_requests SET status = 'approved', processed_at = now() WHERE id = v_q3;
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o3)).download_expires_at = v_before, 'C2', '승인 → 연장 없음');
    -- 처음 받은 뒤의 연장: '받은 날 + 받은 뒤 일수'에서 늦춰진다(옛 기한 구매일 + 보관 일수로 덮어쓰지 않는다)
    v_e2 := pg_temp.fake_entitlement(v_o4);
    v_q4 := pg_temp.fake_request(v_o4, now() - interval '30 hours');
    v_t := date_trunc('second', now() - interval '1 hour');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o4, v_e2, v_t)), 'OK', 'C2', '심사 중인 패키지 주문의 다른 자료를 처음 받음');
    v_before := (pg_temp.ord(v_o4)).download_expires_at;
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.reject_sql(v_q4, 'canceled')), 'OK', 'C2', '요청이 취소로 끝남');
    v_o := pg_temp.ord(v_o4);
    v_log := v_log || pg_temp.ensure(v_before = pg_temp.deadline(v_t, 7) AND v_o.download_expires_at > v_before
      AND v_o.download_expires_at = (((v_before + interval '30 hours') AT TIME ZONE 'Asia/Seoul')::date + 1)::timestamp AT TIME ZONE 'Asia/Seoul'
      AND v_o.download_expires_at < pg_temp.deadline(v_o.created_at, 30) AND v_o.download_expires_at > pg_temp.deadline(now(), 7), 'C2',
      '받은 뒤 기한에서 늦춰짐(보관 기한으로 되돌아가지 않음) — 신청 뒤에 처음 받아 ⓐ 가 ⓑ 보다 늦은 경우');
    -- 기한 없는 주문·이미 끝난 요청은 조용히 끝난다
    v_q1 := pg_temp.fake_request(v_o5, now() - interval '30 hours');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.reject_sql(v_q1, 'failed')), 'OK', 'C2', '기한 없는 주문의 요청이 실패로 끝남');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o5)).download_expires_at IS NULL, 'C2', '기한 없는 주문은 그대로(오류 없음)');
    v_before := (pg_temp.ord(v_o4)).download_expires_at;
    UPDATE public.market_refund_requests SET admin_note = 'rh28 메모만 고침' WHERE id = v_q4;
    UPDATE public.market_refund_requests SET status = 'rejected' WHERE id = v_q4;
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o4)).download_expires_at = v_before, 'C2', 'pending 에서 끝날 때만 한 번(이미 끝난 요청의 UPDATE 는 연장 없음)');
    -- 받은 주문의 ⓑ 는 받은 뒤 일수로 센다(시험용 값 보관 30 ≠ 받은 뒤 7): 처음 받은 뒤에 신청해 ⓐ 가 더 이른 경우
    v_o3 := pg_temp.fake_order(v_b, 'bundle', now() - interval '6 days', 7, 30, 7);
    v_e3 := pg_temp.fake_entitlement(v_o3);
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o3, v_e3, date_trunc('second', now() - interval '3 days'))), 'OK', 'C2', '패키지 주문의 자료 하나를 사흘 전에 처음 받음');
    v_q3 := pg_temp.fake_request(v_o3, now() - interval '30 hours');
    v_before := (pg_temp.ord(v_o3)).download_expires_at;
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.reject_sql(v_q3)), 'OK', 'C2', '받은 주문의 요청 거부');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o3)).download_expires_at = pg_temp.deadline(now(), 7) AND (pg_temp.ord(v_o3)).download_expires_at > v_before
      AND (pg_temp.ord(v_o3)).download_expires_at > (((v_before + interval '30 hours') AT TIME ZONE 'Asia/Seoul')::date + 1)::timestamp AT TIME ZONE 'Asia/Seoul'
      AND (pg_temp.ord(v_o3)).download_expires_at <> pg_temp.deadline(now(), 30), 'C2',
      '받은 주문: ⓑ 끝난 날부터 받은 뒤 일수로 다시 센 날(보관 일수로 세지 않는다) — ⓐ 보다 늦다');
    -- ── 시행 값(7·7·7): 환불 마감과 받기 전 기한이 같은 시각이다. 마지막 날에 신청해 기한 뒤에 거부된 주문도 받을 수 있어야 한다 ──
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '9 days', 7, 7, 7);    -- 9일 전 구매: 받기 전 기한(= 환불 마감)이 이미 지났다
    v_before := (pg_temp.ord(v_o1)).download_expires_at;
    v_q1 := pg_temp.fake_request(v_o1, v_before - interval '1 minute');                   -- 마지막 날 23:59 에 신청(기한 안)
    v_log := v_log || pg_temp.ensure(v_before < now() AND v_before = public.market_refund_deadline((pg_temp.ord(v_o1)).created_at, 7), 'C2',
      '시행 값: 마지막 날 23:59 에 환불을 신청했고, 심사 중에 받기 전 기한(= 환불 마감)이 지남');
    v_expect := (((v_before + (now() - (v_before - interval '1 minute'))) AT TIME ZONE 'Asia/Seoul')::date + 1)::timestamp AT TIME ZONE 'Asia/Seoul';
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.reject_sql(v_q1)), 'OK', 'C2', '시행 값: 기한이 지난 뒤 거부');
    v_o := pg_temp.ord(v_o1);
    v_log := v_log || pg_temp.ensure(v_o.download_expires_at = pg_temp.deadline(now(), 7) AND v_o.download_expires_at = pg_temp.day_end(v_today + 7)
      AND v_o.download_expires_at > v_expect AND v_expect - now() <= interval '1 day 1 minute' AND v_o.download_first_at IS NULL, 'C2',
      '시행 값: 기한 = 거부된 날 다음 날부터 7일째 24:00(ⓑ). ⓐ 만이면 신청할 때 남아 있던 1분 + 올림뿐이라 ' || (v_expect - now())::text || ' 뒤에 끝났다');
    v_log := v_log || pg_temp.ensure(public.market_refund_deadline(v_o.created_at, v_o.refund_period_days) = v_before AND v_before < now(), 'C2',
      '시행 값: 환불 기간은 늘어나지 않는다(늦춰지는 것은 받을 수 있는 기한뿐)');
    v_e1 := pg_temp.fake_entitlement(v_o1);
    v_t := date_trunc('second', now());
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o1, v_e1, v_t)), 'OK', 'C2', '시행 값: 거부 뒤 처음 받음');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_first_at = v_t AND (pg_temp.ord(v_o1)).download_expires_at = pg_temp.deadline(v_t, 7), 'C2',
      '시행 값: 받은 날 + 받은 뒤 일수로 다시 찍힘');
    -- 기한이 지난 뒤(8일째)에 들어온 요청은 시행 값에서도 늦추지 않는다(신청할 때 이미 받을 수 없었다)
    v_o2 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '9 days', 7, 7, 7);
    v_before := (pg_temp.ord(v_o2)).download_expires_at;
    v_q2 := pg_temp.fake_request(v_o2, v_before + interval '1 minute');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.reject_sql(v_q2)), 'OK', 'C2', '시행 값: 8일째 0시 뒤에 들어온 요청의 거부');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o2)).download_expires_at = v_before, 'C2', '시행 값: 기한 뒤의 신청은 연장 없음');
    -- 관리자가 길게 열어 둔 기한은 ⓐ(막혀 있던 시간만큼)로 더 늦춰진다 — ⓑ 보다 늦으면 ⓐ
    v_o3 := pg_temp.fake_order(v_a, 'subproduct', now() - interval '2 days', 7, 7, 7);
    UPDATE public.market_purchase_orders SET download_expires_at = pg_temp.day_end(v_today + 60) WHERE id = v_o3;
    v_q3 := pg_temp.fake_request(v_o3, now() - interval '30 hours');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.reject_sql(v_q3)), 'OK', 'C2', '시행 값: 길게 열어 둔 주문의 요청 거부');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o3)).download_expires_at = pg_temp.day_end(v_today + 62)
      AND (pg_temp.ord(v_o3)).download_expires_at > pg_temp.deadline(now(), 7), 'C2', '시행 값: ⓐ 가 ⓑ 보다 늦으면 ⓐ(지금 기한 + 30시간이 든 날의 24:00)');`)

// C3: 관리자 [기한 다시 열기]
const C3 = isolatedCase('rh_c3', 'C3', `
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '5 days', 7, 30, 7);              -- 받지 않은 주문(시험용 값: 보관 30 ≠ 받은 뒤 7 — 직원 한도가 어느 일수인지 가려낸다)
    v_o2 := pg_temp.fake_order(v_u, 'bundle', now() - interval '5 days', 7, 30, 7);                  -- 받은 주문
    v_o3 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '5 days', v_days, NULL, NULL);   -- 기한 없는 주문
    v_o4 := pg_temp.fake_order(v_a, 'subproduct', now() - interval '5 days', 7, 30, 7);              -- 직원(A) 본인 주문
    v_e1 := pg_temp.fake_entitlement(v_o2);
    v_t := date_trunc('second', now() - interval '1 day');
    PERFORM pg_temp.try_sql(pg_temp.download_sql(v_o2, v_e1, v_t));
    -- A 를 refunds.market 권한을 받은 직원으로 본다(권한 행만 만든다 — 함수는 대표가 아니면 권한 행을 본다)
    INSERT INTO public.admin_permission_grants (user_id, permission, granted_by) VALUES (v_a, 'refunds.market', v_owner);
    v_before := (pg_temp.ord(v_o1)).download_expires_at;
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_b, v_o1, v_before, v_today + 30, 'rh28 기한 다시 열기', NULL), 'FORBIDDEN', 'C3', '권한 없는 계정');
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_a, v_o4, (pg_temp.ord(v_o4)).download_expires_at, v_today + 30, 'rh28 기한 다시 열기', NULL), 'SELF_TARGET', 'C3', '본인 주문');
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_owner, v_o3, now(), v_today + 30, 'rh28 기한 다시 열기', NULL), 'NO_DOWNLOAD_PERIOD', 'C3', '기한 없는 주문');
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_owner, v_o1, v_before, v_today + 30, '짧음', NULL), 'INPUT_INVALID', 'C3', '사유 5자 미만');
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_owner, v_o1, v_before + interval '1 day', v_today + 30, 'rh28 기한 다시 열기', NULL), 'EXPIRES_CHANGED', 'C3', '화면이 본 기한과 다름(낙관적 잠금)');
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_owner, v_o1, v_before, v_today - 1, 'rh28 기한 다시 열기', NULL), 'NEW_DAY_INVALID', 'C3', '과거 날짜');
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_owner, v_o1, v_before, (v_before AT TIME ZONE 'Asia/Seoul')::date - 1, 'rh28 기한 다시 열기', NULL), 'NEW_DAY_INVALID', 'C3', '지금 기한과 같은 날(늦추기만)');
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_owner, v_o1, v_before, v_today + 30, 'rh28 기한 다시 열기', gen_random_uuid()), 'TICKET_INVALID', 'C3', '없는 문의 id');
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_a, v_o1, v_before, v_today + 31, 'rh28 기한 다시 열기', NULL), 'LIMIT_EXCEEDED', 'C3', '직원 한도: 받지 않은 주문은 오늘 + 보관 일수까지');
    v_j := public.admin_extend_market_download(v_a, v_o1, v_before, v_today + 30, 'rh28 기한 다시 열기', NULL);
    v_log := v_log || pg_temp.ensure(v_j ->> 'ok' = 'true' AND (v_j ->> 'started')::boolean = false AND (v_j ->> 'expires_before')::timestamptz = v_before
      AND (v_j ->> 'expires_after')::timestamptz = pg_temp.day_end(v_today + 30), 'C3', '직원: 받지 않은 주문을 오늘 + 30일(고른 날 24:00 KST)까지');
    v_o := pg_temp.ord(v_o1);
    v_log := v_log || pg_temp.ensure(v_o.download_expires_at = pg_temp.day_end(v_today + 30) AND v_o.download_first_at IS NULL, 'C3', '기한만 늦춰지고 처음 받은 시각은 그대로');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.admin_audit_log l WHERE l.action = 'market_download_extend' AND l.target_id = v_o1::text AND l.actor_id = v_a
      AND l.target_user_id = v_u AND (l.details ->> 'started')::boolean = false AND (l.details ->> 'reason_length')::integer = char_length('rh28 기한 다시 열기')
      AND (l.details ->> 'expires_before')::timestamptz = v_before AND (l.details ->> 'expires_after')::timestamptz = v_o.download_expires_at) = 1, 'C3',
      '작업 기록 market_download_extend(주문·기한 전후·받은 주문인지·사유 글자 수)');
    v_before := (pg_temp.ord(v_o2)).download_expires_at;
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_a, v_o2, v_before, v_today + 8, 'rh28 기한 다시 열기', NULL), 'LIMIT_EXCEEDED', 'C3', '직원 한도: 받은 주문은 오늘 + 받은 뒤 일수까지');
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_owner, v_o2, v_before, v_today + 3651, 'rh28 기한 다시 열기', NULL), 'LIMIT_EXCEEDED', 'C3', '대표도 3650일까지');
    v_j := public.admin_extend_market_download(v_owner, v_o2, v_before, v_today + 3650, 'rh28 기한 다시 열기', NULL);
    v_log := v_log || pg_temp.ensure(v_j ->> 'ok' = 'true' AND (v_j ->> 'started')::boolean AND (pg_temp.ord(v_o2)).download_first_at = v_t, 'C3', '대표: 받은 주문을 3650일 뒤까지');
    UPDATE public.market_purchase_orders SET status = 'refunded' WHERE id = v_o4;
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_owner, v_o4, (pg_temp.ord(v_o4)).download_expires_at, v_today + 30, 'rh28 기한 다시 열기', NULL), 'NOT_ELIGIBLE', 'C3', '완료 주문이 아님');
    -- 시행 값(7·7·7): 받지 않은 채 기한(= 환불 마감)이 끝난 주문 — 직원은 오늘 + 7일까지 다시 열 수 있다(환불 기간은 그대로 끝나 있다)
    v_o5 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '9 days', 7, 7, 7);
    v_before := (pg_temp.ord(v_o5)).download_expires_at;
    v_log := v_log || pg_temp.code(public.admin_extend_market_download(v_a, v_o5, v_before, v_today + 8, 'rh28 기한 다시 열기', NULL), 'LIMIT_EXCEEDED', 'C3', '시행 값: 직원 한도는 오늘 + 보관 일수(7)');
    v_j := public.admin_extend_market_download(v_a, v_o5, v_before, v_today + 7, 'rh28 기한 다시 열기', NULL);
    v_log := v_log || pg_temp.ensure(v_j ->> 'ok' = 'true' AND v_before < now() AND (pg_temp.ord(v_o5)).download_expires_at = pg_temp.day_end(v_today + 7)
      AND public.market_refund_deadline((pg_temp.ord(v_o5)).created_at, (pg_temp.ord(v_o5)).refund_period_days) = v_before, 'C3',
      '시행 값: 끝난 주문을 오늘 + 7일까지 다시 엶(환불 마감은 그대로)');`)

// C4: 권한 교체 함수 — 새 이름을 받고, 모르는 이름·대표가 아닌 행위자는 지금처럼 거절
const C4 = isolatedCase('rh_c4', 'C4', `
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format('SELECT public.replace_admin_permission_grants(%L::uuid, %L::uuid, %L::jsonb)', v_owner, v_a,
      '[{"permission": "purchase.periods.unknown"}]')), 'ERR ADMIN_PERMISSION_UNKNOWN', 'C4', '모르는 권한 이름 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format('SELECT public.replace_admin_permission_grants(%L::uuid, %L::uuid, %L::jsonb)', v_b, v_a,
      '[{"permission": "purchase.periods.manage"}, {"permission": "site.manage"}]')), 'ERR ADMIN_PERMISSION_ACTOR_NOT_OWNER', 'C4',
      '새 이름 purchase.periods.manage 는 이름 검사를 지남(대표가 아닌 행위자라 그다음 검사에서 거절)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(format('SELECT public.replace_admin_permission_grants(%L::uuid, %L::uuid, %L::jsonb)', v_owner, v_a,
      '[{"permission": "purchase.periods.manage"}, {"permission": "site.manage"}]')), 'ERR ADMIN_PERMISSION_TARGET_NOT_STAFF', 'C4',
      '대표가 저장해도 대상이 일반 회원이면 거절(지금 동작 그대로)');`)

const POLICY_PAIRS = `${sqlString(SCRIPT_LINES.mode)}, 'c_mode constant text := ''apply'';', ${sqlString(SCRIPT_LINES.policyMd5)}, format('c_market_policy_md5 constant text := %L;', pg_temp.policy_md5())`
const ON_PAIRS = `${POLICY_PAIRS}, ${sqlString(SCRIPT_LINES.termsMode)}, 'c_terms_mode constant text := ''약관과 함께'';', ${sqlString(SCRIPT_LINES.legalBasis)}, 'c_legal_basis constant text := ''rh28 리허설 근거'';', ${sqlString(SCRIPT_LINES.deployedCommit)}, 'c_deployed_commit constant text := ''0123abc'';'`
const offPairs = (days, compatible = false) => `${POLICY_PAIRS}, ${sqlString(SCRIPT_LINES.refundDaysAfter)}, 'c_refund_days_after constant integer := ${days};', ${sqlString(SCRIPT_LINES.legalBasis)}, 'c_legal_basis constant text := ''rh28 리허설 근거'';', ${sqlString(SCRIPT_LINES.textsConfirmed)}, 'c_texts_confirmed constant boolean := true;'${compatible ? `, ${sqlString(SCRIPT_LINES.oldCodeCompatible)}, 'c_old_code_compatible constant boolean := true;'` : ''}`
// D1: 준비 스크립트 — 숫자 없는 장바구니 문구 한 키. 지문은 그대로.
const D1 = isolatedCase('rh_d1', 'D1', `
    v_fp0 := pg_temp.fp(pg_temp.policy());
    v_p := pg_temp.policy();
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_prepare')), 'ERR B28_PREPARE: set c_mode to apply', 'D1', '상수를 채우지 않으면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_prepare'), ${sqlString(SCRIPT_LINES.mode)}, 'c_mode constant text := ''apply'';',
      ${sqlString(SCRIPT_LINES.policyMd5)}, 'c_market_policy_md5 constant text := ''x'';'), 'ERR B28_PREPARE: policy md5 differs', 'D1', '정책 값 md5 가 다르면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_prepare'), ${POLICY_PAIRS}), 'OK', 'D1', '준비 스크립트 실행');
    v_log := v_log || pg_temp.ensure(pg_temp.policy() ->> 'cartAlreadyOwnedNotice' = '이미 구매한 자료입니다.' AND (pg_temp.policy() -> 'version')::integer = (v_p -> 'version')::integer + 1
      AND (pg_temp.policy() - ARRAY['cartAlreadyOwnedNotice', 'version']) = (v_p - 'version'), 'D1', '키 하나와 version 만 바뀜');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(pg_temp.policy()) IS NOT DISTINCT FROM v_fp0
      AND public.build_market_cart_texts(pg_temp.policy()) IS NOT DISTINCT FROM public.build_market_cart_texts(v_p), 'D1', '자료 동의 지문·장바구니 문구 지문이 그대로');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_prepare'), ${POLICY_PAIRS}), 'ERR B28_PREPARE: cartAlreadyOwnedNotice already present', 'D1', '두 번 돌리면 멈춤');`)

// D2: 시행 스크립트 — 사전 검사(약관 상태·근거·배포 커밋·옛 표현)와 값 넣기, 그 뒤 주문·끄기·down 사전 검사
const D2 = isolatedCase('rh_d2', 'D2', `
    v_fp0 := pg_temp.fp(pg_temp.policy());
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_prepare'), ${POLICY_PAIRS}), 'OK', 'D2', '준비 스크립트');
    v_p := pg_temp.policy();
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '1 day', v_days, NULL, NULL);   -- 시행 전 주문(환불 기간 = 지금 설정)
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_on'), ${POLICY_PAIRS}), 'ERR B28_PERIODS_ON: c_terms_mode', 'D2', '약관 방식 상수가 없으면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_on'), ${POLICY_PAIRS}, ${sqlString(SCRIPT_LINES.termsMode)}, 'c_terms_mode constant text := ''약관과 함께'';'),
      'ERR B28_PERIODS_ON: c_legal_basis is empty', 'D2', '변호사 확인 근거가 없으면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_on'), ${POLICY_PAIRS}, ${sqlString(SCRIPT_LINES.termsMode)}, 'c_terms_mode constant text := ''약관과 함께'';',
      ${sqlString(SCRIPT_LINES.legalBasis)}, 'c_legal_basis constant text := ''rh28 리허설 근거'';'), 'ERR B28_PERIODS_ON: c_deployed_commit is empty', 'D2', '배포 커밋이 없으면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_on'), ${ON_PAIRS}), 'ERR B28_PERIODS_ON: service terms do not contain the download period clause yet', 'D2',
      '약관 개정 시행 전이면 멈춤(이용약관에 조항 없음)');
    v_r := pg_temp.terms_ready(v_days);
    IF v_r <> 'OK' THEN
      v_log := v_log || ('약관 본문을 거래 안에서 바꿀 수 없어(고지 기간 잠금) 시행·끄기 경우를 건너뜀: ' || v_r);
      RAISE EXCEPTION 'RH_ISOLATE';
    END IF;
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_on'), ${ON_PAIRS}), 'OK', 'D2', '시행 스크립트 실행');
    v_p1 := pg_temp.policy();
    v_fp1 := pg_temp.fp(v_p1);
    v_log := v_log || pg_temp.ensure(v_p1 -> 'downloadHoldDays' = '7' AND v_p1 -> 'downloadAfterDays' = '7' AND v_p1 -> 'refundDays' = '7'
      AND (v_p1 -> 'version')::integer = (v_p -> 'version')::integer + 1 AND v_fp1 IS NOT NULL AND v_fp1 <> v_fp0, 'D2', '세 숫자 7·7·7(보관 일수 = 환불 기간을 받아들임), 새 지문: ' || coalesce(v_fp1, 'NULL'));
    v_log := v_log || pg_temp.ensure(public.build_checkout_consent_v2('market', v_p1, 7) -> 'details' -> 'consentSummary' ->> 0
      = '자료는 구매일 다음 날부터 7일째 되는 날까지 처음 받아야 해요. 하나라도 받으면 같은 주문의 받지 않은 자료까지 처음 받은 날 다음 날부터 7일째 되는 날까지만 받을 수 있어요.', 'D2',
      '요약 첫 줄: 받기 전 기한은 처음 받아야 하는 날로 적힌다');
    v_log := v_log || pg_temp.ensure(char_length(v_p1 ->> 'confirmNotice') = char_length(v_p ->> 'confirmNotice') + 212
      AND char_length(v_p1 ->> 'detailRefundNotice') = char_length(v_p ->> 'detailRefundNotice') + 66
      AND char_length(v_p1 ->> 'partialRefundConfirmNotice') = char_length(v_p ->> 'partialRefundConfirmNotice') + 26
      AND v_p1 -> 'consentItems' -> 0 ->> 'key' = 'downloadPeriod' AND jsonb_array_length(v_p1 -> 'consentItems') = jsonb_array_length(v_p -> 'consentItems') + 1
      AND v_p1 ->> 'refundExpiredReason' = v_p ->> 'refundExpiredReason' AND v_p1 ->> 'cartAlreadyOwnedNotice' = v_p ->> 'cartAlreadyOwnedNotice', 'D2',
      '덧붙인 글 3개의 글자 수, 세부 항목 맨 앞, 그 밖의 글은 그대로');
    v_log := v_log || pg_temp.ensure((SELECT description LIKE '%28번 스크립트로만%' FROM public.system_settings WHERE key = 'market_purchase_policy'), 'D2', '설정 설명 글이 28번 기준');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_on'), ${ON_PAIRS}), 'ERR B28_PERIODS_ON: download period is already on', 'D2', '두 번 돌리면 멈춤');
    -- 열어 둔 장바구니(옛 지문)는 다시 동의, 새 동의로 만든 주문은 7·7·7
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_a, gen_random_uuid(), v_fp0, NULL), 'NOTICE_CHANGED', 'D2', '시행 전 지문으로 결제하면 NOTICE_CHANGED');
    v_key := gen_random_uuid();
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_a, v_key, v_fp1, NULL), 'OK', 'D2', '새 지문으로 동의 기록');
    INSERT INTO public.market_checkout_batches (id, user_id, mode, idempotency_key, request_payload, total_credits, result_payload)
    VALUES (gen_random_uuid(), v_a, 'cart', v_key, '{}'::jsonb, 10, '{}'::jsonb) RETURNING id INTO v_o5;
    INSERT INTO public.market_purchase_orders (workspace_subject, user_id, item_id, purchase_type, idempotency_key, checkout_batch_id)
    VALUES (pg_temp.ctx('subject'), v_a, pg_temp.uid('item'), 'subproduct', 'rh28-' || v_key::text, v_o5) RETURNING id INTO v_o2;
    v_o := pg_temp.ord(v_o2);
    v_log := v_log || pg_temp.ensure(v_o.refund_period_days = 7 AND v_o.download_hold_days = 7 AND v_o.download_after_days = 7
      AND v_o.download_expires_at = pg_temp.deadline(v_o.created_at, 7)
      AND v_o.download_expires_at = public.market_refund_deadline(v_o.created_at, v_o.refund_period_days), 'D2',
      '시행 뒤 동의 → 주문에 7·7·7 고정, 기한 = 구매일 + 보관 일수 = 환불 마감과 같은 시각');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).refund_period_days = v_days AND (pg_temp.ord(v_o1)).download_expires_at IS NULL, 'D2', '시행 전 주문은 환불 기간·기한 없음 그대로');
    -- down 사전 검사 ①: 두 일수가 켜져 있으면 멈춤
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_down')), 'ERR DOWN PRECHECK: download period is on', 'D2', 'down 사전 검사 ① 켜진 채로는 멈춤');
    -- 끄기: 환불 기간을 그대로(7) 두면 down 사전 검사 ③ 에 걸린다(환불 기간이 남은 시행 전 주문의 고정 값보다 작음)
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_off'), ${POLICY_PAIRS}), 'ERR B28_PERIODS_OFF: set c_refund_days_after', 'D2', '끄기: 환불 기간 상수가 없으면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_off'), ${POLICY_PAIRS}, ${sqlString(SCRIPT_LINES.refundDaysAfter)}, 'c_refund_days_after constant integer := 7;'),
      'ERR B28_PERIODS_OFF: confirm c_texts', 'D2', '끄기: 바꿔 넣을 글을 확인하지 않으면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_off'), ${offPairs(7)}), 'OK', 'D2', '끄기 스크립트(환불 기간 7 그대로)');
    v_p2 := pg_temp.policy();
    v_log := v_log || pg_temp.ensure(NOT (v_p2 ? 'downloadHoldDays') AND NOT (v_p2 ? 'downloadAfterDays') AND NOT ((v_p2 -> 'consentSummary') ? 'downloadPeriod')
      AND strpos(v_p2::text, '{자료보관기간}') = 0 AND strpos(v_p2::text, '{자료다운로드기간}') = 0 AND v_p2 -> 'consentItems' = v_p -> 'consentItems'
      AND v_p2 ? 'libraryHoldDeadlineNotice' AND pg_temp.fp(v_p2) IS NOT NULL, 'D2', '끈 뒤: 두 일수·요약 줄·세부 항목·새 자리표시 없음, 시행 때 넣은 문구 키는 남음, 묶음이 만들어짐');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o2)).download_expires_at IS NOT NULL, 'D2', '이미 주문에 찍힌 값은 그대로');
    v_o3 := pg_temp.fake_order(v_b, 'subproduct', now(), 7, NULL, NULL);
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o3)).download_expires_at IS NULL, 'D2', '끈 뒤의 구매는 다시 기한 없음');
    IF v_days > 7 THEN
      v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_down')), 'ERR DOWN PRECHECK: refundDays 7 is shorter', 'D2', 'down 사전 검사 ③ 환불 기간이 남은 주문의 고정 값보다 설정이 작으면 멈춤');
    END IF;`)

// D3: 끄기(환불 기간을 시행 전 값으로) → down → 다시 적용. 끈 뒤의 지문은 시행 전과 같다.
const D3 = isolatedCase('rh_d3', 'D3', `
    v_fp0 := pg_temp.fp(pg_temp.policy());
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_prepare'), ${POLICY_PAIRS}), 'OK', 'D3', '준비 스크립트');
    v_r := pg_temp.terms_ready(v_days);
    IF v_r <> 'OK' THEN
      v_log := v_log || ('약관 본문을 거래 안에서 바꿀 수 없어(고지 기간 잠금) 끄기·down 경우를 건너뜀: ' || v_r);
      RAISE EXCEPTION 'RH_ISOLATE';
    END IF;
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_on'), ${ON_PAIRS}), 'OK', 'D3', '시행 스크립트');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_off'), ${POLICY_PAIRS}, ${sqlString(SCRIPT_LINES.refundDaysAfter)}, format('c_refund_days_after constant integer := %s;', v_days),
      ${sqlString(SCRIPT_LINES.textsConfirmed)}, 'c_texts_confirmed constant boolean := true;'), 'ERR B28_PERIODS_OFF: refundDays changes', 'D3', '끄기: 환불 기간을 바꾸는데 근거가 없으면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_off'), ${POLICY_PAIRS}, ${sqlString(SCRIPT_LINES.refundDaysAfter)}, format('c_refund_days_after constant integer := %s;', v_days),
      ${sqlString(SCRIPT_LINES.legalBasis)}, 'c_legal_basis constant text := ''rh28 시행 전 값으로 되돌림'';', ${sqlString(SCRIPT_LINES.textsConfirmed)}, 'c_texts_confirmed constant boolean := true;',
      ${sqlString(SCRIPT_LINES.oldCodeCompatible)}, 'c_old_code_compatible constant boolean := true;'), 'OK', 'D3', '끄기 스크립트(환불 기간을 시행 전 값으로, 옛 코드로도 되는지까지)');
    v_log := v_log || pg_temp.ensure(public.market_purchase_refund_days() = v_days AND pg_temp.fp(pg_temp.policy()) IS NOT DISTINCT FROM v_fp0, 'D3',
      '끈 뒤의 자료 동의 지문이 시행 전과 같음(바꿔 넣은 글 = 시행 전 글)');
    -- down 사전 검사 ②: 요약 합계가 220자를 넘으면 멈춤
    v_p := pg_temp.policy();
    PERFORM pg_temp.set_policy(jsonb_set(v_p, '{consentSummary,note}', to_jsonb(repeat('가', 120))));
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_down')), 'ERR DOWN PRECHECK: consent summary total', 'D3', 'down 사전 검사 ② 요약 합계 220자 초과면 멈춤');
    PERFORM pg_temp.set_policy(jsonb_set(v_p, '{purchaseCompleteNotice}', '"{자료보관기간}"'));
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_down')), 'ERR DOWN PRECHECK: downloadPeriod summary line or new placeholders remain', 'D3', 'down 사전 검사 ② 새 자리표시가 남아 있으면 멈춤');
    PERFORM pg_temp.set_policy(v_p);
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_down')), 'OK', 'D3', '끈 뒤 down');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(pg_temp.policy()) IS NOT DISTINCT FROM v_fp0, 'D3', '옛 함수로도 같은 지문(결제가 닫히지 않음)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_migration')), 'OK', 'D3', 'down 뒤 다시 적용');`)

// D4: 일괄 연장 — 세기만(count) → 세어 둔 값으로 실행(apply)
const D4 = isolatedCase('rh_d4', 'D4', `
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '5 days', 7, 7, 7);               -- 장애 시간대에 걸침(받지 않음) — 시행 값(7·7·7)
    v_o2 := pg_temp.fake_order(v_a, 'bundle', now() - interval '5 days', 7, 7, 7);                   -- 걸침(받은 주문)
    v_o3 := pg_temp.fake_order(v_b, 'subproduct', now() - interval '5 days', v_days, NULL, NULL);   -- 기한 없는 주문
    v_o4 := pg_temp.fake_order(v_b, 'subproduct', now() - interval '1 hour', 7, 7, 7);               -- 장애가 끝난 뒤 구매
    v_e1 := pg_temp.fake_entitlement(v_o2);
    PERFORM pg_temp.try_sql(pg_temp.download_sql(v_o2, v_e1, date_trunc('second', now() - interval '4 days')));
    v_before := (pg_temp.ord(v_o1)).download_expires_at;
    v_expect := (pg_temp.ord(v_o2)).download_expires_at;
    v_ids := md5(array_to_string(ARRAY(SELECT o.id FROM public.market_purchase_orders o WHERE o.status = 'completed' AND o.download_expires_at IS NOT NULL
      AND o.created_at < now() - interval '2 days' AND o.download_expires_at > now() - interval '3 days' ORDER BY o.id), ','));
    v_n := (SELECT count(*) FROM public.market_purchase_orders o WHERE o.status = 'completed' AND o.download_expires_at IS NOT NULL
      AND o.created_at < now() - interval '2 days' AND o.download_expires_at > now() - interval '3 days');
    v_log := v_log || pg_temp.ensure(v_n = 2, 'D4', '대상은 장애 시간대에 기한이 걸친 주문 2건(기한 없는 주문·뒤에 산 주문은 빠짐)');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_bulk'), ${sqlString(SCRIPT_LINES.mode)}, 'c_mode constant text := ''count'';',
      ${sqlString(SCRIPT_LINES.windowStart)}, format('c_window_start constant timestamptz := %L;', now() - interval '3 days'),
      ${sqlString(SCRIPT_LINES.windowEnd)}, format('c_window_end constant timestamptz := %L;', now() - interval '2 days'),
      ${sqlString(SCRIPT_LINES.extendDays)}, 'c_extend_days constant integer := 1;', ${sqlString(SCRIPT_LINES.reason)}, 'c_reason constant text := ''rh28 장애 리허설'';'), 'OK', 'D4', '세기만(count)');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_expires_at = v_before, 'D4', '세기만 하면 아무것도 바뀌지 않음');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_bulk'), ${sqlString(SCRIPT_LINES.mode)}, 'c_mode constant text := ''apply'';',
      ${sqlString(SCRIPT_LINES.windowStart)}, format('c_window_start constant timestamptz := %L;', now() - interval '3 days'),
      ${sqlString(SCRIPT_LINES.windowEnd)}, format('c_window_end constant timestamptz := %L;', now() - interval '2 days'),
      ${sqlString(SCRIPT_LINES.extendDays)}, 'c_extend_days constant integer := 1;', ${sqlString(SCRIPT_LINES.reason)}, 'c_reason constant text := ''rh28 장애 리허설'';',
      ${sqlString(SCRIPT_LINES.expectedCount)}, 'c_expected_count constant integer := 1;', ${sqlString(SCRIPT_LINES.expectedIdsMd5)}, format('c_expected_ids_md5 constant text := %L;', v_ids)),
      'ERR B28_BULK_EXTEND: targets differ', 'D4', '세어 둔 건수와 다르면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_bulk'), ${sqlString(SCRIPT_LINES.mode)}, 'c_mode constant text := ''apply'';',
      ${sqlString(SCRIPT_LINES.windowStart)}, format('c_window_start constant timestamptz := %L;', now() - interval '3 days'),
      ${sqlString(SCRIPT_LINES.windowEnd)}, format('c_window_end constant timestamptz := %L;', now() - interval '2 days'),
      ${sqlString(SCRIPT_LINES.extendDays)}, 'c_extend_days constant integer := 1;', ${sqlString(SCRIPT_LINES.reason)}, 'c_reason constant text := ''rh28 장애 리허설'';',
      ${sqlString(SCRIPT_LINES.expectedCount)}, 'c_expected_count constant integer := 2;', ${sqlString(SCRIPT_LINES.expectedIdsMd5)}, format('c_expected_ids_md5 constant text := %L;', v_ids)),
      'OK', 'D4', '일괄 연장 실행');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_expires_at = v_before + interval '1 day' AND (pg_temp.ord(v_o2)).download_expires_at = v_expect + interval '1 day'
      AND (pg_temp.ord(v_o2)).download_first_at IS NOT NULL AND (pg_temp.ord(v_o1)).download_first_at IS NULL, 'D4', '두 주문의 기한만 하루 늦춰짐(한국 시간 0시 경계 유지, 처음 받은 시각 그대로)');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o3)).download_expires_at IS NULL AND (pg_temp.ord(v_o4)).download_expires_at = pg_temp.deadline((pg_temp.ord(v_o4)).created_at, 7), 'D4', '대상 밖 주문은 그대로');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.admin_audit_log l WHERE l.action = 'market_download_extend' AND l.details ->> 'bundle' = 'bundle28_bulk_extend'
      AND (l.details ->> 'count')::integer = 2) = 1, 'D4', '작업 기록 1건');`)

// FX: TS 고정 벡터(tests/fixtures/bundle28-consent-examples.json — TS 시험 tests/bundle28-download-period-consent.test.mjs 와 같은 묶음)의
//   지문 = SQL 지문. 값은 SQL 에서 조립한다(30.0 같은 숫자 글자를 그대로 넣으려고 — JS 로 읽으면 30 이 된다).
export function fixtureCases() {
  const examples = JSON.parse(read(SOURCES.examples))
  if (!Number.isInteger(examples.refundDays) || !Array.isArray(examples.cases) || examples.cases.length < 10) throw new Error('fixture shape')
  return examples
}
const EXAMPLES = fixtureCases()
const FX = isolatedCase('rh_fx', 'FX', `
    v_p := ${dollar('rh_fx_base', JSON.stringify(EXAMPLES.base))}::jsonb;
${EXAMPLES.cases.map((c, index) => `    v_p1 := (v_p || ${dollar('rh_fx_patch', JSON.stringify(c.patch))}::jsonb) - ARRAY(SELECT jsonb_array_elements_text(${sqlString(JSON.stringify(c.remove))}::jsonb));
${Object.entries(c.rawNumbers).map(([key, raw]) => `    v_p1 := jsonb_set(v_p1, ARRAY[${sqlString(key)}], ${sqlString(raw)}::jsonb, true);`).join('\n')}
    v_log := v_log || pg_temp.ensure((public.build_checkout_consent_v2('market', v_p1, ${EXAMPLES.refundDays}) -> 'details' ->> 'noticeSha256')
      IS NOT DISTINCT FROM ${c.ok ? sqlString(c.noticeSha256) : 'NULL'}, 'FX', ${sqlString(`${index + 1}. ${c.name} → ${c.ok ? 'TS 지문과 같음' : '닫힘(NULL)'}`)});`).join('\n')}`)

// P: 공지 팝업 본문 한도 올리기(먼저 가는 작은 마이그레이션 — 계획 10-5). 표 잠금이 없어 낮에 돌려도 된다. 저장은 거래 안에서만 하고 되돌린다.
export const POPUP_LIMITS = (() => {
  const match = read(SOURCES.popupMigration).match(/char_length\(v_body\) NOT BETWEEN 1 AND (\d+)/)
  const old = read(SOURCES.popupDown).match(/char_length\(v_body\) NOT BETWEEN 1 AND (\d+)/)
  if (!match || !old) throw new Error('popup limit lines not found')
  return { next: Number(match[1]), old: Number(old[1]) }
})()
const POPUP_SAVE = (bodySql) => `format('SELECT public.save_site_notice_popup(%L::uuid, %s, false, %L, %L, %L, %L, %L::timestamptz, %L::timestamptz) - %L', v_owner, `
  + `(SELECT (value ->> 'revision')::integer FROM public.system_settings WHERE key = 'site_notice_popup'), v_p ->> 'title', ${bodySql}, v_p ->> 'linkUrl', v_p ->> 'linkLabel', `
  + `v_p ->> 'startsAt', v_p ->> 'endsAt', 'value')`
const P1 = isolatedCase('rh_p1', 'P1', `
    v_p := (SELECT value FROM public.system_settings WHERE key = 'site_notice_popup');
    v_log := v_log || pg_temp.ensure(v_p IS NOT NULL AND char_length(v_p ->> 'body') <= ${POPUP_LIMITS.old}, 'P1', '지금 저장된 본문 ' || char_length(v_p ->> 'body') || '자(옛 한도 ${POPUP_LIMITS.old} 안)');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(${POPUP_SAVE(`repeat('가', ${POPUP_LIMITS.next + 1})`)}), 'ERR NOTICE_POPUP_INPUT_INVALID: body', 'P1', '새 한도 + 1자는 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(${POPUP_SAVE(`repeat('가', ${POPUP_LIMITS.next})`)}), 'OK {"auditId"', 'P1', '새 한도 ${POPUP_LIMITS.next}자는 저장됨(옛 한도에서는 거절되던 길이)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_popup_down')), 'ERR DOWN PRECHECK: saved popup body is longer', 'P1', '긴 본문이 저장돼 있으면 down 은 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(${POPUP_SAVE(`v_p ->> 'body'`)}), 'OK {"auditId"', 'P1', '본문을 원래 글로 되돌려 저장');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_popup_down')), 'OK', 'P1', 'down');
    v_log := v_log || pg_temp.ensure(pg_temp.md5_of('public.save_site_notice_popup(uuid,integer,boolean,text,text,text,text,timestamp with time zone,timestamp with time zone)') = 'c4087f5d50b51790fa494d928c279c57', 'P1', '함수가 20261205100000 정의로 돌아감');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(${POPUP_SAVE(`repeat('가', ${POPUP_LIMITS.old + 1})`)}), 'ERR NOTICE_POPUP_INPUT_INVALID: body', 'P1', '옛 한도 + 1자는 다시 거절');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_popup_migration')), 'OK', 'P1', 'down 뒤 다시 적용');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_popup_migration')), 'OK', 'P1', '적용된 채 다시 적용해도 멈추지 않음');
    SET LOCAL ROLE authenticated;
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format('SELECT public.save_site_notice_popup(%L::uuid, 0, false, %L, %L, NULL, NULL, NULL, NULL)', v_owner, 'rh28', 'rh28')),
      'ERR permission denied', 'P1', 'authenticated 는 저장 함수를 부를 수 없다(권한 그대로)');
    RESET ROLE;`)

const LEFTOVER = isolatedCase('rh_leftover', 'Z', `
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.market_purchase_orders WHERE idempotency_key LIKE 'rh28-%') = 0
      AND (SELECT count(*) FROM public.market_purchase_notice_acks WHERE notice_text = 'rh28') = 0
      AND (SELECT count(*) FROM public.market_refund_requests WHERE reason = 'rh28') = 0, 'Z', '경우 밖에 남은 가짜 행 0(ROLLBACK 전)');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(pg_temp.policy()) IS NOT DISTINCT FROM pg_temp.ctx('fp_before') AND NOT (pg_temp.policy() ? 'downloadHoldDays'), 'Z',
      '설정 값은 경우 밖에서 바뀌지 않음(ROLLBACK 전)');`)

const APPLY_HEAD = `
-- ===== 28번 마이그레이션(원본 그대로 — 시간 제한 두 줄만 리허설 값) =====
`
const FOOT = `
SELECT n, test, msg, payload FROM _rh_log ORDER BY n;
ROLLBACK;
`

// ── E: 기한 하루 전 알림(계획 11절) — 알림 틀(20261228101000)·예약 실행(20261228110000)·시행/끄기 스크립트의 알림 블록 ──────────────
// A~D 와 따로 도는 파일이다(28번 본 마이그레이션 위에 알림 틀을 적용한다). 알림 글·며칠 전 값은 스크립트 원본의 것을 그대로 쓴다.
// 이 생성기가 다루지 못하는 줄: 받은 뒤 주문에 '아직 받지 않은 파일'이 남았는가(DB 가 아니라 예약 실행 route 가 자료 보관함과 같은 TS 규칙으로 판정한다 —
//   tests/bundle28-download-reminder.test.mjs 의 경우 표. 여기서는 고르기 함수가 받은 뒤 주문을 그대로 고르고 넘겨받은 주문을 빼는지만 본다),
//   두 실행이 동시에 잡는 경우(한 거래로는 재현할 수 없다 — 순서대로 두 번으로 본다), route 의 실제 호출.
export function reminderPinnedFunctions() {
  const migration = read(SOURCES.reminderMigration)
  const verify = migration.slice(migration.indexOf('DO $verify_market_download_reminder$'))
  const start = verify.indexOf('  v_md5 text[][] := ARRAY[')
  const pinned = [...verify.slice(start, verify.indexOf('  ];', start)).matchAll(/ARRAY\['([^']+)', '([0-9a-f]{32})'\]/g)].map((m) => [m[1], m[2]])
  if (pinned.length !== 5) throw new Error(`reminder pinned functions: ${pinned.length}`)
  return pinned
}
const REMINDER_PINNED = reminderPinnedFunctions()
const REMINDER_KINDS = "ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring']"
// 서비스 키 역할로 고르기 함수를 불러 가짜 주문만 추린다(운영에 기한이 찍힌 실제 주문이 있어도 판정이 흔들리지 않게). skip 은 route 가 넘기는 '다 받은 주문'
const candidatesOf = (kinds, limit, ids, skip = "'{}'::uuid[]") => `(SELECT coalesce(string_agg(c.order_id::text || ':' || c.kind, ',' ORDER BY c.expires_at, c.order_id), '')
        FROM public.market_download_reminder_candidates(${kinds}, ${limit}, ${skip}) c WHERE c.order_id = ANY (${ids}))`

const REMINDER_SETUP = `
-- ===== 알림 리허설용: 가짜 권리(살아 있는 권리)에 쓸 파일 3개 — 시험 계정이 그 파일의 파일 단위 권리를 이미 가졌으면 멈춘다 =====
CREATE FUNCTION pg_temp.active_ent(p_order uuid, p_n integer) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO public.market_entitlements (workspace_subject, user_id, item_id, scope, file_id, source_order_id, status)
  SELECT o.workspace_subject, o.user_id, o.item_id, 'file', pg_temp.uid('file' || p_n), o.id, 'active' FROM public.market_purchase_orders o WHERE o.id = p_order
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
CREATE FUNCTION pg_temp.texts() RETURNS jsonb LANGUAGE sql AS $f$ SELECT value FROM public.system_settings WHERE key = 'member_notification_texts' $f$;
CREATE FUNCTION pg_temp.remind_on(p_days integer) RETURNS void LANGUAGE sql AS $f$
  INSERT INTO public.system_settings (key, value, description) VALUES ('market_download_reminder', jsonb_build_object('daysBefore', p_days), 'rh28')
$f$;
DO $rh_setup_reminder$
DECLARE
  v_files uuid[];
BEGIN
  SELECT coalesce(array_agg(x.id), '{}') INTO v_files
    FROM (SELECT f.id FROM public.market_subproduct_files f WHERE f.workspace_subject = pg_temp.ctx('subject') ORDER BY f.created_at, f.id LIMIT 3) x;
  IF cardinality(v_files) < 3 THEN
    RAISE EXCEPTION 'RH FAIL [setup] 서브상품 파일 행이 모자람(%개, 필요 3)', cardinality(v_files);
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_entitlements e WHERE e.scope = 'file' AND e.status = 'active' AND e.file_id = ANY (v_files)
              AND e.user_id IN (pg_temp.uid('U'), pg_temp.uid('A'), pg_temp.uid('B'))) THEN
    RAISE EXCEPTION 'RH FAIL [setup] 시험 계정이 그 파일의 파일 단위 권리를 이미 가지고 있음(가짜 권리와 유일 색인이 부딪친다)';
  END IF;
  PERFORM pg_temp.ctx_set('file1', v_files[1]::text);
  PERFORM pg_temp.ctx_set('file2', v_files[2]::text);
  PERFORM pg_temp.ctx_set('file3', v_files[3]::text);
  IF EXISTS (SELECT 1 FROM public.system_settings WHERE key = 'market_download_reminder')
     OR (pg_temp.texts() -> 'kinds') ?| ${REMINDER_KINDS} THEN
    RAISE EXCEPTION 'RH FAIL [setup] 이 리허설은 알림을 켜기 전(설정 행·알림 글 두 종류 없음) 상태에서 돌린다';
  END IF;
  PERFORM pg_temp.ctx_set('texts_before', md5(pg_temp.texts()::text));
  INSERT INTO _rh_log (test, msg) VALUES ('setup', '알림: 파일 3개 확인, 알림 설정 행·알림 글 두 종류 없음(켜기 전)');
END
$rh_setup_reminder$;
`

// E0: 적용 직후 — 열·함수 지문·권한, 알림 문구 검사가 지금 값과 새 두 종류를 받음, 값이 없으면 아무것도 고르지 않음
const E0 = isolatedCase('rh_e0', 'E0', `
    v_log := v_log || pg_temp.ensure(EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'market_purchase_orders'
        AND column_name = 'download_reminded_expires_at' AND is_nullable = 'YES' AND column_default IS NULL), 'E0', '새 열 download_reminded_expires_at(NULL 허용·기본값 없음)');
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM (VALUES
        ${valuesList(REMINDER_PINNED)}) x(sig, md5) WHERE pg_temp.md5_of(x.sig) <> x.md5), 'E0', '새 함수 4개·다시 정의한 알림 문구 검사 함수의 지문');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.market_purchase_orders WHERE download_reminded_expires_at IS NOT NULL) = 0, 'E0', '기존 주문의 알린 기한은 모두 비어 있음');
    v_log := v_log || pg_temp.ensure(public.member_notification_texts_problem(pg_temp.texts()) IS NULL AND md5(pg_temp.texts()::text) = pg_temp.ctx('texts_before'), 'E0',
      '지금 저장된 알림 문구 값은 그대로이고 새 검사를 통과');
    v_p := '{"enabled": true, "title": "제목", "message": "내용 {기한} {건수}"}'::jsonb;
    v_log := v_log || pg_temp.ensure(public.member_notification_texts_problem(jsonb_set(jsonb_set(pg_temp.texts(), '{kinds,marketDownloadHoldExpiring}', v_p), '{kinds,marketDownloadAfterExpiring}', v_p)) IS NULL
      AND public.member_notification_texts_problem(jsonb_set(pg_temp.texts(), '{kinds,marketDownloadAfterExpiring}', v_p)) IS NULL, 'E0', '새 두 종류는 둘 다 있어도 하나만 있어도 통과');
    v_log := v_log || pg_temp.ensure(public.member_notification_texts_problem(jsonb_set(pg_temp.texts(), '{kinds,rh28Unknown}', v_p)) = 'kinds'
      AND public.member_notification_texts_problem(pg_temp.texts() #- '{kinds,chargeCompleted}') = 'kinds'
      AND public.member_notification_texts_problem(jsonb_set(pg_temp.texts(), '{kinds,marketDownloadHoldExpiring}', v_p - 'message')) = 'kinds.marketDownloadHoldExpiring'
      AND public.member_notification_texts_problem(jsonb_set(pg_temp.texts(), '{kinds,marketDownloadHoldExpiring}', v_p || '{"title": ""}')) = 'kinds.marketDownloadHoldExpiring.title', 'E0',
      '모르는 종류·있던 종류 빼기·새 종류의 빠진 칸·빈 제목은 거절');
    SET LOCAL ROLE service_role;
    v_r := pg_temp.try_json($q$SELECT to_jsonb(count(*)) FROM public.market_download_reminder_candidates(${REMINDER_KINDS}, 10, '{}')$q$);
    v_j := to_jsonb(ARRAY[pg_temp.try_sql('SELECT public.market_download_reminder_days_before()'),
                          pg_temp.try_sql($q$SELECT public.member_notification_texts_problem('{}'::jsonb)$q$)]);
    RESET ROLE;
    v_log := v_log || pg_temp.expect(v_r, 'OK 0', 'E0', '[service_role] 알림 설정 행이 없으면 고르기 함수는 0줄(오류 없음)');
    v_log := v_log || pg_temp.ensure((v_j ->> 0) LIKE 'ERR permission denied%' AND (v_j ->> 1) LIKE 'ERR permission denied%', 'E0',
      '[service_role] 내부용 함수 둘은 직접 부를 수 없다: ' || v_j::text);`)

// E1: 고르기·잡기·풀기 — 일수는 시행 값(7·7·7). 며칠 전 값은 1(시행 스크립트의 값과 같다). 모든 호출은 서비스 키 역할(route 가 부르는 꼴)
const E1 = isolatedCase('rh_e1', 'E1', `
    PERFORM pg_temp.remind_on(1);
    -- 가짜 주문: 마지막 날이 내일(v_o1)·모레(v_o2)·어제(v_o3, 이미 지남)·오늘(v_o4), 권리 없는 주문(v_o5)
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '6 days', 7, 7, 7);
    v_o2 := pg_temp.fake_order(v_a, 'subproduct', now() - interval '5 days', 7, 7, 7);
    v_o3 := pg_temp.fake_order(v_b, 'subproduct', now() - interval '8 days', 7, 7, 7);
    v_o4 := pg_temp.fake_order(v_a, 'subproduct', now() - interval '7 days', 7, 7, 7);
    v_o5 := pg_temp.fake_order(v_b, 'subproduct', now() - interval '6 days', 7, 7, 7);
    PERFORM pg_temp.active_ent(v_o1, 1); PERFORM pg_temp.active_ent(v_o2, 1); PERFORM pg_temp.active_ent(v_o3, 1); PERFORM pg_temp.active_ent(v_o4, 2);
    PERFORM pg_temp.fake_entitlement(v_o5);
    v_ids := format('ARRAY[%L, %L, %L, %L, %L]::uuid[]', v_o1, v_o2, v_o3, v_o4, v_o5);
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_expires_at = pg_temp.day_end(v_today + 1) AND (pg_temp.ord(v_o4)).download_expires_at = pg_temp.day_end(v_today)
      AND (pg_temp.ord(v_o3)).download_expires_at = pg_temp.day_end(v_today - 1) AND (pg_temp.ord(v_o2)).download_expires_at = pg_temp.day_end(v_today + 2), 'E1',
      '가짜 주문의 마지막 날: 내일·오늘·어제·모레');
    SET LOCAL ROLE service_role;
    v_r := pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf(REMINDER_KINDS, 50, '%s')})$q$, v_ids));
    v_j := to_jsonb(ARRAY[
      pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf("ARRAY['marketDownloadAfterExpiring']", 50, '%s')})$q$, v_ids)),
      pg_temp.try_json(format($q$SELECT to_jsonb((SELECT count(*) FROM public.market_download_reminder_candidates(${REMINDER_KINDS}, 1, '{}')))$q$)),
      pg_temp.try_json(format($q$SELECT to_jsonb((SELECT count(*) FROM public.market_download_reminder_candidates(${REMINDER_KINDS}, 0, '{}')))$q$))]);
    RESET ROLE;
    v_log := v_log || pg_temp.expect(v_r, format('OK "%s:marketDownloadHoldExpiring,%s:marketDownloadHoldExpiring"', v_o4, v_o1), 'E1',
      '[service_role] 고르기: 마지막 날이 오늘(하루 빠진 실행의 뒤늦은 알림)·내일인 주문만, 기한이 이른 것부터. 모레·이미 지난 기한·권리 없는 주문은 빠짐');
    v_log := v_log || pg_temp.ensure((v_j ->> 0) = 'OK ""' AND (v_j ->> 1) = 'OK 1' AND (v_j ->> 2) = 'OK 0', 'E1',
      '[service_role] 종류를 받은 뒤로만 주면 0줄, 한 번에 고르는 수 1 이면 1줄, 0 이면 0줄: ' || v_j::text);

    -- 환불 심사 중인 주문은 빠지고, 거부되면 기한이 늦춰져 창 밖으로 나간다(새 기한의 차례에 다시 고른다)
    v_q1 := pg_temp.fake_request(v_o1, now() - interval '1 hour');
    v_r := pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf(REMINDER_KINDS, 50, '%s')})$q$, v_ids));
    v_log := v_log || pg_temp.expect(v_r, format('OK "%s:marketDownloadHoldExpiring"', v_o4), 'E1', '환불 심사 중인 주문은 고르지 않는다');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.reject_sql(v_q1)), 'OK', 'E1', '환불 거부(TS 가 하는 UPDATE 꼴)');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_expires_at = pg_temp.deadline(now(), 7) AND (pg_temp.ord(v_o1)).download_reminded_expires_at IS NULL, 'E1',
      '거부 뒤 기한이 늦춰짐(거부된 날부터 7일) — 알린 기한은 그대로 비어 있어 새 기한의 차례에 고른다');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf(REMINDER_KINDS, 50, '%s')})$q$, v_ids)),
      format('OK "%s:marketDownloadHoldExpiring"', v_o4), 'E1', '늦춰진 주문은 아직 창 밖');

    -- 잡기: 고를 때 본 기한·종류가 그대로인 주문만, 한 번만. 28번 가드 트리거는 이 UPDATE 를 막지 않는다
    v_t := (pg_temp.ord(v_o4)).download_expires_at;
    SET LOCAL ROLE service_role;
    v_j := to_jsonb(ARRAY[
      pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(ARRAY[%L]::uuid[], 'marketDownloadAfterExpiring', %L)))$q$, v_o4, v_t)),
      pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(ARRAY[%L]::uuid[], 'marketDownloadHoldExpiring', %L)))$q$, v_o4, v_t + interval '1 day')),
      pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(%s, 'marketDownloadHoldExpiring', %L)))$q$, v_ids, v_t)),
      pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(%s, 'marketDownloadHoldExpiring', %L)))$q$, v_ids, v_t)),
      pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(ARRAY[%L]::uuid[], 'marketDownloadHoldExpiring', %L)))$q$, v_o3,
        pg_temp.day_end(v_today - 1)))]);
    RESET ROLE;
    v_log := v_log || pg_temp.ensure((v_j ->> 0) = 'OK []' AND (v_j ->> 1) = 'OK []' AND (v_j ->> 2) = format('OK ["%s"]', v_o4) AND (v_j ->> 3) = 'OK []' AND (v_j ->> 4) = 'OK []', 'E1',
      '[service_role] 잡기: 종류가 다르면 0, 기한이 다르면 0, 맞으면 그 주문만(기한이 다른 주문은 함께 넘겨도 안 잡힘), 두 번째는 0, 이미 지난 기한은 0');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o4)).download_reminded_expires_at = v_t AND (pg_temp.ord(v_o4)).download_expires_at = v_t
      AND (pg_temp.ord(v_o2)).download_reminded_expires_at IS NULL, 'E1', '잡은 주문에만 알린 기한이 적히고 기한은 그대로');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf(REMINDER_KINDS, 50, '%s')})$q$, v_ids)), 'OK ""', 'E1',
      '잡은 주문은 다시 고르지 않는다(같은 기한에 두 번 보내지 않는다)');
    -- 풀기: 잡은 기한 그대로일 때만
    SET LOCAL ROLE service_role;
    v_j := to_jsonb(ARRAY[
      pg_temp.try_json(format($q$SELECT to_jsonb(public.release_market_download_reminders(ARRAY[%L]::uuid[], %L))$q$, v_o4, v_t + interval '1 day')),
      pg_temp.try_json(format($q$SELECT to_jsonb(public.release_market_download_reminders(%s, %L))$q$, v_ids, v_t)),
      pg_temp.try_json(format($q$SELECT to_jsonb(public.release_market_download_reminders(%s, %L))$q$, v_ids, v_t))]);
    RESET ROLE;
    v_log := v_log || pg_temp.ensure((v_j ->> 0) = 'OK 0' AND (v_j ->> 1) = 'OK 1' AND (v_j ->> 2) = 'OK 0', 'E1', '[service_role] 풀기: 기한이 다르면 0, 맞으면 1, 두 번째는 0');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf(REMINDER_KINDS, 50, '%s')})$q$, v_ids)),
      format('OK "%s:marketDownloadHoldExpiring"', v_o4), 'E1', '푼 주문은 다시 고른다(보내지 못한 알림의 다음 차례)');

    -- 기한이 바뀌면 새 기한에 다시 한 번: 받기 전 알림을 보낸 패키지 주문(받은 뒤 일수 1 — 시험용 값)을 처음 받으면 기한이 내일로 다시 찍힌다
    v_o2 := pg_temp.fake_order(v_b, 'bundle', now() - interval '7 days', 7, 7, 1);
    v_e1 := pg_temp.active_ent(v_o2, 2);
    v_t := (pg_temp.ord(v_o2)).download_expires_at;
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(ARRAY[%L]::uuid[], 'marketDownloadHoldExpiring', %L)))$q$, v_o2, v_t)),
      format('OK ["%s"]', v_o2), 'E1', '받기 전 알림을 잡음(마지막 날 오늘)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o2, v_e1, now())), 'OK', 'E1', '그 뒤 처음 받음');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o2)).download_expires_at = pg_temp.deadline(now(), 1) AND (pg_temp.ord(v_o2)).download_reminded_expires_at = v_t, 'E1',
      '기한이 받은 날 기준으로 다시 찍히고 알린 기한은 옛 기한 그대로');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf(REMINDER_KINDS, 50, 'ARRAY[%L]::uuid[]')})$q$, v_o2)),
      format('OK "%s:marketDownloadAfterExpiring"', v_o2), 'E1', '새 기한으로 다시 고른다(받은 뒤 알림 — 남은 파일 판정은 route 몫)');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(ARRAY[%L]::uuid[], 'marketDownloadHoldExpiring', %L)))$q$, v_o2,
      (pg_temp.ord(v_o2)).download_expires_at)), 'OK []', 'E1', '고른 뒤 처음 받아 종류가 바뀐 주문은 옛 종류로 잡히지 않는다');
    -- 받은 뒤: 고르기 함수는 받은 뒤 주문을 기한으로만 고른다(아직 받지 않은 파일이 남았는지는 route 가 파일 단위로 판정한다 — 계획 11-4).
    --   route 가 '다 받음'으로 판정해 넘긴 주문(p_skip_order_ids)은 빼고, 알린 기한은 적지 않는다
    v_o3 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '7 days', 7, 7, 1);
    v_e2 := pg_temp.active_ent(v_o3, 2);
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o3, v_e2, now())), 'OK', 'E1', '개별 자료 주문을 처음 받음');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o3)).download_expires_at = pg_temp.deadline(now(), 1), 'E1', '그 주문의 마지막 날은 내일(창 안)');
    SET LOCAL ROLE service_role;
    v_j := to_jsonb(ARRAY[
      pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf(REMINDER_KINDS, 50, 'ARRAY[%L]::uuid[]')})$q$, v_o3)),
      pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf(REMINDER_KINDS, 50, 'ARRAY[%L]::uuid[]', 'ARRAY[%L]::uuid[]')})$q$, v_o3, v_o3)),
      pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf(REMINDER_KINDS, 50, 'ARRAY[%L]::uuid[]', 'NULL')})$q$, v_o3))]);
    RESET ROLE;
    v_log := v_log || pg_temp.ensure((v_j ->> 0) = format('OK "%s:marketDownloadAfterExpiring"', v_o3) AND (v_j ->> 1) = 'OK ""'
      AND (v_j ->> 2) = format('OK "%s:marketDownloadAfterExpiring"', v_o3) AND (pg_temp.ord(v_o3)).download_reminded_expires_at IS NULL, 'E1',
      '[service_role] 받은 뒤 주문은 고르고, 넘겨받은 주문은 빼며(NULL 은 빈 목록), 알린 기한은 비어 있다: ' || v_j::text);
    -- 기한 없는 주문(시행 전 구매)
    v_o5 := pg_temp.fake_order(v_a, 'subproduct', now() - interval '6 days', 30, NULL, NULL);
    PERFORM pg_temp.active_ent(v_o5, 3);
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf(REMINDER_KINDS, 50, 'ARRAY[%L]::uuid[]')})$q$, v_o5)), 'OK ""', 'E1',
      '기한 없는 주문은 고르지 않는다');
    -- 며칠 전 값을 지우면(끄기) 아무것도 고르지 않는다. 값이 틀려도 같다
    UPDATE public.system_settings SET value = '{"daysBefore": 0}' WHERE key = 'market_download_reminder';
    v_log := v_log || pg_temp.ensure(public.market_download_reminder_days_before() IS NULL
      AND (SELECT count(*) FROM public.market_download_reminder_candidates(${REMINDER_KINDS}, 50, '{}')) = 0, 'E1', '며칠 전 값이 틀리면(0) 아무것도 고르지 않는다');
    DELETE FROM public.system_settings WHERE key = 'market_download_reminder';
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.market_download_reminder_candidates(${REMINDER_KINDS}, 50, '{}')) = 0, 'E1', '설정 행이 없으면 아무것도 고르지 않는다');`)

// E2: 예약 실행·시행/끄기 스크립트의 알림 블록·down 사전 검사 → down → 다시 적용
const E2 = isolatedCase('rh_e2', 'E2', `
    v_p := pg_temp.texts();
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_on')), 'ERR B28_REMINDER_ON: download period is not on', 'E2', '기간이 켜져 있지 않으면 알림 블록은 멈춤');
    PERFORM pg_temp.set_policy(pg_temp.policy_on('7', '7'));
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_on')), 'ERR B28_REMINDER_ON: cron job market-download-reminder-daily is not scheduled', 'E2',
      '예약 실행이 걸려 있지 않으면 멈춤(알림 없이 시행되지 않는다)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_cron')), 'OK', 'E2', '예약 실행 마이그레이션(20261228110000)');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM cron.job j WHERE j.jobname = 'market-download-reminder-daily' AND j.active
      AND j.command LIKE '%/api/cron/market/download-reminders%' AND j.command LIKE '%payment_reconcile_cron_secret%') = 1, 'E2',
      '작업 1건: ' || (SELECT j.schedule FROM cron.job j WHERE j.jobname = 'market-download-reminder-daily'));
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_cron')), 'OK', 'E2', '다시 걸어도 1건');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM cron.job j WHERE j.jobname = 'market-download-reminder-daily') = 1, 'E2', '작업은 여전히 1건');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_on')), 'OK', 'E2', '시행 스크립트의 알림 블록');
    v_p1 := pg_temp.texts();
    v_log := v_log || pg_temp.ensure(public.market_download_reminder_days_before() = 1 AND (v_p1 -> 'kinds') ?& ${REMINDER_KINDS}
      AND public.member_notification_texts_problem(v_p1) IS NULL AND (v_p1 ->> 'revision')::integer = (v_p ->> 'revision')::integer + 1
      AND ((v_p1 -> 'kinds') - ${REMINDER_KINDS}) = (v_p -> 'kinds') AND (v_p1 - 'kinds' - 'revision') = (v_p - 'kinds' - 'revision'), 'E2',
      '며칠 전 값 1, 알림 글 두 종류가 들어가고 다른 글은 그대로, revision +1');
    v_log := v_log || pg_temp.ensure(strpos(v_p1 #>> '{kinds,marketDownloadHoldExpiring,message}', '{기한}') > 0 AND strpos(v_p1 #>> '{kinds,marketDownloadAfterExpiring,message}', '{기한}') > 0
      AND (v_p1 #> '{kinds,marketDownloadHoldExpiring,enabled}') = 'true' AND (v_p1 #> '{kinds,marketDownloadAfterExpiring,enabled}') = 'true', 'E2', '두 글 모두 켜져 있고 {기한} 자리가 있다');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.admin_audit_log WHERE action = 'member_notification_texts_update' AND details ->> 'bundle' = 'bundle28_reminder_on'
      AND jsonb_array_length(details -> 'changes') = 6) = 1, 'E2', '작업 기록 1건(바뀐 칸 6개)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_on')), 'ERR B28_REMINDER_ON: market_download_reminder setting row already exists', 'E2', '두 번째 켜기는 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_down')), 'ERR DOWN PRECHECK: download reminder kinds are still in member_notification_texts', 'E2',
      '알림 글이 남아 있으면 알림 틀 down 은 멈춤');
    -- 켠 상태에서 고르기: 마지막 날이 내일인 가짜 주문
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '6 days', 7, 7, 7);
    PERFORM pg_temp.active_ent(v_o1, 1);
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf(REMINDER_KINDS, 50, 'ARRAY[%L]::uuid[]')})$q$, v_o1)),
      format('OK "%s:marketDownloadHoldExpiring"', v_o1), 'E2', '스크립트가 넣은 값으로 고르기가 돈다');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_off')), 'OK', 'E2', '끄기 스크립트의 알림 블록');
    v_p2 := pg_temp.texts();
    v_log := v_log || pg_temp.ensure(public.market_download_reminder_days_before() IS NULL AND NOT (v_p2 -> 'kinds') ?| ${REMINDER_KINDS}
      AND public.member_notification_texts_problem(v_p2) IS NULL AND (v_p2 - 'revision') = (v_p - 'revision')
      AND (v_p2 ->> 'revision')::integer = (v_p ->> 'revision')::integer + 2, 'E2', '끈 뒤: 설정 행·알림 글 두 종류가 없고 나머지는 켜기 전과 같다(revision 만 +2)');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb(${candidatesOf(REMINDER_KINDS, 50, 'ARRAY[%L]::uuid[]')})$q$, v_o1)), 'OK ""', 'E2',
      '끈 뒤에는 기한이 찍힌 주문이 있어도 고르지 않는다(보내지 않는다)');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.admin_audit_log WHERE action = 'member_notification_texts_update' AND details ->> 'bundle' = 'bundle28_reminder_off'
      AND details #>> '{changes,0,before}' IS NOT NULL) = 1, 'E2', '작업 기록 1건(지운 글이 남는다)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_off')), 'OK', 'E2', '켜져 있지 않을 때의 끄기는 아무것도 하지 않고 지나감');
    v_log := v_log || pg_temp.ensure(pg_temp.texts() = v_p2, 'E2', '두 번째 끄기는 아무것도 바꾸지 않음');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_down')), 'ERR DOWN PRECHECK: cron job market-download-reminder-daily still exists', 'E2',
      '예약 실행이 남아 있으면 알림 틀 down 은 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_cron_down')), 'OK', 'E2', '예약 실행 되돌리기');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM cron.job j WHERE j.jobname = 'market-download-reminder-daily') = 0, 'E2', '작업 0건');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_down')), 'OK', 'E2', '알림 틀 down');
    v_log := v_log || pg_temp.ensure(pg_temp.md5_of('public.member_notification_texts_problem(jsonb)') = 'a4da56aadb20f668d99e5bf3121ad0e1'
      AND pg_temp.md5_of('public.market_download_reminder_candidates(text[],integer,uuid[])') = 'missing'
      AND public.member_notification_texts_problem(pg_temp.texts()) IS NULL
      AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'market_purchase_orders' AND column_name = 'download_reminded_expires_at'), 'E2',
      '알림 문구 검사가 16번 값으로 돌아가고 새 함수는 지워지며 열은 남는다');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_down')), 'ERR DOWN PRECHECK', 'E2', '두 번째 down 은 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder')), 'OK', 'E2', 'down 뒤 다시 적용(VERIFY 통과)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder')), 'OK', 'E2', '적용된 채 다시 적용해도 멈추지 않음');`)

const REMINDER_LEFTOVER = isolatedCase('rh_leftover_reminder', 'Z', `
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM public.system_settings WHERE key = 'market_download_reminder')
      AND md5(pg_temp.texts()::text) = pg_temp.ctx('texts_before')
      AND (SELECT count(*) FROM cron.job j WHERE j.jobname = 'market-download-reminder-daily') = 0
      AND (SELECT count(*) FROM public.market_purchase_orders WHERE download_reminded_expires_at IS NOT NULL) = 0, 'Z',
      '알림 설정 행·알림 문구·예약 실행·알린 기한은 경우 밖에서 바뀌지 않음(ROLLBACK 전)');`)

export const REMINDER_FILE = 'e_reminder.sql'
function buildReminderFile() {
  const reminderCopy = timeoutCopy(SOURCES.reminderMigration, 'reminder migration')
  const content = prelude({
    title: 'E — 기한 하루 전 알림: 적용 직후(E0)·고르기·잡기·풀기(E1)·예약 실행·스크립트의 알림 블록·down(E2)',
    when: '결제가 한가한 시간에(28번 본 마이그레이션과 알림 틀을 함께 적용해 주문·동의 기록 표를 ROLLBACK 까지 잠근다 — 한 호출 10초 제한). 이력 표는 쓰지 않는다.',
  }) + `SELECT pg_temp.ctx_set('src_reminder', ${dollar('rh_src_reminder', reminderCopy)});
SELECT pg_temp.ctx_set('src_reminder_down', ${dollar('rh_src_reminder_down', timeoutCopy(SOURCES.reminderDown, 'reminder down'))});
SELECT pg_temp.ctx_set('src_cron', ${dollar('rh_src_cron', timeoutCopy(SOURCES.reminderCron, 'reminder cron'))});
SELECT pg_temp.ctx_set('src_cron_down', ${dollar('rh_src_cron_down', timeoutCopy(SOURCES.reminderCronDown, 'reminder cron down'))});
SELECT pg_temp.ctx_set('src_reminder_on', ${dollar('rh_src_reminder_on', extractDoBlock(read(SOURCES.periodsOn), REMINDER_SCRIPT_TAGS.reminderOn, 'reminder on'))});
SELECT pg_temp.ctx_set('src_reminder_off', ${dollar('rh_src_reminder_off', extractDoBlock(read(SOURCES.periodsOff), REMINDER_SCRIPT_TAGS.reminderOff, 'reminder off'))});
` + BEFORE_APPLY + APPLY_HEAD + migrationCopy() + `
-- ===== 알림 틀 마이그레이션(20261228101000 — 원본 그대로, 시간 제한 두 줄만 리허설 값) =====
` + reminderCopy + '\n' + SETUP + REMINDER_SETUP + E0 + E1 + E2 + LEFTOVER + REMINDER_LEFTOVER + FOOT
  if (/^\s*COMMIT\s*;/m.test(content)) throw new Error(`${REMINDER_FILE} contains a COMMIT statement`)
  if (!content.trimEnd().endsWith('ROLLBACK;')) throw new Error(`${REMINDER_FILE} must end with ROLLBACK`)
  return content
}

// ── F: 약관 즉시 개정(계획 16-1·16-2 의 9·16-5 의 3·4) — 스크립트 A → 시행 스크립트(두 블록)를 한 거래에서 실제 파일 그대로 돌리고 판정한 뒤 ROLLBACK ─────
// 28번 DB 는 운영에 이미 적용돼 있어 마이그레이션 사본을 싣지 않는다(공통 머리의 사본 줄도 싣지 않는다). 싣는 블록은 셋이다:
//   A 의 $bundle28_terms_immediate$, 시행 스크립트의 $bundle28_periods_on$·$bundle28_reminder_on$. 실행 직전 채움 상수만 바꿔 넣는다.
// 시행일 상수는 고정 날짜가 아니라 실행하는 한국 날짜를 내는 식으로 바꿔 넣는다(날짜가 바뀌어도 파일이 낡지 않고, 자정을 넘겨 돌려도 멈추지 않는다).
// 표 잠금은 없다(행 단위). 다만 save_signup_consent_item 의 배타 잠금 때문에 ROLLBACK 까지 회원의 동의 제출이 잠깐 기다릴 수 있다.
export const TERMS_SCRIPT_TAG = 'bundle28_terms_immediate'
// A 의 '실행 직전 채움' 줄(c_mode 는 SCRIPT_LINES.mode 와 같은 줄이다). 준비·시행·끄기·일괄 연장 스크립트의 줄 목록(SCRIPT_LINES)과 따로 둔다.
export const TERMS_SCRIPT_LINES = {
  effectiveDate: 'c_effective_date constant date := NULL;',
  ownerInstruction: 'c_owner_instruction constant text := NULL;',
}
// 시행 값(7·7·7)의 자료 동의 지문 — TS 고정 벡터(tests/bundle28-download-period-db-contract.test.mjs 의 fingerprintOf 단언)와 같은 값이어야 한다(계약 시험이 대조한다)
export const LAUNCH_FINGERPRINT = '48fdcb09ae00c7f16b46361ffe332154bd19a4c31a1e8a5172d550122979a9f1'
export const TERMS_FILE = 'f_terms_immediate.sql'
const TERMS_PAIRS = `${sqlString(SCRIPT_LINES.mode)}, 'c_mode constant text := ''apply'';', `
  + `${sqlString(TERMS_SCRIPT_LINES.effectiveDate)}, 'c_effective_date constant date := (now() AT TIME ZONE ''Asia/Seoul'')::date;', `
  + `${sqlString(TERMS_SCRIPT_LINES.ownerInstruction)}, 'c_owner_instruction constant text := ''rh28 리허설 — 대표 지시 원문 자리'';'`
// 회원·설정의 '흔적' 묶음: 경우 밖에서 이 값이 바뀌지 않아야 한다(사본 표의 일련번호가 건너뛴 것은 흔적으로 세지 않는다 — 시퀀스는 ROLLBACK 으로 돌아가지 않는다)
const TERMS_STATE = `concat_ws('|',
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'site_footer_content'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'market_purchase_policy'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'pricing_page_content'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'member_suspension_policy'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'signup_consent_texts'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'member_notification_texts'),
      (SELECT count(*) FROM public.system_settings WHERE key = 'market_download_reminder'),
      (SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) FROM public.signup_consent_items i),
      (SELECT count(*) FROM public.signup_consent_item_versions),
      (SELECT count(*) FROM public.policy_document_snapshots),
      (SELECT md5(string_agg(t.id::text || t.revision || md5(t.body), ',' ORDER BY t.id)) FROM public.support_reply_templates t),
      (SELECT md5(string_agg(o.id::text || coalesce(o.refund_period_days, 0) || coalesce(o.download_hold_days, 0) || coalesce(o.download_after_days, 0)
              || coalesce(o.download_expires_at::text, '-'), ',' ORDER BY o.id)) FROM public.market_purchase_orders o),
      (SELECT count(*) FROM public.market_purchase_notice_acks),
      (SELECT count(*) FROM public.admin_audit_log))`
const TERMS_SETUP = `
-- ===== F: 시행 전 상태 확인과 경우 밖 값(경우가 끝난 뒤 대조) =====
DO $rh_setup_terms$
BEGIN
  IF EXISTS (SELECT 1 FROM public.system_settings WHERE key = 'market_download_reminder') THEN
    RAISE EXCEPTION 'RH FAIL [setup] 이 리허설은 알림을 켜기 전(설정 행 없음) 상태에서 돌린다';
  END IF;
  IF (SELECT version FROM public.signup_consent_items WHERE key = 'terms') IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'RH FAIL [setup] 이 리허설은 약관 즉시 개정 전(terms 1판) 상태에서 돌린다';
  END IF;
  PERFORM pg_temp.ctx_set('terms_state', ${TERMS_STATE});
  INSERT INTO _rh_log (test, msg) VALUES ('setup', '약관 즉시 개정 전(terms 1판)·알림 설정 행 없음 확인');
END
$rh_setup_terms$;
`
// F1: A 없이 멈춤 → A(상수 검사·실행·두 번째 실행 멈춤) → 시행 스크립트 두 블록 → 판정(새 지문·세 숫자·새 주문·옛 주문·재동의·알림·변경 안내의 일수)
const F1 = isolatedCase('rh_f1', 'F1', `
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_on'), ${ON_PAIRS}), 'ERR B28_PERIODS_ON: service terms do not contain the download period clause yet', 'F1',
      'A 없이는 시행 스크립트가 멈춤(이용약관에 조항 없음)');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_terms'), ${sqlString(SCRIPT_LINES.mode)}, 'c_mode constant text := ''apply'';',
      ${sqlString(TERMS_SCRIPT_LINES.effectiveDate)}, 'c_effective_date constant date := (now() AT TIME ZONE ''Asia/Seoul'')::date - 1;',
      ${sqlString(TERMS_SCRIPT_LINES.ownerInstruction)}, 'c_owner_instruction constant text := ''rh28'';'), 'ERR B28_TERMS_NOW: c_effective_date', 'F1',
      'A: 시행일이 실행하는 한국 날짜와 다르면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_terms'), ${sqlString(SCRIPT_LINES.mode)}, 'c_mode constant text := ''apply'';',
      ${sqlString(TERMS_SCRIPT_LINES.effectiveDate)}, 'c_effective_date constant date := (now() AT TIME ZONE ''Asia/Seoul'')::date;'),
      'ERR B28_TERMS_NOW: c_owner_instruction is empty', 'F1', 'A: 대표 지시 원문이 없으면 멈춤');
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '1 day', v_days, NULL, NULL);   -- 시행 전 주문(환불 기간 = 지금 설정)
    v_fp0 := pg_temp.fp(pg_temp.policy());
    v_ids := (SELECT md5(string_agg(o.id::text || o.refund_period_days || coalesce(o.download_expires_at::text, '-'), ',' ORDER BY o.id))
                FROM public.market_purchase_orders o WHERE o.idempotency_key IS NULL OR o.idempotency_key NOT LIKE 'rh28-%');
    v_n := public.consent_eligible_member_count();
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_terms'), ${TERMS_PAIRS}), 'OK', 'F1', '스크립트 A 실행(VERIFY 통과)');
    v_r := (SELECT md5(value #>> '{policyDocuments,serviceTerms,content}') || ' / ' || md5(value #>> '{policyDocuments,refundPolicy,content}')
              FROM public.system_settings WHERE key = 'site_footer_content');
    v_log := v_log || ('A 뒤 새 문서 md5(이용약관 / 환불정책 — 같은 날 실제 실행의 확인 조회와 대조): ' || v_r);
    v_log := v_log || pg_temp.ensure((SELECT version FROM public.signup_consent_items WHERE key = 'terms') = 2
      AND (SELECT count(*) FROM public.profiles p JOIN auth.users u ON u.id = p.id
            WHERE NOT public.is_internal_admin_account(u.email) AND p.withdrawn_at IS NULL
              AND ((p.provider = 'kakao' AND p.signup_completed IS TRUE) OR (p.provider IS DISTINCT FROM 'kakao' AND u.email_confirmed_at IS NOT NULL))
              AND EXISTS (SELECT 1 FROM public.consent_missing_required(p.id, '[]'::jsonb))) = v_n, 'F1',
      'terms 2판, 재동의 대상 수 = 동의 대상 회원 수(' || v_n || '명)');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_terms'), ${TERMS_PAIRS}), 'ERR B28_TERMS_NOW: policy documents changed', 'F1', 'A 를 두 번 돌리면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_on'), ${ON_PAIRS}), 'OK', 'F1', '시행 스크립트(기간 켜기 블록)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_on')), 'OK', 'F1', '시행 스크립트(알림 블록)');
    v_p1 := pg_temp.policy();
    v_fp1 := pg_temp.fp(v_p1);
    v_log := v_log || pg_temp.ensure(v_p1 -> 'downloadHoldDays' = '7' AND v_p1 -> 'downloadAfterDays' = '7' AND v_p1 -> 'refundDays' = '7'
      AND v_fp1 = ${sqlString(LAUNCH_FINGERPRINT)}, 'F1', '세 숫자 7·7·7, 새 지문 = TS 고정 벡터의 지문: ' || coalesce(v_fp1, 'NULL'));
    v_p2 := (SELECT details FROM public.admin_audit_log WHERE action = 'site_footer_save' AND details ->> 'bundle' = ${sqlString(TERMS_SCRIPT_TAG)} ORDER BY created_at DESC LIMIT 1);
    v_log := v_log || pg_temp.ensure((v_p2 -> 'download_hold_days') = (v_p1 -> 'downloadHoldDays') AND (v_p2 -> 'download_after_days') = (v_p1 -> 'downloadAfterDays')
      AND (v_p2 -> 'refund_days_after') = (v_p1 -> 'refundDays') AND (v_p2 ->> 'refund_days_before')::integer = v_days
      AND v_p2 ->> 'lawyer_review' = '변호사 확인 없음' AND strpos(v_p2 ->> 'advance_notice', '사전 고지 없음') = 1, 'F1',
      '변경 안내에 적은 일수(작업 기록) = 시행 스크립트가 넣은 세 숫자, 옛 환불 일수 = 시행 전 설정, 기록에 사전 고지 없음·변호사 확인 없음');
    v_log := v_log || pg_temp.ensure(public.market_download_reminder_days_before() = 1
      AND ((SELECT value FROM public.system_settings WHERE key = 'member_notification_texts') -> 'kinds') ?& ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 'F1',
      '알림 설정 행(하루 전)과 알림 글 두 종류');
    -- 열어 둔 장바구니(옛 지문)는 다시 동의, 새 동의로 만든 주문은 7·7·7 과 기한이 찍힌다
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_a, gen_random_uuid(), v_fp0, NULL), 'NOTICE_CHANGED', 'F1', '시행 전 지문으로 결제하면 NOTICE_CHANGED');
    v_key := gen_random_uuid();
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_a, v_key, v_fp1, NULL), 'OK', 'F1', '새 지문으로 동의 기록');
    INSERT INTO public.market_checkout_batches (id, user_id, mode, idempotency_key, request_payload, total_credits, result_payload)
    VALUES (gen_random_uuid(), v_a, 'cart', v_key, '{}'::jsonb, 10, '{}'::jsonb) RETURNING id INTO v_o5;
    INSERT INTO public.market_purchase_orders (workspace_subject, user_id, item_id, purchase_type, idempotency_key, checkout_batch_id)
    VALUES (pg_temp.ctx('subject'), v_a, pg_temp.uid('item'), 'subproduct', 'rh28-' || v_key::text, v_o5) RETURNING id INTO v_o2;
    v_o := pg_temp.ord(v_o2);
    v_log := v_log || pg_temp.ensure(v_o.refund_period_days = 7 AND v_o.download_hold_days = 7 AND v_o.download_after_days = 7
      AND v_o.download_expires_at = pg_temp.deadline(v_o.created_at, 7)
      AND v_o.download_expires_at = public.market_refund_deadline(v_o.created_at, v_o.refund_period_days), 'F1',
      '시행 뒤 동의 → 새 주문에 7·7·7 과 기한(구매일 + 보관 일수 = 환불 마감과 같은 시각)');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).refund_period_days = v_days AND (pg_temp.ord(v_o1)).download_expires_at IS NULL
      AND (SELECT md5(string_agg(o.id::text || o.refund_period_days || coalesce(o.download_expires_at::text, '-'), ',' ORDER BY o.id))
             FROM public.market_purchase_orders o WHERE o.idempotency_key IS NULL OR o.idempotency_key NOT LIKE 'rh28-%') IS NOT DISTINCT FROM v_ids, 'F1',
      '이미 있는 주문은 그대로(환불 기간·기한 없음 — 주문에 고정된 값)');`)
const TERMS_LEFTOVER = isolatedCase('rh_leftover_terms', 'Z', `
    v_log := v_log || pg_temp.ensure((${TERMS_STATE}) IS NOT DISTINCT FROM pg_temp.ctx('terms_state')
      AND (SELECT count(*) FROM public.market_purchase_orders WHERE idempotency_key LIKE 'rh28-%') = 0, 'Z',
      '문서·설정·동의 항목·판 원문·사본 수·템플릿·주문·동의 기록·작업 기록은 경우 밖에서 바뀌지 않음(ROLLBACK 전, 사본 일련번호는 세지 않음)');`)
function buildTermsFile() {
  const source = read(SOURCES.termsImmediate)
  const block = extractDoBlock(source, TERMS_SCRIPT_TAG, 'terms immediate')
  for (const [key, line] of Object.entries(TERMS_SCRIPT_LINES)) {
    if (block.split(line).length !== 2) throw new Error(`terms immediate: ${key} line not found once`)
  }
  if (block.split(SCRIPT_LINES.mode).length !== 2) throw new Error('terms immediate: mode line not found once')
  if (!/\n\$bundle28_terms_immediate\$;\n\nCOMMIT;\n/.test(source)) throw new Error('terms immediate: COMMIT must follow the DO block (outside it)')
  const content = preludeHead({
    title: 'F — 약관 즉시 개정(스크립트 A) → 시행 스크립트(기간 켜기·알림 블록)를 한 거래에서 실행하고 판정(F1)',
    when: '시행 당일, 스크립트 A 를 실행하기 전에(약관 즉시 개정 전·알림을 켜기 전 상태). 표 잠금은 없지만 ROLLBACK 까지 동의 제출이 잠깐 기다릴 수 있다 — 한 호출 10초 제한. 이력 표는 쓰지 않는다.',
  }) + PRELUDE_HELPERS + `SELECT pg_temp.ctx_set('src_terms', ${dollar('rh_src_terms', block)});
SELECT pg_temp.ctx_set('src_on', ${dollar('rh_src_on', extractDoBlock(read(SOURCES.periodsOn), SCRIPT_TAGS.periodsOn, 'periods on'))});
SELECT pg_temp.ctx_set('src_reminder_on', ${dollar('rh_src_reminder_on', extractDoBlock(read(SOURCES.periodsOn), REMINDER_SCRIPT_TAGS.reminderOn, 'reminder on'))});
` + SETUP + TERMS_SETUP + F1 + TERMS_LEFTOVER + FOOT
  if (/^\s*COMMIT\s*;/m.test(content)) throw new Error(`${TERMS_FILE} contains a COMMIT statement`)
  if (!content.trimEnd().endsWith('ROLLBACK;')) throw new Error(`${TERMS_FILE} must end with ROLLBACK`)
  return content
}

export const FILES = {
  'a_apply_roles.sql': { title: 'A — 적용 직후 상태(A0)·서비스 키 역할 항목(A1)·down → 다시 적용(AD)', cases: [A0, A1, AD] },
  'b_orders_downloads.sql': { title: 'B — TS 고정 벡터 지문(FX)·지문(B1)·주문 생성(B2)·옛 키 다시 쓰기(B3)·처음 받기(B4)·가드(B5)', cases: [FX, B1, B2, B3, B4, B5] },
  'c_refunds_extend.sql': { title: 'C — 환불 기간(C1)·거부 뒤 연장(C2)·기한 다시 열기(C3)·권한 함수(C4)', cases: [C1, C2, C3, C4] },
  'd_scripts_down.sql': { title: 'D — 준비(D1)·시행·끄기·down 사전 검사(D2·D3)·일괄 연장(D4)', cases: [D1, D2, D3, D4] },
}

export function buildRehearsalFiles() {
  const files = {}
  for (const [name, { title, cases }] of Object.entries(FILES)) {
    const content = prelude({
      title,
      when: '결제가 한가한 시간에 한 파일씩(주문·동의 기록 표를 ROLLBACK 까지 잠근다 — 한 호출 10초 제한). 이력 표는 쓰지 않는다.',
    }) + BEFORE_APPLY + APPLY_HEAD + migrationCopy() + '\n' + SETUP + cases.join('') + LEFTOVER + FOOT
    if (/^\s*COMMIT\s*;/m.test(content)) throw new Error(`${name} contains a COMMIT statement`)
    if (!content.trimEnd().endsWith('ROLLBACK;')) throw new Error(`${name} must end with ROLLBACK`)
    files[name] = content
  }
  // 팝업 한도(먼저 가는 작은 마이그레이션): 28번 본 마이그레이션 없이 그 파일만 적용한다(표 잠금 없음)
  const popup = prelude({
    title: 'P — 공지 팝업 본문 한도 올리기(20261224100000)와 down',
    when: '낮에 돌려도 된다(함수 교체뿐, 표 잠금 없음). 28번 본 마이그레이션은 적용하지 않는다. 이력 표는 쓰지 않는다.',
  }) + `
SELECT pg_temp.ctx_set('owner', (SELECT p.id::text FROM public.profiles p WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND p.withdrawn_at IS NULL ORDER BY p.id LIMIT 1));
SELECT pg_temp.ctx_set('U', pg_temp.ctx('owner'));
SELECT pg_temp.ctx_set('A', pg_temp.ctx('owner'));
SELECT pg_temp.ctx_set('B', pg_temp.ctx('owner'));
-- ===== 팝업 한도 마이그레이션(원본 그대로) =====
` + read(SOURCES.popupMigration) + '\n' + P1 + FOOT
  if (/^\s*COMMIT\s*;/m.test(popup)) throw new Error('p_popup_limit.sql contains a COMMIT statement')
  files['p_popup_limit.sql'] = popup
  // 기한 하루 전 알림: 28번 본 마이그레이션 위에 알림 틀을 적용한다
  files[REMINDER_FILE] = buildReminderFile()
  // 약관 즉시 개정: 마이그레이션 사본 없이 스크립트 A 와 시행 스크립트 두 블록만
  files[TERMS_FILE] = buildTermsFile()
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
