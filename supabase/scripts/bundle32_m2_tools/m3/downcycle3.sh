#!/bin/bash
D=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m3
P=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2/p.sh
R=/Users/donald/Documents/project/create_quiz_ai/supabase
run() { echo "== $(basename $2)"; (echo 'BEGIN;'; cat "$2"; echo 'COMMIT;') | $P -d $1 2>&1 | grep -v '^NOTICE:  ok'; true; }
sig() { $P -d $1 -Atc "select md5(string_agg(x, E'\n' order by x)) from (select p.oid::regprocedure::text || md5(pg_get_functiondef(p.oid)) || coalesce(p.proacl::text,'') || p.provolatile::text x from pg_proc p where pronamespace='public'::regnamespace union all select conrelid::regclass::text || conname || pg_get_constraintdef(oid) from pg_constraint where connamespace='public'::regnamespace union all select tablename||policyname||coalesce(qual,'') from pg_policies union all select table_name||column_name||data_type||coalesce(column_default,'') from information_schema.columns where table_schema='public' union all select pg_get_indexdef(i.indexrelid) from pg_index i join pg_class c on c.oid=i.indrelid where c.relnamespace='public'::regnamespace union all select pg_get_triggerdef(oid) from pg_trigger where not tgisinternal union all select key from system_settings union all select jobname from cron.job) s"; }
$D/cycle3.sh d3 >/dev/null 2>&1
UP=$(sig d3)
run d3 $R/rollback/20270102110000_market_pass_reminder_cron_down.sql
run d3 $R/rollback/20270102103000_market_pass_existing_ddl_2_down.sql
run d3 $R/rollback/20270102102000_market_pass_payment_hooks_down.sql
run d3 $R/rollback/20270102101000_market_pass_core_down.sql
run d3 $R/rollback/20270102100000_market_pass_existing_ddl_1_down.sql
echo "base3=$(sig base3) after_down=$(sig d3)"
for f in 20270102100000_market_pass_existing_ddl_1 20270102101000_market_pass_core 20270102102000_market_pass_payment_hooks 20270102103000_market_pass_existing_ddl_2 20270102110000_market_pass_reminder_cron; do run d3 $R/migrations/$f.sql; done
echo "first_apply=$UP reapply=$(sig d3)"
