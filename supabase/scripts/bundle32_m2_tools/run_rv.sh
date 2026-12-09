#!/bin/bash
S=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2; RV=$S/..
run_set() { d=$1; shift; $S/cycle.sh trv >/dev/null 2>&1; echo "=== $d"; for f in "$@"; do echo "-- $f"; $S/p.sh -d trv -o /dev/null -f $RV/$d/$f 2>&1 | grep -v 'NOTICE:  ok' | sed 's/^psql:[^ ]* //' | head -12; done; }
run_set rv-refund setup.sql helpers.sql s1.sql s2.sql s3.sql
run_set rv-refund setup.sql helpers.sql s4.sql
run_set rv-pay setup.sql s1.sql s2.sql
