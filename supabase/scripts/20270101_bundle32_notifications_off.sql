-- 32번 묶음 끄기 스크립트(계획 13-3 ①'): 회원 알림 문구(member_notification_texts.kinds)에서 회원권 3종류를 뺀다.
-- 근거: 계획 docs/plan-bundle32-annual-pass.md 9-1·13-1(끄기 행)·13-3 ①'·14-1 ㉓. 28번 끄기(20261228_bundle28_periods_off.sql 155-239줄)와 같은 방식. 마이그레이션이 아니다.
-- 왜 필요한가: 시행 스크립트(20270101_bundle32_content_draft.sql)로 회원권 종류 값이 들어간 뒤 코드를 32번 전으로 되돌리면, 옛 parseMemberNotificationTexts 가
--   모르는 종류 키를 보고 문구 전체를 읽지 못해 충전 완료·충전/자료 환불·문의 답변 등 모든 회원 알림이 조용히 멈춘다(src/lib/member-notifications.ts:33-36).
--   이어서 M2 down 이 옛 member_notification_texts_problem(c310527f…)을 되살리면 남은 값이 'kinds' 검사에 걸려 관리자 알림 문구 저장도 모두 거절된다.
-- 되돌릴 때의 순서(계획 13-3): ① 판매 끔(국어·영어 sales_enabled=false)·헤더 링크 삭제 → ①' 이 스크립트 → ② 코드를 32번 전으로 되돌려 배포·확인 → ③ M5 down → M4 down → M3 down → M2 down → M1 down.
--   되돌리기 조건(13-3): market_pass_orders·market_pass_grants·pass_file 다운로드 기록·market_pass_checkout_acks 가 모두 0건일 때만(이 스크립트는 그 조건을 보지 않는다 —
--   회원권 주문이 생긴 뒤에는 되돌리지 말고 판매 끔 + 앞으로 고치기). M2 down 사전 확인이 이 3종류가 남아 있으면 PASS_DOWN_BLOCKED_NOTIFICATION_KINDS 로 멈춘다.
--   32번 코드가 그대로 떠 있을 때 돌려도 안전하다(32번 코드는 이 3종류를 '값에 없어도 되는 종류'로 본다 — 없으면 그 알림만 보내지 않는다).
-- 실행 방식: 운영 SQL 편집기(postgres)에서 파일 전체를 한 번에 실행한다(대표 승인 뒤). [실행 직전 채움] c_mode 가 비어 있으면 멈춘다.
--   실행 전부터 끝까지 관리자 '알림' 문구 저장 금지.
-- 하는 일: member_notification_texts 를 FOR UPDATE 로 읽어 kinds 에서 회원권 3종류만 빼고 revision +1. 지운 글은 작업 기록에 남긴다(다시 켤 때 참고).
--   3종류가 하나도 없으면 NOTICE 만 내고 끝난다(되풀이 안전). market_pass_content(회원 문구)는 건드리지 않는다(옛 코드가 읽지 않는다 — M2 down 이 지운다).
-- 사전 검사: 함수 2개가 M2 값, 서명할 대표 계정, 뺀 값이 지금 검사를 통과.
-- VERIFY: 3종류 없음 + member_notification_texts_problem(새 값) IS NULL + 다른 종류·다른 키 변화 없음 + revision +1 + 작업 기록 1행.
-- 작업 기록: member_notification_texts_update(bundle 'bundle32_notifications_off').
-- 화면 캐시: 알림 문구는 60초 캐시 — ② 코드 되돌리기는 이 스크립트가 끝나고 60초 뒤에 한다.
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DO $bundle32_notifications_off$
DECLARE
  -- [실행 직전 채움] ---------------------------------------------------------------------------------------------
  c_mode constant text := NULL;                 -- 'apply'
  -- -------------------------------------------------------------------------------------------------------------
  c_tag constant text := 'B32_NOTIFICATIONS_OFF';
  -- 빼는 종류(정확히 회원권 3종류 — DB member_notification_texts_problem 의 v_kinds 끝 3개). 다른 종류는 건드리지 않는다.
  c_kind_keys constant text[] := ARRAY['marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected'];
  -- M2(20270102101000_market_pass_core.sql) 적용 뒤 값. 뒤 묶음이 이 함수들을 다시 정의하면 여기와 시행 스크립트를 함께 고친다.
  c_functions constant text[][] := ARRAY[
    ARRAY['public.member_notification_texts_problem(jsonb)', '10b1a8055ca3a4124242386e50a851c4'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77']
  ];
  v_actor uuid;
  v_texts jsonb;
  v_texts_new jsonb;
  v_saved jsonb;
  v_removed jsonb;
  v_revision integer;
  v_started constant timestamptz := clock_timestamp();
  i integer;
BEGIN
  IF c_mode IS DISTINCT FROM 'apply' THEN
    RAISE EXCEPTION '%: set c_mode to apply', c_tag;
  END IF;
  FOR i IN 1 .. array_length(c_functions, 1) LOOP
    IF to_regprocedure(c_functions[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(c_functions[i][1]))) <> c_functions[i][2] THEN
      RAISE EXCEPTION '%: % is not the expected definition', c_tag, c_functions[i][1];
    END IF;
  END LOOP;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;
  SELECT s.value INTO v_texts FROM public.system_settings s WHERE s.key = 'member_notification_texts' FOR UPDATE;
  IF v_texts IS NULL OR jsonb_typeof(v_texts -> 'kinds') IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION '%: member_notification_texts missing', c_tag;
  END IF;
  SELECT COALESCE(jsonb_object_agg(k.key, k.value), '{}'::jsonb) INTO v_removed
    FROM jsonb_each(v_texts -> 'kinds') k WHERE k.key = ANY (c_kind_keys);
  IF v_removed = '{}'::jsonb THEN
    RAISE NOTICE 'B32_NOTIFICATIONS_OFF: no market pass kinds in member_notification_texts — nothing to remove (revision %)', v_texts ->> 'revision';
    RETURN;
  END IF;

  v_revision := (v_texts ->> 'revision')::integer;
  v_texts_new := jsonb_set(jsonb_set(v_texts, '{kinds}', (v_texts -> 'kinds') - c_kind_keys), '{revision}', to_jsonb(v_revision + 1));
  IF public.member_notification_texts_problem(v_texts_new) IS NOT NULL THEN
    RAISE EXCEPTION '%: member_notification_texts without the market pass kinds is invalid at %', c_tag, public.member_notification_texts_problem(v_texts_new);
  END IF;
  UPDATE public.system_settings SET value = v_texts_new, updated_at = now() WHERE key = 'member_notification_texts';
  PERFORM public.record_admin_audit(v_actor, 'member_notification_texts_update', 'system_settings', 'member_notification_texts', NULL, NULL,
    '32번 끄기: 회원권 알림 종류 빼기 — SQL 스크립트 supabase/scripts/20270101_bundle32_notifications_off.sql',
    jsonb_build_object('bundle', 'bundle32_notifications_off', 'revision_before', v_revision, 'revision_after', v_revision + 1,
                       'changes', (SELECT jsonb_agg(jsonb_build_object('path', 'kinds.' || k.key || '.' || f.key, 'before', f.value, 'after', NULL)
                                                    ORDER BY k.key, f.key)
                                     FROM jsonb_each(v_removed) k, jsonb_each(k.value) f),
                       'saved_at', to_jsonb(clock_timestamp())), NULL);

  -- VERIFY ---------------------------------------------------------------------------------------------------------
  SELECT s.value INTO v_saved FROM public.system_settings s WHERE s.key = 'member_notification_texts';
  IF (v_saved -> 'kinds') ?| c_kind_keys
     OR public.member_notification_texts_problem(v_saved) IS NOT NULL
     OR (v_saved -> 'kinds') IS DISTINCT FROM ((v_texts -> 'kinds') - c_kind_keys)
     OR (v_saved - 'kinds' - 'revision') IS DISTINCT FROM (v_texts - 'kinds' - 'revision')
     OR (v_saved ->> 'revision')::integer IS DISTINCT FROM v_revision + 1 THEN
    RAISE EXCEPTION 'VERIFY: member_notification_texts (the market pass kinds must be gone, nothing else may change)';
  END IF;
  IF (SELECT count(*) FROM public.admin_audit_log WHERE action = 'member_notification_texts_update' AND details ->> 'bundle' = 'bundle32_notifications_off'
       AND (details ->> 'saved_at')::timestamptz >= v_started) <> 1 THEN
    RAISE EXCEPTION 'VERIFY: audit row';
  END IF;
  RAISE NOTICE 'B32_NOTIFICATIONS_OFF OK: removed kinds % — member_notification_texts revision % → %',
    (SELECT string_agg(k, ', ' ORDER BY k) FROM jsonb_object_keys(v_removed) k), v_revision, v_revision + 1;
END;
$bundle32_notifications_off$;

COMMIT;

-- 확인 조회(읽기만): 편집 번호와 남은 회원권 종류 수(0 이어야 한다)
SELECT s.value -> 'revision' AS notification_revision,
       (SELECT count(*) FROM jsonb_object_keys(s.value -> 'kinds') k
         WHERE k IN ('marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected')) AS pass_kinds_left
  FROM public.system_settings s WHERE s.key = 'member_notification_texts';
