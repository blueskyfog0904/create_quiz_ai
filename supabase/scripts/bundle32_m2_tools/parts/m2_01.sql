-- 32번 묶음 M2: 과목별 연간 회원권 핵심 — 새 표 6개·인덱스·RLS·권한·트리거, 상품 행 2개·설정 2키, 도우미·회원권 함수(5-1~5-8 + 대사 배치),
--   관리자 권한 이름 2개·회원 알림 종류 3개(계획 docs/plan-bundle32-annual-pass.md 8판 4-2·4-4~4-6·5-0~5-8·6-8·13-1~13-2).
-- 기존 표는 강하게 잠그지 않는다(계획 13-1 잠금 표): system_settings 에 키 2개 INSERT(ROW EXCLUSIVE)뿐이다. 새 표의 profiles FK 5개와
--   market_download_events.pass_grant_id FK 는 새벽 파일 M4(20270102103000)에서 붙인다(여기서 만들면 참조되는 표에 SHARE ROW EXCLUSIVE 가 걸린다).
-- 재정의하는 기존 함수(서명·성질·실행 권한은 그대로 — VERIFY 가 대조):
--   replace_admin_permission_grants(uuid,uuid,jsonb) — 바탕 1d0618b71a092534084c2498e94fe718(30번 정의) 그대로, 이름 목록에 passes.view·passes.manage 만 더함.
--   member_notification_texts_problem(jsonb)       — 바탕 c310527f7d137dbb2117ac49f897d547 그대로, 종류 3개(marketPassExpiring·marketPassRefundCompleted·
--                                                     marketPassRefundRejected)를 v_kinds·v_optional 에 더하고 marketPassRefundRejected 를 v_locked({사유} 필수·끌 수 없음)에 더함.
-- 함수 머리말은 pg_get_functiondef 꼴로 적는다(지문을 이 글로 다시 잴 수 있게). 본문에 [32번] 같은 표시 주석은 넣지 않는다.
-- 잠금 순서(계획 5-0 — 모든 회원권 함수 공통): ① 환불 작업 행 → ② 회원권 주문 행 → ②' profiles(부여 함수만, FOR NO KEY UPDATE)
--   → ③ 회원·과목 advisory(hashtextextended('market_pass:'||user||':'||subject,0)) → ④ 그 회원·과목 기간 행(starts_at 순 FOR UPDATE).
--   다운로드만 ⓐ hashtextextended('market_pass_dl:'||user,0) → ④ 기간 행 1개 FOR SHARE → 기록 INSERT.
-- 돈·권한이 바뀌는 일의 '다시 판정'은 잠금 문장과 다른 문장에서 센다(READ COMMITTED — 계획 3-6). 판정 함수는 VOLATILE.
-- 서비스 키 RPC 는 safeupdate 가 걸리므로(authenticator rolconfig) 모든 UPDATE·DELETE 에 WHERE 가 있다.
-- M3 참고: 경보 PASS_REFERENCE_MISMATCH_CANCEL(B1 — 다른 주문에 잘못 붙은 결제의 취소, 키 = var1 주문 B 의 payment_order_id)은
--   6-7 ⓒ 판매 중지 목록에 넣지 않는다(B 는 이미 manual_review 코드로 ⓒ 에 걸리거나 결제 증거 없이 끝난 주문 — 돈은 페이앱이 돌려줌).
--   해소는 B 닫기(resolve)·B 가 결제 증거 없이 expired/failed 가 될 때·A 수동 완료 때 이 파일 함수가 한다.
-- 되돌리기: supabase/rollback/20270102101000_market_pass_core_down.sql(주문·기간·pass_file 기록·동의 기록이 하나라도 있으면 멈춘다).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

-- 0. 사전 확인 ---------------------------------------------------------------------------------------------------
DO $precheck_market_pass_core$
DECLARE
  -- 바꾸는 함수: {서명, 바탕 값(2026-12-06·07 운영)}
  v_fn text[][] := ARRAY[
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', '1d0618b71a092534084c2498e94fe718'],
    ARRAY['public.member_notification_texts_problem(jsonb)', 'c310527f7d137dbb2117ac49f897d547']
  ];
  -- 그대로여야 하는 함수(계획 13-2 중 M2 함수가 부르거나 같은 갈래로 맞춘 것 — 2026-12-07 운영 pg_get_functiondef md5)
  v_same text[][] := ARRAY[
    ARRAY['public.apply_payapp_feedback(text,text,text,text,integer,integer,integer,integer,timestamp with time zone,timestamp with time zone)', '1859412411fc132dacfae4ca7a89eba4'],
    ARRAY['public.process_payapp_cancellation(uuid)', 'e0f752c7759626790a2afb86eab6aee6'],
    ARRAY['public.payapp_fulfill_order_internal(uuid,timestamp with time zone)', '657bbb07ae4b250a2697f21e2aa805e9'],
    ARRAY['public.resolve_payment_order_review(uuid,text,uuid,text,text,timestamp with time zone,text)', 'cbe116d85e140991d5993b5563296b37'],
    ARRAY['public.close_withdrawn_member_held_order(uuid,uuid,text,text,text)', '3dfe530182f3fb1a464cc14cd02c7655'],
    ARRAY['public.begin_payapp_request(uuid)', '679b4474c0dc42de11e5e9a14a7d1d4d'],
    ARRAY['public.claim_point_charge_refund(uuid,uuid,text)', 'd2ff0d91837f27466e471437ab2cdb26'],
    ARRAY['public.requeue_stuck_point_charge_refund(uuid)', 'd2129147f1ed7c465ede85815edb653c'],
    ARRAY['public.record_payment_alert(text,text,text,jsonb)', '80ee3155bf958c47a908fba4b28935e1'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77'],
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d'],
    ARRAY['public.member_active_suspension(uuid)', '6bde586e0c73985d825ac5aa1b7b27e6'],
    ARRAY['public.member_facing_text_pii_hits(text)', 'e3e505c20aeb37b9ce94af3dab073d90'],
    ARRAY['public.admin_event_on_payment_alert()', '3bd4d1cea79baff5f3df0b74939b6142'],
    ARRAY['public.anonymize_member(uuid,uuid,text,uuid,integer,text,boolean,text,text,boolean,boolean)', '1346d870d3623abae580a011b0484339'],
    ARRAY['public.duplicate_market_item(uuid,text,uuid,text,jsonb)', '95b4d4dd35f6754a37656e7f6ce959b0'],
    ARRAY['public.has_admin_permission(text)', 'ad85a98cc8c9b4ba962ccecb6197fb45'],
    ARRAY['public.coupon_actor_allowed(uuid,text)', '8574c9b590e6ea37fcaf41f5876091cd'],
    -- 다운로드 기록을 종류 구분 없이 세는 함수(계획 2-3 9 — M2 다운로드 함수가 남기는 pass_file 기록도 셈, 바꾸지 않음)
    ARRAY['public.get_market_home_popular_items(text,timestamp with time zone,integer)', 'fd886cd9269061521b2b525689988d44'],
    ARRAY['public.report_market_item_ranking(timestamp with time zone,timestamp with time zone,text,text,integer)', '0329e9c05b5f6e44efb67c3e576492ad']
  ];
  -- 그대로여야 하는 제약 정의(M1 적용 뒤)
  v_con text[][] := ARRAY[
    ARRAY['public.market_download_events', 'market_download_events_event_target_type_check',
          'CHECK ((event_target_type = ANY (ARRAY[''legacy_asset''::text, ''subproduct_file''::text, ''pass_file''::text])))'],
    ARRAY['public.market_download_events', 'market_download_events_target_check',
          'CHECK ((((event_target_type = ''legacy_asset''::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL) AND (pass_grant_id IS NULL)) OR ((event_target_type = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL) AND (pass_grant_id IS NULL)) OR ((event_target_type = ''pass_file''::text) AND (asset_kind = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (pass_grant_id IS NOT NULL) AND (order_id IS NULL) AND (entitlement_id IS NULL) AND (purchase_id IS NULL) AND (file_id IS NULL))))'],
    ARRAY['public.market_download_events', 'market_download_events_asset_kind_check',
          'CHECK ((asset_kind = ANY (ARRAY[''sample''::text, ''pdf''::text, ''hwp''::text, ''zip''::text, ''subproduct_file''::text])))'],
    ARRAY['public.market_download_events', 'market_download_events_workspace_subject_check',
          'CHECK ((workspace_subject = ANY (ARRAY[''english''::text, ''korean''::text])))'],
    ARRAY['public.admin_events', 'admin_events_severity_check',
          'CHECK ((severity = ANY (ARRAY[''info''::text, ''warning''::text, ''critical''::text])))'],
    ARRAY['public.admin_events', 'admin_events_delivery_check',
          'CHECK ((delivery = ANY (ARRAY[''full''::text, ''screen''::text])))'],
    ARRAY['public.admin_events', 'admin_events_dedupe_key_key', 'UNIQUE (dedupe_key)'],
    ARRAY['public.withdrawn_member_record_events', 'withdrawn_member_record_events_kind_check',
          'CHECK ((kind = ANY (ARRAY[''late_payment''::text, ''held_order_closed''::text, ''manual_refund''::text, ''market_cash_refund''::text, ''note''::text])))'],
    ARRAY['public.payment_reconciliation_alerts', 'payment_reconciliation_alerts_severity_check',
          'CHECK ((severity = ANY (ARRAY[''warning''::text, ''critical''::text])))'],
    -- 통보 표 CHECK(계획 6-4 — 처리 상태·재시도 수뿐이라 회원권 통보도 그대로 담음, 2026-12-09 운영)
    ARRAY['public.payment_webhook_events', 'payment_webhook_events_processing_status_check',
          'CHECK ((processing_status = ANY (ARRAY[''pending''::text, ''completed''::text, ''ignored''::text, ''failed''::text])))'],
    ARRAY['public.payment_webhook_events', 'payment_webhook_events_provider_retry_count_check',
          'CHECK ((provider_retry_count >= 0))']
  ];
  -- 그대로여야 하는 인덱스 정의(ON CONFLICT 추론 대상·경보 중복 키)
  v_idx text[][] := ARRAY[
    ARRAY['public.withdrawn_member_record_events_ref_key',
          'CREATE UNIQUE INDEX withdrawn_member_record_events_ref_key ON public.withdrawn_member_record_events USING btree (user_id, kind, ref_id) WHERE ((ref_id IS NOT NULL) AND (kind <> ''market_cash_refund''::text))'],
    ARRAY['public.payment_reconciliation_alerts_active_key',
          'CREATE UNIQUE INDEX payment_reconciliation_alerts_active_key ON public.payment_reconciliation_alerts USING btree (code, COALESCE((details ->> ''payment_order_id''::text), (details ->> ''mul_no''::text), (details ->> ''dedupe_key''::text), ''''::text)) WHERE (resolved_at IS NULL)']
  ];
  -- 새 함수 이름(같은 이름의 다른 서명까지 없어야 한다)
  v_new_fn text[] := ARRAY[
    'market_pass_actor_allowed', 'market_pass_policy_valid', 'market_pass_policy_value', 'market_pass_content_valid',
    'market_pass_refund_deadline', 'market_pass_record_alert', 'market_pass_resolve_order_alerts', 'market_pass_rechain',
    'guard_market_pass_product_mutation', 'guard_market_pass_order_mutation', 'guard_market_pass_grant_mutation',
    'guard_market_pass_refund_request_mutation', 'guard_market_pass_append_only',
    'admin_event_on_market_pass_refund_requested', 'admin_event_on_market_pass_refund_withdrawn',
    'build_market_pass_checkout_notice', 'record_market_pass_checkout_ack', 'prepare_market_pass_order',
    'begin_market_pass_payapp_request', 'store_market_pass_payapp_request', 'fail_market_pass_payapp_request',
    'apply_market_pass_feedback', 'market_pass_fulfill_order_internal', 'retry_market_pass_fulfillment',
    'mark_market_pass_order_terminal', 'resolve_market_pass_order_review', 'close_withdrawn_member_market_pass_order',
    'process_market_pass_cancellation', 'reserve_market_pass_download', 'get_market_pass_catalog', 'get_market_pass_status',
    'get_market_pass_refund_eligibility', 'request_market_pass_refund', 'admin_refund_market_pass',
    'withdraw_market_pass_refund_request', 'reject_market_pass_refund_request', 'retry_market_pass_refund',
    'record_market_pass_refund_provider_cancel', 'finalize_market_pass_refund', 'fail_market_pass_refund',
    'requeue_stuck_market_pass_refund', 'complete_manual_market_pass_refund', 'admin_revoke_market_pass',
    'release_market_pass_hold', 'confirm_market_pass_cancel_request', 'claim_market_pass_reminders',
    'mark_market_pass_reminder', 'save_market_pass_product', 'save_market_pass_policy', 'save_market_pass_content',
    'claim_market_pass_reconciliation_batch',
    -- M3 가 만들 이름도 아직 없어야 한다(번호 순서 확인)
    'market_pass_health_snapshot', 'report_market_pass_lines', 'get_my_market_pass_payments', 'list_market_pass_admin'
  ];
  v_new_table text[] := ARRAY['market_pass_products', 'market_pass_checkout_acks', 'market_pass_orders', 'market_pass_grants',
    'market_pass_refund_requests', 'market_pass_reminders'];
  v_md5 text;
  v_def text;
  v_name text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL THEN
      RAISE EXCEPTION 'PRECHECK: % missing', v_fn[i][1];
    END IF;
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'PRECHECK: % has overloads', v_fn[i][1];
    END IF;
    v_md5 := md5(pg_get_functiondef(to_regprocedure(v_fn[i][1])));
    IF v_md5 IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_fn[i][1], v_md5;
    END IF;
  END LOOP;
  -- 재정의 두 함수의 성질(계획 13-2 7판 — CREATE OR REPLACE 에서 IMMUTABLE·권한을 빠뜨리지 않게 바탕 값을 먼저 확인)
  IF (SELECT p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text FROM pg_proc p
       WHERE p.oid = 'public.member_notification_texts_problem(jsonb)'::regprocedure) IS DISTINCT FROM 'i:false:{postgres=X/postgres}'
     OR (SELECT p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text FROM pg_proc p
          WHERE p.oid = 'public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure) IS DISTINCT FROM 'v:true:{postgres=X/postgres,service_role=X/postgres}' THEN
    RAISE EXCEPTION 'PRECHECK: redefined function properties changed';
  END IF;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) IS DISTINCT FROM v_same[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed', v_same[i][1];
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_con, 1) LOOP
    SELECT pg_get_constraintdef(c.oid) INTO v_def
      FROM pg_constraint c WHERE c.conrelid = v_con[i][1]::regclass AND c.conname = v_con[i][2];
    IF v_def IS DISTINCT FROM v_con[i][3] THEN
      RAISE EXCEPTION 'PRECHECK: constraint % changed (%) — M1 (20270102100000) applied?', v_con[i][2], v_def;
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_idx, 1) LOOP
    IF to_regclass(v_idx[i][1]) IS NULL OR pg_get_indexdef(to_regclass(v_idx[i][1])) IS DISTINCT FROM v_idx[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: index % changed', v_idx[i][1];
    END IF;
  END LOOP;
  -- 앞 파일(M1) 적용됨: 열 2개·정책 2개
  IF (SELECT count(*) FROM information_schema.columns c
       WHERE (c.table_schema, c.table_name, c.column_name, c.data_type, c.is_nullable) IN
             (('public', 'market_items', 'pass_excluded', 'boolean', 'NO'), ('public', 'market_download_events', 'pass_grant_id', 'uuid', 'YES'))) <> 2
     OR (SELECT count(*) FROM pg_policies p
          WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
            AND p.policyname IN ('system_settings_market_pass_policy_no_client_write', 'system_settings_market_pass_content_no_client_write')) <> 2 THEN
    RAISE EXCEPTION 'PRECHECK: M1 (20270102100000) not applied';
  END IF;
  -- 없어야 하는 것: 새 표·새 함수(이름별)·설정 키·권한 행·pass_file 기록·이 묶음 이력 행
  FOREACH v_name IN ARRAY v_new_table LOOP
    IF to_regclass('public.' || v_name) IS NOT NULL THEN
      RAISE EXCEPTION 'PRECHECK: table % already exists', v_name;
    END IF;
  END LOOP;
  FOREACH v_name IN ARRAY v_new_fn LOOP
    IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname = v_name) <> 0 THEN
      RAISE EXCEPTION 'PRECHECK: function % already exists', v_name;
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content')) THEN
    RAISE EXCEPTION 'PRECHECK: market pass setting keys already exist';
  END IF;
  IF EXISTS (SELECT 1 FROM public.admin_permission_grants g WHERE g.permission LIKE 'passes.%') THEN
    RAISE EXCEPTION 'PRECHECK: passes.* permission rows already exist';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PRECHECK: pass_file download events already exist';
  END IF;
  IF EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations m WHERE m.version IN ('20270102101000', '20270102102000', '20270102103000', '20270102110000')) THEN
    RAISE EXCEPTION 'PRECHECK: bundle 32 migration versions already recorded';
  END IF;
  -- 쓰는 기존 객체의 모양: 회원 알림 문구 값에 회원권 종류 없음(시행 스크립트 전), admin_events 열·변경 금지 트리거, 경보 트리거,
  --   profiles·탈퇴 요청·정지 열, 결제 런타임·결제수단·통보 표 열, 마켓 파일 표 열
  IF EXISTS (SELECT 1 FROM public.system_settings s, jsonb_object_keys(COALESCE(s.value -> 'kinds', '{}'::jsonb)) k
              WHERE s.key = 'member_notification_texts' AND k IN ('marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected')) THEN
    RAISE EXCEPTION 'PRECHECK: market pass notification kinds already in member_notification_texts';
  END IF;
  IF (SELECT count(*) FROM information_schema.columns c
       WHERE c.table_schema = 'public' AND c.table_name = 'admin_events'
         AND c.column_name IN ('kind', 'severity', 'title', 'body', 'link', 'ref_table', 'ref_id', 'required_permission', 'delivery', 'dedupe_key')) <> 10
     OR NOT EXISTS (SELECT 1 FROM pg_trigger t WHERE t.tgrelid = 'public.admin_events'::regclass AND t.tgname = 'prevent_admin_event_mutation' AND NOT t.tgisinternal)
     OR NOT EXISTS (SELECT 1 FROM pg_trigger t WHERE t.tgrelid = 'public.payment_reconciliation_alerts'::regclass AND t.tgname = 'trg_admin_event_payment_alert' AND NOT t.tgisinternal) THEN
    RAISE EXCEPTION 'PRECHECK: admin_events shape or triggers changed';
  END IF;
  -- 통보 표 CHECK 는 위 v_con 의 두 개뿐(계획 6-4)
  IF (SELECT count(*) FROM pg_constraint c WHERE c.conrelid = 'public.payment_webhook_events'::regclass AND c.contype = 'c') <> 2 THEN
    RAISE EXCEPTION 'PRECHECK: payment_webhook_events CHECK constraints changed';
  END IF;
  -- 철회 알림 트리거(admin_event_on_market_pass_refund_withdrawn)가 따르는 충전 환불 알림 트리거 정의(계획 13-2 8판, 2026-12-09 운영)
  --   함수 이름은 search_path 에 따라 스키마가 붙기도 해서 'public.' 을 떼고 대조한다(아래 VERIFY 트리거 대조와 같은 방식).
  IF (SELECT replace(pg_get_triggerdef(t.oid), 'EXECUTE FUNCTION public.', 'EXECUTE FUNCTION ') FROM pg_trigger t
       WHERE t.tgrelid = 'public.refund_requests'::regclass AND t.tgname = 'trg_admin_event_payment_refund_needs_action' AND NOT t.tgisinternal)
     IS DISTINCT FROM 'CREATE TRIGGER trg_admin_event_payment_refund_needs_action AFTER UPDATE ON public.refund_requests FOR EACH ROW WHEN ((((old.status IS DISTINCT FROM new.status) OR (old.origin IS DISTINCT FROM new.origin)) AND (new.status = ANY (ARRAY[''retryable_failed''::text, ''manual_review''::text])))) EXECUTE FUNCTION admin_event_on_payment_refund_needs_action()' THEN
    RAISE EXCEPTION 'PRECHECK: trg_admin_event_payment_refund_needs_action changed';
  END IF;
  -- 서비스 키 RPC 역할의 설정(계획 13-2 8판 — safeupdate 가 걸려 WHERE 없는 UPDATE·DELETE 는 운영 RPC 에서만 실패, 계약 시험 ㉙ 의 전제)
  IF (SELECT r.rolconfig::text FROM pg_roles r WHERE r.rolname = 'authenticator')
     IS DISTINCT FROM '{"session_preload_libraries=supautils, safeupdate",statement_timeout=8s,lock_timeout=8s}' THEN
    RAISE EXCEPTION 'PRECHECK: authenticator rolconfig changed';
  END IF;
  IF (SELECT count(*) FROM information_schema.columns c
       WHERE c.table_schema = 'public' AND (c.table_name, c.column_name) IN (
         ('profiles', 'is_admin'), ('profiles', 'admin_role'), ('profiles', 'withdrawn_at'), ('profiles', 'email'),
         ('member_withdrawal_requests', 'user_id'), ('member_withdrawal_requests', 'status'),
         ('payment_runtime_config', 'master_accepts_new_orders'), ('payment_runtime_config', 'payapp_accepts_new_orders'), ('payment_runtime_config', 'payapp_merchant_id'),
         ('payment_methods', 'code'), ('payment_methods', 'provider'), ('payment_methods', 'is_enabled'), ('payment_methods', 'provider_pay_types'),
         ('payment_provider_transactions', 'provider_transaction_id'), ('payment_webhook_events', 'transmission_id'), ('payment_webhook_events', 'last_error_code'),
         ('payment_webhook_events', 'processing_status'),
         ('market_subproduct_files', 'subproduct_id'), ('market_subproduct_files', 'file_type_id'), ('market_subproduct_files', 'storage_bucket'), ('market_subproduct_files', 'storage_path'),
         ('market_item_subproducts', 'is_active'), ('market_item_subproducts', 'deleted_at'), ('market_file_types', 'is_active'), ('market_file_types', 'deleted_at'),
         ('withdrawn_member_record_events', 'actor_id'))) <> 26 THEN
    RAISE EXCEPTION 'PRECHECK: referenced columns changed';
  END IF;
  -- 지금 회원 알림 문구 값이 바탕 검사를 통과하는지 적어 둔다(VERIFY 가 새 검사로도 통과하는지 본다)
  PERFORM set_config('market_pass.m2_notification_texts_ok',
    CASE WHEN public.member_notification_texts_problem((SELECT s.value FROM public.system_settings s WHERE s.key = 'member_notification_texts')) IS NULL
         THEN 'on' ELSE 'off' END, true);
  -- 새 함수가 쓰는 PostgreSQL 내장 함수(sha256 — pgcrypto 를 쓰지 않는다)
  IF to_regprocedure('pg_catalog.sha256(bytea)') IS NULL OR to_regprocedure('pg_catalog.hashtextextended(text,bigint)') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: sha256/hashtextextended missing';
  END IF;
END;
$precheck_market_pass_core$;

-- 1. 새 표(만드는 순서: 상품 → 동의 → 주문 → 기간 → 환불 작업 → 알림 — 계획 4-2) ------------------------------------------------
-- ① 과목별 회원권 상품(과목 열에 english/korean CHECK 를 걸지 않는다 — 형식 CHECK 만, 계획 3-1).
CREATE TABLE public.market_pass_products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_subject text NOT NULL UNIQUE CHECK (workspace_subject ~ '^[a-z][a-z0-9_]{1,31}$'),
  subject_label text NOT NULL CHECK (char_length(btrim(subject_label)) BETWEEN 1 AND 20),
  display_name text NOT NULL CHECK (char_length(btrim(display_name)) BETWEEN 1 AND 60),
  price integer NOT NULL CHECK (price BETWEEN 1000 AND 10000000),
  duration_days integer NOT NULL CHECK (duration_days BETWEEN 1 AND 3650),
  sales_enabled boolean NOT NULL DEFAULT false,
  sort_order integer NOT NULL DEFAULT 0,
  revision integer NOT NULL DEFAULT 1 CHECK (revision >= 1),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid NULL
);

-- ⑤ 결제 전 고지 동의(추가 전용). user_id FK(→ profiles ON DELETE RESTRICT)는 M4.
CREATE TABLE public.market_pass_checkout_acks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  product_id uuid NOT NULL REFERENCES public.market_pass_products(id),
  checkout_attempt_id uuid NOT NULL,
  price integer NOT NULL CHECK (price BETWEEN 1000 AND 10000000),
  duration_days integer NOT NULL CHECK (duration_days BETWEEN 1 AND 3650),
  refund_days integer NOT NULL CHECK (refund_days BETWEEN 0 AND 3650),
  daily_limit integer NOT NULL CHECK (daily_limit BETWEEN 1 AND 1000),
  notice_text text NOT NULL CHECK (char_length(notice_text) BETWEEN 1 AND 20000),
  notice_sha256 text NOT NULL CHECK (notice_sha256 ~ '^[0-9a-f]{64}$'),
  terms_sha256 text NOT NULL CHECK (terms_sha256 ~ '^[0-9a-f]{64}$'),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, checkout_attempt_id)
);

-- ② 회원권 결제 주문(페이앱 거래 칸 포함 — 주문 1건 = 페이앱 요청 1건). user_id FK(→ profiles ON DELETE RESTRICT)는 M4.
CREATE TABLE public.market_pass_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id text NOT NULL UNIQUE CHECK (order_id ~ '^PAYAPP_PASS_[0-9A-Z_]{1,70}$'),
  user_id uuid NOT NULL,
  checkout_attempt_id uuid NOT NULL,
  request_fingerprint text NOT NULL CHECK (char_length(request_fingerprint) BETWEEN 1 AND 200),
  product_id uuid NOT NULL REFERENCES public.market_pass_products(id),
  workspace_subject text NOT NULL,
  product_name_snapshot text NOT NULL,
  expected_amount integer NOT NULL CHECK (expected_amount BETWEEN 1000 AND 10000000),
  vat_amount integer NOT NULL,
  duration_days_snapshot integer NOT NULL CHECK (duration_days_snapshot BETWEEN 1 AND 3650),
  refund_days_snapshot integer NOT NULL CHECK (refund_days_snapshot BETWEEN 0 AND 3650),
  checkout_ack_id uuid NOT NULL REFERENCES public.market_pass_checkout_acks(id),
  provider text NOT NULL DEFAULT 'payapp' CHECK (provider = 'payapp'),
  provider_environment text NOT NULL DEFAULT 'live' CHECK (provider_environment = 'live'),
  payment_method_code text NOT NULL,
  provider_merchant_id text NOT NULL,
  status text NOT NULL DEFAULT 'preparing' CHECK (status IN
    ('preparing', 'ready_unknown', 'ready', 'fulfillment_pending', 'completed', 'refunded', 'failed', 'expired', 'manual_review')),
  expires_at timestamptz NOT NULL,
  mul_no text NULL UNIQUE CHECK (mul_no ~ '^[0-9]+$'),
  pay_url text NULL,
  request_claimed_at timestamptz NULL,
  paid_feedback_at timestamptz NULL,
  paid_amount integer NULL,
  observed_paid_amount integer NULL,
  pay_type integer NULL,
  approved_at timestamptz NULL,
  cancel_feedback_at timestamptz NULL,
  cancel_amount integer NULL,
  partial_cancel_feedback_at timestamptz NULL,
  partial_cancel_amount integer NULL,
  cancel_processed_at timestamptz NULL,
  partial_cancel_processed_at timestamptz NULL,
  cancel_marker_dismissed_at timestamptz NULL,
  cancel_marker_dismissed_by uuid NULL,
  provider_status text NULL,
  admin_paid_confirmed_at timestamptz NULL,
  admin_paid_confirmed_by uuid NULL,
  closed_without_grant_at timestamptz NULL,
  closed_without_grant_method text NULL CHECK (closed_without_grant_method IS NULL OR closed_without_grant_method IN ('payapp_cancel_request', 'bank_transfer', 'provider_admin_cancel')),
  closed_without_grant_by uuid NULL,
  cancel_request_confirmed_at timestamptz NULL,
  cancel_request_confirmed_by uuid NULL,
  grant_id uuid NULL UNIQUE,
  fulfillment_attempts integer NOT NULL DEFAULT 0 CHECK (fulfillment_attempts >= 0),
  failure_code text NULL,
  manual_review_reason text NULL,
  -- 다른 회원권 주문(B)의 결제번호가 이 주문(A)에 잘못 붙은 채 그 결제의 취소 통보(var1=B)가 와서 표식을 이 주문에 남겼을 때 B 의 uuid(B1 — 한 번만 씀).
  --   이 값이 있으면 격리 해제를 막고(돈은 B 회원 카드로 돌아감) B 는 '취소됨'+콘솔 취소로만 닫는다.
  reference_mismatch_order_id uuid NULL REFERENCES public.market_pass_orders(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  last_reconciled_at timestamptz NULL,
  reconcile_lease_until timestamptz NULL,
  UNIQUE (user_id, checkout_attempt_id),
  CHECK (vat_amount = round(expected_amount::numeric / 11)::integer),
  CHECK (status <> 'completed' OR grant_id IS NOT NULL),
  CHECK ((admin_paid_confirmed_at IS NULL) = (admin_paid_confirmed_by IS NULL)),
  CHECK (cancel_marker_dismissed_at IS NULL OR (cancel_feedback_at IS NOT NULL AND cancel_marker_dismissed_by IS NOT NULL)),
  CHECK (closed_without_grant_at IS NULL OR (grant_id IS NULL AND closed_without_grant_method IS NOT NULL AND status = 'failed')),
  CHECK ((closed_without_grant_at IS NULL) = (closed_without_grant_method IS NULL)),
  CHECK ((cancel_request_confirmed_at IS NULL) = (cancel_request_confirmed_by IS NULL)),
  CHECK (partial_cancel_amount IS NULL OR partial_cancel_amount BETWEEN 1 AND expected_amount - 1)
);
CREATE INDEX market_pass_orders_user_created_idx ON public.market_pass_orders (user_id, created_at DESC);
CREATE INDEX market_pass_orders_open_idx ON public.market_pass_orders (status, updated_at)
  WHERE status IN ('preparing', 'ready_unknown', 'ready', 'fulfillment_pending', 'manual_review');
-- 미부여 결제(점검 ⓐ — 통보 결제완료 또는 관리자 결제 확인): 식과 조건이 M3 스냅숏 ⓐ 조회와 같다
CREATE INDEX market_pass_orders_paid_unfulfilled_idx ON public.market_pass_orders ((COALESCE(paid_feedback_at, admin_paid_confirmed_at)))
  WHERE grant_id IS NULL AND closed_without_grant_at IS NULL AND (paid_feedback_at IS NOT NULL OR admin_paid_confirmed_at IS NOT NULL);
CREATE INDEX market_pass_orders_cancel_unprocessed_idx ON public.market_pass_orders (cancel_feedback_at)
  WHERE cancel_feedback_at IS NOT NULL AND cancel_processed_at IS NULL;
CREATE INDEX market_pass_orders_partial_unprocessed_idx ON public.market_pass_orders (partial_cancel_feedback_at)
  WHERE partial_cancel_feedback_at IS NOT NULL AND partial_cancel_processed_at IS NULL;
CREATE INDEX market_pass_orders_reference_mismatch_idx ON public.market_pass_orders (reference_mismatch_order_id)
  WHERE reference_mismatch_order_id IS NOT NULL;
CREATE INDEX market_pass_orders_cancel_request_unconfirmed_idx ON public.market_pass_orders (closed_without_grant_at)
  WHERE closed_without_grant_method IN ('payapp_cancel_request', 'provider_admin_cancel')
    AND cancel_feedback_at IS NULL AND cancel_request_confirmed_at IS NULL;

-- ③ 회원권 기간(결제 1건 = 1행). user_id FK(→ profiles ON DELETE CASCADE)는 M4.
CREATE TABLE public.market_pass_grants (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  workspace_subject text NOT NULL,
  product_id uuid NOT NULL REFERENCES public.market_pass_products(id),
  order_id uuid NOT NULL UNIQUE REFERENCES public.market_pass_orders(id) ON DELETE RESTRICT,
  duration_days integer NOT NULL CHECK (duration_days BETWEEN 1 AND 3650),
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'refund_pending', 'held', 'refunded', 'revoked')),
  status_reason text NULL,
  status_changed_at timestamptz NULL,
  status_changed_by uuid NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at > starts_at)
);
CREATE INDEX market_pass_grants_user_subject_idx ON public.market_pass_grants (user_id, workspace_subject, starts_at);
ALTER TABLE public.market_pass_orders ADD CONSTRAINT market_pass_orders_grant_id_fkey
  FOREIGN KEY (grant_id) REFERENCES public.market_pass_grants(id) ON DELETE RESTRICT;

-- ④ 회원권 환불 작업(회원 [환불 요청]·외부 취소·부분취소). user_id FK(→ profiles ON DELETE RESTRICT)는 M4.
CREATE TABLE public.market_pass_refund_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  grant_id uuid NOT NULL REFERENCES public.market_pass_grants(id),
  order_id uuid NOT NULL REFERENCES public.market_pass_orders(id),
  request_key uuid NOT NULL,
  origin text NOT NULL CHECK (origin IN ('member_request', 'external_cancel', 'partial_cancel')),
  requested_at timestamptz NOT NULL,
  deadline_at timestamptz NULL,
  processed_by uuid NULL,
  processed_at timestamptz NULL,
  owner_note text NULL CHECK (owner_note IS NULL OR char_length(owner_note) <= 500),
  withdrawn_at timestamptz NULL,
  rejected_at timestamptz NULL,
  reject_member_reason text NULL CHECK (reject_member_reason IS NULL OR char_length(btrim(reject_member_reason)) BETWEEN 1 AND 300),
  reject_eligible boolean NULL,
  status text NOT NULL CHECK (status IN
    ('requested', 'processing', 'retryable_failed', 'manual_required', 'completed', 'dismissed', 'rejected', 'withdrawn')),
  refund_amount integer NOT NULL CHECK (refund_amount BETWEEN 1000 AND 10000000),
  provider_partial_cancel_amount integer NULL,
  console_result text NULL CHECK (console_result IS NULL OR console_result IN ('cancelled', 'not_cancelled')),
  console_checked_at timestamptz NULL,
  console_checked_by uuid NULL,
  provider_cancel_key text NULL UNIQUE,
  provider_cancelled_at timestamptz NULL,
  provider_cancel_succeeded_at timestamptz NULL,
  failure_code text NULL,
  retryable boolean NULL,
  last_attempt_at timestamptz NULL,
  external_method text NULL CHECK (external_method IS NULL OR external_method IN ('payapp_cancel_request', 'bank_transfer', 'provider_admin_cancel')),
  resolved_by uuid NULL,
  resolved_note text NULL CHECK (resolved_note IS NULL OR char_length(resolved_note) <= 1000),
  completed_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, request_key),
  CHECK (status NOT IN ('requested', 'rejected', 'withdrawn') OR origin = 'member_request'),
  CHECK (processed_by IS NULL OR origin = 'member_request'),
  CHECK ((processed_by IS NULL) = (processed_at IS NULL)),
  CHECK (origin <> 'member_request' OR deadline_at IS NOT NULL),
  CHECK ((status = 'withdrawn') = (withdrawn_at IS NOT NULL)),
  CHECK ((status = 'rejected') = (rejected_at IS NOT NULL)),
  CHECK (status <> 'rejected' OR (reject_member_reason IS NOT NULL AND reject_eligible IS NOT NULL AND resolved_by IS NOT NULL)),
  CHECK ((status = 'completed') = (completed_at IS NOT NULL)),
  CHECK (status <> 'completed' OR provider_cancel_succeeded_at IS NOT NULL OR external_method IS NOT NULL OR provider_cancel_key IS NOT NULL)
);
CREATE UNIQUE INDEX market_pass_refund_requests_one_open ON public.market_pass_refund_requests (grant_id)
  WHERE status IN ('requested', 'processing', 'retryable_failed', 'manual_required');
CREATE INDEX market_pass_refund_requests_order_idx ON public.market_pass_refund_requests (order_id, created_at);
CREATE INDEX market_pass_refund_requests_unconfirmed_cancel_idx ON public.market_pass_refund_requests (completed_at)
  WHERE status = 'completed' AND external_method IN ('payapp_cancel_request', 'provider_admin_cancel')
    AND provider_cancel_succeeded_at IS NULL;

-- ⑥ 만료 알림 중복 방지. user_id FK(→ profiles ON DELETE CASCADE)는 M4.
CREATE TABLE public.market_pass_reminders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  workspace_subject text NOT NULL,
  expires_at timestamptz NOT NULL,
  days_before integer NOT NULL CHECK (days_before BETWEEN 1 AND 365),
  site_claimed_at timestamptz NULL,
  site_sent_at timestamptz NULL,
  site_skipped boolean NOT NULL DEFAULT false,
  email_claimed_at timestamptz NULL,
  email_sent_at timestamptz NULL,
  email_attempts integer NOT NULL DEFAULT 0 CHECK (email_attempts >= 0),
  email_last_error text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, workspace_subject, expires_at, days_before)
);
CREATE INDEX market_pass_reminders_site_pending_idx ON public.market_pass_reminders (site_claimed_at)
  WHERE site_sent_at IS NULL AND NOT site_skipped;

-- 2. RLS·권한(정책 없음 — 회원·관리자 화면은 새 표를 직접 읽지 않는다. 쓰기는 SECURITY DEFINER 함수만, 계획 4-2 권한 문장) ---------------
ALTER TABLE public.market_pass_products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.market_pass_checkout_acks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.market_pass_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.market_pass_grants ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.market_pass_refund_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.market_pass_reminders ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.market_pass_products, public.market_pass_checkout_acks, public.market_pass_orders, public.market_pass_grants,
  public.market_pass_refund_requests, public.market_pass_reminders
  FROM PUBLIC, anon, authenticated, service_role;
-- 서비스 키는 읽기만(관리자 계정 삭제 사전 검사 blockingSources 가 orders·checkout_acks·refund_requests 를 센다 — 계획 4-2 7판)
GRANT SELECT ON TABLE public.market_pass_products, public.market_pass_checkout_acks, public.market_pass_orders, public.market_pass_grants,
  public.market_pass_refund_requests, public.market_pass_reminders
  TO service_role;

-- 3. 설정 2키(비밀값 없음 — 로그인 회원 누구나 읽는다. 쓰기는 M1 정책이 막고 함수만 고친다, 계획 4-5) -------------------------------
INSERT INTO public.system_settings (key, value, description) VALUES (
  'market_pass_policy',
  '{"version": 1, "dailyDownloadLimit": 30, "refundDays": 7, "reminderDaysBefore": [30, 7], "maxPriceWon": 300000, "allowedPaymentMethods": ["card"], "openToMembers": false, "emailEnabled": false}'::jsonb,
  '연간 회원권 정책(하루 상한·환불 일수·알림 일수·가격 상한·결제수단·공개·이메일). 바꾸는 길은 관리자 회원권 설정(save_market_pass_policy)뿐 — refundDays 는 스크립트+약관 개정.'
);
-- 회원 문구: 코드에 기본 문구 없음. 초안은 시행 스크립트(20270101_bundle32_content_draft.sql)가 넣는다(계획 12절).
INSERT INTO public.system_settings (key, value, description) VALUES (
  'market_pass_content',
  '{"version": 1}'::jsonb,
  '연간 회원권 회원 화면 문구. 바꾸는 길은 관리자 회원권 문구 편집(save_market_pass_content)뿐 — email.* 은 대표만.'
);

-- 4. 처음 상품 행(초안 데이터 — 이름·가격·기간·판매 여부는 관리자 화면에서 고친다. 판매는 둘 다 꺼진 채, 계획 4-2 ①·D4·D12) -----------
INSERT INTO public.market_pass_products (workspace_subject, subject_label, display_name, price, duration_days, sales_enabled, sort_order)
VALUES ('korean', '국어', '국어 연간 회원권', 300000, 365, false, 1),
       ('english', '영어', '영어 연간 회원권', 300000, 365, false, 2);
