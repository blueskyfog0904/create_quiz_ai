-- 29번 묶음 되돌리기: supabase/migrations/20261229100000_charge_limit_300000.sql 을 거꾸로(계획 docs/plan-bundle29-charge-limit.md 2절 1·3절).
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
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';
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
