"""abi.txt: every internal call as `name|result|arg,arg,...` (headless).  bash native/macplayer/abi.sh abidump.py"""
import os,abi
p=os.getcwd()+'/abi.txt'; open('signatures.inc').close(); abi.start()
open(p,'w').write('\n'.join(f'{n}|{r}|{",".join(a)}' for n,r,a in abi.icalls())); os._exit(0)
