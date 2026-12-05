-- 대표(owner) 역할 주기: 대표 관리자가 관리자 계정 화면에서 일반 관리자 계정을 대표로 지정한다(2026-12-05 대표 요청).
-- 선행: 20261117120000_admin_permission_grants_replace(같은 모양의 revoke_admin_account), 20261117130000_admin_role_constraints.
-- 이 파일은 추가만 한다. 기존 표·정책·함수는 바꾸지 않는다.
-- 만드는 것:
--   grant_admin_owner(행위자, 대상)  대상 일반 관리자를 대표로 바꾸고(admin_role='owner') 받아 둔 권한 행을 지운 뒤(대표는 모든 권한 — 남겨 둘 이유가 없다)
--                                    지운 권한 목록을 작업 기록 1행에 남긴다. 한 트랜잭션.
-- 확인(revoke_admin_account 와 같은 규칙): service_role 만 부른다. 행위자는 대표(행을 FOR SHARE 로 잠그며 확인), 대상은 일반 관리자, 본인은 대상 아님.
--   대표를 내리는(강등) 길은 만들지 않는다 — 대표가 늘기만 하므로 '마지막 대표' 트리거(keep_admin_owner)와 부딪치지 않는다.
-- 잠금 순서: 대상의 권한 행 → 대상의 프로필 행(revoke_admin_account 와 같다).
-- 예외 이름: ADMIN_PERMISSION_INVALID_ARGUMENT / ADMIN_PERMISSION_SELF_NOT_ALLOWED / ADMIN_PERMISSION_ACTOR_NOT_OWNER / ADMIN_PERMISSION_TARGET_NOT_STAFF
-- 순서: 코드 배포보다 먼저 적용한다. 코드가 먼저 배포되면 [대표로 지정]이 오류 안내로 끝난다(아무것도 바뀌지 않는다).
-- 되돌리기: supabase/rollback/20261231100000_admin_owner_grant_down.sql(이미 대표가 된 계정은 그대로 둔다).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

CREATE FUNCTION public.grant_admin_owner(p_actor_id uuid, p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_grant_admin_owner$
DECLARE
  v_is_admin boolean;
  v_role text;
  v_email text;
  v_before jsonb;
BEGIN
  IF p_actor_id IS NULL OR p_user_id IS NULL THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  IF p_actor_id = p_user_id THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_SELF_NOT_ALLOWED';
  END IF;
  PERFORM 1 FROM public.profiles p
   WHERE p.id = p_actor_id AND p.is_admin IS TRUE AND p.admin_role = 'owner'
     FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_ACTOR_NOT_OWNER';
  END IF;

  PERFORM 1 FROM public.admin_permission_grants g WHERE g.user_id = p_user_id FOR UPDATE;
  SELECT p.is_admin, p.admin_role, p.email
    INTO v_is_admin, v_role, v_email
    FROM public.profiles p
   WHERE p.id = p_user_id
     FOR UPDATE;
  IF NOT FOUND OR v_is_admin IS NOT TRUE OR v_role IS DISTINCT FROM 'staff' THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_TARGET_NOT_STAFF';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('permission', g.permission, 'limits', g.limits) ORDER BY g.permission), '[]'::jsonb)
    INTO v_before
    FROM public.admin_permission_grants g
   WHERE g.user_id = p_user_id;

  DELETE FROM public.admin_permission_grants g WHERE g.user_id = p_user_id;
  UPDATE public.profiles p
     SET admin_role = 'owner'
   WHERE p.id = p_user_id;

  PERFORM public.record_admin_audit(
    p_actor_id,
    'admin_account_grant_owner',
    'admin_account',
    p_user_id::text,
    NULL,
    NULL,
    NULL,
    jsonb_build_object('target_email', v_email, 'before', v_before),
    NULL
  );

  RETURN jsonb_build_object('before', v_before);
END;
$fn_grant_admin_owner$;

REVOKE ALL ON FUNCTION public.grant_admin_owner(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.grant_admin_owner(uuid, uuid) TO service_role;
