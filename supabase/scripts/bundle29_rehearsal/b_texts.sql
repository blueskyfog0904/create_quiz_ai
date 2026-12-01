-- 29번 묶음 리허설: B — 문구 스크립트 멈춤 조건(B1)·실행과 판정·되돌리기 블록(B2)
-- 생성 파일(손으로 고치지 않는다): node supabase/scripts/bundle29_rehearsal/generate.mjs 가 원본에서 만든다.
-- 실행: supabase db query --remote --yes -o json --file supabase/scripts/bundle29_rehearsal/<이 파일> (COMMIT 없음, 마지막 SELECT 가 결과)
-- 언제: 코드 push 전(실행용 사본을 준비할 때), 결제가 한가한 시간에(B1 이 거래 안에서 29번 down 을 돌려 보므로 결제 표 다섯 개를 ROLLBACK 까지 잠근다 — 한 호출 10초 제한). 이력 표는 쓰지 않는다.
BEGIN;
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';
SET LOCAL transaction_timeout = '10s';
CREATE TEMP TABLE _rh_log (n serial PRIMARY KEY, test text NOT NULL, msg text NOT NULL, payload jsonb) ON COMMIT DROP;
CREATE TEMP TABLE _rh_ctx (k text PRIMARY KEY, v text) ON COMMIT DROP;
GRANT ALL ON _rh_log, _rh_ctx TO PUBLIC;
GRANT USAGE ON SEQUENCE _rh_log_n_seq TO PUBLIC;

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
  SELECT (SELECT string_agg(c.conname || ' ' || coalesce(substring(pg_get_constraintdef(c.oid) from '<= ([0-9]+)\)'), '?') || ' ' || c.convalidated, ', ' ORDER BY c.conname)
            FROM pg_constraint c WHERE c.contype = 'c' AND c.conname IN ('refund_requests_refund_amount_check', 'payment_orders_expected_amount_check',
              'payment_provider_transactions_paid_amount_check', 'payment_provider_transactions_partial_cancel_amount_check', 'payment_history_amount_charge_limit',
              'pricing_plans_price_charge_limit'))
      || ' | ' || pg_temp.md5_of('public.prepare_payment_order(uuid,uuid,text,uuid,text,text,integer,integer,text,text,text,text,text,timestamp with time zone,integer,integer,text,text)') || ' ' || pg_temp.md5_of('public.complete_manual_point_charge_refund(uuid,uuid,text,text,integer,integer)')
$f$;
CREATE FUNCTION pg_temp.state_new() RETURNS text LANGUAGE sql AS $f$
  SELECT 'payment_history_amount_charge_limit 300000 true, payment_orders_expected_amount_check 300000 true, payment_provider_transactions_paid_amount_check 300000 true, '
      || 'payment_provider_transactions_partial_cancel_amount_check 300000 true, pricing_plans_price_charge_limit 300000 false, refund_requests_refund_amount_check 300000 true | '
      || 'da88120a29d627b4777bf038beb97eb9 cb3000ac1d369700ba46b23dd97e56a3'
$f$;
CREATE FUNCTION pg_temp.state_old() RETURNS text LANGUAGE sql AS $f$
  SELECT 'payment_history_amount_charge_limit 100000 true, payment_orders_expected_amount_check 100000 true, payment_provider_transactions_paid_amount_check 100000 true, '
      || 'payment_provider_transactions_partial_cancel_amount_check 100000 true, pricing_plans_price_charge_limit 100000 false, refund_requests_refund_amount_check 100000 true | '
      || '93e0bd5e41969f66f296f4353f3feeb9 97967251a6478441c18e748ba322a00c'
$f$;
-- 가짜 요금제(표지: 이름)
CREATE FUNCTION pg_temp.fake_plan(p_price integer, p_active boolean DEFAULT false) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO public.pricing_plans (name, credits, price, is_active, sort_order)
  VALUES ('rh29 리허설 요금제', p_price, p_price, p_active, 9999) RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
-- 충전 주문 만들기 호출문(결제 route 가 넘기는 꼴: 페이앱·live·부가세 = 금액/11 반올림·켜진 결제수단). 주문 번호 = 'rh29-' || p_key
CREATE FUNCTION pg_temp.prepare_sql(p_user uuid, p_plan uuid, p_amount integer, p_key uuid) RETURNS text LANGUAGE sql AS $f$
  SELECT format('SELECT public.prepare_payment_order(%L::uuid, %L::uuid, %L, %L::uuid, %L, %L, %s, %s, %L, %L, %L, %L, %L, now() + interval %L, 0, %s, NULL, %L)',
    p_user, p_key, 'payapp', p_plan, 'rh29-' || p_key, 'rh29 리허설 요금제', p_amount, greatest(p_amount, 1), 'live', 'rh29', 'rh29-' || p_key,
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
SELECT pg_temp.ctx_set('src_migration', $rh_src_migration$-- 29번 묶음: 1회 충전(결제) 한도 100,000원 → 300,000원(계획 docs/plan-bundle29-charge-limit.md 2절 1).
-- 대표 지시(말 그대로): "일단 30만원까지 결제 가능하게 변경해줘." 한도 숫자만 바꾼다(하한·NULL 허용·환불 기간·이용기간 등은 그대로).
-- 바꾸는 것:
--   1. CHECK 제약 6개의 상한 100000 → 300000(이름·하한·NULL 허용 그대로, pricing_plans 제약은 지금처럼 NOT VALID):
--      payment_orders_expected_amount_check, payment_provider_transactions_paid_amount_check·_partial_cancel_amount_check,
--      refund_requests_refund_amount_check, payment_history_amount_charge_limit, pricing_plans_price_charge_limit.
--   2. 함수 2개: prepare_payment_order·complete_manual_point_charge_refund. 본문은 운영의 지금 정의(2026-12-01 pg_get_functiondef)를 그대로 옮기고
--      `NOT BETWEEN 1 AND 100000` 한 곳만 300000 으로 바꿨다(본문에 표시 주석을 넣지 않는다 — 넣으면 지문이 계획의 값과 달라진다).
--      서명·소유자(postgres)·SECURITY DEFINER·search_path·실행 권한(postgres·service_role)은 그대로(CREATE OR REPLACE 는 권한을 남긴다 — VERIFY 가 대조).
--   다른 결제·환불 함수(apply_payapp_feedback·payapp_fulfill_order_internal·process_payapp_cancellation 등)에는 금액 상한이 없어 고치지 않는다.
-- 순서(계획 3절): DB 먼저 → 코드(MAX_POINT_CHARGE_AMOUNT 300_000) → 문구 스크립트(supabase/scripts/20261229_bundle29_charge_limit_texts.sql).
--   이 파일만 적용한 상태(새 DB + 옛 코드)는 안전하다: 옛 코드가 100,000 에서 먼저 막는다. 결제 통보는 금액을 주문의 예정 금액과 대조할 뿐 상한이 없다.
-- 함수 지문은 md5(pg_get_functiondef(oid)) — 9~12·28번과 같은 측정. 사전 검사는 '지금 값 또는 이 파일의 새 값'만 받는다(다시 적용해도 멈추지 않음).
--   새 값(로컬 Postgres 17.11 에서 운영 정의의 숫자만 바꿔 얻은 값 — 계획 2절 1): prepare_payment_order da88120a…, complete_manual_point_charge_refund cb3000ac….
-- 잠금: 제약 교체는 표마다 ACCESS EXCLUSIVE(거래 끝까지 읽기도 막음). 표 다섯 개를 차례로 잠그는 사이에 결제 반영·환불이 반쯤 진행 중이면
--   교착이 날 수 있어, 맨 앞에서 앱이 행을 잡는 순서대로 표를 잠근다:
--     환불 요청 → 주문 → 결제사 거래 → 결제내역 → 요금제.
--   근거(운영 정의에서 확인): complete_manual_point_charge_refund·process_payapp_cancellation 은 refund_requests → (credit_sources) → payment_orders →
--   payment_provider_transactions 순으로 행을 잠그고 결제내역을 고친다. 결제 반영(apply_payapp_feedback 본 경로 → payapp_fulfill_order_internal)은
--   payment_orders → payment_provider_transactions 를 잠근 뒤 payment_history 에 쓴다(취소 표식 경로는 payment_provider_transactions 한 행만 잠근다).
--   pricing_plans 는 외래 키 검사로 KEY SHARE 행 잠금이 걸린다(운영 외래 키 checkout_attempts·payment_orders·credit_sources·payment_history 의 plan_id).
--   잡는 때가 길마다 다르다: 결제 반영(payapp_fulfill_order_internal)은 주문을 잠근 뒤 credit_sources·payment_history 에 쓰면서 잡고(주문 뒤),
--   주문 만들기(prepare_payment_order)는 checkout_attempts 에 먼저 쓰면서 잡은 뒤 payment_orders 에 쓴다(주문 앞). 한 줄로 세울 수 있는 순서가 없어
--   돈이 이미 들어온 결제 반영 쪽과 엇갈리지 않게 맨 뒤에 둔다. 그래서 주문 만들기와는 아주 짧은 교착이 날 수 있다 — 교착 판정이 둘 중 하나를
--   취소할 뿐이다(이 거래가 취소되면 다시 돌리고, 주문 만들기가 취소되면 페이앱 요청 전이라 돈 피해가 없다).
--   결제·환불 처리·관리자 요금제 저장이 없는 한가한 시간에 적용하고, 잡지 못하면(lock_timeout 3초) 전체가 취소된다. 행 수가 적어(2026-12-01 주문 19·
--   결제사 거래 7·환불 요청 5·요금제 4·결제내역 46) 표를 다시 훑는 시간은 짧다.
-- 되돌리기: supabase/rollback/20261229100000_charge_limit_300000_down.sql. 순서는 문구 되돌리기 → 코드 되돌리기(상수 100_000 배포 확인) → down.
--   100,000원을 넘는 금액이 제약 6칸 가운데 한 곳에라도 있으면 down 은 멈춘다(그때는 되돌릴 수 없다).
-- 이 파일이 적용된 채 옛 되돌리기 파일을 돌릴 일이 생기면(계획 4절 5):
--   10번 supabase/rollback/20261126100000_member_withdrawal_down_b.sql 은 prepare_payment_order 가 10번 값(93e0bd5e…)일 때만 돈다 — 29번 뒤에는
--   DOWN_B_BLOCKED 로 멈춘다(안전한 멈춤). 10번을 되돌려야 하면 이 묶음의 down 이 먼저다. 그 파일은 고치지 않는다.
--   9번 supabase/rollback/20261125100000_point_charge_policy_down_a.sql 은 함수 지문 사전 검사 없이 complete_manual_point_charge_refund 를 9번 전 정의
--   (상한 100000)로 덮는다(전부터 있던 성질, 거꾸로 순서로만 쓴다). 29번 뒤에 그 파일이 돌면 계좌 환불 기록의 상한이 100,000 으로 돌아간다 —
--   사람이 순서를 지킨다(이 묶음의 down 이 먼저). 그 파일은 고치지 않는다.
--   그 밖에 아주 옛 되돌리기 파일 셋도 지금 지문 사전 검사 없이 두 함수를 옛 정의(상한 100000)로 덮는다(쓰지 않는 파일 — 거꾸로 순서로만 쓴다):
--   supabase/rollback/20261019090000_payapp_migration_a_down.sql·20261021090000_payapp_migration_b2_down.sql(prepare_payment_order),
--   supabase/rollback/20261110100000_payment_integrity_fixes_down.sql(complete_manual_point_charge_refund).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';
-- 잠그는 순서: 환불 요청 → 주문 → 결제사 거래 → 결제내역 → 요금제(앱이 행을 잡는 순서와 같게)
LOCK TABLE public.refund_requests IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.payment_orders IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.payment_provider_transactions IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.payment_history IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.pricing_plans IN ACCESS EXCLUSIVE MODE;

-- 0. 사전 점검과 적용 전 값 적어 두기 ---------------------------------------------------------------------------
DROP TABLE IF EXISTS pg_temp._b29_before;
CREATE TEMP TABLE _b29_before (k text PRIMARY KEY, v text) ON COMMIT DROP;

DO $precheck_charge_limit_300000$
DECLARE
  -- 바꾸는 함수: {서명, 바탕 값(2026-12-01 운영), 이 파일의 새 값}
  v_fn text[][] := ARRAY[
    ARRAY['public.prepare_payment_order(uuid,uuid,text,uuid,text,text,integer,integer,text,text,text,text,text,timestamp with time zone,integer,integer,text,text)', '93e0bd5e41969f66f296f4353f3feeb9', 'da88120a29d627b4777bf038beb97eb9'],
    ARRAY['public.complete_manual_point_charge_refund(uuid,uuid,text,text,integer,integer)', '97967251a6478441c18e748ba322a00c', 'cb3000ac1d369700ba46b23dd97e56a3']
  ];
  -- 바꾸는 제약: {표, 이름, 바탕 정의(2026-12-01 운영), 이 파일의 새 정의}
  v_con text[][] := ARRAY[
    ARRAY['public.refund_requests', 'refund_requests_refund_amount_check',
          'CHECK (((refund_amount IS NULL) OR ((refund_amount >= 1) AND (refund_amount <= 100000))))',
          'CHECK (((refund_amount IS NULL) OR ((refund_amount >= 1) AND (refund_amount <= 300000))))'],
    ARRAY['public.payment_orders', 'payment_orders_expected_amount_check',
          'CHECK (((expected_amount >= 1) AND (expected_amount <= 100000)))',
          'CHECK (((expected_amount >= 1) AND (expected_amount <= 300000)))'],
    ARRAY['public.payment_provider_transactions', 'payment_provider_transactions_paid_amount_check',
          'CHECK (((paid_amount IS NULL) OR ((paid_amount >= 1) AND (paid_amount <= 100000))))',
          'CHECK (((paid_amount IS NULL) OR ((paid_amount >= 1) AND (paid_amount <= 300000))))'],
    ARRAY['public.payment_provider_transactions', 'payment_provider_transactions_partial_cancel_amount_check',
          'CHECK (((partial_cancel_amount IS NULL) OR ((partial_cancel_amount >= 1) AND (partial_cancel_amount <= 100000))))',
          'CHECK (((partial_cancel_amount IS NULL) OR ((partial_cancel_amount >= 1) AND (partial_cancel_amount <= 300000))))'],
    ARRAY['public.payment_history', 'payment_history_amount_charge_limit',
          'CHECK (((amount >= 0) AND (amount <= 100000)))',
          'CHECK (((amount >= 0) AND (amount <= 300000)))'],
    ARRAY['public.pricing_plans', 'pricing_plans_price_charge_limit',
          'CHECK (((price >= 1) AND (price <= 100000))) NOT VALID',
          'CHECK (((price >= 1) AND (price <= 300000))) NOT VALID']
  ];
  v_md5 text;
  v_def text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL THEN
      RAISE EXCEPTION 'PRECHECK: % missing', v_fn[i][1];
    END IF;
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'PRECHECK: % has overloads', v_fn[i][1];
    END IF;
    v_md5 := md5(pg_get_functiondef(to_regprocedure(v_fn[i][1])));
    IF v_md5 IS DISTINCT FROM v_fn[i][2] AND v_md5 IS DISTINCT FROM v_fn[i][3] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_fn[i][1], v_md5;
    END IF;
    -- 소유자·SECURITY·설정·권한(VERIFY 가 그대로인지 본다)
    INSERT INTO _b29_before (k, v)
    SELECT 'fn_attrs:' || v_fn[i][1], concat_ws('|', pg_get_userbyid(p.proowner), p.prosecdef, p.proconfig::text, p.proacl::text)
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]);
  END LOOP;
  FOR i IN 1 .. array_length(v_con, 1) LOOP
    SELECT pg_get_constraintdef(c.oid) INTO v_def
      FROM pg_constraint c WHERE c.conrelid = v_con[i][1]::regclass AND c.conname = v_con[i][2] AND c.contype = 'c';
    IF v_def IS NULL THEN
      RAISE EXCEPTION 'PRECHECK: constraint % on % missing', v_con[i][2], v_con[i][1];
    END IF;
    IF v_def IS DISTINCT FROM v_con[i][3] AND v_def IS DISTINCT FROM v_con[i][4] THEN
      RAISE EXCEPTION 'PRECHECK: constraint % changed (%)', v_con[i][2], v_def;
    END IF;
  END LOOP;
  -- 금액 열은 integer(300000 에 자릿수 문제 없음)
  IF (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND data_type = 'integer'
        AND ((table_name = 'payment_orders' AND column_name = 'expected_amount')
          OR (table_name = 'payment_provider_transactions' AND column_name IN ('paid_amount', 'partial_cancel_amount'))
          OR (table_name = 'refund_requests' AND column_name = 'refund_amount')
          OR (table_name = 'payment_history' AND column_name = 'amount')
          OR (table_name = 'pricing_plans' AND column_name = 'price'))) <> 6 THEN
    RAISE EXCEPTION 'PRECHECK: amount columns are not the expected integer columns';
  END IF;
  -- 다섯 표의 다른 제약(이 파일이 건드리지 않는 것)의 묶음 지문
  INSERT INTO _b29_before (k, v)
  SELECT 'other_constraints', md5(string_agg(c.conrelid::regclass::text || '.' || c.conname || '=' || pg_get_constraintdef(c.oid) || '/' || c.convalidated,
                                             ',' ORDER BY c.conrelid::regclass::text, c.conname))
    FROM pg_constraint c
   WHERE c.conrelid IN ('public.refund_requests'::regclass, 'public.payment_orders'::regclass, 'public.payment_provider_transactions'::regclass,
                        'public.payment_history'::regclass, 'public.pricing_plans'::regclass)
     AND c.conname NOT IN ('refund_requests_refund_amount_check', 'payment_orders_expected_amount_check', 'payment_provider_transactions_paid_amount_check',
                           'payment_provider_transactions_partial_cancel_amount_check', 'payment_history_amount_charge_limit', 'pricing_plans_price_charge_limit');
END;
$precheck_charge_limit_300000$;

-- [29번] 시작 ---------------------------------------------------------------------------------------------------
-- 1. 제약 6개(같은 이름으로 다시 건다 — 기존 행을 다시 검사하지만 행 수가 적다. pricing_plans 는 지금처럼 NOT VALID)
ALTER TABLE public.refund_requests
  DROP CONSTRAINT refund_requests_refund_amount_check,
  ADD CONSTRAINT refund_requests_refund_amount_check CHECK (refund_amount IS NULL OR refund_amount BETWEEN 1 AND 300000);
ALTER TABLE public.payment_orders
  DROP CONSTRAINT payment_orders_expected_amount_check,
  ADD CONSTRAINT payment_orders_expected_amount_check CHECK (expected_amount BETWEEN 1 AND 300000);
ALTER TABLE public.payment_provider_transactions
  DROP CONSTRAINT payment_provider_transactions_paid_amount_check,
  ADD CONSTRAINT payment_provider_transactions_paid_amount_check CHECK (paid_amount IS NULL OR paid_amount BETWEEN 1 AND 300000),
  DROP CONSTRAINT payment_provider_transactions_partial_cancel_amount_check,
  ADD CONSTRAINT payment_provider_transactions_partial_cancel_amount_check CHECK (partial_cancel_amount IS NULL OR partial_cancel_amount BETWEEN 1 AND 300000);
ALTER TABLE public.payment_history
  DROP CONSTRAINT payment_history_amount_charge_limit,
  ADD CONSTRAINT payment_history_amount_charge_limit CHECK (amount BETWEEN 0 AND 300000);
ALTER TABLE public.pricing_plans
  DROP CONSTRAINT pricing_plans_price_charge_limit,
  ADD CONSTRAINT pricing_plans_price_charge_limit CHECK (price BETWEEN 1 AND 300000) NOT VALID;

-- 2. 함수 2개(운영 정의 그대로, `NOT BETWEEN 1 AND 100000` 한 곳만 300000)
-- 2-1. 충전 주문 만들기: 예정 금액 상한(18행)
CREATE OR REPLACE FUNCTION public.prepare_payment_order(p_user_id uuid, p_checkout_attempt_id uuid, p_provider text, p_plan_id uuid, p_order_id text, p_plan_name_snapshot text, p_expected_amount integer, p_expected_credits integer, p_provider_environment text, p_provider_merchant_id text, p_request_fingerprint text, p_confirm_idempotency_key text, p_cancel_idempotency_key text, p_expires_at timestamp with time zone, p_tax_free_amount integer, p_vat_amount integer, p_partner_user_id text, p_payment_method_code text DEFAULT NULL::text)
 RETURNS payment_orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_attempt public.checkout_attempts%ROWTYPE;
  v_order public.payment_orders%ROWTYPE;
  -- [10번] 시작
  v_withdrawn_at timestamptz;
  -- [10번] 끝
BEGIN
  IF p_provider NOT IN ('kakaopay', 'payapp')
     OR p_provider_environment NOT IN ('test', 'live')
     OR NULLIF(BTRIM(p_provider_merchant_id), '') IS NULL
     OR NULLIF(BTRIM(p_request_fingerprint), '') IS NULL
     OR p_expected_amount NOT BETWEEN 1 AND 300000
     OR p_expected_credits < 1
     OR p_tax_free_amount NOT BETWEEN 0 AND p_expected_amount
     OR p_vat_amount NOT BETWEEN 0 AND p_expected_amount
     OR p_expires_at <= now()
     OR (p_provider = 'kakaopay' AND (
       NULLIF(BTRIM(p_partner_user_id), '') IS NULL
       OR p_tax_free_amount <> 0
       OR p_vat_amount <> round(p_expected_amount::numeric / 11)::integer
     ))
     OR (p_provider = 'payapp' AND (
       p_provider_environment <> 'live'
       OR p_vat_amount IS NULL
       OR p_tax_free_amount <> 0
       OR p_vat_amount <> round(p_expected_amount::numeric / 11)::integer
       OR NOT EXISTS (
         SELECT 1
           FROM public.payment_methods pm
          WHERE pm.code = p_payment_method_code
            AND pm.provider = 'payapp'
            AND pm.is_enabled
       )
     ))
     OR (p_provider = 'kakaopay' AND p_payment_method_code IS NOT NULL
         AND NOT EXISTS (
           SELECT 1
             FROM public.payment_methods pm
            WHERE pm.code = p_payment_method_code
              AND pm.provider = p_provider
         )) THEN
    RAISE EXCEPTION 'PAYMENT_ORDER_INPUT_INVALID';
  END IF;

  INSERT INTO public.checkout_attempts (
    user_id,
    checkout_attempt_id,
    claimed_provider,
    plan_id,
    request_fingerprint,
    expires_at
  ) VALUES (
    p_user_id,
    p_checkout_attempt_id,
    p_provider,
    p_plan_id,
    p_request_fingerprint,
    p_expires_at
  )
  ON CONFLICT (user_id, checkout_attempt_id) DO NOTHING;

  SELECT *
    INTO v_attempt
    FROM public.checkout_attempts
   WHERE user_id = p_user_id
     AND checkout_attempt_id = p_checkout_attempt_id
   FOR UPDATE;
  -- [10번] 시작
  -- 탈퇴 회원은 새 결제도 기존 주문 재사용도 받지 않는다(결제 시도 잠금 다음, 주문 INSERT 전 — 거절하면 거래 전체가 롤백된다).
  SELECT p.withdrawn_at INTO v_withdrawn_at
    FROM public.profiles p
   WHERE p.id = p_user_id
   FOR SHARE;
  IF v_withdrawn_at IS NOT NULL THEN
    RAISE EXCEPTION 'MEMBER_WITHDRAWN';
  END IF;
  -- [10번] 끝

  IF v_attempt.claimed_provider IS DISTINCT FROM p_provider
     OR v_attempt.plan_id IS DISTINCT FROM p_plan_id
     OR v_attempt.request_fingerprint IS DISTINCT FROM p_request_fingerprint THEN
    RAISE EXCEPTION 'PAYMENT_ATTEMPT_PAYLOAD_CONFLICT';
  END IF;

  IF v_attempt.payment_order_id IS NOT NULL THEN
    SELECT *
      INTO v_order
      FROM public.payment_orders
     WHERE id = v_attempt.payment_order_id;

    IF v_order.payment_method_code IS DISTINCT FROM p_payment_method_code THEN
      RAISE EXCEPTION 'PAYMENT_ATTEMPT_PAYLOAD_CONFLICT';
    END IF;

    RETURN v_order;
  END IF;

  INSERT INTO public.payment_orders (
    user_id,
    order_id,
    plan_id,
    plan_name_snapshot,
    expected_amount,
    expected_credits,
    provider,
    environment,
    provider_environment,
    mid,
    provider_merchant_id,
    partner_order_id,
    partner_user_id,
    tax_free_amount,
    vat_amount,
    status,
    request_fingerprint,
    checkout_attempt_id,
    confirm_idempotency_key,
    cancel_idempotency_key,
    expires_at,
    checkout_expires_at,
    ready_requested_at,
    ready_expires_at,
    payment_method_code
  ) VALUES (
    p_user_id,
    p_order_id,
    p_plan_id,
    p_plan_name_snapshot,
    p_expected_amount,
    p_expected_credits,
    p_provider,
    p_provider_environment,
    p_provider_environment,
    CASE
      WHEN p_provider = 'toss' THEN p_provider_merchant_id
      WHEN p_provider IN ('kakaopay', 'payapp') THEN NULL
    END,
    p_provider_merchant_id,
    p_order_id,
    CASE
      WHEN p_provider = 'kakaopay' THEN p_partner_user_id
      WHEN p_provider IN ('toss', 'payapp') THEN NULL
    END,
    p_tax_free_amount,
    p_vat_amount,
    CASE
      WHEN p_provider IN ('kakaopay', 'payapp') THEN 'preparing'
      WHEN p_provider = 'toss' THEN 'ready'
    END,
    p_request_fingerprint,
    v_attempt.id,
    p_confirm_idempotency_key,
    p_cancel_idempotency_key,
    p_expires_at,
    p_expires_at,
    CASE
      WHEN p_provider IN ('kakaopay', 'payapp') THEN now()
      WHEN p_provider = 'toss' THEN NULL
    END,
    CASE
      WHEN p_provider IN ('kakaopay', 'payapp') THEN p_expires_at
      WHEN p_provider = 'toss' THEN NULL
    END,
    p_payment_method_code
  )
  RETURNING * INTO v_order;

  UPDATE public.checkout_attempts
     SET payment_order_id = v_order.id,
         updated_at = now()
   WHERE id = v_attempt.id;

  RETURN v_order;
END;
$function$;

-- 2-2. 계좌 환불 등 수동 환불 완료: 환불 금액 상한(38행). 같은 결제의 환불액 합이 결제 금액을 넘지 않는 검사는 그대로다.
CREATE OR REPLACE FUNCTION public.complete_manual_point_charge_refund(p_request_id uuid, p_admin_id uuid, p_note text, p_external_method text, p_refund_amount integer, p_recovered_credits integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_request public.refund_requests%ROWTYPE;
  v_source public.credit_sources%ROWTYPE;
  v_order public.payment_orders%ROWTYPE;
  v_ppt public.payment_provider_transactions%ROWTYPE;
  v_partial boolean;
  v_recovered integer;
  v_remaining_after integer;
  v_used_before integer;
  v_balance_before integer;
  v_new_balance integer;
  v_source_status_after text;
  v_double boolean := false;
  -- [9번] 시작
  v_desc uuid[];
  v_refunded_before integer;
  v_usable_total integer;
  v_left integer;
  v_take integer;
  v_expired integer;
  v_after integer;
  v_family_after integer;
  v_sources jsonb;
  v_row public.credit_sources%ROWTYPE;
  -- [9번] 끝
BEGIN
  IF p_admin_id IS NULL
     OR NULLIF(BTRIM(p_note), '') IS NULL
     OR p_external_method IS NULL
     OR p_external_method NOT IN ('payapp_cancel_request', 'bank_transfer', 'provider_admin_cancel')
     OR p_refund_amount IS NULL
     OR p_refund_amount NOT BETWEEN 1 AND 300000 THEN
    RAISE EXCEPTION 'MANUAL_REFUND_INPUT_INVALID';
  END IF;

  SELECT * INTO v_request
    FROM public.refund_requests
   WHERE id = p_request_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'REFUND_REQUEST_NOT_FOUND';
  END IF;

  IF v_request.status = 'completed' THEN
    -- 계좌 송금 외의 방식(결제사 취소 통보, 페이앱 취소 요청, 페이앱 관리자 취소)으로 이미 완료된 요청에
    -- 계좌 송금 완료가 들어오면 이중 환불 의심이다. 같은 계좌 송금의 재클릭은 제외한다.
    IF p_external_method = 'bank_transfer' AND NOT EXISTS (
         SELECT 1 FROM public.payment_admin_actions paa
          WHERE paa.refund_request_id = v_request.id
            AND paa.action = 'manual_refund_completed'
            AND paa.external_method = 'bank_transfer') THEN
      PERFORM public.record_payment_alert('PAYAPP_DOUBLE_REFUND_SUSPECTED', 'critical',
        '이미 다른 방식으로 환불이 완료된 요청에 계좌 송금 완료가 입력되었습니다. 송금했다면 회수가 필요합니다.',
        jsonb_build_object('payment_order_id', v_request.payment_order_id, 'refund_request_id', v_request.id,
                           'actor_id', p_admin_id, 'provider_cancel_transaction_key', v_request.provider_cancel_transaction_key,
                           'dedupe_key', 'refund_request:' || v_request.id::text,
                           'source', 'complete_manual_after_completed'));
      v_double := true;
    END IF;

    SELECT credits INTO v_new_balance
      FROM public.profiles
     WHERE id = v_request.user_id;

    RETURN jsonb_build_object('already_completed', true, 'new_balance', v_new_balance, 'double_refund_suspected', v_double);
  END IF;

  IF v_request.status <> 'manual_review' THEN
    RAISE EXCEPTION 'MANUAL_REFUND_NOT_ALLOWED';
  END IF;

  SELECT * INTO v_source
    FROM public.credit_sources
   WHERE id = v_request.source_id
   FOR UPDATE;

  SELECT * INTO v_order
    FROM public.payment_orders
   WHERE id = v_request.payment_order_id
   FOR UPDATE;

  IF v_order.id IS NOT NULL THEN
    SELECT * INTO v_ppt
      FROM public.payment_provider_transactions
     WHERE payment_order_id = v_order.id
     FOR UPDATE;
  END IF;

  SELECT credits INTO v_balance_before
    FROM public.profiles
   WHERE id = v_request.user_id
   FOR UPDATE;

  IF v_order.id IS NULL
     OR v_order.status NOT IN ('completed', 'manual_review')
     OR v_source.id IS NULL
     OR v_source.status <> 'pending_refund'
     OR p_refund_amount > v_order.expected_amount THEN
    RAISE EXCEPTION 'MANUAL_REFUND_REVALIDATION_FAILED';
  END IF;

  -- 처리되지 않은 부분취소 표식이 있으면 격리가 끝난 뒤에 완료한다(나중에 원천이 다시 묶이지 않게).
  IF v_ppt.partial_cancel_feedback_recorded_at IS NOT NULL
     AND v_ppt.partial_cancel_processed_at IS NULL THEN
    RAISE EXCEPTION 'MANUAL_REFUND_MARKER_PENDING';
  END IF;

  -- 승인취소(전액) 표식이 있으면 PG는 전액 환불이므로 부분 회수를 허용하지 않는다(남은 크레딧 전량 회수).
  v_partial := v_ppt.cancel_feedback_recorded_at IS NULL
    AND COALESCE(
    v_request.origin = 'partial_cancel'
    OR v_ppt.partial_cancel_feedback_recorded_at IS NOT NULL
    OR v_request.last_error_code IN ('KAKAOPAY_PARTIAL_CANCELLATION_REQUIRES_REVIEW'),
    false
  );

  -- [9번] 시작
-- [9번 원래]   IF v_partial THEN
-- [9번 원래]     IF p_recovered_credits IS NULL
-- [9번 원래]        OR p_recovered_credits NOT BETWEEN 0 AND v_source.remaining_credits THEN
-- [9번 원래]       RAISE EXCEPTION 'MANUAL_REFUND_RECOVERY_INVALID';
-- [9번 원래]     END IF;
-- [9번 원래]     v_recovered := p_recovered_credits;
-- [9번 원래]   ELSE
-- [9번 원래]     IF p_recovered_credits IS NOT NULL
-- [9번 원래]        AND p_recovered_credits <> v_source.remaining_credits THEN
-- [9번 원래]       RAISE EXCEPTION 'MANUAL_REFUND_RECOVERY_INVALID';
-- [9번 원래]     END IF;
-- [9번 원래]     v_recovered := v_source.remaining_credits;
-- [9번 원래]   END IF;
-- [9번 원래] 
-- [9번 원래]   v_used_before := v_source.initial_credits - v_source.remaining_credits;
-- [9번 원래]   v_remaining_after := v_source.remaining_credits - v_recovered;
-- [9번 원래]   v_source_status_after := CASE WHEN v_remaining_after > 0 THEN 'active' ELSE 'refunded' END;
-- [9번 원래] 
-- [9번 원래]   UPDATE public.credit_sources
-- [9번 원래]      SET remaining_credits = v_remaining_after,
-- [9번 원래]          status = v_source_status_after
-- [9번 원래]    WHERE id = v_source.id;
-- [9번 원래] 
-- [9번 원래]   SELECT COALESCE(SUM(remaining_credits), 0)::integer
-- [9번 원래]     INTO v_new_balance
-- [9번 원래]     FROM public.credit_sources
-- [9번 원래]    WHERE user_id = v_request.user_id
-- [9번 원래]      AND status IN ('active', 'pending_refund')
-- [9번 원래]      AND (expires_at IS NULL OR expires_at > now());
-- [9번 원래] 
-- [9번 원래]   UPDATE public.profiles
-- [9번 원래]      SET credits = v_new_balance
-- [9번 원래]    WHERE id = v_request.user_id;
-- [9번 원래] 
-- [9번 원래]   IF v_recovered > 0 THEN
-- [9번 원래]     INSERT INTO public.credit_transactions (
-- [9번 원래]       user_id,
-- [9번 원래]       type,
-- [9번 원래]       amount,
-- [9번 원래]       balance_after,
-- [9번 원래]       description,
-- [9번 원래]       source_id,
-- [9번 원래]       resource_type,
-- [9번 원래]       resource_id
-- [9번 원래]     ) VALUES (
-- [9번 원래]       v_request.user_id,
-- [9번 원래]       'refund',
-- [9번 원래]       -v_recovered,
-- [9번 원래]       v_new_balance,
-- [9번 원래]       format('수동 환불 완료 (%s 크레딧 회수)', v_recovered),
-- [9번 원래]       v_source.id,
-- [9번 원래]       'refund_request',
-- [9번 원래]       v_request.id
-- [9번 원래]     );
-- [9번 원래]   END IF;
-- [9번 원래] 
-- [9번 원래]   IF v_source_status_after = 'refunded' THEN
-- [9번 원래]     UPDATE public.payment_orders
-- [9번 원래]        SET status = 'refunded',
-- [9번 원래]            canceled_at = COALESCE(canceled_at, now()),
-- [9번 원래]            next_reconcile_at = NULL
-- [9번 원래]      WHERE id = v_order.id;
-- [9번 원래] 
-- [9번 원래]     UPDATE public.payment_history
-- [9번 원래]        SET status = 'refunded'
-- [9번 원래]      WHERE payment_order_id = v_order.id;
-- [9번 원래] 
-- [9번 원래]     UPDATE public.checkout_attempts
-- [9번 원래]        SET status = 'cancelled',
-- [9번 원래]            updated_at = now()
-- [9번 원래]      WHERE id = v_order.checkout_attempt_id;
-- [9번 원래]   ELSE
-- [9번 원래]     UPDATE public.payment_orders
-- [9번 원래]        SET status = 'completed',
-- [9번 원래]            failure_code = NULL,
-- [9번 원래]            failure_message = NULL,
-- [9번 원래]            next_reconcile_at = NULL
-- [9번 원래]      WHERE id = v_order.id;
-- [9번 원래]   END IF;
-- [9번 원래] 
-- [9번 원래]   UPDATE public.refund_requests
-- [9번 원래]      SET status = 'completed',
-- [9번 원래]          refund_amount = p_refund_amount,
-- [9번 원래]          processed_by = p_admin_id,
-- [9번 원래]          processed_at = now(),
-- [9번 원래]          next_attempt_at = NULL
-- [9번 원래]    WHERE id = v_request.id;
-- [9번 원래] 
-- [9번 원래]   INSERT INTO public.payment_admin_actions (
-- [9번 원래]     actor_id,
-- [9번 원래]     action,
-- [9번 원래]     payment_order_id,
-- [9번 원래]     refund_request_id,
-- [9번 원래]     before_state,
-- [9번 원래]     after_state,
-- [9번 원래]     note,
-- [9번 원래]     recovered_credits,
-- [9번 원래]     unrecovered_credits,
-- [9번 원래]     external_method,
-- [9번 원래]     details
-- [9번 원래]   ) VALUES (
-- [9번 원래]     p_admin_id,
-- [9번 원래]     'manual_refund_completed',
-- [9번 원래]     v_order.id,
-- [9번 원래]     v_request.id,
-- [9번 원래]     jsonb_build_object(
-- [9번 원래]       'request_status', v_request.status,
-- [9번 원래]       'order_status', v_order.status,
-- [9번 원래]       'source_status', v_source.status,
-- [9번 원래]       'remaining_credits', v_source.remaining_credits,
-- [9번 원래]       'profile_credits', v_balance_before
-- [9번 원래]     ),
-- [9번 원래]     jsonb_build_object(
-- [9번 원래]       'request_status', 'completed',
-- [9번 원래]       'order_status', CASE WHEN v_source_status_after = 'refunded' THEN 'refunded' ELSE 'completed' END,
-- [9번 원래]       'source_status', v_source_status_after,
-- [9번 원래]       'remaining_credits', v_remaining_after,
-- [9번 원래]       'profile_credits', v_new_balance
-- [9번 원래]     ),
-- [9번 원래]     p_note,
-- [9번 원래]     v_recovered,
-- [9번 원래]     v_remaining_after,
-- [9번 원래]     p_external_method,
-- [9번 원래]     jsonb_build_object(
-- [9번 원래]       'used_credits_before', v_used_before,
-- [9번 원래]       'refund_amount', p_refund_amount,
-- [9번 원래]       'partial', v_partial,
-- [9번 원래]       'origin', v_request.origin
-- [9번 원래]     )
-- [9번 원래]   );
  -- 같은 결제(원래 원천 A)에서 비롯해 다시 지급한 크레딧을 지금 다시 찾아 잠근다(profiles 잠금 뒤, id 순).
  v_desc := ARRAY(SELECT d FROM public.credit_source_reissued_descendants(v_source.id) d ORDER BY d);
  PERFORM 1 FROM public.credit_sources c WHERE c.id = ANY (v_desc) ORDER BY c.id FOR UPDATE;

  -- 같은 결제를 여러 번 완료할 수 있으므로 완료된 환불액 합 + 이번 환불액이 결제 금액을 넘지 않게 한다.
  SELECT COALESCE(sum(rr.refund_amount), 0)::integer INTO v_refunded_before
    FROM public.refund_requests rr
   WHERE rr.payment_order_id = v_order.id AND rr.status = 'completed';
  IF v_refunded_before + p_refund_amount > v_order.expected_amount THEN
    RAISE EXCEPTION 'MANUAL_REFUND_INPUT_INVALID';
  END IF;

  -- 쓸 수 있는 몫 = 원래 + 자손 중 active·pending_refund 이고 유효기간이 남은 원천의 잔량.
  SELECT COALESCE(sum(c.remaining_credits), 0)::integer INTO v_usable_total
    FROM public.credit_sources c
   WHERE (c.id = v_source.id OR c.id = ANY (v_desc))
     AND c.status IN ('active', 'pending_refund')
     AND (c.expires_at IS NULL OR c.expires_at > now());

  IF v_partial THEN
    IF p_recovered_credits IS NULL
       OR p_recovered_credits NOT BETWEEN 0 AND v_usable_total THEN
      RAISE EXCEPTION 'MANUAL_REFUND_RECOVERY_INVALID';
    END IF;
    v_recovered := p_recovered_credits;
  ELSE
    IF p_recovered_credits IS NOT NULL
       AND p_recovered_credits <> v_usable_total THEN
      RAISE EXCEPTION 'MANUAL_REFUND_RECOVERY_INVALID';
    END IF;
    v_recovered := v_usable_total;
  END IF;

  -- 원래 원천 기준 사용량(관리자 화면 호환용 — 다시 지급한 크레딧이 있으면 결제 기준 사용량과 다르다)
  v_used_before := v_source.initial_credits - v_source.remaining_credits;

  -- 회수는 유효기간이 먼저 끝나는 원천부터(consume 순서). 만료된 잔량은 0 으로 정리하되 회수량과 따로 기록한다.
  v_left := v_recovered;
  v_sources := '[]'::jsonb;
  v_family_after := 0;
  FOR v_row IN
    SELECT c.*
      FROM public.credit_sources c
     WHERE (c.id = v_source.id OR c.id = ANY (v_desc))
       AND c.status IN ('active', 'pending_refund')
     ORDER BY c.expires_at ASC NULLS LAST, c.id
  LOOP
    v_expired := CASE WHEN v_row.expires_at IS NOT NULL AND v_row.expires_at <= now() THEN v_row.remaining_credits ELSE 0 END;
    v_take := CASE WHEN v_expired > 0 THEN 0 ELSE LEAST(v_left, v_row.remaining_credits) END;
    v_left := v_left - v_take;
    v_after := v_row.remaining_credits - v_take - v_expired;
    v_family_after := v_family_after + v_after;
    UPDATE public.credit_sources SET remaining_credits = v_after WHERE id = v_row.id;
    v_sources := v_sources || jsonb_build_array(jsonb_build_object(
      'source_id', v_row.id, 'root', v_row.id = v_source.id, 'category', v_row.source_category,
      'initial', v_row.initial_credits, 'remaining_before', v_row.remaining_credits, 'status_before', v_row.status,
      'expires_at', v_row.expires_at, 'recovered', v_take, 'expired_cleared', v_expired, 'remaining_after', v_after));
  END LOOP;

  -- 끝 상태: 자손은 각자 잔량으로, 원래 원천은 원래 + 자손 잔량 합이 0 일 때만 refunded(아니면 잔량 0 이어도 active — 다음 취소가 같은 경로를 타게).
  UPDATE public.credit_sources c
     SET status = CASE WHEN c.remaining_credits > 0 THEN 'active' ELSE 'refunded' END
   WHERE c.id = ANY (v_desc) AND c.status IN ('active', 'pending_refund');
  v_source_status_after := CASE WHEN v_family_after > 0 THEN 'active' ELSE 'refunded' END;
  UPDATE public.credit_sources SET status = v_source_status_after WHERE id = v_source.id;
  SELECT remaining_credits INTO v_remaining_after FROM public.credit_sources WHERE id = v_source.id;

  SELECT COALESCE(SUM(remaining_credits), 0)::integer
    INTO v_new_balance
    FROM public.credit_sources
   WHERE user_id = v_request.user_id
     AND status IN ('active', 'pending_refund')
     AND (expires_at IS NULL OR expires_at > now());

  UPDATE public.profiles
     SET credits = v_new_balance
   WHERE id = v_request.user_id;

  -- 원장에는 회수량만 원천별 1행(만료 정리는 payment_admin_actions.details 에만 — credit_transactions type 에 expire 없음).
  INSERT INTO public.credit_transactions (user_id, type, amount, balance_after, description, source_id, resource_type, resource_id)
  SELECT v_request.user_id, 'refund', -((x ->> 'recovered')::integer), v_new_balance,
         format('수동 환불 완료 (%s 크레딧 회수)', x ->> 'recovered'), (x ->> 'source_id')::uuid, 'refund_request', v_request.id
    FROM jsonb_array_elements(v_sources) x
   WHERE (x ->> 'recovered')::integer > 0;

  IF v_source_status_after = 'refunded' THEN
    UPDATE public.payment_orders
       SET status = 'refunded',
           canceled_at = COALESCE(canceled_at, now()),
           next_reconcile_at = NULL
     WHERE id = v_order.id;

    UPDATE public.payment_history
       SET status = 'refunded'
     WHERE payment_order_id = v_order.id;

    UPDATE public.checkout_attempts
       SET status = 'cancelled',
           updated_at = now()
     WHERE id = v_order.checkout_attempt_id;
  ELSE
    UPDATE public.payment_orders
       SET status = 'completed',
           failure_code = NULL,
           failure_message = NULL,
           next_reconcile_at = NULL
     WHERE id = v_order.id;
  END IF;

  UPDATE public.refund_requests
     SET status = 'completed',
         refund_amount = p_refund_amount,
         processed_by = p_admin_id,
         processed_at = now(),
         next_attempt_at = NULL
   WHERE id = v_request.id;

  INSERT INTO public.payment_admin_actions (
    actor_id, action, payment_order_id, refund_request_id, before_state, after_state, note,
    recovered_credits, unrecovered_credits, external_method, details
  ) VALUES (
    p_admin_id, 'manual_refund_completed', v_order.id, v_request.id,
    jsonb_build_object('request_status', v_request.status, 'order_status', v_order.status, 'source_status', v_source.status,
                       'remaining_credits', v_source.remaining_credits, 'profile_credits', v_balance_before),
    jsonb_build_object('request_status', 'completed',
                       'order_status', CASE WHEN v_source_status_after = 'refunded' THEN 'refunded' ELSE 'completed' END,
                       'source_status', v_source_status_after, 'remaining_credits', v_remaining_after,
                       'family_remaining_after', v_family_after, 'profile_credits', v_new_balance),
    p_note,
    v_recovered,
    v_family_after,
    p_external_method,
    jsonb_build_object('used_credits_before', v_used_before, 'used_credits_basis', 'root_source',
                       'refund_amount', p_refund_amount, 'refunded_before', v_refunded_before,
                       'partial', v_partial, 'origin', v_request.origin, 'sources', v_sources)
  );

  -- 다시 지급한 크레딧이 얽힌 결제는 대표가 원천별 원자료로 정산을 확인한다(이미 쓴 몫은 자동 계산하지 않음).
  IF cardinality(v_desc) > 0 THEN
    PERFORM public.point_charge_reissued_alert('REISSUED_CREDIT_SETTLE_REVIEW', v_request.id, v_order.id, v_source.id, false,
      jsonb_build_object('sources', v_sources, 'recovered', v_recovered, 'refund_amount', p_refund_amount));
  END IF;
  -- [9번] 끝

  RETURN jsonb_build_object(
    'already_completed', false,
    'new_balance', v_new_balance,
    'recovered_credits', v_recovered,
    'remaining_credits', v_remaining_after,
    'user_id', v_request.user_id
  );
END;
$function$;

-- [29번] 끝 -----------------------------------------------------------------------------------------------------

-- 3. VERIFY ------------------------------------------------------------------------------------------------------
DO $verify_charge_limit_300000$
DECLARE
  -- {서명, 이 파일의 새 값}
  v_md5 text[][] := ARRAY[
    ARRAY['public.prepare_payment_order(uuid,uuid,text,uuid,text,text,integer,integer,text,text,text,text,text,timestamp with time zone,integer,integer,text,text)', 'da88120a29d627b4777bf038beb97eb9'],
    ARRAY['public.complete_manual_point_charge_refund(uuid,uuid,text,text,integer,integer)', 'cb3000ac1d369700ba46b23dd97e56a3']
  ];
  -- {표, 이름, 새 정의, 검증 상태}
  v_con text[][] := ARRAY[
    ARRAY['public.refund_requests', 'refund_requests_refund_amount_check',
          'CHECK (((refund_amount IS NULL) OR ((refund_amount >= 1) AND (refund_amount <= 300000))))', 'true'],
    ARRAY['public.payment_orders', 'payment_orders_expected_amount_check',
          'CHECK (((expected_amount >= 1) AND (expected_amount <= 300000)))', 'true'],
    ARRAY['public.payment_provider_transactions', 'payment_provider_transactions_paid_amount_check',
          'CHECK (((paid_amount IS NULL) OR ((paid_amount >= 1) AND (paid_amount <= 300000))))', 'true'],
    ARRAY['public.payment_provider_transactions', 'payment_provider_transactions_partial_cancel_amount_check',
          'CHECK (((partial_cancel_amount IS NULL) OR ((partial_cancel_amount >= 1) AND (partial_cancel_amount <= 300000))))', 'true'],
    ARRAY['public.payment_history', 'payment_history_amount_charge_limit',
          'CHECK (((amount >= 0) AND (amount <= 300000)))', 'true'],
    ARRAY['public.pricing_plans', 'pricing_plans_price_charge_limit',
          'CHECK (((price >= 1) AND (price <= 300000))) NOT VALID', 'false']
  ];
  v_got text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_md5, 1) LOOP
    IF to_regprocedure(v_md5[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_md5[i][1]))) <> v_md5[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % md5 (%)', v_md5[i][1],
        CASE WHEN to_regprocedure(v_md5[i][1]) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_md5[i][1]))) END;
    END IF;
    SELECT concat_ws('|', pg_get_userbyid(p.proowner), p.prosecdef, p.proconfig::text, p.proacl::text) INTO v_got
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_md5[i][1]);
    IF v_got IS DISTINCT FROM (SELECT v FROM _b29_before WHERE k = 'fn_attrs:' || v_md5[i][1]) THEN
      RAISE EXCEPTION 'VERIFY: % owner/security/config/grants changed (%)', v_md5[i][1], v_got;
    END IF;
    IF NOT (SELECT p.prosecdef AND pg_get_userbyid(p.proowner) = 'postgres' AND p.proconfig = ARRAY['search_path=public, pg_temp']
                   AND has_function_privilege('service_role', p.oid, 'EXECUTE')
                   AND NOT has_function_privilege('anon', p.oid, 'EXECUTE') AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
              FROM pg_proc p WHERE p.oid = to_regprocedure(v_md5[i][1])) THEN
      RAISE EXCEPTION 'VERIFY: % must stay SECURITY DEFINER (postgres, fixed search_path), service_role only', v_md5[i][1];
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_con, 1) LOOP
    SELECT pg_get_constraintdef(c.oid) || '/' || c.convalidated INTO v_got
      FROM pg_constraint c WHERE c.conrelid = v_con[i][1]::regclass AND c.conname = v_con[i][2] AND c.contype = 'c';
    IF v_got IS DISTINCT FROM v_con[i][3] || '/' || v_con[i][4] THEN
      RAISE EXCEPTION 'VERIFY: constraint % (%)', v_con[i][2], v_got;
    END IF;
  END LOOP;
  -- 다른 제약은 그대로, 다섯 표에 상한 100000 인 CHECK 가 남지 않음
  IF (SELECT md5(string_agg(c.conrelid::regclass::text || '.' || c.conname || '=' || pg_get_constraintdef(c.oid) || '/' || c.convalidated,
                            ',' ORDER BY c.conrelid::regclass::text, c.conname))
        FROM pg_constraint c
       WHERE c.conrelid IN ('public.refund_requests'::regclass, 'public.payment_orders'::regclass, 'public.payment_provider_transactions'::regclass,
                            'public.payment_history'::regclass, 'public.pricing_plans'::regclass)
         AND c.conname NOT IN ('refund_requests_refund_amount_check', 'payment_orders_expected_amount_check', 'payment_provider_transactions_paid_amount_check',
                               'payment_provider_transactions_partial_cancel_amount_check', 'payment_history_amount_charge_limit', 'pricing_plans_price_charge_limit'))
     IS DISTINCT FROM (SELECT v FROM _b29_before WHERE k = 'other_constraints') THEN
    RAISE EXCEPTION 'VERIFY: other constraints on the five tables changed';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.conrelid IN ('public.refund_requests'::regclass, 'public.payment_orders'::regclass, 'public.payment_provider_transactions'::regclass,
                                   'public.payment_history'::regclass, 'public.pricing_plans'::regclass)
                AND c.contype = 'c' AND pg_get_constraintdef(c.oid) ~ '<= 100000\)') THEN
    RAISE EXCEPTION 'VERIFY: a 100000 ceiling is still there';
  END IF;
END;
$verify_charge_limit_300000$;
$rh_src_migration$);
SELECT pg_temp.ctx_set('src_down', $rh_src_down$-- 29번 묶음 되돌리기: supabase/migrations/20261229100000_charge_limit_300000.sql 을 거꾸로(계획 docs/plan-bundle29-charge-limit.md 2절 1·3절).
-- 하는 일: CHECK 제약 6개의 상한을 300000 → 100000 으로(pricing_plans 제약은 NOT VALID 그대로), 함수 2개를 29번 전 정의
--   (2026-12-01 운영 pg_get_functiondef 그대로 — 상한 100000)로 되돌린다.
-- 순서(계획 2절 1·3절 — 바꾸면 안 된다): ① 문구 되돌리기(supabase/scripts/20261229_bundle29_charge_limit_texts.sql 머리말의 되돌리기 블록)
--   → ② 코드 되돌리기(MAX_POINT_CHARGE_AMOUNT 100_000 — 운영에 나간 것을 확인) → ③ 이 파일.
--   새 코드가 배포된 채 DB 만 되돌리면 100,000원을 넘는 요금제 저장·주문이 DB 에서 거절된다(결제 전 단계라 돈 피해는 없지만 오류가 난다).
--   ② 전에 아래 사전 검사 ①(100,000 을 넘는 값)을 SELECT 로 먼저 본다. 결제·환불 금액(요금제가 아닌 다섯 칸)에 하나라도 있으면 이 파일은 멈추므로
--   코드도 되돌리지 않는다 — 옛 코드는 관리자 계좌 환불 route 의 refundAmount 상한이 100,000 이라 그 결제 건의 수동 환불 완료를 화면에서 넣을 수 없다.
-- 사전 검사(하나라도 걸리면 아무것도 바꾸지 않고 멈춘다):
--   ⓪ 함수 2개가 29번 값(또는 이미 되돌린 값)이고 제약 6개가 300000(또는 이미 100000)이다 — 다르면 뒤 묶음이 다시 정의한 것.
--   ① 제약이 걸린 6칸 가운데 한 곳에라도 100,000 을 넘는 값이 있다 — payment_orders.expected_amount, payment_provider_transactions.paid_amount·
--      partial_cancel_amount, refund_requests.refund_amount, payment_history.amount, pricing_plans.price. 그때는 되돌릴 수 없다.
--      pricing_plans 제약은 NOT VALID 로 다시 걸면 기존 행을 검사하지 않으므로 price 를 직접 조회해서 본다(is_active 와 상관없이 본다 — 비활성화로는
--      통과하지 않는다. 100,000원 넘는 요금제는 가격을 100,000원 이하로 먼저 고친다. 결제 시도가 걸린 요금제는 외래 키(ON DELETE RESTRICT)로 지울 수 없다).
-- 다시 실행해도 안전하다(사전 검사가 이미 되돌린 값도 받는다).
-- 이 묶음 뒤에 10번 down_b(20261126100000_member_withdrawal_down_b.sql)를 돌려야 하면 이 파일이 먼저다(그 파일은 prepare_payment_order 가
--   10번 값 93e0bd5e… 일 때만 돈다). 9번 down_a 도 이 파일 다음에만 쓴다(마이그레이션 머리말).
-- 이 파일은 이력 행을 지우지 않는다(supabase_migrations.schema_migrations 의 '20261229100000' 행은 적용 절차에서 따로 다룬다).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';
-- 잠그는 순서는 적용 때와 같다(요금제를 맨 뒤에 두는 까닭과 주문 만들기와의 짧은 교착은 마이그레이션 머리말)
LOCK TABLE public.refund_requests IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.payment_orders IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.payment_provider_transactions IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.payment_history IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.pricing_plans IN ACCESS EXCLUSIVE MODE;

DROP TABLE IF EXISTS pg_temp._b29_down_before;
CREATE TEMP TABLE _b29_down_before (k text PRIMARY KEY, v text) ON COMMIT DROP;

DO $down_precheck_charge_limit_300000$
DECLARE
  -- {서명, 29번 값, 29번 전 값}
  v_fn text[][] := ARRAY[
    ARRAY['public.prepare_payment_order(uuid,uuid,text,uuid,text,text,integer,integer,text,text,text,text,text,timestamp with time zone,integer,integer,text,text)', 'da88120a29d627b4777bf038beb97eb9', '93e0bd5e41969f66f296f4353f3feeb9'],
    ARRAY['public.complete_manual_point_charge_refund(uuid,uuid,text,text,integer,integer)', 'cb3000ac1d369700ba46b23dd97e56a3', '97967251a6478441c18e748ba322a00c']
  ];
  -- {표, 이름, 29번 정의, 29번 전 정의}
  v_con text[][] := ARRAY[
    ARRAY['public.refund_requests', 'refund_requests_refund_amount_check',
          'CHECK (((refund_amount IS NULL) OR ((refund_amount >= 1) AND (refund_amount <= 300000))))',
          'CHECK (((refund_amount IS NULL) OR ((refund_amount >= 1) AND (refund_amount <= 100000))))'],
    ARRAY['public.payment_orders', 'payment_orders_expected_amount_check',
          'CHECK (((expected_amount >= 1) AND (expected_amount <= 300000)))',
          'CHECK (((expected_amount >= 1) AND (expected_amount <= 100000)))'],
    ARRAY['public.payment_provider_transactions', 'payment_provider_transactions_paid_amount_check',
          'CHECK (((paid_amount IS NULL) OR ((paid_amount >= 1) AND (paid_amount <= 300000))))',
          'CHECK (((paid_amount IS NULL) OR ((paid_amount >= 1) AND (paid_amount <= 100000))))'],
    ARRAY['public.payment_provider_transactions', 'payment_provider_transactions_partial_cancel_amount_check',
          'CHECK (((partial_cancel_amount IS NULL) OR ((partial_cancel_amount >= 1) AND (partial_cancel_amount <= 300000))))',
          'CHECK (((partial_cancel_amount IS NULL) OR ((partial_cancel_amount >= 1) AND (partial_cancel_amount <= 100000))))'],
    ARRAY['public.payment_history', 'payment_history_amount_charge_limit',
          'CHECK (((amount >= 0) AND (amount <= 300000)))',
          'CHECK (((amount >= 0) AND (amount <= 100000)))'],
    ARRAY['public.pricing_plans', 'pricing_plans_price_charge_limit',
          'CHECK (((price >= 1) AND (price <= 300000))) NOT VALID',
          'CHECK (((price >= 1) AND (price <= 100000))) NOT VALID']
  ];
  v_md5 text;
  v_def text;
  v_over text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    v_md5 := CASE WHEN to_regprocedure(v_fn[i][1]) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_fn[i][1]))) END;
    IF v_md5 IS DISTINCT FROM v_fn[i][2] AND v_md5 IS DISTINCT FROM v_fn[i][3] THEN
      RAISE EXCEPTION 'DOWN PRECHECK: % is not the bundle 29 definition (%)', v_fn[i][1], v_md5;
    END IF;
    INSERT INTO _b29_down_before (k, v)
    SELECT 'fn_attrs:' || v_fn[i][1], concat_ws('|', pg_get_userbyid(p.proowner), p.prosecdef, p.proconfig::text, p.proacl::text)
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]);
  END LOOP;
  FOR i IN 1 .. array_length(v_con, 1) LOOP
    SELECT pg_get_constraintdef(c.oid) INTO v_def
      FROM pg_constraint c WHERE c.conrelid = v_con[i][1]::regclass AND c.conname = v_con[i][2] AND c.contype = 'c';
    IF v_def IS DISTINCT FROM v_con[i][3] AND v_def IS DISTINCT FROM v_con[i][4] THEN
      RAISE EXCEPTION 'DOWN PRECHECK: constraint % is not the bundle 29 definition (%)', v_con[i][2], coalesce(v_def, 'missing');
    END IF;
  END LOOP;
  -- ① 100,000 을 넘는 값(6칸 모두 — 요금제는 price 를 직접)
  SELECT concat_ws(', ',
           CASE WHEN n_orders > 0 THEN 'payment_orders.expected_amount ' || n_orders END,
           CASE WHEN n_paid > 0 THEN 'payment_provider_transactions.paid_amount ' || n_paid END,
           CASE WHEN n_partial > 0 THEN 'payment_provider_transactions.partial_cancel_amount ' || n_partial END,
           CASE WHEN n_refund > 0 THEN 'refund_requests.refund_amount ' || n_refund END,
           CASE WHEN n_history > 0 THEN 'payment_history.amount ' || n_history END,
           CASE WHEN n_plans > 0 THEN 'pricing_plans.price ' || n_plans END)
    INTO v_over
    FROM (SELECT (SELECT count(*) FROM public.payment_orders WHERE expected_amount > 100000) AS n_orders,
                 (SELECT count(*) FROM public.payment_provider_transactions WHERE paid_amount > 100000) AS n_paid,
                 (SELECT count(*) FROM public.payment_provider_transactions WHERE partial_cancel_amount > 100000) AS n_partial,
                 (SELECT count(*) FROM public.refund_requests WHERE refund_amount > 100000) AS n_refund,
                 (SELECT count(*) FROM public.payment_history WHERE amount > 100000) AS n_history,
                 (SELECT count(*) FROM public.pricing_plans WHERE price > 100000) AS n_plans) s;
  IF v_over <> '' THEN
    RAISE EXCEPTION 'DOWN PRECHECK: amounts over 100000 exist (%) — cannot go back to the 100000 ceiling', v_over;
  END IF;
  INSERT INTO _b29_down_before (k, v)
  SELECT 'other_constraints', md5(string_agg(c.conrelid::regclass::text || '.' || c.conname || '=' || pg_get_constraintdef(c.oid) || '/' || c.convalidated,
                                             ',' ORDER BY c.conrelid::regclass::text, c.conname))
    FROM pg_constraint c
   WHERE c.conrelid IN ('public.refund_requests'::regclass, 'public.payment_orders'::regclass, 'public.payment_provider_transactions'::regclass,
                        'public.payment_history'::regclass, 'public.pricing_plans'::regclass)
     AND c.conname NOT IN ('refund_requests_refund_amount_check', 'payment_orders_expected_amount_check', 'payment_provider_transactions_paid_amount_check',
                           'payment_provider_transactions_partial_cancel_amount_check', 'payment_history_amount_charge_limit', 'pricing_plans_price_charge_limit');
END;
$down_precheck_charge_limit_300000$;

-- 1. 제약 6개를 29번 전 정의로(pricing_plans 는 NOT VALID 그대로)
ALTER TABLE public.refund_requests
  DROP CONSTRAINT refund_requests_refund_amount_check,
  ADD CONSTRAINT refund_requests_refund_amount_check CHECK (refund_amount IS NULL OR refund_amount BETWEEN 1 AND 100000);
ALTER TABLE public.payment_orders
  DROP CONSTRAINT payment_orders_expected_amount_check,
  ADD CONSTRAINT payment_orders_expected_amount_check CHECK (expected_amount BETWEEN 1 AND 100000);
ALTER TABLE public.payment_provider_transactions
  DROP CONSTRAINT payment_provider_transactions_paid_amount_check,
  ADD CONSTRAINT payment_provider_transactions_paid_amount_check CHECK (paid_amount IS NULL OR paid_amount BETWEEN 1 AND 100000),
  DROP CONSTRAINT payment_provider_transactions_partial_cancel_amount_check,
  ADD CONSTRAINT payment_provider_transactions_partial_cancel_amount_check CHECK (partial_cancel_amount IS NULL OR partial_cancel_amount BETWEEN 1 AND 100000);
ALTER TABLE public.payment_history
  DROP CONSTRAINT payment_history_amount_charge_limit,
  ADD CONSTRAINT payment_history_amount_charge_limit CHECK (amount BETWEEN 0 AND 100000);
ALTER TABLE public.pricing_plans
  DROP CONSTRAINT pricing_plans_price_charge_limit,
  ADD CONSTRAINT pricing_plans_price_charge_limit CHECK (price BETWEEN 1 AND 100000) NOT VALID;

-- 2. 함수 2개를 29번 전 정의로(2026-12-01 운영 pg_get_functiondef 그대로 — 상한 100000)
-- 2-1. 충전 주문 만들기
CREATE OR REPLACE FUNCTION public.prepare_payment_order(p_user_id uuid, p_checkout_attempt_id uuid, p_provider text, p_plan_id uuid, p_order_id text, p_plan_name_snapshot text, p_expected_amount integer, p_expected_credits integer, p_provider_environment text, p_provider_merchant_id text, p_request_fingerprint text, p_confirm_idempotency_key text, p_cancel_idempotency_key text, p_expires_at timestamp with time zone, p_tax_free_amount integer, p_vat_amount integer, p_partner_user_id text, p_payment_method_code text DEFAULT NULL::text)
 RETURNS payment_orders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_attempt public.checkout_attempts%ROWTYPE;
  v_order public.payment_orders%ROWTYPE;
  -- [10번] 시작
  v_withdrawn_at timestamptz;
  -- [10번] 끝
BEGIN
  IF p_provider NOT IN ('kakaopay', 'payapp')
     OR p_provider_environment NOT IN ('test', 'live')
     OR NULLIF(BTRIM(p_provider_merchant_id), '') IS NULL
     OR NULLIF(BTRIM(p_request_fingerprint), '') IS NULL
     OR p_expected_amount NOT BETWEEN 1 AND 100000
     OR p_expected_credits < 1
     OR p_tax_free_amount NOT BETWEEN 0 AND p_expected_amount
     OR p_vat_amount NOT BETWEEN 0 AND p_expected_amount
     OR p_expires_at <= now()
     OR (p_provider = 'kakaopay' AND (
       NULLIF(BTRIM(p_partner_user_id), '') IS NULL
       OR p_tax_free_amount <> 0
       OR p_vat_amount <> round(p_expected_amount::numeric / 11)::integer
     ))
     OR (p_provider = 'payapp' AND (
       p_provider_environment <> 'live'
       OR p_vat_amount IS NULL
       OR p_tax_free_amount <> 0
       OR p_vat_amount <> round(p_expected_amount::numeric / 11)::integer
       OR NOT EXISTS (
         SELECT 1
           FROM public.payment_methods pm
          WHERE pm.code = p_payment_method_code
            AND pm.provider = 'payapp'
            AND pm.is_enabled
       )
     ))
     OR (p_provider = 'kakaopay' AND p_payment_method_code IS NOT NULL
         AND NOT EXISTS (
           SELECT 1
             FROM public.payment_methods pm
            WHERE pm.code = p_payment_method_code
              AND pm.provider = p_provider
         )) THEN
    RAISE EXCEPTION 'PAYMENT_ORDER_INPUT_INVALID';
  END IF;

  INSERT INTO public.checkout_attempts (
    user_id,
    checkout_attempt_id,
    claimed_provider,
    plan_id,
    request_fingerprint,
    expires_at
  ) VALUES (
    p_user_id,
    p_checkout_attempt_id,
    p_provider,
    p_plan_id,
    p_request_fingerprint,
    p_expires_at
  )
  ON CONFLICT (user_id, checkout_attempt_id) DO NOTHING;

  SELECT *
    INTO v_attempt
    FROM public.checkout_attempts
   WHERE user_id = p_user_id
     AND checkout_attempt_id = p_checkout_attempt_id
   FOR UPDATE;
  -- [10번] 시작
  -- 탈퇴 회원은 새 결제도 기존 주문 재사용도 받지 않는다(결제 시도 잠금 다음, 주문 INSERT 전 — 거절하면 거래 전체가 롤백된다).
  SELECT p.withdrawn_at INTO v_withdrawn_at
    FROM public.profiles p
   WHERE p.id = p_user_id
   FOR SHARE;
  IF v_withdrawn_at IS NOT NULL THEN
    RAISE EXCEPTION 'MEMBER_WITHDRAWN';
  END IF;
  -- [10번] 끝

  IF v_attempt.claimed_provider IS DISTINCT FROM p_provider
     OR v_attempt.plan_id IS DISTINCT FROM p_plan_id
     OR v_attempt.request_fingerprint IS DISTINCT FROM p_request_fingerprint THEN
    RAISE EXCEPTION 'PAYMENT_ATTEMPT_PAYLOAD_CONFLICT';
  END IF;

  IF v_attempt.payment_order_id IS NOT NULL THEN
    SELECT *
      INTO v_order
      FROM public.payment_orders
     WHERE id = v_attempt.payment_order_id;

    IF v_order.payment_method_code IS DISTINCT FROM p_payment_method_code THEN
      RAISE EXCEPTION 'PAYMENT_ATTEMPT_PAYLOAD_CONFLICT';
    END IF;

    RETURN v_order;
  END IF;

  INSERT INTO public.payment_orders (
    user_id,
    order_id,
    plan_id,
    plan_name_snapshot,
    expected_amount,
    expected_credits,
    provider,
    environment,
    provider_environment,
    mid,
    provider_merchant_id,
    partner_order_id,
    partner_user_id,
    tax_free_amount,
    vat_amount,
    status,
    request_fingerprint,
    checkout_attempt_id,
    confirm_idempotency_key,
    cancel_idempotency_key,
    expires_at,
    checkout_expires_at,
    ready_requested_at,
    ready_expires_at,
    payment_method_code
  ) VALUES (
    p_user_id,
    p_order_id,
    p_plan_id,
    p_plan_name_snapshot,
    p_expected_amount,
    p_expected_credits,
    p_provider,
    p_provider_environment,
    p_provider_environment,
    CASE
      WHEN p_provider = 'toss' THEN p_provider_merchant_id
      WHEN p_provider IN ('kakaopay', 'payapp') THEN NULL
    END,
    p_provider_merchant_id,
    p_order_id,
    CASE
      WHEN p_provider = 'kakaopay' THEN p_partner_user_id
      WHEN p_provider IN ('toss', 'payapp') THEN NULL
    END,
    p_tax_free_amount,
    p_vat_amount,
    CASE
      WHEN p_provider IN ('kakaopay', 'payapp') THEN 'preparing'
      WHEN p_provider = 'toss' THEN 'ready'
    END,
    p_request_fingerprint,
    v_attempt.id,
    p_confirm_idempotency_key,
    p_cancel_idempotency_key,
    p_expires_at,
    p_expires_at,
    CASE
      WHEN p_provider IN ('kakaopay', 'payapp') THEN now()
      WHEN p_provider = 'toss' THEN NULL
    END,
    CASE
      WHEN p_provider IN ('kakaopay', 'payapp') THEN p_expires_at
      WHEN p_provider = 'toss' THEN NULL
    END,
    p_payment_method_code
  )
  RETURNING * INTO v_order;

  UPDATE public.checkout_attempts
     SET payment_order_id = v_order.id,
         updated_at = now()
   WHERE id = v_attempt.id;

  RETURN v_order;
END;
$function$;

-- 2-2. 수동 환불 완료
CREATE OR REPLACE FUNCTION public.complete_manual_point_charge_refund(p_request_id uuid, p_admin_id uuid, p_note text, p_external_method text, p_refund_amount integer, p_recovered_credits integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_request public.refund_requests%ROWTYPE;
  v_source public.credit_sources%ROWTYPE;
  v_order public.payment_orders%ROWTYPE;
  v_ppt public.payment_provider_transactions%ROWTYPE;
  v_partial boolean;
  v_recovered integer;
  v_remaining_after integer;
  v_used_before integer;
  v_balance_before integer;
  v_new_balance integer;
  v_source_status_after text;
  v_double boolean := false;
  -- [9번] 시작
  v_desc uuid[];
  v_refunded_before integer;
  v_usable_total integer;
  v_left integer;
  v_take integer;
  v_expired integer;
  v_after integer;
  v_family_after integer;
  v_sources jsonb;
  v_row public.credit_sources%ROWTYPE;
  -- [9번] 끝
BEGIN
  IF p_admin_id IS NULL
     OR NULLIF(BTRIM(p_note), '') IS NULL
     OR p_external_method IS NULL
     OR p_external_method NOT IN ('payapp_cancel_request', 'bank_transfer', 'provider_admin_cancel')
     OR p_refund_amount IS NULL
     OR p_refund_amount NOT BETWEEN 1 AND 100000 THEN
    RAISE EXCEPTION 'MANUAL_REFUND_INPUT_INVALID';
  END IF;

  SELECT * INTO v_request
    FROM public.refund_requests
   WHERE id = p_request_id
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'REFUND_REQUEST_NOT_FOUND';
  END IF;

  IF v_request.status = 'completed' THEN
    -- 계좌 송금 외의 방식(결제사 취소 통보, 페이앱 취소 요청, 페이앱 관리자 취소)으로 이미 완료된 요청에
    -- 계좌 송금 완료가 들어오면 이중 환불 의심이다. 같은 계좌 송금의 재클릭은 제외한다.
    IF p_external_method = 'bank_transfer' AND NOT EXISTS (
         SELECT 1 FROM public.payment_admin_actions paa
          WHERE paa.refund_request_id = v_request.id
            AND paa.action = 'manual_refund_completed'
            AND paa.external_method = 'bank_transfer') THEN
      PERFORM public.record_payment_alert('PAYAPP_DOUBLE_REFUND_SUSPECTED', 'critical',
        '이미 다른 방식으로 환불이 완료된 요청에 계좌 송금 완료가 입력되었습니다. 송금했다면 회수가 필요합니다.',
        jsonb_build_object('payment_order_id', v_request.payment_order_id, 'refund_request_id', v_request.id,
                           'actor_id', p_admin_id, 'provider_cancel_transaction_key', v_request.provider_cancel_transaction_key,
                           'dedupe_key', 'refund_request:' || v_request.id::text,
                           'source', 'complete_manual_after_completed'));
      v_double := true;
    END IF;

    SELECT credits INTO v_new_balance
      FROM public.profiles
     WHERE id = v_request.user_id;

    RETURN jsonb_build_object('already_completed', true, 'new_balance', v_new_balance, 'double_refund_suspected', v_double);
  END IF;

  IF v_request.status <> 'manual_review' THEN
    RAISE EXCEPTION 'MANUAL_REFUND_NOT_ALLOWED';
  END IF;

  SELECT * INTO v_source
    FROM public.credit_sources
   WHERE id = v_request.source_id
   FOR UPDATE;

  SELECT * INTO v_order
    FROM public.payment_orders
   WHERE id = v_request.payment_order_id
   FOR UPDATE;

  IF v_order.id IS NOT NULL THEN
    SELECT * INTO v_ppt
      FROM public.payment_provider_transactions
     WHERE payment_order_id = v_order.id
     FOR UPDATE;
  END IF;

  SELECT credits INTO v_balance_before
    FROM public.profiles
   WHERE id = v_request.user_id
   FOR UPDATE;

  IF v_order.id IS NULL
     OR v_order.status NOT IN ('completed', 'manual_review')
     OR v_source.id IS NULL
     OR v_source.status <> 'pending_refund'
     OR p_refund_amount > v_order.expected_amount THEN
    RAISE EXCEPTION 'MANUAL_REFUND_REVALIDATION_FAILED';
  END IF;

  -- 처리되지 않은 부분취소 표식이 있으면 격리가 끝난 뒤에 완료한다(나중에 원천이 다시 묶이지 않게).
  IF v_ppt.partial_cancel_feedback_recorded_at IS NOT NULL
     AND v_ppt.partial_cancel_processed_at IS NULL THEN
    RAISE EXCEPTION 'MANUAL_REFUND_MARKER_PENDING';
  END IF;

  -- 승인취소(전액) 표식이 있으면 PG는 전액 환불이므로 부분 회수를 허용하지 않는다(남은 크레딧 전량 회수).
  v_partial := v_ppt.cancel_feedback_recorded_at IS NULL
    AND COALESCE(
    v_request.origin = 'partial_cancel'
    OR v_ppt.partial_cancel_feedback_recorded_at IS NOT NULL
    OR v_request.last_error_code IN ('KAKAOPAY_PARTIAL_CANCELLATION_REQUIRES_REVIEW'),
    false
  );

  -- [9번] 시작
-- [9번 원래]   IF v_partial THEN
-- [9번 원래]     IF p_recovered_credits IS NULL
-- [9번 원래]        OR p_recovered_credits NOT BETWEEN 0 AND v_source.remaining_credits THEN
-- [9번 원래]       RAISE EXCEPTION 'MANUAL_REFUND_RECOVERY_INVALID';
-- [9번 원래]     END IF;
-- [9번 원래]     v_recovered := p_recovered_credits;
-- [9번 원래]   ELSE
-- [9번 원래]     IF p_recovered_credits IS NOT NULL
-- [9번 원래]        AND p_recovered_credits <> v_source.remaining_credits THEN
-- [9번 원래]       RAISE EXCEPTION 'MANUAL_REFUND_RECOVERY_INVALID';
-- [9번 원래]     END IF;
-- [9번 원래]     v_recovered := v_source.remaining_credits;
-- [9번 원래]   END IF;
-- [9번 원래] 
-- [9번 원래]   v_used_before := v_source.initial_credits - v_source.remaining_credits;
-- [9번 원래]   v_remaining_after := v_source.remaining_credits - v_recovered;
-- [9번 원래]   v_source_status_after := CASE WHEN v_remaining_after > 0 THEN 'active' ELSE 'refunded' END;
-- [9번 원래] 
-- [9번 원래]   UPDATE public.credit_sources
-- [9번 원래]      SET remaining_credits = v_remaining_after,
-- [9번 원래]          status = v_source_status_after
-- [9번 원래]    WHERE id = v_source.id;
-- [9번 원래] 
-- [9번 원래]   SELECT COALESCE(SUM(remaining_credits), 0)::integer
-- [9번 원래]     INTO v_new_balance
-- [9번 원래]     FROM public.credit_sources
-- [9번 원래]    WHERE user_id = v_request.user_id
-- [9번 원래]      AND status IN ('active', 'pending_refund')
-- [9번 원래]      AND (expires_at IS NULL OR expires_at > now());
-- [9번 원래] 
-- [9번 원래]   UPDATE public.profiles
-- [9번 원래]      SET credits = v_new_balance
-- [9번 원래]    WHERE id = v_request.user_id;
-- [9번 원래] 
-- [9번 원래]   IF v_recovered > 0 THEN
-- [9번 원래]     INSERT INTO public.credit_transactions (
-- [9번 원래]       user_id,
-- [9번 원래]       type,
-- [9번 원래]       amount,
-- [9번 원래]       balance_after,
-- [9번 원래]       description,
-- [9번 원래]       source_id,
-- [9번 원래]       resource_type,
-- [9번 원래]       resource_id
-- [9번 원래]     ) VALUES (
-- [9번 원래]       v_request.user_id,
-- [9번 원래]       'refund',
-- [9번 원래]       -v_recovered,
-- [9번 원래]       v_new_balance,
-- [9번 원래]       format('수동 환불 완료 (%s 크레딧 회수)', v_recovered),
-- [9번 원래]       v_source.id,
-- [9번 원래]       'refund_request',
-- [9번 원래]       v_request.id
-- [9번 원래]     );
-- [9번 원래]   END IF;
-- [9번 원래] 
-- [9번 원래]   IF v_source_status_after = 'refunded' THEN
-- [9번 원래]     UPDATE public.payment_orders
-- [9번 원래]        SET status = 'refunded',
-- [9번 원래]            canceled_at = COALESCE(canceled_at, now()),
-- [9번 원래]            next_reconcile_at = NULL
-- [9번 원래]      WHERE id = v_order.id;
-- [9번 원래] 
-- [9번 원래]     UPDATE public.payment_history
-- [9번 원래]        SET status = 'refunded'
-- [9번 원래]      WHERE payment_order_id = v_order.id;
-- [9번 원래] 
-- [9번 원래]     UPDATE public.checkout_attempts
-- [9번 원래]        SET status = 'cancelled',
-- [9번 원래]            updated_at = now()
-- [9번 원래]      WHERE id = v_order.checkout_attempt_id;
-- [9번 원래]   ELSE
-- [9번 원래]     UPDATE public.payment_orders
-- [9번 원래]        SET status = 'completed',
-- [9번 원래]            failure_code = NULL,
-- [9번 원래]            failure_message = NULL,
-- [9번 원래]            next_reconcile_at = NULL
-- [9번 원래]      WHERE id = v_order.id;
-- [9번 원래]   END IF;
-- [9번 원래] 
-- [9번 원래]   UPDATE public.refund_requests
-- [9번 원래]      SET status = 'completed',
-- [9번 원래]          refund_amount = p_refund_amount,
-- [9번 원래]          processed_by = p_admin_id,
-- [9번 원래]          processed_at = now(),
-- [9번 원래]          next_attempt_at = NULL
-- [9번 원래]    WHERE id = v_request.id;
-- [9번 원래] 
-- [9번 원래]   INSERT INTO public.payment_admin_actions (
-- [9번 원래]     actor_id,
-- [9번 원래]     action,
-- [9번 원래]     payment_order_id,
-- [9번 원래]     refund_request_id,
-- [9번 원래]     before_state,
-- [9번 원래]     after_state,
-- [9번 원래]     note,
-- [9번 원래]     recovered_credits,
-- [9번 원래]     unrecovered_credits,
-- [9번 원래]     external_method,
-- [9번 원래]     details
-- [9번 원래]   ) VALUES (
-- [9번 원래]     p_admin_id,
-- [9번 원래]     'manual_refund_completed',
-- [9번 원래]     v_order.id,
-- [9번 원래]     v_request.id,
-- [9번 원래]     jsonb_build_object(
-- [9번 원래]       'request_status', v_request.status,
-- [9번 원래]       'order_status', v_order.status,
-- [9번 원래]       'source_status', v_source.status,
-- [9번 원래]       'remaining_credits', v_source.remaining_credits,
-- [9번 원래]       'profile_credits', v_balance_before
-- [9번 원래]     ),
-- [9번 원래]     jsonb_build_object(
-- [9번 원래]       'request_status', 'completed',
-- [9번 원래]       'order_status', CASE WHEN v_source_status_after = 'refunded' THEN 'refunded' ELSE 'completed' END,
-- [9번 원래]       'source_status', v_source_status_after,
-- [9번 원래]       'remaining_credits', v_remaining_after,
-- [9번 원래]       'profile_credits', v_new_balance
-- [9번 원래]     ),
-- [9번 원래]     p_note,
-- [9번 원래]     v_recovered,
-- [9번 원래]     v_remaining_after,
-- [9번 원래]     p_external_method,
-- [9번 원래]     jsonb_build_object(
-- [9번 원래]       'used_credits_before', v_used_before,
-- [9번 원래]       'refund_amount', p_refund_amount,
-- [9번 원래]       'partial', v_partial,
-- [9번 원래]       'origin', v_request.origin
-- [9번 원래]     )
-- [9번 원래]   );
  -- 같은 결제(원래 원천 A)에서 비롯해 다시 지급한 크레딧을 지금 다시 찾아 잠근다(profiles 잠금 뒤, id 순).
  v_desc := ARRAY(SELECT d FROM public.credit_source_reissued_descendants(v_source.id) d ORDER BY d);
  PERFORM 1 FROM public.credit_sources c WHERE c.id = ANY (v_desc) ORDER BY c.id FOR UPDATE;

  -- 같은 결제를 여러 번 완료할 수 있으므로 완료된 환불액 합 + 이번 환불액이 결제 금액을 넘지 않게 한다.
  SELECT COALESCE(sum(rr.refund_amount), 0)::integer INTO v_refunded_before
    FROM public.refund_requests rr
   WHERE rr.payment_order_id = v_order.id AND rr.status = 'completed';
  IF v_refunded_before + p_refund_amount > v_order.expected_amount THEN
    RAISE EXCEPTION 'MANUAL_REFUND_INPUT_INVALID';
  END IF;

  -- 쓸 수 있는 몫 = 원래 + 자손 중 active·pending_refund 이고 유효기간이 남은 원천의 잔량.
  SELECT COALESCE(sum(c.remaining_credits), 0)::integer INTO v_usable_total
    FROM public.credit_sources c
   WHERE (c.id = v_source.id OR c.id = ANY (v_desc))
     AND c.status IN ('active', 'pending_refund')
     AND (c.expires_at IS NULL OR c.expires_at > now());

  IF v_partial THEN
    IF p_recovered_credits IS NULL
       OR p_recovered_credits NOT BETWEEN 0 AND v_usable_total THEN
      RAISE EXCEPTION 'MANUAL_REFUND_RECOVERY_INVALID';
    END IF;
    v_recovered := p_recovered_credits;
  ELSE
    IF p_recovered_credits IS NOT NULL
       AND p_recovered_credits <> v_usable_total THEN
      RAISE EXCEPTION 'MANUAL_REFUND_RECOVERY_INVALID';
    END IF;
    v_recovered := v_usable_total;
  END IF;

  -- 원래 원천 기준 사용량(관리자 화면 호환용 — 다시 지급한 크레딧이 있으면 결제 기준 사용량과 다르다)
  v_used_before := v_source.initial_credits - v_source.remaining_credits;

  -- 회수는 유효기간이 먼저 끝나는 원천부터(consume 순서). 만료된 잔량은 0 으로 정리하되 회수량과 따로 기록한다.
  v_left := v_recovered;
  v_sources := '[]'::jsonb;
  v_family_after := 0;
  FOR v_row IN
    SELECT c.*
      FROM public.credit_sources c
     WHERE (c.id = v_source.id OR c.id = ANY (v_desc))
       AND c.status IN ('active', 'pending_refund')
     ORDER BY c.expires_at ASC NULLS LAST, c.id
  LOOP
    v_expired := CASE WHEN v_row.expires_at IS NOT NULL AND v_row.expires_at <= now() THEN v_row.remaining_credits ELSE 0 END;
    v_take := CASE WHEN v_expired > 0 THEN 0 ELSE LEAST(v_left, v_row.remaining_credits) END;
    v_left := v_left - v_take;
    v_after := v_row.remaining_credits - v_take - v_expired;
    v_family_after := v_family_after + v_after;
    UPDATE public.credit_sources SET remaining_credits = v_after WHERE id = v_row.id;
    v_sources := v_sources || jsonb_build_array(jsonb_build_object(
      'source_id', v_row.id, 'root', v_row.id = v_source.id, 'category', v_row.source_category,
      'initial', v_row.initial_credits, 'remaining_before', v_row.remaining_credits, 'status_before', v_row.status,
      'expires_at', v_row.expires_at, 'recovered', v_take, 'expired_cleared', v_expired, 'remaining_after', v_after));
  END LOOP;

  -- 끝 상태: 자손은 각자 잔량으로, 원래 원천은 원래 + 자손 잔량 합이 0 일 때만 refunded(아니면 잔량 0 이어도 active — 다음 취소가 같은 경로를 타게).
  UPDATE public.credit_sources c
     SET status = CASE WHEN c.remaining_credits > 0 THEN 'active' ELSE 'refunded' END
   WHERE c.id = ANY (v_desc) AND c.status IN ('active', 'pending_refund');
  v_source_status_after := CASE WHEN v_family_after > 0 THEN 'active' ELSE 'refunded' END;
  UPDATE public.credit_sources SET status = v_source_status_after WHERE id = v_source.id;
  SELECT remaining_credits INTO v_remaining_after FROM public.credit_sources WHERE id = v_source.id;

  SELECT COALESCE(SUM(remaining_credits), 0)::integer
    INTO v_new_balance
    FROM public.credit_sources
   WHERE user_id = v_request.user_id
     AND status IN ('active', 'pending_refund')
     AND (expires_at IS NULL OR expires_at > now());

  UPDATE public.profiles
     SET credits = v_new_balance
   WHERE id = v_request.user_id;

  -- 원장에는 회수량만 원천별 1행(만료 정리는 payment_admin_actions.details 에만 — credit_transactions type 에 expire 없음).
  INSERT INTO public.credit_transactions (user_id, type, amount, balance_after, description, source_id, resource_type, resource_id)
  SELECT v_request.user_id, 'refund', -((x ->> 'recovered')::integer), v_new_balance,
         format('수동 환불 완료 (%s 크레딧 회수)', x ->> 'recovered'), (x ->> 'source_id')::uuid, 'refund_request', v_request.id
    FROM jsonb_array_elements(v_sources) x
   WHERE (x ->> 'recovered')::integer > 0;

  IF v_source_status_after = 'refunded' THEN
    UPDATE public.payment_orders
       SET status = 'refunded',
           canceled_at = COALESCE(canceled_at, now()),
           next_reconcile_at = NULL
     WHERE id = v_order.id;

    UPDATE public.payment_history
       SET status = 'refunded'
     WHERE payment_order_id = v_order.id;

    UPDATE public.checkout_attempts
       SET status = 'cancelled',
           updated_at = now()
     WHERE id = v_order.checkout_attempt_id;
  ELSE
    UPDATE public.payment_orders
       SET status = 'completed',
           failure_code = NULL,
           failure_message = NULL,
           next_reconcile_at = NULL
     WHERE id = v_order.id;
  END IF;

  UPDATE public.refund_requests
     SET status = 'completed',
         refund_amount = p_refund_amount,
         processed_by = p_admin_id,
         processed_at = now(),
         next_attempt_at = NULL
   WHERE id = v_request.id;

  INSERT INTO public.payment_admin_actions (
    actor_id, action, payment_order_id, refund_request_id, before_state, after_state, note,
    recovered_credits, unrecovered_credits, external_method, details
  ) VALUES (
    p_admin_id, 'manual_refund_completed', v_order.id, v_request.id,
    jsonb_build_object('request_status', v_request.status, 'order_status', v_order.status, 'source_status', v_source.status,
                       'remaining_credits', v_source.remaining_credits, 'profile_credits', v_balance_before),
    jsonb_build_object('request_status', 'completed',
                       'order_status', CASE WHEN v_source_status_after = 'refunded' THEN 'refunded' ELSE 'completed' END,
                       'source_status', v_source_status_after, 'remaining_credits', v_remaining_after,
                       'family_remaining_after', v_family_after, 'profile_credits', v_new_balance),
    p_note,
    v_recovered,
    v_family_after,
    p_external_method,
    jsonb_build_object('used_credits_before', v_used_before, 'used_credits_basis', 'root_source',
                       'refund_amount', p_refund_amount, 'refunded_before', v_refunded_before,
                       'partial', v_partial, 'origin', v_request.origin, 'sources', v_sources)
  );

  -- 다시 지급한 크레딧이 얽힌 결제는 대표가 원천별 원자료로 정산을 확인한다(이미 쓴 몫은 자동 계산하지 않음).
  IF cardinality(v_desc) > 0 THEN
    PERFORM public.point_charge_reissued_alert('REISSUED_CREDIT_SETTLE_REVIEW', v_request.id, v_order.id, v_source.id, false,
      jsonb_build_object('sources', v_sources, 'recovered', v_recovered, 'refund_amount', p_refund_amount));
  END IF;
  -- [9번] 끝

  RETURN jsonb_build_object(
    'already_completed', false,
    'new_balance', v_new_balance,
    'recovered_credits', v_recovered,
    'remaining_credits', v_remaining_after,
    'user_id', v_request.user_id
  );
END;
$function$;

-- 3. VERIFY ------------------------------------------------------------------------------------------------------
DO $down_verify_charge_limit_300000$
DECLARE
  -- {서명, 29번 전 값}
  v_md5 text[][] := ARRAY[
    ARRAY['public.prepare_payment_order(uuid,uuid,text,uuid,text,text,integer,integer,text,text,text,text,text,timestamp with time zone,integer,integer,text,text)', '93e0bd5e41969f66f296f4353f3feeb9'],
    ARRAY['public.complete_manual_point_charge_refund(uuid,uuid,text,text,integer,integer)', '97967251a6478441c18e748ba322a00c']
  ];
  -- {표, 이름, 29번 전 정의, 검증 상태}
  v_con text[][] := ARRAY[
    ARRAY['public.refund_requests', 'refund_requests_refund_amount_check',
          'CHECK (((refund_amount IS NULL) OR ((refund_amount >= 1) AND (refund_amount <= 100000))))', 'true'],
    ARRAY['public.payment_orders', 'payment_orders_expected_amount_check',
          'CHECK (((expected_amount >= 1) AND (expected_amount <= 100000)))', 'true'],
    ARRAY['public.payment_provider_transactions', 'payment_provider_transactions_paid_amount_check',
          'CHECK (((paid_amount IS NULL) OR ((paid_amount >= 1) AND (paid_amount <= 100000))))', 'true'],
    ARRAY['public.payment_provider_transactions', 'payment_provider_transactions_partial_cancel_amount_check',
          'CHECK (((partial_cancel_amount IS NULL) OR ((partial_cancel_amount >= 1) AND (partial_cancel_amount <= 100000))))', 'true'],
    ARRAY['public.payment_history', 'payment_history_amount_charge_limit',
          'CHECK (((amount >= 0) AND (amount <= 100000)))', 'true'],
    ARRAY['public.pricing_plans', 'pricing_plans_price_charge_limit',
          'CHECK (((price >= 1) AND (price <= 100000))) NOT VALID', 'false']
  ];
  v_got text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_md5, 1) LOOP
    IF to_regprocedure(v_md5[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_md5[i][1]))) <> v_md5[i][2] THEN
      RAISE EXCEPTION 'DOWN VERIFY: % md5 not restored', v_md5[i][1];
    END IF;
    SELECT concat_ws('|', pg_get_userbyid(p.proowner), p.prosecdef, p.proconfig::text, p.proacl::text) INTO v_got
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_md5[i][1]);
    IF v_got IS DISTINCT FROM (SELECT v FROM _b29_down_before WHERE k = 'fn_attrs:' || v_md5[i][1]) THEN
      RAISE EXCEPTION 'DOWN VERIFY: % owner/security/config/grants changed (%)', v_md5[i][1], v_got;
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_con, 1) LOOP
    SELECT pg_get_constraintdef(c.oid) || '/' || c.convalidated INTO v_got
      FROM pg_constraint c WHERE c.conrelid = v_con[i][1]::regclass AND c.conname = v_con[i][2] AND c.contype = 'c';
    IF v_got IS DISTINCT FROM v_con[i][3] || '/' || v_con[i][4] THEN
      RAISE EXCEPTION 'DOWN VERIFY: constraint % (%)', v_con[i][2], v_got;
    END IF;
  END LOOP;
  IF (SELECT md5(string_agg(c.conrelid::regclass::text || '.' || c.conname || '=' || pg_get_constraintdef(c.oid) || '/' || c.convalidated,
                            ',' ORDER BY c.conrelid::regclass::text, c.conname))
        FROM pg_constraint c
       WHERE c.conrelid IN ('public.refund_requests'::regclass, 'public.payment_orders'::regclass, 'public.payment_provider_transactions'::regclass,
                            'public.payment_history'::regclass, 'public.pricing_plans'::regclass)
         AND c.conname NOT IN ('refund_requests_refund_amount_check', 'payment_orders_expected_amount_check', 'payment_provider_transactions_paid_amount_check',
                               'payment_provider_transactions_partial_cancel_amount_check', 'payment_history_amount_charge_limit', 'pricing_plans_price_charge_limit'))
     IS DISTINCT FROM (SELECT v FROM _b29_down_before WHERE k = 'other_constraints') THEN
    RAISE EXCEPTION 'DOWN VERIFY: other constraints on the five tables changed';
  END IF;
END;
$down_verify_charge_limit_300000$;
$rh_src_down$);
SELECT pg_temp.ctx_set('src_texts', $rh_src_texts$DO $bundle29_charge_limit_texts$
DECLARE
  -- [실행 직전 채움] ---------------------------------------------------------------------------------------------
  c_mode constant text := NULL;                 -- 'apply'
  c_deployed_commit constant text := NULL;      -- 운영에 나간 것을 확인한 코드 커밋(MAX_POINT_CHARGE_AMOUNT 300_000)
  c_owner_instruction constant text := NULL;    -- 대표 지시 원문(작업 기록에 그대로 남는다)
  -- -------------------------------------------------------------------------------------------------------------
  c_tag constant text := 'B29_TEXTS';
  c_bundle constant text := 'bundle29_charge_limit_texts';
  -- 금액(글에 적힌 꼴)
  c_amount_before constant text := '100,000';
  c_amount_after constant text := '300,000';
  -- 바꿀 문장 조각(%s = 금액). 이용약관의 두 문장은 띄어쓰기가 다르다('충전 금액' / '충전금액').
  c_terms_a_format constant text := '1회 충전 금액은 %s원 이하입니다.';          -- 이용약관 제6조①
  c_terms_b_format constant text := '1회 충전금액은 %s원 이하이며';              -- 이용약관 끝 '크레딧(충전형 포인트) 이용조건'
  c_refund_format constant text := '1회 충전금액은 %s원 이하로 제한됩니다.';    -- 취소/환불정책
  c_product_format constant text := '1회 최대 %s원까지 충전할 수 있습니다';      -- 결제 동의 product 글(point_charge_policy.checkoutItems.product)
  -- 문서 전체에 옛 금액이 나오는 횟수(2026-12-01 운영 DB 에서 센 값)
  c_count_terms constant integer := 2;
  c_count_refund constant integer := 1;
  c_count_point constant integer := 1;
  -- 29번 마이그레이션의 새 함수 지문(그 파일의 VERIFY 값과 같다 — 계약 시험이 대조)
  c_prepare_md5 constant text := 'da88120a29d627b4777bf038beb97eb9';
  c_manual_refund_md5 constant text := 'cb3000ac1d369700ba46b23dd97e56a3';

  v_actor uuid;
  v_upcoming jsonb;
  v_footer jsonb;
  v_footer_before jsonb;
  v_terms text;
  v_refund text;
  v_terms_new text;
  v_refund_new text;
  v_point jsonb;
  v_point_new jsonb;
  v_product text;
  v_product_new text;
  v_version integer;
  v_market jsonb;
  v_fp_market text;
  v_fp_point text;
  v_fp_point_new text;
  v_in_fingerprint boolean;
  v_consent_items text;
  v_snap_before integer;
  v_audit_before jsonb;
  v_audit_after jsonb;
  v_count integer;
BEGIN
  -- 1. 상수 ─────────────────────────────────────────────────────────────────────────────────────────────────────
  IF c_mode IS DISTINCT FROM 'apply' THEN
    RAISE EXCEPTION '%: set c_mode to apply', c_tag;
  END IF;
  IF c_deployed_commit IS NULL OR c_deployed_commit !~ '^[0-9a-f]{7,40}$' THEN
    RAISE EXCEPTION '%: c_deployed_commit must be the deployed code commit (7~40 hex)', c_tag;
  END IF;
  IF c_owner_instruction IS NULL OR btrim(c_owner_instruction) = '' THEN
    RAISE EXCEPTION '%: c_owner_instruction is empty — write the owner instruction as said', c_tag;
  END IF;

  -- 2. 사전 검사 ─────────────────────────────────────────────────────────────────────────────────────────────────
  SELECT value INTO v_upcoming FROM public.system_settings WHERE key = 'policy_upcoming_documents';
  IF v_upcoming IS NOT NULL AND (v_upcoming ->> 'status') = 'upcoming' THEN
    RAISE EXCEPTION '%: a policy revision is in its notice period (policy_upcoming_documents upcoming) — documents are locked', c_tag;
  END IF;
  IF to_regprocedure('public.prepare_payment_order(uuid,uuid,text,uuid,text,text,integer,integer,text,text,text,text,text,timestamp with time zone,integer,integer,text,text)') IS NULL
     OR md5(pg_get_functiondef('public.prepare_payment_order(uuid,uuid,text,uuid,text,text,integer,integer,text,text,text,text,text,timestamp with time zone,integer,integer,text,text)'::regprocedure)) <> c_prepare_md5
     OR md5(pg_get_functiondef('public.complete_manual_point_charge_refund(uuid,uuid,text,text,integer,integer)'::regprocedure)) <> c_manual_refund_md5
     OR (SELECT count(*) FROM pg_constraint c
          WHERE c.contype = 'c' AND pg_get_constraintdef(c.oid) ~ '<= 300000\)'
            AND c.conname IN ('refund_requests_refund_amount_check', 'payment_orders_expected_amount_check', 'payment_provider_transactions_paid_amount_check',
                              'payment_provider_transactions_partial_cancel_amount_check', 'payment_history_amount_charge_limit', 'pricing_plans_price_charge_limit')) <> 6 THEN
    RAISE EXCEPTION '%: bundle 29 migration (20261229100000) not applied', c_tag;
  END IF;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;

  SELECT value INTO v_footer FROM public.system_settings WHERE key = 'site_footer_content' FOR UPDATE;
  v_footer_before := v_footer;
  v_terms := v_footer #>> '{policyDocuments,serviceTerms,content}';
  v_refund := v_footer #>> '{policyDocuments,refundPolicy,content}';
  SELECT value INTO v_point FROM public.system_settings WHERE key = 'point_charge_policy' FOR UPDATE;
  v_product := v_point #>> '{checkoutItems,product}';
  IF v_terms IS NULL OR v_refund IS NULL OR v_product IS NULL THEN
    RAISE EXCEPTION '%: serviceTerms / refundPolicy / point_charge_policy.checkoutItems.product missing', c_tag;
  END IF;
  IF jsonb_typeof(v_point -> 'version') IS DISTINCT FROM 'number' OR (v_point ->> 'version') !~ '^[0-9]+$'
     OR jsonb_typeof(v_point -> 'consentFormat') IS DISTINCT FROM 'number' OR (v_point ->> 'consentFormat')::numeric <> 2
     OR public.point_charge_refund_days() IS NULL THEN
    RAISE EXCEPTION '%: point_charge_policy version / consentFormat 2 / refundDays not as expected', c_tag;
  END IF;
  v_version := (v_point ->> 'version')::integer;

  -- 3. 조각이 각각 정확히 1번, 문서 전체의 옛 금액 개수 ─────────────────────────────────────────────────────────────────
  IF (length(v_terms) - length(replace(v_terms, format(c_terms_a_format, c_amount_before), ''))) / length(format(c_terms_a_format, c_amount_before)) <> 1
     OR (length(v_terms) - length(replace(v_terms, format(c_terms_b_format, c_amount_before), ''))) / length(format(c_terms_b_format, c_amount_before)) <> 1
     OR (length(v_terms) - length(replace(v_terms, c_amount_before, ''))) / length(c_amount_before) <> c_count_terms THEN
    RAISE EXCEPTION '%: serviceTerms sentences not found exactly once (or other % amounts exist)', c_tag, c_amount_before;
  END IF;
  IF (length(v_refund) - length(replace(v_refund, format(c_refund_format, c_amount_before), ''))) / length(format(c_refund_format, c_amount_before)) <> 1
     OR (length(v_refund) - length(replace(v_refund, c_amount_before, ''))) / length(c_amount_before) <> c_count_refund THEN
    RAISE EXCEPTION '%: refundPolicy sentence not found exactly once (or other % amounts exist)', c_tag, c_amount_before;
  END IF;
  IF (length(v_product) - length(replace(v_product, format(c_product_format, c_amount_before), ''))) / length(format(c_product_format, c_amount_before)) <> 1
     OR (length(v_point::text) - length(replace(v_point::text, c_amount_before, ''))) / length(c_amount_before) <> c_count_point THEN
    RAISE EXCEPTION '%: point_charge_policy product sentence not found exactly once (or other % amounts exist)', c_tag, c_amount_before;
  END IF;
  v_terms_new := replace(replace(v_terms, format(c_terms_a_format, c_amount_before), format(c_terms_a_format, c_amount_after)),
                         format(c_terms_b_format, c_amount_before), format(c_terms_b_format, c_amount_after));
  v_refund_new := replace(v_refund, format(c_refund_format, c_amount_before), format(c_refund_format, c_amount_after));
  v_product_new := replace(v_product, format(c_product_format, c_amount_before), format(c_product_format, c_amount_after));
  v_point_new := jsonb_set(v_point, '{checkoutItems,product}', to_jsonb(v_product_new)) || jsonb_build_object('version', v_version + 1);

  -- 실행 전 값(VERIFY 와 대조): 결제 동의 지문 두 가지, 가입 동의 항목, 사본 수, 작업 기록 건수
  SELECT value INTO v_market FROM public.system_settings WHERE key = 'market_purchase_policy';
  v_fp_market := public.build_checkout_consent_v2('market', v_market, public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256';
  v_fp_point := public.build_checkout_consent_v2('point_charge', v_point, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256';
  IF v_fp_point IS NULL THEN
    RAISE EXCEPTION '%: point charge consent bundle is closed before the change', c_tag;
  END IF;
  SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) INTO v_consent_items FROM public.signup_consent_items i;
  SELECT count(*) INTO v_snap_before FROM public.policy_document_snapshots;
  SELECT jsonb_object_agg(a, (SELECT count(*) FROM public.admin_audit_log l WHERE l.action = a)) INTO v_audit_before
    FROM unnest(ARRAY['site_footer_save', 'point_charge_policy_update']) a;
  -- 관리자 저장과 같은 규칙: 지문에 드는 칸(2판은 consentItems 의 textKeys)이면 changed_texts 에서 뺀다(전후 지문이 기록된다)
  v_in_fingerprint := EXISTS (SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(v_point -> 'consentItems') = 'array' THEN v_point -> 'consentItems' ELSE '[]'::jsonb END) it,
                                         jsonb_array_elements_text(CASE WHEN jsonb_typeof(it -> 'textKeys') = 'array' THEN it -> 'textKeys' ELSE '[]'::jsonb END) k
                               WHERE k = 'checkoutItems' OR k LIKE 'checkoutItems.%');

  -- 4. 저장 ─────────────────────────────────────────────────────────────────────────────────────────────────────
  -- 약관 본문(site_footer_content 는 한 번만 UPDATE — 사본 트리거가 바뀐 문서마다 1행)
  UPDATE public.system_settings
     SET value = jsonb_set(jsonb_set(value, '{policyDocuments,serviceTerms,content}', to_jsonb(v_terms_new)),
                           '{policyDocuments,refundPolicy,content}', to_jsonb(v_refund_new)),
         updated_at = now()
   WHERE key = 'site_footer_content';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION '%: site_footer_content update rows %', c_tag, v_count;
  END IF;
  -- 충전 정책(관리자 저장 savePointChargePolicyTexts 와 같게: version +1, version·환불 기간이 읽은 때와 같을 때만)
  UPDATE public.system_settings SET value = v_point_new, updated_at = now()
   WHERE key = 'point_charge_policy' AND value ->> 'version' = v_version::text AND value ->> 'refundDays' = v_point ->> 'refundDays';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION '%: point_charge_policy update rows %', c_tag, v_count;
  END IF;
  v_fp_point_new := public.build_checkout_consent_v2('point_charge', v_point_new, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256';
  -- 작업 기록
  PERFORM public.record_admin_audit(v_actor, 'site_footer_save', 'site_footer', 'site_footer_content', NULL, NULL,
    '29번 1회 충전 한도 문구(100,000원 → 300,000원) — 이용약관·취소/환불정책 — SQL 스크립트 supabase/scripts/20261229_bundle29_charge_limit_texts.sql',
    jsonb_build_object('bundle', c_bundle,
      'before', jsonb_build_object('serviceTerms', v_terms, 'refundPolicy', v_refund),
      'before_md5', jsonb_build_object('serviceTerms', md5(v_terms), 'refundPolicy', md5(v_refund)),
      'after_md5', jsonb_build_object('serviceTerms', md5(v_terms_new), 'refundPolicy', md5(v_refund_new)),
      'amount_before', c_amount_before, 'amount_after', c_amount_after,
      'deployed_commit', c_deployed_commit, 'owner_instruction', c_owner_instruction,
      'saved_at', to_jsonb(clock_timestamp())),
    NULL);
  PERFORM public.record_admin_audit(v_actor, 'point_charge_policy_update', 'system_settings', 'point_charge_policy', NULL, NULL,
    '29번 1회 충전 한도 문구(100,000원 → 300,000원) — 결제 동의 product 글 — SQL 스크립트 supabase/scripts/20261229_bundle29_charge_limit_texts.sql',
    jsonb_build_object(
      'changed_keys', jsonb_build_array('checkoutItems'),
      'changed_texts', CASE WHEN v_in_fingerprint THEN '{}'::jsonb
                            ELSE jsonb_build_object('checkoutItems', jsonb_build_object('before', v_point -> 'checkoutItems', 'after', v_point_new -> 'checkoutItems')) END,
      'consent_format', (v_point ->> 'consentFormat')::integer,
      'version_before', v_version, 'version_after', v_version + 1,
      'refund_days', public.point_charge_refund_days(),
      'notice_sha256_before', v_fp_point, 'notice_sha256_after', v_fp_point_new,
      'bundle', c_bundle, 'product_before', v_product, 'product_after', v_product_new,
      'deployed_commit', c_deployed_commit, 'saved_at', to_jsonb(clock_timestamp())),
    NULL);

  -- 5. VERIFY ───────────────────────────────────────────────────────────────────────────────────────────────────
  SELECT value INTO v_footer FROM public.system_settings WHERE key = 'site_footer_content';
  IF (v_footer #>> '{policyDocuments,serviceTerms,content}') IS DISTINCT FROM v_terms_new
     OR (v_footer #>> '{policyDocuments,refundPolicy,content}') IS DISTINCT FROM v_refund_new THEN
    RAISE EXCEPTION 'VERIFY: saved documents differ';
  END IF;
  -- 고친 곳 밖은 그대로: 약관 묶음의 다른 키·개인정보처리방침, 조각을 거꾸로 바꾸면 옛 본문
  IF (v_footer #- '{policyDocuments,serviceTerms,content}' #- '{policyDocuments,refundPolicy,content}')
     IS DISTINCT FROM (v_footer_before #- '{policyDocuments,serviceTerms,content}' #- '{policyDocuments,refundPolicy,content}')
     OR replace(replace(v_terms_new, format(c_terms_a_format, c_amount_after), format(c_terms_a_format, c_amount_before)),
                format(c_terms_b_format, c_amount_after), format(c_terms_b_format, c_amount_before)) IS DISTINCT FROM v_terms
     OR replace(v_refund_new, format(c_refund_format, c_amount_after), format(c_refund_format, c_amount_before)) IS DISTINCT FROM v_refund THEN
    RAISE EXCEPTION 'VERIFY: text outside the amount sentences changed';
  END IF;
  IF strpos(v_terms_new, c_amount_before) > 0 OR strpos(v_refund_new, c_amount_before) > 0
     OR (length(v_terms_new) - length(replace(v_terms_new, c_amount_after, ''))) / length(c_amount_after)
        <> (length(v_terms) - length(replace(v_terms, c_amount_after, ''))) / length(c_amount_after) + c_count_terms
     OR (length(v_refund_new) - length(replace(v_refund_new, c_amount_after, ''))) / length(c_amount_after)
        <> (length(v_refund) - length(replace(v_refund, c_amount_after, ''))) / length(c_amount_after) + c_count_refund THEN
    RAISE EXCEPTION 'VERIFY: old amount left in documents';
  END IF;
  -- 사본: 바뀐 문서마다 1개(모두 +2), 마지막 사본 = 새 본문
  IF (SELECT count(*) FROM public.policy_document_snapshots) - v_snap_before <> 2
     OR (SELECT content_sha256 FROM public.policy_document_snapshots WHERE doc_key = 'serviceTerms' ORDER BY seq DESC LIMIT 1)
        IS DISTINCT FROM encode(sha256(convert_to(v_terms_new, 'UTF8')), 'hex')
     OR (SELECT content_sha256 FROM public.policy_document_snapshots WHERE doc_key = 'refundPolicy' ORDER BY seq DESC LIMIT 1)
        IS DISTINCT FROM encode(sha256(convert_to(v_refund_new, 'UTF8')), 'hex') THEN
    RAISE EXCEPTION 'VERIFY: policy document snapshots';
  END IF;
  -- 충전 정책: product 와 version 만 바뀜, 옛 금액 0번
  v_point_new := (SELECT value FROM public.system_settings WHERE key = 'point_charge_policy');
  IF (v_point_new - 'version' - 'checkoutItems') IS DISTINCT FROM (v_point - 'version' - 'checkoutItems')
     OR ((v_point_new -> 'checkoutItems') - 'product') IS DISTINCT FROM ((v_point -> 'checkoutItems') - 'product')
     OR (v_point_new #>> '{checkoutItems,product}') IS DISTINCT FROM v_product_new
     OR (v_point_new ->> 'version')::integer <> v_version + 1
     OR strpos(v_point_new::text, c_amount_before) > 0
     OR replace(v_product_new, format(c_product_format, c_amount_after), format(c_product_format, c_amount_before)) IS DISTINCT FROM v_product THEN
    RAISE EXCEPTION 'VERIFY: point_charge_policy';
  END IF;
  -- 지문: 충전은 새 값(묶음이 열려 있음)·자료는 그대로
  IF v_fp_point_new IS NULL OR v_fp_point_new = v_fp_point
     OR (public.build_checkout_consent_v2('point_charge', v_point_new, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256') IS DISTINCT FROM v_fp_point_new
     OR (public.build_checkout_consent_v2('market', (SELECT value FROM public.system_settings WHERE key = 'market_purchase_policy'), public.market_purchase_refund_days())
           -> 'details' ->> 'noticeSha256') IS DISTINCT FROM v_fp_market THEN
    RAISE EXCEPTION 'VERIFY: checkout consent fingerprints (point % → %)', v_fp_point, v_fp_point_new;
  END IF;
  -- 가입 동의 항목: 판·본문 그대로(재동의 없음)
  IF (SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) FROM public.signup_consent_items i) IS DISTINCT FROM v_consent_items THEN
    RAISE EXCEPTION 'VERIFY: signup consent items changed';
  END IF;
  -- 작업 기록: 종류마다 1건씩
  SELECT jsonb_object_agg(a, (SELECT count(*) FROM public.admin_audit_log l WHERE l.action = a)) INTO v_audit_after
    FROM unnest(ARRAY['site_footer_save', 'point_charge_policy_update']) a;
  IF EXISTS (SELECT 1 FROM jsonb_each_text(v_audit_after) e WHERE e.value::integer <> (v_audit_before ->> e.key)::integer + 1)
     OR (SELECT count(*) FROM public.admin_audit_log WHERE action IN ('site_footer_save', 'point_charge_policy_update') AND details ->> 'bundle' = c_bundle
          AND (details ->> 'saved_at')::timestamptz >= now()) <> 2 THEN
    RAISE EXCEPTION 'VERIFY: audit rows (before %, after %)', v_audit_before, v_audit_after;
  END IF;

  RAISE NOTICE 'B29_TEXTS OK: serviceTerms md5 %, refundPolicy md5 %, point_charge_policy v%, point fingerprint % → %',
    md5(v_terms_new), md5(v_refund_new), v_version + 1, v_fp_point, v_fp_point_new;
END;
$bundle29_charge_limit_texts$;$rh_src_texts$);
SELECT pg_temp.ctx_set('src_revert', $rh_src_revert$DO $revert29$
DECLARE
  a jsonb; b jsonb; f jsonb; p jsonb; v_actor uuid; n integer;
BEGIN
  SELECT details INTO a FROM public.admin_audit_log WHERE action = 'site_footer_save' AND details ->> 'bundle' = 'bundle29_charge_limit_texts'
   ORDER BY created_at DESC LIMIT 1;
  SELECT details INTO b FROM public.admin_audit_log WHERE action = 'point_charge_policy_update' AND details ->> 'bundle' = 'bundle29_charge_limit_texts'
   ORDER BY created_at DESC LIMIT 1;
  IF a IS NULL OR b IS NULL THEN RAISE EXCEPTION 'REVERT: bundle29_charge_limit_texts audit rows missing'; END IF;
  IF EXISTS (SELECT 1 FROM public.pricing_plans WHERE price > 100000) THEN
    RAISE EXCEPTION 'REVERT: plans over 100000 exist — reprice them to 100000 or less first (deactivating is not enough)';
  END IF;
  SELECT p2.id INTO v_actor FROM public.profiles p2 JOIN auth.users u ON u.id = p2.id
   WHERE p2.is_admin IS TRUE AND p2.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL ORDER BY u.last_sign_in_at DESC LIMIT 1;
  SELECT value INTO f FROM public.system_settings WHERE key = 'site_footer_content' FOR UPDATE;
  IF md5(f #>> '{policyDocuments,serviceTerms,content}') <> a #>> '{after_md5,serviceTerms}'
     OR md5(f #>> '{policyDocuments,refundPolicy,content}') <> a #>> '{after_md5,refundPolicy}' THEN
    RAISE EXCEPTION 'REVERT: documents changed after bundle29_charge_limit_texts — merge by hand';
  END IF;
  SELECT value INTO p FROM public.system_settings WHERE key = 'point_charge_policy' FOR UPDATE;
  IF (p #>> '{checkoutItems,product}') IS DISTINCT FROM (b ->> 'product_after') THEN
    RAISE EXCEPTION 'REVERT: point_charge_policy.checkoutItems.product changed after bundle29_charge_limit_texts — merge by hand';
  END IF;
  UPDATE public.system_settings SET value = jsonb_set(jsonb_set(value,
      '{policyDocuments,serviceTerms,content}', a #> '{before,serviceTerms}'), '{policyDocuments,refundPolicy,content}', a #> '{before,refundPolicy}'), updated_at = now()
   WHERE key = 'site_footer_content';
  UPDATE public.system_settings SET value = jsonb_set(value, '{checkoutItems,product}', b -> 'product_before')
                                            || jsonb_build_object('version', (value ->> 'version')::integer + 1), updated_at = now()
   WHERE key = 'point_charge_policy' AND value ->> 'version' = p ->> 'version';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'REVERT: point_charge_policy update rows %', n; END IF;
  PERFORM public.record_admin_audit(v_actor, 'site_footer_save', 'site_footer', 'site_footer_content', NULL, NULL, '29번 충전 한도 문구 되돌리기',
    jsonb_build_object('bundle', 'bundle29_charge_limit_texts_revert', 'restored_md5', a -> 'before_md5'), NULL);
  PERFORM public.record_admin_audit(v_actor, 'point_charge_policy_update', 'system_settings', 'point_charge_policy', NULL, NULL, '29번 충전 한도 문구 되돌리기',
    jsonb_build_object('bundle', 'bundle29_charge_limit_texts_revert', 'changed_keys', jsonb_build_array('checkoutItems'),
      'version_before', (p ->> 'version')::integer, 'version_after', (p ->> 'version')::integer + 1), NULL);
END;
$revert29$;$rh_src_revert$);

-- ===== 29번 마이그레이션: 운영에 아직 없을 때만 사본을 적용한다(문구 스크립트의 사전 검사가 29번을 요구한다) =====
DO $rh_apply_if_needed$
BEGIN
  IF pg_temp.md5_of('public.prepare_payment_order(uuid,uuid,text,uuid,text,text,integer,integer,text,text,text,text,text,timestamp with time zone,integer,integer,text,text)') = '93e0bd5e41969f66f296f4353f3feeb9' THEN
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

-- ===== B0: 문구 스크립트 전 상태와 경우 밖 값(경우가 끝난 뒤 대조) =====
DO $rh_setup_texts$
DECLARE
  v_point jsonb := (SELECT value FROM public.system_settings WHERE key = 'point_charge_policy');
  v_fp text := public.build_checkout_consent_v2('point_charge', v_point, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256';
BEGIN
  IF v_fp IS DISTINCT FROM '86cfa14430d0213ac8479d280b32e7a2c1a26e1815a47a55f0f7db87dabd7f22' THEN
    RAISE EXCEPTION 'RH FAIL [B0] 지금 충전 동의 지문(%)이 고정 벡터(%)와 다르다 — 운영 충전 정책이 바뀌었다. 고정 벡터를 다시 만든 뒤 돌린다', v_fp, '86cfa14430d0213ac8479d280b32e7a2c1a26e1815a47a55f0f7db87dabd7f22';
  END IF;
  IF EXISTS (SELECT 1 FROM public.pricing_plans WHERE price > 100000) THEN
    RAISE EXCEPTION 'RH FAIL [B0] 100,000원을 넘는 요금제가 이미 있다(문구 스크립트 전에는 만들지 않는다 — 계획 3절 3)';
  END IF;
  PERFORM pg_temp.ctx_set('texts_state', concat_ws('|',
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'site_footer_content'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'point_charge_policy'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'market_purchase_policy'),
      (SELECT count(*) FROM public.system_settings WHERE key = 'policy_upcoming_documents'),
      (SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) FROM public.signup_consent_items i),
      (SELECT count(*) FROM public.policy_document_snapshots),
      (SELECT count(*) FROM public.point_charge_checkout_acks),
      (SELECT count(*) FROM public.pricing_plans),
      (SELECT count(*) FROM public.admin_audit_log)));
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

DO $rh_b1$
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

    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_texts')), 'ERR B29_TEXTS: set c_mode to apply', 'B1', '상수가 비어 있으면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';'),
      'ERR B29_TEXTS: c_deployed_commit', 'B1', '배포 커밋이 없으면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';',
      'c_deployed_commit constant text := NULL;', 'c_deployed_commit constant text := ''0123abc'';'), 'ERR B29_TEXTS: c_owner_instruction is empty', 'B1', '대표 지시 원문이 없으면 멈춤');
    v_s := (SELECT string_agg(md5(value::text), '|' ORDER BY key) FROM public.system_settings WHERE key IN ('site_footer_content', 'point_charge_policy'));
    -- 문장 조각이 2번(이용약관 제6조① 문장을 하나 더) → 멈춤
    UPDATE public.system_settings SET value = jsonb_set(value, '{policyDocuments,serviceTerms,content}',
      to_jsonb((value #>> '{policyDocuments,serviceTerms,content}') || chr(10) || '1회 충전 금액은 100,000원 이하입니다.')) WHERE key = 'site_footer_content';
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';', 'c_deployed_commit constant text := NULL;', 'c_deployed_commit constant text := ''0123abc'';', 'c_owner_instruction constant text := NULL;', 'c_owner_instruction constant text := ''rh29 리허설 — 대표 지시 원문 자리'';'), 'ERR B29_TEXTS: serviceTerms sentences not found exactly once', 'B1',
      '이용약관 문장 조각이 2번이면 멈춤');
    -- 환불정책에 다른 100,000 이 하나 더 → 멈춤(관리자가 고친 글을 덮지 않는다)
    UPDATE public.system_settings SET value = jsonb_set(jsonb_set(value, '{policyDocuments,serviceTerms,content}', to_jsonb(replace(value #>> '{policyDocuments,serviceTerms,content}',
        chr(10) || '1회 충전 금액은 100,000원 이하입니다.', ''))), '{policyDocuments,refundPolicy,content}',
      to_jsonb((value #>> '{policyDocuments,refundPolicy,content}') || chr(10) || '예: 100,000원')) WHERE key = 'site_footer_content';
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';', 'c_deployed_commit constant text := NULL;', 'c_deployed_commit constant text := ''0123abc'';', 'c_owner_instruction constant text := NULL;', 'c_owner_instruction constant text := ''rh29 리허설 — 대표 지시 원문 자리'';'), 'ERR B29_TEXTS: refundPolicy sentence not found exactly once', 'B1',
      '환불정책의 100,000 개수가 다르면 멈춤');
    -- 결제 동의 product 글에 조각이 없음(0번) → 멈춤
    UPDATE public.system_settings SET value = jsonb_set(value, '{policyDocuments,refundPolicy,content}', to_jsonb(replace(value #>> '{policyDocuments,refundPolicy,content}',
      chr(10) || '예: 100,000원', ''))) WHERE key = 'site_footer_content';
    UPDATE public.system_settings SET value = jsonb_set(value, '{checkoutItems,product}', to_jsonb(replace(value #>> '{checkoutItems,product}',
      '1회 최대 100,000원까지 충전할 수 있습니다', '1회 최대 100,000원까지 충전 가능합니다'))) WHERE key = 'point_charge_policy';
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';', 'c_deployed_commit constant text := NULL;', 'c_deployed_commit constant text := ''0123abc'';', 'c_owner_instruction constant text := NULL;', 'c_owner_instruction constant text := ''rh29 리허설 — 대표 지시 원문 자리'';'), 'ERR B29_TEXTS: point_charge_policy product sentence not found exactly once', 'B1',
      '결제 동의 글의 조각이 0번이면 멈춤');
    UPDATE public.system_settings SET value = jsonb_set(value, '{checkoutItems,product}', to_jsonb(replace(value #>> '{checkoutItems,product}',
      '1회 최대 100,000원까지 충전 가능합니다', '1회 최대 100,000원까지 충전할 수 있습니다'))) WHERE key = 'point_charge_policy';
    v_log := v_log || pg_temp.ensure((SELECT string_agg(md5(value::text), '|' ORDER BY key) FROM public.system_settings WHERE key IN ('site_footer_content', 'point_charge_policy')) IS NOT DISTINCT FROM v_s, 'B1', '(경우 안) 고쳐 본 글을 모두 되돌림 — 멈춘 실행은 문서·충전 정책을 바꾸지 않았다');
    -- 29번이 없으면(거래 안 down 뒤) → 멈춤
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_down')), 'OK', 'B1', '(경우 안) 29번 down');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';', 'c_deployed_commit constant text := NULL;', 'c_deployed_commit constant text := ''0123abc'';', 'c_owner_instruction constant text := NULL;', 'c_owner_instruction constant text := ''rh29 리허설 — 대표 지시 원문 자리'';'), 'ERR B29_TEXTS: bundle 29 migration (20261229100000) not applied', 'B1',
      '29번 마이그레이션이 없으면 멈춤');
    -- 게시 중인 개정(고지 기간) → 멈춤(이 검사가 가장 먼저라 29번 down 상태여도 이 글로 멈춘다)
    IF EXISTS (SELECT 1 FROM public.system_settings WHERE key = 'policy_upcoming_documents') THEN
      UPDATE public.system_settings SET value = value || '{"status": "upcoming"}'::jsonb WHERE key = 'policy_upcoming_documents';
    ELSE
      INSERT INTO public.system_settings (key, value) VALUES ('policy_upcoming_documents', '{"status": "upcoming"}'::jsonb);
    END IF;
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';', 'c_deployed_commit constant text := NULL;', 'c_deployed_commit constant text := ''0123abc'';', 'c_owner_instruction constant text := NULL;', 'c_owner_instruction constant text := ''rh29 리허설 — 대표 지시 원문 자리'';'), 'ERR B29_TEXTS: a policy revision is in its notice period', 'B1',
      '게시 중인 개정이 있으면 멈춤');
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'B1', m FROM unnest(v_log) m;
END
$rh_b1$;

DO $rh_b2$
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

    v_p1 := pg_temp.fake_plan(300000, true);
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';', 'c_deployed_commit constant text := NULL;', 'c_deployed_commit constant text := ''0123abc'';', 'c_owner_instruction constant text := NULL;', 'c_owner_instruction constant text := ''rh29 리허설 — 대표 지시 원문 자리'';'), 'OK', 'B2', '문구 스크립트 실행(VERIFY 통과)');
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
    v_log := v_log || pg_temp.ensure(v_s = '48b6ea7534e9ed4452f249adbf75246b8f14e919a6bbeecbd6ea6cca46ca14ce', 'B2', '새 충전 동의 지문 = TS 고정 벡터: ' || coalesce(v_s, 'NULL'));
    v_log := v_log || pg_temp.ensure((public.build_checkout_consent_v2('market', (SELECT value FROM public.system_settings WHERE key = 'market_purchase_policy'),
        public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256') IS NOT DISTINCT FROM pg_temp.ctx('fp_market'), 'B2', '자료 동의 지문 그대로');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.admin_audit_log WHERE action = 'point_charge_policy_update' AND details ->> 'bundle' = 'bundle29_charge_limit_texts'
        AND details ->> 'notice_sha256_before' = '86cfa14430d0213ac8479d280b32e7a2c1a26e1815a47a55f0f7db87dabd7f22' AND details ->> 'notice_sha256_after' = '48b6ea7534e9ed4452f249adbf75246b8f14e919a6bbeecbd6ea6cca46ca14ce'
        AND details -> 'changed_keys' = '["checkoutItems"]'::jsonb AND (details ->> 'consent_format')::integer = 2
        AND (details ->> 'version_after')::integer = (details ->> 'version_before')::integer + 1) = 1
      AND (SELECT count(*) FROM public.admin_audit_log WHERE action = 'site_footer_save' AND details ->> 'bundle' = 'bundle29_charge_limit_texts'
        AND details ->> 'deployed_commit' = '0123abc') = 1, 'B2', '작업 기록 두 건(관리자 저장과 같은 action·details 키, 전후 지문)');
    v_log := v_log || pg_temp.ensure((SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) FROM public.signup_consent_items i)
      = pg_temp.ctx('consent_items'), 'B2', '가입 동의 항목 판·본문 그대로(재동의 없음): ' || (SELECT string_agg(i.key || ' v' || i.version, ',' ORDER BY i.key) FROM public.signup_consent_items i));
    -- 결제 화면을 열어 둔 회원(옛 지문)은 NOTICE_CHANGED, 새 지문은 기록된다(서비스 키, 300,000원 요금제)
    SET LOCAL ROLE service_role;
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format('SELECT public.record_point_charge_checkout_ack(%L::uuid, %L::uuid, %L::uuid, 300000, 300000, %L) - %L',
      v_u, gen_random_uuid(), v_p1, '86cfa14430d0213ac8479d280b32e7a2c1a26e1815a47a55f0f7db87dabd7f22', 'details')), 'OK {"ok": false, "code": "NOTICE_CHANGED"', 'B2',
      'service_role: 옛 지문으로 충전 동의 → NOTICE_CHANGED');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format('SELECT public.record_point_charge_checkout_ack(%L::uuid, %L::uuid, %L::uuid, 300000, 300000, %L)',
      v_u, gen_random_uuid(), v_p1, '48b6ea7534e9ed4452f249adbf75246b8f14e919a6bbeecbd6ea6cca46ca14ce')), 'OK {"ok": true, "replay": false', 'B2', 'service_role: 새 지문으로 300,000원 요금제 충전 동의 기록');
    RESET ROLE;
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_texts'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';', 'c_deployed_commit constant text := NULL;', 'c_deployed_commit constant text := ''0123abc'';', 'c_owner_instruction constant text := NULL;', 'c_owner_instruction constant text := ''rh29 리허설 — 대표 지시 원문 자리'';'), 'ERR B29_TEXTS: serviceTerms sentences not found exactly once', 'B2',
      '두 번 돌리면 멈춤');
    -- 되돌리기 블록(머리말 주석)
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_revert')), 'ERR REVERT: plans over 100000 exist', 'B2', '되돌리기: 100,000원 넘는 요금제가 있으면 멈춤');
    UPDATE public.pricing_plans SET price = 9900, credits = 9900 WHERE id = v_p1;
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_revert')), 'OK', 'B2', '되돌리기 블록 실행');
    v_log := v_log || pg_temp.ensure((SELECT md5(value #>> '{policyDocuments,serviceTerms,content}') || ' / ' || md5(value #>> '{policyDocuments,refundPolicy,content}')
        FROM public.system_settings WHERE key = 'site_footer_content') = pg_temp.ctx('docs_md5'), 'B2', '되돌린 문서 md5 = 실행 전');
    v_j := (SELECT value FROM public.system_settings WHERE key = 'point_charge_policy');
    v_log := v_log || pg_temp.ensure((v_j ->> 'version')::integer = pg_temp.ctx('point_version')::integer + 2
      AND public.build_checkout_consent_v2('point_charge', v_j, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256' = '86cfa14430d0213ac8479d280b32e7a2c1a26e1815a47a55f0f7db87dabd7f22', 'B2',
      '되돌린 충전 정책: 지문이 실행 전과 같고 version 은 내리지 않고 +1');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_revert')), 'ERR REVERT: documents changed after bundle29_charge_limit_texts', 'B2',
      '되돌리기를 두 번 돌리면 멈춤(지금 값이 스크립트 결과와 다름)');
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'B2', m FROM unnest(v_log) m;
END
$rh_b2$;

DO $rh_leftover_texts$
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

    v_log := v_log || pg_temp.ensure((concat_ws('|',
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'site_footer_content'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'point_charge_policy'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'market_purchase_policy'),
      (SELECT count(*) FROM public.system_settings WHERE key = 'policy_upcoming_documents'),
      (SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) FROM public.signup_consent_items i),
      (SELECT count(*) FROM public.policy_document_snapshots),
      (SELECT count(*) FROM public.point_charge_checkout_acks),
      (SELECT count(*) FROM public.pricing_plans),
      (SELECT count(*) FROM public.admin_audit_log))) IS NOT DISTINCT FROM pg_temp.ctx('texts_state')
      AND (SELECT count(*) FROM public.pricing_plans WHERE name = 'rh29 리허설 요금제') = 0, 'Z',
      '문서·충전/자료 정책·게시 행·동의 항목·사본 수·충전 동의 기록·요금제·작업 기록은 경우 밖에서 바뀌지 않음(ROLLBACK 전, 사본 일련번호는 세지 않음)');
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'Z', m FROM unnest(v_log) m;
END
$rh_leftover_texts$;

SELECT n, test, msg, payload FROM _rh_log ORDER BY n;
ROLLBACK;
