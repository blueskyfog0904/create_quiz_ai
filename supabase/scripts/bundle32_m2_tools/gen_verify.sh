#!/bin/bash
# 로컬 DB(t1)에 적용된 M2 의 함수 지문으로 VERIFY 블록을 만든다
S=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2
$S/p.sh -d t1 -Atc "select 'public.' || p.oid::regprocedure::text || '|' || md5(pg_get_functiondef(p.oid)) || '|' || case when p.prosecdef then 'definer' else 'invoker' end || '|' || case when p.proacl::text like '%service_role%' then 'service_role' else 'internal' end from pg_proc p where pronamespace='public'::regnamespace and (proname like '%market_pass%' or proname in ('replace_admin_permission_grants','member_notification_texts_problem')) order by case when proname in ('replace_admin_permission_grants','member_notification_texts_problem') then 1 else 0 end, p.oid::regprocedure::text" > $S/fnlist.txt
python3 - <<'PY'
S='/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2'
rows=[l.strip().split('|') for l in open(S+'/fnlist.txt') if l.strip()]
arr=',\n'.join("    ARRAY['%s', '%s', '%s', '%s']" % tuple(r) for r in rows)
tpl=open(S+'/parts/m2_14_verify.tpl').read()
open(S+'/parts/m2_14_verify.sql','w').write(tpl.replace('{{FN_ROWS}}', arr).replace('{{FN_COUNT}}', str(len(rows))))
print(len(rows))
PY
