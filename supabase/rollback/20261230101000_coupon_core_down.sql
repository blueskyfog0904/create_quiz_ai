-- 30번 묶음 M2 되돌리기: 쿠폰 표 9개·함수·트리거·설정 2키를 없애고 권한 교체 함수를 28번 정의로(supabase/migrations/20261230101000_coupon_core.sql 의 반대, 계획 8-3).
-- 되돌리기 순서(계획 8-3): ① redeemEnabled=false → ② 코드를 30번 전으로 되돌려 배포·확인 → ③ M4 down → M3 down → M2 down(이 파일) → M1 down.
-- 쿠폰 지급이 하나라도 있으면 멈춘다(COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS) — 원장에 쿠폰 원천이 남은 채 함수만 지우면 회수 수단이 사라진다.
--   시험 쿠폰을 한 번이라도 받으면 이 파일은 영구히 막힌다(원장은 추가 전용 — 계획 8-3). 그 뒤의 대응은 스위치 끄기·중지·회수·코드 수정뿐이다.
-- 지우지 않는 것(28번 down 관례): admin_permission_grants 의 coupons.* 권한 행(coupons.limits.manage 포함 — 옛 코드는 모르는 권한 값을 무시한다),
--   admin_events 의 coupon_policy_changed 행(추가 전용 표), admin_audit_log 의 쿠폰 작업 기록. 그래서 이 파일은 행위자가 필요 없고 작업 기록도 남기지 않는다.
--   다시 적용하면 남아 있던 coupons.* 권한이 그대로 살아난다 — 실행 기록에 적는다.
-- 바꾸기 전에 지금 정의가 M2 가 만든 지문인지 확인하고, 다르면 멈춘다(29번 down 관례). 기존 표를 강하게 잠그지 않는다(설정 키 DELETE — ROW EXCLUSIVE).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

-- 0. 사전 확인
DO $precheck_coupon_core_down$
DECLARE
  -- M2 가 만든 함수(권한 교체 함수 포함)의 지문
  v_fn text[][] := ARRAY[
    ARRAY['public.coupon_normalize_code(text)', 'c93ef7cca155ac9d176a9c1dfe50f66f'],
    ARRAY['public.coupon_generate_code()', '870233ad1c3eb1a319910d73795fb9d2'],
    ARRAY['public.coupon_policy_valid(jsonb)', '324364612dff704b0861d2f604b8dc9d'],
    ARRAY['public.coupon_policy_value()', '1f84d9f21e2db8db5578a4c495f32628'],
    ARRAY['public.coupon_revoke_batch_size()', '73274a1def80a24b48d948cd8d371c73'],
    ARRAY['public.coupon_content_value()', 'e002b594ae2f85375dacb7a2b3f5ac72'],
    ARRAY['public.coupon_content_valid(jsonb)', '4f51d796146b14fee85cad6affca3e8d'],
    ARRAY['public.coupon_ledger_description(text,integer)', '6b9438714997380516df9660dc041ffa'],
    ARRAY['public.coupon_actor_allowed(uuid,text)', '8574c9b590e6ea37fcaf41f5876091cd'],
    ARRAY['public.coupon_actor_is_owner(uuid)', '9e82b6c01e373854657156ed108bda16'],
    ARRAY['public.coupon_record_attempt(uuid,text,text,uuid)', '4f925329fdaed595ec023409e488eec9'],
    ARRAY['public.coupon_insert_codes(uuid,uuid,integer,text)', 'bd592c83f251b41ff535d9a583cd3765'],
    ARRAY['public.coupon_create_existing(text,uuid,text,text,integer,integer,integer,boolean)', 'fffd91b16d5145409bbe41e9611c1135'],
    ARRAY['public.coupon_take_existing(text,uuid,uuid,integer,uuid,text)', '5cb5a5fbf93c5ee34359c65c8a443e90'],
    ARRAY['public.coupon_revoke_existing(text,uuid,uuid,uuid)', '901f302f968be8b3e54dc69f37ce594f'],
    ARRAY['public.guard_coupon_code_mutation()', '8f7da197f1598f5be3cab7cdf6cb259f'],
    ARRAY['public.guard_coupon_distribution_mutation()', '957c74d7bf710fef40632472dc9a9c05'],
    ARRAY['public.guard_coupon_redemption_mutation()', '45303bca8f5f439f2332754e2fb4a997'],
    ARRAY['public.guard_coupon_append_only()', 'c86d22e72757b761f1716e0840a26475'],
    ARRAY['public.create_coupon(uuid,text,text,integer,integer,integer,integer,boolean,timestamp with time zone,timestamp with time zone,text,text,jsonb)', '79f239de40601765fcb6f422462bde38'],
    ARRAY['public.generate_coupon_codes(uuid,uuid,integer,text,text,jsonb)', '40f44f74fa931838b05d451bb95d4221'],
    ARRAY['public.take_coupon_codes(uuid,uuid,integer,text,uuid,text,text,jsonb)', 'c0fa51018cec5c5c2ecfd5b4e07be06e'],
    ARRAY['public.set_coupon_distribution_assignee(uuid,uuid,integer,uuid,text,text,jsonb)', 'fb47a9ef49333f3b561968eb83f18d89'],
    ARRAY['public.cancel_coupon_code_distribution(uuid,uuid[],text,jsonb)', '506b0d42761156262a0941c5ea590e86'],
    ARRAY['public.reveal_taken_coupon_codes(uuid,uuid,uuid,jsonb)', 'c84cf6d9e0be3031d7635fb63a9a9103'],
    ARRAY['public.set_coupon_status(uuid,uuid,text,text,jsonb)', '404852d7987bdb7058e5a89851be6d9c'],
    ARRAY['public.revoke_coupon_credits(uuid,uuid,uuid,text,text,jsonb)', '835d511a18195a6f656cb66ed2b723ae'],
    ARRAY['public.set_coupon_policy(uuid,integer,jsonb,text,jsonb)', '34e667d283cc321befadd242d07ebee7'],
    ARRAY['public.save_coupon_content(uuid,integer,jsonb,jsonb)', '8679d4a7db9e948539f12095545eb496'],
    ARRAY['public.redeem_coupon(uuid,text,uuid,jsonb)', '171b7e24a1316db33a4ba6b514f36494'],
    ARRAY['public.get_coupon_detail(uuid,uuid)', 'e1d940ea7fc94cbe54c8516a0f98a903'],
    ARRAY['public.list_coupon_distributions(uuid,uuid,integer,integer)', 'd9a2be4ef825424b7887e029248e1101'],
    ARRAY['public.list_coupon_codes(uuid,uuid,text,text,integer,integer)', '7aa347a6499c1cc820143926b95c2465'],
    ARRAY['public.preview_coupon_revoke(uuid,uuid,uuid)', '8d1f742d8acf94c4c56ca857cca27a42'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', '1d0618b71a092534084c2498e94fe718']
  ];
  i integer;
BEGIN
  IF to_regclass('public.coupon_redemptions') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: M2 (20261230101000) not applied';
  END IF;
  IF EXISTS (SELECT 1 FROM public.coupon_redemptions) THEN
    RAISE EXCEPTION 'COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS';
  END IF;
  -- M4·M3 가 먼저 되돌려졌다: 수령 표에서 기존 표로 가는 FK 없음(5회차 minor), M3 함수 없음
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
                AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass)) THEN
    RAISE EXCEPTION 'PRECHECK: run M4 down (20261230103000) first';
  END IF;
  IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public' AND p.proname IN ('credit_source_origin_category', 'list_coupon_lineage_sources', 'market_order_credit_origin_split')) <> 0 THEN
    RAISE EXCEPTION 'PRECHECK: run M3 down (20261230102000) first';
  END IF;
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_fn[i][1]))) IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % is not the bundle 30 M2 definition', v_fn[i][1];
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.source_category = 'coupon') THEN
    RAISE EXCEPTION 'COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS';
  END IF;
END;
$precheck_coupon_core_down$;

-- 1. 권한 교체 함수: 28번 정의(aa41cfbf…) 그대로
CREATE OR REPLACE FUNCTION public.replace_admin_permission_grants(p_actor_id uuid, p_user_id uuid, p_grants jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_replace_admin_permission_grants$
DECLARE
  v_is_admin boolean;
  v_role text;
  v_email text;
  v_before jsonb;
  v_after jsonb;
BEGIN
  IF p_actor_id IS NULL OR p_user_id IS NULL OR p_grants IS NULL OR jsonb_typeof(p_grants) <> 'array' THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  IF p_actor_id = p_user_id THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_SELF_NOT_ALLOWED';
  END IF;
  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_grants) AS g
     WHERE jsonb_typeof(g) <> 'object'
        OR jsonb_typeof(g -> 'permission') IS DISTINCT FROM 'string'
        OR btrim(g ->> 'permission') = ''
        OR (g ? 'limits' AND jsonb_typeof(g -> 'limits') <> 'object')
  ) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  IF (SELECT count(DISTINCT btrim(g ->> 'permission')) <> count(*) FROM jsonb_array_elements(p_grants) AS g) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  -- 한도 값은 1 이상 2147483647 이하의 정수만(앱 ADMIN_PERMISSION_LIMIT_MAX와 같은 값). 지급 함수가 integer로 비교한다.
  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_grants) AS g,
           jsonb_each(COALESCE(g -> 'limits', '{}'::jsonb)) AS l(limit_key, limit_value)
     WHERE jsonb_typeof(l.limit_value) <> 'number'
        OR (l.limit_value #>> '{}')::numeric <> trunc((l.limit_value #>> '{}')::numeric)
        OR (l.limit_value #>> '{}')::numeric < 1
        OR (l.limit_value #>> '{}')::numeric > 2147483647
  ) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  -- 코드 목록(src/lib/admin-permissions.ts ADMIN_PERMISSIONS)과 같은 이름만 받는다.
  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_grants) AS g
     WHERE NOT (btrim(g ->> 'permission') = ANY (ARRAY[
       'support.manage', 'content.manage', 'orders.view', 'members.view', 'credits.view',
       'credits.grant', 'credits.revoke', 'refunds.market', 'refunds.payment',
       'products.edit', 'products.delete', 'storefront.edit', 'reviews.manage',
       'pricing.manage', 'site.manage', 'reports.view', 'credits.limits.manage',
       'members.memo', 'members.suspend', 'purchase.periods.manage'
     ]::text[]))
  ) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_UNKNOWN';
  END IF;

  -- 행위자 확인은 행을 잠그며 한다(FOR SHARE): 확인한 직후 그 대표가 삭제·강등되는 틈을 막는다.
  PERFORM 1 FROM public.profiles p
   WHERE p.id = p_actor_id AND p.is_admin IS TRUE AND p.admin_role = 'owner'
     FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_ACTOR_NOT_OWNER';
  END IF;

  -- 잠금: 권한 행 → 프로필 행. 같은 계정의 동시 저장·해제는 프로필 행에서 차례를 기다린다.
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

  INSERT INTO public.admin_permission_grants (user_id, permission, limits, granted_by)
  SELECT p_user_id, btrim(g ->> 'permission'), COALESCE(g -> 'limits', '{}'::jsonb), p_actor_id
    FROM jsonb_array_elements(p_grants) AS g;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('permission', g.permission, 'limits', g.limits) ORDER BY g.permission), '[]'::jsonb)
    INTO v_after
    FROM public.admin_permission_grants g
   WHERE g.user_id = p_user_id;

  PERFORM public.record_admin_audit(
    p_actor_id,
    'admin_permissions_replace',
    'admin_account',
    p_user_id::text,
    NULL,
    NULL,
    NULL,
    jsonb_build_object('target_email', v_email, 'before', v_before, 'after', v_after),
    NULL
  );

  RETURN jsonb_build_object('before', v_before, 'after', v_after);
END;
$fn_replace_admin_permission_grants$;

-- 2. 서로 참조하는 FK 2개 → 표(만든 역순 — 배정 이력은 배포보다 먼저)
ALTER TABLE public.coupon_codes DROP CONSTRAINT coupon_codes_redemption_id_fkey;
ALTER TABLE public.coupon_redemptions DROP CONSTRAINT coupon_redemptions_revocation_id_fkey;
DROP TABLE public.coupon_redeem_attempts;
DROP TABLE public.coupon_revocation_items;
DROP TABLE public.coupon_revocations;
DROP TABLE public.coupon_redemptions;
DROP TABLE public.coupon_codes;
DROP TABLE public.coupon_distribution_assignments;
DROP TABLE public.coupon_distributions;
DROP TABLE public.coupon_code_batches;
DROP TABLE public.coupons;

-- 3. 함수(표의 트리거가 먼저 사라졌으므로 트리거 함수도 지울 수 있다)
DROP FUNCTION public.preview_coupon_revoke(uuid,uuid,uuid);
DROP FUNCTION public.list_coupon_codes(uuid,uuid,text,text,integer,integer);
DROP FUNCTION public.list_coupon_distributions(uuid,uuid,integer,integer);
DROP FUNCTION public.get_coupon_detail(uuid,uuid);
DROP FUNCTION public.redeem_coupon(uuid,text,uuid,jsonb);
DROP FUNCTION public.save_coupon_content(uuid,integer,jsonb,jsonb);
DROP FUNCTION public.set_coupon_policy(uuid,integer,jsonb,text,jsonb);
DROP FUNCTION public.revoke_coupon_credits(uuid,uuid,uuid,text,text,jsonb);
DROP FUNCTION public.set_coupon_status(uuid,uuid,text,text,jsonb);
DROP FUNCTION public.reveal_taken_coupon_codes(uuid,uuid,uuid,jsonb);
DROP FUNCTION public.cancel_coupon_code_distribution(uuid,uuid[],text,jsonb);
DROP FUNCTION public.set_coupon_distribution_assignee(uuid,uuid,integer,uuid,text,text,jsonb);
DROP FUNCTION public.take_coupon_codes(uuid,uuid,integer,text,uuid,text,text,jsonb);
DROP FUNCTION public.generate_coupon_codes(uuid,uuid,integer,text,text,jsonb);
DROP FUNCTION public.create_coupon(uuid,text,text,integer,integer,integer,integer,boolean,timestamp with time zone,timestamp with time zone,text,text,jsonb);
DROP FUNCTION public.guard_coupon_append_only();
DROP FUNCTION public.guard_coupon_redemption_mutation();
DROP FUNCTION public.guard_coupon_distribution_mutation();
DROP FUNCTION public.guard_coupon_code_mutation();
DROP FUNCTION public.coupon_revoke_existing(text,uuid,uuid,uuid);
DROP FUNCTION public.coupon_take_existing(text,uuid,uuid,integer,uuid,text);
DROP FUNCTION public.coupon_create_existing(text,uuid,text,text,integer,integer,integer,boolean);
DROP FUNCTION public.coupon_insert_codes(uuid,uuid,integer,text);
DROP FUNCTION public.coupon_record_attempt(uuid,text,text,uuid);
DROP FUNCTION public.coupon_actor_is_owner(uuid);
DROP FUNCTION public.coupon_actor_allowed(uuid,text);
DROP FUNCTION public.coupon_ledger_description(text,integer);
DROP FUNCTION public.coupon_content_valid(jsonb);
DROP FUNCTION public.coupon_content_value();
DROP FUNCTION public.coupon_revoke_batch_size();
DROP FUNCTION public.coupon_policy_value();
DROP FUNCTION public.coupon_policy_valid(jsonb);
DROP FUNCTION public.coupon_generate_code();
DROP FUNCTION public.coupon_normalize_code(text);

-- 4. 설정 2키(쓰기 막기 정책은 M1 down 이 없앤다)
DELETE FROM public.system_settings WHERE key IN ('coupon_policy', 'coupon_content');

-- 5. VERIFY
DO $verify_coupon_core_down$
DECLARE
  v_name text;
BEGIN
  IF md5(pg_get_functiondef('public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure)) IS DISTINCT FROM 'aa41cfbf523fc1a4f93aac37641476a9'
     OR (SELECT p.proacl::text FROM pg_proc p WHERE p.oid = 'public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure)
        IS DISTINCT FROM '{postgres=X/postgres,service_role=X/postgres}' THEN
    RAISE EXCEPTION 'VERIFY: replace_admin_permission_grants not restored';
  END IF;
  FOREACH v_name IN ARRAY ARRAY['coupons', 'coupon_codes', 'coupon_code_batches', 'coupon_distributions', 'coupon_distribution_assignments',
                                'coupon_redemptions', 'coupon_revocations', 'coupon_revocation_items', 'coupon_redeem_attempts'] LOOP
    IF to_regclass('public.' || v_name) IS NOT NULL THEN
      RAISE EXCEPTION 'VERIFY: table % still exists', v_name;
    END IF;
  END LOOP;
  FOREACH v_name IN ARRAY ARRAY['coupon_normalize_code', 'coupon_generate_code', 'coupon_policy_valid', 'coupon_policy_value', 'coupon_revoke_batch_size', 'coupon_content_value', 'coupon_content_valid', 'coupon_ledger_description', 'coupon_actor_allowed', 'coupon_actor_is_owner', 'coupon_record_attempt', 'coupon_insert_codes', 'coupon_create_existing', 'coupon_take_existing', 'coupon_revoke_existing', 'guard_coupon_code_mutation', 'guard_coupon_distribution_mutation', 'guard_coupon_redemption_mutation', 'guard_coupon_append_only', 'create_coupon', 'generate_coupon_codes', 'take_coupon_codes', 'set_coupon_distribution_assignee', 'cancel_coupon_code_distribution', 'reveal_taken_coupon_codes', 'set_coupon_status', 'revoke_coupon_credits', 'set_coupon_policy', 'save_coupon_content', 'redeem_coupon', 'get_coupon_detail', 'list_coupon_distributions', 'list_coupon_codes', 'preview_coupon_revoke'] LOOP
    IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname = v_name) <> 0 THEN
      RAISE EXCEPTION 'VERIFY: function % still exists', v_name;
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('coupon_policy', 'coupon_content')) THEN
    RAISE EXCEPTION 'VERIFY: coupon setting keys still exist';
  END IF;
END;
$verify_coupon_core_down$;
