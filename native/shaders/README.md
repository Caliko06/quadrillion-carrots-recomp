# Datos y shaders de Quadrillion Carrots en macOS

Desde la raíz del repositorio, con las herramientas de línea de comandos de Xcode, CMake y uv.

```sh
mkdir -p build/shaders
uv venv build/shaders/venv
uv pip install --python build/shaders/venv/bin/python UnityPy==1.25.4
git clone https://github.com/Unity-Technologies/HLSLcc.git build/shaders/HLSLcc
git -C build/shaders/HLSLcc checkout 3ea1fcd6bd0ac445bc078de0bf32f0950188577b
cmake -S build/shaders/HLSLcc -B build/shaders/hlslcc-build \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_BUILD_TYPE=Release
cmake --build build/shaders/hlslcc-build -j1
clang++ -std=c++17 -fobjc-arc -Ibuild/shaders/HLSLcc/include \
  native/shaders/metal-probe.mm -Lbuild/shaders/hlslcc-build -lhlslcc \
  -Wl,-rpath,@executable_path/hlslcc-build -framework Metal -framework Foundation \
  -o build/shaders/metal-probe

py=build/shaders/venv/bin/python
data=game/Quadrillion_Carrots_Data
work=build/shaders
mac='build/unity-mac/macos_arm64_player_nondevelopment_il2cpp/UnityPlayer.app/Contents/Resources/Data/Resources/unity default resources'

"$py" native/shaders/census.py "$data" "$work/game-census"
"$py" native/shaders/probe.py compare "$data/Resources/unity default resources" "$mac"
"$py" native/shaders/probe.py translate "$work/game-census/census.json" \
  "$work/metal-probe" "$work/translated"
"$py" native/shaders/stage-data.py "$data" "$mac" "$work/Quadrillion_Carrots_Data"
```

## Evidencia local

- El paquete oficial de Unity 6000.6.11f1, changeset `34837772f4f8`, dejó una sola variación en `build/unity-mac/`. Tanto el ejecutable como la dylib son Mach-O ARM64. El paquete y su payload temporal se eliminaron.
- `SerializedFile::ReadMetadata` en `0x11105fc` lee la plataforma después de la versión terminada en NUL. La prueba en `0x1110614–0x1110634` admite los valores 2, 3, 4, 5, 17, 19, 21, 24, 25, 27 y 41. Los 35 archivos serializados censados usan 19 (34 archivos) o 5 (un archivo). La prueba de arranque con los datos originales y `-batchmode -noaudio -force-metal` terminó en `Failed to load il2cpp`. Sigue pendiente verificar la carga de escenas, bundles y plugins con GameAssembly ARM64.
- El censo encontró 183 Shader y 16 ComputeShader distintos por nombre, 54,543 registros de subprogramas gráficos y 395 variantes únicas por kernel y renderer de cómputo, antes de deduplicar bytecode. El JSON registra archivos, path IDs, keywords y programas. La clasificación por nombre da 59 recursos internos, 46 en namespaces URP, 21 en namespaces de paquetes o proveedores, 10 en namespaces custom y 63 de procedencia sin confirmar.
- Los recursos oficiales contienen seis Shader con plataforma 14 y 62 programas Metal de tipos 23 y 24, además de cuatro ComputeShader con renderer 16. Los seis Shader están también en el recurso Windows con plataforma 14. Cuatro tienen segmentos Metal idénticos. El recurso Windows `unity_builtin_extra` trae 44 Shader con plataforma 4.
- El blob gráfico descomprimido comienza con un conteo y registros de 12 bytes `(offset, tamaño, segmento)`. En las 62 muestras oficiales, el encabezado Metal sigue a la longitud del payload y empieza con `0xf00dcafe`, offset de nombre 48, versión 7 y offset de MSL 60. Los offsets son relativos al magic. `CreateMetalShaderShaderLab` en `0xc31434–0xc31508` confirma el magic y el paso de nombre y fuente a `GpuProgramMetal::CreateFromShaderLabSource`. Los kernels de cómputo observados empiezan con `0xdeadcafe`, versión 2, offset 20 y tres dimensiones de grupo de 16 bits a partir de `+12`.
- `stage-data.py` crea una copia local e instala el recurso oficial de macOS tras comprobar que los 98 IDs y tipos coinciden. Se verificó el archivo instalado byte a byte contra el recurso oficial. La copia todavía contiene shaders del juego para D3D11.

## Cobertura

De 53,656 ocurrencias DXBC hay 30,358 contenedores únicos. HLSLcc y `newLibraryWithSource` compilaron 32 de 32 con `RDEF`, todos provenientes de `sharedassets0.assets`. Los otros 30,326 carecen de esa tabla. En una muestra de 48 gráficos y 43 de cómputo sin `RDEF`, todos terminaron en SIGSEGV. Un reporte de diagnóstico ubicó el acceso inválido en `ShaderInfo::GetShaderVarFromOffset`. El traductor por lotes clasifica esos casos como `missing_rdef` y registra el resto en `translated/results.json`.

Faltan reconstruir o remapear bindings desde la reflexión serializada de Unity, validar layouts y enlaces entre etapas con pipelines Metal, y reserializar las variantes traducidas dentro de los assets. Cobertura con bindings verificados e insertados en datos del juego: 0 de 30,358. Los MSL compilados son artefactos de prueba independientes.

## Conversión a Metal

```sh
cd build/macshaders && ../shaders/venv/bin/python -I ../../native/shaders/macmetal.py convert \
  ../../game/Quadrillion_Carrots_Data converted2 --used ../../native/build/daisy/learn
```

`macmetal.py` agrega a cada Shader los programas Metal (plataforma 14) y a cada ComputeShader sus variantes, con los
bindings que el juego serializa. Resultado del 2026-12-16 en los ocho archivos con shaders: 7,534 de 7,534 vértices, 46,361 de 46,363
píxeles y 59 de 59 de cómputo (los dos fallos: `sampleinfo` y `u1 in texture`). Convertido no quiere decir verificado:
con la conversión anterior (40,581 píxeles) el menú y la granja se dibujaban, con la granja lavada; esta
todavía no se ha visto en pantalla. `extract.py` y `mtlharness.m` sirven para compilar todos los programas fuera del juego.
