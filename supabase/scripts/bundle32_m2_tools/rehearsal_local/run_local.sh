#!/bin/bash
# 로컬 전용: 32번 리허설 파일을 가짜 바탕(rh32base = base3 + fixture.sql)의 사본 DB 에서 하나씩 돌린다(운영 아님).
#   bash run_local.sh [파일 이름 …]   — 이름 없으면 전부. 결과 줄(RH32_RESULT_ROLLBACK / RH FAIL / 오류)만 보여 준다.
#   P = psql 감싸개(로컬 소켓). 서버가 떠 있지 않으면 멈춘다.
P=${P:-/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2/p.sh}
DIR=$(cd "$(dirname "$0")/../../bundle32_rehearsal" && pwd)
$P -Atc "select 1" >/dev/null 2>&1 || { echo SERVER_DOWN; exit 1; }
FILES=${@:-a_apply.sql b_order.sql c_chain.sql d_download.sql e_refund.sql f_cancel.sql g_health.sql h_withdrawal_reports.sql i_reminders.sql j_down.sql k_permissions.sql}
for f in $FILES; do
  $P -c "DROP DATABASE IF EXISTS rh32run" >/dev/null 2>&1; $P -c "CREATE DATABASE rh32run TEMPLATE rh32base" >/dev/null || exit 1
  # 운영 흉내: 대사 스케줄러가 방금 성공한 상태(운영은 5분마다 돈다)
  $P -d rh32run -qc "UPDATE public.payment_reconciliation_scheduler SET last_succeeded_at = now(), consecutive_failures = 0 WHERE id = 1" < /dev/null
  cnt() { $P -d rh32run -Atc "select (select count(*) from public.profiles)||','||(select count(*) from public.market_items)||','||(select count(*) from public.market_download_events)||','||(select count(*) from public.payment_reconciliation_alerts)||','||(select count(*) from public.admin_events)||','||(select count(*) from public.admin_audit_log)||','||(select count(*) from public.system_settings)||','||(select count(*) from public.payment_webhook_events)||','||(select count(*) from public.withdrawn_member_records)||','||(select md5(string_agg(id::text||coalesce(admin_role,'')||coalesce(withdrawn_at::text,''),',' order by id)) from public.profiles)||','||(select payapp_accepts_new_orders::text from public.payment_runtime_config)" < /dev/null; }
  before=$(cnt)
  out=$($P -d rh32run -f "$DIR/$f" < /dev/null 2>&1)
  line=$(printf '%s\n' "$out" | grep -m1 -E 'RH32_RESULT_ROLLBACK|RH FAIL|ERROR:' )
  echo "== $f: ${line:0:400}"
  # ROLLBACK 뒤 남은 것 없음(회원권 표 없음)
  left=$($P -d rh32run -Atc "select to_regclass('public.market_pass_orders') is null and not exists (select 1 from information_schema.columns where table_name='market_items' and column_name='pass_excluded')" < /dev/null)
  [ "$left" = "t" ] || echo "   !! 되돌린 뒤 흔적 남음"
  [ "$(cnt)" = "$before" ] || echo "   !! ROLLBACK 뒤 행 수·시험 계정·스위치가 달라짐: $before → $(cnt)"
done
