
-- 12. 관리자 기간 조정(계획 5-6 — 모두 대표만) --------------------------------------------------------------------
-- 12-1. 회수(Q31 — 돈을 돌려주지 않고 active 기간을 revoked). ② 주문(표식 판정 근거) → ③ → ④ → 다음 문장에서 열린 작업 검사. 뒤 기간 앞당김.
CREATE OR REPLACE FUNCTION public.admin_revoke_market_pass(p_actor uuid, p_grant_id uuid, p_reason text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_admin_revoke_market_pass$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_grant public.market_pass_grants%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_elig jsonb;
BEGIN
  IF p_grant_id IS NULL OR v_reason IS NULL OR char_length(v_reason) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVOKE_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVOKE_OWNER_ONLY');
  END IF;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = p_grant_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVOKE_GRANT_NOT_FOUND');
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_grant.order_id FOR UPDATE;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = p_grant_id;
  IF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL) OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVOKE_PROVIDER_CANCELLED');
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
              WHERE r.grant_id = v_grant.id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required')) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVOKE_REQUEST_OPEN');
  END IF;
  IF v_grant.status <> 'active' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVOKE_NOT_ACTIVE', 'status', v_grant.status);
  END IF;
  -- 회수 전 환불 판정(기록용 — 화면은 먼저 같은 판정으로 경고를 띄운다)
  v_elig := public.get_market_pass_refund_eligibility(v_grant.id, now(), NULL);
  UPDATE public.market_pass_grants
     SET status = 'revoked', status_reason = 'admin_revoked', status_changed_at = now(), status_changed_by = p_actor
   WHERE id = v_grant.id;
  PERFORM public.market_pass_rechain(v_grant.user_id, v_grant.workspace_subject);
  PERFORM public.record_admin_audit(p_actor, 'market_pass_admin_revoke', 'market_pass_grant', v_grant.id::text, v_grant.user_id,
    v_order.expected_amount, v_reason,
    jsonb_build_object('order_id', v_order.order_id, 'workspace_subject', v_grant.workspace_subject, 'starts_at', v_grant.starts_at,
                       'ends_at', v_grant.ends_at, 'refund_eligible_at_revoke', (v_elig ->> 'eligible')::boolean,
                       'refund_code_at_revoke', v_elig ->> 'code', 'request', p_request_meta),
    NULL);
  RETURN jsonb_build_object('ok', true, 'grant_id', v_grant.id, 'refund_eligible_at_revoke', (v_elig ->> 'eligible')::boolean);
END;
$fn_admin_revoke_market_pass$;

-- 12-2. 격리 해제(대표만 — 관리자 결제 확인 주문에 온 승인취소가 '이 결제 것이 아님'을 콘솔로 확인했을 때만). ① 열린 작업 → ② 주문 → ③ → ④.
--   첫째: 열린 작업이 external_cancel 하나 → 작업 dismissed·기간 held→active·주문 manual_review→completed·표식 해제.
--   둘째(8판): 열린 작업이 5-3 ⑤ 로 묶인 회원 요청 하나(manual_required) → 표식 해제·기간 held→refund_pending(작업 상태는 그대로).
CREATE OR REPLACE FUNCTION public.release_market_pass_hold(p_actor uuid, p_grant_id uuid, p_reason text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_release_market_pass_hold$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_grant public.market_pass_grants%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_pre_request_id uuid;
  v_open_count integer;
  v_case text;
BEGIN
  IF p_grant_id IS NULL OR v_reason IS NULL OR char_length(v_reason) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_OWNER_ONLY');
  END IF;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = p_grant_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_NOT_ALLOWED');
  END IF;
  SELECT r.id INTO v_pre_request_id FROM public.market_pass_refund_requests r
   WHERE r.grant_id = p_grant_id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required');
  IF v_pre_request_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_NOT_ALLOWED');
  END IF;
  -- ① → ② → ③ → ④
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = v_pre_request_id FOR UPDATE;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_grant.order_id FOR UPDATE;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = p_grant_id;
  SELECT count(*)::integer INTO v_open_count FROM public.market_pass_refund_requests r
   WHERE r.grant_id = p_grant_id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required');
  -- 다른 주문의 결제가 잘못 붙은 채 취소된 주문(B1·n2): 그 취소는 이 주문 결제번호의 것이 맞다 — 해제하면 돈 없이 기간이 살아난다
  IF v_order.reference_mismatch_order_id IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_REFERENCE_MISMATCH');
  END IF;
  IF v_grant.status <> 'held' OR v_open_count <> 1 OR v_request.status <> 'manual_required'
     OR NOT (v_order.paid_feedback_at IS NULL AND v_order.admin_paid_confirmed_at IS NOT NULL)
     OR v_order.cancel_feedback_at IS NULL OR v_order.cancel_marker_dismissed_at IS NOT NULL OR v_order.cancel_processed_at IS NULL
     OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_NOT_ALLOWED');
  END IF;
  IF v_request.origin = 'external_cancel' THEN
    v_case := 'external_cancel';
    UPDATE public.market_pass_refund_requests
       SET status = 'dismissed', resolved_by = p_actor, resolved_note = v_reason
     WHERE id = v_request.id;
    UPDATE public.market_pass_grants
       SET status = 'active', status_reason = 'hold_released', status_changed_at = now(), status_changed_by = p_actor
     WHERE id = v_grant.id;
    UPDATE public.market_pass_orders
       SET cancel_marker_dismissed_at = now(), cancel_marker_dismissed_by = p_actor,
           status = CASE WHEN status = 'manual_review' THEN 'completed' ELSE status END,
           failure_code = CASE WHEN status = 'manual_review' THEN NULL ELSE failure_code END,
           manual_review_reason = CASE WHEN status = 'manual_review' THEN NULL ELSE manual_review_reason END
     WHERE id = v_order.id;
  ELSIF v_request.origin = 'member_request' THEN
    v_case := 'member_request';
    UPDATE public.market_pass_refund_requests SET resolved_note = v_reason WHERE id = v_request.id;
    PERFORM set_config('market_pass.hold_release', 'on', true);
    UPDATE public.market_pass_grants
       SET status = 'refund_pending', status_reason = 'hold_released_request_open', status_changed_at = now(), status_changed_by = p_actor
     WHERE id = v_grant.id;
    PERFORM set_config('market_pass.hold_release', 'off', true);
    UPDATE public.market_pass_orders
       SET cancel_marker_dismissed_at = now(), cancel_marker_dismissed_by = p_actor
     WHERE id = v_order.id;
  ELSE
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_NOT_ALLOWED');
  END IF;
  PERFORM public.market_pass_resolve_order_alerts(v_order.id, NULL, NULL);
  PERFORM public.record_admin_audit(p_actor, 'market_pass_hold_release', 'market_pass_grant', v_grant.id::text, v_grant.user_id,
    v_order.expected_amount, v_reason,
    jsonb_build_object('case', v_case, 'request_id', v_request.id, 'order_id', v_order.order_id, 'mul_no', v_order.mul_no,
                       'cancel_feedback_at', v_order.cancel_feedback_at, 'request', p_request_meta),
    NULL);
  RETURN jsonb_build_object('ok', true, 'case', v_case, 'grant_id', v_grant.id,
                            'grant_status', CASE WHEN v_case = 'external_cancel' THEN 'active' ELSE 'refund_pending' END);
END;
$fn_release_market_pass_hold$;

-- 12-3. [취소 요청 확인](7판 — 점검 ⓔ 출구, 대표만). '페이앱 취소 요청'·'콘솔 취소'로 닫았는데 승인취소 통보가 없는 주문에 콘솔 확인 기록만 남긴다.
--   돈·기간·주문 상태는 바꾸지 않는다. 시간 기준(7일·24시간)은 경보에만 쓴다(8판).
CREATE OR REPLACE FUNCTION public.confirm_market_pass_cancel_request(p_actor uuid, p_order_uuid uuid, p_note text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_confirm_market_pass_cancel_request$
DECLARE
  v_note text := NULLIF(btrim(p_note), '');
  v_order public.market_pass_orders%ROWTYPE;
  v_method text;
  v_closed_at timestamptz;
  v_alerts integer;
BEGIN
  IF p_order_uuid IS NULL OR v_note IS NULL OR char_length(v_note) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CANCEL_CONFIRM_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CANCEL_CONFIRM_OWNER_ONLY');
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND OR v_order.cancel_request_confirmed_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CANCEL_CONFIRM_NOT_APPLICABLE');
  END IF;
  IF v_order.closed_without_grant_method IN ('payapp_cancel_request', 'provider_admin_cancel') AND v_order.cancel_feedback_at IS NULL THEN
    v_method := v_order.closed_without_grant_method;
    v_closed_at := v_order.closed_without_grant_at;
  ELSE
    SELECT r.external_method, r.completed_at INTO v_method, v_closed_at
      FROM public.market_pass_refund_requests r
     WHERE r.order_id = v_order.id AND r.status = 'completed'
       AND r.external_method IN ('payapp_cancel_request', 'provider_admin_cancel') AND r.provider_cancel_succeeded_at IS NULL
     ORDER BY r.completed_at DESC
     LIMIT 1;
    IF v_method IS NULL OR NOT (v_order.cancel_feedback_at IS NULL OR v_order.cancel_marker_dismissed_at IS NOT NULL) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_CANCEL_CONFIRM_NOT_APPLICABLE');
    END IF;
  END IF;
  UPDATE public.market_pass_orders
     SET cancel_request_confirmed_at = now(), cancel_request_confirmed_by = p_actor
   WHERE id = v_order.id;
  v_alerts := public.market_pass_resolve_order_alerts(v_order.id, ARRAY['PASS_CANCEL_REQUEST_UNCONFIRMED'], NULL);
  PERFORM public.record_admin_audit(p_actor, 'market_pass_cancel_request_confirm', 'market_pass_order', v_order.id::text, v_order.user_id,
    v_order.expected_amount, v_note,
    jsonb_build_object('closed_method', v_method, 'closed_at', v_closed_at, 'order_id', v_order.order_id, 'mul_no', v_order.mul_no,
                       'alerts_resolved', v_alerts, 'request', p_request_meta),
    NULL);
  RETURN jsonb_build_object('ok', true, 'closed_method', v_method, 'alertsResolved', v_alerts);
END;
$fn_confirm_market_pass_cancel_request$;

-- 13. 만료 알림(계획 5-7·9절) -----------------------------------------------------------------------------------
-- 13-1. 보낼 알림 고르기. 회원·과목별로 지금 active 기간부터 빈틈 없이 이어진 active 기간의 끝 E 에 대해, 설정 일수 d 마다 now() < E <= now()+d.
--   산 직후(이어진 기간 중 가장 늦게 만든 기간의 created_at 이 E-d 보다 뒤)는 보내지 않고 skipped. 여러 d 가 걸리면 가장 작은 d 만 보내고 큰 d 는 skipped.
--   탈퇴·탈퇴 대기·관리자 계정 제외. 30분 넘게 잡고 안 보낸 행도 다시 돌려준다. 메일은 emailEnabled 일 때만, 사이트 알림을 보낸 행의 실패 3회 미만.
CREATE OR REPLACE FUNCTION public.claim_market_pass_reminders(p_limit integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_claim_market_pass_reminders$
DECLARE
  v_policy jsonb := public.market_pass_policy_value();
  v_days integer[];
  v_email boolean;
  v_rows jsonb := '[]'::jsonb;
  v_count integer := 0;
  r record;
  v_id uuid;
BEGIN
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT array_agg((e #>> '{}')::integer ORDER BY (e #>> '{}')::integer) INTO v_days
    FROM jsonb_array_elements(v_policy -> 'reminderDaysBefore') e;
  v_email := (v_policy ->> 'emailEnabled')::boolean;

  -- 새로 고를 것(사이트): 이어진 만료 시각·일수 후보를 계산해 넣는다(ON CONFLICT 로 한 번만)
  IF v_days IS NOT NULL THEN
    FOR r IN
      WITH RECURSIVE chain AS (
        SELECT g.user_id, g.workspace_subject, g.ends_at, g.created_at AS last_created
          FROM public.market_pass_grants g
         WHERE g.status = 'active' AND g.starts_at <= now() AND g.ends_at > now()
        UNION ALL
        SELECT c.user_id, c.workspace_subject, g.ends_at, GREATEST(c.last_created, g.created_at)
          FROM chain c
          JOIN public.market_pass_grants g
            ON g.user_id = c.user_id AND g.workspace_subject = c.workspace_subject AND g.status = 'active' AND g.starts_at = c.ends_at
      ), ends AS (
        SELECT DISTINCT ON (c.user_id, c.workspace_subject) c.user_id, c.workspace_subject, c.ends_at AS expires_at, c.last_created
          FROM chain c
         ORDER BY c.user_id, c.workspace_subject, c.ends_at DESC
      ), cand AS (
        SELECT e.user_id, e.workspace_subject, e.expires_at, d AS days_before,
               e.last_created > e.expires_at - make_interval(days => d) AS bought_late,
               min(d) FILTER (WHERE e.last_created <= e.expires_at - make_interval(days => d))
                 OVER (PARTITION BY e.user_id, e.workspace_subject) AS send_d
          FROM ends e
          CROSS JOIN unnest(v_days) AS d
         WHERE e.expires_at <= now() + make_interval(days => d)
           AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = e.user_id AND p.withdrawn_at IS NULL AND p.is_admin IS NOT TRUE)
           AND NOT EXISTS (SELECT 1 FROM public.member_withdrawal_requests w WHERE w.user_id = e.user_id AND w.status = 'pending')
      )
      SELECT c.* FROM cand c
       WHERE NOT EXISTS (SELECT 1 FROM public.market_pass_reminders m
                          WHERE m.user_id = c.user_id AND m.workspace_subject = c.workspace_subject
                            AND m.expires_at = c.expires_at AND m.days_before = c.days_before)
       ORDER BY c.expires_at, c.days_before
    LOOP
      IF r.send_d IS NOT NULL AND r.days_before = r.send_d AND NOT r.bought_late THEN
        EXIT WHEN v_count >= p_limit;
        INSERT INTO public.market_pass_reminders (user_id, workspace_subject, expires_at, days_before, site_claimed_at)
        VALUES (r.user_id, r.workspace_subject, r.expires_at, r.days_before, now())
        ON CONFLICT (user_id, workspace_subject, expires_at, days_before) DO NOTHING
        RETURNING id INTO v_id;
        IF v_id IS NOT NULL THEN
          v_count := v_count + 1;
          v_rows := v_rows || jsonb_build_array(jsonb_build_object('id', v_id, 'userId', r.user_id, 'workspaceSubject', r.workspace_subject,
            'expiresAt', r.expires_at, 'daysBefore', r.days_before, 'sendSite', true, 'sendEmail', v_email));
        END IF;
      ELSE
        INSERT INTO public.market_pass_reminders (user_id, workspace_subject, expires_at, days_before, site_skipped)
        VALUES (r.user_id, r.workspace_subject, r.expires_at, r.days_before, true)
        ON CONFLICT (user_id, workspace_subject, expires_at, days_before) DO NOTHING;
      END IF;
    END LOOP;
  END IF;

  -- 잡고 30분 넘게 안 보낸 사이트 알림(아직 만료 전)
  FOR r IN
    SELECT m.* FROM public.market_pass_reminders m
     WHERE m.site_sent_at IS NULL AND NOT m.site_skipped AND m.site_claimed_at < now() - interval '30 minutes' AND m.expires_at > now()
     ORDER BY m.site_claimed_at
     LIMIT GREATEST(p_limit - v_count, 0)
       FOR UPDATE SKIP LOCKED
  LOOP
    UPDATE public.market_pass_reminders SET site_claimed_at = now() WHERE id = r.id;
    v_count := v_count + 1;
    v_rows := v_rows || jsonb_build_array(jsonb_build_object('id', r.id, 'userId', r.user_id, 'workspaceSubject', r.workspace_subject,
      'expiresAt', r.expires_at, 'daysBefore', r.days_before, 'sendSite', true, 'sendEmail', v_email AND r.email_sent_at IS NULL));
  END LOOP;

  -- 메일만 다시(사이트는 보냄, 메일 미발송, 실패 3회 미만, 잡은 지 30분 넘음)
  IF v_email THEN
    FOR r IN
      SELECT m.* FROM public.market_pass_reminders m
       WHERE m.site_sent_at IS NOT NULL AND m.email_sent_at IS NULL AND m.email_attempts < 3 AND m.expires_at > now()
         AND (m.email_claimed_at IS NULL OR m.email_claimed_at < now() - interval '30 minutes')
       ORDER BY m.site_sent_at
       LIMIT GREATEST(p_limit - v_count, 0)
         FOR UPDATE SKIP LOCKED
    LOOP
      UPDATE public.market_pass_reminders SET email_claimed_at = now() WHERE id = r.id;
      v_count := v_count + 1;
      v_rows := v_rows || jsonb_build_array(jsonb_build_object('id', r.id, 'userId', r.user_id, 'workspaceSubject', r.workspace_subject,
        'expiresAt', r.expires_at, 'daysBefore', r.days_before, 'sendSite', false, 'sendEmail', true));
    END LOOP;
  END IF;
  RETURN jsonb_build_object('ok', true, 'emailEnabled', v_email, 'rows', v_rows);
END;
$fn_claim_market_pass_reminders$;

-- 13-2. 보낸 결과 기록. 메일 실패는 횟수 +1, 3회째에 관리자 알림(회원 이메일 넣지 않음).
CREATE OR REPLACE FUNCTION public.mark_market_pass_reminder(p_id uuid, p_channel text, p_ok boolean, p_error text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_mark_market_pass_reminder$
DECLARE
  v_row public.market_pass_reminders%ROWTYPE;
BEGIN
  IF p_id IS NULL OR p_channel NOT IN ('site', 'email') OR p_ok IS NULL THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_row FROM public.market_pass_reminders WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REMINDER_NOT_FOUND');
  END IF;
  IF p_channel = 'site' THEN
    IF p_ok THEN
      UPDATE public.market_pass_reminders SET site_sent_at = COALESCE(site_sent_at, now()) WHERE id = p_id;
    END IF;
    RETURN jsonb_build_object('ok', true);
  END IF;
  IF p_ok THEN
    UPDATE public.market_pass_reminders SET email_sent_at = COALESCE(email_sent_at, now()), email_last_error = NULL WHERE id = p_id;
    RETURN jsonb_build_object('ok', true);
  END IF;
  UPDATE public.market_pass_reminders
     SET email_attempts = email_attempts + 1, email_last_error = left(p_error, 500), email_claimed_at = NULL
   WHERE id = p_id
  RETURNING * INTO v_row;
  IF v_row.email_attempts >= 3 THEN
    INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
    VALUES ('market_pass_reminder_email_failed', 'warning', '회원권 만료 안내 메일 실패',
            format('%s · 만료 %s · %s일 전 안내 메일을 3번 보내지 못했습니다', v_row.workspace_subject,
                   to_char(v_row.expires_at AT TIME ZONE 'Asia/Seoul', 'YYYY-MM-DD'), v_row.days_before),
            '/admin/passes', 'market_pass_reminders', v_row.id, 'passes.view', 'pass_reminder_email:' || v_row.id)
    ON CONFLICT (dedupe_key) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('ok', true, 'emailAttempts', v_row.email_attempts);
END;
$fn_mark_market_pass_reminder$;
