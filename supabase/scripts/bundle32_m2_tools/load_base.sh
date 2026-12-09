#!/bin/bash
S=/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2
P=$S/p.sh
$P -c "DROP DATABASE IF EXISTS base" && $P -c "CREATE DATABASE base" && $P -d base -f $S/stub_schema.sql || exit 1
cd $S/out/defs
export PGOPTIONS="-c check_function_bodies=off"
for f in apply_payapp_feedback process_payapp_cancellation payapp_fulfill_order_internal resolve_payment_order_review close_withdrawn_member_held_order begin_payapp_request claim_point_charge_refund requeue_stuck_point_charge_refund record_payment_alert record_admin_audit market_refund_deadline member_active_suspension member_facing_text_pii_hits admin_event_on_payment_alert anonymize_member duplicate_market_item has_admin_permission replace_admin_permission_grants member_notification_texts_problem prevent_admin_event_mutation coupon_actor_allowed enforce_payment_reconciliation_health payapp_sales_resume_blockers member_withdrawal_facts; do
  (cat $f.sql; echo ';') | $P -d base || echo FAIL $f
done
unset PGOPTIONS
$P -d base -c "CREATE TRIGGER prevent_admin_event_mutation BEFORE DELETE OR UPDATE ON public.admin_events FOR EACH ROW EXECUTE FUNCTION prevent_admin_event_mutation(); CREATE TRIGGER trg_admin_event_payment_alert AFTER INSERT ON public.payment_reconciliation_alerts FOR EACH ROW EXECUTE FUNCTION admin_event_on_payment_alert();
REVOKE ALL ON FUNCTION public.member_notification_texts_problem(jsonb), public.coupon_actor_allowed(uuid,text), public.market_refund_deadline(timestamptz,integer) FROM PUBLIC, anon, authenticated, service_role; REVOKE ALL ON FUNCTION public.replace_admin_permission_grants(uuid,uuid,jsonb) FROM PUBLIC, anon, authenticated;"
