-- 되돌리기: 20270101100000_unconfirmed_signup_cleanup. 정리 작업을 멈추고, 대시보드 가입 수를 21번 원래 본문으로 돌리고, 새 함수 2개를 지운다.
-- 이미 지운 계정은 되돌리지 못한다. 코드(회원 목록 배지)는 함수가 없으면 배지만 빠지므로 먼저 되돌리지 않아도 된다.
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

DO $unschedule_unconfirmed_cleanup$
DECLARE
  v_job_id bigint;
BEGIN
  SELECT jobid INTO v_job_id FROM cron.job WHERE jobname = 'unconfirmed-signup-cleanup-daily';
  IF v_job_id IS NOT NULL THEN
    PERFORM cron.unschedule(v_job_id);
  END IF;
END;
$unschedule_unconfirmed_cleanup$;

-- 21번(20261223100000) 원래 본문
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
  ), joins AS (
    SELECT (p.created_at AT TIME ZONE 'Asia/Seoul')::date AS kst_day, count(*)::integer AS n
      FROM public.profiles p
     WHERE p.created_at >= p_from AND p.created_at < p_to AND p.is_admin IS NOT TRUE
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
                 WHERE p.created_at >= p_from AND p.created_at < p_to AND p.is_admin IS NOT TRUE),
    'downloads', (SELECT count(*) FROM public.market_download_events e
                   WHERE e.created_at >= p_from AND e.created_at < p_to AND (p_subject IS NULL OR e.workspace_subject = p_subject)),
    'downloadUsers', (SELECT count(DISTINCT e.user_id) FROM public.market_download_events e
                       WHERE e.created_at >= p_from AND e.created_at < p_to AND (p_subject IS NULL OR e.workspace_subject = p_subject)))
    INTO v_totals;

  RETURN jsonb_build_object('days', v_days, 'totals', v_totals);
END;
$fn_report_activity_daily$;

DROP FUNCTION IF EXISTS public.purge_unconfirmed_signups(integer);
DROP FUNCTION IF EXISTS public.unconfirmed_signup_user_ids(uuid[]);
