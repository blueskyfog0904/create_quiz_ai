-- 30번 묶음 M4 [기존 표 DDL 2]: 쿠폰 수령 표 → 원천·회원 FK 2개(ON DELETE SET NULL)(계획 docs/plan-bundle30-coupon.md 4-2 ⑤·⑧·8-1).
-- 왜 SET NULL 인가: 비결제 회원 익명화(anonymize_member)는 원천을 DELETE 하고, 완전 삭제는 profiles 를 DELETE 해 원천이 CASCADE 로 지워진다.
--   RESTRICT 면 탈퇴가 실패한다. 수령 행은 남겨 쿠폰 사용 수·총량 셈을 지킨다(수령 표 보호 트리거가 값 → NULL 변경만 허용 — M2).
-- profiles·credit_sources 를 참조하는 새 FK 는 이 두 개뿐이다(계약 시험 ⑧).
-- 잠금(계획 8-1): FK 추가는 참조되는 표에 SHARE ROW EXCLUSIVE 를 걸고 거래 끝까지 쥔다 — 그동안 두 표의 INSERT·UPDATE·DELETE(차감·결제 반영·자료 환불·
--   로그인 시 프로필 갱신)가 기다린다(읽기·FOR UPDATE 는 된다). 그래서 새벽에 짧게(빈 표라 검사는 밀리초) 돈다.
--   순서는 원천 → profiles 로 고정한다. 두 표를 모두 쓰는 운영 함수는 전부 원천을 먼저 쓰고 profiles 를 나중에 쓴다(payapp_fulfill_order_internal·
--   grant_admin_credits·consume_credits·refund_credits·market_refund_settle·anonymize_member 등 — 2026-12-02 원문 위치 조회). 반대 순서면 결제 반영이
--   'profiles FOR UPDATE → 원천 INSERT → profiles UPDATE 대기(먼저 기다림)' 로 교착 희생자가 된다. 희생될 수 있는 쪽은 profiles 를 먼저 지우는
--   완전 삭제(관리자 탈퇴 처리 — 다시 하면 된다)뿐이다.
-- 파일 안 순서(계획 8-1): 시간 제한 → 사전 확인(잠금 없이) → LOCK → 잠근 뒤 고아 참조 다시 확인 → DDL → 짧은 VERIFY.
-- 되돌리기: supabase/rollback/20261230103000_coupon_existing_ddl_2_down.sql(두 표의 읽기까지 막으므로 새벽에만).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다 — 계획 8-5 2).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '5s';
SET LOCAL transaction_timeout = '10s';

-- 0. 사전 확인(잠금 없이) ---------------------------------------------------------------------------------------
DO $precheck_coupon_existing_ddl_2$
BEGIN
  -- 앞 파일(M2·M3) 적용됨
  IF to_regclass('public.coupon_redemptions') IS NULL
     OR to_regprocedure('public.credit_source_origin_category(uuid)') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: M2/M3 (20261230101000·20261230102000) not applied';
  END IF;
  -- 이 파일 미적용: 수령 표에서 기존 표로 가는 FK 가 없음
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
                AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass)) THEN
    RAISE EXCEPTION 'PRECHECK: coupon_redemptions foreign keys already exist';
  END IF;
  -- 참조할 열이 각 표의 기본 키
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c WHERE c.conrelid = 'public.credit_sources'::regclass AND c.contype = 'p') IS DISTINCT FROM 'PRIMARY KEY (id)'
     OR (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c WHERE c.conrelid = 'public.profiles'::regclass AND c.contype = 'p') IS DISTINCT FROM 'PRIMARY KEY (id)' THEN
    RAISE EXCEPTION 'PRECHECK: primary keys changed';
  END IF;
  -- FK 의 SET NULL 을 수령 표 보호 트리거가 받아 준다(M2)
  IF NOT EXISTS (SELECT 1 FROM pg_trigger t WHERE t.tgrelid = 'public.coupon_redemptions'::regclass AND t.tgname = 'coupon_redemptions_guard' AND NOT t.tgisinternal) THEN
    RAISE EXCEPTION 'PRECHECK: coupon_redemptions guard trigger missing';
  END IF;
END;
$precheck_coupon_existing_ddl_2$;

-- 1. 잠금(원천 → profiles, 계획 8-1 교착 분석) ---------------------------------------------------------------------
LOCK TABLE public.credit_sources IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.profiles IN SHARE ROW EXCLUSIVE MODE;

-- 2. 잠근 뒤 다시 확인: 고아 참조 0건(redeemEnabled=false 라 보통 수령 행 자체가 없다) -------------------------------------------
DO $recheck_coupon_existing_ddl_2$
BEGIN
  IF EXISTS (SELECT 1 FROM public.coupon_redemptions r
              WHERE r.credit_source_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.id = r.credit_source_id))
     OR EXISTS (SELECT 1 FROM public.coupon_redemptions r
                 WHERE r.user_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = r.user_id)) THEN
    RAISE EXCEPTION 'RECHECK: coupon_redemptions has orphan references';
  END IF;
END;
$recheck_coupon_existing_ddl_2$;

-- 3. DDL(원천 → profiles 순서) ------------------------------------------------------------------------------------
ALTER TABLE public.coupon_redemptions
  ADD CONSTRAINT coupon_redemptions_credit_source_id_fkey FOREIGN KEY (credit_source_id) REFERENCES public.credit_sources(id) ON DELETE SET NULL;
ALTER TABLE public.coupon_redemptions
  ADD CONSTRAINT coupon_redemptions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE SET NULL;

-- 4. 짧은 VERIFY(이 파일이 만든 FK 만) ------------------------------------------------------------------------------
DO $verify_coupon_existing_ddl_2$
BEGIN
  -- 정의 문자열은 search_path 에 따라 스키마 이름이 붙기도 해서 구조(이름·참조 표·열·ON DELETE)로 대조한다
  IF (SELECT string_agg(c.conname || ':' || r.relname || ':' || a.attname || ':' || c.confdeltype::text || ':' || c.convalidated::text,
                        ',' ORDER BY c.conname)
        FROM pg_constraint c
        JOIN pg_class r ON r.oid = c.confrelid
        JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
       WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
         AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass))
     IS DISTINCT FROM 'coupon_redemptions_credit_source_id_fkey:credit_sources:credit_source_id:n:true,'
                      || 'coupon_redemptions_user_id_fkey:profiles:user_id:n:true' THEN
    RAISE EXCEPTION 'VERIFY: coupon_redemptions foreign keys';
  END IF;
END;
$verify_coupon_existing_ddl_2$;
