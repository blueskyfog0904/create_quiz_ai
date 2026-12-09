#!/bin/bash
S=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2; R=/Users/donald/Documents/project/create_quiz_ai/supabase
DB=${1:-t2}
run() { (echo 'BEGIN;'; cat "$1"; echo 'COMMIT;') | $S/p.sh -d $DB 2>&1 | grep -v '^NOTICE:  ok' ; }
$S/p.sh -c "DROP DATABASE IF EXISTS $DB" 2>/dev/null; $S/p.sh -c "CREATE DATABASE $DB TEMPLATE base"
echo "== M1"; run $R/migrations/20270102100000_market_pass_existing_ddl_1.sql
echo "== M2"; run $R/migrations/20270102101000_market_pass_core.sql
echo "== M2 again (expect precheck fail)"; run $R/migrations/20270102101000_market_pass_core.sql | head -2
echo "== fake M3"; $S/p.sh -d $DB -c "CREATE FUNCTION public.market_pass_health_snapshot() RETURNS jsonb LANGUAGE sql STABLE AS \$\$ SELECT '{}'::jsonb \$\$"
echo "== M4"; run $R/migrations/20270102103000_market_pass_existing_ddl_2.sql
