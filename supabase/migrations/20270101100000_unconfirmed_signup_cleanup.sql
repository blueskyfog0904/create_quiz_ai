-- 메일 인증 대기 계정 정리(2026-12-06 대표 결정: 이메일 가입 뒤 메일 인증을 안 한 계정은 회원으로 보지 않고, 7일 지나면 지운다).
-- 이 파일이 하는 일:
--   1. unconfirmed_signup_user_ids(id 목록)  메일 인증 전(auth.users.email_confirmed_at IS NULL) 계정 id. NULL 을 주면 전부.
--      auth.users 는 service_role 도 직접 못 읽으므로 SECURITY DEFINER 로 id 만 돌려준다(개인정보 칸은 돌려주지 않는다).
--      쓰는 곳: 관리자 회원 목록의 '메일 인증 대기' 배지, 대시보드 신규 가입 수.
--   2. report_activity_daily  신규 가입 수(signups)에서 메일 인증 전 계정을 뺀다. 나머지(다운로드 수 등)는 그대로.
--   3. purge_unconfirmed_signups(일수)  아래를 모두 만족하는 계정을 지운다(auth.users 삭제 → profiles 등은 외래키 CASCADE).
--        메일 인증 전 / 로그인한 적 없음 / 초대 계정 아님 / 가입·인증 메일 재발송·비밀번호 찾기 메일 중 가장 늦은 시각이 일수보다 오래됨
--        (다시 가입해 메일을 새로 받은 사람은 그때부터 다시 셈) / 이메일 identity 만 있음(카카오 등 다른 로그인 없음) / 관리자 아님.
--      결제 주문 등 RESTRICT 외래키 행이 있거나 잠금 3초 초과 등으로 못 지우는 계정은 건너뛰고(skipped, WARNING 로그) 나머지는 계속 지운다.
--      한 번에 500개까지(남은 것은 다음 날).
--      지운 뒤에도 같은 이메일로 처음부터 다시 가입할 수 있다.
--   4. pg_cron 'unconfirmed-signup-cleanup-daily'  매일 18:40 UTC(한국 03:40)에 purge_unconfirmed_signups(7).
-- 순서: 코드보다 먼저든 나중이든 된다(코드는 함수가 없으면 배지만 빠진다).
-- 되돌리기: supabase/rollback/20270101100000_unconfirmed_signup_cleanup_down.sql(이미 지운 계정은 되돌리지 못한다).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

-- 1. 메일 인증 전 계정 id ------------------------------------------------------------------------------------------
CREATE FUNCTION public.unconfirmed_signup_user_ids(p_user_ids uuid[] DEFAULT NULL)
 RETURNS SETOF uuid
 LANGUAGE sql
 STABLE
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_unconfirmed_signup_user_ids$
  SELECT u.id
    FROM auth.users u
   WHERE u.email_confirmed_at IS NULL
     AND (p_user_ids IS NULL OR u.id = ANY (p_user_ids));
$fn_unconfirmed_signup_user_ids$;

REVOKE ALL ON FUNCTION public.unconfirmed_signup_user_ids(uuid[]) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.unconfirmed_signup_user_ids(uuid[]) TO service_role;

-- 2. 대시보드 신규 가입 수에서 메일 인증 전 계정을 뺀다(20261223100000 본문과 같고, 가입 조건 두 곳에만 한 줄 더함) --------
CREATE OR REPLACE FUNCTION public.report_activity_daily(p_from timestamptz, p_to timestamptz, p_subject text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY INVOKER
 SET search_path TO 'public', 'pg_temp'
AS $fn_report_activity_daily$
DECLARE
  v_days jsonb;
  v_totals jsonb;
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_from >= p_to OR p_to - p_from > interval '367 days' THEN
    RAISE EXCEPTION 'DASHBOARD_PERIOD_INVALID';
  END IF;
  IF p_subject IS NOT NULL AND p_subject NOT IN ('korean', 'english') THEN
    RAISE EXCEPTION 'DASHBOARD_SUBJECT_INVALID';
  END IF;

  WITH kst_days AS (
    SELECT g::date AS kst_day
      FROM generate_series((p_from AT TIME ZONE 'Asia/Seoul')::date, ((p_to - interval '1 microsecond') AT TIME ZONE 'Asia/Seoul')::date, interval '1 day') g
  ), unconfirmed AS (
    SELECT x.id FROM public.unconfirmed_signup_user_ids(NULL) AS x(id)
  ), joins AS (
    SELECT (p.created_at AT TIME ZONE 'Asia/Seoul')::date AS kst_day, count(*)::integer AS n
      FROM public.profiles p
     WHERE p.created_at >= p_from AND p.created_at < p_to AND p.is_admin IS NOT TRUE
       AND NOT EXISTS (SELECT 1 FROM unconfirmed c WHERE c.id = p.id)
     GROUP BY 1
  ), downloads AS (
    SELECT (e.created_at AT TIME ZONE 'Asia/Seoul')::date AS kst_day, count(*)::integer AS n, count(DISTINCT e.user_id)::integer AS users
      FROM public.market_download_events e
     WHERE e.created_at >= p_from AND e.created_at < p_to
       AND (p_subject IS NULL OR e.workspace_subject = p_subject)
     GROUP BY 1
  )
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'day', to_char(d.kst_day, 'YYYY-MM-DD'),
           'signups', COALESCE(j.n, 0),
           'downloads', COALESCE(w.n, 0),
           'downloadUsers', COALESCE(w.users, 0)
         ) ORDER BY d.kst_day), '[]'::jsonb)
    INTO v_days
    FROM kst_days d
    LEFT JOIN joins j ON j.kst_day = d.kst_day
    LEFT JOIN downloads w ON w.kst_day = d.kst_day;

  SELECT jsonb_build_object(
    'signups', (SELECT count(*) FROM public.profiles p
                 WHERE p.created_at >= p_from AND p.created_at < p_to AND p.is_admin IS NOT TRUE
                   AND NOT EXISTS (SELECT 1 FROM public.unconfirmed_signup_user_ids(NULL) AS c(id) WHERE c.id = p.id)),
    'downloads', (SELECT count(*) FROM public.market_download_events e
                   WHERE e.created_at >= p_from AND e.created_at < p_to AND (p_subject IS NULL OR e.workspace_subject = p_subject)),
    'downloadUsers', (SELECT count(DISTINCT e.user_id) FROM public.market_download_events e
                       WHERE e.created_at >= p_from AND e.created_at < p_to AND (p_subject IS NULL OR e.workspace_subject = p_subject)))
    INTO v_totals;

  RETURN jsonb_build_object('days', v_days, 'totals', v_totals);
END;
$fn_report_activity_daily$;

-- 3. 오래된 메일 인증 대기 계정 지우기 ---------------------------------------------------------------------------
CREATE FUNCTION public.purge_unconfirmed_signups(p_days integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
 SET lock_timeout TO '3s'
AS $fn_purge_unconfirmed_signups$
DECLARE
  v_cutoff timestamptz;
  v_id uuid;
  v_deleted integer := 0;
  v_skipped integer := 0;
  v_rows integer;
BEGIN
  IF p_days IS NULL OR p_days < 1 OR p_days > 365 THEN
    RAISE EXCEPTION 'UNCONFIRMED_PURGE_DAYS_INVALID';
  END IF;
  v_cutoff := now() - make_interval(days => p_days);

  FOR v_id IN
    SELECT u.id
      FROM auth.users u
     WHERE u.email_confirmed_at IS NULL
       AND u.last_sign_in_at IS NULL
       AND u.invited_at IS NULL
       AND GREATEST(u.created_at, COALESCE(u.confirmation_sent_at, u.created_at), COALESCE(u.recovery_sent_at, u.created_at)) < v_cutoff
       AND EXISTS (SELECT 1 FROM auth.identities i WHERE i.user_id = u.id AND i.provider = 'email')
       AND NOT EXISTS (SELECT 1 FROM auth.identities i WHERE i.user_id = u.id AND i.provider <> 'email')
       AND NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = u.id AND p.is_admin IS TRUE)
     ORDER BY u.created_at
     LIMIT 500
  LOOP
    BEGIN
      -- 고르는 사이 인증·로그인·메일 재발송이 일어났으면 지우지 않는다(같은 조건을 삭제 문에서 다시 본다).
      DELETE FROM auth.users u
       WHERE u.id = v_id
         AND u.email_confirmed_at IS NULL
         AND u.last_sign_in_at IS NULL
         AND u.invited_at IS NULL
         AND GREATEST(u.created_at, COALESCE(u.confirmation_sent_at, u.created_at), COALESCE(u.recovery_sent_at, u.created_at)) < v_cutoff;
      GET DIAGNOSTICS v_rows = ROW_COUNT;
      v_deleted := v_deleted + v_rows;
    EXCEPTION WHEN OTHERS THEN
      -- 결제 주문 등 지우면 안 되는 기록이 붙었거나(외래키), 잠금 3초 초과·가드 트리거 등으로 못 지우면 그 계정만 건너뛴다
      -- (한 계정 때문에 그날 정리 전체가 실패하지 않게).
      RAISE WARNING 'purge_unconfirmed_signups skipped %: % %', v_id, SQLSTATE, SQLERRM;
      v_skipped := v_skipped + 1;
    END;
  END LOOP;

  RETURN jsonb_build_object('deleted', v_deleted, 'skipped', v_skipped, 'cutoff', v_cutoff);
END;
$fn_purge_unconfirmed_signups$;

REVOKE ALL ON FUNCTION public.purge_unconfirmed_signups(integer) FROM PUBLIC, anon, authenticated, service_role;

-- 4. 매일 한 번(18:40 UTC = 한국 03:40) 7일 기준으로 정리 -------------------------------------------------------
DO $schedule_unconfirmed_cleanup$
DECLARE
  v_job_id bigint;
BEGIN
  SELECT jobid INTO v_job_id FROM cron.job WHERE jobname = 'unconfirmed-signup-cleanup-daily';
  IF v_job_id IS NOT NULL THEN
    PERFORM cron.unschedule(v_job_id);
  END IF;
  PERFORM cron.schedule(
    'unconfirmed-signup-cleanup-daily',
    '40 18 * * *',
    $cron$SELECT public.purge_unconfirmed_signups(7);$cron$
  );
END;
$schedule_unconfirmed_cleanup$;

-- 5. VERIFY ------------------------------------------------------------------------------------------------------
DO $verify_unconfirmed_cleanup$
BEGIN
  IF to_regprocedure('public.unconfirmed_signup_user_ids(uuid[])') IS NULL
     OR NOT has_function_privilege('service_role', 'public.unconfirmed_signup_user_ids(uuid[])', 'EXECUTE')
     OR has_function_privilege('anon', 'public.unconfirmed_signup_user_ids(uuid[])', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.unconfirmed_signup_user_ids(uuid[])', 'EXECUTE') THEN
    RAISE EXCEPTION 'VERIFY: unconfirmed_signup_user_ids EXECUTE';
  END IF;
  IF to_regprocedure('public.purge_unconfirmed_signups(integer)') IS NULL
     OR has_function_privilege('service_role', 'public.purge_unconfirmed_signups(integer)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.purge_unconfirmed_signups(integer)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.purge_unconfirmed_signups(integer)', 'EXECUTE') THEN
    RAISE EXCEPTION 'VERIFY: purge_unconfirmed_signups EXECUTE';
  END IF;
  -- 21번 규칙 유지: 보고 함수는 SECURITY INVOKER, service_role 만 EXECUTE, 개인정보·돈 칸을 읽지 않는다
  IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = to_regprocedure('public.report_activity_daily(timestamptz,timestamptz,text)')) IS NOT FALSE
     OR NOT has_function_privilege('service_role', 'public.report_activity_daily(timestamptz,timestamptz,text)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.report_activity_daily(timestamptz,timestamptz,text)', 'EXECUTE')
     OR (SELECT p.prosrc FROM pg_proc p WHERE p.oid = to_regprocedure('public.report_activity_daily(timestamptz,timestamptz,text)'))
          ~ '(email|phone|display_tag|payment_orders|refund_amount|expected_amount|withdrawn_member_records)' THEN
    RAISE EXCEPTION 'VERIFY: report_activity_daily rules';
  END IF;
  IF (SELECT count(*) FROM cron.job WHERE jobname = 'unconfirmed-signup-cleanup-daily') <> 1 THEN
    RAISE EXCEPTION 'VERIFY: cron job';
  END IF;
END;
$verify_unconfirmed_cleanup$;
