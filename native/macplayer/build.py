#!/usr/bin/env python3
"""Link the local lifted Windows runtime into the official ARM64 player."""
import concurrent.futures, os, pathlib, plistlib, subprocess, pefile, sys
P = pathlib.Path
here = P(__file__).resolve().parent
root = here.parents[1]
out = root/'build/macplayer'
src = out/'src'
app = out/'UnityPlayer.app'
contents = app/'Contents'
data = contents/'Resources/Data'
guest = out/'data'
pre = root/'build/daisy-src/build/app_Carrots/pre'
out.mkdir(exist_ok=True)
os.chdir(out)
def run(*args):
    subprocess.run(args, check=True)
def clone(a,b):
    if not b.exists():
        run('cp','-cR',a,b)
clone(root/'native/build/daisy/src',src)
if not app.exists():
    clone(next((root/'build/unity-mac').glob('macos_arm64*/UnityPlayer.app')),app)
    data.rename(out/'stock')
    clone(root/'game/Quadrillion_Carrots_Data',data)
    run('cp','-c',out/'stock/Resources/unity default resources',out/'resources.tmp')
    (out/'resources.tmp').replace(data/'Resources/unity default resources')
run(root/'build/shaders/venv/bin/python',here/'metal.py',*sys.argv[1:])
run(sys.executable,here/'picture.py',data,'100','auto')   # the original picture. 50 fsr: the scene at half size per side, 32 -> 59 fps at 4K on a base M4, softer foliage
guest.mkdir(exist_ok=True)
for name in ['GameAssembly.dll','baselib.dll']:
    clone(root/'game'/name,guest/name)
if not (guest/'Quadrillion_Carrots_Data').exists():
    (guest/'Quadrillion_Carrots_Data').symlink_to(data)
save = guest/'AppData/OWN IT SOLUTIONS/Quadrillion Carrots'
save.parent.mkdir(parents=True,exist_ok=True)
clone(root/'build/save-backup', save)
local = out/'home/Library/Application Support/OWN IT SOLUTIONS/Quadrillion Carrots'
local.mkdir(parents=True, exist_ok=True)
for folder in ('Game','Platform'):
    clone(root/'build/save-backup'/folder, local/folder)
run('clang','-O2','-dynamiclib',here/'bootstrap.m','-framework','Cocoa','-framework','AudioUnit','-framework','Metal','-framework','QuartzCore','-o',contents/'Frameworks/Startup.dylib')
run('clang','-O2',here/'launch.c','-framework','CoreGraphics','-o',contents/'MacOS/Carrots')
icon = root/'Quadrillion Carrots.app/Contents/Resources/QuadrillionCarrots.icns'
if icon.exists(): run('cp',icon,contents/'Resources')
(contents/'Info.plist').write_bytes(plistlib.dumps(dict(
    CFBundleExecutable='Carrots', CFBundleName='Quadrillion Carrots', CFBundlePackageType='APPL',
    CFBundleIdentifier='local.quadrillion-carrots.mac', CFBundleIconFile='QuadrillionCarrots',
    CFBundleShortVersionString='1.0', CFBundleVersion='1', LSMinimumSystemVersion='14.0',
    LSApplicationCategoryType='public.app-category.games', LSSupportsGameMode=True, GCSupportsGameMode=True,
    NSPrincipalClass='PlayerApplication', NSHighResolutionCapable=True)))
run('codesign','-fs','-',contents/'MacOS/UnityPlayer')
for f in ['loader.c','a64glue.c','d9glue.m']:
    path = src/'w64'/f
    code = (root/'native/build/daisy/src/w64'/f).read_text().replace('_mh_execute_header','_mh_dylib_header')
    if f=='a64glue.c':
        code = code.replace('const a64_thunk *t = thunk_at(a);','''extern int bridge_call(cpu_t *, uint64_t);
        int action=bridge_call(c,a); if(action==2) continue; if(action) { c->eip = LD64(0, c->r[4]); c->r[4] += 8; continue; }
        const a64_thunk *t = thunk_at(a);''')
    if path.read_text()!=code: path.write_text(code)
mods = (src/'mods.c').read_text()
import re
for k in '023':
    mods = re.sub(r'\{&m%d_mod,[^}]+\}, '%int(k),'',mods).replace('&m'+k+'_mod,','')
if not P('modules.c').exists() or P('modules.c').read_text()!=mods:
    P('modules.c').write_text(mods)
P('obj').mkdir(exist_ok=True)
def compile(f):
    o=P('obj')/(f.name+'.o')
    dep=[f]
    if '.a64.' in f.name: dep.append(P(str(f).replace('.a64.','.')))
    if not o.exists() or any(d.stat().st_mtime>o.stat().st_mtime for d in dep):
        run('clang','-arch','arm64','-O2','-g','-Wno-everything','-Werror=implicit-function-declaration','-Isrc','-Isrc/w64','-Wa,-Isrc','-c',f,'-o',o)
    return o
files=[*sorted((src/'w64').glob('*.a64.[cm]')),src/'w64/a64glue.c',P('modules.c'),*[src/f'm{k}.s' for k in '1456'],src/'mark/a.c',src/'mark/z.c']
with concurrent.futures.ThreadPoolExecutor(7) as pool:
    objects=list(pool.map(compile,files))
objects=objects[:-1]+sorted(pre.glob('src_m[1456]_*.o'))+objects[-1:]
pe = pefile.PE(str(root/'game/GameAssembly.dll'),fast_load=True)
pe.parse_data_directories([0])
names={s.name.decode():s.address for s in pe.DIRECTORY_ENTRY_EXPORT.symbols if s.name and s.name.startswith(b'il2cpp_')}
def boolean(name):
    return ('_is_' in name and name != 'il2cpp_string_is_interned') or '_has_' in name or '_try_' in name or name=='il2cpp_type_equals'
P('api.inc').write_text(''.join(f'API({name}, {addr:#x}, {int(boolean(name))})\n' for name,addr in names.items()))
P('exports').write_text(''.join('_'+n+'\n' for n in names))
fw='Cocoa Metal QuartzCore IOSurface OpenGL AudioToolbox CoreAudio GameController Security'
def link():
    run('clang','-arch','arm64','-dynamiclib','-O2','-g','-Isrc','-I.',here/'bridge.c',here/'unwind.cpp','-lc++',*objects,
        *[a for f in fw.split() for a in ('-framework',f)],'-Wl,-w,-x,-exported_symbols_list,exports','-o','GameAssembly.dylib')
    P('GameAssembly.dylib').replace(contents/'Frameworks/GameAssembly.dylib')
    run('codesign','-fs','-',contents/'Frameworks/GameAssembly.dylib')

if not P('signatures.inc').exists() or P('signatures.inc').stat().st_mtime<max((here/f).stat().st_mtime for f in ('signatures.py','abi.py')):   # an old table silently leaves bools dirty
    link()
    run('env',f'W64_ROOT={guest}','W64_EAGER=1','W64_MUTE=1','W64_NOALERT=1',
        'CARROTS_STEAM_READONLY=1',sys.executable,here/'signatures.py')
link()
