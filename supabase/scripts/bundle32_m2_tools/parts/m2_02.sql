
-- 5. 도우미(내부용 — 실행 권한은 소유자 postgres 만. 회원권 함수(SECURITY DEFINER)가 부른다) ------------------------------------
-- 5-1. 행위자 확인(잠그지 않는다 — 선례 coupon_actor_allowed 8574c9b5…). has_admin_permission 은 auth.uid() 기준이라 쓰지 않는다(계획 4-6).
--   passes.view → passes.view·orders.view·members.view, passes.manage → + passes.manage, owner → 대표 역할(탈퇴하지 않은 owner)만.
CREATE OR REPLACE FUNCTION public.market_pass_actor_allowed(p_actor uuid, p_permission text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_actor_allowed$
DECLARE
  v_role text;
  v_required text[];
BEGIN
  IF p_actor IS NULL OR p_permission IS NULL THEN
    RETURN false;
  END IF;
  SELECT p.admin_role INTO v_role
    FROM public.profiles p
   WHERE p.id = p_actor AND p.is_admin IS TRUE AND p.withdrawn_at IS NULL;
  IF NOT FOUND THEN
    RETURN false;
  END IF;
  IF p_permission = 'owner' THEN
    RETURN v_role = 'owner';
  END IF;
  v_required := CASE p_permission
    WHEN 'passes.view' THEN ARRAY['passes.view', 'orders.view', 'members.view']
    WHEN 'passes.manage' THEN ARRAY['passes.manage', 'passes.view', 'orders.view', 'members.view']
  END;
  IF v_required IS NULL THEN
    RETURN false;
  END IF;
  IF v_role = 'owner' THEN
    RETURN true;
  END IF;
  RETURN v_role = 'staff'
     AND (SELECT count(DISTINCT g.permission) FROM public.admin_permission_grants g
           WHERE g.user_id = p_actor AND g.permission = ANY (v_required)) = cardinality(v_required);
END;
$fn_market_pass_actor_allowed$;

-- 5-2. 정책 값 검사(계획 4-5). 키 집합이 정확히 이 8개이고 값이 범위 안일 때만 참.
CREATE OR REPLACE FUNCTION public.market_pass_policy_valid(p_value jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_policy_valid$
DECLARE
  v_int_keys text[] := ARRAY['version', 'dailyDownloadLimit', 'refundDays', 'maxPriceWon'];
  v_key text;
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) <> 'object'
     OR ARRAY(SELECT k FROM jsonb_object_keys(p_value) k ORDER BY k)
        <> ARRAY['allowedPaymentMethods', 'dailyDownloadLimit', 'emailEnabled', 'maxPriceWon', 'openToMembers', 'refundDays', 'reminderDaysBefore', 'version'] THEN
    RETURN false;
  END IF;
  FOREACH v_key IN ARRAY v_int_keys LOOP
    IF jsonb_typeof(p_value -> v_key) <> 'number' OR (p_value ->> v_key) !~ '^[0-9]{1,9}$' THEN
      RETURN false;
    END IF;
  END LOOP;
  IF (p_value ->> 'version')::integer < 1
     OR (p_value ->> 'dailyDownloadLimit')::integer NOT BETWEEN 1 AND 1000
     OR (p_value ->> 'refundDays')::integer NOT BETWEEN 0 AND 3650
     OR (p_value ->> 'maxPriceWon')::integer NOT BETWEEN 1000 AND 10000000 THEN
    RETURN false;
  END IF;
  IF jsonb_typeof(p_value -> 'openToMembers') <> 'boolean' OR jsonb_typeof(p_value -> 'emailEnabled') <> 'boolean' THEN
    RETURN false;
  END IF;
  -- 알림 일수: 0~5개, 각 1~365 정수, 중복 없음
  IF jsonb_typeof(p_value -> 'reminderDaysBefore') <> 'array' OR jsonb_array_length(p_value -> 'reminderDaysBefore') > 5
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_value -> 'reminderDaysBefore') e
                 WHERE jsonb_typeof(e) <> 'number' OR (e #>> '{}') !~ '^[0-9]{1,3}$' OR (e #>> '{}')::integer NOT BETWEEN 1 AND 365)
     OR (SELECT count(DISTINCT e #>> '{}') FROM jsonb_array_elements(p_value -> 'reminderDaysBefore') e) <> jsonb_array_length(p_value -> 'reminderDaysBefore') THEN
    RETURN false;
  END IF;
  -- 결제수단: 1~10개, 결제수단 코드 모양, 중복 없음(존재·켜짐은 주문 함수가 payment_methods 로 본다)
  IF jsonb_typeof(p_value -> 'allowedPaymentMethods') <> 'array'
     OR jsonb_array_length(p_value -> 'allowedPaymentMethods') NOT BETWEEN 1 AND 10
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_value -> 'allowedPaymentMethods') e
                 WHERE jsonb_typeof(e) <> 'string' OR (e #>> '{}') !~ '^[a-z][a-z0-9_]{0,39}$')
     OR (SELECT count(DISTINCT e #>> '{}') FROM jsonb_array_elements(p_value -> 'allowedPaymentMethods') e) <> jsonb_array_length(p_value -> 'allowedPaymentMethods') THEN
    RETURN false;
  END IF;
  RETURN true;
END;
$fn_market_pass_policy_valid$;

-- 5-3. 정책 읽기 + 검사. 검사에 걸리면 멈춘다(잘못된 설정으로 주문·다운로드를 받지 않게).
CREATE OR REPLACE FUNCTION public.market_pass_policy_value()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_policy_value$
DECLARE
  v_value jsonb;
BEGIN
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'market_pass_policy';
  IF NOT FOUND OR NOT public.market_pass_policy_valid(v_value) THEN
    RAISE EXCEPTION 'PASS_POLICY_INVALID';
  END IF;
  RETURN v_value;
END;
$fn_market_pass_policy_value$;

-- 5-4. 회원 문구 값 검사(키 목록은 코드가 정한다 — DB 는 모양만 본다): 객체, version 양의 정수, 글은 문자열(배열·객체 안 포함),
--   글 하나 5,000자·전체 200,000자 이하, 숫자·참거짓·null 은 version 밖에 없음. email.bodyText 는 HTML·주소 문자열 금지(계획 5-8·9-2).
CREATE OR REPLACE FUNCTION public.market_pass_content_valid(p_value jsonb)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_content_valid$
DECLARE
  v_body text;
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) <> 'object' THEN
    RETURN 'value';
  END IF;
  IF jsonb_typeof(p_value -> 'version') <> 'number' OR (p_value ->> 'version') !~ '^[1-9][0-9]{0,8}$' THEN
    RETURN 'version';
  END IF;
  IF char_length(p_value::text) > 200000 THEN
    RETURN 'size';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_path_query(p_value - 'version', 'strict $.**') v
              WHERE jsonb_typeof(v) NOT IN ('object', 'array', 'string')
                 OR (jsonb_typeof(v) = 'string' AND char_length(v #>> '{}') > 5000)) THEN
    RETURN 'leaf';
  END IF;
  IF p_value ? 'email' THEN
    IF jsonb_typeof(p_value -> 'email') <> 'object'
       OR EXISTS (SELECT 1 FROM jsonb_each(p_value -> 'email') e WHERE jsonb_typeof(e.value) <> 'string') THEN
      RETURN 'email';
    END IF;
    v_body := p_value #>> '{email,bodyText}';
    IF v_body IS NOT NULL AND (v_body ~ '[<>]' OR v_body ~* '(https?:|www\.|//)') THEN
      RETURN 'email.bodyText';
    END IF;
  END IF;
  RETURN NULL;
END;
$fn_market_pass_content_valid$;

-- 5-5. 환불 마감(계획 4-2 ②·7-6 — 규칙이 모이는 곳): 결제 승인 시각(paid_at_effective) 기준,
--   일수 GREATEST(지금 설정 refundDays, 결제 때 동의 일수), 날짜 셈은 자료 환불과 같은 market_refund_deadline(c84efdd6…).
--   설정을 읽지 못하면 동의 일수만 쓴다(회원에게 불리하게 줄지 않음). 결제 사실이 없으면 NULL.
CREATE OR REPLACE FUNCTION public.market_pass_refund_deadline(p_grant_id uuid)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_refund_deadline$
DECLARE
  v_paid_at timestamptz;
  v_snapshot integer;
  v_setting text;
BEGIN
  SELECT COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at), o.refund_days_snapshot
    INTO v_paid_at, v_snapshot
    FROM public.market_pass_grants g
    JOIN public.market_pass_orders o ON o.id = g.order_id
   WHERE g.id = p_grant_id;
  IF v_paid_at IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT s.value ->> 'refundDays' INTO v_setting FROM public.system_settings s WHERE s.key = 'market_pass_policy';
  RETURN public.market_refund_deadline(
    v_paid_at,
    GREATEST(v_snapshot, CASE WHEN v_setting ~ '^[0-9]{1,4}$' AND v_setting::integer <= 3650 THEN v_setting::integer ELSE v_snapshot END));
END;
$fn_market_pass_refund_deadline$;

-- 5-6. 회원권 경보 기록. 문구 끝을 '— 관리자 > 회원권(/admin/passes)에서 대표가 처리'로 고정한다(계획 11-7 — 경보 트리거가 refunds.payment 직원에게도 보낸다).
--   details 에는 경보 중복 키(payment_order_id 또는 dedupe_key)가 꼭 있어야 한다(계획 13-2 payment_reconciliation_alerts_active_key).
CREATE OR REPLACE FUNCTION public.market_pass_record_alert(p_code text, p_severity text, p_message text, p_details jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_record_alert$
BEGIN
  IF p_details IS NULL OR NOT (p_details ? 'payment_order_id' OR p_details ? 'dedupe_key') THEN
    RAISE EXCEPTION 'PASS_ALERT_KEY_MISSING';
  END IF;
  RETURN public.record_payment_alert(p_code, p_severity,
    left(btrim(p_message), 440) || ' — 관리자 > 회원권(/admin/passes)에서 대표가 처리', p_details);
END;
$fn_market_pass_record_alert$;

-- 5-7. 한 주문의 열린 경보 해소(details ->> 'payment_order_id' = 회원권 주문 uuid). p_codes 가 있으면 그 코드만, p_keep_codes 의 코드는 남긴다.
CREATE OR REPLACE FUNCTION public.market_pass_resolve_order_alerts(p_order_uuid uuid, p_codes text[], p_keep_codes text[])
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_resolve_order_alerts$
DECLARE
  v_count integer;
BEGIN
  UPDATE public.payment_reconciliation_alerts a
     SET resolved_at = now()
   WHERE a.resolved_at IS NULL
     AND (a.details ->> 'payment_order_id') = p_order_uuid::text
     AND (p_codes IS NULL OR a.code = ANY (p_codes))
     AND (p_keep_codes IS NULL OR NOT a.code = ANY (p_keep_codes));
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$fn_market_pass_resolve_order_alerts$;

-- 5-8. 뒤 기간 앞당김(계획 3-3·7-4 — Q5 확정). 부르는 쪽이 ③ 회원·과목 잠금과 ④ 기간 행 잠금을 쥔 뒤에만 부른다.
--   살아 있는 기간(active·refund_pending·held) 가운데 아직 시작하지 않은 것을 starts_at 순으로, 이미 시작한 살아 있는 기간의 끝
--   (없거나 지났으면 지금)부터 빈틈 없이 다시 잇는다. 이미 시작한 기간은 옮기지 않는다(다운로드 귀속이 바뀌지 않게). 길이는 그대로.
CREATE OR REPLACE FUNCTION public.market_pass_rechain(p_user_id uuid, p_workspace_subject text)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_rechain$
DECLARE
  v_anchor timestamptz;
  v_start timestamptz;
  v_end timestamptz;
  v_moved integer := 0;
  r record;
BEGIN
  SELECT GREATEST(now(), COALESCE(max(g.ends_at), now())) INTO v_anchor
    FROM public.market_pass_grants g
   WHERE g.user_id = p_user_id AND g.workspace_subject = p_workspace_subject
     AND g.status IN ('active', 'refund_pending', 'held') AND g.starts_at <= now();
  PERFORM set_config('market_pass.rechain', 'on', true);
  FOR r IN
    SELECT g.id, g.starts_at, g.duration_days
      FROM public.market_pass_grants g
     WHERE g.user_id = p_user_id AND g.workspace_subject = p_workspace_subject
       AND g.status IN ('active', 'refund_pending', 'held') AND g.starts_at > now()
     ORDER BY g.starts_at, g.id
  LOOP
    v_start := v_anchor;
    v_end := v_start + make_interval(days => r.duration_days);
    IF r.starts_at IS DISTINCT FROM v_start THEN
      UPDATE public.market_pass_grants SET starts_at = v_start, ends_at = v_end WHERE id = r.id;
      v_moved := v_moved + 1;
    END IF;
    v_anchor := v_end;
  END LOOP;
  PERFORM set_config('market_pass.rechain', 'off', true);
  RETURN v_moved;
END;
$fn_market_pass_rechain$;

-- 6. 트리거(허용된 변경만) --------------------------------------------------------------------------------------
-- 6-1. 상품: 지우기 금지, 과목 열 바꾸기 금지(주문·기간이 과목 글자로 맞춘다).
CREATE OR REPLACE FUNCTION public.guard_market_pass_product_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_market_pass_product_mutation$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'PASS_PRODUCT_DELETE_FORBIDDEN';
  END IF;
  IF NEW.workspace_subject IS DISTINCT FROM OLD.workspace_subject OR NEW.id IS DISTINCT FROM OLD.id OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'PASS_PRODUCT_IMMUTABLE_COLUMN';
  END IF;
  RETURN NEW;
END;
$fn_guard_market_pass_product_mutation$;

-- 6-2. 주문(계획 4-2 ②): 스냅샷 열 변경 금지, 거래 칸·관리자 확인·닫기·해제·확인 기록·grant_id 는 NULL → 값 한 번만(같은 값 다시 쓰기는 허용),
--   상태 전이는 계획 4-2 ② 표(+ 부여 전 취소·부분취소는 어느 미부여 상태에서든 — 5-3 ③·⑪)만, 지우기 금지.
CREATE OR REPLACE FUNCTION public.guard_market_pass_order_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_market_pass_order_mutation$
DECLARE
  v_old jsonb;
  v_new jsonb;
  v_col text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'PASS_ORDER_DELETE_FORBIDDEN';
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'preparing' OR NEW.grant_id IS NOT NULL OR NEW.mul_no IS NOT NULL OR NEW.paid_feedback_at IS NOT NULL
       OR NEW.admin_paid_confirmed_at IS NOT NULL OR NEW.cancel_feedback_at IS NOT NULL OR NEW.partial_cancel_feedback_at IS NOT NULL
       OR NEW.closed_without_grant_at IS NOT NULL THEN
      RAISE EXCEPTION 'PASS_ORDER_INSERT_INVALID';
    END IF;
    RETURN NEW;
  END IF;
  v_old := to_jsonb(OLD);
  v_new := to_jsonb(NEW);
  FOREACH v_col IN ARRAY ARRAY['id', 'order_id', 'user_id', 'checkout_attempt_id', 'request_fingerprint', 'product_id', 'workspace_subject',
      'product_name_snapshot', 'expected_amount', 'vat_amount', 'duration_days_snapshot', 'refund_days_snapshot', 'checkout_ack_id',
      'provider', 'provider_environment', 'payment_method_code', 'provider_merchant_id', 'expires_at', 'created_at'] LOOP
    IF (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
      RAISE EXCEPTION 'PASS_ORDER_SNAPSHOT_IMMUTABLE %', v_col;
    END IF;
  END LOOP;
  FOREACH v_col IN ARRAY ARRAY['mul_no', 'pay_url', 'request_claimed_at', 'paid_feedback_at', 'paid_amount', 'observed_paid_amount', 'pay_type',
      'approved_at', 'cancel_feedback_at', 'cancel_amount', 'partial_cancel_feedback_at', 'partial_cancel_amount', 'cancel_processed_at',
      'partial_cancel_processed_at', 'cancel_marker_dismissed_at', 'cancel_marker_dismissed_by', 'admin_paid_confirmed_at', 'admin_paid_confirmed_by',
      'closed_without_grant_at', 'closed_without_grant_method', 'closed_without_grant_by', 'cancel_request_confirmed_at', 'cancel_request_confirmed_by',
      'grant_id', 'reference_mismatch_order_id'] LOOP
    IF jsonb_typeof(v_old -> v_col) IS DISTINCT FROM 'null' AND (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
      RAISE EXCEPTION 'PASS_ORDER_WRITE_ONCE %', v_col;
    END IF;
  END LOOP;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF OLD.status = 'refunded'
       OR OLD.closed_without_grant_at IS NOT NULL
       OR NEW.status = 'preparing'
       OR (NEW.status = 'ready_unknown' AND OLD.status <> 'preparing')
       OR (NEW.status = 'ready' AND OLD.status <> 'ready_unknown')
       OR (NEW.status = 'fulfillment_pending' AND OLD.status NOT IN ('ready_unknown', 'ready', 'expired', 'failed', 'manual_review'))
       OR (NEW.status = 'completed' AND OLD.status NOT IN ('fulfillment_pending', 'manual_review'))
       OR (NEW.status = 'refunded' AND OLD.status NOT IN ('completed', 'manual_review'))
       OR (NEW.status = 'expired' AND OLD.status NOT IN ('preparing', 'ready_unknown', 'ready', 'manual_review'))
       OR (NEW.status = 'failed' AND OLD.status IN ('completed', 'refunded'))
       OR (NEW.status IN ('completed', 'refunded') AND NEW.grant_id IS NULL)
       OR (NEW.status IN ('failed', 'expired') AND NEW.grant_id IS NOT NULL) THEN
      RAISE EXCEPTION 'PASS_ORDER_STATUS_TRANSITION % -> %', OLD.status, NEW.status;
    END IF;
    -- 결제 증거(결제완료 표식·관리자 확인·관측 금액)가 있는 주문을 failed·expired 로 보내려면 취소·부분취소 표식이 있거나
    --   같은 UPDATE 에서 돈을 돌려준 닫기(closed_without_grant_at)를 기록해야 한다(받은 돈이 장부에서 조용히 사라지지 않게)
    IF NEW.status IN ('failed', 'expired')
       AND (NEW.paid_feedback_at IS NOT NULL OR NEW.admin_paid_confirmed_at IS NOT NULL OR NEW.observed_paid_amount IS NOT NULL)
       AND NEW.cancel_feedback_at IS NULL AND NEW.partial_cancel_feedback_at IS NULL
       AND NOT (NEW.closed_without_grant_at IS NOT NULL AND OLD.closed_without_grant_at IS NULL) THEN
      RAISE EXCEPTION 'PASS_ORDER_PAID_TERMINAL_FORBIDDEN % -> %', OLD.status, NEW.status;
    END IF;
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END;
$fn_guard_market_pass_order_mutation$;

-- 6-3. 기간(계획 4-2 ③): 회원·과목·상품·주문·길이 변경 금지. starts_at·ends_at 은 앞당김(market_pass.rechain)만, 길이와 맞아야 한다.
--   상태 전이는 계획 표만 — refund_pending → active 는 market_pass.request_reopen, held → refund_pending 은 market_pass.hold_release 를 켠 거래에서만.
--   지우기는 막지 않는다(회원 완전 삭제 CASCADE 가 지운다 — 함수는 지우지 않는다).
CREATE OR REPLACE FUNCTION public.guard_market_pass_grant_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_market_pass_grant_mutation$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'active' OR NEW.ends_at IS DISTINCT FROM NEW.starts_at + make_interval(days => NEW.duration_days) THEN
      RAISE EXCEPTION 'PASS_GRANT_INSERT_INVALID';
    END IF;
    RETURN NEW;
  END IF;
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.user_id IS DISTINCT FROM OLD.user_id OR NEW.workspace_subject IS DISTINCT FROM OLD.workspace_subject
     OR NEW.product_id IS DISTINCT FROM OLD.product_id OR NEW.order_id IS DISTINCT FROM OLD.order_id
     OR NEW.duration_days IS DISTINCT FROM OLD.duration_days OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'PASS_GRANT_IMMUTABLE_COLUMN';
  END IF;
  IF NEW.starts_at IS DISTINCT FROM OLD.starts_at OR NEW.ends_at IS DISTINCT FROM OLD.ends_at THEN
    IF current_setting('market_pass.rechain', true) IS DISTINCT FROM 'on'
       OR NEW.ends_at IS DISTINCT FROM NEW.starts_at + make_interval(days => NEW.duration_days)
       OR NEW.status NOT IN ('active', 'refund_pending', 'held') THEN
      RAISE EXCEPTION 'PASS_GRANT_PERIOD_CHANGE_FORBIDDEN';
    END IF;
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF NOT ((OLD.status, NEW.status) IN (
          ('active', 'refund_pending'), ('active', 'held'), ('active', 'revoked'),
          ('refund_pending', 'refunded'), ('refund_pending', 'held'), ('refund_pending', 'active'),
          ('held', 'refunded'), ('held', 'active'), ('held', 'refund_pending')))
       OR ((OLD.status, NEW.status) = ('refund_pending', 'active') AND current_setting('market_pass.request_reopen', true) IS DISTINCT FROM 'on')
       OR ((OLD.status, NEW.status) = ('held', 'refund_pending') AND current_setting('market_pass.hold_release', true) IS DISTINCT FROM 'on') THEN
      RAISE EXCEPTION 'PASS_GRANT_STATUS_TRANSITION % -> %', OLD.status, NEW.status;
    END IF;
  END IF;
  RETURN NEW;
END;
$fn_guard_market_pass_grant_mutation$;

-- 6-4. 환불 작업(계획 4-2 ④): 회원·기간·주문·멱등키·origin·요청 시각·마감·금액 변경 금지, 한 번만 쓰는 열, 상태 전이 표, 지우기 금지.
CREATE OR REPLACE FUNCTION public.guard_market_pass_refund_request_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_market_pass_refund_request_mutation$
DECLARE
  v_old jsonb;
  v_new jsonb;
  v_col text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'PASS_REFUND_REQUEST_DELETE_FORBIDDEN';
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF NOT ((NEW.origin = 'member_request' AND NEW.status = 'requested')
            OR (NEW.origin IN ('external_cancel', 'partial_cancel') AND NEW.status = 'manual_required')) THEN
      RAISE EXCEPTION 'PASS_REFUND_REQUEST_INSERT_INVALID';
    END IF;
    RETURN NEW;
  END IF;
  v_old := to_jsonb(OLD);
  v_new := to_jsonb(NEW);
  FOREACH v_col IN ARRAY ARRAY['id', 'user_id', 'grant_id', 'order_id', 'request_key', 'origin', 'requested_at', 'deadline_at',
      'refund_amount', 'created_at'] LOOP
    IF (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
      RAISE EXCEPTION 'PASS_REFUND_REQUEST_IMMUTABLE %', v_col;
    END IF;
  END LOOP;
  FOREACH v_col IN ARRAY ARRAY['processed_by', 'processed_at', 'withdrawn_at', 'rejected_at', 'reject_member_reason', 'reject_eligible',
      'provider_partial_cancel_amount', 'console_result', 'console_checked_at', 'console_checked_by', 'provider_cancel_key',
      'provider_cancelled_at', 'provider_cancel_succeeded_at', 'external_method', 'completed_at'] LOOP
    IF jsonb_typeof(v_old -> v_col) IS DISTINCT FROM 'null' AND (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
      RAISE EXCEPTION 'PASS_REFUND_REQUEST_WRITE_ONCE %', v_col;
    END IF;
  END LOOP;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF NOT ((OLD.status, NEW.status) IN (
          ('requested', 'processing'), ('requested', 'manual_required'), ('requested', 'completed'),
          ('requested', 'rejected'), ('requested', 'withdrawn'),
          ('processing', 'completed'), ('processing', 'retryable_failed'), ('processing', 'manual_required'),
          ('retryable_failed', 'processing'), ('retryable_failed', 'completed'), ('retryable_failed', 'manual_required'),
          ('manual_required', 'completed'), ('manual_required', 'dismissed'))) THEN
      RAISE EXCEPTION 'PASS_REFUND_REQUEST_STATUS_TRANSITION % -> %', OLD.status, NEW.status;
    END IF;
    IF NEW.status = 'dismissed' AND OLD.origin <> 'external_cancel' THEN
      RAISE EXCEPTION 'PASS_REFUND_REQUEST_STATUS_TRANSITION dismiss %', OLD.origin;
    END IF;
  ELSIF OLD.status IN ('completed', 'dismissed', 'rejected', 'withdrawn') AND v_old IS DISTINCT FROM v_new THEN
    -- 끝난 작업은 고치지 않는다(updated_at 도 그대로)
    RAISE EXCEPTION 'PASS_REFUND_REQUEST_CLOSED';
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END;
$fn_guard_market_pass_refund_request_mutation$;

-- 6-5. 추가 전용(결제 전 고지 동의): 바꾸기·지우기 금지.
CREATE OR REPLACE FUNCTION public.guard_market_pass_append_only()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_market_pass_append_only$
BEGIN
  RAISE EXCEPTION 'PASS_APPEND_ONLY %', TG_TABLE_NAME;
END;
$fn_guard_market_pass_append_only$;

-- 6-6. 회원 [환불 요청] 접수 → 대표 관리자 알림(계획 5-5 — origin member_request 만, 실패해도 요청은 막지 않음. 회원 이메일·이름 없음).
CREATE OR REPLACE FUNCTION public.admin_event_on_market_pass_refund_requested()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_admin_event_on_market_pass_refund_requested$
DECLARE
  v_label text;
BEGIN
  SELECT p.subject_label INTO v_label
    FROM public.market_pass_grants g JOIN public.market_pass_products p ON p.id = g.product_id
   WHERE g.id = NEW.grant_id;
  INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
  VALUES (
    'market_pass_refund_requested',
    'warning',
    '회원권 환불 요청',
    format('%s · %s원 · %s', COALESCE(v_label, '-'), to_char(NEW.refund_amount, 'FM999,999,999'),
           to_char(NEW.requested_at AT TIME ZONE 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')),
    '/admin/passes?tab=refunds',
    'market_pass_refund_requests',
    NEW.id,
    'owner',
    'pass_refund_request:' || NEW.id
  )
  ON CONFLICT (dedupe_key) DO NOTHING;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'admin_event_on_market_pass_refund_requested: % %', SQLSTATE, SQLERRM;
  RETURN NULL;
END;
$fn_admin_event_on_market_pass_refund_requested$;

-- 6-7. 회원 [요청 취소] → 대표 정보 알림(계획 5-5 8판 — requested → withdrawn 일 때만, 실패해도 철회는 막지 않음).
CREATE OR REPLACE FUNCTION public.admin_event_on_market_pass_refund_withdrawn()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_admin_event_on_market_pass_refund_withdrawn$
DECLARE
  v_label text;
BEGIN
  SELECT p.subject_label INTO v_label
    FROM public.market_pass_grants g JOIN public.market_pass_products p ON p.id = g.product_id
   WHERE g.id = NEW.grant_id;
  INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
  VALUES (
    'market_pass_refund_withdrawn',
    'info',
    '회원권 환불 요청 취소',
    format('%s · 회원이 환불 요청을 취소함 · 요청 %s', COALESCE(v_label, '-'),
           to_char(NEW.requested_at AT TIME ZONE 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')),
    '/admin/passes?tab=refunds',
    'market_pass_refund_requests',
    NEW.id,
    'owner',
    'pass_refund_withdraw:' || NEW.id
  )
  ON CONFLICT (dedupe_key) DO NOTHING;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'admin_event_on_market_pass_refund_withdrawn: % %', SQLSTATE, SQLERRM;
  RETURN NULL;
END;
$fn_admin_event_on_market_pass_refund_withdrawn$;

CREATE TRIGGER market_pass_products_guard BEFORE UPDATE OR DELETE ON public.market_pass_products
  FOR EACH ROW EXECUTE FUNCTION public.guard_market_pass_product_mutation();
CREATE TRIGGER market_pass_checkout_acks_append_only BEFORE UPDATE OR DELETE ON public.market_pass_checkout_acks
  FOR EACH ROW EXECUTE FUNCTION public.guard_market_pass_append_only();
CREATE TRIGGER market_pass_orders_guard BEFORE INSERT OR UPDATE OR DELETE ON public.market_pass_orders
  FOR EACH ROW EXECUTE FUNCTION public.guard_market_pass_order_mutation();
CREATE TRIGGER market_pass_grants_guard BEFORE INSERT OR UPDATE ON public.market_pass_grants
  FOR EACH ROW EXECUTE FUNCTION public.guard_market_pass_grant_mutation();
CREATE TRIGGER market_pass_refund_requests_guard BEFORE INSERT OR UPDATE OR DELETE ON public.market_pass_refund_requests
  FOR EACH ROW EXECUTE FUNCTION public.guard_market_pass_refund_request_mutation();
CREATE TRIGGER admin_event_on_market_pass_refund_requested AFTER INSERT ON public.market_pass_refund_requests
  FOR EACH ROW WHEN (NEW.origin = 'member_request') EXECUTE FUNCTION public.admin_event_on_market_pass_refund_requested();
CREATE TRIGGER admin_event_on_market_pass_refund_withdrawn AFTER UPDATE ON public.market_pass_refund_requests
  FOR EACH ROW WHEN (OLD.status = 'requested' AND NEW.status = 'withdrawn') EXECUTE FUNCTION public.admin_event_on_market_pass_refund_withdrawn();
