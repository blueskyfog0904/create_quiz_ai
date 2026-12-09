-- 32번 묶음 M2 되돌리기: 회원권 새 표 6개·함수·트리거·설정 2키를 없애고, 권한 교체 함수·회원 알림 문구 검사를 바탕 정의로
--   (supabase/migrations/20270102101000_market_pass_core.sql 의 반대, 계획 docs/plan-bundle32-annual-pass.md 8판 13-3).
-- 되돌리기 순서(계획 13-3): ① 판매 끔·헤더 링크 삭제 → ①' 알림 종류 값 제거 스크립트(20270101_bundle32_notifications_off.sql)
--   → ② 코드를 32번 전으로 되돌려 배포·확인 → ③ M5 down → M4 down → M3 down(재정의 함수 3개를 바탕으로 + 열린 회원권 경보 정리)
--   → M2 down(이 파일) → M1 down.
-- 하나라도 어긋나면 멈춘다(계획 13-3):
--   회원권 주문 0건(PASS_DOWN_BLOCKED_HAS_ORDERS) · 기간 0건 · pass_file 기록 0건 · 고지 동의 0건(PASS_DOWN_BLOCKED_HAS_ACKS — 결제 증빙이라 조용히
--   지우지 않는다. 있으면 대표가 내보내기 뒤 삭제를 승인한 별도 스크립트로 처리) · 알림 문구 값에 회원권 종류 없음(PASS_DOWN_BLOCKED_NOTIFICATION_KINDS
--   — ①' 를 먼저) · M3 재정의 함수 3개가 바탕 지문으로 돌아옴(PASS_DOWN_BLOCKED_HOOKS_NOT_REVERTED) · market_pass_ 를 본문에 담은 함수가 이 묶음
--   함수 밖에 없음(PASS_DOWN_BLOCKED_FOREIGN_REFERENCE — plpgsql 은 표 참조를 의존성으로 추적하지 않아 DROP TABLE 이 그대로 성공하므로).
-- 지우지 않는 것(28·30번 down 관례): admin_permission_grants 의 passes.* 권한 행, admin_events 의 회원권 알림 행(추가 전용 표),
--   admin_audit_log 의 회원권 작업 기록, payment_reconciliation_alerts 의 회원권 경보(주문 0건이면 M3 down 이 정리한 점검 경보뿐), 이력 표의 행.
--   passes.* 행이 남으면 옛 replace_admin_permission_grants 로 그 직원 권한을 저장할 때 거절될 수 있다 — 끝난 뒤 '관리자 권한 화면에서 passes.* 를
--   가진 직원 한 명을 저장해 보기 — 막히면 그 행을 지울지 대표 확인'(계획 13-3 8판).
-- 바꾸기 전에 지금 정의가 M2 가 만든 지문인지 확인하고, 다르면 멈춘다(남의 변경을 덮지 않음). 기존 표를 강하게 잠그지 않는다(설정 키 DELETE — ROW EXCLUSIVE).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

-- 0. 사전 확인
DO $precheck_market_pass_core_down$
DECLARE
  -- M2 가 만든 함수(재정의 2개 포함)의 지문
  v_fn text[][] := ARRAY[
    ARRAY['public.admin_event_on_market_pass_refund_requested()', '926c00654493f591ec5482b62fd624af'],
    ARRAY['public.admin_event_on_market_pass_refund_withdrawn()', '67ea1f2127d85fd6170e88eeecde24ac'],
    ARRAY['public.admin_refund_market_pass(uuid,uuid,text,jsonb)', 'a2cc15fe68952af8c648e040e95bf089'],
    ARRAY['public.admin_revoke_market_pass(uuid,uuid,text,jsonb)', '48aab9b2d9f97b2f7bb18328f659d1bb'],
    ARRAY['public.apply_market_pass_feedback(text,text,text,text,integer,integer,integer,integer,timestamp with time zone,timestamp with time zone)', '6ae1d1c81b8e51410cc3db70057d0723'],
    ARRAY['public.begin_market_pass_payapp_request(uuid)', '51b0bcb793f3a901cdd59342e4596fd9'],
    ARRAY['public.build_market_pass_checkout_notice(uuid)', 'f5dfe9bc73ec7373a52ec1cb996d9722'],
    ARRAY['public.claim_market_pass_reconciliation_batch(integer)', '7b4a4fb71badd375ded5468fdd61ca11'],
    ARRAY['public.claim_market_pass_reminders(integer)', '4563042fe7f54fcc713381fd3bff2780'],
    ARRAY['public.close_withdrawn_member_market_pass_order(uuid,uuid,text,text,text)', 'cb48e7220738dffd459f7b2728161609'],
    ARRAY['public.complete_manual_market_pass_refund(uuid,uuid,text,integer,text,text)', '449ab9ffd95d1ddb17fc138e4a11fabe'],
    ARRAY['public.confirm_market_pass_cancel_request(uuid,uuid,text,jsonb)', '908dec6ea44d144f63e9049097167cb4'],
    ARRAY['public.fail_market_pass_payapp_request(uuid,text)', 'f6900863e7ed6937df6d9fa06512b5f7'],
    ARRAY['public.fail_market_pass_refund(uuid,text,boolean)', 'da49cca61ce818fdcc058e97617fd92d'],
    ARRAY['public.finalize_market_pass_refund(uuid,text,timestamp with time zone,text)', 'fbf2c5192776102e64b0712162563330'],
    ARRAY['public.get_market_pass_catalog()', '893c4448cd161c7618ae144a682f428c'],
    ARRAY['public.get_market_pass_refund_eligibility(uuid,timestamp with time zone,uuid)', 'eae77a182b5fc9f74a1bc23754206882'],
    ARRAY['public.get_market_pass_status(uuid)', '14dc32c3b4ceefc53c5a8d6e8e4cea98'],
    ARRAY['public.guard_market_pass_append_only()', '279b39b4d606f299d43989e49a551b28'],
    ARRAY['public.guard_market_pass_grant_mutation()', 'fec659868210ec74a78220a00e35d8f9'],
    ARRAY['public.guard_market_pass_order_mutation()', 'c4b1a02460f4bc1d177f4f14a6bc3a8b'],
    ARRAY['public.guard_market_pass_product_mutation()', '6e5049cb2bbc4e4bf1a17ff73e95c989'],
    ARRAY['public.guard_market_pass_refund_request_mutation()', '7a86ef25182837387aec8633ea043bcb'],
    ARRAY['public.mark_market_pass_order_terminal(uuid,text,text,text)', 'a42814a285bba9de42d3f2cd806d531b'],
    ARRAY['public.mark_market_pass_reminder(uuid,text,boolean,text)', 'b9c6011ddfeede917914477ac183c354'],
    ARRAY['public.market_pass_actor_allowed(uuid,text)', '42dadbe6931e0da4af9545efd82643a4'],
    ARRAY['public.market_pass_content_valid(jsonb)', 'f704fa5bd9b3650e51fb88fe788a0590'],
    ARRAY['public.market_pass_fulfill_order_internal(uuid)', 'f71a47c35e72e3eebc1a4e9d0802359e'],
    ARRAY['public.market_pass_policy_valid(jsonb)', '50f980e7673abe547a4979eb57c3202a'],
    ARRAY['public.market_pass_policy_value()', '2365a578ae56bcc878ad39e0e360f473'],
    ARRAY['public.market_pass_rechain(uuid,text)', '6eecb21ccdbc3de5bb209f5ebc607191'],
    ARRAY['public.market_pass_record_alert(text,text,text,jsonb)', 'f8e8f8a32b67ebc6131eed2ad58e34b9'],
    ARRAY['public.market_pass_refund_deadline(uuid)', '42c2838b8d23edea4e9cec5ecb32a63d'],
    ARRAY['public.market_pass_resolve_order_alerts(uuid,text[],text[])', 'f5f8e72fe0521f54385b1be55e9d3aae'],
    ARRAY['public.prepare_market_pass_order(uuid,uuid,uuid,uuid,text,integer,text,text,text,integer)', 'ce805124a7c2de5e0956e94a50d52661'],
    ARRAY['public.process_market_pass_cancellation(uuid)', '0b1c99eea5768874601fa1f6245cbc2c'],
    ARRAY['public.record_market_pass_checkout_ack(uuid,uuid,uuid,text,text)', 'e33b8b1021d7c0bc6826e7e0854a572d'],
    ARRAY['public.record_market_pass_refund_provider_cancel(uuid,text,timestamp with time zone)', '142ea92cfddf2474814cb165981618fb'],
    ARRAY['public.reject_market_pass_refund_request(uuid,uuid,text,text,boolean,boolean,jsonb)', '7fe0a35b746f6775cbb7bfaae97bd2c0'],
    ARRAY['public.release_market_pass_hold(uuid,uuid,text,jsonb)', '509caa181ff143829c93ae391c962f5d'],
    ARRAY['public.request_market_pass_refund(uuid,uuid,uuid)', 'd6a81ce41640f916742e2dd6ffd17b7e'],
    ARRAY['public.requeue_stuck_market_pass_refund(uuid)', '14e8065dbadd7f56b839586e9543a97c'],
    ARRAY['public.reserve_market_pass_download(uuid,uuid,uuid,text,text)', 'bfb4af3fdd192578d92d47298601a13a'],
    ARRAY['public.resolve_market_pass_order_review(uuid,uuid,text,text,text,timestamp with time zone,text,text,jsonb)', '47fddc59a3c08472a78d554ade629108'],
    ARRAY['public.retry_market_pass_fulfillment(uuid)', '715ff304d8d0cd818c58ff591e441afd'],
    ARRAY['public.retry_market_pass_refund(uuid,uuid)', 'd15170b77dcbd107178a775a7c621d14'],
    ARRAY['public.save_market_pass_content(uuid,integer,jsonb,jsonb)', '66c126f69fa98e15bd81bd3c585c1c8f'],
    ARRAY['public.save_market_pass_policy(uuid,integer,jsonb,text,jsonb,boolean)', '1114fd792768582efe37506da3b5a177'],
    ARRAY['public.save_market_pass_product(uuid,uuid,integer,jsonb,text,jsonb)', 'e5844bf7da97618793e28388a3b611f2'],
    ARRAY['public.store_market_pass_payapp_request(uuid,text,text)', '2ed30b4788c8138cf462882a993cc610'],
    ARRAY['public.withdraw_market_pass_refund_request(uuid,uuid)', '79efa01227e27bb94d2e541530f5bdbd'],
    ARRAY['public.member_notification_texts_problem(jsonb)', '10b1a8055ca3a4124242386e50a851c4'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', '80690faa489e0986ba6e53754b74d3f6']
  ];
  v_names text[];
  v_foreign text;
  i integer;
BEGIN
  IF to_regclass('public.market_pass_orders') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: M2 (20270102101000) not applied';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_orders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ORDERS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_grants) OR EXISTS (SELECT 1 FROM public.market_pass_refund_requests)
     OR EXISTS (SELECT 1 FROM public.market_pass_reminders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_GRANTS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_checkout_acks) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ACKS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.system_settings s, jsonb_object_keys(COALESCE(s.value -> 'kinds', '{}'::jsonb)) k
              WHERE s.key = 'member_notification_texts' AND k IN ('marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected')) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_NOTIFICATION_KINDS';
  END IF;
  -- M3 down 이 끝났다: 재정의 함수 3개가 바탕 지문, M3 새 함수 없음
  IF to_regprocedure('public.enforce_payment_reconciliation_health()') IS NULL
     OR md5(pg_get_functiondef('public.enforce_payment_reconciliation_health()'::regprocedure)) IS DISTINCT FROM 'e563ade9c072b09e26844b655e918755'
     OR to_regprocedure('public.payapp_sales_resume_blockers()') IS NULL
     OR md5(pg_get_functiondef('public.payapp_sales_resume_blockers()'::regprocedure)) IS DISTINCT FROM 'edbb1eb553719198ffa9f9bc0d3aca4c'
     OR to_regprocedure('public.member_withdrawal_facts(uuid,boolean)') IS NULL
     OR md5(pg_get_functiondef('public.member_withdrawal_facts(uuid,boolean)'::regprocedure)) IS DISTINCT FROM '5515bae5fb739403517db0a5c44bf0a7'
     OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
                 AND p.proname IN ('market_pass_health_snapshot', 'report_market_pass_lines', 'get_my_market_pass_payments', 'list_market_pass_admin')) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HOOKS_NOT_REVERTED';
  END IF;
  -- M4 down 이 끝났다: 새 표 → profiles FK·기록 표 → 기간 FK 없음
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.contype = 'f' AND c.confrelid = 'public.profiles'::regclass
                AND c.conrelid IN ('public.market_pass_orders'::regclass, 'public.market_pass_grants'::regclass, 'public.market_pass_refund_requests'::regclass,
                                   'public.market_pass_checkout_acks'::regclass, 'public.market_pass_reminders'::regclass))
     OR EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_pass_grant_id_fkey') THEN
    RAISE EXCEPTION 'PRECHECK: run M4 down (20270102103000) first';
  END IF;
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_fn[i][1]))) IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % is not the bundle 32 M2 definition', v_fn[i][1];
    END IF;
  END LOOP;
  -- 이 묶음 함수 밖에서 회원권 표·함수를 부르는 함수가 없어야 한다
  SELECT array_agg(split_part(substr(v_fn[s.n][1], 8), '(', 1)) INTO v_names FROM generate_subscripts(v_fn, 1) AS s(n);
  SELECT string_agg(p.proname, ', ') INTO v_foreign
    FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%market\_pass\_%' AND NOT p.proname = ANY (v_names);
  IF v_foreign IS NOT NULL THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_FOREIGN_REFERENCE (%)', v_foreign;
  END IF;
END;
$precheck_market_pass_core_down$;

-- 0-1. 새 표를 잠근 뒤 다시 확인(사전 확인과 DROP 사이에 행이 생기지 않았는지 — 새 표만 잠근다, 기존 표 잠금 없음)
LOCK TABLE public.market_pass_products, public.market_pass_checkout_acks, public.market_pass_orders, public.market_pass_grants,
  public.market_pass_refund_requests, public.market_pass_reminders IN ACCESS EXCLUSIVE MODE;
DO $recheck_market_pass_core_down$
BEGIN
  IF EXISTS (SELECT 1 FROM public.market_pass_orders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ORDERS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_grants) OR EXISTS (SELECT 1 FROM public.market_pass_refund_requests)
     OR EXISTS (SELECT 1 FROM public.market_pass_reminders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_GRANTS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_checkout_acks) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ACKS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS';
  END IF;
END;
$recheck_market_pass_core_down$;

-- 1. 권한 교체 함수: 바탕(30번 정의 1d0618b7…) 그대로
CREATE OR REPLACE FUNCTION public.replace_admin_permission_grants(p_actor_id uuid, p_user_id uuid, p_grants jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_replace_admin_permission_grants$
DECLARE
  v_is_admin boolean;
  v_role text;
  v_email text;
  v_before jsonb;
  v_after jsonb;
BEGIN
  IF p_actor_id IS NULL OR p_user_id IS NULL OR p_grants IS NULL OR jsonb_typeof(p_grants) <> 'array' THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  IF p_actor_id = p_user_id THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_SELF_NOT_ALLOWED';
  END IF;
  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_grants) AS g
     WHERE jsonb_typeof(g) <> 'object'
        OR jsonb_typeof(g -> 'permission') IS DISTINCT FROM 'string'
        OR btrim(g ->> 'permission') = ''
        OR (g ? 'limits' AND jsonb_typeof(g -> 'limits') <> 'object')
  ) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  IF (SELECT count(DISTINCT btrim(g ->> 'permission')) <> count(*) FROM jsonb_array_elements(p_grants) AS g) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  -- 한도 값은 1 이상 2147483647 이하의 정수만(앱 ADMIN_PERMISSION_LIMIT_MAX와 같은 값). 지급 함수가 integer로 비교한다.
  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_grants) AS g,
           jsonb_each(COALESCE(g -> 'limits', '{}'::jsonb)) AS l(limit_key, limit_value)
     WHERE jsonb_typeof(l.limit_value) <> 'number'
        OR (l.limit_value #>> '{}')::numeric <> trunc((l.limit_value #>> '{}')::numeric)
        OR (l.limit_value #>> '{}')::numeric < 1
        OR (l.limit_value #>> '{}')::numeric > 2147483647
  ) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  -- 코드 목록(src/lib/admin-permissions.ts ADMIN_PERMISSIONS)과 같은 이름만 받는다.
  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_grants) AS g
     WHERE NOT (btrim(g ->> 'permission') = ANY (ARRAY[
       'support.manage', 'content.manage', 'orders.view', 'members.view', 'credits.view',
       'credits.grant', 'credits.revoke', 'refunds.market', 'refunds.payment',
       'products.edit', 'products.delete', 'storefront.edit', 'reviews.manage',
       'pricing.manage', 'site.manage', 'reports.view', 'credits.limits.manage',
       'members.memo', 'members.suspend', 'purchase.periods.manage',
       'coupons.view', 'coupons.distribute', 'coupons.manage', 'coupons.limits.manage'
     ]::text[]))
  ) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_UNKNOWN';
  END IF;

  -- 행위자 확인은 행을 잠그며 한다(FOR SHARE): 확인한 직후 그 대표가 삭제·강등되는 틈을 막는다.
  PERFORM 1 FROM public.profiles p
   WHERE p.id = p_actor_id AND p.is_admin IS TRUE AND p.admin_role = 'owner'
     FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_ACTOR_NOT_OWNER';
  END IF;

  -- 잠금: 권한 행 → 프로필 행. 같은 계정의 동시 저장·해제는 프로필 행에서 차례를 기다린다.
  PERFORM 1 FROM public.admin_permission_grants g WHERE g.user_id = p_user_id FOR UPDATE;
  SELECT p.is_admin, p.admin_role, p.email
    INTO v_is_admin, v_role, v_email
    FROM public.profiles p
   WHERE p.id = p_user_id
     FOR UPDATE;
  IF NOT FOUND OR v_is_admin IS NOT TRUE OR v_role IS DISTINCT FROM 'staff' THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_TARGET_NOT_STAFF';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('permission', g.permission, 'limits', g.limits) ORDER BY g.permission), '[]'::jsonb)
    INTO v_before
    FROM public.admin_permission_grants g
   WHERE g.user_id = p_user_id;

  DELETE FROM public.admin_permission_grants g WHERE g.user_id = p_user_id;

  INSERT INTO public.admin_permission_grants (user_id, permission, limits, granted_by)
  SELECT p_user_id, btrim(g ->> 'permission'), COALESCE(g -> 'limits', '{}'::jsonb), p_actor_id
    FROM jsonb_array_elements(p_grants) AS g;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('permission', g.permission, 'limits', g.limits) ORDER BY g.permission), '[]'::jsonb)
    INTO v_after
    FROM public.admin_permission_grants g
   WHERE g.user_id = p_user_id;

  PERFORM public.record_admin_audit(
    p_actor_id,
    'admin_permissions_replace',
    'admin_account',
    p_user_id::text,
    NULL,
    NULL,
    NULL,
    jsonb_build_object('target_email', v_email, 'before', v_before, 'after', v_after),
    NULL
  );

  RETURN jsonb_build_object('before', v_before, 'after', v_after);
END;
$fn_replace_admin_permission_grants$;

-- 2. 회원 알림 문구 검사: 바탕(c310527f…) 그대로
CREATE OR REPLACE FUNCTION public.member_notification_texts_problem(p_value jsonb)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_member_notification_texts_problem$
DECLARE
  -- 종류 키(src/lib/member-notifications.ts MEMBER_NOTIFICATION_KIND_KEYS 와 같은 목록·순서). [28번] 끝의 두 종류를 더했다.
  v_kinds text[] := ARRAY['chargeCompleted', 'chargeRefundCompleted', 'chargeRefundBankTransfer', 'chargeRefundProviderFinalized',
    'supportAnswerCreated', 'supportAnswerEdited', 'creditGranted', 'creditRevoked', 'marketRefundApproved', 'marketRefundException',
    'marketRefundRejected', 'chargeRefundRejected', 'marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'];
  -- [28번] 값에 없어도 되는 종류(MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS 와 같은 목록). 없으면 보내지 않는다. 있으면 다른 종류와 같은 검사를 받는다.
  v_optional text[] := ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'];
  -- 끌 수 없고 내용에 {사유}가 꼭 있어야 하는 종류(Q2)
  v_locked text[] := ARRAY['creditRevoked', 'marketRefundRejected', 'chargeRefundRejected'];
  -- 내용 없이 제목만 두는 종류(내용은 marketRefundMessage 문장 4개로 만든다)
  v_title_only text[] := ARRAY['marketRefundApproved', 'marketRefundException'];
  v_categories text[] := ARRAY['compensation', 'event', 'refund', 'other'];
  v_market text[] := ARRAY['base', 'reissued', 'missing', 'unknown'];
  v_broadcast text[] := ARRAY['memberLabel', 'allMembersDailyLimit', 'selfTestDailyLimit', 'notAdvertisingStatement',
    'notAdvertisingStatementVersion', 'redactedText'];
  v_kind text;
  v_item jsonb;
  v_text text;
  v_key text;
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) <> 'object' THEN
    RETURN 'value';
  END IF;
  IF ARRAY(SELECT k FROM jsonb_object_keys(p_value) k ORDER BY k) <> ARRAY['broadcast', 'kinds', 'marketRefundMessage', 'revision'] THEN
    RETURN 'keys';
  END IF;
  IF jsonb_typeof(p_value -> 'revision') <> 'number' OR (p_value ->> 'revision') !~ '^[1-9][0-9]{0,8}$' THEN
    RETURN 'revision';
  END IF;
  -- [28번] 모르는 키가 없고, 값에 없어도 되는 종류 말고는 모두 있어야 한다
  IF jsonb_typeof(p_value -> 'kinds') <> 'object'
     OR EXISTS (SELECT 1 FROM jsonb_object_keys(p_value -> 'kinds') k WHERE NOT k = ANY (v_kinds))
     OR EXISTS (SELECT 1 FROM unnest(v_kinds) k WHERE NOT k = ANY (v_optional) AND NOT (p_value -> 'kinds') ? k) THEN
    RETURN 'kinds';
  END IF;
  FOREACH v_kind IN ARRAY v_kinds LOOP
    CONTINUE WHEN v_kind = ANY (v_optional) AND NOT (p_value -> 'kinds') ? v_kind;
    v_item := p_value -> 'kinds' -> v_kind;
    IF jsonb_typeof(v_item) <> 'object'
       OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k)
          <> (CASE WHEN v_kind = ANY (v_title_only) THEN ARRAY['enabled', 'title']
                   WHEN v_kind = 'creditGranted' THEN ARRAY['categoryLabels', 'enabled', 'message', 'title']
                   ELSE ARRAY['enabled', 'message', 'title'] END) THEN
      RETURN 'kinds.' || v_kind;
    END IF;
    IF jsonb_typeof(v_item -> 'enabled') <> 'boolean' OR (v_kind = ANY (v_locked) AND (v_item -> 'enabled') <> 'true'::jsonb) THEN
      RETURN 'kinds.' || v_kind || '.enabled';
    END IF;
    v_text := CASE WHEN jsonb_typeof(v_item -> 'title') = 'string' THEN v_item ->> 'title' END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 100 OR v_text ~ '[\r\n]' THEN
      RETURN 'kinds.' || v_kind || '.title';
    END IF;
    IF NOT v_kind = ANY (v_title_only) THEN
      v_text := CASE WHEN jsonb_typeof(v_item -> 'message') = 'string' THEN v_item ->> 'message' END;
      IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 500 OR (v_kind = ANY (v_locked) AND strpos(v_text, '{사유}') = 0) THEN
        RETURN 'kinds.' || v_kind || '.message';
      END IF;
    END IF;
  END LOOP;
  v_item := p_value #> '{kinds,creditGranted,categoryLabels}';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_categories) k ORDER BY k) THEN
    RETURN 'kinds.creditGranted.categoryLabels';
  END IF;
  FOREACH v_key IN ARRAY v_categories LOOP
    v_text := CASE WHEN jsonb_typeof(v_item -> v_key) = 'string' THEN v_item ->> v_key END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 20 OR v_text ~ '[\r\n]' THEN
      RETURN 'kinds.creditGranted.categoryLabels.' || v_key;
    END IF;
  END LOOP;
  v_item := p_value -> 'marketRefundMessage';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_market) k ORDER BY k) THEN
    RETURN 'marketRefundMessage';
  END IF;
  FOREACH v_key IN ARRAY v_market LOOP
    v_text := CASE WHEN jsonb_typeof(v_item -> v_key) = 'string' THEN v_item ->> v_key END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 300 OR v_text ~ '[\r\n]' THEN
      RETURN 'marketRefundMessage.' || v_key;
    END IF;
  END LOOP;
  v_item := p_value -> 'broadcast';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_broadcast) k ORDER BY k) THEN
    RETURN 'broadcast';
  END IF;
  v_text := CASE WHEN jsonb_typeof(v_item -> 'memberLabel') = 'string' THEN v_item ->> 'memberLabel' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 10 OR v_text ~ '[\r\n]' THEN
    RETURN 'broadcast.memberLabel';
  END IF;
  IF jsonb_typeof(v_item -> 'allMembersDailyLimit') <> 'number' OR (v_item ->> 'allMembersDailyLimit') !~ '^[1-5]$' THEN
    RETURN 'broadcast.allMembersDailyLimit';
  END IF;
  IF jsonb_typeof(v_item -> 'selfTestDailyLimit') <> 'number' OR (v_item ->> 'selfTestDailyLimit') !~ '^([1-9]|[1-4][0-9]|50)$' THEN
    RETURN 'broadcast.selfTestDailyLimit';
  END IF;
  v_text := CASE WHEN jsonb_typeof(v_item -> 'notAdvertisingStatement') = 'string' THEN v_item ->> 'notAdvertisingStatement' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 500 THEN
    RETURN 'broadcast.notAdvertisingStatement';
  END IF;
  IF jsonb_typeof(v_item -> 'notAdvertisingStatementVersion') <> 'number' OR (v_item ->> 'notAdvertisingStatementVersion') !~ '^[1-9][0-9]{0,8}$' THEN
    RETURN 'broadcast.notAdvertisingStatementVersion';
  END IF;
  -- 가림 문구는 기록 표 제목 칸(60자·한 줄)에 들어간다
  v_text := CASE WHEN jsonb_typeof(v_item -> 'redactedText') = 'string' THEN v_item ->> 'redactedText' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 60 OR v_text ~ '[\r\n]' THEN
    RETURN 'broadcast.redactedText';
  END IF;
  RETURN NULL;
END;
$fn_member_notification_texts_problem$;

-- 3. 새 표(트리거 포함 — 서로 가리키는 FK 가 있어 한 문장으로)와 설정 2키
DROP TABLE public.market_pass_reminders, public.market_pass_refund_requests, public.market_pass_grants, public.market_pass_orders,
  public.market_pass_checkout_acks, public.market_pass_products;
DELETE FROM public.system_settings WHERE key IN ('market_pass_policy', 'market_pass_content');

-- 4. 새 함수
DROP FUNCTION
  public.admin_event_on_market_pass_refund_requested(),
  public.admin_event_on_market_pass_refund_withdrawn(),
  public.admin_refund_market_pass(uuid,uuid,text,jsonb),
  public.admin_revoke_market_pass(uuid,uuid,text,jsonb),
  public.apply_market_pass_feedback(text,text,text,text,integer,integer,integer,integer,timestamp with time zone,timestamp with time zone),
  public.begin_market_pass_payapp_request(uuid),
  public.build_market_pass_checkout_notice(uuid),
  public.claim_market_pass_reconciliation_batch(integer),
  public.claim_market_pass_reminders(integer),
  public.close_withdrawn_member_market_pass_order(uuid,uuid,text,text,text),
  public.complete_manual_market_pass_refund(uuid,uuid,text,integer,text,text),
  public.confirm_market_pass_cancel_request(uuid,uuid,text,jsonb),
  public.fail_market_pass_payapp_request(uuid,text),
  public.fail_market_pass_refund(uuid,text,boolean),
  public.finalize_market_pass_refund(uuid,text,timestamp with time zone,text),
  public.get_market_pass_catalog(),
  public.get_market_pass_refund_eligibility(uuid,timestamp with time zone,uuid),
  public.get_market_pass_status(uuid),
  public.guard_market_pass_append_only(),
  public.guard_market_pass_grant_mutation(),
  public.guard_market_pass_order_mutation(),
  public.guard_market_pass_product_mutation(),
  public.guard_market_pass_refund_request_mutation(),
  public.mark_market_pass_order_terminal(uuid,text,text,text),
  public.mark_market_pass_reminder(uuid,text,boolean,text),
  public.market_pass_actor_allowed(uuid,text),
  public.market_pass_content_valid(jsonb),
  public.market_pass_fulfill_order_internal(uuid),
  public.market_pass_policy_valid(jsonb),
  public.market_pass_policy_value(),
  public.market_pass_rechain(uuid,text),
  public.market_pass_record_alert(text,text,text,jsonb),
  public.market_pass_refund_deadline(uuid),
  public.market_pass_resolve_order_alerts(uuid,text[],text[]),
  public.prepare_market_pass_order(uuid,uuid,uuid,uuid,text,integer,text,text,text,integer),
  public.process_market_pass_cancellation(uuid),
  public.record_market_pass_checkout_ack(uuid,uuid,uuid,text,text),
  public.record_market_pass_refund_provider_cancel(uuid,text,timestamp with time zone),
  public.reject_market_pass_refund_request(uuid,uuid,text,text,boolean,boolean,jsonb),
  public.release_market_pass_hold(uuid,uuid,text,jsonb),
  public.request_market_pass_refund(uuid,uuid,uuid),
  public.requeue_stuck_market_pass_refund(uuid),
  public.reserve_market_pass_download(uuid,uuid,uuid,text,text),
  public.resolve_market_pass_order_review(uuid,uuid,text,text,text,timestamp with time zone,text,text,jsonb),
  public.retry_market_pass_fulfillment(uuid),
  public.retry_market_pass_refund(uuid,uuid),
  public.save_market_pass_content(uuid,integer,jsonb,jsonb),
  public.save_market_pass_policy(uuid,integer,jsonb,text,jsonb,boolean),
  public.save_market_pass_product(uuid,uuid,integer,jsonb,text,jsonb),
  public.store_market_pass_payapp_request(uuid,text,text),
  public.withdraw_market_pass_refund_request(uuid,uuid);

-- 5. VERIFY
DO $verify_market_pass_core_down$
BEGIN
  IF md5(pg_get_functiondef('public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure)) IS DISTINCT FROM '1d0618b71a092534084c2498e94fe718'
     OR md5(pg_get_functiondef('public.member_notification_texts_problem(jsonb)'::regprocedure)) IS DISTINCT FROM 'c310527f7d137dbb2117ac49f897d547' THEN
    RAISE EXCEPTION 'VERIFY: redefined functions not restored';
  END IF;
  IF (SELECT p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text FROM pg_proc p
       WHERE p.oid = 'public.member_notification_texts_problem(jsonb)'::regprocedure) IS DISTINCT FROM 'i:false:{postgres=X/postgres}'
     OR (SELECT p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text FROM pg_proc p
          WHERE p.oid = 'public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure) IS DISTINCT FROM 'v:true:{postgres=X/postgres,service_role=X/postgres}' THEN
    RAISE EXCEPTION 'VERIFY: redefined function properties';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relname LIKE 'market\_pass\_%')
     OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname LIKE '%market\_pass%')
     OR EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content')) THEN
    RAISE EXCEPTION 'VERIFY: market pass objects still exist';
  END IF;
END;
$verify_market_pass_core_down$;
