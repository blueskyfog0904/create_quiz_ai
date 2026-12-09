  -- 회원권: 열린 환불 작업(정본 네 상태 — requested 포함)과 진행 중 주문(부여 대기·수동 확인·미처리 취소 표식)
  SELECT count(*)::integer INTO v_in_pass_refunds
    FROM public.market_pass_refund_requests r
   WHERE r.user_id = p_user_id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required');
  SELECT count(*)::integer INTO v_in_pass_orders
    FROM public.market_pass_orders o
   WHERE o.user_id = p_user_id
     AND (o.status IN ('fulfillment_pending', 'manual_review')
          OR (o.cancel_feedback_at IS NOT NULL AND o.cancel_processed_at IS NULL)
          OR (o.partial_cancel_feedback_at IS NOT NULL AND o.partial_cancel_processed_at IS NULL));
  v_in_total := v_in_total + v_in_pass_refunds + v_in_pass_orders;
