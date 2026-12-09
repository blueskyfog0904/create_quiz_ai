CREATE OR REPLACE FUNCTION public.enforce_payment_reconciliation_health()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_enforce_payment_reconciliation_health$
DECLARE
  v_scheduler public.payment_reconciliation_scheduler%ROWTYPE;
  v_stale_count integer;
  v_manual_count integer;
  v_backlog integer;
  v_scheduler_stale boolean;
  v_should_disable boolean;
  v_code text;
  v_message text;
  v_kakao_marker_active_count integer;
  v_kakao_marker_frozen_count integer;
  v_kakao_marker_disable boolean;
  v_payapp_unfulfilled_count integer;
  v_payapp_money_review_count integer;
  v_payapp_cancel_active_count integer;
  v_payapp_cancel_frozen_count integer;
  v_payapp_scheduler_unhealthy boolean;
  v_payapp_disable boolean;
  v_payapp_code text;
  v_feedback_ack timestamptz;
  v_feedback_unprocessed_count integer;
  v_feedback_latest timestamptz;
-- [32번] 시작
  v_pass jsonb;
  v_pass_stop boolean := false;
  v_alert jsonb;
  v_saved_lock_timeout text;
-- [32번] 끝
BEGIN
  SELECT *
    INTO v_scheduler
    FROM public.payment_reconciliation_scheduler
   WHERE id = 1;

  SELECT COUNT(*)::integer
    INTO v_stale_count
    FROM public.payment_orders
   WHERE provider = 'kakaopay'
     AND status IN ('confirming', 'fulfillment_pending')
     AND updated_at <= now() - interval '10 minutes';

  SELECT COUNT(*)::integer
    INTO v_manual_count
    FROM public.payment_orders
   WHERE provider = 'kakaopay'
     AND status = 'manual_review';

  v_backlog := public.payment_reconciliation_backlog_count();
  v_scheduler_stale := v_scheduler.last_started_at IS NOT NULL
    AND (
      v_scheduler.last_succeeded_at IS NULL
      OR v_scheduler.last_succeeded_at <= now() - interval '15 minutes'
    );
  v_should_disable := v_stale_count > 0
    OR v_manual_count > 0
    OR v_scheduler_stale
    OR v_scheduler.consecutive_failures >= 3;

  IF v_stale_count > 0 THEN
    v_code := 'PAYMENT_RECONCILIATION_STALE_PAYMENT';
    v_message := '10분 이상 완료되지 않은 카카오페이 승인 또는 지급 건이 있습니다.';
  ELSIF v_manual_count > 0 THEN
    v_code := 'PAYMENT_RECONCILIATION_MANUAL_REVIEW';
    v_message := '카카오페이 대사 수동 확인 건이 있습니다.';
  ELSIF v_scheduler.consecutive_failures >= 3 THEN
    v_code := 'PAYMENT_RECONCILIATION_REPEATED_FAILURE';
    v_message := '결제 대사 작업이 3회 연속 실패했습니다.';
  ELSIF v_scheduler_stale THEN
    v_code := 'PAYMENT_RECONCILIATION_SCHEDULER_STALE';
    v_message := '결제 대사 성공 기록이 15분 이상 갱신되지 않았습니다.';
  END IF;

  IF v_should_disable THEN
    UPDATE public.payment_runtime_config
       SET kakaopay_accepts_new_orders = false,
           changed_at = now(),
           changed_by = 'payment_reconciliation_health',
           change_ticket = v_code
     WHERE id = true
       AND kakaopay_accepts_new_orders = true;

    INSERT INTO public.payment_reconciliation_alerts (
      code,
      severity,
      message,
      details
    )
    SELECT
      v_code,
      'critical',
      v_message,
      jsonb_build_object(
        'stale_count', v_stale_count,
        'manual_review_count', v_manual_count,
        'backlog', v_backlog,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    WHERE NOT EXISTS (
      SELECT 1
        FROM public.payment_reconciliation_alerts pra
       WHERE pra.code = v_code
         AND pra.resolved_at IS NULL
    );
  END IF;

  -- 카카오 부분취소 표식 블록: 미처리 표식 + 크레딧 사용 가능이 10분을 넘으면 카카오 판매를 끈다.
  SELECT
    COUNT(*) FILTER (WHERE cs.status = 'active')::integer,
    COUNT(*) FILTER (WHERE cs.status IS DISTINCT FROM 'active')::integer
    INTO v_kakao_marker_active_count, v_kakao_marker_frozen_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
    LEFT JOIN public.credit_sources cs ON cs.payment_order_id = po.id
   WHERE po.provider = 'kakaopay'
     AND ppt.partial_cancel_feedback_recorded_at <= now() - interval '10 minutes'
     AND ppt.partial_cancel_processed_at IS NULL;

  v_kakao_marker_disable := v_kakao_marker_active_count > 0;

  IF v_kakao_marker_disable THEN
    UPDATE public.payment_runtime_config
       SET kakaopay_accepts_new_orders = false,
           changed_at = now(),
           changed_by = 'payment_reconciliation_health',
           change_ticket = 'KAKAOPAY_PARTIAL_CANCEL_UNPROCESSED'
     WHERE id = true
       AND kakaopay_accepts_new_orders = true;

    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'KAKAOPAY_PARTIAL_CANCEL_UNPROCESSED',
      'critical',
      '카카오페이 부분취소 처리가 10분 넘게 끝나지 않았고 크레딧을 쓸 수 있는 상태입니다.',
      jsonb_build_object('count', v_kakao_marker_active_count)
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  ELSIF v_kakao_marker_frozen_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'KAKAOPAY_PARTIAL_CANCEL_UNPROCESSED_FROZEN',
      'warning',
      '카카오페이 부분취소 처리가 10분 넘게 끝나지 않았습니다(크레딧은 묶여 있음).',
      jsonb_build_object('count', v_kakao_marker_frozen_count)
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  -- 페이앱 블록: 돈이 걸린 위험만 판매를 끈다.
  SELECT COUNT(*)::integer
    INTO v_payapp_unfulfilled_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND ppt.paid_feedback_recorded_at <= now() - interval '10 minutes'
     AND po.source_id IS NULL
     -- [10번] 시작
-- [10번 원래]      AND ppt.cancel_feedback_recorded_at IS NULL
-- [10번 원래]      AND ppt.partial_cancel_feedback_recorded_at IS NULL;
     AND ppt.cancel_feedback_recorded_at IS NULL
     AND ppt.partial_cancel_feedback_recorded_at IS NULL
     AND NOT EXISTS ( SELECT 1 FROM public.withdrawn_member_record_events wre WHERE wre.kind = 'held_order_closed' AND wre.ref_id = po.id );
     -- [10번] 끝

  SELECT COUNT(*)::integer
    INTO v_payapp_money_review_count
    FROM public.payment_orders po
   WHERE po.provider = 'payapp'
     AND po.status = 'manual_review'
     AND po.failure_code IN (
       'PAYAPP_FEEDBACK_MISMATCH',
       'PAYAPP_MUL_NO_CONFLICT',
       'PAYAPP_PARTIAL_CANCEL',
       'PAYAPP_READY_CANCEL_FAILED',
       'PAYAPP_FULFILLMENT_RETRY_EXHAUSTED',
       'PAYAPP_CANCEL_HANDLING_FAILED'
     );

  SELECT
    COUNT(*) FILTER (WHERE cs.status = 'active')::integer,
    COUNT(*) FILTER (WHERE cs.status IS DISTINCT FROM 'active')::integer
    INTO v_payapp_cancel_active_count, v_payapp_cancel_frozen_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
    LEFT JOIN public.credit_sources cs ON cs.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND (
       (ppt.cancel_feedback_recorded_at <= now() - interval '10 minutes'
        AND ppt.cancel_processed_at IS NULL)
       OR (ppt.partial_cancel_feedback_recorded_at <= now() - interval '10 minutes'
           AND ppt.partial_cancel_processed_at IS NULL)
     );

  v_payapp_scheduler_unhealthy := v_scheduler_stale OR v_scheduler.consecutive_failures >= 3;

  v_payapp_disable := v_payapp_unfulfilled_count > 0
    OR v_payapp_money_review_count > 0
    OR v_payapp_cancel_active_count > 0
    OR v_payapp_scheduler_unhealthy;

  -- change_ticket에 남길 첫 code. 경보는 아래에서 조건마다 따로 남긴다.
  IF v_payapp_unfulfilled_count > 0 THEN
    v_payapp_code := 'PAYAPP_PAID_UNFULFILLED';
  ELSIF v_payapp_cancel_active_count > 0 THEN
    v_payapp_code := 'PAYAPP_CANCEL_UNPROCESSED';
  ELSIF v_payapp_money_review_count > 0 THEN
    v_payapp_code := 'PAYAPP_MONEY_RISK_REVIEW';
  ELSIF v_payapp_scheduler_unhealthy THEN
    v_payapp_code := 'PAYAPP_RECONCILIATION_UNHEALTHY';
  END IF;

  IF v_payapp_disable THEN
    UPDATE public.payment_runtime_config
       SET payapp_accepts_new_orders = false,
           changed_at = now(),
           changed_by = 'payment_reconciliation_health',
           change_ticket = v_payapp_code
     WHERE id = true
       AND payapp_accepts_new_orders = true;
  END IF;

  -- 스케줄러 이상은 기존 블록이 이미 경보를 남기므로 돈 위험 조건만 페이앱 경보로 남긴다.
  -- 조건마다 따로 남겨 한 조건이 다른 조건(특히 취소 미처리)을 가리지 않게 한다.
  IF v_payapp_unfulfilled_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_PAID_UNFULFILLED',
      'critical',
      '결제완료가 기록됐지만 10분 넘게 크레딧이 지급되지 않은 페이앱 건이 있습니다.',
      jsonb_build_object(
        'paid_unfulfilled_count', v_payapp_unfulfilled_count,
        'money_review_count', v_payapp_money_review_count,
        'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  IF v_payapp_cancel_active_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_CANCEL_UNPROCESSED',
      'critical',
      '페이앱 취소 처리가 10분 넘게 끝나지 않았고 크레딧을 쓸 수 있는 상태입니다.',
      jsonb_build_object(
        'paid_unfulfilled_count', v_payapp_unfulfilled_count,
        'money_review_count', v_payapp_money_review_count,
        'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  IF v_payapp_money_review_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_MONEY_RISK_REVIEW',
      'critical',
      '돈이 걸린 페이앱 수동 확인 건이 있습니다.',
      jsonb_build_object(
        'paid_unfulfilled_count', v_payapp_unfulfilled_count,
        'money_review_count', v_payapp_money_review_count,
        'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  IF v_payapp_cancel_frozen_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_CANCEL_UNPROCESSED_FROZEN',
      'warning',
      '페이앱 취소 처리가 10분 넘게 끝나지 않았습니다(크레딧은 묶여 있거나 지급 전).',
      jsonb_build_object('count', v_payapp_cancel_frozen_count)
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  -- 기록되지 않은 페이앱 통보: 경보만 남기고 판매는 끄지 않는다.
  -- 이미 확인(해소)된 경보가 덮은 시각 이후만 센다. 해소하면 다시 울리지 않는다.
  SELECT MAX((details->>'latest_received_at')::timestamptz)
    INTO v_feedback_ack
    FROM public.payment_reconciliation_alerts
   WHERE code = 'PAYAPP_FEEDBACK_UNPROCESSED';

  -- pending·failed는 payment_webhook_events_pending_idx, 표식 없이 ignored로 닫힌 취소 계열 통보는
  -- payment_webhook_events_ignored_cancel_idx를 타도록 두 부분으로 나눈다.
  -- PROCESS: 실패는 표식이 이미 커밋된 경우라 취소 미처리 점검과 대사가 다룬다. 사이트 밖 통보는 뺀다.
  SELECT COUNT(*)::integer, MAX(e.received_at)
    INTO v_feedback_unprocessed_count, v_feedback_latest
    FROM (
      SELECT pwe.received_at
        FROM public.payment_webhook_events pwe
       WHERE pwe.processing_status IN ('pending', 'failed')
         AND pwe.transmission_id LIKE 'payapp:%'
         AND pwe.received_at <= now() - interval '30 minutes'
         AND pwe.received_at > COALESCE(v_feedback_ack, '-infinity'::timestamptz)
         AND (pwe.processing_status = 'pending'
              OR COALESCE(pwe.last_error_code, '') NOT LIKE 'PROCESS:%')
      UNION ALL
      SELECT pwe.received_at
        FROM public.payment_webhook_events pwe
       WHERE pwe.processing_status = 'ignored'
         AND pwe.event_type IN ('PAYAPP_PAY_STATE_9', 'PAYAPP_PAY_STATE_64', 'PAYAPP_PAY_STATE_70', 'PAYAPP_PAY_STATE_71')
         AND pwe.transmission_id LIKE 'payapp:%'
         AND pwe.received_at <= now() - interval '30 minutes'
         AND pwe.received_at > COALESCE(v_feedback_ack, '-infinity'::timestamptz)
         AND COALESCE(pwe.last_error_code, '') <> 'PAYAPP_FOREIGN_FEEDBACK'
    ) e;

  IF v_feedback_unprocessed_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES ('PAYAPP_FEEDBACK_UNPROCESSED', 'critical',
            '30분 넘게 처리되지 않은 페이앱 통보가 있습니다. 페이앱 관리자 내역과 대조하세요.',
            jsonb_build_object('count', v_feedback_unprocessed_count, 'latest_received_at', v_feedback_latest))
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

-- [32번] 시작
  -- 회원권 점검 격리 블록(계획 6-7): 충전 판정·스위치 변경 뒤에만, 어떤 오류도 enforce·finish 를 되돌리지 않게 바깥 블록으로 감싼다.
  v_saved_lock_timeout := current_setting('lock_timeout');
  BEGIN
    PERFORM set_config('lock_timeout', '2s', true);
    -- (1) 스냅숏 읽기와 판정 값 꺼내기 — 실패하면 회원권 판정 없음으로 보고 경보만
    BEGIN
      v_pass := public.market_pass_health_snapshot();
      v_pass_stop := COALESCE((v_pass ->> 'stop_sales')::boolean, false);
      IF jsonb_typeof(COALESCE(v_pass -> 'alerts', '[]'::jsonb)) <> 'array' THEN
        RAISE EXCEPTION 'PASS_HEALTH_SNAPSHOT_SHAPE_INVALID';
      END IF;
    EXCEPTION WHEN OTHERS THEN
      v_pass := jsonb_build_object('pass_check_failed', true, 'sqlstate', SQLSTATE,
                                   'retryable', SQLSTATE IN ('40001', '40P01', '55P03'));
      v_pass_stop := false;
    END;
    -- (2) 판매 끄기 — 스냅숏이 정상이고 끄라고 할 때만(충전 블록과 같은 문장 모양). 실패해도 (3) 경보는 남긴다
    IF v_pass_stop THEN
      BEGIN
        UPDATE public.payment_runtime_config
           SET payapp_accepts_new_orders = false,
               changed_at = now(),
               changed_by = 'payment_reconciliation_health',
               change_ticket = COALESCE(v_pass ->> 'stop_code', 'PASS_HEALTH_STOP')
         WHERE id = true
           AND payapp_accepts_new_orders = true;
      EXCEPTION WHEN OTHERS THEN
        v_pass := v_pass || jsonb_build_object('stop_sales_failed', true, 'stop_sales_sqlstate', SQLSTATE,
                                               'retryable', SQLSTATE IN ('40001', '40P01', '55P03'));
      END;
    END IF;
    -- (3) 경보 — 후보 목록 읽기(jsonb_array_elements)도 하위 블록 안(14-1 ㉙ 6판), 후보마다 따로 하위 블록
    IF NOT (v_pass ? 'pass_check_failed') THEN
      BEGIN
        FOR v_alert IN SELECT e.value FROM jsonb_array_elements(COALESCE(v_pass -> 'alerts', '[]'::jsonb)) AS e LOOP
          BEGIN
            PERFORM public.record_payment_alert(v_alert ->> 'code', v_alert ->> 'severity', v_alert ->> 'message', v_alert -> 'details');
          EXCEPTION WHEN OTHERS THEN
            RAISE WARNING 'PASS_HEALTH_ALERT_FAILED % %', v_alert ->> 'code', SQLSTATE;
          END;
        END LOOP;
      EXCEPTION WHEN OTHERS THEN
        RAISE WARNING 'PASS_HEALTH_ALERT_LIST_FAILED %', SQLSTATE;
      END;
    END IF;
    -- (4) 점검 실패 경보 / 정상이면 해소(경보마다 그 조건을 다시 본다 — 스냅숏 목록과의 차집합이 아님)
    BEGIN
      IF (v_pass ? 'pass_check_failed') OR (v_pass ? 'stop_sales_failed') THEN
        PERFORM public.record_payment_alert(
          CASE WHEN COALESCE((v_pass ->> 'retryable')::boolean, false) THEN 'PASS_HEALTH_CHECK_RETRYABLE' ELSE 'PASS_HEALTH_CHECK_FAILED' END,
          CASE WHEN COALESCE((v_pass ->> 'retryable')::boolean, false) THEN 'warning' ELSE 'critical' END,
          '회원권 자동 점검이 실패하고 있습니다 — 고칠 때까지 관리자 > 회원권 ''상품'' 탭에서 회원권 판매를 끄는 것을 검토하세요(대표가 처리) — 관리자 > 회원권(/admin/passes)에서 대표가 처리',
          jsonb_build_object('dedupe_key', CASE WHEN COALESCE((v_pass ->> 'retryable')::boolean, false)
                                                THEN 'pass_health_check_retryable' ELSE 'pass_health_check_failed' END,
                             'sqlstate', COALESCE(v_pass ->> 'sqlstate', v_pass ->> 'stop_sales_sqlstate'),
                             'retryable', COALESCE((v_pass ->> 'retryable')::boolean, false),
                             'stop_sales_failed', v_pass ? 'stop_sales_failed'));
      ELSE
        UPDATE public.payment_reconciliation_alerts a
           SET resolved_at = now()
         WHERE a.resolved_at IS NULL
           AND (a.code IN ('PASS_HEALTH_CHECK_FAILED', 'PASS_HEALTH_CHECK_RETRYABLE')
                OR (a.code = 'PASS_PAID_UNFULFILLED' AND (v_pass ->> 'paid_unfulfilled_count')::integer = 0)
                OR (a.code = 'PASS_MONEY_REVIEW' AND (v_pass ->> 'money_review_count')::integer = 0)
                OR (a.code = 'PASS_CANCEL_MARKER_STALE' AND (v_pass ->> 'cancel_unprocessed_active_count')::integer = 0)
                OR (a.code = 'PASS_CANCEL_MARKER_STALE_FROZEN' AND (v_pass ->> 'cancel_unprocessed_frozen_count')::integer = 0)
                OR (a.code = 'PASS_REFUND_PROCESSING_STUCK_UNREQUEUED'
                    AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                                     WHERE r.id::text = a.details ->> 'pass_request_id' AND r.status = 'processing'
                                       AND r.last_attempt_at <= now() - interval '20 minutes'))
                OR (a.code = 'PASS_REFUND_REQUEST_WAITING'
                    AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                                     WHERE r.id::text = a.details ->> 'pass_request_id' AND r.status = 'requested'))
                OR (a.code = 'PASS_CANCEL_REQUEST_UNCONFIRMED'
                    AND EXISTS (SELECT 1 FROM public.market_pass_orders o
                                 WHERE o.id::text = a.details ->> 'payment_order_id'
                                   AND ((o.cancel_feedback_at IS NOT NULL AND o.cancel_marker_dismissed_at IS NULL)
                                        OR o.cancel_request_confirmed_at IS NOT NULL
                                        OR EXISTS (SELECT 1 FROM public.market_pass_orders x
                                                    WHERE x.reference_mismatch_order_id = o.id AND x.cancel_feedback_at IS NOT NULL)))));
      END IF;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'PASS_HEALTH_RESULT_RECORD_FAILED %', SQLSTATE;
    END;
    PERFORM set_config('lock_timeout', v_saved_lock_timeout, true);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'PASS_HEALTH_BLOCK_FAILED %', SQLSTATE;
  END;
-- [32번] 끝
  RETURN jsonb_build_object(
    'healthy', NOT (v_should_disable OR v_kakao_marker_disable),
    'backlog', v_backlog,
    'stale_count', v_stale_count,
    'manual_review_count', v_manual_count,
    'consecutive_failures', v_scheduler.consecutive_failures,
    'last_started_at', v_scheduler.last_started_at,
    'last_succeeded_at', v_scheduler.last_succeeded_at,
    'kakaopay_disabled', v_should_disable OR v_kakao_marker_disable,
-- [32번] 시작
-- [32번 원래]     'payapp_disabled', v_payapp_disable
-- [32번 원래]   );
    'payapp_disabled', v_payapp_disable,
    'market_pass', v_pass
  );
-- [32번] 끝
END;
$fn_enforce_payment_reconciliation_health$;
