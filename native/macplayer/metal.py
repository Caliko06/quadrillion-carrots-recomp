"""Select Metal and the render pipeline in the private data clone."""
import struct
from pathlib import Path
import UnityPy

path=Path('UnityPlayer.app/Contents/Resources/Data/globalgamemanagers')
def settings():
    return next(o for o in UnityPy.load(str(path)).objects if o.type.name=='BuildSettings')

obj=settings()
if obj.read_typetree()['m_GraphicsAPIs']==[2]:
    assert obj.get_raw_data().endswith(struct.pack('<II',1,2))
    with path.open('r+b') as f:
        f.seek(obj.byte_start+obj.byte_size-4)
        f.write(struct.pack('<I',16))
assert settings().read_typetree()['m_GraphicsAPIs']==[16]
for i,scene in enumerate(settings().read_typetree()['scenes']):
    print(i,scene)

# Until URP compute kernels are translated, request the built-in pipeline.
# Always derive references from the original so --urp restores the exact bytes.
import sys
original=Path('../../game/Quadrillion_Carrots_Data/globalgamemanagers')
for source in UnityPy.load(str(original)).objects:
    if source.type.name not in ('GraphicsSettings','QualitySettings'):
        continue
    fields=source.read_typetree()
    if source.type.name=='GraphicsSettings':
        refs=[fields['m_CustomRenderPipeline'],fields['m_CurrentRenderPipelineGlobalSettings']]
    else:
        refs=[q['customRenderPipeline'] for q in fields['m_QualitySettings']]
    raw=source.get_raw_data()
    for ref in refs:
        value=struct.pack('<iq',ref['m_FileID'],ref['m_PathID'])
        assert raw.count(value)==1
        with path.open('r+b') as f:
            f.seek(source.byte_start+raw.index(value))
            assert f.read(12) in (value,bytes(12))
            f.seek(-12,1)
            f.write(value if '--urp' in sys.argv else bytes(12))

# The Windows build asks for split graphics jobs (mode 6). On Metal that ends in a bus error in
# ConstantBuffersMetal::PrepareConstantBuffer (constant buffer index past the end); 2 is the ordinary render thread.
boot=Path('UnityPlayer.app/Contents/Resources/Data/boot.config')
text=boot.read_text().replace('gfx-enable-gfx-jobs=1','gfx-enable-gfx-jobs=0').replace('gfx-threading-mode=6','gfx-threading-mode=2')
boot.unlink(); boot.write_text(text)
