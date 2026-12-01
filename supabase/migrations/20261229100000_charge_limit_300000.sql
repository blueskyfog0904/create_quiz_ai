-- 29번 묶음: 1회 충전(결제) 한도 100,000원 → 300,000원(계획 docs/plan-bundle29-charge-limit.md 2절 1).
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
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';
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
