#!/bin/bash
# base3 → M1 → M2 → M3(${M3:-full}) → M4 → M5 를 DB $1 에 적용
D=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m3
P=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2/p.sh
R=/Users/donald/Documents/project/create_quiz_ai/supabase
DB=${1:-m3t}
run() { echo "== $(basename $1)"; (echo 'BEGIN;'; cat "$1"; echo 'COMMIT;') | $P -d $DB 2>&1 | grep -v '^NOTICE:  ok'; }
$P -c "DROP DATABASE IF EXISTS $DB" 2>/dev/null; $P -c "CREATE DATABASE $DB TEMPLATE base3" || exit 1
run $R/migrations/20270102100000_market_pass_existing_ddl_1.sql
run $R/migrations/20270102101000_market_pass_core.sql
run ${M3:-$R/migrations/20270102102000_market_pass_payment_hooks.sql}
[ -n "$STOP_AFTER_M3" ] && exit 0
run $R/migrations/20270102103000_market_pass_existing_ddl_2.sql
run $R/migrations/20270102110000_market_pass_reminder_cron.sql
