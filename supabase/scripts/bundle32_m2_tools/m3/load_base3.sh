#!/bin/bash
D=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m3
P=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2/p.sh
$P -c "DROP DATABASE IF EXISTS base3" 2>/dev/null; $P -c "CREATE DATABASE base3 TEMPLATE base" || exit 1
$P -d base3 -f $D/stub_extra.sql || exit 1
$P -d base3 -f $D/stub_cron.sql || exit 1
export PGOPTIONS="-c check_function_bodies=off"
for f in member_withdrawal_policy member_withdrawal_policy_days point_charge_refund_days point_charge_refund_deadline credit_source_paid_root point_charge_cash_value get_credit_balance_snapshot member_text_has_long_number payment_reconciliation_backlog_count start_payment_reconciliation_run finish_payment_reconciliation_run resume_payment_sales report_payment_lines report_charge_daily get_my_payment_history member_refund_deadlines claim_payment_reconciliation_batch get_market_home_popular_items report_market_item_ranking; do
  (cat $D/defs/$f.sql; echo ';') | $P -d base3 || echo FAIL $f
done
unset PGOPTIONS
$P -d base3 -c "REVOKE ALL ON FUNCTION public.payapp_sales_resume_blockers(), public.resume_payment_sales(text,text,text), public.member_withdrawal_facts(uuid,boolean), public.member_withdrawal_policy_days(text), public.member_withdrawal_policy() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.enforce_payment_reconciliation_health() FROM PUBLIC, anon, authenticated;
INSERT INTO public.system_settings (key, value) VALUES ('member_withdrawal_policy', '{\"withdrawRefundDeadlineBufferDays\": 30, \"selfWithdrawOrderQuietDays\": 0}'), ('point_charge_policy', '{\"refundDays\": 7}');"
