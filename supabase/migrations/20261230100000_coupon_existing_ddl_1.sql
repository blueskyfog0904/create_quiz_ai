-- 30번 묶음 M1 [기존 표 DDL 1]: 쿠폰 원천 분류 값 추가 + 쿠폰 설정 키 쓰기 막기 정책(계획 docs/plan-bundle30-coupon.md 4-1·4-4·8-1).
-- 바꾸는 것(추가만 — 옛 코드·옛 함수 영향 없음):
--   1. credit_sources_source_category_check 에 'coupon' 을 더한다(이름 그대로, 기존 5개 값 그대로).
--   2. system_settings 의 RESTRICTIVE 정책 2개(쿠폰 설정 키 coupon_policy·coupon_content 를 화면 세션이 직접 고치지 못하게 — 기존 12개와 같은 꼴).
--      키 행은 M2 가 넣는다. 정책을 먼저 두어 키가 생기는 순간부터 막힌다.
-- 잠금(계획 8-1): 두 표에 ACCESS EXCLUSIVE 를 거래 끝까지 쥔다 — 그동안 원장·설정 읽기가 모두 기다린다.
--   그래서 이 파일은 두 LOCK 과 세 문장만 하고, 결제가 한가한 새벽(KST 01:00~03:00, pg_cron 시각을 비켜)에 짧게 돈다.
--   잠금 순서는 원천 → 설정으로 고정한다. 결제 취소 process_payapp_cancellation(e0f752c7…)·충전 환불 자격·거절이 원천 → 설정 순서라
--   그쪽이 교착 희생자가 되지 않게 한다(희생될 수 있는 쪽은 이 파일 자신, 또는 설정을 먼저 읽고 원천에 닿는 탈퇴·환불 기한 계산·관리자 지급 — 모두 다시 하면 된다).
--   운영 deadlock_timeout 1s < lock_timeout 2s. transaction_timeout 10s 로 사고가 나도 10초 안에 풀린다(운영 PG 17.11).
-- 파일 안 순서(계획 8-1): 시간 제한 → 사전 확인(잠금 없이) → LOCK → 잠근 뒤 바뀌면 안 되는 것만 다시 확인 → DDL → 짧은 VERIFY.
-- 되돌리기: supabase/rollback/20261230100000_coupon_existing_ddl_1_down.sql(쿠폰 원천이 하나라도 있으면 멈춘다).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다 — 계획 8-5 2).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '5s';
SET LOCAL transaction_timeout = '10s';

-- 0. 사전 확인(잠금 없이) ---------------------------------------------------------------------------------------
DO $precheck_coupon_existing_ddl_1$
DECLARE
  v_def text;
BEGIN
  -- 바꾸는 제약: 지금 정의가 정확히 5개 값(2026-12-02 운영)
  SELECT pg_get_constraintdef(c.oid) INTO v_def
    FROM pg_constraint c
   WHERE c.conrelid = 'public.credit_sources'::regclass AND c.conname = 'credit_sources_source_category_check' AND c.contype = 'c';
  IF v_def IS DISTINCT FROM 'CHECK ((source_category = ANY (ARRAY[''plan_purchase''::text, ''admin_grant''::text, ''system_refund''::text, ''bonus''::text, ''legacy_unknown''::text])))' THEN
    RAISE EXCEPTION 'PRECHECK: credit_sources_source_category_check changed (%)', v_def;
  END IF;
  -- 만들 정책 2개가 아직 없음
  IF EXISTS (SELECT 1 FROM pg_policies p
              WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
                AND p.policyname IN ('system_settings_coupon_policy_no_client_write', 'system_settings_coupon_content_no_client_write')) THEN
    RAISE EXCEPTION 'PRECHECK: coupon setting policies already exist';
  END IF;
  -- 본뜨는 기존 정책 꼴(RESTRICTIVE·UPDATE·public·USING = WITH CHECK)이 그대로 12개
  IF (SELECT count(*) FROM pg_policies p
       WHERE p.schemaname = 'public' AND p.tablename = 'system_settings' AND p.policyname LIKE 'system\_settings\_%\_no\_client\_write'
         AND p.permissive = 'RESTRICTIVE' AND p.cmd = 'UPDATE' AND p.roles = '{public}'::name[] AND p.qual = p.with_check) <> 12 THEN
    RAISE EXCEPTION 'PRECHECK: existing system_settings no_client_write policies changed';
  END IF;
  -- 다음 파일(M2) 전: 쿠폰 설정 키·쿠폰 표 없음
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('coupon_policy', 'coupon_content')) THEN
    RAISE EXCEPTION 'PRECHECK: coupon setting keys already exist';
  END IF;
  IF to_regclass('public.coupons') IS NOT NULL THEN
    RAISE EXCEPTION 'PRECHECK: coupon tables already exist (M2 applied?)';
  END IF;
END;
$precheck_coupon_existing_ddl_1$;

-- 1. 잠금(원천 → 설정, 계획 8-1 교착 분석) -------------------------------------------------------------------------
LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.system_settings IN ACCESS EXCLUSIVE MODE;

-- 2. 잠근 뒤 다시 확인(사전 확인과 LOCK 사이에 바뀌었을 수 있는 값만) ---------------------------------------------------
DO $recheck_coupon_existing_ddl_1$
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.credit_sources'::regclass AND c.conname = 'credit_sources_source_category_check' AND c.contype = 'c')
     IS DISTINCT FROM 'CHECK ((source_category = ANY (ARRAY[''plan_purchase''::text, ''admin_grant''::text, ''system_refund''::text, ''bonus''::text, ''legacy_unknown''::text])))' THEN
    RAISE EXCEPTION 'RECHECK: credit_sources_source_category_check changed';
  END IF;
  IF EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.source_category = 'coupon') THEN
    RAISE EXCEPTION 'RECHECK: coupon credit sources already exist';
  END IF;
END;
$recheck_coupon_existing_ddl_1$;

-- 3. DDL ---------------------------------------------------------------------------------------------------------
-- 3-1. 분류 CHECK(이미 ACCESS EXCLUSIVE 를 쥐었으므로 NOT VALID 로 나누지 않고 바로 — 운영 46행 검사는 밀리초)
ALTER TABLE public.credit_sources
  DROP CONSTRAINT credit_sources_source_category_check,
  ADD CONSTRAINT credit_sources_source_category_check
    CHECK (source_category = ANY (ARRAY['plan_purchase', 'admin_grant', 'system_refund', 'bonus', 'legacy_unknown', 'coupon']));

-- 3-2. 화면 세션 직접 쓰기 차단(대표 포함 — 바꾸는 길은 검사·작업 기록을 거치는 쿠폰 설정 함수뿐). 기존 12개 정책과 같은 꼴.
CREATE POLICY system_settings_coupon_policy_no_client_write
  ON public.system_settings
  AS RESTRICTIVE
  FOR UPDATE
  USING (key <> 'coupon_policy')
  WITH CHECK (key <> 'coupon_policy');

CREATE POLICY system_settings_coupon_content_no_client_write
  ON public.system_settings
  AS RESTRICTIVE
  FOR UPDATE
  USING (key <> 'coupon_content')
  WITH CHECK (key <> 'coupon_content');

-- 4. 짧은 VERIFY(이 파일이 바꾼 제약·정책만) ---------------------------------------------------------------------------
DO $verify_coupon_existing_ddl_1$
DECLARE
  v_key text;
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.credit_sources'::regclass AND c.conname = 'credit_sources_source_category_check' AND c.contype = 'c' AND c.convalidated)
     IS DISTINCT FROM 'CHECK ((source_category = ANY (ARRAY[''plan_purchase''::text, ''admin_grant''::text, ''system_refund''::text, ''bonus''::text, ''legacy_unknown''::text, ''coupon''::text])))' THEN
    RAISE EXCEPTION 'VERIFY: credit_sources_source_category_check';
  END IF;
  FOREACH v_key IN ARRAY ARRAY['coupon_policy', 'coupon_content'] LOOP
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
$verify_coupon_existing_ddl_1$;
