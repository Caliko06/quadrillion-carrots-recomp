#!/usr/bin/env python3
"""Rebuild only the runtime of native/build/daisy after editing build/daisy-src/w64, skipping the minutes of lifting.

Copies the named w64 files into the build, compiles the runtime, links it with the lifted objects that the last full
native/build.sh left in pre/, and re-signs the app. Same compile and link flags as tools/daisy64.py.

usage: python3 -I -B native/relink.py [steam64.m d3d11.m ...]     (CARROTS_MAP=1 also writes bin.map for profiles)"""
import concurrent.futures as cf, os, shutil, subprocess, sys

R = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
H, L = f'{R}/build/daisy-src', os.environ.get('CARROTS_OUT') or f'{R}/native/build/daisy'
PRE = (os.environ.get('DAISY_BUILD') or f'{H}/build/app_Carrots') + '/pre'   # the lifted objects of the last full build

for n in sys.argv[1:]:
    shutil.copy(f'{H}/w64/{n}', f'{L}/src/w64/{n}')
os.chdir(L)
shutil.rmtree('obj', ignore_errors=True); os.makedirs('obj')

made = lambda f: f.rsplit('.', 1)[0].endswith('.a64')   # an arm64 entry file from an earlier build
srcs = sorted([f'src/{f}' for f in os.listdir('src') if f.endswith(('.c', '.m')) or (f.startswith('m') and f.endswith('.s'))]
              + [f'src/w64/{f}' for f in os.listdir('src/w64') if f.endswith(('.c', '.s', '.m'))])
srcs = [f for f in srcs if not made(f)]

def thunks(f):
    o = f.rsplit('.', 1); o = o[0] + '.a64.' + o[1]
    r = subprocess.run([sys.executable, '-I', '-B', f'{H}/tools/a64thunks.py', f, o, '-I', 'src', '-I', 'src/w64'], capture_output=True, text=True)
    if r.returncode: sys.exit(f'thunks failed for {f}: {(r.stdout + r.stderr).strip()[:2000]}')
    return o

with cf.ThreadPoolExecutor(os.cpu_count()) as ex:
    gen = list(ex.map(thunks, [f for f in srcs if f.endswith(('.c', '.m')) and not f.endswith('a64glue.c')]))
srcs = gen + [f for f in srcs if f.endswith(('.s', 'a64glue.c'))]
srcs += ['src/mark/a.c'] + sorted(f'src/{d}/{x}' for d in os.listdir('src') if d.endswith('_a64')
                                  for x in os.listdir(f'src/{d}') if x.endswith('.c')) + ['src/mark/z.c']

cc = ['clang', '-arch', 'arm64', '-O2', '-g', f'-fdebug-prefix-map={L}=.', f'-ffile-prefix-map={L}=.', '-Wno-everything',
      '-Werror=implicit-function-declaration', '-I', 'src', '-Wa,-Isrc', '-c']

def one(f):
    name = f.replace('/', '_') + '.o'
    if os.path.exists(f'{PRE}/{name}'):
        os.link(f'{PRE}/{name}', f'obj/{name}'); return ''
    x = ['-O2', '-fno-strict-aliasing', '-I', 'src/w64'] if '_a64/' in f else []
    r = subprocess.run(cc + x + [f, '-o', f'obj/{name}'], capture_output=True, text=True)
    return '' if r.returncode == 0 else f'{f}:\n' + '\n'.join(l for l in r.stderr.splitlines() if 'error' in l)[:2000]

with cf.ThreadPoolExecutor(os.cpu_count()) as ex:
    bad = [b for b in ex.map(one, srcs) if b]
if bad: sys.exit('compile failed\n' + '\n'.join(bad[:10]))

objs = ['obj/' + f.replace('/', '_') + '.o' for f in srcs]
frameworks = ['Cocoa', 'Metal', 'QuartzCore', 'IOSurface', 'OpenGL', 'AudioToolbox', 'CoreAudio', 'GameController', 'Security']
r = subprocess.run(['clang', '-arch', 'arm64', '-g', f'-Wl,-oso_prefix,{L}/', '-Wl,-w', '-Wl,-S', '-Wl,-x']
                   + [a for f in frameworks for a in ('-framework', f)] + (['-Wl,-map,bin.map'] if os.environ.get('CARROTS_MAP') else []) + ['-o', 'bin'] + objs + open('src/flags').read().split(),
                   capture_output=True, text=True)
if r.returncode: sys.exit('link failed\n' + '\n'.join(l for l in r.stderr.splitlines() if 'Undefined' in l or '"_' in l or 'error' in l)[:4000])
shutil.rmtree('obj')
exe = 'Carrots.app/Contents/MacOS/Carrots'
os.remove(exe); shutil.copy('bin', exe)   # a new file: macOS kills a Mach-O rewritten in place
for target in ('Carrots.app/Contents/Helpers/dxshader', 'Carrots.app'):
    subprocess.run(['codesign', '-s', '-', '-f', target], check=True, capture_output=True)
print('relinked:', len(objs), 'objects,', f'{os.path.getsize("bin") / 1e9:.2f} GB')
