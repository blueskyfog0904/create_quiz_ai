#!/usr/bin/env python3
# 로컬 전용 변이 시험: 리허설 파일 안의 마이그레이션 사본을 일부러 망가뜨리고(지문·환원 확인은 꺼서) 리허설이 잡는지 본다.
#   1~5 = 검토자 변이 폴더(rv-refund/mut)에 남은 5개와 같은 바꿈, 6~8 = 남지 않은 3개 대신 넣은 것(다운로드 상한·pay-2·판정 다운로드),
#   9 = 5-3 처리 중 40001 다시 던지기(13-4 f (iii)).
#   통과 기준: 모든 변이에서 결과가 'RH32_RESULT_ROLLBACK' 이 아님(RH FAIL 이나 오류로 멈춤).
import os, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
DIR = os.path.join(HERE, '..', '..', 'bundle32_rehearsal')
P = os.environ.get('P', '/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2/p.sh')
TMP = os.environ.get('TMPDIR_RH', '/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/rh32')
MUTANTS = [
  ('B1 참조 불일치 가드 끔', 'b_order.sql',
   "    IF EXISTS (SELECT 1 FROM public.market_pass_orders o WHERE o.reference_mismatch_order_id = v_order.id)",
   "    IF false AND EXISTS (SELECT 1 FROM public.market_pass_orders o WHERE o.reference_mismatch_order_id = v_order.id)"),
  ('재처리 방어 다시 확인 끔', 'e_refund.sql',
   "  IF v_grant.status <> 'refund_pending' OR v_order.status <> 'completed' OR v_order.mul_no IS NULL\n     OR v_order.paid_feedback_at IS NULL OR v_downloads > 0 THEN",
   "  IF false THEN"),
  ('5-3 다시 읽기(열린 작업 바뀜) 끔', 'f_cancel.sql',
   "       OR v_now_request_id IS DISTINCT FROM v_pre_request_id", "       OR false"),
  ('ⓕ 요청 대기 24시간 → 48시간', 'g_health.sql',
   "WHERE q.status = 'requested' AND q.requested_at <= now() - interval '24 hours'",
   "WHERE q.status = 'requested' AND q.requested_at <= now() - interval '48 hours'"),
  ('탈퇴 판정 진행 중에서 requested 뺌', 'h_withdrawal_reports.sql',
   "   WHERE r.user_id = p_user_id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required');",
   "   WHERE r.user_id = p_user_id AND r.status IN ('processing', 'retryable_failed', 'manual_required');"),
  ('하루 상한을 서로 다른 자료가 아니라 기록 수로', 'd_download.sql',
   "  SELECT count(DISTINCT e.item_id)::integer, COALESCE(bool_or(e.item_id = p_item_id), false)",
   "  SELECT count(e.item_id)::integer, COALESCE(bool_or(e.item_id = p_item_id), false)"),
  ('pay-2 되돌림(관리자 확인 결제 빼기)', 'g_health.sql',
   "             AND (x.paid_feedback_at IS NOT NULL OR x.admin_paid_confirmed_at IS NOT NULL)\n",
   "             AND x.paid_feedback_at IS NOT NULL\n"),
  ('환불 판정의 다운로드 확인 끔', 'e_refund.sql',
   "  ELSIF v_downloads > 0 THEN\n    v_code := 'PASS_REFUND_DOWNLOADED';",
   "  ELSIF false THEN\n    v_code := 'PASS_REFUND_DOWNLOADED';"),
  ('처리 중 40001 을 다시 던지지 않음(대체 경로로 삼킴)', 'f_cancel.sql',
   "      IF v_error_state IN ('40001', '40P01', '55P03') THEN\n        RAISE;",
   "      IF false THEN\n        RAISE;"),
]
NOVERIFY = [("RAISE EXCEPTION 'VERIFY: % md5 (%)'", "RAISE NOTICE 'VERIFY: % md5 (%)'"),
            ("RAISE EXCEPTION 'VERIFY: % does not reduce to the baseline (%)'", "RAISE NOTICE 'VERIFY: % does not reduce to the baseline (%)'")]
def psql(*args, stdin=None):
    return subprocess.run([P, *args], input=stdin, capture_output=True, text=True)
caught = 0
for label, name, old, new in MUTANTS:
    src = open(os.path.join(DIR, name)).read()
    n = src.count(old)
    if n < 1:
        print(f'INVALID {label}: 바꿀 곳 없음'); sys.exit(2)
    mut = src.replace(old, new)
    for a, b in NOVERIFY: mut = mut.replace(a, b)
    path = os.path.join(TMP, 'mut_' + name)
    open(path, 'w').write(mut)
    psql('-c', 'DROP DATABASE IF EXISTS rh32mut'); psql('-c', 'CREATE DATABASE rh32mut TEMPLATE rh32base')
    psql('-d', 'rh32mut', '-qc', 'UPDATE public.payment_reconciliation_scheduler SET last_succeeded_at = now(), consecutive_failures = 0 WHERE id = 1')
    out = psql('-d', 'rh32mut', '-f', path, stdin='').stderr
    line = next((l for l in out.splitlines() if 'RH32_RESULT_ROLLBACK' in l or 'RH FAIL' in l or 'ERROR:' in l), '')
    ok = 'RH32_RESULT_ROLLBACK' not in line and line != ''
    caught += ok
    print(f"{'잡음' if ok else '놓침'} [{label}] 바꾼 곳 {n} — {line.split('ERROR:  ')[-1][:220]}")
print(f'{caught}/{len(MUTANTS)} 잡음')
sys.exit(0 if caught == len(MUTANTS) else 1)
