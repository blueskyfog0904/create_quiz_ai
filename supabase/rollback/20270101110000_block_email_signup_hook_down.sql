-- 되돌리기: 20270101110000_block_email_signup_hook. 훅 함수를 지운다.
-- 반드시 먼저 대시보드 Authentication → Auth Hooks 에서 'Before User Created' 를 끈다(켜진 채 지우면 카카오 가입을 포함한 모든 새 계정 생성이 실패한다).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DROP FUNCTION public.hook_before_user_created(jsonb);

DO $verify_block_email_signup_hook_down$
BEGIN
  IF to_regprocedure('public.hook_before_user_created(jsonb)') IS NOT NULL THEN
    RAISE EXCEPTION 'VERIFY: hook_before_user_created still exists';
  END IF;
END;
$verify_block_email_signup_hook_down$;
