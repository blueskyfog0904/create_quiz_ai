-- 30번 묶음 M1 되돌리기: 원천 분류 'coupon' 을 빼고 쿠폰 설정 쓰기 막기 정책 2개를 없앤다(supabase/migrations/20261230100000_coupon_existing_ddl_1.sql 의 반대, 계획 8-3).
-- 되돌리기 순서(계획 8-3): ① redeemEnabled=false → ② 코드를 30번 전으로 되돌려 배포·확인 → ③ M4 down → M3 down → M2 down → M1 down(이 파일, 맨 끝).
-- 쿠폰 원천이 하나라도 있으면 멈춘다(CHECK 를 되돌릴 수 없다 — 원장은 추가 전용). 시험 쿠폰을 한 번이라도 받으면 이 파일은 영구히 막힌다(계획 8-3).
-- 잠금: M1 과 같은 순서(원천 → 설정, ACCESS EXCLUSIVE) — 새벽에만, 10초 상한.
-- 바꾸기 전에 지금 제약·정책이 이 묶음이 만든 그대로인지 확인하고, 다르면 멈춘다(29번 down 관례).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '5s';
SET LOCAL transaction_timeout = '10s';

-- 0. 사전 확인(잠금 없이)
DO $precheck_coupon_existing_ddl_1_down$
DECLARE
  v_key text;
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.credit_sources'::regclass AND c.conname = 'credit_sources_source_category_check' AND c.contype = 'c')
     IS DISTINCT FROM 'CHECK ((source_category = ANY (ARRAY[''plan_purchase''::text, ''admin_grant''::text, ''system_refund''::text, ''bonus''::text, ''legacy_unknown''::text, ''coupon''::text])))' THEN
    RAISE EXCEPTION 'PRECHECK: credit_sources_source_category_check is not the bundle 30 M1 definition';
  END IF;
  FOREACH v_key IN ARRAY ARRAY['coupon_policy', 'coupon_content'] LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_policies p
       WHERE p.schemaname = 'public' AND p.tablename = 'system_settings' AND p.policyname = 'system_settings_' || v_key || '_no_client_write'
         AND p.permissive = 'RESTRICTIVE' AND p.cmd = 'UPDATE' AND p.roles = '{public}'::name[]
         AND p.qual = format('(key <> %L::text)', v_key) AND p.with_check = format('(key <> %L::text)', v_key)
    ) THEN
      RAISE EXCEPTION 'PRECHECK: policy system_settings_%_no_client_write is not the bundle 30 M1 definition', v_key;
    END IF;
  END LOOP;
  -- M2 down 이 먼저 돌았다: 쿠폰 표·설정 키 없음
  IF to_regclass('public.coupons') IS NOT NULL
     OR EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('coupon_policy', 'coupon_content')) THEN
    RAISE EXCEPTION 'PRECHECK: run M2 down (20261230101000) first';
  END IF;
  IF EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.source_category = 'coupon') THEN
    RAISE EXCEPTION 'COUPON_DOWN_BLOCKED_HAS_COUPON_SOURCES';
  END IF;
END;
$precheck_coupon_existing_ddl_1_down$;

-- 1. 잠금(원천 → 설정, M1 과 같은 순서)
LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.system_settings IN ACCESS EXCLUSIVE MODE;

-- 2. 잠근 뒤 다시 확인: 쿠폰 원천 0건
DO $recheck_coupon_existing_ddl_1_down$
BEGIN
  IF EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.source_category = 'coupon') THEN
    RAISE EXCEPTION 'COUPON_DOWN_BLOCKED_HAS_COUPON_SOURCES';
  END IF;
END;
$recheck_coupon_existing_ddl_1_down$;

-- 3. DDL
ALTER TABLE public.credit_sources
  DROP CONSTRAINT credit_sources_source_category_check,
  ADD CONSTRAINT credit_sources_source_category_check
    CHECK (source_category = ANY (ARRAY['plan_purchase', 'admin_grant', 'system_refund', 'bonus', 'legacy_unknown']));
DROP POLICY system_settings_coupon_policy_no_client_write ON public.system_settings;
DROP POLICY system_settings_coupon_content_no_client_write ON public.system_settings;

-- 4. 짧은 VERIFY
DO $verify_coupon_existing_ddl_1_down$
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.credit_sources'::regclass AND c.conname = 'credit_sources_source_category_check' AND c.contype = 'c' AND c.convalidated)
     IS DISTINCT FROM 'CHECK ((source_category = ANY (ARRAY[''plan_purchase''::text, ''admin_grant''::text, ''system_refund''::text, ''bonus''::text, ''legacy_unknown''::text])))' THEN
    RAISE EXCEPTION 'VERIFY: credit_sources_source_category_check';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_policies p
              WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
                AND p.policyname IN ('system_settings_coupon_policy_no_client_write', 'system_settings_coupon_content_no_client_write')) THEN
    RAISE EXCEPTION 'VERIFY: coupon setting policies still exist';
  END IF;
END;
$verify_coupon_existing_ddl_1_down$;
