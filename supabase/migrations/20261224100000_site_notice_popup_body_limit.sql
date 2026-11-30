-- 28번 묶음(먼저 가는 작은 변경): 공지 팝업 본문 한도 1200자 → 2000자(계획 docs/plan-bundle28-download-period.md 10-5 ④·Q27 (나)).
-- 왜: 30일 전 고지 팝업에 28번 내용(다운로드 기간·환불 기간 변경)을 실으면 본문이 약 1461자가 되어 지금 한도에 들어가지 않는다.
--   새 한도는 그 전체 판에 여유를 둔 값이다. 코드 상수 NOTICE_POPUP_BODY_MAX(src/lib/site-notice-popup.ts)와 같은 숫자여야 한다.
-- 하는 일: save_site_notice_popup 재정의 — 본문 한도 숫자 한 곳만 바꾼다(서명·권한·그 밖의 본문은 운영 정의 그대로).
-- 28번 본 마이그레이션(20261228100000)과 따로, 먼저 간다(팝업을 켜기 전 — 계획 10-3 일정표). 순서는 평소대로 코드 배포 → DB 적용이어도 되고
--   반대여도 회원 화면은 깨지지 않는다(옛 코드 + 새 DB 는 코드가 1200자에서 먼저 막고, 새 코드 + 옛 DB 는 DB 가 저장을 거절할 뿐이다).
-- 함수 지문은 md5(pg_get_functiondef(oid)). 사전 값이 바탕 값이나 이 파일의 새 값이 아니면 멈춘다. 표 잠금은 없다(함수 교체뿐).
-- 되돌리기: supabase/rollback/20261224100000_site_notice_popup_body_limit_down.sql(저장된 본문이 1200자를 넘으면 멈춘다).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DO $precheck_site_notice_popup_body_limit$
DECLARE
  v_sig constant text := 'public.save_site_notice_popup(uuid,integer,boolean,text,text,text,text,timestamp with time zone,timestamp with time zone)';
  v_md5 text;
BEGIN
  IF to_regprocedure(v_sig) IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: save_site_notice_popup missing';
  END IF;
  v_md5 := md5(pg_get_functiondef(to_regprocedure(v_sig)));
  IF v_md5 NOT IN ('c4087f5d50b51790fa494d928c279c57', '8a0c975b5c9c84517612486a62c86620') THEN
    RAISE EXCEPTION 'PRECHECK: save_site_notice_popup changed (%)', v_md5;
  END IF;
END;
$precheck_site_notice_popup_body_limit$;

CREATE OR REPLACE FUNCTION public.save_site_notice_popup(p_actor_id uuid, p_expected_revision integer, p_enabled boolean, p_title text, p_body text, p_link_url text, p_link_label text, p_starts_at timestamp with time zone, p_ends_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_save_site_notice_popup$
DECLARE
  v_old jsonb;
  v_new jsonb;
  v_title text;
  v_body text;
  v_link text;
  v_label text;
  v_old_rev integer;
  v_sha text;
  v_now timestamptz := now();
  v_saved_at timestamptz;
  v_visible_before boolean;
  v_visible_after boolean;
  v_audit uuid;
BEGIN
  IF p_actor_id IS NULL THEN
    RAISE EXCEPTION 'NOTICE_POPUP_ACTOR_NOT_OWNER';
  END IF;
  -- ① 행위자(대표) ② 설정 행
  PERFORM 1 FROM public.profiles p
   WHERE p.id = p_actor_id AND p.is_admin IS TRUE AND p.admin_role = 'owner'
     FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOTICE_POPUP_ACTOR_NOT_OWNER';
  END IF;

  SELECT s.value INTO v_old FROM public.system_settings s WHERE s.key = 'site_notice_popup' FOR UPDATE;
  IF NOT FOUND OR v_old IS NULL THEN
    RAISE EXCEPTION 'NOTICE_POPUP_NOT_FOUND';
  END IF;
  v_old_rev := (v_old ->> 'revision')::integer;
  IF p_expected_revision IS NULL OR v_old_rev IS DISTINCT FROM p_expected_revision THEN
    RAISE EXCEPTION 'NOTICE_POPUP_REVISION_CONFLICT';
  END IF;

  -- 다듬기: CRLF → LF, 앞뒤 공백
  v_title := regexp_replace(replace(coalesce(p_title, ''), E'\r\n', E'\n'), '^\s+|\s+$', '', 'g');
  v_body := regexp_replace(replace(coalesce(p_body, ''), E'\r\n', E'\n'), '^\s+|\s+$', '', 'g');
  v_link := nullif(regexp_replace(replace(coalesce(p_link_url, ''), E'\r\n', E'\n'), '^\s+|\s+$', '', 'g'), '');
  v_label := nullif(regexp_replace(replace(coalesce(p_link_label, ''), E'\r\n', E'\n'), '^\s+|\s+$', '', 'g'), '');

  IF p_enabled IS NULL THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: enabled';
  END IF;
  IF char_length(v_title) NOT BETWEEN 1 AND 60 OR v_title ~ '[\r\n]' THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: title';
  END IF;
  IF char_length(v_body) NOT BETWEEN 1 AND 2000 THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: body';
  END IF;
  -- 링크는 사이트 안 주소만: '/' 로 시작, '//'·'/\' 로 시작하지 않음(밖 주소로 해석됨), 공백·제어문자 없음, 200자 이하
  -- (밖 주소·javascript: 는 '/' 로 시작하지 않아 걸림). 관리자 화면 검사 isAllowedNoticeLink 와 같은 규칙.
  IF v_link IS NOT NULL AND (left(v_link, 1) <> '/' OR left(v_link, 2) IN ('//', '/\')
                             OR v_link ~ '[[:space:][:cntrl:]]' OR char_length(v_link) > 200) THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: linkUrl';
  END IF;
  IF v_link IS NULL THEN
    v_label := NULL;
  ELSIF v_label IS NULL OR char_length(v_label) > 20 OR v_label ~ '[\r\n]' THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: linkLabel';
  END IF;
  IF p_starts_at IS NOT NULL AND p_ends_at IS NOT NULL AND p_ends_at <= p_starts_at THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: endsAt';
  END IF;
  IF p_enabled AND (p_ends_at IS NULL OR p_ends_at <= v_now) THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: endsAt';
  END IF;

  -- 바뀐 것이 없으면 그대로 돌려준다(기록 없음).
  IF (v_old -> 'enabled') = to_jsonb(p_enabled)
     AND v_old ->> 'title' IS NOT DISTINCT FROM v_title
     AND v_old ->> 'body' IS NOT DISTINCT FROM v_body
     AND v_old ->> 'linkUrl' IS NOT DISTINCT FROM v_link
     AND v_old ->> 'linkLabel' IS NOT DISTINCT FROM v_label
     AND (v_old ->> 'startsAt')::timestamptz IS NOT DISTINCT FROM p_starts_at
     AND (v_old ->> 'endsAt')::timestamptz IS NOT DISTINCT FROM p_ends_at THEN
    RETURN jsonb_build_object('changed', false, 'value', v_old, 'auditId', NULL);
  END IF;

  v_sha := public.site_notice_popup_content_sha256(v_title, v_body, v_link, v_label);
  v_new := jsonb_build_object(
    'enabled', p_enabled,
    'title', v_title,
    'body', v_body,
    'linkUrl', v_link,
    'linkLabel', v_label,
    'startsAt', to_jsonb(p_starts_at),
    'endsAt', to_jsonb(p_ends_at),
    'contentSha256', v_sha,
    'revision', v_old_rev + 1);

  v_visible_before := (v_old -> 'enabled') = 'true'::jsonb
    AND ((v_old ->> 'startsAt') IS NULL OR (v_old ->> 'startsAt')::timestamptz <= v_now)
    AND (v_old ->> 'endsAt') IS NOT NULL AND v_now < (v_old ->> 'endsAt')::timestamptz;
  v_visible_after := p_enabled AND (p_starts_at IS NULL OR p_starts_at <= v_now) AND p_ends_at IS NOT NULL AND v_now < p_ends_at;

  UPDATE public.system_settings SET value = v_new, updated_at = v_now WHERE key = 'site_notice_popup';

  -- saved_at 은 clock_timestamp(): 한 거래 안의 여러 저장도 순서가 생긴다(4-3 끊김 판정).
  v_saved_at := clock_timestamp();
  v_audit := public.record_admin_audit(p_actor_id, 'site_notice_popup_save', 'system_settings', 'site_notice_popup', NULL, NULL, NULL,
    jsonb_build_object(
      'revision_before', v_old_rev,
      'revision_after', v_old_rev + 1,
      'before', v_old,
      'after', v_new,
      'content_sha256_before', v_old ->> 'contentSha256',
      'content_sha256_after', v_sha,
      'content_changed', (v_old ->> 'contentSha256') IS DISTINCT FROM v_sha,
      'visible_before', v_visible_before,
      'visible_after', v_visible_after,
      'exposure_starts_at', CASE WHEN p_enabled THEN to_jsonb(GREATEST(v_now, p_starts_at)) ELSE 'null'::jsonb END,
      'saved_at', to_jsonb(v_saved_at)),
    NULL);
  IF v_audit IS NULL THEN
    RAISE EXCEPTION 'NOTICE_POPUP_AUDIT_FAILED';
  END IF;

  RETURN jsonb_build_object('changed', true, 'value', v_new, 'auditId', v_audit);
END;
$fn_save_site_notice_popup$;

DO $verify_site_notice_popup_body_limit$
DECLARE
  v_fn constant text := 'public.save_site_notice_popup(uuid,integer,boolean,text,text,text,text,timestamp with time zone,timestamp with time zone)';
BEGIN
  IF md5(pg_get_functiondef(to_regprocedure(v_fn))) <> '8a0c975b5c9c84517612486a62c86620' THEN
    RAISE EXCEPTION 'VERIFY: save_site_notice_popup md5 (%)', md5(pg_get_functiondef(to_regprocedure(v_fn)));
  END IF;
  -- 권한은 그대로: SECURITY DEFINER + search_path 고정, service_role 만
  IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)) IS NOT TRUE
     OR NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn) AND 'search_path=public, pg_temp' = ANY (p.proconfig))
     OR NOT has_function_privilege('service_role', v_fn, 'EXECUTE')
     OR has_function_privilege('anon', v_fn, 'EXECUTE') OR has_function_privilege('authenticated', v_fn, 'EXECUTE') THEN
    RAISE EXCEPTION 'VERIFY: save_site_notice_popup must stay SECURITY DEFINER, service_role only';
  END IF;
END;
$verify_site_notice_popup_body_limit$;

NOTIFY pgrst, 'reload schema';
