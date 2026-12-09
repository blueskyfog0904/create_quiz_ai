CREATE OR REPLACE FUNCTION public.payapp_sales_resume_blockers()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_payapp_sales_resume_blockers$
DECLARE
  v_scheduler public.payment_reconciliation_scheduler%ROWTYPE;
  v_scheduler_stale boolean;
  v_payapp_unfulfilled_count integer;
  v_payapp_money_review_count integer;
  v_payapp_cancel_active_count integer;
-- [32번] 시작
  v_pass jsonb;
  v_pass_unfulfilled integer := 0;
  v_pass_money_review integer := 0;
  v_pass_cancel_active integer := 0;
  v_pass_check_failed boolean := false;
  v_saved_lock_timeout text;
-- [32번] 끝
BEGIN
  SELECT *
    INTO v_scheduler
    FROM public.payment_reconciliation_scheduler
   WHERE id = 1;

  v_scheduler_stale := v_scheduler.last_started_at IS NOT NULL
    AND (
      v_scheduler.last_succeeded_at IS NULL
      OR v_scheduler.last_succeeded_at <= now() - interval '15 minutes'
    );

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
    COUNT(*) FILTER (WHERE cs.status = 'active')::integer
    INTO v_payapp_cancel_active_count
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

-- [32번] 시작
  -- 회원권 재개 점검(계획 6-7): 스냅숏 하위 블록만(STABLE — 표 쓰기 없음). 실패하면 막힘으로 센다(money_review_count +1).
  --   점검과 같이 이 하위 블록만 lock_timeout 2초 — 잠금 대기를 55P03 으로 끝내 아래 처리부가 잡게 한다(statement_timeout 의 57014 는 못 잡으므로).
  v_saved_lock_timeout := current_setting('lock_timeout');
  BEGIN
    PERFORM set_config('lock_timeout', '2s', true);
    v_pass := public.market_pass_health_snapshot();
    v_pass_unfulfilled := COALESCE((v_pass ->> 'paid_unfulfilled_count')::integer, 0);
    v_pass_money_review := COALESCE((v_pass ->> 'money_review_count')::integer, 0);
    v_pass_cancel_active := COALESCE((v_pass ->> 'cancel_unprocessed_active_count')::integer, 0);
  EXCEPTION WHEN OTHERS THEN
    v_pass_check_failed := true;
    v_pass_unfulfilled := 0;
    v_pass_money_review := 0;
    v_pass_cancel_active := 0;
  END;
  PERFORM set_config('lock_timeout', v_saved_lock_timeout, true);
  -- resume_payment_sales 는 기존 키 4개만 읽으므로 기존 값에 회원권 수를 더한다
  v_payapp_unfulfilled_count := v_payapp_unfulfilled_count + v_pass_unfulfilled;
  v_payapp_money_review_count := v_payapp_money_review_count + v_pass_money_review + CASE WHEN v_pass_check_failed THEN 1 ELSE 0 END;
  v_payapp_cancel_active_count := v_payapp_cancel_active_count + v_pass_cancel_active;
-- [32번] 끝
  RETURN jsonb_build_object(
    'paid_unfulfilled_count', v_payapp_unfulfilled_count,
    'money_review_count', v_payapp_money_review_count,
    'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
    -- 점검 작업 기록 행이 없으면 건강하다고 볼 근거가 없으므로 막는다.
    'scheduler_unhealthy', COALESCE(v_scheduler_stale OR v_scheduler.consecutive_failures >= 3, true),
-- [32번] 시작
-- [32번 원래]     'consecutive_failures', v_scheduler.consecutive_failures,
-- [32번 원래]     'last_succeeded_at', v_scheduler.last_succeeded_at
-- [32번 원래]   );
    'consecutive_failures', v_scheduler.consecutive_failures,
    'last_succeeded_at', v_scheduler.last_succeeded_at,
    'pass_paid_unfulfilled_count', v_pass_unfulfilled,
    'pass_money_review_count', v_pass_money_review,
    'pass_cancel_unprocessed_active_count', v_pass_cancel_active,
    'pass_check_failed', v_pass_check_failed
  );
-- [32번] 끝
END;
$fn_payapp_sales_resume_blockers$;
