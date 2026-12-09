D='/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m3'
rows=[l.strip().split('|') for l in open(D+'/fnlist_m3.txt') if l.strip()]
assert len(rows)==7
arr=',\n'.join("    ARRAY['%s', '%s']" % (r[0], r[1]) for r in rows)
def base(name):
    t=open(D+'/defs/%s.sql'%name).read(); tag='fn_'+name
    t=t.replace('AS $function$','AS $%s$'%tag,1)
    return t[:-len('$function$\n')]+'$%s$;\n'%tag
out=open(D+'/parts/m3_down.tpl').read().replace('{{FN_ROWS}}',arr).replace('{{ENFORCE_BASE}}',base('enforce_payment_reconciliation_health')).replace('{{BLOCKERS_BASE}}',base('payapp_sales_resume_blockers')).replace('{{FACTS_BASE}}',base('member_withdrawal_facts'))
open('/Users/donald/Documents/project/create_quiz_ai/supabase/rollback/20270102102000_market_pass_payment_hooks_down.sql','w').write(out)
print('down rows', len(rows))
