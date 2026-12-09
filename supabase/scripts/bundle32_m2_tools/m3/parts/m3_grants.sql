
-- 6. 함수 실행 권한: 스냅숏은 소유자(postgres)만, 보고서·관리자 목록은 service_role 만, 회원 결제 내역만 authenticated(4-2 예외 하나) ----------
--   재정의 세 함수는 CREATE OR REPLACE 가 권한·성질을 그대로 둔다(VERIFY 가 바탕 값과 대조).
REVOKE ALL ON FUNCTION
  public.market_pass_health_snapshot(), public.report_market_pass_lines(timestamptz, timestamptz),
  public.get_my_market_pass_payments(), public.list_market_pass_admin(jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.report_market_pass_lines(timestamptz, timestamptz), public.list_market_pass_admin(jsonb) TO service_role;
GRANT EXECUTE ON FUNCTION public.get_my_market_pass_payments() TO authenticated, service_role;
