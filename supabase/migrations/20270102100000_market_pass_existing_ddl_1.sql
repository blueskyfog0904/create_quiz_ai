-- 32번 묶음 M1 [기존 표 DDL 1]: 연간 회원권이 기존 표에 더하는 것(계획 docs/plan-bundle32-annual-pass.md 8판 4-1·13-1).
-- 바꾸는 것(추가만 — 옛 코드·옛 함수 영향 없음):
--   1. market_items.pass_excluded boolean NOT NULL DEFAULT false — 상품별 '회원권 제외'(D5). 상수 기본값이라 표를 다시 쓰지 않는다(PG 11+).
--   2. market_download_events.pass_grant_id uuid NULL — 회원권 다운로드가 귀속된 기간 id. FK 는 새 표가 생긴 뒤 M4(20270102103000).
--   3. market_download_events 의 CHECK 2개 교체(이름 그대로): 기록 종류에 'pass_file' 추가, 대상 CHECK 에 pass_file 분기
--      (legacy_asset·subproduct_file 분기는 pass_grant_id IS NULL 을 더함 — 기존 76행은 NULL 이라 통과). asset_kind CHECK 는 그대로이고,
--      pass_file 분기는 asset_kind = 'subproduct_file' 을 함께 요구한다(회원권 기록은 서브상품 파일만).
--   4. system_settings 의 RESTRICTIVE 정책 2개(market_pass_policy·market_pass_content 를 화면 세션이 직접 고치지 못하게 — 기존 14개와 같은 꼴).
--      키 행은 M2 가 넣는다. 정책을 먼저 두어 키가 생기는 순간부터 막힌다.
-- 잠금(계획 13-1 잠금 표): 세 표에 ACCESS EXCLUSIVE 를 거래 끝까지 쥔다 — 그동안 상품 조회·다운로드 기록·설정 읽기가 모두 기다린다.
--   그래서 이 파일은 LOCK 세 개와 DDL 만 하고, 새벽(권장 02:30~03:25 KST — 대표 답 4차)에 짧게 돈다.
--   잠금 순서는 market_download_events → market_items → system_settings 로 고정한다(4판 고침): 지금 다운로드 기록 INSERT 는
--   market_download_events 에 ROW EXCLUSIVE 를 먼저 잡고 문장 끝 FK 검사(market_download_events_item_id_fkey → market_items)에서
--   market_items ROW SHARE 가 필요하다. 반대 순서면 이 파일과 기록 INSERT 가 서로 기다릴 수 있다. 결제 함수는 이 세 표를 이 순서와 반대로 쥐지 않는다.
--   다만 system_settings 를 먼저 읽고 뒤에 market_download_events 를 건드리는 거래는 이 순서와 반대다 — 탈퇴 anonymize_member(정책 설정을 읽은 뒤
--   다운로드 기록을 지움)와 관리자 예외 환불 admin_exception_market_refund(설정을 읽은 뒤 다운로드 기록을 봄). 이 둘이 이 파일과 겹치면 교착이 날 수
--   있고, 희생되는 쪽은 이 파일 자신이나 그 거래 한 건이다(돈 문제 없음 — 다시 하면 된다). 다운로드 한 건도 같다.
-- 적용 전 확인: 탈퇴 처리·관리자 예외 환불이 진행 중이 아닐 것(관리자 화면에서 작업 중인 사람이 없을 때), 권장 창 02:30~03:25 KST.
--   운영 deadlock_timeout 1s < lock_timeout 2s. transaction_timeout 10s 로 사고가 나도 10초 안에 풀린다(운영 PG 17.11).
-- 파일 안 순서(계획 13-1): 시간 제한 → 사전 확인(잠금 없이) → LOCK → 잠근 뒤 바뀌면 안 되는 것만 다시 확인 → DDL → 짧은 VERIFY.
-- 되돌리기: supabase/rollback/20270102100000_market_pass_existing_ddl_1_down.sql(pass_file 기록이 하나라도 있으면 멈춘다).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '5s';
SET LOCAL transaction_timeout = '10s';

-- 0. 사전 확인(잠금 없이) ---------------------------------------------------------------------------------------
DO $precheck_market_pass_existing_ddl_1$
DECLARE
  -- 바꾸는 제약: 지금 정의(2026-12-07 운영)
  v_con text[][] := ARRAY[
    ARRAY['market_download_events_event_target_type_check',
          'CHECK ((event_target_type = ANY (ARRAY[''legacy_asset''::text, ''subproduct_file''::text])))'],
    ARRAY['market_download_events_target_check',
          'CHECK ((((event_target_type = ''legacy_asset''::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL)) OR ((event_target_type = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL))))'],
    -- 그대로 두는 제약(바꾸지 않지만 새 기록 종류가 기대는 값)
    ARRAY['market_download_events_asset_kind_check',
          'CHECK ((asset_kind = ANY (ARRAY[''sample''::text, ''pdf''::text, ''hwp''::text, ''zip''::text, ''subproduct_file''::text])))'],
    ARRAY['market_download_events_workspace_subject_check',
          'CHECK ((workspace_subject = ANY (ARRAY[''english''::text, ''korean''::text])))']
  ];
  v_def text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_con, 1) LOOP
    SELECT pg_get_constraintdef(c.oid) INTO v_def
      FROM pg_constraint c
     WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = v_con[i][1] AND c.contype = 'c';
    IF v_def IS DISTINCT FROM v_con[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_con[i][1], v_def;
    END IF;
  END LOOP;
  -- 28번 첫 다운로드 트리거는 subproduct_file + order_id 에서만 돈다(pass_file 기록에 영향 없음 — 계획 4-1)
  IF COALESCE((SELECT strpos(pg_get_triggerdef(t.oid),
                 'AFTER INSERT ON public.market_download_events FOR EACH ROW WHEN (((new.event_target_type = ''subproduct_file''::text) AND (new.order_id IS NOT NULL)))')
                 FROM pg_trigger t
                WHERE t.tgrelid = 'public.market_download_events'::regclass AND t.tgname = 'trg_market_download_events_first_download' AND NOT t.tgisinternal), 0) = 0 THEN
    RAISE EXCEPTION 'PRECHECK: trg_market_download_events_first_download changed';
  END IF;
  -- 기록 표 → 상품 FK(잠금 순서의 근거). 정의 문자열은 search_path 에 따라 스키마 이름이 붙기도 해서 구조로 대조한다.
  IF NOT EXISTS (SELECT 1 FROM pg_constraint c
                  WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_item_id_fkey'
                    AND c.contype = 'f' AND c.confrelid = 'public.market_items'::regclass AND c.confdeltype = 'r') THEN
    RAISE EXCEPTION 'PRECHECK: market_download_events_item_id_fkey changed';
  END IF;
  -- 만들 열이 아직 없음
  IF EXISTS (SELECT 1 FROM information_schema.columns c
              WHERE c.table_schema = 'public'
                AND ((c.table_name = 'market_items' AND c.column_name = 'pass_excluded')
                     OR (c.table_name = 'market_download_events' AND c.column_name = 'pass_grant_id'))) THEN
    RAISE EXCEPTION 'PRECHECK: pass columns already exist';
  END IF;
  -- 만들 정책 2개가 아직 없음
  IF EXISTS (SELECT 1 FROM pg_policies p
              WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
                AND p.policyname IN ('system_settings_market_pass_policy_no_client_write', 'system_settings_market_pass_content_no_client_write')) THEN
    RAISE EXCEPTION 'PRECHECK: market pass setting policies already exist';
  END IF;
  -- 본뜨는 기존 정책 꼴(RESTRICTIVE·UPDATE·public·USING = WITH CHECK)이 그대로 14개(2026-12-07 운영)
  IF (SELECT count(*) FROM pg_policies p
       WHERE p.schemaname = 'public' AND p.tablename = 'system_settings' AND p.policyname LIKE 'system\_settings\_%\_no\_client\_write'
         AND p.permissive = 'RESTRICTIVE' AND p.cmd = 'UPDATE' AND p.roles = '{public}'::name[] AND p.qual = p.with_check) <> 14 THEN
    RAISE EXCEPTION 'PRECHECK: existing system_settings no_client_write policies changed';
  END IF;
  -- 다음 파일(M2) 전: 설정 키·새 표 없음, 이 묶음 이력 행 없음
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content')) THEN
    RAISE EXCEPTION 'PRECHECK: market pass setting keys already exist';
  END IF;
  IF to_regclass('public.market_pass_products') IS NOT NULL OR to_regclass('public.market_pass_grants') IS NOT NULL THEN
    RAISE EXCEPTION 'PRECHECK: market pass tables already exist (M2 applied?)';
  END IF;
  IF EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations m
              WHERE m.version IN ('20270102100000', '20270102101000', '20270102102000', '20270102103000', '20270102110000')) THEN
    RAISE EXCEPTION 'PRECHECK: bundle 32 migration versions already recorded';
  END IF;
END;
$precheck_market_pass_existing_ddl_1$;

-- 1. 잠금(market_download_events → market_items → system_settings, 계획 13-1 교착 분석) -------------------------------------
LOCK TABLE public.market_download_events IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.market_items IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.system_settings IN ACCESS EXCLUSIVE MODE;

-- 2. 잠근 뒤 다시 확인(사전 확인과 LOCK 사이에 바뀌었을 수 있는 값만) ---------------------------------------------------
DO $recheck_market_pass_existing_ddl_1$
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_target_check' AND c.contype = 'c')
     IS DISTINCT FROM 'CHECK ((((event_target_type = ''legacy_asset''::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL)) OR ((event_target_type = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL))))'
     OR (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
          WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_event_target_type_check' AND c.contype = 'c')
     IS DISTINCT FROM 'CHECK ((event_target_type = ANY (ARRAY[''legacy_asset''::text, ''subproduct_file''::text])))' THEN
    RAISE EXCEPTION 'RECHECK: market_download_events checks changed';
  END IF;
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content')) THEN
    RAISE EXCEPTION 'RECHECK: market pass setting keys already exist';
  END IF;
END;
$recheck_market_pass_existing_ddl_1$;

-- 3. DDL ---------------------------------------------------------------------------------------------------------
-- 3-1. 상품별 '회원권 제외'(D5) — 지금 자료는 모두 포함(false)
ALTER TABLE public.market_items ADD COLUMN pass_excluded boolean NOT NULL DEFAULT false;

-- 3-2. 다운로드 기록에 회원권 기간 id + 새 기록 종류(이미 ACCESS EXCLUSIVE 를 쥐었으므로 NOT VALID 로 나누지 않고 바로 — 76행 검사는 밀리초)
ALTER TABLE public.market_download_events ADD COLUMN pass_grant_id uuid NULL;
ALTER TABLE public.market_download_events
  DROP CONSTRAINT market_download_events_event_target_type_check,
  ADD CONSTRAINT market_download_events_event_target_type_check
    CHECK (event_target_type = ANY (ARRAY['legacy_asset', 'subproduct_file', 'pass_file']));
ALTER TABLE public.market_download_events
  DROP CONSTRAINT market_download_events_target_check,
  ADD CONSTRAINT market_download_events_target_check CHECK (
    (event_target_type = 'legacy_asset' AND file_id IS NOT NULL AND subproduct_file_id IS NULL AND pass_grant_id IS NULL)
 OR (event_target_type = 'subproduct_file' AND subproduct_file_id IS NOT NULL AND order_id IS NOT NULL AND entitlement_id IS NOT NULL AND pass_grant_id IS NULL)
 OR (event_target_type = 'pass_file' AND asset_kind = 'subproduct_file' AND subproduct_file_id IS NOT NULL AND pass_grant_id IS NOT NULL
     AND order_id IS NULL AND entitlement_id IS NULL AND purchase_id IS NULL AND file_id IS NULL));

-- 3-3. 화면 세션 직접 쓰기 차단(대표 포함 — 바꾸는 길은 검사·작업 기록을 거치는 회원권 설정 함수뿐). 기존 14개 정책과 같은 꼴.
CREATE POLICY system_settings_market_pass_policy_no_client_write
  ON public.system_settings
  AS RESTRICTIVE
  FOR UPDATE
  USING (key <> 'market_pass_policy')
  WITH CHECK (key <> 'market_pass_policy');

CREATE POLICY system_settings_market_pass_content_no_client_write
  ON public.system_settings
  AS RESTRICTIVE
  FOR UPDATE
  USING (key <> 'market_pass_content')
  WITH CHECK (key <> 'market_pass_content');

-- 4. 짧은 VERIFY(이 파일이 바꾼 열·제약·정책만) ---------------------------------------------------------------------
DO $verify_market_pass_existing_ddl_1$
DECLARE
  v_key text;
BEGIN
  IF (SELECT count(*) FROM information_schema.columns c
       WHERE (c.table_schema, c.table_name, c.column_name, c.data_type, c.is_nullable, COALESCE(c.column_default, '-')) IN
             (('public', 'market_items', 'pass_excluded', 'boolean', 'NO', 'false'),
              ('public', 'market_download_events', 'pass_grant_id', 'uuid', 'YES', '-'))) <> 2 THEN
    RAISE EXCEPTION 'VERIFY: pass columns';
  END IF;
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_event_target_type_check' AND c.contype = 'c' AND c.convalidated)
     IS DISTINCT FROM 'CHECK ((event_target_type = ANY (ARRAY[''legacy_asset''::text, ''subproduct_file''::text, ''pass_file''::text])))' THEN
    RAISE EXCEPTION 'VERIFY: market_download_events_event_target_type_check';
  END IF;
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_target_check' AND c.contype = 'c' AND c.convalidated)
     IS DISTINCT FROM 'CHECK ((((event_target_type = ''legacy_asset''::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL) AND (pass_grant_id IS NULL)) OR ((event_target_type = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL) AND (pass_grant_id IS NULL)) OR ((event_target_type = ''pass_file''::text) AND (asset_kind = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (pass_grant_id IS NOT NULL) AND (order_id IS NULL) AND (entitlement_id IS NULL) AND (purchase_id IS NULL) AND (file_id IS NULL))))' THEN
    RAISE EXCEPTION 'VERIFY: market_download_events_target_check';
  END IF;
  FOREACH v_key IN ARRAY ARRAY['market_pass_policy', 'market_pass_content'] LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_policies p
       WHERE p.schemaname = 'public' AND p.tablename = 'system_settings' AND p.policyname = 'system_settings_' || v_key || '_no_client_write'
         AND p.permissive = 'RESTRICTIVE' AND p.cmd = 'UPDATE' AND p.roles = '{public}'::name[]
         AND p.qual = format('(key <> %L::text)', v_key) AND p.with_check = format('(key <> %L::text)', v_key)
    ) THEN
      RAISE EXCEPTION 'VERIFY: policy system_settings_%_no_client_write', v_key;
    END IF;
  END LOOP;
END;
$verify_market_pass_existing_ddl_1$;
