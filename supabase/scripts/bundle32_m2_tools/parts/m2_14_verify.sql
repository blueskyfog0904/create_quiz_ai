
-- 18. VERIFY -----------------------------------------------------------------------------------------------------
DO $verify_market_pass_core$
DECLARE
  -- {서명, 지문, 'definer'|'invoker', 'service_role'|'internal'} — 새 함수 51개 + 재정의 2개(지문은 이 파일 글로 다시 잰 값과 같다)
  v_fn text[][] := ARRAY[
    ARRAY['public.admin_event_on_market_pass_refund_requested()', '926c00654493f591ec5482b62fd624af', 'definer', 'internal'],
    ARRAY['public.admin_event_on_market_pass_refund_withdrawn()', '67ea1f2127d85fd6170e88eeecde24ac', 'definer', 'internal'],
    ARRAY['public.admin_refund_market_pass(uuid,uuid,text,jsonb)', 'a2cc15fe68952af8c648e040e95bf089', 'definer', 'service_role'],
    ARRAY['public.admin_revoke_market_pass(uuid,uuid,text,jsonb)', '48aab9b2d9f97b2f7bb18328f659d1bb', 'definer', 'service_role'],
    ARRAY['public.apply_market_pass_feedback(text,text,text,text,integer,integer,integer,integer,timestamp with time zone,timestamp with time zone)', '6ae1d1c81b8e51410cc3db70057d0723', 'definer', 'service_role'],
    ARRAY['public.begin_market_pass_payapp_request(uuid)', '51b0bcb793f3a901cdd59342e4596fd9', 'definer', 'service_role'],
    ARRAY['public.build_market_pass_checkout_notice(uuid)', 'f5dfe9bc73ec7373a52ec1cb996d9722', 'definer', 'service_role'],
    ARRAY['public.claim_market_pass_reconciliation_batch(integer)', '7b4a4fb71badd375ded5468fdd61ca11', 'definer', 'service_role'],
    ARRAY['public.claim_market_pass_reminders(integer)', '4563042fe7f54fcc713381fd3bff2780', 'definer', 'service_role'],
    ARRAY['public.close_withdrawn_member_market_pass_order(uuid,uuid,text,text,text)', 'cb48e7220738dffd459f7b2728161609', 'definer', 'service_role'],
    ARRAY['public.complete_manual_market_pass_refund(uuid,uuid,text,integer,text,text)', '449ab9ffd95d1ddb17fc138e4a11fabe', 'definer', 'service_role'],
    ARRAY['public.confirm_market_pass_cancel_request(uuid,uuid,text,jsonb)', '908dec6ea44d144f63e9049097167cb4', 'definer', 'service_role'],
    ARRAY['public.fail_market_pass_payapp_request(uuid,text)', 'f6900863e7ed6937df6d9fa06512b5f7', 'definer', 'service_role'],
    ARRAY['public.fail_market_pass_refund(uuid,text,boolean)', 'da49cca61ce818fdcc058e97617fd92d', 'definer', 'service_role'],
    ARRAY['public.finalize_market_pass_refund(uuid,text,timestamp with time zone,text)', 'fbf2c5192776102e64b0712162563330', 'definer', 'service_role'],
    ARRAY['public.get_market_pass_catalog()', '893c4448cd161c7618ae144a682f428c', 'definer', 'service_role'],
    ARRAY['public.get_market_pass_refund_eligibility(uuid,timestamp with time zone,uuid)', 'eae77a182b5fc9f74a1bc23754206882', 'invoker', 'internal'],
    ARRAY['public.get_market_pass_status(uuid)', '14dc32c3b4ceefc53c5a8d6e8e4cea98', 'definer', 'service_role'],
    ARRAY['public.guard_market_pass_append_only()', '279b39b4d606f299d43989e49a551b28', 'invoker', 'internal'],
    ARRAY['public.guard_market_pass_grant_mutation()', 'fec659868210ec74a78220a00e35d8f9', 'invoker', 'internal'],
    ARRAY['public.guard_market_pass_order_mutation()', 'c4b1a02460f4bc1d177f4f14a6bc3a8b', 'invoker', 'internal'],
    ARRAY['public.guard_market_pass_product_mutation()', '6e5049cb2bbc4e4bf1a17ff73e95c989', 'invoker', 'internal'],
    ARRAY['public.guard_market_pass_refund_request_mutation()', '7a86ef25182837387aec8633ea043bcb', 'invoker', 'internal'],
    ARRAY['public.mark_market_pass_order_terminal(uuid,text,text,text)', 'a42814a285bba9de42d3f2cd806d531b', 'definer', 'service_role'],
    ARRAY['public.mark_market_pass_reminder(uuid,text,boolean,text)', 'b9c6011ddfeede917914477ac183c354', 'definer', 'service_role'],
    ARRAY['public.market_pass_actor_allowed(uuid,text)', '42dadbe6931e0da4af9545efd82643a4', 'invoker', 'internal'],
    ARRAY['public.market_pass_content_valid(jsonb)', 'f704fa5bd9b3650e51fb88fe788a0590', 'invoker', 'internal'],
    ARRAY['public.market_pass_fulfill_order_internal(uuid)', 'f71a47c35e72e3eebc1a4e9d0802359e', 'invoker', 'internal'],
    ARRAY['public.market_pass_policy_valid(jsonb)', '50f980e7673abe547a4979eb57c3202a', 'invoker', 'internal'],
    ARRAY['public.market_pass_policy_value()', '2365a578ae56bcc878ad39e0e360f473', 'invoker', 'internal'],
    ARRAY['public.market_pass_rechain(uuid,text)', '6eecb21ccdbc3de5bb209f5ebc607191', 'invoker', 'internal'],
    ARRAY['public.market_pass_record_alert(text,text,text,jsonb)', 'f8e8f8a32b67ebc6131eed2ad58e34b9', 'invoker', 'internal'],
    ARRAY['public.market_pass_refund_deadline(uuid)', '42c2838b8d23edea4e9cec5ecb32a63d', 'invoker', 'internal'],
    ARRAY['public.market_pass_resolve_order_alerts(uuid,text[],text[])', 'f5f8e72fe0521f54385b1be55e9d3aae', 'invoker', 'internal'],
    ARRAY['public.prepare_market_pass_order(uuid,uuid,uuid,uuid,text,integer,text,text,text,integer)', 'ce805124a7c2de5e0956e94a50d52661', 'definer', 'service_role'],
    ARRAY['public.process_market_pass_cancellation(uuid)', '0b1c99eea5768874601fa1f6245cbc2c', 'definer', 'service_role'],
    ARRAY['public.record_market_pass_checkout_ack(uuid,uuid,uuid,text,text)', 'e33b8b1021d7c0bc6826e7e0854a572d', 'definer', 'service_role'],
    ARRAY['public.record_market_pass_refund_provider_cancel(uuid,text,timestamp with time zone)', '142ea92cfddf2474814cb165981618fb', 'definer', 'service_role'],
    ARRAY['public.reject_market_pass_refund_request(uuid,uuid,text,text,boolean,boolean,jsonb)', '7fe0a35b746f6775cbb7bfaae97bd2c0', 'definer', 'service_role'],
    ARRAY['public.release_market_pass_hold(uuid,uuid,text,jsonb)', '509caa181ff143829c93ae391c962f5d', 'definer', 'service_role'],
    ARRAY['public.request_market_pass_refund(uuid,uuid,uuid)', 'd6a81ce41640f916742e2dd6ffd17b7e', 'definer', 'service_role'],
    ARRAY['public.requeue_stuck_market_pass_refund(uuid)', '14e8065dbadd7f56b839586e9543a97c', 'definer', 'service_role'],
    ARRAY['public.reserve_market_pass_download(uuid,uuid,uuid,text,text)', 'bfb4af3fdd192578d92d47298601a13a', 'definer', 'service_role'],
    ARRAY['public.resolve_market_pass_order_review(uuid,uuid,text,text,text,timestamp with time zone,text,text,jsonb)', '47fddc59a3c08472a78d554ade629108', 'definer', 'service_role'],
    ARRAY['public.retry_market_pass_fulfillment(uuid)', '715ff304d8d0cd818c58ff591e441afd', 'definer', 'service_role'],
    ARRAY['public.retry_market_pass_refund(uuid,uuid)', 'd15170b77dcbd107178a775a7c621d14', 'definer', 'service_role'],
    ARRAY['public.save_market_pass_content(uuid,integer,jsonb,jsonb)', '66c126f69fa98e15bd81bd3c585c1c8f', 'definer', 'service_role'],
    ARRAY['public.save_market_pass_policy(uuid,integer,jsonb,text,jsonb,boolean)', '1114fd792768582efe37506da3b5a177', 'definer', 'service_role'],
    ARRAY['public.save_market_pass_product(uuid,uuid,integer,jsonb,text,jsonb)', 'e5844bf7da97618793e28388a3b611f2', 'definer', 'service_role'],
    ARRAY['public.store_market_pass_payapp_request(uuid,text,text)', '2ed30b4788c8138cf462882a993cc610', 'definer', 'service_role'],
    ARRAY['public.withdraw_market_pass_refund_request(uuid,uuid)', '79efa01227e27bb94d2e541530f5bdbd', 'definer', 'service_role'],
    ARRAY['public.member_notification_texts_problem(jsonb)', '10b1a8055ca3a4124242386e50a851c4', 'invoker', 'internal'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', '80690faa489e0986ba6e53754b74d3f6', 'definer', 'service_role']
  ];
  v_table text[] := ARRAY['market_pass_products', 'market_pass_checkout_acks', 'market_pass_orders', 'market_pass_grants',
    'market_pass_refund_requests', 'market_pass_reminders'];
  -- 트리거 전체 정의(WHEN 절 포함). 함수 이름은 search_path 에 따라 public. 이 붙기도 해서 비교 전에 뗀다.
  v_trigger text[][] := ARRAY[
    ARRAY['public.market_pass_products', 'market_pass_products_guard',
          'CREATE TRIGGER market_pass_products_guard BEFORE DELETE OR UPDATE ON public.market_pass_products FOR EACH ROW EXECUTE FUNCTION guard_market_pass_product_mutation()'],
    ARRAY['public.market_pass_checkout_acks', 'market_pass_checkout_acks_append_only',
          'CREATE TRIGGER market_pass_checkout_acks_append_only BEFORE DELETE OR UPDATE ON public.market_pass_checkout_acks FOR EACH ROW EXECUTE FUNCTION guard_market_pass_append_only()'],
    ARRAY['public.market_pass_orders', 'market_pass_orders_guard',
          'CREATE TRIGGER market_pass_orders_guard BEFORE INSERT OR DELETE OR UPDATE ON public.market_pass_orders FOR EACH ROW EXECUTE FUNCTION guard_market_pass_order_mutation()'],
    ARRAY['public.market_pass_grants', 'market_pass_grants_guard',
          'CREATE TRIGGER market_pass_grants_guard BEFORE INSERT OR UPDATE ON public.market_pass_grants FOR EACH ROW EXECUTE FUNCTION guard_market_pass_grant_mutation()'],
    ARRAY['public.market_pass_refund_requests', 'market_pass_refund_requests_guard',
          'CREATE TRIGGER market_pass_refund_requests_guard BEFORE INSERT OR DELETE OR UPDATE ON public.market_pass_refund_requests FOR EACH ROW EXECUTE FUNCTION guard_market_pass_refund_request_mutation()'],
    ARRAY['public.market_pass_refund_requests', 'admin_event_on_market_pass_refund_requested',
          'CREATE TRIGGER admin_event_on_market_pass_refund_requested AFTER INSERT ON public.market_pass_refund_requests FOR EACH ROW WHEN ((new.origin = ''member_request''::text)) EXECUTE FUNCTION admin_event_on_market_pass_refund_requested()'],
    ARRAY['public.market_pass_refund_requests', 'admin_event_on_market_pass_refund_withdrawn',
          'CREATE TRIGGER admin_event_on_market_pass_refund_withdrawn AFTER UPDATE ON public.market_pass_refund_requests FOR EACH ROW WHEN (((old.status = ''requested''::text) AND (new.status = ''withdrawn''::text))) EXECUTE FUNCTION admin_event_on_market_pass_refund_withdrawn()']
  ];
  v_name text;
  v_expected text;
  v_proc record;
  i integer;
BEGIN
  IF array_length(v_fn, 1) <> 53 THEN
    RAISE EXCEPTION 'VERIFY: function list size';
  END IF;
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    SELECT p.prosecdef, p.proconfig::text AS config, p.proacl::text AS acl, md5(pg_get_functiondef(p.oid)) AS md5
      INTO v_proc
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'VERIFY: % missing', v_fn[i][1];
    END IF;
    IF v_proc.md5 IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % md5 (%)', v_fn[i][1], v_proc.md5;
    END IF;
    IF v_proc.prosecdef IS DISTINCT FROM (v_fn[i][3] = 'definer') OR v_proc.config IS DISTINCT FROM '{"search_path=public, pg_temp"}' THEN
      RAISE EXCEPTION 'VERIFY: % security/search_path', v_fn[i][1];
    END IF;
    -- PUBLIC·anon·authenticated 에 EXECUTE 없음(새 함수 중 authenticated 예외는 M3 의 get_my_market_pass_payments 하나뿐)
    v_expected := CASE v_fn[i][4] WHEN 'service_role' THEN '{postgres=X/postgres,service_role=X/postgres}' ELSE '{postgres=X/postgres}' END;
    IF v_proc.acl IS DISTINCT FROM v_expected THEN
      RAISE EXCEPTION 'VERIFY: % ACL (%)', v_fn[i][1], v_proc.acl;
    END IF;
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
          AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'VERIFY: % has overloads', v_fn[i][1];
    END IF;
  END LOOP;
  -- 성질: 판정 함수는 VOLATILE(3-6 — STABLE 이면 기다리던 다운로드 기록을 놓친다), 재정의 두 함수는 바탕과 같음(13-2 7판)
  IF (SELECT p.provolatile FROM pg_proc p WHERE p.oid = 'public.get_market_pass_refund_eligibility(uuid,timestamp with time zone,uuid)'::regprocedure) <> 'v'
     OR (SELECT p.provolatile FROM pg_proc p WHERE p.oid = 'public.member_notification_texts_problem(jsonb)'::regprocedure) <> 'i'
     OR (SELECT p.provolatile FROM pg_proc p WHERE p.oid = 'public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure) <> 'v' THEN
    RAISE EXCEPTION 'VERIFY: function volatility';
  END IF;
  -- 새 표: RLS 켬·정책 없음·ACL(서비스 키는 읽기만 — anon·authenticated 없음, 예외 없음)
  FOREACH v_name IN ARRAY v_table LOOP
    IF NOT (SELECT c.relrowsecurity FROM pg_class c WHERE c.oid = ('public.' || v_name)::regclass)
       OR EXISTS (SELECT 1 FROM pg_policies p WHERE p.schemaname = 'public' AND p.tablename = v_name)
       OR (SELECT c.relacl::text FROM pg_class c WHERE c.oid = ('public.' || v_name)::regclass) IS DISTINCT FROM '{postgres=arwdDxtm/postgres,service_role=r/postgres}' THEN
      RAISE EXCEPTION 'VERIFY: table % RLS/ACL', v_name;
    END IF;
  END LOOP;
  -- 트리거
  FOR i IN 1 .. array_length(v_trigger, 1) LOOP
    IF (SELECT replace(pg_get_triggerdef(t.oid), 'EXECUTE FUNCTION public.', 'EXECUTE FUNCTION ') FROM pg_trigger t
         WHERE t.tgrelid = v_trigger[i][1]::regclass AND t.tgname = v_trigger[i][2] AND NOT t.tgisinternal) IS DISTINCT FROM v_trigger[i][3] THEN
      RAISE EXCEPTION 'VERIFY: trigger %', v_trigger[i][2];
    END IF;
  END LOOP;
  IF (SELECT count(*) FROM pg_trigger t
       WHERE NOT t.tgisinternal AND t.tgrelid = ANY (SELECT ('public.' || x)::regclass FROM unnest(v_table) x)) <> array_length(v_trigger, 1) THEN
    RAISE EXCEPTION 'VERIFY: unexpected triggers on market pass tables';
  END IF;
  -- 새 표에서 기존 표로 가는 FK 는 M2 에 없다(profiles·market_download_events FK 는 M4)
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.contype = 'f' AND c.conrelid = ANY (SELECT ('public.' || x)::regclass FROM unnest(v_table) x)
                AND c.confrelid NOT IN (SELECT ('public.' || x)::regclass FROM unnest(v_table) x))
     OR EXISTS (SELECT 1 FROM pg_constraint c WHERE c.contype = 'f' AND c.conrelid = 'public.market_download_events'::regclass
                  AND c.confrelid = ANY (SELECT ('public.' || x)::regclass FROM unnest(v_table) x)) THEN
    RAISE EXCEPTION 'VERIFY: foreign key between market pass tables and existing tables';
  END IF;
  -- 열린 환불 작업 유일 인덱스(열린 상태 집합 정본 — 4-2 ④)
  IF pg_get_indexdef('public.market_pass_refund_requests_one_open'::regclass)
     IS DISTINCT FROM 'CREATE UNIQUE INDEX market_pass_refund_requests_one_open ON public.market_pass_refund_requests USING btree (grant_id) WHERE (status = ANY (ARRAY[''requested''::text, ''processing''::text, ''retryable_failed''::text, ''manual_required''::text]))' THEN
    RAISE EXCEPTION 'VERIFY: one open refund request index';
  END IF;
  -- 설정 2키: 정책 검사 통과·공개 꺼짐·메일 꺼짐, 문구는 version 만
  IF (public.market_pass_policy_value() ->> 'openToMembers') IS DISTINCT FROM 'false'
     OR (public.market_pass_policy_value() ->> 'emailEnabled') IS DISTINCT FROM 'false'
     OR (SELECT s.value FROM public.system_settings s WHERE s.key = 'market_pass_content') IS DISTINCT FROM '{"version": 1}'::jsonb
     OR public.market_pass_content_valid((SELECT s.value FROM public.system_settings s WHERE s.key = 'market_pass_content')) IS NOT NULL THEN
    RAISE EXCEPTION 'VERIFY: market pass settings';
  END IF;
  -- 상품 2행: 국어·영어 판매 꺼짐
  IF (SELECT string_agg(p.workspace_subject || ':' || p.price || ':' || p.duration_days || ':' || p.sales_enabled::text, ',' ORDER BY p.sort_order)
        FROM public.market_pass_products p) IS DISTINCT FROM 'korean:300000:365:false,english:300000:365:false' THEN
    RAISE EXCEPTION 'VERIFY: market pass products';
  END IF;
  -- 권한 이름 26개(바탕 24 + passes.* 2)
  IF array_length(regexp_split_to_array(substring(pg_get_functiondef('public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure)
        FROM 'ANY \(ARRAY\[(.*?)\]::text\[\]\)'), ','), 1) <> 26 THEN
    RAISE EXCEPTION 'VERIFY: permission list';
  END IF;
  -- 지금 회원 알림 문구 값이 새 검사로도 그대로 통과(종류를 더했을 뿐 — 값은 시행 스크립트 전이라 회원권 종류 없음)
  IF current_setting('market_pass.m2_notification_texts_ok', true) = 'on'
     AND public.member_notification_texts_problem((SELECT s.value FROM public.system_settings s WHERE s.key = 'member_notification_texts')) IS NOT NULL THEN
    RAISE EXCEPTION 'VERIFY: member_notification_texts no longer passes';
  END IF;
END;
$verify_market_pass_core$;
