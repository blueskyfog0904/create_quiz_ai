
-- 18. VERIFY -----------------------------------------------------------------------------------------------------
DO $verify_market_pass_core$
DECLARE
  -- {서명, 지문, 'definer'|'invoker', 'service_role'|'internal'} — 새 함수 51개 + 재정의 2개(지문은 이 파일 글로 다시 잰 값과 같다)
  v_fn text[][] := ARRAY[
{{FN_ROWS}}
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
  IF array_length(v_fn, 1) <> {{FN_COUNT}} THEN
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
