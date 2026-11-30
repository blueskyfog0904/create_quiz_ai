-- 28번 묶음 push 직전 관문(읽기 조회 하나 — 아무것도 바꾸지 않는다). 계획 docs/plan-bundle28-download-period.md 12-4 의 6단계.
-- 이 묶음은 평소와 반대로 DB 가 먼저다. 새 코드는 권리를 읽을 때 주문의 새 열을 함께 읽으므로, 아래가 모두 맞기 전에 push 하면
-- 구매 회원의 자료 보관함·상세 받기·다운로드가 오류가 된다. 한 줄이라도 ok 가 false 면 push 하지 않는다.
-- 보는 것: ① 새 열 7개 ② 새 함수 7개 ③ 트리거 4개(켜져 있음) ④ 다시 정의한 함수 6개의 새 지문 ⑤ 준비 스크립트가 넣은 문구 키
--          ⑥ 환불 기간이 빈 주문 0건 ⑦ 새 트리거 함수 4개가 SECURITY DEFINER.
-- 함수 지문은 마이그레이션 20261228100000 의 VERIFY 와 같은 값이다(tests/bundle28-download-period-db-contract.test.mjs 가 두 곳이 같은지 본다).
-- 열이나 함수가 아직 없어도 조회가 오류로 끝나지 않고 그 줄이 false 로 나온다(주문 행은 to_jsonb 로 읽는다).
WITH fn(kind, sig, md5) AS (
  VALUES
    ('④ 다시 정의한 함수', 'public.build_checkout_consent_v2(text,jsonb,integer)', '39a609ab44586188b0e186c5550b8e0d'),
    ('④ 다시 정의한 함수', 'public.record_purchase_notice_ack(uuid,uuid,text,text)', 'b6d100f31176c311894f67e9723bb5ae'),
    ('④ 다시 정의한 함수', 'public.market_partial_refund_calc(uuid,timestamp with time zone)', 'bc786a5ce571133ca4f1cdb637886c33'),
    ('④ 다시 정의한 함수', 'public.admin_exception_market_refund(uuid,uuid,text,text,uuid[],integer,integer,text,uuid,uuid,timestamp with time zone,integer)', 'd11cc959b49136400d3df01f1393a276'),
    ('④ 다시 정의한 함수', 'public.member_refund_deadlines(uuid)', '078ef8d2158d289dfa1ec333044c64f0'),
    ('④ 다시 정의한 함수', 'public.replace_admin_permission_grants(uuid,uuid,jsonb)', 'aa41cfbf523fc1a4f93aac37641476a9'),
    ('② 새 함수', 'public.market_purchase_download_hold_days()', '1f0983b54b16c9260a01ca64cb03acc1'),
    ('② 새 함수', 'public.market_purchase_download_after_days()', 'add18887ee57d9aa610032aecd2974b4'),
    ('② 새 함수', 'public.market_purchase_orders_fill_periods()', 'f25939bf34ae077fae2d08b17d71675c'),
    ('② 새 함수', 'public.market_download_events_mark_first_download()', '8c0591f9890503a9e6b423d5357d5b2f'),
    ('② 새 함수', 'public.guard_market_purchase_orders_periods()', 'ec41455f2e10ae7c75487d9c20599626'),
    ('② 새 함수', 'public.market_refund_requests_extend_download()', '6691b3af797aca9c2fc61fd80fba9a9f'),
    ('② 새 함수', 'public.admin_extend_market_download(uuid,uuid,timestamp with time zone,date,text,uuid)', 'cd4bd6ce1a944a630fed6ee10cf6db37')
),
trg(tbl, name, fn_sig) AS (
  VALUES
    ('public.market_purchase_orders', 'trg_market_purchase_orders_fill_periods', 'public.market_purchase_orders_fill_periods()'),
    ('public.market_purchase_orders', 'guard_market_purchase_orders_periods', 'public.guard_market_purchase_orders_periods()'),
    ('public.market_download_events', 'trg_market_download_events_first_download', 'public.market_download_events_mark_first_download()'),
    ('public.market_refund_requests', 'trg_market_refund_requests_extend_download', 'public.market_refund_requests_extend_download()')
)
SELECT '① 새 열 7개' AS item,
       (SELECT count(*) FROM information_schema.columns
         WHERE table_schema = 'public'
           AND ((table_name = 'market_purchase_orders' AND column_name IN ('refund_period_days', 'download_hold_days', 'download_after_days',
                                                                            'download_first_at', 'download_expires_at'))
             OR (table_name = 'market_purchase_notice_acks' AND column_name IN ('download_hold_days', 'download_after_days')))) = 7 AS ok
UNION ALL
SELECT fn.kind || ' ' || fn.sig,
       COALESCE(md5(pg_get_functiondef(to_regprocedure(fn.sig))) = fn.md5, false)
  FROM fn
UNION ALL
SELECT '③ 트리거 ' || trg.name,
       EXISTS (SELECT 1 FROM pg_trigger t
                WHERE t.tgrelid = to_regclass(trg.tbl) AND t.tgname = trg.name AND NOT t.tgisinternal
                  AND t.tgenabled = 'O' AND t.tgfoid = to_regprocedure(trg.fn_sig))
  FROM trg
UNION ALL
SELECT '⑤ 준비 스크립트의 문구 키 cartAlreadyOwnedNotice',
       COALESCE((SELECT jsonb_typeof(s.value -> 'cartAlreadyOwnedNotice') = 'string' AND btrim(s.value ->> 'cartAlreadyOwnedNotice') <> ''
                   FROM public.system_settings s WHERE s.key = 'market_purchase_policy'), false)
UNION ALL
SELECT '⑥ 환불 기간이 빈 주문 0건',
       NOT EXISTS (SELECT 1 FROM public.market_purchase_orders o WHERE (to_jsonb(o) ->> 'refund_period_days') IS NULL)
UNION ALL
SELECT '⑦ SECURITY DEFINER ' || trg.fn_sig,
       COALESCE((SELECT p.prosecdef FROM pg_proc p WHERE p.oid = to_regprocedure(trg.fn_sig)), false)
  FROM trg
ORDER BY 1;
