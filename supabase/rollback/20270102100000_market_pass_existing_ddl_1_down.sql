-- 32번 묶음 M1 되돌리기: market_items.pass_excluded·market_download_events.pass_grant_id 열을 없애고 CHECK 2개를 바탕 정의로, 설정 쓰기 막기 정책 2개를 없앤다
--   (supabase/migrations/20270102100000_market_pass_existing_ddl_1.sql 의 반대, 계획 docs/plan-bundle32-annual-pass.md 8판 13-3).
-- 되돌리기 순서(계획 13-3): … → M4 down → M3 down → M2 down → M1 down(이 파일, 맨 끝).
-- pass_file 기록이 하나라도 있으면 멈춘다(CHECK 를 되돌릴 수 없다 — PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS).
-- '회원권 제외'로 표시한 상품이 있으면 그 표시는 열과 함께 사라진다(NOTICE 로 수를 보인다 — 다시 적용하면 모두 포함으로 시작).
-- 잠금: M1 과 같은 순서(market_download_events → market_items → system_settings, ACCESS EXCLUSIVE) — 새벽에만, 10초 상한.
--   system_settings 를 먼저 읽고 뒤에 market_download_events 를 건드리는 탈퇴 anonymize_member·관리자 예외 환불 admin_exception_market_refund 와는
--   교착 희생이 생길 수 있다(이 파일 또는 그 거래 한 건 — 돈 문제 없음, 다시 하면 된다). 실행 전 탈퇴·관리자 예외 환불이 진행 중이 아닐 것.
-- 바꾸기 전에 지금 열·제약·정책이 이 묶음이 만든 그대로인지 확인하고, 다르면 멈춘다(남의 변경을 덮지 않음).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '5s';
SET LOCAL transaction_timeout = '10s';

-- 0. 사전 확인(잠금 없이)
DO $precheck_market_pass_existing_ddl_1_down$
DECLARE
  v_key text;
  v_excluded integer;
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_event_target_type_check' AND c.contype = 'c')
     IS DISTINCT FROM 'CHECK ((event_target_type = ANY (ARRAY[''legacy_asset''::text, ''subproduct_file''::text, ''pass_file''::text])))'
     OR (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
          WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_target_check' AND c.contype = 'c')
     IS DISTINCT FROM 'CHECK ((((event_target_type = ''legacy_asset''::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL) AND (pass_grant_id IS NULL)) OR ((event_target_type = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL) AND (pass_grant_id IS NULL)) OR ((event_target_type = ''pass_file''::text) AND (asset_kind = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (pass_grant_id IS NOT NULL) AND (order_id IS NULL) AND (entitlement_id IS NULL) AND (purchase_id IS NULL) AND (file_id IS NULL))))' THEN
    RAISE EXCEPTION 'PRECHECK: market_download_events checks are not the bundle 32 M1 definition';
  END IF;
  IF (SELECT count(*) FROM information_schema.columns c
       WHERE (c.table_schema, c.table_name, c.column_name, c.data_type) IN
             (('public', 'market_items', 'pass_excluded', 'boolean'), ('public', 'market_download_events', 'pass_grant_id', 'uuid'))) <> 2 THEN
    RAISE EXCEPTION 'PRECHECK: pass columns are not the bundle 32 M1 definition';
  END IF;
  FOREACH v_key IN ARRAY ARRAY['market_pass_policy', 'market_pass_content'] LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_policies p
       WHERE p.schemaname = 'public' AND p.tablename = 'system_settings' AND p.policyname = 'system_settings_' || v_key || '_no_client_write'
         AND p.permissive = 'RESTRICTIVE' AND p.cmd = 'UPDATE' AND p.roles = '{public}'::name[]
         AND p.qual = format('(key <> %L::text)', v_key) AND p.with_check = format('(key <> %L::text)', v_key)
    ) THEN
      RAISE EXCEPTION 'PRECHECK: policy system_settings_%_no_client_write is not the bundle 32 M1 definition', v_key;
    END IF;
  END LOOP;
  -- M2 down 이 먼저 돌았다: 회원권 표·설정 키 없음
  IF to_regclass('public.market_pass_grants') IS NOT NULL OR to_regclass('public.market_pass_products') IS NOT NULL
     OR EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content')) THEN
    RAISE EXCEPTION 'PRECHECK: run M2 down (20270102101000) first';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS';
  END IF;
  SELECT count(*)::integer INTO v_excluded FROM public.market_items i WHERE i.pass_excluded;
  RAISE NOTICE 'market_items.pass_excluded = true rows dropped with the column: %', v_excluded;
END;
$precheck_market_pass_existing_ddl_1_down$;

-- 1. 잠금(M1 과 같은 순서)
LOCK TABLE public.market_download_events IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.market_items IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.system_settings IN ACCESS EXCLUSIVE MODE;

-- 2. 잠근 뒤 다시 확인: pass_file 기록 0건
DO $recheck_market_pass_existing_ddl_1_down$
BEGIN
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS';
  END IF;
END;
$recheck_market_pass_existing_ddl_1_down$;

-- 3. DDL(CHECK 를 바탕으로 되돌린 뒤 열을 지운다 — 새 CHECK 가 pass_grant_id 를 참조하므로)
ALTER TABLE public.market_download_events
  DROP CONSTRAINT market_download_events_target_check,
  ADD CONSTRAINT market_download_events_target_check CHECK (
    (event_target_type = 'legacy_asset' AND file_id IS NOT NULL AND subproduct_file_id IS NULL)
 OR (event_target_type = 'subproduct_file' AND subproduct_file_id IS NOT NULL AND order_id IS NOT NULL AND entitlement_id IS NOT NULL));
ALTER TABLE public.market_download_events
  DROP CONSTRAINT market_download_events_event_target_type_check,
  ADD CONSTRAINT market_download_events_event_target_type_check
    CHECK (event_target_type = ANY (ARRAY['legacy_asset', 'subproduct_file']));
ALTER TABLE public.market_download_events DROP COLUMN pass_grant_id;
ALTER TABLE public.market_items DROP COLUMN pass_excluded;
DROP POLICY system_settings_market_pass_policy_no_client_write ON public.system_settings;
DROP POLICY system_settings_market_pass_content_no_client_write ON public.system_settings;

-- 4. 짧은 VERIFY(바탕 정의 그대로)
DO $verify_market_pass_existing_ddl_1_down$
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_event_target_type_check' AND c.contype = 'c' AND c.convalidated)
     IS DISTINCT FROM 'CHECK ((event_target_type = ANY (ARRAY[''legacy_asset''::text, ''subproduct_file''::text])))'
     OR (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
          WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_target_check' AND c.contype = 'c' AND c.convalidated)
     IS DISTINCT FROM 'CHECK ((((event_target_type = ''legacy_asset''::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL)) OR ((event_target_type = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL))))' THEN
    RAISE EXCEPTION 'VERIFY: market_download_events checks';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns c
              WHERE c.table_schema = 'public'
                AND ((c.table_name = 'market_items' AND c.column_name = 'pass_excluded')
                     OR (c.table_name = 'market_download_events' AND c.column_name = 'pass_grant_id')))
     OR EXISTS (SELECT 1 FROM pg_policies p
                 WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
                   AND p.policyname IN ('system_settings_market_pass_policy_no_client_write', 'system_settings_market_pass_content_no_client_write')) THEN
    RAISE EXCEPTION 'VERIFY: bundle 32 M1 objects still exist';
  END IF;
END;
$verify_market_pass_existing_ddl_1_down$;
