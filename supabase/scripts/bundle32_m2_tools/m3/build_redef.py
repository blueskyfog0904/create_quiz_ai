# 운영 바탕 원문에 [32번] 표지 구역을 넣어 재정의 세 함수를 만든다(계획 6-7 원문 대조 방식)
D='/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m3'
S='-- [32번] 시작'; E='-- [32번] 끝'
def orig(lines): return '\n'.join('-- [32번 원래] '+l for l in lines.split('\n'))
def ins_after(t, anchor, block, count=1):
    assert t.count(anchor)==count, (anchor[:60], t.count(anchor))
    return t.replace(anchor, anchor+'\n'+S+'\n'+block.rstrip('\n')+'\n'+E)
def replace_lines(t, old, new):
    assert t.count(old)==1, old[:60]
    return t.replace(old, S+'\n'+orig(old)+'\n'+new.rstrip('\n')+'\n'+E)
import hashlib
def reduce(t):
    out=[]; inside=False
    for l in t.split('\n'):
        s=l.strip()
        if s==S: inside=True; continue
        if s==E: inside=False; continue
        if l.startswith('-- [32번 원래] '): out.append(l[len('-- [32번 원래] '):]); continue
        if not inside: out.append(l)
    return '\n'.join(out)
BASE={'fn_enforce_payment_reconciliation_health':'e563ade9c072b09e26844b655e918755','fn_payapp_sales_resume_blockers':'edbb1eb553719198ffa9f9bc0d3aca4c','fn_member_withdrawal_facts':'5515bae5fb739403517db0a5c44bf0a7'}
def finish(t, tag):
    assert hashlib.md5(reduce(t).encode()).hexdigest()==BASE[tag], ('REDUCE_MISMATCH', tag)
    t=t.replace('AS $function$','AS $%s$'%tag,1)
    assert t.endswith('$function$\n')
    return t[:-len('$function$\n')]+'$%s$;\n'%tag

# ---------------- enforce ----------------
t=open(D+'/defs/enforce_payment_reconciliation_health.sql').read()
t=ins_after(t, "  v_feedback_latest timestamptz;", """  v_pass jsonb;
  v_pass_stop boolean := false;
  v_alert jsonb;
  v_saved_lock_timeout text;""")
block=open(D+'/parts/enforce_block.sql').read()
anchor="""    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  RETURN jsonb_build_object("""
assert t.count(anchor)==1
t=t.replace(anchor, """    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

"""+S+'\n'+block.rstrip('\n')+'\n'+E+"""
  RETURN jsonb_build_object(""")
t=replace_lines(t, """    'payapp_disabled', v_payapp_disable
  );""", """    'payapp_disabled', v_payapp_disable,
    'market_pass', v_pass
  );""")
open(D+'/parts/redef_enforce.sql','w').write(finish(t,'fn_enforce_payment_reconciliation_health'))

# ---------------- blockers ----------------
t=open(D+'/defs/payapp_sales_resume_blockers.sql').read()
t=ins_after(t, "  v_payapp_cancel_active_count integer;", """  v_pass jsonb;
  v_pass_unfulfilled integer := 0;
  v_pass_money_review integer := 0;
  v_pass_cancel_active integer := 0;
  v_pass_check_failed boolean := false;
  v_saved_lock_timeout text;""")
block=open(D+'/parts/blockers_block.sql').read()
anchor="""     );

  RETURN jsonb_build_object(
    'paid_unfulfilled_count', v_payapp_unfulfilled_count,"""
assert t.count(anchor)==1
t=t.replace(anchor, """     );

"""+S+'\n'+block.rstrip('\n')+'\n'+E+"""
  RETURN jsonb_build_object(
    'paid_unfulfilled_count', v_payapp_unfulfilled_count,""")
t=replace_lines(t, """    'consecutive_failures', v_scheduler.consecutive_failures,
    'last_succeeded_at', v_scheduler.last_succeeded_at
  );""", """    'consecutive_failures', v_scheduler.consecutive_failures,
    'last_succeeded_at', v_scheduler.last_succeeded_at,
    'pass_paid_unfulfilled_count', v_pass_unfulfilled,
    'pass_money_review_count', v_pass_money_review,
    'pass_cancel_unprocessed_active_count', v_pass_cancel_active,
    'pass_check_failed', v_pass_check_failed
  );""")
open(D+'/parts/redef_blockers.sql','w').write(finish(t,'fn_payapp_sales_resume_blockers'))

# ---------------- member_withdrawal_facts ----------------
t=open(D+'/defs/member_withdrawal_facts.sql').read()
t=ins_after(t, "  v_retain_tickets boolean;", """  v_in_pass_refunds integer;
  v_in_pass_orders integer;
  v_active_passes jsonb;
  v_pass_unverified jsonb;""")
blocks={}
for name in ['facts_keys','facts_paid','facts_inprogress','facts_periods']:
    blocks[name]=open(D+'/parts/%s.sql'%name).read()
t=ins_after(t, """  v_has_orders := cardinality(v_order_ids) > 0
    OR EXISTS (SELECT 1 FROM public.checkout_attempts a WHERE a.user_id = p_user_id);""", blocks['facts_keys'])
t=ins_after(t, """  IF EXISTS (SELECT 1 FROM public.payment_admin_actions paa WHERE paa.payment_order_id = ANY (v_order_ids)) THEN
    v_paid_reasons := v_paid_reasons || 'PAYMENT_ADMIN_ACTION'::text;
  END IF;""", blocks['facts_paid'])
t=ins_after(t, """  v_in_total := v_in_orders + v_in_attempts + v_in_markers + v_in_webhooks + v_in_point_refunds
    + v_in_market_refunds + v_in_sources + v_in_alerts + v_in_jobs;""", blocks['facts_inprogress'])
t=ins_after(t, """     AND t.provider_transaction_id IS NOT NULL
     AND COALESCE(t.provider_status, '') NOT IN ('8', '16', '32');""", blocks['facts_periods'])
t=replace_lines(t, """    'inProgress', jsonb_build_object(
      'orders', v_in_orders, 'attempts', v_in_attempts, 'cancelMarkers', v_in_markers, 'webhookEvents', v_in_webhooks,
      'pointRefunds', v_in_point_refunds, 'marketRefunds', v_in_market_refunds, 'pendingSources', v_in_sources,
      'alerts', v_in_alerts, 'generationJobs', v_in_jobs),""", """    'inProgress', jsonb_build_object(
      'orders', v_in_orders, 'attempts', v_in_attempts, 'cancelMarkers', v_in_markers, 'webhookEvents', v_in_webhooks,
      'pointRefunds', v_in_point_refunds, 'marketRefunds', v_in_market_refunds, 'pendingSources', v_in_sources,
      'alerts', v_in_alerts, 'generationJobs', v_in_jobs, 'passRefunds', v_in_pass_refunds, 'passOrders', v_in_pass_orders),
    'activePasses', v_active_passes,""")
open(D+'/parts/redef_facts.sql','w').write(finish(t,'fn_member_withdrawal_facts'))
print('built')
