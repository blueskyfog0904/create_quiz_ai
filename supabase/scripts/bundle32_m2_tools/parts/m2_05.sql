
-- 8-5. 주문 수동 확인(계획 5-2 resolve — manual_review 주문만, 세 동작). passes.manage. 직원이면 같은 거래에서 대표 알림.
--   공통 거절(이 순서): 상태 → 닫힌 주문 → 탈퇴 보류(late_payment) → 탈퇴 회원 → 허용 코드 → 기간 있음.
--   paid_confirmed: 통보 없는 주문(paid_feedback_at NULL)은 대표만(Q37). 부여 함수 예외는 잡지 않는다(거래 전체 되돌림 — 7판).
--   cancel_handled: 직원은 해제되지 않은 승인취소 표식 + '취소됨' + provider_admin_cancel 만, 그 밖은 대표만(6판).
CREATE OR REPLACE FUNCTION public.resolve_market_pass_order_review(p_actor uuid, p_order_uuid uuid, p_action text, p_note text, p_mul_no text DEFAULT NULL::text, p_paid_at timestamp with time zone DEFAULT NULL::timestamp with time zone, p_external_method text DEFAULT NULL::text, p_console_result text DEFAULT NULL::text, p_request_meta jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_resolve_market_pass_order_review$
DECLARE
  v_note text := NULLIF(btrim(p_note), '');
  v_is_owner boolean;
  v_order public.market_pass_orders%ROWTYPE;
  v_before_status text;
  v_after_status text;
  v_member_withdrawn boolean;
  v_cancel_marker boolean;
  v_fulfill jsonb;
  v_audit_id uuid;
  v_actor_login text;
BEGIN
  IF p_actor IS NULL OR p_order_uuid IS NULL OR p_action NOT IN ('paid_confirmed', 'unpaid_confirmed', 'cancel_handled')
     OR v_note IS NULL OR char_length(v_note) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'passes.manage') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_FORBIDDEN');
  END IF;
  v_is_owner := public.market_pass_actor_allowed(p_actor, 'owner');

  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_ORDER_NOT_FOUND');
  END IF;
  v_before_status := v_order.status;
  IF v_order.status <> 'manual_review' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_NOT_PENDING');
  END IF;
  IF v_order.closed_without_grant_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_ORDER_CLOSED');
  END IF;
  IF EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
              WHERE e.user_id = v_order.user_id AND e.kind = 'late_payment' AND e.ref_id = v_order.id) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MEMBER_WITHDRAWN');
  END IF;
  v_member_withdrawn := v_order.failure_code = 'PAYMENT_FOR_WITHDRAWN_MEMBER'
    OR EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = v_order.user_id AND p.withdrawn_at IS NOT NULL);
  IF v_member_withdrawn THEN
    IF p_action = 'paid_confirmed' THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MEMBER_WITHDRAWN');
    ELSIF NOT v_is_owner THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MEMBER_WITHDRAWN_OWNER_ONLY');
    END IF;
  END IF;
  IF v_order.grant_id IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_HAS_GRANT');
  END IF;
  v_cancel_marker := v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL;

  IF p_action = 'paid_confirmed' THEN
    IF v_order.failure_code IS NULL OR v_order.failure_code NOT IN
         ('PAYAPP_FEEDBACK_MISMATCH', 'PASS_MUL_NO_DUPLICATED', 'PAYAPP_READY_CANCEL_FAILED', 'PASS_FULFILLMENT_RETRY_EXHAUSTED', 'PASS_FULFILLMENT_NOT_RETRYABLE') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_ACTION_NOT_ALLOWED');
    END IF;
    IF v_cancel_marker OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_PROVIDER_CANCELLED');
    END IF;
    IF v_order.paid_feedback_at IS NOT NULL THEN
      -- 통보로 결제가 확인된 주문: 금액이 맞게 검증된 결제완료가 있으면 입력 없이 부여(관측 금액은 보지 않음 — 5판)
      IF v_order.paid_amount IS DISTINCT FROM v_order.expected_amount OR v_order.mul_no IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_AMOUNT_MISMATCH');
      END IF;
      UPDATE public.market_pass_orders SET status = 'fulfillment_pending' WHERE id = v_order.id;
    ELSE
      -- 통보 없는 주문(관리자가 mul_no·결제 시각을 입력): 대표만(Q37 — 8판)
      IF NOT v_is_owner THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_PAID_CONFIRM_OWNER_ONLY');
      END IF;
      IF v_order.observed_paid_amount IS NOT NULL AND v_order.observed_paid_amount <> v_order.expected_amount THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_AMOUNT_MISMATCH');
      END IF;
      IF p_mul_no IS NULL OR p_mul_no !~ '^[0-9]{1,40}$' OR p_paid_at IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_INPUT_INVALID');
      END IF;
      IF v_order.mul_no IS NOT NULL AND v_order.mul_no <> p_mul_no THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MUL_NO_MISMATCH');
      END IF;
      IF EXISTS (SELECT 1 FROM public.market_pass_orders o WHERE o.mul_no = p_mul_no AND o.id <> v_order.id)
         OR EXISTS (SELECT 1 FROM public.payment_provider_transactions t WHERE t.provider = 'payapp' AND t.provider_transaction_id = p_mul_no) THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MUL_NO_DUPLICATED');
      END IF;
      -- 공용 페이앱 계정의 사이트 밖 판매 번호를 넣지 않게(운영 통보 표는 transmission_id = payapp:<mul_no>:<pay_state>)
      IF EXISTS (SELECT 1 FROM public.payment_webhook_events w
                  WHERE w.transmission_id LIKE 'payapp:' || p_mul_no || ':%' AND w.last_error_code = 'PAYAPP_FOREIGN_FEEDBACK') THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MUL_NO_FOREIGN');
      END IF;
      IF p_paid_at < v_order.created_at OR p_paid_at > now() THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_PAID_AT_INVALID');
      END IF;
      UPDATE public.market_pass_orders
         SET mul_no = COALESCE(mul_no, p_mul_no), admin_paid_confirmed_at = p_paid_at, admin_paid_confirmed_by = p_actor,
             status = 'fulfillment_pending'
       WHERE id = v_order.id;
    END IF;
    v_fulfill := public.market_pass_fulfill_order_internal(v_order.id);
    v_after_status := CASE WHEN v_fulfill ? 'held' THEN 'manual_review' ELSE 'completed' END;

  ELSIF p_action = 'unpaid_confirmed' THEN
    IF v_order.failure_code IS NULL OR v_order.failure_code NOT IN ('PAYAPP_READY_CANCEL_FAILED', 'PAYAPP_FEEDBACK_MISMATCH', 'PASS_MUL_NO_DUPLICATED') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_ACTION_NOT_ALLOWED');
    END IF;
    IF v_order.paid_feedback_at IS NOT NULL OR v_order.admin_paid_confirmed_at IS NOT NULL OR v_order.observed_paid_amount IS NOT NULL
       OR v_order.cancel_feedback_at IS NOT NULL OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_PAYMENT_EVIDENCE');
    END IF;
    UPDATE public.market_pass_orders
       SET status = 'failed', failure_code = 'ADMIN_UNPAID_CONFIRMED', reconcile_lease_until = NULL
     WHERE id = v_order.id;
    v_after_status := 'failed';

  ELSE
    -- cancel_handled: 돈을 돌려준 부여 전 주문 정리
    IF v_order.failure_code IS NULL OR v_order.failure_code NOT IN
         ('PAYAPP_FEEDBACK_MISMATCH', 'PASS_MUL_NO_DUPLICATED', 'PAYAPP_PARTIAL_CANCEL', 'PAYAPP_READY_CANCEL_FAILED',
          'PASS_FULFILLMENT_RETRY_EXHAUSTED', 'PASS_FULFILLMENT_NOT_RETRYABLE', 'PAYAPP_CANCEL_HANDLING_FAILED') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_ACTION_NOT_ALLOWED');
    END IF;
    IF NOT v_is_owner AND NOT (v_cancel_marker AND p_console_result = 'cancelled' AND p_external_method = 'provider_admin_cancel') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_CANCEL_OWNER_ONLY');
    END IF;
    IF p_external_method IS NULL OR p_external_method NOT IN ('payapp_cancel_request', 'bank_transfer', 'provider_admin_cancel')
       OR p_console_result IS NULL OR p_console_result NOT IN ('cancelled', 'not_cancelled') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_INPUT_INVALID');
    END IF;
    -- 이 주문의 결제가 다른 주문에 잘못 붙은 채 페이앱에서 취소됐으면(B1·n3) 돈은 이미 카드로 돌아갔다 — '취소됨'+콘솔 취소로만 닫는다
    IF EXISTS (SELECT 1 FROM public.market_pass_orders o WHERE o.reference_mismatch_order_id = v_order.id)
       AND NOT (p_console_result = 'cancelled' AND p_external_method = 'provider_admin_cancel') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_REFERENCE_MISMATCH_CANCELLED');
    END IF;
    IF (v_cancel_marker AND p_console_result <> 'cancelled')
       OR ((v_cancel_marker OR p_console_result = 'cancelled') AND p_external_method <> 'provider_admin_cancel')
       OR (NOT v_cancel_marker AND p_console_result = 'not_cancelled' AND p_external_method NOT IN ('bank_transfer', 'payapp_cancel_request')) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_METHOD_MISMATCH');
    END IF;
    -- 기록됐지만 아직 처리되지 않은 표식이 있으면 5-3 이 처리한 뒤에 닫는다(송금과 겹친 이중 환불 방지)
    IF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_processed_at IS NULL)
       OR (v_order.partial_cancel_feedback_at IS NOT NULL AND v_order.partial_cancel_processed_at IS NULL) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_CANCEL_PENDING');
    END IF;
    UPDATE public.market_pass_orders
       SET status = 'failed', closed_without_grant_at = now(), closed_without_grant_method = p_external_method,
           closed_without_grant_by = p_actor, reconcile_lease_until = NULL
     WHERE id = v_order.id;
    v_after_status := 'failed';
  END IF;

  -- 해소한 주문의 경보를 닫는다(탈퇴 보류 경보는 대표 닫기가 닫는다)
  PERFORM public.market_pass_resolve_order_alerts(v_order.id, NULL, ARRAY['PAYMENT_FOR_WITHDRAWN_MEMBER']);
  v_audit_id := public.record_admin_audit(
    p_actor, 'market_pass_order_review', 'market_pass_order', v_order.id::text, v_order.user_id, v_order.expected_amount, v_note,
    jsonb_build_object('action', p_action, 'order_id', v_order.order_id, 'failure_code', v_order.failure_code,
                       'before_status', v_before_status, 'after_status', v_after_status,
                       'mul_no', COALESCE(v_order.mul_no, p_mul_no), 'paid_at', p_paid_at, 'paid_feedback', v_order.paid_feedback_at IS NOT NULL,
                       'external_method', p_external_method, 'console_result', p_console_result,
                       'actor_role', CASE WHEN v_is_owner THEN 'owner' ELSE 'staff' END, 'request', p_request_meta),
    NULL);
  IF NOT v_is_owner THEN
    SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
    INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
    VALUES ('market_pass_order_review_staff', 'warning', '회원권 주문 수동 확인(직원)',
            left(format('%s: %s · 주문 %s · %s원%s / 사유: %s', left(v_actor_login, 120), p_action, v_order.order_id,
                        to_char(v_order.expected_amount, 'FM999,999,999'),
                        CASE WHEN p_action = 'paid_confirmed'
                             THEN format(' · 입력한 mul_no %s 와 결제 시각을 페이앱 콘솔과 대조하세요', COALESCE(v_order.mul_no, p_mul_no, '-'))
                             ELSE '' END,
                        left(v_note, 200)), 1000),
            '/admin/passes', 'market_pass_orders', v_order.id, 'owner', 'pass_order_review:' || v_audit_id::text);
  END IF;
  RETURN jsonb_build_object('ok', true, 'after_status', v_after_status, 'user_id', v_order.user_id);
END;
$fn_resolve_market_pass_order_review$;

-- 8-6. 탈퇴 회원 보류 주문 닫기(계획 5-2 — 대표만, 충전 close_withdrawn_member_held_order 3dfe5301… 와 같은 범위·방법별 가드).
CREATE OR REPLACE FUNCTION public.close_withdrawn_member_market_pass_order(p_actor uuid, p_order_uuid uuid, p_external_method text, p_note text, p_operation_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_close_withdrawn_member_market_pass_order$
DECLARE
  v_order public.market_pass_orders%ROWTYPE;
  v_alerts integer;
BEGIN
  IF p_order_uuid IS NULL OR p_external_method IS NULL OR p_external_method NOT IN ('payapp_cancel_request', 'provider_admin_cancel', 'bank_transfer')
     OR NULLIF(btrim(p_note), '') IS NULL OR char_length(p_note) > 1000
     OR NULLIF(btrim(p_operation_key), '') IS NULL OR char_length(p_operation_key) > 200 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_OWNER_ONLY');
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_INVALID');
  END IF;
  -- ⓐ 탈퇴 회원 + 늦은 결제 기록
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = v_order.user_id AND p.withdrawn_at IS NOT NULL)
     OR NOT EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
                     WHERE e.user_id = v_order.user_id AND e.kind = 'late_payment' AND e.ref_id = v_order.id) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_INVALID');
  END IF;
  -- ⓑ 이미 닫음(멱등)
  IF EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
              WHERE e.user_id = v_order.user_id AND e.kind = 'held_order_closed' AND e.ref_id = v_order.id) THEN
    RETURN jsonb_build_object('ok', true, 'closed', true, 'replay', true, 'status', v_order.status);
  END IF;
  -- ⓒ 보류 주문은 부여 전
  IF v_order.grant_id IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_INVALID');
  END IF;
  -- ⓓ 방법별 상태 가드
  IF p_external_method = 'bank_transfer' THEN
    IF v_order.partial_cancel_feedback_at IS NOT NULL AND v_order.partial_cancel_processed_at IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_CANCEL_PENDING');
    END IF;
    IF NOT (v_order.status = 'manual_review'
            AND v_order.failure_code IN ('PAYMENT_FOR_WITHDRAWN_MEMBER', 'PAYAPP_PARTIAL_CANCEL', 'PAYAPP_CANCEL_HANDLING_FAILED')
            AND v_order.cancel_feedback_at IS NULL) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_STATE_INVALID');
    END IF;
    IF v_order.failure_code IN ('PAYAPP_PARTIAL_CANCEL', 'PAYAPP_CANCEL_HANDLING_FAILED')
       AND (v_order.partial_cancel_feedback_at IS NULL OR v_order.partial_cancel_processed_at IS NULL) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_STATE_INVALID');
    END IF;
  ELSE
    IF v_order.cancel_feedback_at IS NULL OR v_order.cancel_processed_at IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_CANCEL_PENDING');
    END IF;
    IF NOT (v_order.status = 'failed'
            OR (v_order.status = 'manual_review' AND v_order.failure_code = 'PAYAPP_CANCEL_HANDLING_FAILED')) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_STATE_INVALID');
    END IF;
  END IF;
  -- ⓔ 닫기
  UPDATE public.market_pass_orders
     SET status = 'failed', closed_without_grant_at = now(), closed_without_grant_method = p_external_method,
         closed_without_grant_by = p_actor, reconcile_lease_until = NULL
   WHERE id = v_order.id;
  INSERT INTO public.withdrawn_member_record_events (user_id, kind, ref_id, details, actor_id)
  VALUES (v_order.user_id, 'held_order_closed', v_order.id,
          jsonb_build_object('method', p_external_method, 'operation_key', p_operation_key, 'before_status', v_order.status,
                             'failure_code', v_order.failure_code, 'product', 'market_pass'), p_actor)
  ON CONFLICT (user_id, kind, ref_id) WHERE ref_id IS NOT NULL AND kind <> 'market_cash_refund' DO NOTHING;
  v_alerts := public.market_pass_resolve_order_alerts(v_order.id, NULL, NULL);
  PERFORM public.record_admin_audit(p_actor, 'market_pass_withdrawn_order_close', 'market_pass_order', v_order.id::text, v_order.user_id,
    v_order.expected_amount, p_note,
    jsonb_build_object('method', p_external_method, 'order_id', v_order.order_id, 'before_status', v_order.status,
                       'failure_code', v_order.failure_code, 'mul_no', v_order.mul_no, 'partial_cancel_amount', v_order.partial_cancel_amount,
                       'alerts_resolved', v_alerts),
    p_operation_key);
  RETURN jsonb_build_object('ok', true, 'closed', true, 'status', 'failed', 'method', p_external_method, 'alertsResolved', v_alerts);
END;
$fn_close_withdrawn_member_market_pass_order$;
