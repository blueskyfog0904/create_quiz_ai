-- 32번 묶음 M4 되돌리기: 다운로드 기록 → 회원권 기간 FK·인덱스 2개, 새 표 5개 → profiles FK 를 없앤다
--   (supabase/migrations/20270102103000_market_pass_existing_ddl_2.sql 의 반대, 계획 docs/plan-bundle32-annual-pass.md 8판 13-3).
-- 되돌리기 순서(계획 13-3): … → M5 down → M4 down(이 파일) → M3 down → M2 down → M1 down.
-- 데이터 면에서는 언제든 안전하다(FK·인덱스만 없어짐). 다만 되돌리기 조건(주문 0건 등)은 M2 down 이 본다.
-- 잠금: FK DROP 은 참조하는 표와 참조되는 표를 모두 ACCESS EXCLUSIVE 로 잠근다 — 다운로드 기록·profiles 의 읽기·쓰기가 모두 기다리므로 새벽에만, 10초 상한.
--   ACCESS EXCLUSIVE 는 profiles 의 행 잠금(FOR UPDATE)과도 충돌한다. 탈퇴 anonymize_member·관리자 예외 환불 admin_exception_market_refund 는
--   profiles 를 FOR UPDATE 로 잡은 뒤 다운로드 기록을 건드리므로 이 파일(다운로드 기록 → profiles)과 순서가 반대다. profiles 행 삭제의 CASCADE
--   (완전 삭제·auth.admin.deleteUser·미인증 계정 정리 cron 03:40 KST)도 profiles → 다운로드 기록 순서다. 겹치면 이 파일 또는 그 거래 한 건이 교착
--   희생된다(돈 문제 없음 — 다시 하면 된다). 그래서 03:30~03:50 KST 를 피하고, 탈퇴·관리자 예외 환불이 진행 중이 아닐 때만 돈다.
--   5분 정각(pg_cron */5 — 대사·점검)도 피한다: 새 표를 잠그는 동안 점검의 회원권 스냅숏이 잠금을 못 얻으면 PASS_HEALTH_CHECK_RETRYABLE 경보가
--   한 줄 생길 수 있다(판매 영향 없음 — 다음 정상 점검 또는 M3 down 이 닫는다).
--   순서를 profiles 먼저로 바꾸지 않는 이유: 다운로드 기록 INSERT 가 market_download_events 를 쥔 채 profiles KEY SHARE 를 기다리는 흔한 경로와 반대가 되기 때문.
-- 바꾸기 전에 지금 FK·인덱스가 M4 가 만든 그대로인지 확인하고, 다르면 멈춘다(남의 변경을 덮지 않음).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '5s';
SET LOCAL transaction_timeout = '10s';

-- 0. 사전 확인(잠금 없이): 지금 FK·인덱스가 M4 가 만든 그대로
DO $precheck_market_pass_existing_ddl_2_down$
BEGIN
  IF to_regclass('public.market_pass_grants') IS NULL
     OR (SELECT string_agg(c.conname || ':' || t.relname || ':' || r.relname || ':' || a.attname || ':' || c.confdeltype::text || ':' || c.convalidated::text,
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
    RAISE EXCEPTION 'PRECHECK: foreign keys are not the bundle 32 M4 definition';
  END IF;
  IF to_regclass('public.idx_market_download_events_pass_grant') IS NULL
     OR pg_get_indexdef('public.idx_market_download_events_pass_grant'::regclass)
       IS DISTINCT FROM 'CREATE INDEX idx_market_download_events_pass_grant ON public.market_download_events USING btree (pass_grant_id) WHERE (event_target_type = ''pass_file''::text)'
     OR to_regclass('public.idx_market_download_events_pass_user_created') IS NULL
     OR pg_get_indexdef('public.idx_market_download_events_pass_user_created'::regclass)
       IS DISTINCT FROM 'CREATE INDEX idx_market_download_events_pass_user_created ON public.market_download_events USING btree (user_id, workspace_subject, created_at DESC, item_id) WHERE (event_target_type = ''pass_file''::text)' THEN
    RAISE EXCEPTION 'PRECHECK: indexes are not the bundle 32 M4 definition';
  END IF;
END;
$precheck_market_pass_existing_ddl_2_down$;

-- 1. 잠금(market_download_events → profiles → 새 표 — 위 머리말의 교착 분석. 03:30~03:50 KST·탈퇴/관리자 예외 환불 진행 중에는 돌리지 않는다)
LOCK TABLE public.market_download_events IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.market_pass_grants, public.market_pass_orders, public.market_pass_refund_requests,
  public.market_pass_checkout_acks, public.market_pass_reminders IN ACCESS EXCLUSIVE MODE;

-- 2. 잠근 뒤 다시 확인
DO $recheck_market_pass_existing_ddl_2_down$
BEGIN
  IF (SELECT count(*) FROM pg_constraint c
       WHERE c.contype = 'f'
         AND c.conname IN ('market_download_events_pass_grant_id_fkey', 'market_pass_orders_user_id_fkey', 'market_pass_grants_user_id_fkey',
                           'market_pass_refund_requests_user_id_fkey', 'market_pass_checkout_acks_user_id_fkey', 'market_pass_reminders_user_id_fkey')) <> 6 THEN
    RAISE EXCEPTION 'RECHECK: bundle 32 M4 foreign keys changed';
  END IF;
END;
$recheck_market_pass_existing_ddl_2_down$;

-- 3. DDL(M4 와 같은 순서)
ALTER TABLE public.market_download_events DROP CONSTRAINT market_download_events_pass_grant_id_fkey;
DROP INDEX public.idx_market_download_events_pass_grant;
DROP INDEX public.idx_market_download_events_pass_user_created;
ALTER TABLE public.market_pass_orders DROP CONSTRAINT market_pass_orders_user_id_fkey;
ALTER TABLE public.market_pass_grants DROP CONSTRAINT market_pass_grants_user_id_fkey;
ALTER TABLE public.market_pass_refund_requests DROP CONSTRAINT market_pass_refund_requests_user_id_fkey;
ALTER TABLE public.market_pass_checkout_acks DROP CONSTRAINT market_pass_checkout_acks_user_id_fkey;
ALTER TABLE public.market_pass_reminders DROP CONSTRAINT market_pass_reminders_user_id_fkey;

-- 4. 짧은 VERIFY
DO $verify_market_pass_existing_ddl_2_down$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.contype = 'f'
                AND ((c.confrelid = 'public.profiles'::regclass
                      AND c.conrelid IN ('public.market_pass_orders'::regclass, 'public.market_pass_grants'::regclass, 'public.market_pass_refund_requests'::regclass,
                                         'public.market_pass_checkout_acks'::regclass, 'public.market_pass_reminders'::regclass))
                     OR c.conname = 'market_download_events_pass_grant_id_fkey'))
     OR to_regclass('public.idx_market_download_events_pass_grant') IS NOT NULL
     OR to_regclass('public.idx_market_download_events_pass_user_created') IS NOT NULL THEN
    RAISE EXCEPTION 'VERIFY: bundle 32 M4 objects still exist';
  END IF;
END;
$verify_market_pass_existing_ddl_2_down$;
