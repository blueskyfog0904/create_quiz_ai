-- 이메일·전화·익명 가입 막기(2026-12-07 대표 결정: 무작위 가입을 막으려고 가입은 카카오만 받는다. 가입 화면은 dac7cb1 에서 이미 없앰).
-- 화면이 없어도 Supabase 가입 주소(auth/v1/signup)를 직접 부르면 이메일 계정이 생기므로, Auth 의 'Before User Created' 훅으로 막는다.
-- 훅을 켜기 전에 이미 있던 '메일 인증 대기' 이메일 계정은 훅을 거치지 않고 인증을 마칠 수 있다(새 계정이 생기지는 않음) —
--   20270101100000_unconfirmed_signup_cleanup 의 7일 정리가 이 계정들을 줄인다.
-- 이 파일이 하는 일: 훅 함수 hook_before_user_created(event) 를 만든다. 함수만으로는 아무것도 막지 않는다 —
--   대시보드 Authentication → Auth Hooks 에서 'Before User Created' 를 Postgres 함수 public.hook_before_user_created 로 켜야 동작한다.
-- 규칙: 새로 만들어지는 계정은 app_metadata.provider 가 kakao(대소문자 무시)이고 익명이 아닐 때만 통과. 나머지(email·phone·익명·값 없음,
--   그리고 나중에 대시보드에서 켤 수 있는 다른 외부 로그인·SSO·web3)는 모두 거절 — 대표 결정 '가입은 카카오만'과 정확히 맞춘다.
--   다른 로그인으로 가입을 받기로 하면 이 함수의 허용 값을 바꾸는 마이그레이션을 따로 만든다.
--   Supabase Auth(v2.197) 원본 확인: 공개 가입(signup)·매직링크·초대·generateLink 는 provider=email|phone, 외부 로그인은 provider=제공자 이름,
--   익명 가입은 provider 없음 + is_anonymous. 관리자 계정 만들기(auth.admin.createUser)는 이 훅을 부르지 않는다(관리자 계정·시험 픽스처는 그대로 된다).
--   훅은 '새 계정 생성' 때만 불린다 — 이미 있는 회원의 이메일 로그인·비밀번호 찾기·카카오 로그인은 영향 없음.
-- 되돌리기: supabase/rollback/20270101110000_block_email_signup_hook_down.sql(반드시 대시보드에서 훅을 먼저 끈 뒤 — 켜진 채 함수를 지우면 카카오 가입도 실패한다).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

CREATE FUNCTION public.hook_before_user_created(event jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $fn_hook_before_user_created$
DECLARE
  v_provider text := event #>> '{user,app_metadata,provider}';
BEGIN
  -- 입력 모양이 달라도 예외를 내지 않는다(예외가 나면 카카오 가입까지 실패하므로 jsonb 비교만 쓴다).
  -- (외부 로그인 흐름은 provider 값을 요청 그대로 저장하므로 대소문자를 무시한다.)
  IF COALESCE(lower(v_provider), '') <> 'kakao'
     OR event #> '{user,is_anonymous}' = 'true'::jsonb THEN
    RETURN jsonb_build_object('error', jsonb_build_object(
      'http_code', 403,
      'message', '회원가입은 카카오로만 할 수 있습니다.'
    ));
  END IF;
  RETURN '{}'::jsonb;
END;
$fn_hook_before_user_created$;

-- Auth 만 부른다(Supabase 문서의 훅 권한 방식).
REVOKE ALL ON FUNCTION public.hook_before_user_created(jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hook_before_user_created(jsonb) TO supabase_auth_admin;

-- VERIFY ------------------------------------------------------------------------------------------------------------
DO $verify_block_email_signup_hook$
DECLARE
  v_kakao jsonb := '{"metadata":{"name":"before-user-created"},"user":{"email":"a@b.c","phone":"","is_anonymous":false,"app_metadata":{"provider":"kakao","providers":["kakao"]}}}';
  v_email jsonb := '{"metadata":{"name":"before-user-created"},"user":{"email":"a@b.c","phone":"","is_anonymous":false,"app_metadata":{"provider":"email","providers":["email"]}}}';
  v_phone jsonb := '{"metadata":{"name":"before-user-created"},"user":{"email":"","phone":"821000000000","is_anonymous":false,"app_metadata":{"provider":"phone","providers":["phone"]}}}';
  v_anon  jsonb := '{"metadata":{"name":"before-user-created"},"user":{"email":"","phone":"","is_anonymous":true,"app_metadata":{}}}';
  v_kakao_anon jsonb := '{"metadata":{"name":"before-user-created"},"user":{"email":"","phone":"","is_anonymous":true,"app_metadata":{"provider":"kakao","providers":["kakao"]}}}';
  v_google jsonb := '{"metadata":{"name":"before-user-created"},"user":{"email":"a@b.c","phone":"","is_anonymous":false,"app_metadata":{"provider":"google","providers":["google"]}}}';
  v_web3   jsonb := '{"metadata":{"name":"before-user-created"},"user":{"email":"","phone":"","is_anonymous":false,"app_metadata":{"provider":"web3","providers":["web3"]}}}';
BEGIN
  IF to_regprocedure('public.hook_before_user_created(jsonb)') IS NULL
     OR NOT has_function_privilege('supabase_auth_admin', 'public.hook_before_user_created(jsonb)', 'EXECUTE')
     OR NOT has_schema_privilege('supabase_auth_admin', 'public', 'USAGE')
     OR has_function_privilege('anon', 'public.hook_before_user_created(jsonb)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.hook_before_user_created(jsonb)', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.hook_before_user_created(jsonb)', 'EXECUTE') THEN
    RAISE EXCEPTION 'VERIFY: hook_before_user_created EXECUTE';
  END IF;
  IF public.hook_before_user_created(v_kakao) IS DISTINCT FROM '{}'::jsonb
     OR public.hook_before_user_created(jsonb_set(v_kakao, '{user,app_metadata,provider}', '"Kakao"')) IS DISTINCT FROM '{}'::jsonb THEN
    RAISE EXCEPTION 'VERIFY: kakao must pass';
  END IF;
  IF public.hook_before_user_created(v_email) #>> '{error,http_code}' IS DISTINCT FROM '403'
     OR public.hook_before_user_created(v_phone) #>> '{error,http_code}' IS DISTINCT FROM '403'
     OR public.hook_before_user_created(v_anon) #>> '{error,http_code}' IS DISTINCT FROM '403'
     OR public.hook_before_user_created(v_kakao_anon) #>> '{error,http_code}' IS DISTINCT FROM '403'
     OR public.hook_before_user_created(v_google) #>> '{error,http_code}' IS DISTINCT FROM '403'
     OR public.hook_before_user_created(v_web3) #>> '{error,http_code}' IS DISTINCT FROM '403'
     OR public.hook_before_user_created('{}'::jsonb) #>> '{error,http_code}' IS DISTINCT FROM '403'
     OR public.hook_before_user_created(NULL) #>> '{error,http_code}' IS DISTINCT FROM '403' THEN
    RAISE EXCEPTION 'VERIFY: everything except kakao must be rejected';
  END IF;
END;
$verify_block_email_signup_hook$;
