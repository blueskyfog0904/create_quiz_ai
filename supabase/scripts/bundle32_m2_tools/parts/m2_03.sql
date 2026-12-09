
-- 7. 주문·고지(계획 5-1) ---------------------------------------------------------------------------------------
-- 7-1. 결제 전 고지 정본 문구. market_pass_content.checkout.checkoutItems(문자열 또는 문자열 배열 — 배열은 줄바꿈으로 잇는다)의 자리표시를
--   상품·설정 값으로 채운다: {과목} {가격} {기간} {하루상한} {환불기간}. 화면은 이 글을 그대로 보이고 지문(sha256)을 돌려보낸다.
CREATE OR REPLACE FUNCTION public.build_market_pass_checkout_notice(p_product_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_build_market_pass_checkout_notice$
DECLARE
  v_product public.market_pass_products%ROWTYPE;
  v_policy jsonb;
  v_items jsonb;
  v_text text;
BEGIN
  SELECT * INTO v_product FROM public.market_pass_products WHERE id = p_product_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_NOT_FOUND');
  END IF;
  v_policy := public.market_pass_policy_value();
  SELECT s.value #> '{checkout,checkoutItems}' INTO v_items FROM public.system_settings s WHERE s.key = 'market_pass_content';
  IF jsonb_typeof(v_items) = 'string' THEN
    v_text := v_items #>> '{}';
  ELSIF jsonb_typeof(v_items) = 'array' AND jsonb_array_length(v_items) > 0
        AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_items) e WHERE jsonb_typeof(e) <> 'string') THEN
    SELECT string_agg(e.value #>> '{}', E'\n' ORDER BY e.ordinality) INTO v_text
      FROM jsonb_array_elements(v_items) WITH ORDINALITY AS e(value, ordinality);
  END IF;
  IF NULLIF(btrim(COALESCE(v_text, '')), '') IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CONTENT_MISSING');
  END IF;
  v_text := replace(v_text, '{과목}', v_product.subject_label);
  v_text := replace(v_text, '{가격}', to_char(v_product.price, 'FM999,999,999'));
  v_text := replace(v_text, '{기간}', v_product.duration_days::text);
  v_text := replace(v_text, '{하루상한}', v_policy ->> 'dailyDownloadLimit');
  v_text := replace(v_text, '{환불기간}', v_policy ->> 'refundDays');
  RETURN jsonb_build_object(
    'ok', true,
    'text', v_text,
    'sha256', encode(sha256(convert_to(v_text, 'UTF8')), 'hex'),
    'productId', v_product.id,
    'workspaceSubject', v_product.workspace_subject,
    'price', v_product.price,
    'durationDays', v_product.duration_days,
    'refundDays', (v_policy ->> 'refundDays')::integer,
    'dailyLimit', (v_policy ->> 'dailyDownloadLimit')::integer);
END;
$fn_build_market_pass_checkout_notice$;

-- 7-2. 결제 전 고지 동의 기록(추가 전용). 같은 (회원, 시도)면 기존 행(내용이 다르면 충돌). 지문이 지금 정본과 다르면 새 문구를 돌려준다.
CREATE OR REPLACE FUNCTION public.record_market_pass_checkout_ack(p_user_id uuid, p_product_id uuid, p_checkout_attempt_id uuid, p_notice_sha256 text, p_terms_sha256 text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_record_market_pass_checkout_ack$
DECLARE
  v_existing public.market_pass_checkout_acks%ROWTYPE;
  v_notice jsonb;
  v_ack_id uuid;
BEGIN
  IF p_user_id IS NULL OR p_product_id IS NULL OR p_checkout_attempt_id IS NULL
     OR p_notice_sha256 IS NULL OR p_notice_sha256 !~ '^[0-9a-f]{64}$'
     OR p_terms_sha256 IS NULL OR p_terms_sha256 !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_existing FROM public.market_pass_checkout_acks a
   WHERE a.user_id = p_user_id AND a.checkout_attempt_id = p_checkout_attempt_id;
  IF FOUND THEN
    IF v_existing.product_id <> p_product_id OR v_existing.notice_sha256 <> p_notice_sha256 OR v_existing.terms_sha256 <> p_terms_sha256 THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_ATTEMPT_PAYLOAD_CONFLICT');
    END IF;
    RETURN jsonb_build_object('ok', true, 'ack_id', v_existing.id, 'replay', true);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = p_user_id AND p.withdrawn_at IS NULL) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'MEMBER_WITHDRAWN');
  END IF;
  v_notice := public.build_market_pass_checkout_notice(p_product_id);
  IF NOT (v_notice ->> 'ok')::boolean THEN
    RETURN v_notice;
  END IF;
  IF v_notice ->> 'sha256' <> p_notice_sha256 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_NOTICE_CHANGED', 'notice', v_notice);
  END IF;
  INSERT INTO public.market_pass_checkout_acks (user_id, product_id, checkout_attempt_id, price, duration_days, refund_days, daily_limit,
                                                notice_text, notice_sha256, terms_sha256)
  VALUES (p_user_id, p_product_id, p_checkout_attempt_id, (v_notice ->> 'price')::integer, (v_notice ->> 'durationDays')::integer,
          (v_notice ->> 'refundDays')::integer, (v_notice ->> 'dailyLimit')::integer, v_notice ->> 'text', p_notice_sha256, p_terms_sha256)
  ON CONFLICT (user_id, checkout_attempt_id) DO NOTHING
  RETURNING id INTO v_ack_id;
  IF v_ack_id IS NULL THEN
    -- 같은 시도가 동시에 들어옴: 먼저 넣은 행을 다시 본다
    SELECT * INTO v_existing FROM public.market_pass_checkout_acks a
     WHERE a.user_id = p_user_id AND a.checkout_attempt_id = p_checkout_attempt_id;
    IF v_existing.product_id <> p_product_id OR v_existing.notice_sha256 <> p_notice_sha256 OR v_existing.terms_sha256 <> p_terms_sha256 THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_ATTEMPT_PAYLOAD_CONFLICT');
    END IF;
    RETURN jsonb_build_object('ok', true, 'ack_id', v_existing.id, 'replay', true);
  END IF;
  RETURN jsonb_build_object('ok', true, 'ack_id', v_ack_id, 'replay', false);
END;
$fn_record_market_pass_checkout_ack$;

-- 7-3. 주문 만들기(계획 5-1 prepare). {ok:false} 코드는 아래 목록뿐이다(4-5 checkout.errors.* 와 같은 집합) — 입력 모양 오류는 RAISE.
--   MEMBER_WITHDRAWN · MEMBER_SUSPENDED · PASS_PRODUCT_NOT_FOUND · PASS_SALES_CLOSED · PASS_NOT_OPEN · PASS_PRICE_CHANGED · PASS_PRICE_ABOVE_MAX ·
--   PASS_PAYMENT_METHOD_UNAVAILABLE · PAYMENT_SALES_OFF · PAYMENT_MERCHANT_MISMATCH · PASS_ACK_MISMATCH · PASS_ATTEMPT_PAYLOAD_CONFLICT
--   정지는 범위와 상관없이 모두 막는다(충전 주문 route 와 같이 활성 정지면 결제 API 가 막힌다 — 미들웨어 이용 제한 헤더).
CREATE OR REPLACE FUNCTION public.prepare_market_pass_order(p_user_id uuid, p_product_id uuid, p_checkout_attempt_id uuid, p_ack_id uuid, p_payment_method_code text, p_expected_amount integer, p_request_fingerprint text, p_merchant_id text, p_order_id text, p_ttl_minutes integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_prepare_market_pass_order$
DECLARE
  v_existing public.market_pass_orders%ROWTYPE;
  v_product public.market_pass_products%ROWTYPE;
  v_ack public.market_pass_checkout_acks%ROWTYPE;
  v_runtime public.payment_runtime_config%ROWTYPE;
  v_policy jsonb;
  v_is_admin boolean;
  v_order_uuid uuid;
BEGIN
  IF p_user_id IS NULL OR p_product_id IS NULL OR p_checkout_attempt_id IS NULL OR p_ack_id IS NULL
     OR NULLIF(btrim(p_payment_method_code), '') IS NULL OR p_expected_amount IS NULL
     OR NULLIF(btrim(p_request_fingerprint), '') IS NULL OR char_length(p_request_fingerprint) > 200
     OR p_order_id IS NULL OR p_order_id !~ '^PAYAPP_PASS_[0-9A-Z_]{1,70}$'
     OR p_ttl_minutes IS NULL OR p_ttl_minutes NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;

  -- 같은 (회원, 시도): 지문이 같으면 그 주문, 다르면 충돌(결제창을 다시 열 때 같은 시도 id 를 쓴다)
  SELECT * INTO v_existing FROM public.market_pass_orders o
   WHERE o.user_id = p_user_id AND o.checkout_attempt_id = p_checkout_attempt_id;
  IF FOUND THEN
    IF v_existing.request_fingerprint <> p_request_fingerprint THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_ATTEMPT_PAYLOAD_CONFLICT');
    END IF;
    RETURN jsonb_build_object('ok', true, 'order_uuid', v_existing.id, 'order_id', v_existing.order_id, 'status', v_existing.status, 'reused', true);
  END IF;

  SELECT p.is_admin IS TRUE INTO v_is_admin
    FROM public.profiles p
   WHERE p.id = p_user_id AND p.withdrawn_at IS NULL;
  IF NOT FOUND
     OR EXISTS (SELECT 1 FROM public.member_withdrawal_requests r WHERE r.user_id = p_user_id AND r.status = 'pending') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'MEMBER_WITHDRAWN');
  END IF;
  IF public.member_active_suspension(p_user_id) IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'MEMBER_SUSPENDED');
  END IF;

  -- 상품 행을 FOR SHARE 로 잡아 이 거래 동안 가격·판매 여부가 바뀌지 않게 한다(저장 함수는 FOR UPDATE)
  SELECT * INTO v_product FROM public.market_pass_products WHERE id = p_product_id FOR SHARE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_NOT_FOUND');
  END IF;
  IF NOT v_product.sales_enabled THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_SALES_CLOSED');
  END IF;
  v_policy := public.market_pass_policy_value();
  IF NOT ((v_policy ->> 'openToMembers')::boolean OR v_is_admin) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_NOT_OPEN');
  END IF;
  IF v_product.price <> p_expected_amount THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRICE_CHANGED');
  END IF;
  IF v_product.price > (v_policy ->> 'maxPriceWon')::integer THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRICE_ABOVE_MAX');
  END IF;
  IF NOT (v_policy -> 'allowedPaymentMethods') ? p_payment_method_code
     OR NOT EXISTS (SELECT 1 FROM public.payment_methods pm
                     WHERE pm.code = p_payment_method_code AND pm.provider = 'payapp' AND pm.is_enabled) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PAYMENT_METHOD_UNAVAILABLE');
  END IF;
  SELECT * INTO v_runtime FROM public.payment_runtime_config WHERE id = true;
  IF NOT FOUND OR NOT v_runtime.master_accepts_new_orders OR NOT v_runtime.payapp_accepts_new_orders THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PAYMENT_SALES_OFF');
  END IF;
  IF v_runtime.payapp_merchant_id IS NULL OR v_runtime.payapp_merchant_id IS DISTINCT FROM p_merchant_id THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PAYMENT_MERCHANT_MISMATCH');
  END IF;
  SELECT * INTO v_ack FROM public.market_pass_checkout_acks a
   WHERE a.id = p_ack_id AND a.user_id = p_user_id AND a.product_id = p_product_id AND a.checkout_attempt_id = p_checkout_attempt_id;
  IF NOT FOUND
     OR v_ack.price <> v_product.price
     OR v_ack.duration_days <> v_product.duration_days
     OR v_ack.refund_days <> (v_policy ->> 'refundDays')::integer
     OR v_ack.daily_limit <> (v_policy ->> 'dailyDownloadLimit')::integer THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_ACK_MISMATCH');
  END IF;

  INSERT INTO public.market_pass_orders (
    order_id, user_id, checkout_attempt_id, request_fingerprint, product_id, workspace_subject, product_name_snapshot,
    expected_amount, vat_amount, duration_days_snapshot, refund_days_snapshot, checkout_ack_id, payment_method_code,
    provider_merchant_id, expires_at
  ) VALUES (
    p_order_id, p_user_id, p_checkout_attempt_id, p_request_fingerprint, v_product.id, v_product.workspace_subject, v_product.display_name,
    v_product.price, round(v_product.price::numeric / 11)::integer, v_product.duration_days, (v_policy ->> 'refundDays')::integer, v_ack.id,
    p_payment_method_code, v_runtime.payapp_merchant_id, now() + make_interval(mins => p_ttl_minutes)
  )
  ON CONFLICT (user_id, checkout_attempt_id) DO NOTHING
  RETURNING id INTO v_order_uuid;
  IF v_order_uuid IS NULL THEN
    SELECT * INTO v_existing FROM public.market_pass_orders o
     WHERE o.user_id = p_user_id AND o.checkout_attempt_id = p_checkout_attempt_id;
    IF v_existing.request_fingerprint <> p_request_fingerprint THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_ATTEMPT_PAYLOAD_CONFLICT');
    END IF;
    RETURN jsonb_build_object('ok', true, 'order_uuid', v_existing.id, 'order_id', v_existing.order_id, 'status', v_existing.status, 'reused', true);
  END IF;
  RETURN jsonb_build_object('ok', true, 'order_uuid', v_order_uuid, 'order_id', p_order_id, 'status', 'preparing', 'reused', false);
END;
$fn_prepare_market_pass_order$;

-- 7-4. 페이앱 요청 1회 선점(계획 5-1 begin — 운영 begin_payapp_request 679b4474… 와 같은 갈래). 가격은 다시 보지 않는다(동의한 가격 — C9).
CREATE OR REPLACE FUNCTION public.begin_market_pass_payapp_request(p_order_uuid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_begin_market_pass_payapp_request$
DECLARE
  v_order public.market_pass_orders%ROWTYPE;
  v_runtime public.payment_runtime_config%ROWTYPE;
  v_withdrawn_at timestamptz;
  v_is_admin boolean;
  v_sales boolean;
  v_policy jsonb;
BEGIN
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_ORDER_NOT_FOUND';
  END IF;
  SELECT p.withdrawn_at, p.is_admin IS TRUE INTO v_withdrawn_at, v_is_admin
    FROM public.profiles p WHERE p.id = v_order.user_id FOR SHARE;
  IF NOT FOUND OR v_withdrawn_at IS NOT NULL THEN
    RETURN jsonb_build_object('claimed', false, 'status', v_order.status, 'code', 'MEMBER_WITHDRAWN');
  END IF;
  -- ⑴ 결제창이 이미 열림: 아무것도 바꾸지 않는다
  IF v_order.status IN ('ready', 'ready_unknown') THEN
    RETURN jsonb_build_object('claimed', false, 'status', v_order.status);
  END IF;
  -- ⑵ 선점할 수 없는 주문: 바꾸지 않는다
  IF v_order.status <> 'preparing' OR v_order.expires_at <= now() THEN
    RETURN jsonb_build_object('claimed', false, 'status', v_order.status);
  END IF;
  -- ⑶ 판매 스위치·가맹점·상품 판매·공개·결제수단이 그사이 바뀌었으면 그 주문만 failed
  SELECT * INTO v_runtime FROM public.payment_runtime_config WHERE id = true;
  SELECT pr.sales_enabled INTO v_sales FROM public.market_pass_products pr WHERE pr.id = v_order.product_id;
  v_policy := public.market_pass_policy_value();
  IF v_runtime.id IS NULL OR NOT v_runtime.master_accepts_new_orders OR NOT v_runtime.payapp_accepts_new_orders
     OR v_runtime.payapp_merchant_id IS DISTINCT FROM v_order.provider_merchant_id
     OR v_sales IS NOT TRUE
     OR NOT ((v_policy ->> 'openToMembers')::boolean OR v_is_admin)
     OR NOT (v_policy -> 'allowedPaymentMethods') ? v_order.payment_method_code
     OR NOT EXISTS (SELECT 1 FROM public.payment_methods pm
                     WHERE pm.code = v_order.payment_method_code AND pm.provider = 'payapp' AND pm.is_enabled) THEN
    UPDATE public.market_pass_orders
       SET status = 'failed', failure_code = 'PASS_SALES_CLOSED'
     WHERE id = v_order.id AND status = 'preparing';
    RETURN jsonb_build_object('claimed', false, 'status', 'failed', 'code', 'PASS_SALES_CLOSED');
  END IF;
  -- ⑷ 선점
  UPDATE public.market_pass_orders
     SET status = 'ready_unknown', request_claimed_at = now(), failure_code = NULL
   WHERE id = v_order.id;
  RETURN jsonb_build_object('claimed', true, 'status', 'ready_unknown');
END;
$fn_begin_market_pass_payapp_request$;

-- 7-5. 결제창 요청 결과 저장(mul_no·결제창 주소). 통보가 먼저 같은 mul_no 를 채웠으면 그대로 성공. 다른 값이면 바꾸지 않고 경보.
--   상태는 ready_unknown 일 때만 ready 로(통보가 먼저 와서 바뀐 상태는 건드리지 않는다).
CREATE OR REPLACE FUNCTION public.store_market_pass_payapp_request(p_order_uuid uuid, p_mul_no text, p_pay_url text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_store_market_pass_payapp_request$
DECLARE
  v_order public.market_pass_orders%ROWTYPE;
BEGIN
  IF p_order_uuid IS NULL OR p_mul_no IS NULL OR p_mul_no !~ '^[0-9]{1,40}$' OR (p_pay_url IS NOT NULL AND char_length(p_pay_url) > 2000) THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_ORDER_NOT_FOUND';
  END IF;
  IF v_order.mul_no IS NOT NULL AND v_order.mul_no <> p_mul_no THEN
    PERFORM public.market_pass_record_alert('PASS_MUL_NO_MISMATCH', 'critical',
      '회원권 결제창 요청의 결제번호가 이미 기록된 번호와 다릅니다. 페이앱 콘솔에서 두 결제를 대조하세요.',
      jsonb_build_object('dedupe_key', 'pass_store_mul_no_mismatch:' || v_order.id, 'pass_order_uuid', v_order.id,
                         'stored_mul_no', v_order.mul_no, 'request_mul_no', p_mul_no, 'source', 'store_market_pass_payapp_request'));
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_MUL_NO_MISMATCH', 'status', v_order.status);
  END IF;
  IF v_order.mul_no IS NULL
     AND (EXISTS (SELECT 1 FROM public.market_pass_orders o WHERE o.mul_no = p_mul_no AND o.id <> v_order.id)
          OR EXISTS (SELECT 1 FROM public.payment_provider_transactions t WHERE t.provider = 'payapp' AND t.provider_transaction_id = p_mul_no)) THEN
    PERFORM public.market_pass_record_alert('PASS_MUL_NO_DUPLICATED', 'critical',
      '회원권 결제창 요청의 결제번호가 다른 주문에 이미 있습니다. 페이앱 콘솔에서 결제를 대조하세요.',
      jsonb_build_object('dedupe_key', 'pass_store_mul_no_duplicated:' || v_order.id, 'pass_order_uuid', v_order.id,
                         'request_mul_no', p_mul_no, 'source', 'store_market_pass_payapp_request'));
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_MUL_NO_DUPLICATED', 'status', v_order.status);
  END IF;
  UPDATE public.market_pass_orders
     SET mul_no = COALESCE(mul_no, p_mul_no),
         pay_url = COALESCE(pay_url, p_pay_url),
         status = CASE WHEN status = 'ready_unknown' THEN 'ready' ELSE status END
   WHERE id = v_order.id
  RETURNING * INTO v_order;
  RETURN jsonb_build_object('ok', true, 'status', v_order.status);
END;
$fn_store_market_pass_payapp_request$;

-- 7-6. 페이앱 state=0 확정 거절일 때만: ready_unknown·mul_no 없음·결제/취소 표식 없음일 때만 failed(충전 fail_payapp_request 와 같은 가드).
CREATE OR REPLACE FUNCTION public.fail_market_pass_payapp_request(p_order_uuid uuid, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_fail_market_pass_payapp_request$
DECLARE
  v_changed integer;
BEGIN
  IF p_order_uuid IS NULL OR p_code IS NULL OR p_code !~ '^[A-Z][A-Z0-9_]{0,79}$' THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  PERFORM 1 FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_ORDER_NOT_FOUND';
  END IF;
  UPDATE public.market_pass_orders
     SET status = 'failed', failure_code = p_code
   WHERE id = p_order_uuid
     AND status = 'ready_unknown' AND mul_no IS NULL
     AND paid_feedback_at IS NULL AND admin_paid_confirmed_at IS NULL AND observed_paid_amount IS NULL
     AND cancel_feedback_at IS NULL AND partial_cancel_feedback_at IS NULL;
  GET DIAGNOSTICS v_changed = ROW_COUNT;
  IF v_changed = 1 THEN
    PERFORM public.market_pass_resolve_order_alerts(p_order_uuid, ARRAY['PASS_REFERENCE_MISMATCH_CANCEL'], NULL);
  END IF;
  RETURN jsonb_build_object('ok', true, 'changed', v_changed = 1);
END;
$fn_fail_market_pass_payapp_request$;
