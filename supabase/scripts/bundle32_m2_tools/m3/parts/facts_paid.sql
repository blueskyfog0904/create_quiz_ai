  IF EXISTS (SELECT 1 FROM public.market_pass_orders o
              WHERE o.user_id = p_user_id
                AND (o.status IN ('completed', 'refunded', 'fulfillment_pending', 'manual_review')
                     OR o.paid_feedback_at IS NOT NULL OR o.admin_paid_confirmed_at IS NOT NULL OR o.observed_paid_amount IS NOT NULL
                     OR o.cancel_feedback_at IS NOT NULL OR o.partial_cancel_feedback_at IS NOT NULL)) THEN
    v_paid_reasons := v_paid_reasons || 'MARKET_PASS_ORDER'::text;
  END IF;
