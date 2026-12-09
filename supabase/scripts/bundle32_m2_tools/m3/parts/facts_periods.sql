  -- 회원권: 결제창 미확인 주문(충전과 같은 식), 환불 기간이 남은 기간(기한 말고 나머지 조건 충족 + blockedUntil > now — 충전과 같은 버퍼),
  --   남은 회원권(정보용)
  SELECT COALESCE(jsonb_agg(o.id ORDER BY o.created_at), '[]'::jsonb) INTO v_pass_unverified
    FROM public.market_pass_orders o
   WHERE o.user_id = p_user_id
     AND o.status = 'expired'
     AND o.failure_code IN ('PAYAPP_REQUEST_OUTCOME_EXPIRED', 'PAYAPP_READY_CANCEL_FAILED')
     AND o.mul_no IS NOT NULL
     AND COALESCE(o.provider_status, '') NOT IN ('8', '16', '32');
  v_unverified := v_unverified || v_pass_unverified;
  SELECT v_open_periods || COALESCE(jsonb_agg(jsonb_build_object(
           'sourceId', x.id::text, 'rootSourceId', x.id::text, 'paymentOrderId', x.order_id,
           'deadline', x.deadline, 'blockedUntil', x.until, 'refundDays', x.days,
           'inBuffer', x.deadline IS NOT NULL AND x.deadline <= v_now, 'kind', 'market_pass') ORDER BY x.deadline, x.id), '[]'::jsonb)
    INTO v_open_periods
    FROM (SELECT g.id, g.order_id, d.deadline,
                 CASE WHEN d.deadline IS NULL OR v_buffer IS NULL THEN NULL ELSE d.deadline + make_interval(days => v_buffer) END AS until,
                 GREATEST(o.refund_days_snapshot,
                          CASE WHEN (SELECT s.value ->> 'refundDays' FROM public.system_settings s WHERE s.key = 'market_pass_policy') ~ '^[0-9]{1,4}$'
                                    AND (SELECT (s.value ->> 'refundDays')::integer FROM public.system_settings s WHERE s.key = 'market_pass_policy') <= 3650
                               THEN (SELECT (s.value ->> 'refundDays')::integer FROM public.system_settings s WHERE s.key = 'market_pass_policy')
                               ELSE o.refund_days_snapshot END) AS days
            FROM public.market_pass_grants g
            JOIN public.market_pass_orders o ON o.id = g.order_id
            CROSS JOIN LATERAL (SELECT public.market_pass_refund_deadline(g.id) AS deadline) d
           WHERE g.user_id = p_user_id
             AND g.status = 'active'
             AND o.status = 'completed'
             AND (o.paid_feedback_at IS NOT NULL OR o.admin_paid_confirmed_at IS NOT NULL)
             AND (o.cancel_feedback_at IS NULL OR o.cancel_marker_dismissed_at IS NOT NULL)
             AND o.partial_cancel_feedback_at IS NULL
             AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                              WHERE r.grant_id = g.id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required'))
             AND NOT EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.pass_grant_id = g.id AND e.event_target_type = 'pass_file')) x
   WHERE x.until IS NULL OR x.until > v_now;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('workspaceSubject', g.workspace_subject, 'subjectLabel', p.subject_label,
                                               'status', g.status, 'startsAt', g.starts_at, 'endsAt', g.ends_at) ORDER BY g.starts_at), '[]'::jsonb)
    INTO v_active_passes
    FROM public.market_pass_grants g
    JOIN public.market_pass_products p ON p.id = g.product_id
   WHERE g.user_id = p_user_id AND g.status IN ('active', 'refund_pending', 'held') AND g.ends_at > v_now;
