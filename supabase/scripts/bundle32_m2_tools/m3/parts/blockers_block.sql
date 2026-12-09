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
