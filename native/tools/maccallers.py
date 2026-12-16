"""Who calls a function of the Mac UnityPlayer.dylib.  (cd build/macplayer; python3 -I ../../native/tools/maccallers.py <regex of symbol or stub>...)"""
import re,pickle,bisect,sys
syms=pickle.load(open('syms.pkl','rb')); ks=[s[0] for s in syms]
T={s[0]:s[1] for s in syms if any(re.search(q,s[1]) for q in sys.argv[1:])}; out={}
for l in open('unity.asm',errors='replace'):
    m=re.match(r'([0-9a-f]{16})\tbl?\t(0x[0-9a-f]+)(.*)',l)
    if not m: continue
    t=int(m[2],16); n=T.get(t) or next((m[3].strip('; \n') for q in sys.argv[1:] if 'stub' in m[3] and re.search(q,m[3])),None)
    if n:
        a=int(m[1],16); i=bisect.bisect_right(ks,a)-1
        if syms[i][0]!=t: out.setdefault(n[:110],[]).append(f'{a:#x} {syms[i][1][:100]}')
for n,c in out.items():
    print('==',n); [print('   ',x) for x in dict.fromkeys(c)]
