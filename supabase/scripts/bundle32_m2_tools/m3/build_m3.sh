#!/bin/bash
D=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m3
python3 $D/build_redef.py >/dev/null || exit 1
cd $D/parts
{ cat m3_head.sql m3_fns.sql
  printf '\n-- 5. 재정의 ①: 자동 점검(계획 6-7) — 바탕 e563ade9… 에 [32번] 구역만 더함\n'; cat redef_enforce.sql
  printf '\n-- 5. 재정의 ②: 재개 점검(계획 6-7) — 바탕 edbb1eb5… 에 [32번] 구역만 더함\n'; cat redef_blockers.sql
  printf '\n-- 5. 재정의 ③: 탈퇴 판정(계획 7-7) — 바탕 5515bae5… 에 [32번] 구역만 더함\n'; cat redef_facts.sql
  cat m3_grants.sql; } > ../m3_body.sql
if [ -f m3_verify.sql ]; then cat ../m3_body.sql m3_verify.sql > ../m3_full.sql; fi
