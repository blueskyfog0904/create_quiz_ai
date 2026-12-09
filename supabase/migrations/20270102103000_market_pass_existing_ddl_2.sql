-- 32번 묶음 M4 [기존 표 DDL 2]: 다운로드 기록 → 회원권 기간 FK·인덱스 2개, 새 표 5개 → profiles FK(계획 docs/plan-bundle32-annual-pass.md 8판 4-3·13-1).
-- 만드는 것:
--   market_download_events_pass_grant_id_fkey(pass_grant_id → market_pass_grants ON DELETE CASCADE — SET NULL 이면 pass_file CHECK 에 걸린다.
--     기간 행은 회원 완전 삭제 CASCADE 때만 지워지고 그때 기록도 user_id CASCADE 로 함께 지워진다).
--   idx_market_download_events_pass_grant(환불 판정 '그 기간 0건'), idx_market_download_events_pass_user_created(하루 상한 — 과목마다 서로 다른 자료 수).
--   새 표 5개의 profiles FK(M2 거래 내내 profiles 를 잠그지 않게 여기로 옮김 — 계획 4-3):
--     orders RESTRICT(결제 기록 보존) · grants CASCADE · refund_requests RESTRICT · checkout_acks RESTRICT(결제 증빙) · reminders CASCADE.
-- 잠금(계획 13-1 잠금 표): FK 추가는 참조하는 표·참조되는 표에 SHARE ROW EXCLUSIVE 를, CREATE INDEX 는 SHARE 를 거래 끝까지 쥔다 —
--   그동안 다운로드 기록 INSERT·profiles 쓰기(충전 지급의 UPDATE profiles·가입·자료 구매)가 기다린다(읽기는 된다). 그래서 새벽에 짧게 돈다.
--   잠금 순서는 market_download_events → profiles → 새 표(4판 고침): 탈퇴 anonymize_member 의 비결제 분기가 다운로드 기록을 먼저 지우고
--   (20261126100000_member_withdrawal.sql DELETE FROM public.market_download_events) 뒤에 profiles 를 고친다(UPDATE — 이 파일의 SHARE ROW EXCLUSIVE 와 충돌).
--   다운로드 기록 INSERT 는 profiles 에 행 잠금(KEY SHARE)만 잡고, 충전 지급은 profiles 를 쥔 채 다운로드 기록을 쓰지 않는다.
--   반대 순서로 도는 거래도 있다: profiles 행 삭제의 CASCADE(완전 삭제·auth.admin.deleteUser·미인증 계정 정리 cron 03:40 KST —
--   20270101100000_unconfirmed_signup_cleanup)는 profiles 를 먼저 잡고 CASCADE 로 market_download_events 를 지운다. 겹치면 이 파일 또는 그 삭제 한 건이
--   교착 희생된다(돈 문제 없음). 그래서 03:30~03:50 KST 를 피하고 탈퇴 처리가 진행 중이 아닐 때 돈다(권장 창 02:30~03:25 KST).
--   5분 정각(pg_cron */5 — 대사·점검)도 피한다: 새 표를 잠그는 동안 점검의 회원권 스냅숏이 2초 안에 잠금을 못 얻으면
--   warning PASS_HEALTH_CHECK_RETRYABLE 경보가 한 줄 생긴다(판매 영향 없음 — 다음 정상 점검이 닫는다).
--   새 표는 M2~M4 사이에 행이 생기지 않는다(판매 꺼짐·코드 2차 전) → FK 검사는 즉시 끝난다. 행이 있으면 먼저 원인을 보도록 멈춘다.
--   운영 deadlock_timeout 1s < lock_timeout 2s. transaction_timeout 10s.
-- 파일 안 순서(계획 13-1): 시간 제한 → 사전 확인(잠금 없이) → LOCK → 잠근 뒤 행 수 다시 확인 → DDL → 짧은 VERIFY.
-- 되돌리기: supabase/rollback/20270102103000_market_pass_existing_ddl_2_down.sql(새벽에만).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '5s';
SET LOCAL transaction_timeout = '10s';

-- 0. 사전 확인(잠금 없이) ---------------------------------------------------------------------------------------
DO $precheck_market_pass_existing_ddl_2$
DECLARE
  v_table text;
  v_has_rows boolean;
BEGIN
  -- 앞 파일(M2·M3) 적용됨
  IF to_regclass('public.market_pass_grants') IS NULL OR to_regclass('public.market_pass_orders') IS NULL
     OR to_regclass('public.market_pass_refund_requests') IS NULL OR to_regclass('public.market_pass_checkout_acks') IS NULL
     OR to_regclass('public.market_pass_reminders') IS NULL
     OR to_regprocedure('public.market_pass_fulfill_order_internal(uuid)') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: M2 (20270102101000) not applied';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'market_pass_health_snapshot') THEN
    RAISE EXCEPTION 'PRECHECK: M3 (20270102102000) not applied';
  END IF;
  -- 이 파일 미적용: 만들 FK·인덱스가 없음
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.contype = 'f' AND c.confrelid = 'public.profiles'::regclass
                AND c.conrelid IN ('public.market_pass_orders'::regclass, 'public.market_pass_grants'::regclass, 'public.market_pass_refund_requests'::regclass,
                                   'public.market_pass_checkout_acks'::regclass, 'public.market_pass_reminders'::regclass))
     OR EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_pass_grant_id_fkey')
     OR to_regclass('public.idx_market_download_events_pass_grant') IS NOT NULL
     OR to_regclass('public.idx_market_download_events_pass_user_created') IS NOT NULL THEN
    RAISE EXCEPTION 'PRECHECK: bundle 32 M4 objects already exist';
  END IF;
  -- 참조할 열이 각 표의 기본 키, 기록 표의 열이 M1 정의 그대로
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c WHERE c.conrelid = 'public.profiles'::regclass AND c.contype = 'p') IS DISTINCT FROM 'PRIMARY KEY (id)'
     OR (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c WHERE c.conrelid = 'public.market_pass_grants'::regclass AND c.contype = 'p') IS DISTINCT FROM 'PRIMARY KEY (id)'
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns c
                     WHERE c.table_schema = 'public' AND c.table_name = 'market_download_events' AND c.column_name = 'pass_grant_id' AND c.data_type = 'uuid') THEN
    RAISE EXCEPTION 'PRECHECK: referenced keys or columns changed';
  END IF;
  -- profiles FK 를 거는 새 표 5개에 행이 없어야 한다(상품표는 M2 가 넣은 2행이라 대상이 아님 — 8판)
  FOREACH v_table IN ARRAY ARRAY['market_pass_orders', 'market_pass_grants', 'market_pass_refund_requests', 'market_pass_checkout_acks', 'market_pass_reminders'] LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I)', v_table) INTO STRICT v_has_rows;
    IF v_has_rows THEN
      RAISE EXCEPTION 'PRECHECK: % has rows before M4 — check the cause first', v_table;
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PRECHECK: pass_file download events exist before M4';
  END IF;
  IF EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations m WHERE m.version IN ('20270102103000', '20270102110000')) THEN
    RAISE EXCEPTION 'PRECHECK: bundle 32 M4/M5 versions already recorded';
  END IF;
END;
$precheck_market_pass_existing_ddl_2$;

-- 1. 잠금(market_download_events → profiles → 새 표, 계획 13-1 교착 분석) -----------------------------------------------
LOCK TABLE public.market_download_events IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.profiles IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.market_pass_grants, public.market_pass_orders, public.market_pass_refund_requests,
  public.market_pass_checkout_acks, public.market_pass_reminders IN SHARE ROW EXCLUSIVE MODE;

-- 2. 잠근 뒤 다시 확인: 새 표 5개 행 0·고아 참조 없음 ----------------------------------------------------------------
DO $recheck_market_pass_existing_ddl_2$
BEGIN
  IF EXISTS (SELECT 1 FROM public.market_pass_orders) OR EXISTS (SELECT 1 FROM public.market_pass_grants)
     OR EXISTS (SELECT 1 FROM public.market_pass_refund_requests) OR EXISTS (SELECT 1 FROM public.market_pass_checkout_acks)
     OR EXISTS (SELECT 1 FROM public.market_pass_reminders)
     OR EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'RECHECK: new table has rows before M4 — check the cause first';
  END IF;
END;
$recheck_market_pass_existing_ddl_2$;

-- 3. DDL(market_download_events → profiles 순서) ----------------------------------------------------------------
ALTER TABLE public.market_download_events ADD CONSTRAINT market_download_events_pass_grant_id_fkey
  FOREIGN KEY (pass_grant_id) REFERENCES public.market_pass_grants(id) ON DELETE CASCADE;
CREATE INDEX idx_market_download_events_pass_grant ON public.market_download_events (pass_grant_id)
  WHERE event_target_type = 'pass_file';
CREATE INDEX idx_market_download_events_pass_user_created ON public.market_download_events (user_id, workspace_subject, created_at DESC, item_id)
  WHERE event_target_type = 'pass_file';
ALTER TABLE public.market_pass_orders          ADD CONSTRAINT market_pass_orders_user_id_fkey          FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;
ALTER TABLE public.market_pass_grants          ADD CONSTRAINT market_pass_grants_user_id_fkey          FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;
ALTER TABLE public.market_pass_refund_requests ADD CONSTRAINT market_pass_refund_requests_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;
ALTER TABLE public.market_pass_checkout_acks   ADD CONSTRAINT market_pass_checkout_acks_user_id_fkey   FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;
ALTER TABLE public.market_pass_reminders       ADD CONSTRAINT market_pass_reminders_user_id_fkey       FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;

-- 4. 짧은 VERIFY(이 파일이 만든 FK·인덱스만) ------------------------------------------------------------------------
DO $verify_market_pass_existing_ddl_2$
BEGIN
  -- 정의 문자열은 search_path 에 따라 스키마 이름이 붙기도 해서 구조(이름·표·참조 표·열·ON DELETE·검증됨)로 대조한다
  IF (SELECT string_agg(c.conname || ':' || t.relname || ':' || r.relname || ':' || a.attname || ':' || c.confdeltype::text || ':' || c.convalidated::text,
                        ',' ORDER BY c.conname)
        FROM pg_constraint c
        JOIN pg_class t ON t.oid = c.conrelid
        JOIN pg_class r ON r.oid = c.confrelid
        JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
       WHERE c.contype = 'f'
         AND ((c.confrelid = 'public.profiles'::regclass
               AND c.conrelid IN ('public.market_pass_orders'::regclass, 'public.market_pass_grants'::regclass, 'public.market_pass_refund_requests'::regclass,
                                  'public.market_pass_checkout_acks'::regclass, 'public.market_pass_reminders'::regclass))
              OR c.conname = 'market_download_events_pass_grant_id_fkey'))
     IS DISTINCT FROM 'market_download_events_pass_grant_id_fkey:market_download_events:market_pass_grants:pass_grant_id:c:true,'
                      || 'market_pass_checkout_acks_user_id_fkey:market_pass_checkout_acks:profiles:user_id:r:true,'
                      || 'market_pass_grants_user_id_fkey:market_pass_grants:profiles:user_id:c:true,'
                      || 'market_pass_orders_user_id_fkey:market_pass_orders:profiles:user_id:r:true,'
                      || 'market_pass_refund_requests_user_id_fkey:market_pass_refund_requests:profiles:user_id:r:true,'
                      || 'market_pass_reminders_user_id_fkey:market_pass_reminders:profiles:user_id:c:true' THEN
    RAISE EXCEPTION 'VERIFY: bundle 32 M4 foreign keys';
  END IF;
  IF pg_get_indexdef('public.idx_market_download_events_pass_grant'::regclass)
       IS DISTINCT FROM 'CREATE INDEX idx_market_download_events_pass_grant ON public.market_download_events USING btree (pass_grant_id) WHERE (event_target_type = ''pass_file''::text)'
     OR pg_get_indexdef('public.idx_market_download_events_pass_user_created'::regclass)
       IS DISTINCT FROM 'CREATE INDEX idx_market_download_events_pass_user_created ON public.market_download_events USING btree (user_id, workspace_subject, created_at DESC, item_id) WHERE (event_target_type = ''pass_file''::text)' THEN
    RAISE EXCEPTION 'VERIFY: bundle 32 M4 indexes';
  END IF;
END;
$verify_market_pass_existing_ddl_2$;
