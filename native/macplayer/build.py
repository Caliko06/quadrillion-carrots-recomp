#!/usr/bin/env python3
"""Link the local lifted Windows runtime into the official ARM64 player."""
import concurrent.futures, os, pathlib, plistlib, subprocess, pefile, sys
P = pathlib.Path
here = P(__file__).resolve().parent
root = here.parents[1]
out = root/'build/macplayer'
PY = root/'build/shaders/venv/bin/python'
if not PY.exists(): PY = pathlib.Path(sys.executable)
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
run(PY,here/'metal.py',*sys.argv[1:])
# The converted shaders (native/shaders: macmetal.py, or update.py from the previous build). The engine's own default
# resources stay the official Mac player's.
merged = root/'build/macshaders/merged'
if not merged.is_dir():
    raise SystemExit(f'missing {merged.relative_to(root)}: convert the shaders first with native/shaders/macmetal.py convert (see README)')
for f in sorted(p for p in merged.rglob('*') if p.is_file() and p.name!='unity default resources'):
    run('cp','-c',f,out/'asset.tmp'); (out/'asset.tmp').replace(data/f.relative_to(merged))
plugins = contents/'PlugIns'; plugins.mkdir(exist_ok=True)
burst = root/'build/burst/lib_burst_generated.bundle'
if burst.exists():
    run('cp','-c',burst,plugins)
    if not (plugins/'lib_burst_generated.dylib').is_symlink(): (plugins/'lib_burst_generated.dylib').symlink_to('lib_burst_generated.bundle')
else:
    print('build.py: no build/burst/lib_burst_generated.bundle yet; run native/burst/burstlib.py and build.py again to add native Burst jobs', flush=True)
shcache = root/'build/shadercache'   # optional baseline archives; shadercache.h also learns into Application Support
if shcache.exists(): clone(shcache,contents/'Resources/Shaders')
else: (contents/'Resources/Shaders').mkdir(parents=True, exist_ok=True)
run(PY,here/'picture.py',data,'100','linear')   # the original picture (the game ships linear since build 27552034). 50 fsr: the scene at half size per side, 32 -> 59 fps at 4K on a base M4, softer foliage
run(PY,here/'shadowmap.py',data,'1024')   # see shadowmap.py; 1024 is what the installed app has since 2026-12-19 (59.7 fps against 53.1 at 2048)
guest.mkdir(exist_ok=True)
for name in ['GameAssembly.dll','baselib.dll']:
    clone(root/'game'/name,guest/name)
if not (guest/'Quadrillion_Carrots_Data').exists():
    (guest/'Quadrillion_Carrots_Data').symlink_to(data)
# Self-contained copy inside the bundle: the downloadable .app runs alone, with no sibling data/ folder
# (launch.c picks this folder when <root>/data does not exist). The symlink is relative so the app can be moved.
game_dir = contents/'Resources/Game'
game_dir.mkdir(exist_ok=True)
for name in ['GameAssembly.dll','baselib.dll']:
    if not (game_dir/name).exists(): clone(root/'game'/name, game_dir/name)
glink = game_dir/'Quadrillion_Carrots_Data'
if not glink.exists(): glink.symlink_to('../Data')
save = guest/'AppData/OWN IT SOLUTIONS/Quadrillion Carrots'
save.parent.mkdir(parents=True,exist_ok=True)
seed = root/'build/save-backup'   # optional: a save copy to seed the clean game folder (ignored by git)
if seed.exists(): clone(seed, save)
run(PY,here.parent/'tools/guestaddr.py')   # guest.h, for vquery.h
local = out/'home/Library/Application Support/OWN IT SOLUTIONS/Quadrillion Carrots'
local.mkdir(parents=True, exist_ok=True)
if seed.exists():
    for folder in ('Game','Platform'):
        clone(seed/folder, local/folder)
run('clang','-O2','-mmacosx-version-min=14.0','-dynamiclib','-fno-objc-arc','-Wno-deprecated-declarations','-Wl,-install_name,@rpath/Startup.dylib',here/'bootstrap.m','-framework','Cocoa','-framework','AudioUnit','-framework','Metal','-framework','QuartzCore','-framework','IOKit','-lIOReport','-o',contents/'Frameworks/Startup.dylib')
run('clang','-O2','-mmacosx-version-min=14.0',here/'launch.c','-framework','CoreGraphics','-o',contents/'MacOS/Carrots')
icon = root/'Quadrillion Carrots.app/Contents/Resources/QuadrillionCarrots.icns'
if icon.exists(): run('cp',icon,contents/'Resources')
(contents/'Info.plist').write_bytes(plistlib.dumps(dict(
    CFBundleExecutable='Carrots', CFBundleName='Quadrillion Carrots', CFBundlePackageType='APPL',
    CFBundleIdentifier='local.quadrillion-carrots.mac', CFBundleIconFile='QuadrillionCarrots',
    CFBundleShortVersionString='1.0', CFBundleVersion='1', LSMinimumSystemVersion='14.0',
    LSApplicationCategoryType='public.app-category.games', LSSupportsGameMode=True, GCSupportsGameMode=True,
    NSPrincipalClass='PlayerApplication', NSHighResolutionCapable=False)))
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
        run('clang','-arch','arm64','-mmacosx-version-min=14.0','-O2','-g','-Wno-everything','-Werror=implicit-function-declaration','-Isrc','-Isrc/w64','-Wa,-Isrc','-c',f,'-o',o)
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
api_txt=''.join(f'API({name}, {addr:#x}, {int(boolean(name))})\n' for name,addr in names.items())
if not P('api.inc').exists() or P('api.inc').read_text()!=api_txt: P('api.inc').write_text(api_txt)
exp_txt=''.join('_'+n+'\n' for n in names)
if not P('exports').exists() or P('exports').read_text()!=exp_txt: P('exports').write_text(exp_txt)
fw='Cocoa Metal QuartzCore IOSurface OpenGL AudioToolbox CoreAudio GameController Security'
ga = contents/'Frameworks/GameAssembly.dylib'
def link():
    run('clang','-arch','arm64','-mmacosx-version-min=14.0','-dynamiclib','-O2','-g','-Isrc','-I.',here/'bridge.c',here/'unwind.cpp','-lc++',*objects,
        *[a for f in fw.split() for a in ('-framework',f)],'-Wl,-w,-x,-exported_symbols_list,exports','-o','GameAssembly.dylib')
    P('GameAssembly.dylib').replace(ga)
    run('codesign','-fs','-',ga)

if not P('signatures.inc').exists() or P('signatures.inc').stat().st_mtime<max((here/f).stat().st_mtime for f in ('signatures.py','abi.py')):   # an old table silently leaves bools dirty
    link()
    run('env',f'W64_ROOT={guest}','W64_EAGER=1','W64_MUTE=1','W64_NOALERT=1',
        PY,here/'signatures.py')
deps = [here/'bridge.c', here/'unwind.cpp', P('signatures.inc'), P('api.inc'), P('exports'), *objects]
if not ga.exists() or ga.stat().st_mtime < max(d.stat().st_mtime for d in deps):
    link()
# Sign every nested Mach-O, then the outer bundle once all resources are final so its seal is valid.
for code in [contents/'Frameworks/UnityPlayer.dylib', ga, contents/'Frameworks/Startup.dylib',
             contents/'PlugIns/lib_burst_generated.bundle', contents/'MacOS/UnityPlayer', contents/'MacOS/Carrots']:
    if code.exists(): run('codesign','--force','--sign','-',code)
run('codesign','--force','--sign','-',app)
run('codesign','--verify','--deep','--strict',app)
