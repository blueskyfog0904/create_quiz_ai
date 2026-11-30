-- 28번 묶음 일괄 연장 스크립트: 회사 쪽 장애·점검으로 기간 안에 받을 수 없었던 주문의 다운로드 기한을 한꺼번에 늦춘다(필요할 때만).
-- 근거: 계획 docs/plan-bundle28-download-period.md 6-3·12-1 의 8(Q18). 마이그레이션이 아니다(적용 이력에 넣지 않는다).
-- 대상: 완료 주문 가운데 기한이 있고, 받을 수 있던 기간(구매 시각 ~ 지금 기한)이 장애 시간대와 걸친 주문.
--   받은 주문·받지 않은 주문 모두 download_expires_at 만 늦춘다(download_first_at 은 건드리지 않는다). 늦추기만 하므로 가드 트리거에 걸리지 않는다.
--   기한 없는 주문(시행 전 구매)은 대상이 아니다. 개별 민원은 관리자 주문 화면의 [기한 다시 열기]로 한다.
-- 실행 방식(두 번): ① c_mode = 'count' 로 돌려 NOTICE 의 대상 건수·id 지문을 본다(아무것도 바꾸지 않는다) ② 대표 승인 뒤 그 값을
--   c_expected_count·c_expected_ids_md5 에 적고 c_mode = 'apply' 로 돌린다. 세어 둔 값과 다르면 멈춘다(그 사이 대상이 바뀐 것 — 다시 센다).
-- 늘리는 양: 막혀 있던 시간을 하루 단위로 올린 일수(c_extend_days). 기한은 한국 시간 0시 경계를 지킨다.
-- 작업 기록: market_download_extend 1건(details: bundle 'bundle28_bulk_extend', 장애 시간대, 일수, 건수, 주문 id 목록, 사유).
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DO $bundle28_bulk_extend$
DECLARE
  -- [실행 직전 채움] ---------------------------------------------------------------------------------------------
  c_mode constant text := NULL;                  -- 'count'(세기만) | 'apply'
  c_window_start constant timestamptz := NULL;   -- 받을 수 없던 시간대의 시작
  c_window_end constant timestamptz := NULL;     -- 받을 수 없던 시간대의 끝
  c_extend_days constant integer := NULL;        -- 늦출 일수(막혀 있던 시간을 하루 단위로 올림)
  c_reason constant text := NULL;                -- 사유(장애·점검 내용)
  c_expected_count constant integer := NULL;     -- apply: count 로 본 대상 건수
  c_expected_ids_md5 constant text := NULL;      -- apply: count 로 본 id 지문
  -- -------------------------------------------------------------------------------------------------------------
  c_tag constant text := 'B28_BULK_EXTEND';
  v_actor uuid;
  v_ids uuid[];
  v_updated integer;
BEGIN
  IF c_mode IS NULL OR c_mode NOT IN ('count', 'apply') THEN
    RAISE EXCEPTION '%: set c_mode to count or apply', c_tag;
  END IF;
  IF c_window_start IS NULL OR c_window_end IS NULL OR c_window_end <= c_window_start OR c_window_end > now() THEN
    RAISE EXCEPTION '%: set c_window_start / c_window_end (a past time range)', c_tag;
  END IF;
  IF c_extend_days IS NULL OR c_extend_days NOT BETWEEN 1 AND 3650 THEN
    RAISE EXCEPTION '%: set c_extend_days (1..3650)', c_tag;
  END IF;
  IF c_reason IS NULL OR char_length(btrim(c_reason)) < 5 THEN
    RAISE EXCEPTION '%: write c_reason', c_tag;
  END IF;
  IF to_regprocedure('public.guard_market_purchase_orders_periods()') IS NULL THEN
    RAISE EXCEPTION '%: bundle 28 migration is not applied', c_tag;
  END IF;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;

  -- 대상 행을 잠그고 센다(id 순서로 잠가 다른 거래와 엇갈리지 않게)
  SELECT coalesce(array_agg(t.id ORDER BY t.id), '{}') INTO v_ids
    FROM (SELECT o.id FROM public.market_purchase_orders o
           WHERE o.status = 'completed' AND o.download_expires_at IS NOT NULL
             AND o.created_at < c_window_end AND o.download_expires_at > c_window_start
           ORDER BY o.id FOR UPDATE) t;
  IF c_mode = 'count' THEN
    RAISE NOTICE 'B28_BULK_EXTEND COUNT: % orders, ids md5 %', cardinality(v_ids), md5(coalesce(array_to_string(v_ids, ','), ''));
    RETURN;
  END IF;
  IF c_expected_count IS NULL OR c_expected_ids_md5 IS NULL OR cardinality(v_ids) <> c_expected_count
     OR md5(coalesce(array_to_string(v_ids, ','), '')) <> c_expected_ids_md5 THEN
    RAISE EXCEPTION '%: targets differ from the counted values (% orders, ids md5 %) — count again', c_tag, cardinality(v_ids),
      md5(coalesce(array_to_string(v_ids, ','), ''));
  END IF;
  IF cardinality(v_ids) = 0 THEN
    RAISE EXCEPTION '%: no target orders', c_tag;
  END IF;

  -- 기한은 한국 시간 0시 경계라 일수만 더하면 경계가 지켜진다(한국은 서머타임이 없다)
  UPDATE public.market_purchase_orders o
     SET download_expires_at = (((o.download_expires_at AT TIME ZONE 'Asia/Seoul') + make_interval(days => c_extend_days)) AT TIME ZONE 'Asia/Seoul')
   WHERE o.id = ANY (v_ids);
  GET DIAGNOSTICS v_updated = ROW_COUNT;
  IF v_updated <> cardinality(v_ids) THEN
    RAISE EXCEPTION 'VERIFY: updated % rows, expected %', v_updated, cardinality(v_ids);
  END IF;
  PERFORM public.record_admin_audit(v_actor, 'market_download_extend', 'market_purchase_order', NULL, NULL, v_updated, btrim(c_reason),
    jsonb_build_object('bundle', 'bundle28_bulk_extend', 'window_start', c_window_start, 'window_end', c_window_end,
                       'extend_days', c_extend_days, 'count', v_updated, 'order_ids', to_jsonb(v_ids), 'saved_at', to_jsonb(clock_timestamp())), NULL);
  RAISE NOTICE 'B28_BULK_EXTEND OK: % orders extended by % days', v_updated, c_extend_days;
END;
$bundle28_bulk_extend$;

COMMIT;
