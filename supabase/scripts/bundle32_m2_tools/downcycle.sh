#!/bin/bash
S=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2; R=/Users/donald/Documents/project/create_quiz_ai/supabase
run() { (echo 'BEGIN;'; cat "$2"; echo 'COMMIT;') | $S/p.sh -d $1 2>&1 | grep -v '^NOTICE:  ok'; true; }
sig() { $S/p.sh -d $1 -Atc "select md5(string_agg(x, E'\n' order by x)) from (select p.oid::regprocedure::text || md5(pg_get_functiondef(p.oid)) || coalesce(p.proacl::text,'') || p.provolatile::text x from pg_proc p where pronamespace='public'::regnamespace union all select conrelid::regclass::text || conname || pg_get_constraintdef(oid) from pg_constraint where connamespace='public'::regnamespace union all select tablename||policyname||coalesce(qual,'') from pg_policies union all select table_name||column_name||data_type||coalesce(column_default,'') from information_schema.columns where table_schema='public' union all select pg_get_indexdef(i.indexrelid) from pg_index i join pg_class c on c.oid=i.indrelid where c.relnamespace='public'::regnamespace union all select pg_get_triggerdef(oid) from pg_trigger where not tgisinternal union all select key from system_settings) s"; }
$S/cycle.sh t3 >/dev/null 2>&1
M4SIG=$(sig t3)
echo "-- M4 down"; run t3 $R/rollback/20270102103000_market_pass_existing_ddl_2_down.sql
$S/p.sh -d t3 -c "DROP FUNCTION public.market_pass_health_snapshot()"
echo "-- M2 down"; run t3 $R/rollback/20270102101000_market_pass_core_down.sql
echo "-- M1 down"; run t3 $R/rollback/20270102100000_market_pass_existing_ddl_1_down.sql
echo "base=$(sig base) after_down=$(sig t3)"
echo "-- re-apply"
run t3 $R/migrations/20270102100000_market_pass_existing_ddl_1.sql
run t3 $R/migrations/20270102101000_market_pass_core.sql
$S/p.sh -d t3 -c "CREATE FUNCTION public.market_pass_health_snapshot() RETURNS jsonb LANGUAGE sql STABLE AS \$\$ SELECT '{}'::jsonb \$\$"
run t3 $R/migrations/20270102103000_market_pass_existing_ddl_2.sql
echo "first_apply=$M4SIG reapply=$(sig t3)"
