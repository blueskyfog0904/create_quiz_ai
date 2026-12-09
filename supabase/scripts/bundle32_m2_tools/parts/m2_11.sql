
-- 14. 설정·상품 저장(계획 5-8) — 직원이 바꾸면 같은 거래에서 대표 관리자 알림 -------------------------------------------------
-- 14-1. 상품 저장(passes.manage). p_product_id NULL 이면 새 과목 행. 판매 켜기는 그 과목 대상 자료가 1개 이상일 때만(workspace_subject 로 맞춤).
--   p_values 키: workspaceSubject(새 행만) subjectLabel displayName price durationDays salesEnabled sortOrder — 빠진 키는 지금 값 그대로.
CREATE OR REPLACE FUNCTION public.save_market_pass_product(p_actor uuid, p_product_id uuid, p_expected_revision integer, p_values jsonb, p_reason text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_save_market_pass_product$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_is_owner boolean;
  v_policy jsonb;
  v_before public.market_pass_products%ROWTYPE;
  v_after public.market_pass_products%ROWTYPE;
  v_subject text;
  v_label text;
  v_name text;
  v_price integer;
  v_days integer;
  v_sales boolean;
  v_sort integer;
  v_items integer;
  v_audit_id uuid;
  v_actor_login text;
BEGIN
  IF p_values IS NULL OR jsonb_typeof(p_values) <> 'object' OR v_reason IS NULL OR char_length(v_reason) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object')
     OR EXISTS (SELECT 1 FROM jsonb_object_keys(p_values) k
                 WHERE k NOT IN ('workspaceSubject', 'subjectLabel', 'displayName', 'price', 'durationDays', 'salesEnabled', 'sortOrder')) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'passes.manage') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_FORBIDDEN');
  END IF;
  v_is_owner := public.market_pass_actor_allowed(p_actor, 'owner');
  v_policy := public.market_pass_policy_value();
  IF (p_values ? 'subjectLabel' AND jsonb_typeof(p_values -> 'subjectLabel') <> 'string')
     OR (p_values ? 'displayName' AND jsonb_typeof(p_values -> 'displayName') <> 'string')
     OR (p_values ? 'price' AND (jsonb_typeof(p_values -> 'price') <> 'number' OR (p_values ->> 'price') !~ '^[0-9]{1,9}$'))
     OR (p_values ? 'durationDays' AND (jsonb_typeof(p_values -> 'durationDays') <> 'number' OR (p_values ->> 'durationDays') !~ '^[0-9]{1,4}$'))
     OR (p_values ? 'salesEnabled' AND jsonb_typeof(p_values -> 'salesEnabled') <> 'boolean')
     OR (p_values ? 'sortOrder' AND (jsonb_typeof(p_values -> 'sortOrder') <> 'number' OR (p_values ->> 'sortOrder') !~ '^-?[0-9]{1,6}$')) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_INPUT_INVALID');
  END IF;

  IF p_product_id IS NULL THEN
    v_subject := p_values ->> 'workspaceSubject';
    IF v_subject IS NULL OR v_subject !~ '^[a-z][a-z0-9_]{1,31}$'
       OR NOT (p_values ? 'subjectLabel' AND p_values ? 'displayName' AND p_values ? 'price' AND p_values ? 'durationDays') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_INPUT_INVALID');
    END IF;
    IF EXISTS (SELECT 1 FROM public.market_pass_products p WHERE p.workspace_subject = v_subject) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_SUBJECT_EXISTS');
    END IF;
  ELSE
    SELECT * INTO v_before FROM public.market_pass_products WHERE id = p_product_id FOR UPDATE;
    IF NOT FOUND THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_NOT_FOUND');
    END IF;
    IF p_expected_revision IS DISTINCT FROM v_before.revision THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_REVISION_CONFLICT', 'revision', v_before.revision);
    END IF;
    IF p_values ? 'workspaceSubject' AND p_values ->> 'workspaceSubject' IS DISTINCT FROM v_before.workspace_subject THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_SUBJECT_IMMUTABLE');
    END IF;
    v_subject := v_before.workspace_subject;
  END IF;
  v_label := btrim(COALESCE(p_values ->> 'subjectLabel', v_before.subject_label));
  v_name := btrim(COALESCE(p_values ->> 'displayName', v_before.display_name));
  v_price := COALESCE((p_values ->> 'price')::integer, v_before.price);
  v_days := COALESCE((p_values ->> 'durationDays')::integer, v_before.duration_days);
  v_sales := COALESCE((p_values ->> 'salesEnabled')::boolean, v_before.sales_enabled, false);
  v_sort := COALESCE((p_values ->> 'sortOrder')::integer, v_before.sort_order, 0);
  IF char_length(v_label) NOT BETWEEN 1 AND 20 OR char_length(v_name) NOT BETWEEN 1 AND 60
     OR v_price NOT BETWEEN 1000 AND 10000000 OR v_days NOT BETWEEN 1 AND 3650 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_INPUT_INVALID');
  END IF;
  IF v_price > (v_policy ->> 'maxPriceWon')::integer THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_PRICE_ABOVE_MAX', 'maxPriceWon', (v_policy ->> 'maxPriceWon')::integer);
  END IF;
  -- 판매를 켤 때만 대상 자료 검사(market_items.subject_code 로 맞추지 않음 — 3-1)
  IF v_sales AND NOT COALESCE(v_before.sales_enabled, false) THEN
    SELECT count(*)::integer INTO v_items FROM public.market_items i
     WHERE i.workspace_subject = v_subject AND i.status = 'published' AND i.is_active AND i.deleted_at IS NULL AND NOT i.pass_excluded;
    IF v_items < 1 THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_NO_ITEMS');
    END IF;
  END IF;

  IF p_product_id IS NULL THEN
    INSERT INTO public.market_pass_products (workspace_subject, subject_label, display_name, price, duration_days, sales_enabled, sort_order, updated_by)
    VALUES (v_subject, v_label, v_name, v_price, v_days, v_sales, v_sort, p_actor)
    RETURNING * INTO v_after;
  ELSE
    IF v_label = v_before.subject_label AND v_name = v_before.display_name AND v_price = v_before.price AND v_days = v_before.duration_days
       AND v_sales = v_before.sales_enabled AND v_sort = v_before.sort_order THEN
      RETURN jsonb_build_object('ok', true, 'already', true, 'productId', v_before.id, 'revision', v_before.revision);
    END IF;
    UPDATE public.market_pass_products
       SET subject_label = v_label, display_name = v_name, price = v_price, duration_days = v_days, sales_enabled = v_sales,
           sort_order = v_sort, revision = revision + 1, updated_at = now(), updated_by = p_actor
     WHERE id = v_before.id
    RETURNING * INTO v_after;
  END IF;
  v_audit_id := public.record_admin_audit(p_actor, 'market_pass_product_update', 'market_pass_product', v_after.id::text, NULL, v_after.price, v_reason,
    jsonb_build_object('before', CASE WHEN v_before.id IS NULL THEN NULL ELSE to_jsonb(v_before) - 'updated_by' END,
                       'after', to_jsonb(v_after) - 'updated_by', 'created', v_before.id IS NULL,
                       'actor_role', CASE WHEN v_is_owner THEN 'owner' ELSE 'staff' END, 'request', p_request_meta),
    NULL);
  IF NOT v_is_owner THEN
    SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
    INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
    VALUES ('market_pass_product_changed', 'warning', '회원권 상품 변경(직원)',
            left(format('%s: %s · %s원 · %s일 · 판매 %s / 사유: %s', left(v_actor_login, 120), v_after.display_name,
                        to_char(v_after.price, 'FM999,999,999'), v_after.duration_days, CASE WHEN v_after.sales_enabled THEN '켬' ELSE '끔' END,
                        left(v_reason, 200)), 1000),
            '/admin/passes', 'market_pass_products', v_after.id, 'owner', 'pass_product:' || v_audit_id::text);
  END IF;
  RETURN jsonb_build_object('ok', true, 'productId', v_after.id, 'revision', v_after.revision);
END;
$fn_save_market_pass_product$;

-- 14-2. 정책 저장(passes.manage). openToMembers·emailEnabled 켜기, maxPriceWon 변경은 대표만. maxPriceWon 을 올릴 때는 한도 확인 필수,
--   판매 중 상품 가격보다 낮게 내리지 못한다. refundDays 는 이 함수로 못 바꾼다(스크립트 + 약관 개정). 판 번호(version) 대조.
CREATE OR REPLACE FUNCTION public.save_market_pass_policy(p_actor uuid, p_expected_version integer, p_values jsonb, p_reason text, p_request_meta jsonb, p_confirm_provider_limit boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_save_market_pass_policy$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_is_owner boolean;
  v_before jsonb;
  v_after jsonb;
  v_changed text[];
  v_changes text;
  v_actor_login text;
  v_audit_id uuid;
  v_max_sales_price integer;
BEGIN
  IF p_expected_version IS NULL OR p_values IS NULL OR jsonb_typeof(p_values) <> 'object' OR v_reason IS NULL OR char_length(v_reason) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'passes.manage') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_FORBIDDEN');
  END IF;
  v_is_owner := public.market_pass_actor_allowed(p_actor, 'owner');
  SELECT s.value INTO v_before FROM public.system_settings s WHERE s.key = 'market_pass_policy' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_POLICY_INVALID';
  END IF;
  IF (v_before ->> 'version') IS DISTINCT FROM p_expected_version::text THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_VERSION_CONFLICT', 'version', (v_before ->> 'version')::integer);
  END IF;
  IF p_values ? 'refundDays' AND (p_values -> 'refundDays') IS DISTINCT FROM (v_before -> 'refundDays') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_REFUND_DAYS_LOCKED');
  END IF;
  v_after := v_before || (p_values - 'version') || jsonb_build_object('version', p_expected_version + 1);
  IF NOT public.market_pass_policy_valid(v_after) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_INVALID');
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(v_after -> 'allowedPaymentMethods') m
              WHERE NOT EXISTS (SELECT 1 FROM public.payment_methods pm WHERE pm.code = m AND pm.provider = 'payapp')) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_PAYMENT_METHOD_UNKNOWN');
  END IF;
  SELECT array_agg(k ORDER BY k) INTO v_changed
    FROM jsonb_object_keys(v_after) AS k
   WHERE k <> 'version' AND (v_before -> k) IS DISTINCT FROM (v_after -> k);
  IF v_changed IS NULL THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'version', (v_before ->> 'version')::integer);
  END IF;
  -- 대표만: 공개 켜기·메일 켜기·가격 상한 변경
  IF NOT v_is_owner
     AND (((v_after ->> 'openToMembers')::boolean AND NOT (v_before ->> 'openToMembers')::boolean)
          OR ((v_after ->> 'emailEnabled')::boolean AND NOT (v_before ->> 'emailEnabled')::boolean)
          OR (v_after -> 'maxPriceWon') IS DISTINCT FROM (v_before -> 'maxPriceWon')) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_OWNER_ONLY');
  END IF;
  IF (v_after ->> 'maxPriceWon')::integer > (v_before ->> 'maxPriceWon')::integer AND p_confirm_provider_limit IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_PROVIDER_LIMIT_UNCONFIRMED');
  END IF;
  SELECT max(p.price) INTO v_max_sales_price FROM public.market_pass_products p WHERE p.sales_enabled;
  IF v_max_sales_price IS NOT NULL AND (v_after ->> 'maxPriceWon')::integer < v_max_sales_price THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_MAX_BELOW_PRICE', 'maxSalesPrice', v_max_sales_price);
  END IF;

  UPDATE public.system_settings SET value = v_after, updated_at = now() WHERE key = 'market_pass_policy';
  v_audit_id := public.record_admin_audit(p_actor, 'market_pass_policy_update', 'system_setting', 'market_pass_policy', NULL, NULL, v_reason,
    jsonb_build_object('before', v_before, 'after', v_after, 'changed_keys', to_jsonb(v_changed),
                       'provider_limit_confirmed', p_confirm_provider_limit IS TRUE,
                       'actor_role', CASE WHEN v_is_owner THEN 'owner' ELSE 'staff' END, 'request', p_request_meta),
    NULL);
  IF NOT v_is_owner THEN
    SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
    SELECT string_agg(k || ' ' || COALESCE(v_before ->> k, '-') || '→' || COALESCE(v_after ->> k, '-'), ', ' ORDER BY k)
      INTO v_changes FROM unnest(v_changed) AS k;
    INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
    VALUES ('market_pass_policy_changed', 'warning', '회원권 설정 변경(직원)',
            left(format('%s: %s / 사유: %s', left(v_actor_login, 120), left(v_changes, 300), left(v_reason, 200)), 1000),
            '/admin/passes', 'system_settings', NULL, 'owner', 'pass_policy:' || v_audit_id::text);
  END IF;
  RETURN jsonb_build_object('ok', true, 'version', p_expected_version + 1, 'before', v_before, 'after', v_after);
END;
$fn_save_market_pass_policy$;

-- 14-3. 회원 문구 저장(passes.manage). email.* 이 바뀌면 대표만. 글마다 개인정보 모양 검사. 판 번호(version) 대조.
CREATE OR REPLACE FUNCTION public.save_market_pass_content(p_actor uuid, p_expected_version integer, p_value jsonb, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_save_market_pass_content$
DECLARE
  v_is_owner boolean;
  v_before jsonb;
  v_after jsonb;
  v_problem text;
  v_changed text[];
  v_pii text;
  v_actor_login text;
  v_audit_id uuid;
BEGIN
  IF p_expected_version IS NULL OR p_value IS NULL OR jsonb_typeof(p_value) <> 'object'
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CONTENT_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'passes.manage') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CONTENT_FORBIDDEN');
  END IF;
  v_is_owner := public.market_pass_actor_allowed(p_actor, 'owner');
  SELECT s.value INTO v_before FROM public.system_settings s WHERE s.key = 'market_pass_content' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_CONTENT_INVALID';
  END IF;
  IF (v_before ->> 'version') IS DISTINCT FROM p_expected_version::text THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CONTENT_VERSION_CONFLICT', 'version', (v_before ->> 'version')::integer);
  END IF;
  v_after := (p_value - 'version') || jsonb_build_object('version', p_expected_version + 1);
  v_problem := public.market_pass_content_valid(v_after);
  IF v_problem IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', CASE WHEN v_problem = 'email.bodyText' THEN 'PASS_CONTENT_EMAIL_INVALID' ELSE 'PASS_CONTENT_INVALID' END,
                              'field', v_problem);
  END IF;
  IF NOT v_is_owner AND (v_after -> 'email') IS DISTINCT FROM (v_before -> 'email') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CONTENT_EMAIL_OWNER_ONLY');
  END IF;
  SELECT v #>> '{}' INTO v_pii
    FROM jsonb_path_query(v_after, 'strict $.** ? (@.type() == "string")') v
   WHERE cardinality(public.member_facing_text_pii_hits(v #>> '{}')) > 0
   LIMIT 1;
  IF v_pii IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CONTENT_PII');
  END IF;
  SELECT array_agg(k ORDER BY k) INTO v_changed
    FROM (SELECT jsonb_object_keys(v_after) AS k UNION SELECT jsonb_object_keys(v_before)) keys
   WHERE k <> 'version' AND (v_before -> k) IS DISTINCT FROM (v_after -> k);
  IF v_changed IS NULL THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'version', (v_before ->> 'version')::integer);
  END IF;
  UPDATE public.system_settings SET value = v_after, updated_at = now() WHERE key = 'market_pass_content';
  v_audit_id := public.record_admin_audit(p_actor, 'market_pass_content_update', 'system_setting', 'market_pass_content', NULL, NULL, NULL,
    jsonb_build_object('changed_keys', to_jsonb(v_changed), 'version', p_expected_version + 1,
                       'actor_role', CASE WHEN v_is_owner THEN 'owner' ELSE 'staff' END, 'request', p_request_meta),
    NULL);
  IF NOT v_is_owner THEN
    SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
    INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
    VALUES ('market_pass_content_changed', 'warning', '회원권 회원 문구 변경(직원)',
            left(format('%s: %s', left(v_actor_login, 120), array_to_string(v_changed, ', ')), 1000),
            '/admin/passes', 'system_settings', NULL, 'owner', 'pass_content:' || v_audit_id::text);
  END IF;
  RETURN jsonb_build_object('ok', true, 'version', p_expected_version + 1);
END;
$fn_save_market_pass_content$;

-- 15. 회원권 대사 배치(계획 6-8 — 리스 4분). 미처리 취소 표식(가장 먼저) · fulfillment_pending · 만료된 preparing·ready_unknown·ready 주문과
--   10분 넘게 processing 인 환불 작업 id 를 돌려준다. 상태 변경은 대사 코드가 mark_market_pass_order_terminal(읽은 상태) 등으로 한다.
CREATE OR REPLACE FUNCTION public.claim_market_pass_reconciliation_batch(p_limit integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_claim_market_pass_reconciliation_batch$
DECLARE
  v_orders jsonb := '[]'::jsonb;
  v_refunds jsonb;
  r record;
BEGIN
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  FOR r IN
    SELECT o.id, o.order_id, o.status, o.mul_no, o.expires_at,
           CASE
             WHEN (o.cancel_feedback_at IS NOT NULL AND o.cancel_processed_at IS NULL)
                  OR (o.partial_cancel_feedback_at IS NOT NULL AND o.partial_cancel_processed_at IS NULL) THEN 'cancellation'
             WHEN o.status = 'fulfillment_pending' THEN 'fulfillment'
             WHEN o.status = 'preparing' THEN 'expire_preparing'
             WHEN o.status = 'ready_unknown' THEN 'expire_ready_unknown'
             ELSE 'expire_ready'
           END AS action
      FROM public.market_pass_orders o
     WHERE (o.reconcile_lease_until IS NULL OR o.reconcile_lease_until < now())
       AND ((o.cancel_feedback_at IS NOT NULL AND o.cancel_processed_at IS NULL)
            OR (o.partial_cancel_feedback_at IS NOT NULL AND o.partial_cancel_processed_at IS NULL)
            OR o.status = 'fulfillment_pending'
            OR (o.status IN ('preparing', 'ready_unknown', 'ready') AND o.expires_at <= now()))
     ORDER BY CASE WHEN (o.cancel_feedback_at IS NOT NULL AND o.cancel_processed_at IS NULL)
                         OR (o.partial_cancel_feedback_at IS NOT NULL AND o.partial_cancel_processed_at IS NULL) THEN 0 ELSE 1 END,
              o.updated_at
     LIMIT p_limit
       FOR UPDATE SKIP LOCKED
  LOOP
    UPDATE public.market_pass_orders
       SET reconcile_lease_until = now() + interval '4 minutes', last_reconciled_at = now()
     WHERE id = r.id;
    v_orders := v_orders || jsonb_build_array(jsonb_build_object('orderUuid', r.id, 'orderId', r.order_id, 'status', r.status,
      'action', r.action, 'mulNo', r.mul_no, 'expiresAt', r.expires_at));
  END LOOP;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('requestId', x.id, 'lastAttemptAt', x.last_attempt_at) ORDER BY x.last_attempt_at), '[]'::jsonb)
    INTO v_refunds
    FROM (SELECT q.id, q.last_attempt_at FROM public.market_pass_refund_requests q
           WHERE q.status = 'processing' AND q.last_attempt_at <= now() - interval '10 minutes'
           ORDER BY q.last_attempt_at
           LIMIT p_limit) x;
  RETURN jsonb_build_object('orders', v_orders, 'stuckRefunds', v_refunds);
END;
$fn_claim_market_pass_reconciliation_batch$;
