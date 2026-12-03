-- 30번 묶음 M4 되돌리기: 쿠폰 수령 표 → 원천·회원 FK 2개를 없앤다(supabase/migrations/20261230103000_coupon_existing_ddl_2.sql 의 반대, 계획 8-3).
-- 되돌리기 순서(계획 8-3 — 23·28번 관례): ① redeemEnabled=false → ② 코드를 30번 전으로 되돌려 배포하고 운영에 나간 것을 확인 → ③ M4 down → M3 down → M2 down → M1 down.
-- 잠금: FK DROP 은 참조되는 표도 ACCESS EXCLUSIVE 로 잠근다 — 두 표의 읽기·쓰기가 모두 기다리므로 새벽에만, 10초 상한.
--   순서는 profiles → 원천(계획 8-1 교착 분석): 결제 반영·자료 구매·자료 환불 승인은 profiles FOR UPDATE 를 먼저 잡으므로, profiles 를 먼저 잠그면
--   그쪽은 아무것도 쥐지 않은 채 기다리기만 한다(반대 순서면 결제 반영이 'profiles 쥠 → 원천 대기' 로 교착 희생자가 된다).
-- 바꾸기 전에 지금 FK 가 이 묶음이 만든 그대로인지 확인하고, 다르면 멈춘다(남의 변경을 덮어쓰지 않게 — 29번 down 관례). 데이터 면에서는 언제든 안전(FK 만 없어짐).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례 — 다시 적용할 때 같은 거래에서 그 버전 행을 지운 뒤 넣는다).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '5s';
SET LOCAL transaction_timeout = '10s';

-- 0. 사전 확인(잠금 없이): 지금 FK 가 M4 가 만든 그대로
DO $precheck_coupon_existing_ddl_2_down$
BEGIN
  IF to_regclass('public.coupon_redemptions') IS NULL
     OR (SELECT string_agg(c.conname || ':' || r.relname || ':' || a.attname || ':' || c.confdeltype::text || ':' || c.convalidated::text,
                           ',' ORDER BY c.conname)
           FROM pg_constraint c
           JOIN pg_class r ON r.oid = c.confrelid
           JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
          WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
            AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass))
        IS DISTINCT FROM 'coupon_redemptions_credit_source_id_fkey:credit_sources:credit_source_id:n:true,'
                         || 'coupon_redemptions_user_id_fkey:profiles:user_id:n:true' THEN
    RAISE EXCEPTION 'PRECHECK: coupon_redemptions foreign keys are not the bundle 30 M4 definition';
  END IF;
END;
$precheck_coupon_existing_ddl_2_down$;

-- 1. 잠금(profiles → 원천)
LOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;

-- 2. 잠근 뒤 다시 확인
DO $recheck_coupon_existing_ddl_2_down$
BEGIN
  IF (SELECT count(*) FROM pg_constraint c
       WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
         AND c.conname IN ('coupon_redemptions_user_id_fkey', 'coupon_redemptions_credit_source_id_fkey')) <> 2 THEN
    RAISE EXCEPTION 'RECHECK: coupon_redemptions foreign keys changed';
  END IF;
END;
$recheck_coupon_existing_ddl_2_down$;

-- 3. DDL(profiles → 원천 순서)
ALTER TABLE public.coupon_redemptions DROP CONSTRAINT coupon_redemptions_user_id_fkey;
ALTER TABLE public.coupon_redemptions DROP CONSTRAINT coupon_redemptions_credit_source_id_fkey;

-- 4. 짧은 VERIFY
DO $verify_coupon_existing_ddl_2_down$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
                AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass)) THEN
    RAISE EXCEPTION 'VERIFY: coupon_redemptions foreign keys still exist';
  END IF;
END;
$verify_coupon_existing_ddl_2_down$;
