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
