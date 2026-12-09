
-- 11-6. 대표 [재처리](retryable_failed 만). 취소 성공 기록이 있으면 페이앱에 다시 보내지 않고 finalize_only(R19).
--   방어 재확인이 거짓이면 거절만 하지 않고 manual_required(PASS_REFUND_RECHECK_FAILED) + critical(5판). 기한은 다시 보지 않는다.
CREATE OR REPLACE FUNCTION public.retry_market_pass_refund(p_actor uuid, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_retry_market_pass_refund$
DECLARE
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_grant public.market_pass_grants%ROWTYPE;
  v_downloads integer;
BEGIN
  IF p_request_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_OWNER_ONLY');
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND OR v_request.origin <> 'member_request' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_REQUEST_INVALID');
  END IF;
  IF v_request.status <> 'retryable_failed' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_RETRY_NOT_PENDING', 'status', v_request.status);
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  -- 취소 성공 기록이 있으면 finalize 만(처리기가 finalize_market_pass_refund 를 부른다)
  IF v_request.provider_cancel_succeeded_at IS NOT NULL THEN
    PERFORM public.record_admin_audit(p_actor, 'market_pass_refund_retry', 'market_pass_refund_request', v_request.id::text,
      v_request.user_id, v_request.refund_amount, NULL, jsonb_build_object('mode', 'finalize_only', 'order_id', v_order.order_id), NULL);
    RETURN jsonb_build_object('ok', true, 'finalize_only', true, 'request_id', v_request.id,
                              'cancel_key', COALESCE(v_request.provider_cancel_key, 'payapp-cancel:' || v_order.mul_no),
                              'cancelled_at', COALESCE(v_request.provider_cancelled_at, v_request.provider_cancel_succeeded_at));
  END IF;
  IF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL) OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_PROVIDER_CANCELLED');
  END IF;
  -- 다음 문장에서 그 기간 다운로드 수(기간은 refund_pending 이라 늘 0 이지만 방어)
  SELECT count(*)::integer INTO v_downloads FROM public.market_download_events e
   WHERE e.pass_grant_id = v_request.grant_id AND e.event_target_type = 'pass_file';
  IF v_grant.status <> 'refund_pending' OR v_order.status <> 'completed' OR v_order.mul_no IS NULL
     OR v_order.paid_feedback_at IS NULL OR v_downloads > 0 THEN
    UPDATE public.market_pass_refund_requests
       SET status = 'manual_required', failure_code = 'PASS_REFUND_RECHECK_FAILED', retryable = false
     WHERE id = v_request.id;
    PERFORM public.market_pass_record_alert('PASS_REFUND_RECHECK_FAILED', 'critical',
      '회원권 환불 재처리의 다시 확인이 맞지 않아 수동 확인으로 보냈습니다. 페이앱 콘솔을 확인한 뒤 수동 완료하세요.',
      jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'request_id', v_request.id,
                         'grant_status', v_grant.status, 'order_status', v_order.status, 'download_count', v_downloads));
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_RECHECK_FAILED');
  END IF;
  UPDATE public.market_pass_refund_requests
     SET status = 'processing', last_attempt_at = now(), failure_code = NULL, retryable = NULL
   WHERE id = v_request.id;
  PERFORM public.record_admin_audit(p_actor, 'market_pass_refund_retry', 'market_pass_refund_request', v_request.id::text,
    v_request.user_id, v_request.refund_amount, NULL, jsonb_build_object('mode', 'provider_cancel', 'order_id', v_order.order_id), NULL);
  RETURN jsonb_build_object('ok', true, 'finalize_only', false, 'request_id', v_request.id, 'mul_no', v_order.mul_no, 'amount', v_request.refund_amount);
END;
$fn_retry_market_pass_refund$;

-- 11-7. 페이앱 전취소 '성공' 응답 기록(처리기가 finalize 전에 별도 짧은 거래로). processing 또는 시도한 적 있는 retryable_failed·manual_required 만.
--   이미 completed(그 사이 대표 수동 완료)면 기록하지 않고, 계좌이체·취소 요청으로 닫혔으면 이중 환불 의심 경보(5판).
CREATE OR REPLACE FUNCTION public.record_market_pass_refund_provider_cancel(p_request_id uuid, p_cancel_key text, p_cancelled_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_record_market_pass_refund_provider_cancel$
DECLARE
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_key_free boolean;
BEGIN
  IF p_request_id IS NULL OR p_cancel_key IS NULL THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_REFUND_REQUEST_NOT_FOUND';
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  IF v_order.mul_no IS NULL OR p_cancel_key <> 'payapp-cancel:' || v_order.mul_no THEN
    RAISE EXCEPTION 'PASS_REFUND_CANCEL_KEY_MISMATCH';
  END IF;
  IF v_request.status = 'completed' THEN
    IF v_request.external_method IN ('bank_transfer', 'payapp_cancel_request') THEN
      PERFORM public.market_pass_record_alert('PAYAPP_DOUBLE_REFUND_SUSPECTED', 'critical',
        '수동으로 환불을 끝낸 회원권 결제에 페이앱 전취소 성공 응답이 왔습니다(이중 환불 의심).',
        jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'request_id', v_request.id,
                           'source', 'record_market_pass_refund_provider_cancel'));
      RETURN jsonb_build_object('ok', true, 'recorded', false, 'status', 'completed', 'double_refund_suspected', true);
    END IF;
    RETURN jsonb_build_object('ok', true, 'recorded', false, 'status', 'completed');
  END IF;
  IF NOT (v_request.status = 'processing'
          OR (v_request.last_attempt_at IS NOT NULL AND v_request.status IN ('retryable_failed', 'manual_required'))) THEN
    RETURN jsonb_build_object('ok', true, 'recorded', false, 'status', v_request.status);
  END IF;
  v_key_free := NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r WHERE r.provider_cancel_key = p_cancel_key AND r.id <> v_request.id);
  UPDATE public.market_pass_refund_requests
     SET provider_cancel_succeeded_at = COALESCE(provider_cancel_succeeded_at, now()),
         provider_cancel_key = CASE WHEN provider_cancel_key IS NULL AND v_key_free THEN p_cancel_key ELSE provider_cancel_key END,
         provider_cancelled_at = COALESCE(provider_cancelled_at, p_cancelled_at, now())
   WHERE id = v_request.id;
  RETURN jsonb_build_object('ok', true, 'recorded', true, 'status', v_request.status);
END;
$fn_record_market_pass_refund_provider_cancel$;

-- 11-8. 환불 확정(처리기·재처리·통보 ⑥·대사). 받는 작업 상태 = 열린 상태 전체(requested·processing·retryable_failed·manual_required), origin member_request.
--   취소키 = 'payapp-cancel:'||주문 mul_no, 관리자 결제 확인 주문 아님, 취소 증거(성공 기록 또는 통보 경로의 해제 안 된 승인취소 표식),
--   주문 completed·manual_review, 기간 refund_pending·held. 아니면 RAISE. 이미 completed 면 멱등(계좌·취소 요청 수동 완료였으면 이중 환불 의심).
CREATE OR REPLACE FUNCTION public.finalize_market_pass_refund(p_request_id uuid, p_cancel_key text, p_cancelled_at timestamp with time zone, p_via text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_finalize_market_pass_refund$
DECLARE
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_grant public.market_pass_grants%ROWTYPE;
  v_key_free boolean;
  v_label text;
BEGIN
  IF p_request_id IS NULL OR p_cancel_key IS NULL OR p_via IS NULL OR p_via NOT IN ('processor', 'feedback') THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_REFUND_REQUEST_NOT_FOUND';
  END IF;
  IF v_request.status = 'completed' THEN
    IF v_request.external_method IN ('bank_transfer', 'payapp_cancel_request') THEN
      PERFORM public.market_pass_record_alert('PAYAPP_DOUBLE_REFUND_SUSPECTED', 'critical',
        '수동으로 환불을 끝낸 회원권 결제에 페이앱 취소가 확정되었습니다(이중 환불 의심).',
        jsonb_build_object('payment_order_id', v_request.order_id, 'request_id', v_request.id, 'source', 'finalize_market_pass_refund'));
      RETURN jsonb_build_object('ok', true, 'transitioned', false, 'already_completed', true, 'double_refund_suspected', true, 'user_id', v_request.user_id);
    END IF;
    RETURN jsonb_build_object('ok', true, 'transitioned', false, 'already_completed', true, 'user_id', v_request.user_id);
  END IF;
  IF v_request.status NOT IN ('requested', 'processing', 'retryable_failed', 'manual_required') OR v_request.origin <> 'member_request' THEN
    RAISE EXCEPTION 'PASS_REFUND_NOT_FINALIZABLE';
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  IF v_order.mul_no IS NULL OR p_cancel_key <> 'payapp-cancel:' || v_order.mul_no THEN
    RAISE EXCEPTION 'PASS_REFUND_CANCEL_KEY_MISMATCH';
  END IF;
  IF v_order.paid_feedback_at IS NULL AND v_order.admin_paid_confirmed_at IS NOT NULL THEN
    RAISE EXCEPTION 'PASS_REFUND_ADMIN_CONFIRMED_ONLY';
  END IF;
  IF NOT (v_request.provider_cancel_succeeded_at IS NOT NULL
          OR (p_via = 'feedback' AND v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL)) THEN
    RAISE EXCEPTION 'PASS_REFUND_NO_CANCEL_EVIDENCE';
  END IF;
  IF v_order.status NOT IN ('completed', 'manual_review') THEN
    RAISE EXCEPTION 'PASS_REFUND_ORDER_STATE_INVALID';
  END IF;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  IF v_grant.status NOT IN ('refund_pending', 'held') THEN
    RAISE EXCEPTION 'PASS_REFUND_GRANT_STATE_INVALID';
  END IF;
  v_key_free := NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r WHERE r.provider_cancel_key = p_cancel_key AND r.id <> v_request.id);
  UPDATE public.market_pass_refund_requests
     SET status = 'completed', completed_at = now(),
         provider_cancel_key = CASE WHEN provider_cancel_key IS NULL AND v_key_free THEN p_cancel_key ELSE provider_cancel_key END,
         provider_cancelled_at = COALESCE(provider_cancelled_at, p_cancelled_at, now()),
         failure_code = NULL
   WHERE id = v_request.id;
  UPDATE public.market_pass_grants
     SET status = 'refunded', status_reason = 'refund_finalized_' || p_via, status_changed_at = now(), status_changed_by = NULL
   WHERE id = v_grant.id;
  PERFORM public.market_pass_rechain(v_grant.user_id, v_grant.workspace_subject);
  UPDATE public.market_pass_orders
     SET status = 'refunded',
         cancel_processed_at = CASE WHEN p_via = 'feedback' AND cancel_feedback_at IS NOT NULL THEN COALESCE(cancel_processed_at, now()) ELSE cancel_processed_at END,
         reconcile_lease_until = NULL
   WHERE id = v_order.id;
  PERFORM public.market_pass_resolve_order_alerts(v_order.id, NULL, NULL);
  SELECT p.subject_label INTO v_label FROM public.market_pass_products p WHERE p.id = v_grant.product_id;
  RETURN jsonb_build_object('ok', true, 'transitioned', true, 'already_completed', false, 'user_id', v_request.user_id,
                            'request_id', v_request.id, 'workspace_subject', v_grant.workspace_subject, 'subject_label', v_label,
                            'amount', v_request.refund_amount);
END;
$fn_finalize_market_pass_refund$;

-- 11-9. 페이앱 전취소 실패 기록(processing 일 때만). 성공 기록이 있으면 retryable_failed(PASS_REFUND_FINALIZE_PENDING).
--   재시도 불가(state=0)는 먼저 승인취소 표식·처리 안 된 취소 통보(payapp:<mul_no>:9·:64)를 다시 본다 — 있으면 실패로 기록하지 않는다.
CREATE OR REPLACE FUNCTION public.fail_market_pass_refund(p_request_id uuid, p_code text, p_retryable boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_fail_market_pass_refund$
DECLARE
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_code text := left(COALESCE(NULLIF(btrim(p_code), ''), 'PAYAPP_CANCEL_FAILED'), 80);
BEGIN
  IF p_request_id IS NULL OR p_retryable IS NULL THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_REFUND_REQUEST_NOT_FOUND';
  END IF;
  IF v_request.status <> 'processing' THEN
    RETURN jsonb_build_object('ok', true, 'changed', false, 'status', v_request.status);
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  IF v_request.provider_cancel_succeeded_at IS NOT NULL THEN
    UPDATE public.market_pass_refund_requests
       SET status = 'retryable_failed', failure_code = 'PASS_REFUND_FINALIZE_PENDING', retryable = true
     WHERE id = v_request.id;
    RETURN jsonb_build_object('ok', true, 'changed', true, 'status', 'retryable_failed', 'code', 'PASS_REFUND_FINALIZE_PENDING');
  END IF;
  IF p_retryable THEN
    UPDATE public.market_pass_refund_requests
       SET status = 'retryable_failed', failure_code = v_code, retryable = true
     WHERE id = v_request.id;
    RETURN jsonb_build_object('ok', true, 'changed', true, 'status', 'retryable_failed');
  END IF;
  -- 이미 페이앱에서 취소됨: 해제 안 된 승인취소 표식이 있거나, 그 mul_no 의 승인취소 통보가 아직 처리되지 않았음(pending·failed — 재통보·5-3 이 확정)
  IF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL)
     OR (v_order.mul_no IS NOT NULL AND EXISTS (SELECT 1 FROM public.payment_webhook_events w
                                                 WHERE w.transmission_id IN ('payapp:' || v_order.mul_no || ':9', 'payapp:' || v_order.mul_no || ':64')
                                                   AND w.processing_status NOT IN ('completed', 'ignored'))) THEN
    RETURN jsonb_build_object('ok', true, 'changed', false, 'status', 'cancel_feedback_pending');
  END IF;
  -- 그 mul_no 의 승인취소 통보가 검증 실패로 무시(ignored)됐으면: 페이앱에서는 취소됐을 수 있으므로 대표가 콘솔을 확인하도록 사유를 남긴다
  IF v_order.mul_no IS NOT NULL AND EXISTS (SELECT 1 FROM public.payment_webhook_events w
                                             WHERE w.transmission_id IN ('payapp:' || v_order.mul_no || ':9', 'payapp:' || v_order.mul_no || ':64')
                                               AND w.processing_status = 'ignored') THEN
    UPDATE public.market_pass_refund_requests
       SET status = 'manual_required', failure_code = 'PASS_REFUND_CANCEL_FEEDBACK_IGNORED', retryable = false
     WHERE id = v_request.id;
    PERFORM public.market_pass_record_alert('PASS_REFUND_CANCEL_FEEDBACK_IGNORED', 'critical',
      '회원권 환불의 페이앱 취소가 거절됐는데 같은 결제의 승인취소 통보가 무시된 기록이 있습니다. 페이앱 콘솔에서 취소 여부를 확인한 뒤 수동 완료하세요.',
      jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'request_id', v_request.id, 'provider_code', v_code));
    RETURN jsonb_build_object('ok', true, 'changed', true, 'status', 'manual_required', 'code', 'PASS_REFUND_CANCEL_FEEDBACK_IGNORED');
  END IF;
  UPDATE public.market_pass_refund_requests
     SET status = 'manual_required', failure_code = v_code, retryable = false
   WHERE id = v_request.id;
  RETURN jsonb_build_object('ok', true, 'changed', true, 'status', 'manual_required');
END;
$fn_fail_market_pass_refund$;

-- 11-10. 대사 전용: 10분 넘게 processing 인 작업을 retryable_failed 로만 돌린다(페이앱 취소를 다시 보내지 않음 — 6-8). 경보도 같은 거래에.
CREATE OR REPLACE FUNCTION public.requeue_stuck_market_pass_refund(p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_requeue_stuck_market_pass_refund$
DECLARE
  v_request public.market_pass_refund_requests%ROWTYPE;
BEGIN
  IF p_request_id IS NULL THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND OR v_request.status <> 'processing' OR v_request.last_attempt_at IS NULL OR v_request.last_attempt_at > now() - interval '10 minutes' THEN
    RETURN jsonb_build_object('changed', false, 'status', v_request.status);
  END IF;
  UPDATE public.market_pass_refund_requests
     SET status = 'retryable_failed', failure_code = 'PASS_REFUND_PROCESSING_STUCK', retryable = true
   WHERE id = v_request.id;
  PERFORM public.market_pass_record_alert('PASS_REFUND_PROCESSING_STUCK', 'warning',
    '회원권 환불이 10분 넘게 처리 중이라 재처리 대기로 돌렸습니다. 페이앱 관리자에서 취소 여부를 확인한 뒤 [재처리]하세요.',
    jsonb_build_object('payment_order_id', v_request.order_id, 'request_id', v_request.id, 'source', 'requeue_stuck_market_pass_refund'));
  RETURN jsonb_build_object('changed', true, 'status', 'retryable_failed');
END;
$fn_requeue_stuck_market_pass_refund$;

-- 11-11. 대표 수동 완료(manual_required, 그리고 retryable_failed 는 '취소됨' + provider_admin_cancel 만). 콘솔 결과 필수 —
--   ⓐ 해제 안 된 승인취소 표식·취소 성공 기록이 있으면 '취소됨'+provider_admin_cancel 만 ⓑ '취소됨'이면 provider_admin_cancel 만
--   ⓒ '취소 안 됨'이면 계좌이체·페이앱 취소 요청만. 회원 요청이 10분 안에 페이앱을 시도했으면 계좌이체·취소 요청 거절(진행 중 전취소와의 경쟁).
CREATE OR REPLACE FUNCTION public.complete_manual_market_pass_refund(p_actor uuid, p_request_id uuid, p_external_method text, p_amount integer, p_note text, p_console_result text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_complete_manual_market_pass_refund$
DECLARE
  v_note text := NULLIF(btrim(p_note), '');
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_grant public.market_pass_grants%ROWTYPE;
  v_cancelled_evidence boolean;
  v_label text;
BEGIN
  IF p_request_id IS NULL OR p_external_method IS NULL OR p_external_method NOT IN ('payapp_cancel_request', 'bank_transfer', 'provider_admin_cancel')
     OR p_console_result IS NULL OR p_console_result NOT IN ('cancelled', 'not_cancelled')
     OR p_amount IS NULL OR v_note IS NULL OR char_length(v_note) > 1000 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_OWNER_ONLY');
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_REQUEST_INVALID');
  END IF;
  IF v_request.status = 'completed' THEN
    RETURN jsonb_build_object('ok', true, 'transitioned', false, 'already_completed', true, 'user_id', v_request.user_id);
  END IF;
  IF v_request.status = 'retryable_failed' THEN
    IF NOT (p_console_result = 'cancelled' AND p_external_method = 'provider_admin_cancel') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_RETRY_PENDING');
    END IF;
  ELSIF v_request.status <> 'manual_required' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_MANUAL_NOT_ALLOWED', 'status', v_request.status);
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  IF p_amount <> v_order.expected_amount THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_AMOUNT_MISMATCH');
  END IF;
  -- 진행 중 전취소와의 경쟁 막기(대사 requeue 기준과 같은 10분)
  IF v_request.origin = 'member_request' AND v_request.last_attempt_at IS NOT NULL AND v_request.last_attempt_at > now() - interval '10 minutes'
     AND p_external_method IN ('bank_transfer', 'payapp_cancel_request') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_CANCEL_IN_FLIGHT');
  END IF;
  v_cancelled_evidence := (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL)
                          OR v_request.provider_cancel_succeeded_at IS NOT NULL;
  IF v_cancelled_evidence AND NOT (p_console_result = 'cancelled' AND p_external_method = 'provider_admin_cancel') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_ALREADY_PROVIDER_CANCELLED');
  END IF;
  IF (p_console_result = 'cancelled' AND p_external_method <> 'provider_admin_cancel')
     OR (p_console_result = 'not_cancelled' AND p_external_method NOT IN ('bank_transfer', 'payapp_cancel_request')) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_METHOD_MISMATCH');
  END IF;
  -- 기록됐지만 아직 처리되지 않은 부분취소 표식이 있으면 5-3 이 처리한 뒤에(송금과 겹친 이중 환불 방지)
  IF v_order.partial_cancel_feedback_at IS NOT NULL AND v_order.partial_cancel_processed_at IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_CANCEL_PENDING');
  END IF;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  IF v_grant.status NOT IN ('held', 'refund_pending', 'revoked') OR v_order.status NOT IN ('completed', 'manual_review') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_GRANT_STATE_INVALID', 'grant_status', v_grant.status, 'order_status', v_order.status);
  END IF;
  UPDATE public.market_pass_refund_requests
     SET status = 'completed', completed_at = now(), external_method = p_external_method, console_result = p_console_result,
         console_checked_at = now(), console_checked_by = p_actor, resolved_by = p_actor, resolved_note = v_note
   WHERE id = v_request.id;
  IF v_grant.status IN ('held', 'refund_pending') THEN
    UPDATE public.market_pass_grants
       SET status = 'refunded', status_reason = 'refund_manual_complete', status_changed_at = now(), status_changed_by = p_actor
     WHERE id = v_grant.id;
    PERFORM public.market_pass_rechain(v_grant.user_id, v_grant.workspace_subject);
  END IF;
  UPDATE public.market_pass_orders SET status = 'refunded', reconcile_lease_until = NULL WHERE id = v_order.id;
  PERFORM public.market_pass_resolve_order_alerts(v_order.id, NULL, NULL);
  -- B1: 다른 주문(B)의 결제가 이 주문에 잘못 붙은 채 취소된 경우, 이 주문을 닫으면 B 쪽 경보도 닫는다(재검토 p1 — B 의 닫기 가드는 열로 계속 남는다)
  IF v_order.reference_mismatch_order_id IS NOT NULL THEN
    PERFORM public.market_pass_resolve_order_alerts(v_order.reference_mismatch_order_id, ARRAY['PASS_REFERENCE_MISMATCH_CANCEL'], NULL);
  END IF;
  PERFORM public.record_admin_audit(p_actor, 'market_pass_refund_manual_complete', 'market_pass_refund_request', v_request.id::text,
    v_request.user_id, v_request.refund_amount, v_note,
    jsonb_build_object('origin', v_request.origin, 'external_method', p_external_method, 'console_result', p_console_result,
                       'console_checked_at', now(), 'order_id', v_order.order_id, 'mul_no', v_order.mul_no,
                       'before_status', v_request.status, 'grant_status', v_grant.status,
                       'provider_partial_cancel_amount', v_request.provider_partial_cancel_amount),
    NULL);
  SELECT p.subject_label INTO v_label FROM public.market_pass_products p WHERE p.id = v_grant.product_id;
  RETURN jsonb_build_object('ok', true, 'transitioned', true, 'user_id', v_request.user_id, 'request_id', v_request.id,
                            'workspace_subject', v_grant.workspace_subject, 'subject_label', v_label, 'amount', v_request.refund_amount);
END;
$fn_complete_manual_market_pass_refund$;
