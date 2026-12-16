import sys,os,time
H=os.path.expanduser('~/RE-CARROTS/build/daisy'); sys.path.insert(0,H); sys.path.insert(0,H+'/pe2mac')
os.environ['LIFT_PROCS']='10'
from pe2mac import lift_a64
B=os.path.expanduser('~/RE-CARROTS/build/ga'); os.makedirs(B+'/src',exist_ok=True); t=time.time()
pe,rw,lf,_=lift_a64.lift(os.path.expanduser('~/RE-CARROTS/build/GameAssembly.dll'),'m5a',B+'/src/m5_a64',0x10011000000)
open(B+'/src/m5.img','wb').write(bytes(pe.img[:pe.size])); print('LIFTED',lf.stats,hex(pe.base),hex(pe.size),hex(pe.entry),round(time.time()-t),flush=True); open(B+'/done','w')
