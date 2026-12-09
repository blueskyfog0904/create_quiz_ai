
-- 9. 취소 통보 처리(계획 5-3 — 충전 process_payapp_cancellation e0f752c7… 와 같은 틀) --------------------------------------------
--   잠금 없이 표식·열린 작업을 읽고 → ① 열린 작업 → ② 주문 → 다시 읽어 바뀌었으면 40001 → ③ → ④. 표식 하나만 처리한다.
--   결과(완료 집합 — 처리기 6-4): already_refunded · double_refund_suspected · cancelled_before_fulfillment · already_quarantined · refund_finalized ·
--     external_cancel_quarantined · partial_cancel_after_cancel · partial_cancel_unpaid · partial_cancel_quarantined · nothing_to_process · cancel_handling_failed
--   marker: 이번 호출이 처리한 표식('cancel'·'partial_cancel'), 처리할 표식이 없으면 NULL(처리기의 두 번째 호출 조건 — 계약 시험 ⑲).
--   경보는 이 함수가 같은 거래에 남긴다(문구 끝 고정 — 11-7). 환불 완료 회원 알림은 보내지 않고 transitioned·user_id 를 돌려준다.
CREATE OR REPLACE FUNCTION public.process_market_pass_cancellation(p_order_uuid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_process_market_pass_cancellation$
DECLARE
  v_open text[] := ARRAY['requested', 'processing', 'retryable_failed', 'manual_required'];
  v_order public.market_pass_orders%ROWTYPE;
  v_grant public.market_pass_grants%ROWTYPE;
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_marker text;
  v_pre_grant_id uuid;
  v_pre_request_id uuid;
  v_now_request_id uuid;
  v_admin_only boolean;
  v_cancel_key text;
  v_key_free boolean;
  v_held boolean;
  v_result text;
  v_detail jsonb := '{}'::jsonb;
  v_final jsonb;
  v_alert_code text;
  v_alert_severity text;
  v_alert_message text;
  v_error_state text;
  v_error_message text;
BEGIN
  -- 잠금 없이 읽어 처리할 표식과 잠글 행을 정한다
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_ORDER_NOT_FOUND';
  END IF;
  IF v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_processed_at IS NULL THEN
    v_marker := 'cancel';
  ELSIF v_order.partial_cancel_feedback_at IS NOT NULL AND v_order.partial_cancel_processed_at IS NULL THEN
    v_marker := 'partial_cancel';
  ELSE
    RETURN jsonb_build_object('ok', true, 'result', 'nothing_to_process', 'marker', NULL, 'payment_order_id', v_order.id, 'order_id', v_order.order_id);
  END IF;
  v_pre_grant_id := v_order.grant_id;
  IF v_pre_grant_id IS NOT NULL THEN
    SELECT r.id INTO v_pre_request_id FROM public.market_pass_refund_requests r
     WHERE r.grant_id = v_pre_grant_id AND r.status = ANY (v_open);
  END IF;

  BEGIN
    -- ① 열린 작업 → ② 주문 → 다시 읽기
    IF v_pre_request_id IS NOT NULL THEN
      SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = v_pre_request_id FOR UPDATE;
    END IF;
    SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
    IF v_order.grant_id IS NOT NULL THEN
      SELECT r.id INTO v_now_request_id FROM public.market_pass_refund_requests r
       WHERE r.grant_id = v_order.grant_id AND r.status = ANY (v_open);
    END IF;
    IF v_order.grant_id IS DISTINCT FROM v_pre_grant_id
       OR v_now_request_id IS DISTINCT FROM v_pre_request_id
       OR (v_marker = 'cancel' AND v_order.cancel_processed_at IS NOT NULL)
       OR (v_marker = 'partial_cancel' AND (v_order.partial_cancel_processed_at IS NOT NULL
                                            OR (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_processed_at IS NULL))) THEN
      RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'PASS_CANCELLATION_STATE_CHANGED';
    END IF;
    IF v_pre_request_id IS NULL THEN
      v_request := NULL;
    END IF;
    -- ③ → ④
    IF v_order.grant_id IS NOT NULL THEN
      PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_order.user_id::text || ':' || v_order.workspace_subject, 0));
      PERFORM 1 FROM public.market_pass_grants g
       WHERE g.user_id = v_order.user_id AND g.workspace_subject = v_order.workspace_subject
       ORDER BY g.starts_at, g.id
         FOR UPDATE;
      SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_order.grant_id;
    END IF;
    v_admin_only := v_order.paid_feedback_at IS NULL AND v_order.admin_paid_confirmed_at IS NOT NULL;
    v_cancel_key := 'payapp-cancel:' || v_order.mul_no;
    v_key_free := v_order.mul_no IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r WHERE r.provider_cancel_key = v_cancel_key);
    v_held := EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
                       WHERE e.user_id = v_order.user_id AND e.kind = 'late_payment' AND e.ref_id = v_order.id);

    IF v_marker = 'cancel' THEN
      IF v_order.status = 'refunded' OR v_grant.status = 'refunded' THEN
        -- ① 우리가 낸 환불이 끝난 뒤의 늦은 통보: 계좌로 돌려준 뒤 페이앱도 취소됐으면 이중 환불 의심
        IF EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                    WHERE r.order_id = v_order.id AND r.status = 'completed'
                      AND r.external_method = 'bank_transfer' AND r.provider_cancel_key IS NULL) THEN
          v_result := 'double_refund_suspected';
          v_detail := jsonb_build_object('source', 'bank_transfer_refund');
        ELSE
          v_result := 'already_refunded';
        END IF;
      ELSIF v_order.closed_without_grant_at IS NOT NULL THEN
        -- ② 닫힌 주문: 다시 열지 않는다
        IF v_order.closed_without_grant_method = 'bank_transfer' THEN
          v_result := 'double_refund_suspected';
          v_detail := jsonb_build_object('source', 'closed_order_bank_transfer');
        ELSE
          v_result := 'cancelled_before_fulfillment';
        END IF;
      ELSIF v_order.grant_id IS NULL THEN
        -- ③ 부여 전: 주문 failed(탈퇴 보류 주문도 — 돈은 페이앱이 돌려줌). 탈퇴 보류 경보는 대표 닫기가 닫으므로 남긴다.
        UPDATE public.market_pass_orders
           SET status = 'failed', failure_code = 'PAYAPP_CANCELLED_BEFORE_FULFILLMENT', reconcile_lease_until = NULL
         WHERE id = v_order.id;
        PERFORM public.market_pass_resolve_order_alerts(v_order.id, NULL, ARRAY['PAYMENT_FOR_WITHDRAWN_MEMBER']);
        v_result := 'cancelled_before_fulfillment';
        v_detail := jsonb_build_object('held_order', v_held);
      ELSIF v_request.id IS NOT NULL AND v_request.origin IN ('external_cancel', 'partial_cancel') THEN
        -- ④ 이미 격리됨
        v_result := 'already_quarantined';
        IF v_admin_only THEN
          v_detail := jsonb_build_object('reason', 'admin_confirmed_mul_no_unverified');
        END IF;
      ELSIF v_request.id IS NOT NULL AND v_admin_only THEN
        -- ⑤ 관리자 결제 확인 주문의 회원 요청: 자동 확정하지 않는다(사람이 넣은 mul_no 라 이 취소가 우리 결제인지 검증되지 않음)
        UPDATE public.market_pass_refund_requests
           SET status = 'manual_required', failure_code = 'PAYAPP_CANCEL_ADMIN_CONFIRMED_UNVERIFIED'
         WHERE id = v_request.id;
        UPDATE public.market_pass_grants
           SET status = 'held', status_reason = 'cancel_admin_confirmed_unverified', status_changed_at = now(), status_changed_by = NULL
         WHERE id = v_grant.id AND status IN ('active', 'refund_pending');
        v_result := 'already_quarantined';
        v_detail := jsonb_build_object('reason', 'admin_confirmed_mul_no_unverified', 'request_id', v_request.id);
      ELSIF v_request.id IS NOT NULL THEN
        -- ⑥ 회원 요청(열린 상태 어느 것이든): 전액 확정(대표 처리 전 콘솔 취소 포함)
        v_final := public.finalize_market_pass_refund(v_request.id, v_cancel_key, COALESCE(v_order.cancel_feedback_at, now()), 'feedback');
        v_result := 'refund_finalized';
        v_detail := jsonb_build_object('request_id', v_request.id, 'transitioned', COALESCE((v_final ->> 'transitioned')::boolean, false),
                                       'user_id', v_order.user_id, 'workspace_subject', v_order.workspace_subject,
                                       'subject_label', v_final ->> 'subject_label', 'amount', v_order.expected_amount);
      ELSIF v_grant.status IN ('active', 'held', 'refund_pending', 'revoked') THEN
        -- ⑦ 외부 취소(기간 active·held — 막고 대표 확인) / ⑧ revoked 기간(기간은 그대로)
        IF v_grant.status IN ('active', 'refund_pending') THEN
          UPDATE public.market_pass_grants
             SET status = 'held', status_reason = 'external_cancel', status_changed_at = now(), status_changed_by = NULL
           WHERE id = v_grant.id;
        END IF;
        INSERT INTO public.market_pass_refund_requests (user_id, grant_id, order_id, request_key, origin, requested_at, status, refund_amount,
                                                        provider_cancel_key, provider_cancelled_at, failure_code)
        VALUES (v_order.user_id, v_grant.id, v_order.id, gen_random_uuid(), 'external_cancel', now(), 'manual_required', v_order.expected_amount,
                CASE WHEN v_key_free THEN v_cancel_key END, v_order.cancel_feedback_at, 'PAYAPP_EXTERNAL_CANCEL');
        UPDATE public.market_pass_orders
           SET status = 'manual_review', failure_code = 'PAYAPP_EXTERNAL_CANCEL',
               manual_review_reason = '페이앱에서 회원권 결제가 취소되어 기간을 막고 대표 확인으로 보냈습니다.'
         WHERE id = v_order.id;
        v_result := 'external_cancel_quarantined';
        v_detail := jsonb_build_object('grant_status', v_grant.status);
        IF v_admin_only THEN
          v_detail := v_detail || jsonb_build_object('reason', 'admin_confirmed_mul_no_unverified');
        END IF;
      ELSE
        RAISE EXCEPTION 'PASS_CANCELLATION_UNHANDLED';
      END IF;
      UPDATE public.market_pass_orders SET cancel_processed_at = COALESCE(cancel_processed_at, now()) WHERE id = v_order.id;
    ELSE
      IF v_order.cancel_processed_at IS NOT NULL THEN
        -- ⑨ 승인취소를 이미 처리한 뒤
        v_result := 'partial_cancel_after_cancel';
        v_detail := jsonb_build_object('partial_cancel_amount', v_order.partial_cancel_amount);
      ELSIF v_order.closed_without_grant_at IS NOT NULL THEN
        -- ⑩ 닫힌 주문
        IF v_order.closed_without_grant_method = 'bank_transfer' THEN
          v_result := 'double_refund_suspected';
          v_detail := jsonb_build_object('source', 'closed_order_bank_transfer');
        ELSE
          v_result := 'partial_cancel_unpaid';
        END IF;
      ELSIF v_order.grant_id IS NULL THEN
        -- ⑪ 부여 전(탈퇴 보류 주문도 같음 — 닫기는 대표 close_withdrawn_member_market_pass_order(bank_transfer))
        UPDATE public.market_pass_orders
           SET status = 'manual_review', failure_code = 'PAYAPP_PARTIAL_CANCEL', reconcile_lease_until = NULL,
               manual_review_reason = '회원권 기간을 만들기 전에 페이앱 결제가 부분취소되었습니다.'
         WHERE id = v_order.id;
        v_result := 'partial_cancel_quarantined';
        v_detail := jsonb_build_object('held_order', v_held, 'partial_cancel_amount', v_order.partial_cancel_amount);
      ELSIF v_order.status = 'refunded' OR v_grant.status = 'refunded' THEN
        -- ⑪ᵃ 이미 환불이 끝난 뒤의 부분취소
        IF EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                    WHERE r.order_id = v_order.id AND r.status = 'completed'
                      AND r.external_method IN ('bank_transfer', 'payapp_cancel_request') AND r.provider_cancel_key IS NULL) THEN
          v_result := 'double_refund_suspected';
          v_detail := jsonb_build_object('source', 'manual_refund_then_partial_cancel', 'partial_cancel_amount', v_order.partial_cancel_amount);
        ELSE
          v_result := 'already_refunded';
          v_detail := jsonb_build_object('outcome', 'absorbed_by_refund', 'partial_cancel_amount', v_order.partial_cancel_amount);
        END IF;
      ELSIF v_grant.status IN ('active', 'refund_pending', 'held', 'revoked') THEN
        -- ⑪ᵇ revoked 기간 / ⑫ 부여 뒤 살아 있는 기간: 열린 작업이 있으면 그 작업을 수동 처리로, 없으면 부분취소 작업
        IF v_request.id IS NOT NULL THEN
          UPDATE public.market_pass_refund_requests
             SET status = 'manual_required', failure_code = 'PAYAPP_PARTIAL_CANCEL',
                 provider_partial_cancel_amount = COALESCE(provider_partial_cancel_amount, v_order.partial_cancel_amount)
           WHERE id = v_request.id;
        ELSE
          INSERT INTO public.market_pass_refund_requests (user_id, grant_id, order_id, request_key, origin, requested_at, status, refund_amount,
                                                          provider_partial_cancel_amount, failure_code)
          VALUES (v_order.user_id, v_grant.id, v_order.id, gen_random_uuid(), 'partial_cancel', now(), 'manual_required', v_order.expected_amount,
                  v_order.partial_cancel_amount, 'PAYAPP_PARTIAL_CANCEL');
        END IF;
        IF v_grant.status IN ('active', 'refund_pending') THEN
          UPDATE public.market_pass_grants
             SET status = 'held', status_reason = 'partial_cancel', status_changed_at = now(), status_changed_by = NULL
           WHERE id = v_grant.id;
        END IF;
        UPDATE public.market_pass_orders
           SET status = 'manual_review', failure_code = 'PAYAPP_PARTIAL_CANCEL',
               manual_review_reason = '회원권 결제가 페이앱에서 부분취소되어 기간을 막고 대표 확인으로 보냈습니다.'
         WHERE id = v_order.id;
        v_result := 'partial_cancel_quarantined';
        v_detail := jsonb_build_object('grant_status', v_grant.status, 'partial_cancel_amount', v_order.partial_cancel_amount);
      ELSE
        RAISE EXCEPTION 'PASS_CANCELLATION_UNHANDLED';
      END IF;
      UPDATE public.market_pass_orders SET partial_cancel_processed_at = COALESCE(partial_cancel_processed_at, now()) WHERE id = v_order.id;
    END IF;
  EXCEPTION
    WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_error_state = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
      -- 재시도 계열은 삼키지 않는다(일시적 경합이 처리 실패로 판매를 끄지 않게 — 충전 282줄)
      IF v_error_state IN ('40001', '40P01', '55P03') THEN
        RAISE;
      END IF;
      v_result := NULL;
  END;

  IF v_result IS NOT NULL THEN
    IF v_order.reference_mismatch_order_id IS NOT NULL THEN
      v_detail := COALESCE(v_detail, '{}'::jsonb) || jsonb_build_object('reference_mismatch_order_id', v_order.reference_mismatch_order_id);
    END IF;
    v_alert_code := CASE
      WHEN v_result = 'double_refund_suspected' THEN 'PAYAPP_DOUBLE_REFUND_SUSPECTED'
      WHEN v_result = 'already_quarantined' AND v_marker = 'cancel' THEN 'PAYAPP_CANCEL_AFTER_QUARANTINE'
      WHEN v_result = 'external_cancel_quarantined' THEN 'PAYAPP_EXTERNAL_CANCEL'
      WHEN v_result = 'partial_cancel_after_cancel' THEN 'PAYAPP_PARTIAL_CANCEL_AFTER_CANCEL'
      WHEN v_result = 'partial_cancel_quarantined' THEN 'PAYAPP_PARTIAL_CANCEL'
      WHEN v_result = 'already_refunded' AND v_marker = 'partial_cancel' THEN 'PAYAPP_PARTIAL_CANCEL_ABSORBED'
    END;
    IF v_alert_code IS NOT NULL THEN
      v_alert_severity := CASE WHEN v_alert_code IN ('PAYAPP_PARTIAL_CANCEL_AFTER_CANCEL', 'PAYAPP_PARTIAL_CANCEL_ABSORBED') THEN 'warning' ELSE 'critical' END;
      v_alert_message := CASE v_alert_code
        WHEN 'PAYAPP_DOUBLE_REFUND_SUSPECTED' THEN '계좌이체로 돌려준 회원권 결제가 페이앱에서도 취소되었습니다(이중 환불 의심).'
        WHEN 'PAYAPP_CANCEL_AFTER_QUARANTINE' THEN
          CASE WHEN v_detail ? 'reference_mismatch_order_id'
            THEN '다른 회원권 주문의 결제가 관리자 결제 확인으로 이 주문에 잘못 붙어 있었고 그 결제가 페이앱에서 취소되었습니다. 격리 해제하지 말고 콘솔 결과 ''취소됨''으로 수동 완료(콘솔 취소)하세요.'
            WHEN v_detail ->> 'reason' = 'admin_confirmed_mul_no_unverified'
            THEN '관리자가 결제 확인한 회원권 결제가 페이앱에서 승인취소되었습니다. 이 사이트 결제의 취소인지 페이앱 콘솔과 먼저 대조하세요.'
            ELSE '확인 중인 회원권 결제가 페이앱에서 승인취소되었습니다. 전액 환불 기준으로 수동 완료하세요.' END
        WHEN 'PAYAPP_EXTERNAL_CANCEL' THEN
          CASE WHEN v_detail ? 'reference_mismatch_order_id'
            THEN '다른 회원권 주문의 결제가 관리자 결제 확인으로 이 주문에 잘못 붙어 있었고 그 결제가 페이앱에서 취소되어 기간을 막았습니다. 격리 해제하지 말고 콘솔 결과 ''취소됨''으로 수동 완료(콘솔 취소)하세요.'
            WHEN v_detail ->> 'reason' = 'admin_confirmed_mul_no_unverified'
            THEN '관리자가 결제 확인한 회원권 결제가 페이앱에서 승인취소되어 기간을 막았습니다. 이 사이트 결제의 취소인지 페이앱 콘솔과 먼저 대조하세요.'
            ELSE '회원권 결제가 페이앱에서 승인취소되어 기간을 막았습니다. 페이앱 콘솔에서 확인한 뒤 수동 완료하세요.' END
        WHEN 'PAYAPP_PARTIAL_CANCEL_AFTER_CANCEL' THEN '승인취소를 처리한 회원권 결제에 부분취소가 통보되었습니다. 실제 환불액을 확인하세요.'
        WHEN 'PAYAPP_PARTIAL_CANCEL' THEN '회원권 결제가 페이앱에서 부분취소되었습니다. 남은 금액을 돌려준 뒤 수동으로 닫으세요.'
        WHEN 'PAYAPP_PARTIAL_CANCEL_ABSORBED' THEN '환불이 끝난 회원권 결제에 부분취소가 통보되었습니다. 실제 환불액을 확인하세요.'
      END;
      PERFORM public.market_pass_record_alert(v_alert_code, v_alert_severity, v_alert_message,
        jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'mul_no', v_order.mul_no,
                           'source', 'process_market_pass_cancellation', 'marker', v_marker)
        || (COALESCE(v_detail, '{}'::jsonb) - 'request_id' - 'user_id' - 'transitioned' - 'workspace_subject' - 'subject_label' - 'amount'));
    END IF;
    RETURN jsonb_build_object('ok', true, 'result', v_result, 'marker', v_marker, 'payment_order_id', v_order.id,
                              'order_id', v_order.order_id, 'user_id', v_order.user_id) || v_detail;
  END IF;

  -- 처리 중 예외 대체 경로: 같은 잠금 순서로 다시 잡고 기간을 묶고 확인 대기로 보낸 뒤 처리 시각을 남긴다(충전 338-530줄)
  v_request := NULL;
  v_grant := NULL;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid;
  IF v_order.grant_id IS NOT NULL THEN
    SELECT * INTO v_request FROM public.market_pass_refund_requests r
     WHERE r.grant_id = v_order.grant_id AND r.status = ANY (v_open)
       FOR UPDATE;
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF v_order.grant_id IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_order.user_id::text || ':' || v_order.workspace_subject, 0));
    PERFORM 1 FROM public.market_pass_grants g
     WHERE g.user_id = v_order.user_id AND g.workspace_subject = v_order.workspace_subject
     ORDER BY g.starts_at, g.id
       FOR UPDATE;
    SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_order.grant_id;
  END IF;
  v_held := EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
                     WHERE e.user_id = v_order.user_id AND e.kind = 'late_payment' AND e.ref_id = v_order.id);
  v_cancel_key := 'payapp-cancel:' || v_order.mul_no;
  v_key_free := v_order.mul_no IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r WHERE r.provider_cancel_key = v_cancel_key);
  v_alert_code := 'PAYAPP_CANCEL_HANDLING_FAILED';
  v_detail := jsonb_build_object('error_state', v_error_state);

  IF v_order.closed_without_grant_at IS NOT NULL THEN
    -- 닫힌 주문: 상태 그대로(failed), 처리 시각·경보만
    v_detail := v_detail || jsonb_build_object('closed', true);
    IF v_order.closed_without_grant_method = 'bank_transfer' AND v_marker = 'cancel' THEN
      v_alert_code := 'PAYAPP_DOUBLE_REFUND_SUSPECTED';
    END IF;
  ELSIF v_held AND v_order.grant_id IS NULL THEN
    -- 탈퇴 보류 주문: 상태 그대로, 처리 시각·경보만(닫기는 대표 close_withdrawn_member_market_pass_order)
    v_detail := v_detail || jsonb_build_object('held_order', true);
  ELSIF v_grant.id IS NOT NULL AND v_grant.status <> 'refunded' THEN
    IF v_request.id IS NOT NULL THEN
      -- origin 은 바꾸지 않는다(회원 요청은 member_request 그대로)
      UPDATE public.market_pass_refund_requests
         SET status = 'manual_required', failure_code = 'PAYAPP_CANCEL_HANDLING_FAILED',
             provider_partial_cancel_amount = CASE WHEN v_marker = 'partial_cancel'
                                                   THEN COALESCE(provider_partial_cancel_amount, v_order.partial_cancel_amount)
                                                   ELSE provider_partial_cancel_amount END
       WHERE id = v_request.id;
    ELSE
      INSERT INTO public.market_pass_refund_requests (user_id, grant_id, order_id, request_key, origin, requested_at, status, refund_amount,
                                                      provider_cancel_key, provider_cancelled_at, provider_partial_cancel_amount, failure_code)
      VALUES (v_order.user_id, v_grant.id, v_order.id, gen_random_uuid(),
              CASE WHEN v_marker = 'cancel' THEN 'external_cancel' ELSE 'partial_cancel' END,
              now(), 'manual_required', v_order.expected_amount,
              CASE WHEN v_marker = 'cancel' AND v_key_free THEN v_cancel_key END,
              CASE WHEN v_marker = 'cancel' THEN v_order.cancel_feedback_at END,
              CASE WHEN v_marker = 'partial_cancel' THEN v_order.partial_cancel_amount END,
              'PAYAPP_CANCEL_HANDLING_FAILED');
    END IF;
    UPDATE public.market_pass_grants
       SET status = 'held', status_reason = 'cancel_handling_failed', status_changed_at = now(), status_changed_by = NULL
     WHERE id = v_grant.id AND status IN ('active', 'refund_pending');
    IF v_order.status <> 'refunded' THEN
      UPDATE public.market_pass_orders
         SET status = 'manual_review', failure_code = 'PAYAPP_CANCEL_HANDLING_FAILED',
             manual_review_reason = left(format('페이앱 취소 통보를 자동으로 처리하지 못했습니다(%s): %s', v_error_state, v_error_message), 500)
       WHERE id = v_order.id;
    END IF;
  ELSIF v_grant.id IS NOT NULL THEN
    -- 기간이 refunded(주문도 refunded): 바꾸지 않는다
    v_detail := v_detail || jsonb_build_object('grant_status', 'refunded');
  ELSIF v_order.status NOT IN ('failed', 'refunded') THEN
    UPDATE public.market_pass_orders
       SET status = 'manual_review', failure_code = 'PAYAPP_CANCEL_HANDLING_FAILED', reconcile_lease_until = NULL,
           manual_review_reason = left(format('페이앱 취소 통보를 자동으로 처리하지 못했습니다(%s): %s', v_error_state, v_error_message), 500)
     WHERE id = v_order.id;
  END IF;
  UPDATE public.market_pass_orders
     SET cancel_processed_at = CASE WHEN v_marker = 'cancel' THEN COALESCE(cancel_processed_at, now()) ELSE cancel_processed_at END,
         partial_cancel_processed_at = CASE WHEN v_marker = 'partial_cancel' THEN COALESCE(partial_cancel_processed_at, now()) ELSE partial_cancel_processed_at END
   WHERE id = v_order.id;
  PERFORM public.market_pass_record_alert(v_alert_code, 'critical',
    CASE WHEN v_alert_code = 'PAYAPP_DOUBLE_REFUND_SUSPECTED'
         THEN '계좌이체로 돌려주고 닫은 회원권 주문이 페이앱에서도 취소되었습니다(이중 환불 의심).'
         ELSE '회원권 취소 처리에 실패해 기간을 묶고 확인 대기로 보냈습니다.' END,
    jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'mul_no', v_order.mul_no,
                       'source', 'process_market_pass_cancellation', 'marker', v_marker) || v_detail);
  RETURN jsonb_build_object('ok', true, 'result', 'cancel_handling_failed', 'marker', v_marker, 'payment_order_id', v_order.id,
                            'order_id', v_order.order_id) || v_detail;
END;
$fn_process_market_pass_cancellation$;
