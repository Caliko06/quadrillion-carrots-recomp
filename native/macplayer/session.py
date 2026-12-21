#!/usr/bin/env python3
"""What happened in a play session, from the recorder's file (blackbox.h). Works after a crash, a kill or while the game is open.
    native/macplayer/session.py [<folder or box.bin>] [--events] [--json] [--export]
Without a folder: the newest one in native/build/mac/sessions. --events: every event. --export: zip of the session next to it."""
import bisect, collections, json, mmap, pathlib, struct, subprocess, sys, time, zipfile
ROOT=pathlib.Path(__file__).resolve().parents[2]; FRAMES,EVENTS=1<<18,1<<16
KEYS=dict(zip([0,1,2,3,4,5,6,7,8,9,11,12,13,14,15,16,17,18,19,20,21,23,31,32,34,35,36,37,38,40,45,46,48,49,53,56,59,123,124,125,126],
    'A S D F H G Z X C V B Q W E R Y T 1 2 3 4 5 O U I P Enter L J K N M Tab Space Esc Shift Ctrl Left Right Down Up'.split()))
def load(path):
    with open(path,'rb') as file: m=mmap.mmap(file.fileno(),0,access=mmap.ACCESS_READ)
    _,version,pid,wall,up,period,nf,ne,clean,_,beat,unity,game=struct.unpack_from('<8sIIdddIIIIdQQ',m)
    frames=[]; events=[]
    for n in range(max(1,nf-FRAMES+1),nf+1):
        f=struct.unpack_from('<dddfffIIhhf',m,16384+n%FRAMES*64)
        if f[6]==n: frames.append(dict(zip(('start','target','shown','main','gpu','gpu_end','n','flags','dx','dy','main_cpu'),f)))
    for k in range(max(0,ne-EVENTS),ne):
        o=16384+FRAMES*64+k%EVENTS*64; t,n,kind,count=struct.unpack_from('<dIHH',m,o); b=m[o+16:o+64]; events.append((t,n,kind,count,b))
    events.sort(key=lambda e:e[0])
    return dict(pid=pid,wall=wall,up=up,period=period or 1/60,clean=clean,beat=beat,unity=unity,game=game,frames=frames,events=events)
def describe(kind,count,b):
    f=struct.unpack('<12f',b); i=struct.unpack('<12i',b); x=f' x{count}' if count>1 else ''
    return {1:lambda:f'key {KEYS.get(i[0],i[0])} {"down" if i[1] else "up"}',2:lambda:f'mouse {i[0]} {"down" if i[1] else "up"} at {f[2]:.2f},{f[3]:.2f}',3:lambda:f'wheel {f[0]:+.1f}',
        4:lambda:'window in front' if i[0] else 'window left the front',5:lambda:f'{b[:44].split(bytes(1))[0].decode(errors="replace")} {f[11]:g}{x}'.replace('_Injected',''),6:lambda:f'stall, {f[0]:.0f} ms and still going',
        8:lambda:f'flicker: {count} of 2304 spots, {f[0]*100:.0f} % at {f[1]:.2f},{f[2]:.2f}',9:lambda:f'game saved, {i[0]} bytes',10:lambda:f'memory {f[0]:.0f} MB',12:lambda:f'GPU busy {f[0]:.0f} % (renderer {f[1]:.0f}, tiler {f[2]:.0f}); game CPU {f[3]:.2f} W (P cores {f[4]:.2f}), task {f[5]:.2f} W, GPU {f[6]:.0f} ms/s'}.get(kind,lambda:'')()
def symbols(s,tops):
    """addresses of the stalls -> function names; the player must still be the same build"""
    lib=next((p for p in (
        ROOT/'native/build/mac/Quadrillion Carrots.app',
        ROOT/'build/macplayer/UnityPlayer.app',
        pathlib.Path.home()/'Library/Application Support/QuadrillionCarrots-Mac/Quadrillion Carrots.app',
    ) if p.exists()),None)
    if not lib or not s['unity']: return {}
    dy=lib/'Contents/Frameworks/UnityPlayer.dylib'; a=[x for x in tops if 0<=x-s['unity']<0x4000000]
    if not a: return {}
    r=subprocess.run(['atos','-o',dy,'-arch','arm64','-l',hex(s['unity']),*map(hex,a)],capture_output=True,text=True).stdout.splitlines()
    return dict(zip(a,(x.split(' (in')[0] for x in r)))
def report(path):
    s=load(path); F=s['frames']; E=s['events']; R=dict(file=str(path),start=time.strftime('%F %T',time.localtime(s['wall'])))
    if not F: R['end']='no frame was drawn'; return s,R
    alive=subprocess.run(['ps','-p',str(s['pid']),'-o','comm='],capture_output=True,text=True).stdout
    R['end']='still open' if 'UnityPlayer' in alive else 'closed normally' if s['clean'] or any(e[4].startswith(b'Application::Quit') for e in E[-400:]) else f'ENDED ABRUPTLY {s["beat"]-s["up"]:.1f} s after the start'
    R['minutes']=round((F[-1]['start']-F[0]['start'])/60,2); P=s['period']
    front=[(e[0],struct.unpack_from('<i',e[4])[0]) for e in E if e[2]==4]
    def away(t): k=bisect.bisect(front,(t,9))-1; return k>=0 and not front[k][1]
    gaps=[]
    for a,b in zip(F,F[1:]):
        d=b['start']-a['start']
        if not away(a['start']) and not away(b['start']): gaps.append((d,a,b))
    ds=sorted(g[0] for g in gaps) or [P]; R['frames']=len(F); R['fps']=round(len(ds)/sum(ds),1); R['ms_p50_p99_max']=[round(ds[int(len(ds)*q)]*1e3,1) for q in (.5,.99)]+[round(ds[-1]*1e3,1)]
    R['gpu_ms_p50_p99']=[round(sorted(f['gpu'] for f in F)[int(len(F)*q)],1) for q in (.5,.99)]; R['main_ms_p50_p99']=[round(sorted(f['main'] for f in F)[int(len(F)*q)],1) for q in (.5,.99)]
    if any(f['main_cpu'] for f in F): R['main_cpu_ms_p50_p99']=[round(sorted(f['main_cpu'] for f in F)[int(len(F)*q)],1) for q in (.5,.99)]   # the rest of main is waiting (render thread, GPU)
    lat=sorted((f['shown']-f['start'])*1e3 for f in F if f['shown']); R['start_to_glass_ms_p50']=round(lat[len(lat)//2],1) if lat else None
    R['skipped_by_pacing']=sum(f['flags']&1 for f in F)
    stacks=collections.defaultdict(list)
    for e in E:
        if e[2]==7: stacks[e[1]].append(struct.unpack('<6Q',e[4]))
    tall=[g for g in gaps if g[0]>P*1.6]; R['missed_refreshes']=len(tall); names=symbols(s,{x for v in stacks.values() for t in v for x in t})
    R['hitches']=[]
    for d,a,b in sorted(tall,key=lambda g:-g[0])[:15]:
        why='main thread' if a['main']>d*700 else 'GPU' if a['gpu_end']>P*2e3 else 'neither: the drawable or the system'
        near=[describe(*e[2:]) for e in E if a['start']-.3<=e[0]<=b['start']+1 and e[2] in (1,2,4,9)]
        top=collections.Counter(next((names[x] for x in t if x in names),'game code') for t in stacks.get(a['n'],[])).most_common(3)
        R['hitches'].append(dict(at=round(a['start']-s['up'],2),ms=round(d*1e3),why=why,main=round(a['main'],1),gpu_end=round(a['gpu_end'],1),near=near[:6],stacks=top))
    # an action the player makes and the engine is asked nothing within .4 s
    react=[]; seen={}      # what the engine is asked every frame anyway is no answer: only calls not seen in the second before
    for e in E:
        if e[2]==5 and not e[4].startswith(b'!'):
            if e[0]-seen.get(e[4],-9)>1: react.append(e[0])
            seen[e[4]]=e[0]
    R['actions']=0; dead=collections.Counter(); R['unanswered']=[]
    for e in E:
        if e[2] in (1,2) and struct.unpack_from('<2i',e[4])[1]:
            R['actions']+=1; k=bisect.bisect(react,e[0])
            if k>=len(react) or react[k]-e[0]>.4: dead[describe(*e[2:]).split(' at')[0]]+=1; R['unanswered'].append(round(e[0]-s['up'],2))
    R['unanswered_by_input']=dict(dead.most_common(12)); R['unanswered']=R['unanswered'][:40]
    wrong=collections.Counter()
    for e in E:
        if e[2]==5 and e[4].startswith(b'!'): wrong[describe(*e[2:]).split(' 0')[0]]+=max(1,e[3])
    R['false_that_arrived_as_garbage']=dict(wrong.most_common(20)); fl=[e for e in E if e[2]==8]; R['flicker_seconds']=len(fl); R['flicker']=[[round(e[0]-s['up'],1),describe(*e[2:])] for e in sorted(fl,key=lambda e:-e[3])[:6]]
    gload=[(e[0],struct.unpack_from('<f',e[4])[0]) for e in E if e[2]==12 and not away(e[0])]
    pw=[struct.unpack_from('<7f',e[4]) for e in E if e[2]==12 and not away(e[0])]; pw=[x for x in pw if x[3]>0][len(pw)//5:]   # after loading
    if pw: R['power_W_cpu_pcores_task_gpu_ms_per_s']=[round(sum(x[i] for x in pw)/len(pw),2) for i in (3,4,5,6)]
    chip=[struct.unpack_from('<10f',e[4]) for e in E if e[2]==12 and not away(e[0])]; chip=[x for x in chip if x[7]>0][len(chip)//5:]
    if chip: R['chip_W_gpu_cpu_dram']=[round(sum(x[i] for x in chip)/len(chip),2) for i in (7,8,9)]   # the whole chip: other apps count too
    if gload:   # the GPU's own count, per second of play: is a slow stretch the GPU's doing?
        st=[f['start'] for f in F]; per=[]
        for t,u in gload:
            a=bisect.bisect(st,t-1); b=bisect.bisect(st,t); per.append((b-a,u))
        for name,lo,hi in (('at 58+ fps',58,999),('at 50-57 fps',50,58),('under 50 fps',0,50)):
            u=sorted(x for n,x in per if lo<=n<hi)
            if u: R['gpu_busy_pct_'+name.replace(' ','_')]=dict(seconds=len(u),p50=u[len(u)//2],p90=u[int(len(u)*.9)])
    R['saves']=[round(e[0]-s['up'],1) for e in E if e[2]==9]; mem=[struct.unpack_from('<f',e[4])[0] for e in E if e[2]==10]; R['memory_mb_first_max_last']=[round(x) for x in (mem[0],max(mem),mem[-1])] if mem else []
    log=pathlib.Path(path).parent/'Player.log'
    if log.exists(): R['log_errors']=[f'{n} x {k[:160]}' for k,n in collections.Counter(l.strip() for l in log.read_text(errors='replace').splitlines() if 'Exception' in l or 'no code at' in l).most_common(8)]
    return s,R
if __name__=='__main__':
    a=[x for x in sys.argv[1:] if not x.startswith('--')]; p=pathlib.Path(a[0]) if a else max((ROOT/'native/build/mac/sessions').glob('2*'))
    if p.is_dir(): p=p/'box.bin'
    s,R=report(p)
    if '--events' in sys.argv:
        for e in s['events']:
            if e[2]!=7: print(f'{e[0]-s["up"]:9.3f} {e[1]:7} {describe(*e[2:])}')
    elif '--json' in sys.argv: print(json.dumps(R,indent=1))
    else:
        for k,v in R.items():
            if isinstance(v,list) and v and isinstance(v[0],(dict,list)): print(k+':'); [print('   ',x if isinstance(x,list) else '  '.join(f'{a}={b}' for a,b in x.items())) for x in v]
            else: print(f'{k}: {v}')
    if '--export' in sys.argv:
        z=p.parent.with_suffix('.zip')
        with zipfile.ZipFile(z,'w',zipfile.ZIP_DEFLATED) as o:
            for f in p.parent.iterdir(): o.write(f,f.name)
            o.writestr('report.json',json.dumps(R,indent=1))
        print(z)
