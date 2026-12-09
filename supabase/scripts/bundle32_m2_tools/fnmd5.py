import re,hashlib,sys,json
src=open(sys.argv[1]).read()
out={}
for m in re.finditer(r'(CREATE OR REPLACE FUNCTION public\.([a-z_0-9]+)\((.*?)\)\n.*?AS )\$(fn_[a-z_0-9]+)\$\n(.*?)\$\4\$;', src, re.S):
    head, name, body = m.group(1), m.group(2), m.group(5)
    out[name]=hashlib.md5((head+'$function$\n'+body+'$function$\n').encode()).hexdigest()
print(json.dumps(out))
