-- 28번 묶음(기한 하루 전 알림) 되돌리기: supabase/migrations/20261228101000_market_download_reminder.sql 의 함수만 걷어 낸다(계획 docs/plan-bundle28-download-period.md 12-1·12-5).
-- 하는 일: 새 함수 5개를 지우고, 알림 문구 구조 검사 member_notification_texts_problem 을 16번 정의(2026-11-30 운영 값)로 되돌린다.
-- 남기는 것: 열 download_reminded_expires_at 과 이미 적힌 값(주문 표의 다른 28번 열과 같다 — 증빙이고 해가 없다).
-- 순서(바꾸면 안 된다): ① 끄기 스크립트(알림 설정 행과 알림 글 두 종류를 지운다) → ② 예약 실행 되돌리기(20261228110000 down)
--   → ③ 코드를 28번 전으로 되돌리고 운영에 나간 것을 확인 → ④ 이 파일. 28번 본 마이그레이션의 down 과는 어느 쪽이 먼저여도 된다(서로 부르지 않는다).
-- 사전 검사(하나라도 걸리면 멈춘다):
--   ⓪ member_notification_texts_problem 이 28번 값임(다르면 뒤 묶음이 다시 정의한 것)
--   ① 알림 문구 값에 다운로드 기한 알림 두 종류가 남아 있음(16번 검사는 모르는 종류를 거절한다 — 먼저 끄기 스크립트)
--   ② 설정 행 market_download_reminder 가 남아 있음(먼저 끄기 스크립트)
--   ③ 예약 실행 market-download-reminder-daily 가 남아 있음(먼저 20261228110000 down — 남아 있으면 없는 함수를 부르는 route 를 계속 부른다)
-- 16번 down(20261218100000)은 member_notification_texts_problem 을 지문 확인 없이 지운다. 28번 알림이 적용된 채 16번 down 을 돌릴 일이 생기면 이 파일이 먼저다.
-- 이 파일은 이력 행을 지우지 않는다(supabase_migrations.schema_migrations 의 '20261228101000' 행은 적용 절차에서 따로 다룬다).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

DO $down_precheck_market_download_reminder$
DECLARE
  v_sig constant text := 'public.member_notification_texts_problem(jsonb)';
  v_value jsonb;
BEGIN
  IF to_regprocedure(v_sig) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_sig))) <> 'c310527f7d137dbb2117ac49f897d547' THEN
    RAISE EXCEPTION 'DOWN PRECHECK: % is not the bundle 28 definition (%)', v_sig,
      CASE WHEN to_regprocedure(v_sig) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_sig))) END;
  END IF;
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'member_notification_texts';
  IF v_value IS NULL THEN
    RAISE EXCEPTION 'DOWN PRECHECK: member_notification_texts missing';
  END IF;
  IF (v_value -> 'kinds') ? 'marketDownloadHoldExpiring' OR (v_value -> 'kinds') ? 'marketDownloadAfterExpiring' THEN
    RAISE EXCEPTION 'DOWN PRECHECK: download reminder kinds are still in member_notification_texts — run the bundle 28 off script first';
  END IF;
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key = 'market_download_reminder') THEN
    RAISE EXCEPTION 'DOWN PRECHECK: market_download_reminder setting row still exists — run the bundle 28 off script first';
  END IF;
  IF to_regclass('cron.job') IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM cron.job j WHERE j.jobname = 'market-download-reminder-daily') THEN
      RAISE EXCEPTION 'DOWN PRECHECK: cron job market-download-reminder-daily still exists — run 20261228110000_market_download_reminder_cron_down.sql first';
    END IF;
  END IF;
END;
$down_precheck_market_download_reminder$;

-- 1. 새 함수 5개 ---------------------------------------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.release_market_download_reminders(uuid[], timestamptz);
DROP FUNCTION IF EXISTS public.claim_market_download_reminders(uuid[], text, timestamptz);
DROP FUNCTION IF EXISTS public.market_download_reminder_candidates(text[], integer);
DROP FUNCTION IF EXISTS public.market_download_order_has_unreceived(uuid);
DROP FUNCTION IF EXISTS public.market_download_reminder_days_before();

-- 2. 알림 문구 구조 검사를 16번 정의로(서명 그대로 — 실행 권한은 그대로 남는다) ---------------------------------------------
CREATE OR REPLACE FUNCTION public.member_notification_texts_problem(p_value jsonb)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_member_notification_texts_problem$
DECLARE
  -- 종류 키(src/lib/member-notifications.ts MEMBER_NOTIFICATION_KIND_KEYS 와 같은 목록·순서)
  v_kinds text[] := ARRAY['chargeCompleted', 'chargeRefundCompleted', 'chargeRefundBankTransfer', 'chargeRefundProviderFinalized',
    'supportAnswerCreated', 'supportAnswerEdited', 'creditGranted', 'creditRevoked', 'marketRefundApproved', 'marketRefundException',
    'marketRefundRejected', 'chargeRefundRejected'];
  -- 끌 수 없고 내용에 {사유}가 꼭 있어야 하는 종류(Q2)
  v_locked text[] := ARRAY['creditRevoked', 'marketRefundRejected', 'chargeRefundRejected'];
  -- 내용 없이 제목만 두는 종류(내용은 marketRefundMessage 문장 4개로 만든다)
  v_title_only text[] := ARRAY['marketRefundApproved', 'marketRefundException'];
  v_categories text[] := ARRAY['compensation', 'event', 'refund', 'other'];
  v_market text[] := ARRAY['base', 'reissued', 'missing', 'unknown'];
  v_broadcast text[] := ARRAY['memberLabel', 'allMembersDailyLimit', 'selfTestDailyLimit', 'notAdvertisingStatement',
    'notAdvertisingStatementVersion', 'redactedText'];
  v_kind text;
  v_item jsonb;
  v_text text;
  v_key text;
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) <> 'object' THEN
    RETURN 'value';
  END IF;
  IF ARRAY(SELECT k FROM jsonb_object_keys(p_value) k ORDER BY k) <> ARRAY['broadcast', 'kinds', 'marketRefundMessage', 'revision'] THEN
    RETURN 'keys';
  END IF;
  IF jsonb_typeof(p_value -> 'revision') <> 'number' OR (p_value ->> 'revision') !~ '^[1-9][0-9]{0,8}$' THEN
    RETURN 'revision';
  END IF;
  IF jsonb_typeof(p_value -> 'kinds') <> 'object'
     OR ARRAY(SELECT k FROM jsonb_object_keys(p_value -> 'kinds') k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_kinds) k ORDER BY k) THEN
    RETURN 'kinds';
  END IF;
  FOREACH v_kind IN ARRAY v_kinds LOOP
    v_item := p_value -> 'kinds' -> v_kind;
    IF jsonb_typeof(v_item) <> 'object'
       OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k)
          <> (CASE WHEN v_kind = ANY (v_title_only) THEN ARRAY['enabled', 'title']
                   WHEN v_kind = 'creditGranted' THEN ARRAY['categoryLabels', 'enabled', 'message', 'title']
                   ELSE ARRAY['enabled', 'message', 'title'] END) THEN
      RETURN 'kinds.' || v_kind;
    END IF;
    IF jsonb_typeof(v_item -> 'enabled') <> 'boolean' OR (v_kind = ANY (v_locked) AND (v_item -> 'enabled') <> 'true'::jsonb) THEN
      RETURN 'kinds.' || v_kind || '.enabled';
    END IF;
    v_text := CASE WHEN jsonb_typeof(v_item -> 'title') = 'string' THEN v_item ->> 'title' END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 100 OR v_text ~ '[\r\n]' THEN
      RETURN 'kinds.' || v_kind || '.title';
    END IF;
    IF NOT v_kind = ANY (v_title_only) THEN
      v_text := CASE WHEN jsonb_typeof(v_item -> 'message') = 'string' THEN v_item ->> 'message' END;
      IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 500 OR (v_kind = ANY (v_locked) AND strpos(v_text, '{사유}') = 0) THEN
        RETURN 'kinds.' || v_kind || '.message';
      END IF;
    END IF;
  END LOOP;
  v_item := p_value #> '{kinds,creditGranted,categoryLabels}';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_categories) k ORDER BY k) THEN
    RETURN 'kinds.creditGranted.categoryLabels';
  END IF;
  FOREACH v_key IN ARRAY v_categories LOOP
    v_text := CASE WHEN jsonb_typeof(v_item -> v_key) = 'string' THEN v_item ->> v_key END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 20 OR v_text ~ '[\r\n]' THEN
      RETURN 'kinds.creditGranted.categoryLabels.' || v_key;
    END IF;
  END LOOP;
  v_item := p_value -> 'marketRefundMessage';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_market) k ORDER BY k) THEN
    RETURN 'marketRefundMessage';
  END IF;
  FOREACH v_key IN ARRAY v_market LOOP
    v_text := CASE WHEN jsonb_typeof(v_item -> v_key) = 'string' THEN v_item ->> v_key END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 300 OR v_text ~ '[\r\n]' THEN
      RETURN 'marketRefundMessage.' || v_key;
    END IF;
  END LOOP;
  v_item := p_value -> 'broadcast';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_broadcast) k ORDER BY k) THEN
    RETURN 'broadcast';
  END IF;
  v_text := CASE WHEN jsonb_typeof(v_item -> 'memberLabel') = 'string' THEN v_item ->> 'memberLabel' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 10 OR v_text ~ '[\r\n]' THEN
    RETURN 'broadcast.memberLabel';
  END IF;
  IF jsonb_typeof(v_item -> 'allMembersDailyLimit') <> 'number' OR (v_item ->> 'allMembersDailyLimit') !~ '^[1-5]$' THEN
    RETURN 'broadcast.allMembersDailyLimit';
  END IF;
  IF jsonb_typeof(v_item -> 'selfTestDailyLimit') <> 'number' OR (v_item ->> 'selfTestDailyLimit') !~ '^([1-9]|[1-4][0-9]|50)$' THEN
    RETURN 'broadcast.selfTestDailyLimit';
  END IF;
  v_text := CASE WHEN jsonb_typeof(v_item -> 'notAdvertisingStatement') = 'string' THEN v_item ->> 'notAdvertisingStatement' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 500 THEN
    RETURN 'broadcast.notAdvertisingStatement';
  END IF;
  IF jsonb_typeof(v_item -> 'notAdvertisingStatementVersion') <> 'number' OR (v_item ->> 'notAdvertisingStatementVersion') !~ '^[1-9][0-9]{0,8}$' THEN
    RETURN 'broadcast.notAdvertisingStatementVersion';
  END IF;
  -- 가림 문구는 기록 표 제목 칸(60자·한 줄)에 들어간다
  v_text := CASE WHEN jsonb_typeof(v_item -> 'redactedText') = 'string' THEN v_item ->> 'redactedText' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 60 OR v_text ~ '[\r\n]' THEN
    RETURN 'broadcast.redactedText';
  END IF;
  RETURN NULL;
END;
$fn_member_notification_texts_problem$;

-- 3. VERIFY ------------------------------------------------------------------------------------------------------
DO $down_verify_market_download_reminder$
DECLARE
  v_fn text;
BEGIN
  IF md5(pg_get_functiondef('public.member_notification_texts_problem(jsonb)'::regprocedure)) <> 'a4da56aadb20f668d99e5bf3121ad0e1' THEN
    RAISE EXCEPTION 'DOWN VERIFY: member_notification_texts_problem md5 (%)', md5(pg_get_functiondef('public.member_notification_texts_problem(jsonb)'::regprocedure));
  END IF;
  IF has_function_privilege('service_role', 'public.member_notification_texts_problem(jsonb)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.member_notification_texts_problem(jsonb)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.member_notification_texts_problem(jsonb)', 'EXECUTE') THEN
    RAISE EXCEPTION 'DOWN VERIFY: member_notification_texts_problem must stay internal';
  END IF;
  FOREACH v_fn IN ARRAY ARRAY['public.market_download_reminder_days_before()', 'public.market_download_order_has_unreceived(uuid)',
                              'public.market_download_reminder_candidates(text[],integer)',
                              'public.claim_market_download_reminders(uuid[],text,timestamp with time zone)',
                              'public.release_market_download_reminders(uuid[],timestamp with time zone)'] LOOP
    IF to_regprocedure(v_fn) IS NOT NULL THEN
      RAISE EXCEPTION 'DOWN VERIFY: % still exists', v_fn;
    END IF;
  END LOOP;
  IF public.member_notification_texts_problem((SELECT s.value FROM public.system_settings s WHERE s.key = 'member_notification_texts')) IS NOT NULL THEN
    RAISE EXCEPTION 'DOWN VERIFY: stored member_notification_texts no longer passes the bundle 16 check';
  END IF;
  -- 열은 남는다
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'market_purchase_orders' AND column_name = 'download_reminded_expires_at') THEN
    RAISE EXCEPTION 'DOWN VERIFY: download_reminded_expires_at must remain';
  END IF;
END;
$down_verify_market_download_reminder$;

NOTIFY pgrst, 'reload schema';
