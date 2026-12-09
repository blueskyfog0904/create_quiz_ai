-- 32번 회원권 DB 적용(M1) 직전 관문 — 읽기 전용. 모든 *_ok 가 true, check_count=2, overloads=2 여야 M1 부터 적용한다(M2 사전 확인과 같은 리터럴).
-- 실행: supabase db query --remote --read-only -o json --file supabase/scripts/bundle32_preapply_check.sql
-- false 가 있으면 적용하지 않는다(M2 가 멈추므로) — 값이 바뀐 이유를 확인하고 M2 사전 확인을 고친 뒤 리허설부터 다시.
SELECT
  (SELECT r.rolconfig::text FROM pg_roles r WHERE r.rolname = 'authenticator')
    = '{"session_preload_libraries=supautils, safeupdate",statement_timeout=8s,lock_timeout=8s}' AS rolconfig_ok,
  (SELECT replace(pg_get_triggerdef(t.oid), 'EXECUTE FUNCTION public.', 'EXECUTE FUNCTION ') FROM pg_trigger t
     WHERE t.tgrelid = 'public.refund_requests'::regclass AND t.tgname = 'trg_admin_event_payment_refund_needs_action' AND NOT t.tgisinternal)
    = 'CREATE TRIGGER trg_admin_event_payment_refund_needs_action AFTER UPDATE ON public.refund_requests FOR EACH ROW WHEN ((((old.status IS DISTINCT FROM new.status) OR (old.origin IS DISTINCT FROM new.origin)) AND (new.status = ANY (ARRAY[''retryable_failed''::text, ''manual_review''::text])))) EXECUTE FUNCTION admin_event_on_payment_refund_needs_action()' AS trigger_ok,
  (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c WHERE c.conrelid = 'public.payment_webhook_events'::regclass AND c.conname = 'payment_webhook_events_processing_status_check')
    = 'CHECK ((processing_status = ANY (ARRAY[''pending''::text, ''completed''::text, ''ignored''::text, ''failed''::text])))' AS status_check_ok,
  (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c WHERE c.conrelid = 'public.payment_webhook_events'::regclass AND c.conname = 'payment_webhook_events_provider_retry_count_check')
    = 'CHECK ((provider_retry_count >= 0))' AS retry_check_ok,
  (SELECT count(*) FROM pg_constraint c WHERE c.conrelid = 'public.payment_webhook_events'::regclass AND c.contype = 'c') AS check_count,
  md5(pg_get_functiondef('public.get_market_home_popular_items(text,timestamp with time zone,integer)'::regprocedure)) = 'fd886cd9269061521b2b525689988d44' AS popular_ok,
  md5(pg_get_functiondef('public.report_market_item_ranking(timestamp with time zone,timestamp with time zone,text,text,integer)'::regprocedure)) = '0329e9c05b5f6e44efb67c3e576492ad' AS ranking_ok,
  (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ('get_market_home_popular_items', 'report_market_item_ranking')) AS overloads
