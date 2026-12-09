# M2 down 파일을 parts/m2_down.tpl 과 fnlist.txt(gen_verify.sh 가 만든 지문 목록)로 만든다
S='/private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m2'
rows=[l.strip().split('|') for l in open(S+'/fnlist.txt') if l.strip()]
arr=',\n'.join("    ARRAY['%s', '%s']" % (r[0], r[1]) for r in rows)
def base(name, tag):
    t=open(S+'/out/defs/%s.sql'%name).read()
    t=t.replace('AS $function$','AS $%s$'%tag,1)
    return t[:-len('$function$\n')]+'$%s$;\n'%tag
drops=',\n'.join('  '+r[0] for r in rows if 'replace_admin_permission_grants' not in r[0] and 'member_notification_texts_problem' not in r[0])
tpl=open(S+'/parts/m2_down.tpl').read()
out=tpl.replace('{{FN_ROWS}}',arr).replace('{{RAP_BASE}}',base('replace_admin_permission_grants','fn_replace_admin_permission_grants')).replace('{{MN_BASE}}',base('member_notification_texts_problem','fn_member_notification_texts_problem')).replace('{{DROP_FNS}}',drops)
open('/Users/donald/Documents/project/create_quiz_ai/supabase/rollback/20270102101000_market_pass_core_down.sql','w').write(out)
print('down rows', len(rows))
