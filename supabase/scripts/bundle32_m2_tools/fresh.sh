#!/bin/bash
S=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2; R=/Users/donald/Documents/project/create_quiz_ai/supabase
$S/build.sh
$S/p.sh -c "DROP DATABASE IF EXISTS t1" 2>/dev/null; $S/p.sh -c "CREATE DATABASE t1 TEMPLATE base" || exit 1
(echo 'BEGIN;'; cat $R/migrations/20270102100000_market_pass_existing_ddl_1.sql; echo 'COMMIT;') | $S/p.sh -d t1 || exit 1
M2=${M2:-$S/m2_body.sql}
(echo 'BEGIN;'; cat $M2; echo 'COMMIT;') | $S/p.sh -d t1 || exit 1
echo APPLIED
