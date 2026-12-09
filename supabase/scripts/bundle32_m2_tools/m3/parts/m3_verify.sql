
-- 7. VERIFY -----------------------------------------------------------------------------------------------------
DO $verify_market_pass_payment_hooks$
DECLARE
  -- {서명, 이 파일의 지문, provolatile:prosecdef:proacl}
  v_fn text[][] := ARRAY[
    ARRAY['public.enforce_payment_reconciliation_health()', '1b54b9575e194b64c9ae4f22f3eae369', 'v:true:{postgres=X/postgres,service_role=X/postgres}'],
    ARRAY['public.get_my_market_pass_payments()', 'c2e3f822c33b931d9dffeea9788be835', 's:true:{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}'],
    ARRAY['public.list_market_pass_admin(jsonb)', '2f614ec44a234e1897a02d4a44725d88', 'v:true:{postgres=X/postgres,service_role=X/postgres}'],
    ARRAY['public.market_pass_health_snapshot()', '2e7f820434bec35084f9cdbc5c6f9729', 's:true:{postgres=X/postgres}'],
    ARRAY['public.member_withdrawal_facts(uuid,boolean)', 'cebbff01644aa16ccf81468687d2c9d7', 's:false:{postgres=X/postgres}'],
    ARRAY['public.payapp_sales_resume_blockers()', '02bb9d8204fac54b8cb5c2c9e3506553', 's:true:{postgres=X/postgres}'],
    ARRAY['public.report_market_pass_lines(timestamp with time zone,timestamp with time zone)', '29bbffcba7f4c8006b1ac35e1690452c', 's:true:{postgres=X/postgres,service_role=X/postgres}']
  ];
  -- 재정의 함수: {서명, 바탕 지문} — 표지 구역을 걷어 낸 글이 바탕과 같아야 한다
  v_base text[][] := ARRAY[
    ARRAY['public.enforce_payment_reconciliation_health()', 'e563ade9c072b09e26844b655e918755'],
    ARRAY['public.payapp_sales_resume_blockers()', 'edbb1eb553719198ffa9f9bc0d3aca4c'],
    ARRAY['public.member_withdrawal_facts(uuid,boolean)', '5515bae5fb739403517db0a5c44bf0a7']
  ];
  v_proc record;
  v_restored text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    SELECT md5(pg_get_functiondef(p.oid)) AS md5, p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text AS props,
           p.proconfig::text AS config
      INTO v_proc
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'VERIFY: % missing', v_fn[i][1];
    END IF;
    IF v_proc.md5 IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % md5 (%)', v_fn[i][1], v_proc.md5;
    END IF;
    IF v_proc.props IS DISTINCT FROM v_fn[i][3] OR v_proc.config IS DISTINCT FROM '{"search_path=public, pg_temp"}' THEN
      RAISE EXCEPTION 'VERIFY: % properties (%)', v_fn[i][1], v_proc.props;
    END IF;
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
          AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'VERIFY: % has overloads', v_fn[i][1];
    END IF;
  END LOOP;
  -- 표지 구역 대조: ⑴ '-- [32번 원래] ' 접두어를 벗긴 줄은 남기고 ⑵ 구역의 나머지 줄을 지우고 ⑶ 표지 줄을 지운 글 = 바탕
  FOR i IN 1 .. array_length(v_base, 1) LOOP
    SELECT string_agg(CASE WHEN l.line LIKE '-- [32번 원래] %' THEN substr(l.line, char_length('-- [32번 원래] ') + 1) ELSE l.line END, E'\n' ORDER BY l.n)
      INTO v_restored
      FROM (SELECT s.line, s.n,
                   sum(CASE WHEN btrim(s.line) = '-- [32번] 시작' THEN 1 ELSE 0 END) OVER (ORDER BY s.n) AS starts,
                   sum(CASE WHEN btrim(s.line) = '-- [32번] 끝' THEN 1 ELSE 0 END) OVER (ORDER BY s.n) AS ends
              FROM regexp_split_to_table(pg_get_functiondef(to_regprocedure(v_base[i][1])), E'\n') WITH ORDINALITY AS s(line, n)) l
     WHERE btrim(l.line) NOT IN ('-- [32번] 시작', '-- [32번] 끝')
       AND (l.starts = l.ends OR l.line LIKE '-- [32번 원래] %');
    IF md5(v_restored) IS DISTINCT FROM v_base[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % does not reduce to the baseline (%)', v_base[i][1], md5(v_restored);
    END IF;
  END LOOP;
  -- 스냅숏은 쓰지 않는다(STABLE 재개 점검 안에서도 부름 — 계약 시험 ㉙ 과 같은 확인)
  IF (SELECT p.prosrc FROM pg_proc p WHERE p.oid = 'public.market_pass_health_snapshot()'::regprocedure) ~* '\m(insert|update|delete)\M' THEN
    RAISE EXCEPTION 'VERIFY: market_pass_health_snapshot writes';
  END IF;
  -- 격리 블록 안 lock_timeout 2초(계획 6-7)
  IF strpos(pg_get_functiondef('public.enforce_payment_reconciliation_health()'::regprocedure), 'PERFORM set_config(''lock_timeout'', ''2s'', true);') = 0 THEN
    RAISE EXCEPTION 'VERIFY: enforce lock_timeout block';
  END IF;
  -- 지금 점검이 오류 없이 돈다(읽기만 — 재개 점검과 스냅숏)
  PERFORM public.payapp_sales_resume_blockers();
  PERFORM public.market_pass_health_snapshot();
END;
$verify_market_pass_payment_hooks$;
