#!/bin/bash
# 로컬 DB(m3t)에 적용된 M3 의 지문으로 VERIFY 를 만든다. 서버가 떠 있지 않으면 멈춘다.
D=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m3
P=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2/p.sh
$P -Atc "select 1" >/dev/null || { echo SERVER_DOWN; exit 1; }
$P -d m3t -Atc "select 'public.' || p.oid::regprocedure::text || '|' || md5(pg_get_functiondef(p.oid)) || '|' || p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text from pg_proc p where pronamespace='public'::regnamespace and proname in ('market_pass_health_snapshot','report_market_pass_lines','get_my_market_pass_payments','list_market_pass_admin','enforce_payment_reconciliation_health','payapp_sales_resume_blockers','member_withdrawal_facts') order by 1" > $D/fnlist_m3.txt
n=$(wc -l < $D/fnlist_m3.txt | tr -d ' '); [ "$n" = "7" ] || { echo "FNLIST_COUNT $n"; exit 1; }
python3 - <<'PY'
D='/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m3'
rows=[l.strip().split('|') for l in open(D+'/fnlist_m3.txt') if l.strip()]
arr=',\n'.join("    ARRAY['%s', '%s', '%s']" % tuple(r) for r in rows)
open(D+'/parts/m3_verify.sql','w').write(open(D+'/parts/m3_verify.tpl').read().replace('{{FN_ROWS}}', arr))
print(len(rows))
PY
