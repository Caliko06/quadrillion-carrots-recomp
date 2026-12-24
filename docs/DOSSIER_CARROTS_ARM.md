# DOSSIER — Quadrillion Carrots: port nativo ARM64 (Mac player)

> **Nota histórica (documento de trabajo, en español):** instantánea del 2026-12-18. Algunas rutas y estados descritos ya cambiaron; la referencia actual es el [README](../README.md).

**Para quién:** consultor o agente que llega sin contexto previo del port.
**Qué es:** informe completo de arquitectura, estado, evidencia medida y diagnóstico de dos síntomas reportados por el dueño: (1) bajas de FPS a mitad de gameplay y (2) ciertas texturas fijas que “medio parpadean”.
**Repo auditado:** `~/RE-CARROTS` (HEAD `8b2601c`, rama `main`; `git status` solo muestra `.DS_Store`).
**Build/juego observado:** app instalada del Mac player en el mini M4: `~/Library/Application Support/QuadrillionCarrots-Mac/Quadrillion Carrots.app`; sesiones del dueño en `~/Library/Application Support/QuadrillionCarrots-Mac/sessions/`.
**Regla de evidencia:** `FACT` = leído en archivo/log/artefacto de esta sesión; `INFERENCIA` = conclusión razonada de esos datos; `UNKNOWN`/`UNMEASURED` = no hay dato. No se ejecutó el juego ni se modificó código; solo se creó este Markdown. **REA: N/A** (auditoría de fuente, logs, recorder y benchmarks existentes; sin desensamblado, xrefs, vtables ni inspección de binarios).
**Nota de idioma:** términos técnicos y rutas se dejan en inglés; el resto en español neutro.

---

## 0. Resumen ejecutivo en 12 líneas

1. **Qué se juega realmente:** el dueño juega la ruta **Mac player** (`native/macplayer`), no Wine ni el recompilado DAISY antiguo. Es el motor **Unity 6000.6.11f1 macOS ARM64 oficial** (`UnityPlayer.dylib`, 30.6 MB) ejecutando el **GameAssembly/baselib/steam originales de Windows x86-64 levantados a ARM64 por DAISY** y enlazados en `GameAssembly.dylib` (596.7 MB), más `Startup.dylib` inyectado que controla presentación, caché de shaders, input y logging.
2. **Síntoma 1 (caídas de FPS):** está **medido y es, en la mayor parte, GPU-bound**. En la última sesión (`20261218-152550`, 17.37 min, 1920x1080, M4): 55-60 fps los primeros 8 min; a partir del minuto ~8-9 cae a **45-51 fps**, con **GPU busy 99-100%** y el tiempo de GPU por frame subiendo de ~14-17 ms a ~38-50 ms. La memoria no crece (8.68 GB máximo, termina en 7.36 GB). El chip promedia **GPU 12.86 W / CPU 7.17 W / DRAM 1.8 W** en la sesión (medidor de chip completo).
3. **Evidencia de laboratorio que explica el peso GPU:** en el laboratorio (ventana 1280x803, offscreen), un frame de la zona con follaje costó **37.21 ms de suma de passes**; el pass de sombras 4096x4096 costó **18.76 ms**; el shader de hojas `Polyart/Dreamscape/Foliage/Leaves` (alpha-test/discard) pesó **16.53 ms** en ablación y quitando su `discard` bajó el pass de sombra de **18.92 a 2.39 ms**. Bajar la sombra a **2048** la dejó en **~6.93 ms**. En la sesión real se juega a **1920x1080** (2.02x más píxeles que 1280x803), por lo que el laboratorio **subestima** el costo de pantalla completa.
4. **Hitches puntuales ≠ caída sostenida:** además de la carga GPU, hay compilaciones de shaders/pipelines durante la partida (`374` pipelines “learnt” en la última sesión; 10 líneas `took >20 ms`), aunque el pico grande de 1.5 s ocurre al **volver al menú** (~1045 s), no en el tramo sostenido de gameplay. El warmup propio de Unity **se detiene en 0/714 variantes**.
5. **Síntoma 2 (parpadeo de texturas fijas):** **no hay evidencia instrumentada**. El recorder tiene un detector de flicker, pero está **apagado por defecto** (`MAC_FLICKER` no se define en `launch.c`); las 12 sesiones muestran `flicker_seconds: 0` y eso **no prueba ausencia**. Falta una captura con `MAC_FLICKER=1` y/o grabación/diff de frames.
6. **Hipótesis principales para el parpadeo (a confirmar, no confirmadas):** (a) inestabilidad temporal del render URP/High: sombras suaves 4 cascadas + SSAO + alpha-test de follaje, agravada por la reducción de shadow map 4096→2048; (b) diferencias de traducción/precisión de shaders D3D11→Metal (`macmetal.py`, fast-math `0x25`, 2 fallos de conversión, 10 avisos `platform 14 is not available in shader blob`, warmup 0/714); (c) cadencia `glass` bajo saturación GPU (3576 refreshes perdidos, frames presentados tarde/repetidos; esto explica judder, no necesariamente píxeles distintos); (d) la optimización `metalopt.h` que elimina el fragment shader en 3 pipelines de sombra auditados (bajo riesgo, sin comparación visual actual).

---

## 1. Glosario mínimo (para alguien que no conoce este port)

| Término | Qué significa aquí |
|---|---|
| Quadrillion Carrots | Juego Unity (Windows x86-64) de la carpeta `game/`: `Quadrillion_Carrots.exe`, `UnityPlayer.dll`, `GameAssembly.dll` (IL2CPP), `baselib.dll`, datos en `Quadrillion_Carrots_Data/`. |
| IL2CPP | Compilación de C# de Unity a C++ nativo → `GameAssembly.dll` x86-64 (64,420,352 B). Contiene la lógica del juego, no el renderer. |
| DAISY / `w64` | Runtime de recompilación de DAISY v1.3 (en `native/patches/daisy-v1.3-carrots.diff`, `native/build.sh`): traduce/ejecuta código Windows x86-64 en ARM64 y provee shims Win32. |
| `GameAssembly.dylib` | Resultado del Mac player: código IL2CPP de Windows levantado a ARM64 + runtime `w64` + `bridge.c` + `unwind.cpp`, enlazado como dylib para el UnityPlayer oficial (596,745,840 B en la app instalada). |
| Bridge / icall | Puente de llamadas entre el UnityPlayer nativo ARM64 y el código levantado: tabla de callbacks (`bridge.c`, `slots[16384]`), firmas tipadas en `signatures.inc` (generadas por `abi.py`/`signatures.py`), limpieza de bools/bytes y `unwind.cpp` para excepciones gestionadas. |
| `Startup.dylib` | Librería inyectada por `DYLD_INSERT_LIBRARIES` (`launch.c`). Instala hooks: recorder, input, caché de shaders, optimización de pipelines, presentación (`glass.h`), pacing, VirtualQuery. |
| URP | Universal Render Pipeline de Unity. La app actual usa URP (`Player.log`: shaders `Universal Render Pipeline/Lit`, `Hidden/Universal Render Pipeline/ScreenSpaceAmbientOcclusion`, etc.), no la ruta built-in antigua que describe `native/macplayer/README.md`. |
| Metal / `CAMetalLayer` | API gráfica de Apple. `UnityPlayer.dylib` oficial renderiza con Metal; `glass.h` intercepta la presentación para renderizar a texturas propias y copiar al drawable de la capa. |
| Shader / pipeline / PSO | `Shader`: programa HLSL/DXBC traducido a MSL/Metal. `Pipeline`/`PSO`: estado compilado de GPU (blend, depth, formatos, shader). Un pipeline no visto antes debe compilarse y puede causar hitch. |
| Caché de shaders | `Contents/Resources/Shaders/libraries.bin` (bibliotecas Metal por hash de fuente) + `pipelines.bin` (MTLBinaryArchive del bundle) + archivos por pipeline en `~/Library/Application Support/QuadrillionCarrots-Mac/Shaders/learnt/` (377 `.bin`, ~32 MB). |
| `glass.h` | Presentación del Mac player: 4 texturas propias (`GLASS_N=4`); `CADisplayLink` pide frames cada refresco; cuando el GPU command buffer termina se copia a un drawable real de la capa y se presenta con `[presentDrawable:atTime:d.target]`. |
| Pacing (`pacing.h`) | Control de cola/cadencia. Bajo `glass` queda en modo solo-medición (`pace_off=glass_on`): no descarta frames terminados; el frame anterior se queda un refresco más si el siguiente llega tarde. |
| Recorder / `box.bin` | `blackbox.h` escribe un archivo mmap por sesión (`sessions/<fecha>/box.bin`) con frames, eventos de input/engine, stalls, stacks, memoria, watts, GPU busy y flicker. `session.py` lo resume. |
| `drive.m` / `gpulab.m` / `probe.m` | Instrumentación de laboratorio inyectada en el Air (`native/air.sh`, `MAC_INSERT`): input guiado, display link offscreen 60 Hz, captura de frames, dump de passes/pipelines/tiempos GPU. No corre en la app del dueño. |
| Pass | Un render pass de Metal (p. ej. sombra, opacos, SSAO, transparentes, UI). `gpulab.m` mide draws, instancias, formatos y ms de vértice/fragmento por pass. |
| GPU busy % | Utilización del GPU leída de `IOAccelerator`/`PerformanceStatistics` cada segundo por `blackbox.h`. `100%` = GPU saturado para el driver en ese segundo. |
| FPS / frame time | fps = frames presentados por segundo; `p50/p95/p99` = percentiles de intervalo entre frames (`box.bin`). Bajo `glass`, un refresco perdido retiene el frame previo. |

---

## 2. Arquitectura completa

### 2.1 Las tres rutas que existen en el repo (no confundirlas)

| Ruta | Dónde vive | Cómo funciona | Estado / evidencia |
|---|---|---|---|
| **Mac player (ACTIVA, la que usa el dueño)** | `native/macplayer/*`, `native/mac.sh`, `native/air.sh`, `native/burst/*`, `native/shaders/macmetal.py` | UnityPlayer oficial macOS ARM64 + IL2CPP Windows levantado por DAISY + `Startup.dylib` + Metal/URP. Sin Steam app: backend Steam local/offline. | App instalada en `~/Library/Application Support/QuadrillionCarrots-Mac/Quadrillion Carrots.app`; 12 sesiones grabadas; `Player.log` y `box.bin` en `sessions/`. |
| **DAISY standalone** | `native/build.sh`, `native/play.sh`, `native/testrun.sh`, `native/relink.py`, `native/patches/daisy-v1.3-carrots.diff` | Runtime Windows+D3D11 propio de DAISY v1.3 ejecutando el juego completo recompilado a ARM64 (`native/build/daisy/Carrots.app`). | README dice 60 fps en menú/granja a 1080p en M4 base; build tarda ~1 h, necesita ~6 GB libres y `build/daisy-src` local (gitignored, no está en este checkout). |
| **Wine + FEX + DXMT** | `armhost/*`, `steam/*`, `packaging/*`, `Quadrillion Carrots.app` | Wine ARM64 + FEX traduce x86-64 en runtime; DXMT lleva D3D11 a Metal; puente Steam real. | README: 4K High/100% ~28 FPS en M4 base; 1080p recomendado; requiere Steam abierto. No es el flujo actual de symptoms. |

### 2.2 Capas del Mac player actual (pies a cabeza)

```
[Click /Applications/Quadrillion Carrots.app (shortcut)]
        | exec /usr/bin/open ~/Library/Application Support/QuadrillionCarrots-Mac/Quadrillion Carrots.app
        v
[Quadrillion Carrots.app/Contents/MacOS/Carrots]  (launcher C, 70,320 B, native/macplayer/launch.c)
  - Fuerza HOME/CFFIXED_USER_HOME/W64_ROOT a carpetas de la app
  - Env: CARROTS_STEAM_OFFLINE=1, CARROTS_STEAM_READONLY=1, UNITY_USE_METAL_DISPLAY_LINK=1
  - Redirige stdout/stderr a un proceso hijo (log_pump) para no bloquear el main thread
  - Limita resolución lógica a 1920x1080
  - DYLD_INSERT_LIBRARIES = Startup.dylib (+ libs de laboratorio si MAC_INSERT)
  - execv UnityPlayer con -force-metal -screen-fullscreen 1 ...
        v
[UnityPlayer.app/Contents/MacOS/UnityPlayer]  (oficial Unity 6000.6.11f1 ARM64)
  - Carga Contents/Frameworks/UnityPlayer.dylib (30,629,872 B): motor, Metal, URP, audio
  - Carga Contents/Frameworks/GameAssembly.dylib (596,745,840 B):
        IL2CPP original Windows (GameAssembly.dll/baselib/steam_api64/exec) levantado a ARM64
        + runtime w64 de DAISY + bridge.c + unwind.cpp
  - Carga Contents/PlugIns/lib_burst_generated.bundle (4,795,376 B): Burst de Windows levantado,
        variante SSE2 (native/burst/burstlib.py)
        v
[Startup.dylib]  (inyectada antes de main; bootstrap.m)
  - Interpone NSApplicationMain y crea NSApplication/delegate de Unity
  - box_install(): recorder en mmap (blackbox.h)
  - input_install(): mouse raw sin aceleración/coalescing (input.h)
  - shaders_install(): caché libraries.bin + pipelines.bin + learnt/ (shadercache.h)
  - metalopt_install(): elimina fragment shader en 3 shaders de sombra auditados (metalopt.h)
  - box_cbtrace(): timeline de command buffers si MAC_CBTRACE=1
  - glass_install(): intercepta CAMetalDisplayLink y presentDrawable (glass.h)
  - pacing_install(): medición de latencia/cola; desactivado si glass está activo (pacing.h)
  - vquery_install(): corrige VirtualQuery de GC sin perder llamadas (vquery.h)
        v
[Carga de datos]  Contents/Resources/Data (clon de Quadrillion_Carrots_Data; 2.6 GB fuente)
  - shaders convertidos a Metal; boot.config con gfx jobs off/threading 2;
    render scale 100 auto; shadow map 2048; recursos oficiales macOS.
        v
[Game loop] UnityPlayer main thread + render thread -> Metal GPU
  - Lógica del juego en GameAssembly.dylib (código Windows levantado)
  - Llamadas nativas Unity -> bridge.c -> il2cpp_* -> m5_mod (GameAssembly levantado)
  - Callbacks del juego -> UnityPlayer ARM64 (signatures.inc; bools limpios)
  - Render: URP High -> passes de sombra/opacos/SSAO/agua/partículas/UI -> target de `glass`
  - Presentación: glass.h copia al drawable real y presenta desde una cola serial
```

#### Secuencia de arranque (FACT, `Player.log` última sesión)

1. Launcher selecciona `Apple M4 (high power)`; `CAMetalDisplayLink created`; `Initialize engine version: 6000.6.11f1 (34837772f4f8)`.
2. Carga módulos Windows levantados: `steam_api64.dll`, `baselib.dll`, `gameassembly.dll`; 18 imports faltantes de GameAssembly son stubs que contestan y el juego sigue (`Player.log` líneas 33-44).
3. `[Subsystems]`, `Forcing GfxDevice: Metal`, `kGfxThreadingModeThreaded`, `surface size 1920x1080`; `Selected preset 3 from GraphicsPresetProvider_High`.
4. Steam local offline: `steam: offline backend (no Steam client)`; `read-only, SetAchievement not sent`.
5. `[GfxState] Warmup started: OSXPlayer/Metal, 714 variants, cache-miss tracing: False` → **`Warmup stalled at 0/714 variants. Continuing startup.`** (FACT).
6. `burst: initialized ... 68 engine functions`; empiezan `macplayer: pipelines learnt N, refused by the archiver 0` (último N=374 en la sesión).
7. Menú (`loaded= 0 1 2`) y a los ~8.8 s `loaded= 0 1 3` = mundo/granja.

#### Bucle de frame y presentación (FACT, fuente)

- `glass_tick()` corre en cada refresco del `CADisplayLink` (60 Hz reales; en laboratorio un timer de 60 Hz si `drive.m` reemplaza el display link). Entrega un `GlassDrawable` falso cuya textura es una de `glass.tex[4]`; llama al delegate de Unity.
- Unity actualiza/encodea el frame y llama `presentDrawable:`; `glass_send()` engancha un `addCompletedHandler` al command buffer: cuando el GPU termina copia `a → z` al drawable real (`nextDrawable` de la capa) con un blit y presenta `[x presentDrawable:r atTime:d.target]`.
- Si el GPU termina tarde, `d.target` puede estar en el pasado; `glass` no descarta frames terminados (`pace_off=glass_on`). `glass.busy[slot]` se libera cuando termina el command buffer de copia. `MAC_GLASS_CAP=n` es solo de laboratorio (apagado por defecto).
- Frame loop de gameplay: no hay `requestAnimationFrame`; el ritmo lo marcan el display link de Unity y el pacer de `glass`/`pacing`. Recorder registra por frame: `start`, `target`, `shown`, `main_ms`, `gpu_ms`, `gpu_end`, `main_cpu`, flags (`blackbox.h`).

#### Datos, shaders y render (FACT)

- **Selección de API/pipeline (`native/macplayer/metal.py`)**: parchea `globalgamemanagers` `m_GraphicsAPIs` de D3D11 (2) a Metal (16); con `--urp` conserva/restaura referencias URP (`m_CustomRenderPipeline`, global settings, calidad); parchea `boot.config`: `gfx-enable-gfx-jobs=1→0`, `gfx-threading-mode=6→2` porque el modo 6 (split graphics jobs) daba bus error en `ConstantBuffersMetal::PrepareConstantBuffer`.
- **Resolución/calidad (`native/macplayer/picture.py`)**: escribe `RenderScale` del preset High y filtro de upscale en `PC_RPAsset`; el `build.py` invoca `picture.py data 100 auto` (100% de escala, filtro auto). `launch.c` limita la ventana lógica a 1920x1080 (`MAX` 1920×1080). En la sesión del dueño el surface es 1920x1080.
- **Sombras (`native/macplayer/shadowmap.py`)**: cambia el shadow map principal de High y del URP asset de **4096 a 2048** (commits `0202c09`/`603c14c`). Mantiene 4 cascadas, distancia y soft shadows. Comentario del script: 4096 costaba 18.99 ms en The Clearing en M5, 2048 = 7.04 ms; la imagen cambia 1.0/255 promedio. `build.py` llama `shadowmap.py data 2048`.
- **Conversión de shaders a Metal (`native/shaders/macmetal.py`)**: el juego Windows trae DXBC/D3D11; este script reescribe cada `Shader` a plataforma Metal 14 usando `pe2mac/dxbc.py` de DAISY, con bindings tomados de los bloques de parámetros serializados de Unity (constantes como arrays `uint4` crudos; texturas `tN`→`texture(N)`; samplers inline a `constexpr sampler`; remapeo de subpass/color; ComputeShader con magic `0xdeadcafe`, versión 2, threadgroup 16-bit). Resumen del reporte: 7,534/7,534 VS, 46,361/46,363 PS, 59/59 CS; fallos `sampleinfo` y `u1 in texture`. Flags de programa: `0x25` (fast-math relajado; `STRICT=0x80` no se usa porque costaba 2.5 ms/frame según comentario). **Convertido ≠ verificado visualmente** (README de shaders).
- **Caché de shaders (`native/macplayer/shadercache.h`)**: sustituye `newLibraryWithSource` por búsqueda SHA-256 en `libraries.bin` (mmap, append), sustituye `newRenderPipelineStateWithDescriptor`/compute por `MTLBinaryArchive` (`pipelines.bin` + `learnt/<uuid>.bin` por pipeline). Si un pipeline falta en el archivo, lo compila en el momento, lo registra si es posible y lo guarda; **cada miss puede bloquear** (log si >20 ms). `MAC_SHADERS_FROZEN=1` desactiva append; `MAC_SHADERS_RECORD=1` graba archivo; `MAC_NOSHADERCACHE=1` lo apaga.
- **Metalopt (`native/macplayer/metalopt.h`)**: solo si un `newLibraryWithSource` coincide con 3 hashes SHA-256 de shaders de sombra auditados, marca el library como “depth safe” y, si el pipeline descriptor no tiene color attachment y sí depth/stencil, crea el PSO **sin fragment function**. Log `macplayer: depth-only pipelines N`.
- **VirtualQuery (`native/macplayer/vquery.h`)**: intercepta `VirtualQuery` del código levantado para el stack walk del GC (`GameAssembly.dll 0x3c1660`): devuelve `AllocationBase` al caller concreto y el tamaño real de rangos `MEM_FREE`; commit `e1931da`: 1,063,051 llamadas al inicio → 245.
- **Burst (`native/burst/burstlib.py`)**: levanta `lib_burst_generated.dll` x86-64 a ARM64 con `native/tools/lift.py` (Capstone→C), puntos de entrada exportados por hash de método, variante SSE2 (`GetCpuLevel` devuelve 2); bundle 4,795,376 B en `Contents/PlugIns`.
- **Puente ABI (`bridge.c`, `signatures.py`, `unwind.cpp`, `abi.py`)**: UnityPlayer llama `il2cpp_*` exportados por `GameAssembly.dylib`; `bridge.c` los enruta a `m5_mod.base+rva` del GameAssembly levantado. `signatures.py` genera wrappers tipados para icalls con floats/doubles/bytes/stack >8 args (los registros ARM64 vs Windows difieren); `bridge.c` limpia bytes altos de bools/bytes (`garbage()` si llegan sucios) y `unwind.cpp` convierte excepciones gestionadas en un `throw Managed` hasta el `guarded_call` del bridge en vez de cruzar frames ARM64 del engine.
- **Steam / audio / input**: Steam local offline (`CARROTS_STEAM_OFFLINE=1`, `CARROTS_STEAM_READONLY=1`); `w64` carga `steam_api64.dll` y el log dice “offline backend”. Audio normal de Unity/AudioUnit; `bootstrap.m` solo silencia/zero buffers cuando `W64_MUTE` (tests). Input (`input.h`) desactiva aceleración/coalescing del mouse y aplica el factor 0.25 de Unity invertido para igualar raw input de Windows; `input_before_frame()` mantiene `mouseCoalescingEnabled=NO`.

### 2.3 Instrumentación y laboratorio existentes

- `native/macplayer/blackbox.h`: recorder mmap de 16 KB cabecera + 262,144 frames × 64 B + 65,536 eventos × 64 B. Eventos: input, foco, llamadas de engine seleccionadas, stall >30 ms con stack ARM64, save, memoria (`phys_footprint`), GPU busy/watts (`IOAccelerator` + `task_power_info_v2` + IOReport Energy Model), `BOX_CB` timeline de command buffers, `BOX_FLICKER`. **MAC_FLICKER no está activado por `launch.c`.**
- `native/macplayer/session.py`: lee `box.bin`, resume fps/percentiles, `gpu_ms`, `main_ms`, `main_cpu`, latencia `start→presented`, `skipped_by_pacing`, `missed_refreshes`, hitches top-15 con `why` y stacks, saves, memoria, watts, flicker, errores de `Player.log`.
- Laboratorio Air: `native/air.sh` rsync a `air:~/RE-CARROTS/build/macplayer`, corre en sesión gráfica de usuario con `job.plist`, inyecta `drive.dylib` (`native/tools/drive.m`) y opcionalmente `gpulab.dylib`/`gpulab2.dylib` (`native/tools/gpulab.m`), `probe.dylib` (`native/tools/probe.m`), `sim.dylib`. Resultados locales en `build/testruns/air/*` y en Air `~/RE-CARROTS/build/macplayer/air/*`.
- `drive.m` reemplaza display link/drawables por un entorno 60 Hz offscreen; `gpulab.m` perfila passes y permite `sweep`, `ablate`, `alt`, `zfar`, `list`, `passes`, `timescale`. `probe.m` instrumenta display link, GPU, texturas/buffers. No están en la app del dueño.

### 2.4 Construcción, instalación y rutas (FACT + caveats)

- `python3 native/macplayer/build.py [--urp]` (`native/macplayer/README.md`): usa `build/unity-mac` (Unity 6000.6.11f1), `build/daisy-src` (DAISY parcheado) y sus objetos prelevantados `build/daisy-src/build/app_Carrots/pre/src_m1456_*.o`; clona `GameAssembly.dll`/`baselib.dll` y `game/Quadrillion_Carrots_Data` a `build/macplayer`; corre `metal.py`, `picture.py data 100 auto`, `shadowmap.py data 2048`; compila `Startup.dylib` y `GameAssembly.dylib` (dos enlaces: primero lee metadatos IL2CPP, segundo incluye firmas); firma ad hoc. Los objetos `build/`, `game/`, app instalada están gitignored/ignored en el repo.
- `native/burst/burstlib.py` reconstruye `build/burst/lib_burst_generated.bundle` (usar tras cambios de lifter/Burst). En la app instalada el bundle está en `Contents/PlugIns/lib_burst_generated.bundle` (4,795,376 B); `build.py` visible no contiene el paso de copia a PlugIns (`UNKNOWN` si se copia manualmente o en otro script).
- `native/mac.sh` actualmente apunta a `native/build/mac`, que **no existe en este checkout del mini**; la app realmente instalada y usada por el dueño está en `~/Library/Application Support/QuadrillionCarrots-Mac/Quadrillion Carrots.app` y el lanzador de `/Applications/Quadrillion Carrots.app` (`native/macplayer/shortcut.c`) ejecuta `open` sobre esa ruta. Conclusión: el script de repo y la app instalada no son la misma ruta; **no reinstalar/sobrescribir sin verificar**. `UNKNOWN` cómo se instaló exactamente esta copia (los binarios `Startup.*.dylib` fechados 18-dic 02:27-02:49 en Application Support indican instalaciones incrementales).
- `native/air.sh` es el arnés de benchmarks en Air; `native/macplayer/run.sh` bloquea pruebas en el mini (`Mac16,10`) salvo `OWNER_ASKED=1`.
- `native/shaders/README.md` contiene una ruta antigua (HLSLcc/probe) con “0 de 30,358 bindings verificados”; la ruta implementada posterior es `native/shaders/macmetal.py` con el reporte de 7,534/46,361/59 citado arriba. No confundir los dos conjuntos de números.

---

## 3. Estado observado y mediciones

### 3.1 La última sesión del dueño (`20261218-152550`, mini M4, 1920x1080)

Fuente: `~/Library/Application Support/QuadrillionCarrots-Mac/sessions/20261218-152550/{box.bin,Player.log}`; resumen generado con `python3 native/macplayer/session.py <sesión> --json` y análisis de frames por minuto (derivado del mismo `box.bin`).

| Métrica | Valor |
|---|---:|
| Duración / frames | 17.37 min / 55,316 frames |
| fps medio | 53.1 |
| Frame time p50 / p99 / max | 16.7 / 33.4 / 1495.9 ms |
| `gpu_ms` p50 / p99 (command buffer GPUStart→GPUEnd) | 30.1 / 59.5 ms |
| `main_ms` p50 / p99 | 10.1 / 26.2 ms |
| `main_cpu` p50 / p99 | 8.0 / 13.0 ms |
| `start_to_glass` p50 | 83.5 ms |
| `skipped_by_pacing` | 0 (glass no descarta frames terminados) |
| `missed_refreshes` | 3,576 |
| GPU busy a 58+ fps | p50 92%, p90 100% (332 s) |
| GPU busy a 50-57 fps | p50 100%, p90 100% (204 s) |
| GPU busy bajo 50 fps | p50 100%, p90 100% (326 s) |
| Memoria `phys_footprint` first / max / last | 8,677 / 8,686 / 7,356 MB |
| Watts del chip (IOReport Energy Model, promedio sesión) | GPU 12.86 W, CPU 7.17 W, DRAM 1.8 W |
| Watts del juego (`task_power_info_v2`) | 2.19 W task / 2.11 W P-cores; CPU 2.19 W |
| Saves detectados | 13 marcas (186.7 … 1046.7 s) |
| Hitches top | 1045.25 s 1496 ms main; 19.2 s 895 ms; 1046.74 s 589 ms; 10.39 s 573 ms; 18.71 s 379 ms; 63.6 s 334 ms |

**Línea temporal por minuto (derivada de `box.bin`, fps/p50/p95):**

| Min | FPS | p50 ms | p95 ms | Nota |
|---:|---:|---:|---:|---|
| 0 | 55.4 | 16.7 | 18.0 | carga/menú, hitch inicial 895 ms |
| 1-3 | 57.5-58.4 | 16.7 | 18.8-20.0 | estable ~58 |
| 4-7 | 59.5-59.9 | 16.7 | 16.8-16.9 | estable 60 |
| 8 | 56.0 | 16.7 | 24.7 | empieza el cambio |
| 9 | 47.8 | 18.8 | 32.4 | GPU 100%, ya sostenido |
| 10-11 | 49.0-50.5 | 18.6-18.8 | 30.7-31.9 | |
| 13-15 | 45.3-47.4 | 19.6-21.1 | 31.0-33.3 | |
| 16 | 45.6 | 20.9 | 32.2 | |
| 17 | 40.2 | 19.5 | 32.7 | termina en menú; hitch 1.5 s |

**GPU busy por minuto (eventos `BOX_GPU`):** 94.5%, 96.0%, 89.4%, 88.7%, 86.7%, 97.6%, **100.0%** (min 9) … **100.0%** (min 16). El cambio de escena `loaded= 0 1 3` ocurrió a los **8.8 s** (`Player.log` frame=402), no en el minuto 8: la caída de ~483 s es **dentro del mismo Mundo**.

**Comparación con la sesión larga anterior (mismo equipo, build previa al commit de glass):** `20261218-002637` (38.59 min, 124,547 frames): 53.8 fps, p50 16.7, p99 33.1 ms, max 1359.3 ms, `skipped_by_pacing` 871, `missed_refreshes` 7397, memoria max 8903 MB, hitches top 1359 ms al inicio; patrón de fps por minuto 43-56 con caídas alternas. `20261217-170237` (44.2 min): 39.0 fps, p50 16.7, p99 49.8, max 97914 ms (varios hitches de 10 s y 97 s, fase pre-glass). No mezclar esas cifras como si fueran la build actual.

### 3.2 Perfilado GPU existente (Air, lab offscreen)

Fuente: `build/testruns/air/{probe1,probe2,sprint,vq-new,vq-old,vqfix,save2-new,save-old,rtpriv}/lab.txt` y `native/tools/scripts/*.txt`. Los números de `gpulab` son **sumas de passes con timestamps de Metal**; en Apple TBDR pueden solaparse y no equivalen a wall time (ya advertido en `gen0_blackboard` de Mafia). Además, los labs corren con `drive.m` y ventana 1280x803; el usuario real usa 1920x1080.

| Evidencia medida | Número / relación |
|---|---|
| `probe2` (zona con follaje, ventana 1280x803) | `sum frag 37.21 ms`; pass 001 sombra 4096x4096 `d:4096x4096` frag **18.76 ms**, 837 draws / 11,554 inst; pass 003 opacos (`c0:1280x803`, 124 draws / 5,887 inst) frag 2.37 ms; pass 005 0.84 ms; pass 029 128x1 frag 11.03 ms; lista de sweeps identifica `Hidden/Universal Render Pipeline/ScreenSpaceAmbientOcclusion` (pass 008), `M_Water_Lake_Amp` (pass 010), `Particles/Unlit/Lit` (passes 000/010), `UI/Default`, `TextMeshPro/Distance Field`. |
| `vq-new` ablación (The Clearing) | `#32 Polyart/Dreamscape/Foliage/Leaves` frag **16.53 ms**, `all 35.79`; `#182 Shader Graphs/Carrot` 1.07 ms; `#31 Terrain/Lit` -0.49 ms (ruido); resto 0-0.5 ms. |
| `sprint` con `alt leaves-nodiscard` | Reemplazar solo el shader de hojas sin `discard` bajó el pass 001 de **frag 18.92 → 2.39 ms** (sum 29.77 → 12.93 ms); el pass 003/opacos casi igual (2.48 → 2.57). Confirma que el costo enorme está en el **alpha-test/discard en el pass de sombra** (hojas). |
| `save-old` (4096) vs `save2-new`/`save3-new` (2048) | Pass de sombra 4096 frag 18.95 ms → 2048 frag **6.93 / 6.32 ms** (con clear 0.64/0.17); `shadowmap.py` documenta 18.99 → 7.04 ms en M5. |
| `rtpriv` | 8 passes en escena pequeña; `per frame: blits 0.0 KB; render targets made private 24; shadow draws by cascade 0 0 0 0`; sum frag 1.49 ms. Prueba de que el número de passes/escena cambia mucho. |
| `probe1` (menú/UI) | 10 passes, sum frag 2.35 ms; sweeps UI/Default, TextMeshPro/Distance Field, UI/Input Prompt. |
| Ratio de píxeles usuario vs lab | 1920x1080 = 2,073,600 px; 1280x803 = 1,027,840 px; **2.02x** (derivado de las cifras de resolución). Los passes que escalan con pantalla (opacos, SSAO, transparentes, agua, partículas, UI) cuestan proporcionalmente más en la sesión real; sombras no escalan con resolución de pantalla. |

Otros datos existentes de evolución del port (mensajes de commit / README, no re-medidos aquí):

- `adb4d6a`: “frames drawn into own textures, layer's drawable taken when GPU is done (40 → 60 fps moving)”.
- `0202c09`/`603c14c`: shadow map 2048 (antes 4096), aprobado por el dueño.
- `a775c32`: warm-up de shaders en Metal, fast math y programas chunked (GPU 17.0 → 14.5 ms, -1.5 GB).
- `e1931da`: VirtualQuery 1,063,051 llamadas al inicio → 245.
- `e82e564`: “no finished frame thrown away under glass (871 in a 38-min M4 session)”; el commit de `glass` nuevo.
- `a10d0d6`: 231 pipelines learnt en el primer launch en Air, 1 en el siguiente (con archivos por pipeline).
- `8b2601c`: en Air con pantalla virtual despierta (`caffeinate -du`), 3.2 min, 11,382 frames, 59.0 fps, p99 18.5 ms, 0 errores de validación Metal; el stall de frame 3 era la pantalla virtual dormida (`displaysleep 10`).
- `91736a9`/`75277ec` (FCE, no Carrots) aparecen en historiales vecinos: no usar como evidencia de este port.

### 3.3 Shaders, pipelines y hitches

- En `Player.log` de la última sesión: **10** líneas `Desired shader compiler platform 14 is not available in shader blob` al inicio; `[GfxState] Warmup started ... 714 variants` y `Warmup stalled at 0/714 variants. Continuing startup.`; `pipelines learnt` llega a **374**, todos `refused by the archiver 0`.
- 10 compilaciones >20 ms registradas (`shaders_slow` en `shadercache.h`): a **63.65 s** (`Quadrillion Carrots/Carrot Vision` 91 ms + 2 bibliotecas 124/70 ms, hitch de 334 ms a 63.6 s) y a **1045.90-1046.67 s** (`shader library` 250/45/45/196 ms, `NewWaterfall` 103 ms, `Universal Render Pipeline/Lit` 58 ms, `Shader Graphs/GlassShader` 66 ms), coincidiendo con la vuelta al menú (`loaded=0 1 2`) y los hitches de 1496/589 ms. El inicio también tiene hitches de 10-23 s (573/379/313/197/195/191/150/118 ms) durante carga/compilación.
- Almacén en disco de la app: `Contents/Resources/Shaders/libraries.bin` = 11,124,008 B (mtime 15:43 de la sesión); `pipelines.bin` = 840,080 B; `home/Library/Application Support/QuadrillionCarrots-Mac/Shaders/learnt/` = 377 archivos `.bin`, ~32 MB (`du -sh`), escritos 15:26-15:43. En la primera sesión de esta build se aprendieron 374; el diseño de `a10d0d6` espera ~1 en la siguiente, pero **no hay una segunda sesión en esta build** para verificarlo (UNKNOWN).
- El warmup de Unity no funciona (0/714) pese a `warmup()` de `macmetal.py` que retargetea `GraphicsStateCollection` Windows→OSX/Metal; esto deja el aprendizaje de pipelines en tiempo de juego (FACT del log; causa exacta por confirmar).

### 3.4 Memoria y energía de la sesión

- `phys_footprint`: 8,677 MB al inicio medido, máximo 8,686 MB, 7,356 MB al final; sin crecimiento sostenido (FACT). Es un footprint alto (8.7 GB) para un juego de este tipo, pero la caída de FPS no correlaciona con un leak en los 17 min.
- Chip (IOReport Energy Model, promedio de la sesión, incluye otros procesos del sistema): GPU 12.86 W, CPU 7.17 W, DRAM 1.8 W; `task_power_info_v2` del juego: task 2.19 W, P-cores 2.11 W, CPU 2.19 W. `gpu_ms_per_s` del evento reportó 0.0 (campo no fiable en este build; usar `GPU busy %` de IOAccelerator). El chip está caliente/activo pero **no hay sensor de temperatura/frecuencia en el recorder**: throttling térmico `UNKNOWN`.
- `saves`: 13 eventos, 186.7 … 1046.7 s; el guardado de salida coincide con el hitch final (no con la caída sostenida de fps).

---

## 4. Diagnóstico de los síntomas

### 4.1 “Bajas de FPS mid gameplay”

**Veredicto:** la caída sostenida de ~60 a ~45-51 fps es **GPU-bound**, no un leak de memoria ni una caída de CPU pura. Es un cambio de carga de render dentro del mismo Mundo (no un cambio de escena) que satura el GPU al 100% durante el resto de la sesión.

**Evidencia a favor (FACT):**

1. GPU busy pasa a **99-100%** justo cuando fps cae (min 8→9, ~483 s), y se queda ahí todos los minutos siguientes; en los 58+ fps también estaba ya alto (p50 92%, p90 100%), o sea el juego ya vive cerca del techo del GPU.
2. `gpu_ms` p50 sube de ~14-17 ms (min 4-7) a ~38-50 ms (min 13-16) en el mismo archivo, con `main_cpu` p50 8 ms (el main thread no está saturado; su `main_ms` sube a 18-21 ms esperando GPU/render).
3. Memoria plana (8.68 GB max, 7.36 GB final) y sin errores en `Player.log` (`log_errors: []`), sin excepciones repetidas.
4. En laboratorio, las escenas con follaje tienen un pase de sombra y un shader de hojas carísimos: `probe2` frag 37.21 ms, `Polyart/Dreamscape/Foliage/Leaves` 16.53 ms, `leaves-nodiscard` reduce solo el pass de sombra 18.92→2.39 ms. Con shadow map 2048 el pass de sombra sigue en ~6.3-6.9 ms; en 1920x1080 los passes de pantalla completa cuestan ~2x lo medido a 1280x803.
5. Los picos de 573-1496 ms al inicio y al final son **hitches de compilación/transición**, no la caída sostenida: los compilados >20 ms se registran a 63.65 s (Carrot Vision) y 1045.9-1046.7 s (vuelta al menú: NewWaterfall/Lit/GlassShader); el tramo de 45-51 fps no tiene esas líneas de compilación (solo `pipelines learnt` de pipelines nuevos). Aun así, durante gameplay se aprenden 374 pipelines en total; cada miss puntual puede causar una pausa corta.

**Qué queda descartado o no demostrado:**

- **No es el viejo problema de “se pierden frames terminados”**: `skipped_by_pacing: 0` y `missed_refreshes` cuenta frames que llegan tarde al refresco, no descartes de `pacing.h`. El commit `e82e564` cambió el régimen a glass sin descartes.
- **No es fuga de memoria** en esta sesión.
- **No sabemos qué objeto/zona exacta dispara el salto de 483 s**: no hay cambio de `loaded=` ni captura de frames de ese momento; la carga GPU sube de ~85-87% a ~99-100% (probable entrada de follaje/agua/partículas/overdraw o cambio de vista, INFERENCIA; el laboratorio prueba que hojas/sombra/SSAO son los mayores costos pero no prueba cuál se activó a los 483 s).
- **Throttling térmico**: UNKNOWN; el chip promedia 12.86 W GPU y la sesión es en M4 mini, pero no hay temperatura/frecuencia. La carga subió en un escalón, no gradualmente, lo que es más compatible con contenido que con throttling, pero no está medido.

### 4.2 “Ciertas texturas fijas como que se medio parpadean”

**Estado de evidencia:** **no hay una medición que capture este síntoma**. El detector de flicker existe en `blackbox.h` (4 frames seguidos por segundo, rejilla 64×36, busca patrón A B A B; evento `BOX_FLICKER`), pero `box_look()` solo se activa si `getenv("MAC_FLICKER") != NULL` y `launch.c` no define `MAC_FLICKER`. Por eso las 12 sesiones dan `flicker_seconds: 0`: **no significa que no haya flicker**, significa que el detector no corrió. No hay captura/grabación de video del síntoma en los artefactos auditados.

**Candidatos, por evidencia y riesgo (todos requieren confirmación):**

| Candidato | Mecanismo posible | Evidencia existente | Confianza |
|---|---|---|---|
| A. Inestabilidad temporal de URP/High (sombras suaves 4 cascadas + SSAO + alpha-test de hojas) | Sombras suaves/SSAO con ruido por frame, o `shadowmap.py` 4096→2048 aumentando aliasing/acné y shimmer en superficies fijas; cascadas y hojas `discard` son el pass más caro medido | `shadowmap.py` dice que 2048 cambia la imagen 1.0/255 promedio y mantiene 4 cascadas/soft shadows; `probe2`/`vq` miden hojas 16.53 ms y SSAO pass presente; `shadowmap.py` 2048 medido 7.04 ms | **Media** (mecanismo plausible, no observado directamente) |
| B. Traducción D3D11→Metal / variantes faltantes / precisión | `macmetal.py` convierte offline shaders del juego (7,534 VS, 46,361 PS, 59 CS, 2 fallos; `fast-math` activo `FLAGS=0x25`, `STRICT` desactivado por costo 2.5 ms/frame); `Player.log` muestra **10 avisos** `Desired shader compiler platform 14 is not available in shader blob` y warmup **0/714**; shaders convertidos no están verificados visualmente | `native/shaders/macmetal.py`, `README.md` (“convertido no quiere decir verificado”), `Player.log` última sesión | **Media-baja** para flicker localizado en materiales concretos; no identificado cuál |
| C. Presentación `glass` bajo saturación GPU | GPU 100%, 3576 `missed_refreshes`; `glass_tick` pide frame cada refresco; si GPU tarda 30-50 ms, se retiene el frame anterior y el siguiente se presenta con `atTime:d.target` posiblemente vencido; frames repetidos/cadencia irregular | `glass.h:61-108`, `session.py` (`skipped_by_pacing:0`, `missed_refreshes:3576`, GPU busy 100%); commit `8b2601c` 59 fps p99 18.5 ms en Air con 0 errores cuando no está saturado | **Baja para cambiar píxeles**, alta para judder/percepción de pulso en detalles estáticos |
| D. `metalopt.h` elimina fragment shader de 3 pipelines de sombra | Solo afecta depth-only sombras; si el hash auditado no cubriera un efecto lateral, la sombra cambiaría; el código dice “constant zero without discard/depth/coverage/storage effects” | `native/macplayer/metalopt.h:1-14,58-103` | **Baja** (3 hashes auditados; sin comparación visual actual) |
| E. Compilación de shaders/pipelines al vuelo | Un pipeline nuevo o warmup fallido puede mostrar el objeto sin ese material o con variante temporal mientras compila (`Warmup stalled 0/714`, 374 learnt, hitches en 63.6 s y 1045-1047 s) | `Player.log` (10 líneas >20 ms, 374 learnt), `shadercache.h` | **Baja para parpadeo persistente**; explicaría cambios breves al cargar/entrar a zonas |
| F. Z-fighting/geometría coplanar original o precisión de profundidad | Superficies coplanares fijas pueden alternar con la profundidad/cámara; no hay evidencia de que el port haya cambiado formato de depth | no hay medición ni comparación con Windows | **UNKNOWN** |

**Cómo se confirmaría (no ejecutado; solo lectura/documentación de la vía):**

1. Habilitar el detector existente: lanzar la app con `MAC_FLICKER=1` en el entorno (la app instalada no lo define; `open --env` o ejecutar el binario con env, conservando `DYLD_INSERT_LIBRARIES` de `launch.c`). `session.py` mostraría eventos `flicker: N of 2304 spots ... at x,y` con tiempos y spots exactos. No se requiere cambiar código; es el sensor ya escrito en `blackbox.h:102-132`.
2. En la misma sesión agregar `MAC_CBTRACE=1` (timeline de command buffers) y `GPULAB` en laboratorio (`native/air.sh` con un script que apunte a la zona afectada) para identificar el pass/pipeline del objeto que parpadea (`gpulab` `passes`/`sweep`/`list`; `native/tools/scripts/probe.txt` es el ejemplo).
3. Hacer un A/B de diagnóstico con `shadowmap.py` 2048 vs 4096 (solo en el clon de datos de laboratorio, no en la app del dueño) y/o desactivar temporalmente el pass de SSAO en lab; comparar flip temporal en la misma textura fija con captura de frames (no hay A/B de parpadeo en el repo todavía).
4. Comparar con la versión Windows/Wine del mismo objeto si se quiere separar artefacto original de artefacto del port.

---

## 5. Invariantes y trampas para el consultor

- **No confiar en `flicker_seconds: 0`**: el detector está apagado por defecto (`MAC_FLICKER` no está en `launch.c`). Tampoco confiar en `power_W...gpu_ms_per_s=0.0` (campo reportado 0.0 en la última sesión; usar `GPU busy %` de `IOAccelerator`).
- **`session.py` “ENDED ABRUPTLY”**: aparece cuando el flag `clean` de `box.h` no se puso, aunque `Player.log` muestre “Cleanup completed” y el juego haya salido normal; no asumir crash sin mirar `Player.log`/stacks. (Observado en la última sesión: `session.py` dice ENDED ABRUPTLY, `Player.log` termina con Cleanup completed.)
- **Diferencia de resolución lab vs usuario**: los labs usan ventana 1280x803 con `drive.m` offscreen; el dueño juega 1920x1080 fullscreen. No comparar ms de passes sin escalar píxeles; los timestamps TBDR pueden solaparse.
- **No sumar `gpu_ms` como tiempo real de frame**: en `box.bin`, `gpu_ms` es `GPUStart..GPUEnd` del command buffer (incluye esperas/solapamientos); `GPU busy %` de IOAccelerator y frame intervals son las métricas de saturación.
- **La app instalada no está en la ruta que dice `native/mac.sh`**: el script actual usa `native/build/mac`; la copia real del dueño está en `~/Library/Application Support/QuadrillionCarrots-Mac/Quadrillion Carrots.app`; `/Applications/Quadrillion Carrots.app` es solo el lanzador `shortcut.c`. No reinstalar ni sobrescribir sin confirmar con el dueño.
- **`native/macplayer/README.md` está desactualizado** en la parte de “ruta integrada / capturas magenta” frente a la app instalada, que corre URP y logs de `Universal Render Pipeline/*`; `native/shaders/README.md` mezcla la ruta HLSLcc vieja (0/30,358 bindings) con la conversión actual `macmetal.py` (7,534 VS / 46,361 PS / 59 CS). Usar los scripts y logs actuales.
- **`game/`, `build/`, la app instalada y los `sessions/` son artefactos locales/gitignored**; el repo git solo tiene fuente y scripts. Los logs de Air `~/RE-CARROTS/build/macplayer/air/*` no están sincronizados de vuelta al mini (los locales `build/testruns/air/*` son de hasta 17-dic 21:31).
- **No se ha hecho REA de binarios**: el port se auditó por fuente/logs/recorder/benchmarks; si el consultor necesita desensamblar `GameAssembly.dylib`/`UnityPlayer.dylib`/shaders, debe usar REA según la regla vigente.

---

## 6. Mapa de archivos (cheat sheet)

| Ruta | Para qué sirve |
|---|---|
| `README.md` | Explica las tres rutas (Mac player, Wine, DAISY standalone) y comandos principales. |
| `native/macplayer/launch.c` | Launcher real de la app: env, HOME, log pipe, 1080p cap, `DYLD_INSERT_LIBRARIES`, `execv` UnityPlayer. |
| `native/macplayer/bootstrap.m` | Constructor de `Startup.dylib`: instala todos los hooks (recorder, input, shadercache, metalopt, glass, pacing, vquery). |
| `native/macplayer/glass.h` | Presentación: 4 texturas propias, display link, copia al drawable, present; log `glass frames ...`. |
| `native/macplayer/pacing.h` | Cola/cadencia y métricas de latencia; se desactiva bajo glass. |
| `native/macplayer/blackbox.h` | Recorder de sesión (frames, stalls, stacks, GPU busy, watts, saves, memoria, flicker opcional). |
| `native/macplayer/session.py` | Lector/resumen de `box.bin` (`--json`, `--events`). |
| `native/macplayer/shadercache.h` | Caché de bibliotecas/pipelines Metal y log de compilaciones >20 ms. |
| `native/macplayer/metalopt.h` | Especialización depth-only de 3 shaders de sombra auditados. |
| `native/macplayer/vquery.h` | Fix de `VirtualQuery` para el GC IL2CPP. |
| `native/macplayer/input.h` | Mouse raw/scroll sin aceleración ni coalescing. |
| `native/macplayer/bridge.c` + `signatures.py`/`signatures.inc`/`abi.py` + `unwind.cpp` | Puente ABI entre UnityPlayer ARM64 y GameAssembly levantado; limpieza de bools; excepciones. |
| `native/macplayer/scenes.h` | Log de escenas cargadas/fps/CPU por segundo (`macplayer: frame=...`). |
| `native/macplayer/build.py` | Build/link de `GameAssembly.dylib`, `Startup.dylib`, launcher, app. |
| `native/macplayer/metal.py` | Parchea `globalgamemanagers`/`boot.config`: Metal API, URP/built-in, gfx jobs off, threading 2. |
| `native/macplayer/picture.py` | Render Scale/filtro URP (100% auto en `build.py`). |
| `native/macplayer/shadowmap.py` | Shadow map 2048 (desde 4096). |
| `native/shaders/macmetal.py` | Conversor D3D11 DXBC → Metal MSL + binding params para Unity; `blob.py`, `census.py`, `extract.py`, `probe.py`, `stage-data.py`. |
| `native/burst/burstlib.py` + `native/burst/rt.c` | Levanta `lib_burst_generated.dll` a bundle ARM64 (Burst). |
| `native/tools/lift.py` | Lifter x86-64→C usado por Burst (Capstone, `Image`, `Fn`, `Unwrapping`). |
| `native/tools/drive.m`, `gpulab.m`, `probe.m`, `sim.m`, `socpower.c` | Instrumentación de laboratorio (scripts interactivos, perfil de passes, texturas, simulación, watts). |
| `native/tools/scripts/*.txt` | Guiones de prueba: `farm`, `probe`, `save`, `sprint`, `vq`, `zfar`, `rtpriv`, etc. |
| `native/air.sh` | Corre pruebas en Air (copia build+web, `job.plist`, `drive.dylib`, collects output). |
| `native/mac.sh` | Instalación/arranque de app en `native/build/mac` (ruta distinta de la app instalada actual; ver §2.4). |
| `native/macplayer/run.sh`, `native/testrun.sh`, `native/play.sh`, `native/build.sh` | Pruebas locales (mini bloqueado), `testrun` DAISY, launcher DAISY standalone, build DAISY. |
| `armhost/*`, `steam/*`, `packaging/*` | Ruta Wine/FEX/DXMT y app shortcut/legacy; no es el flujo Mac player. |
| `~/Library/Application Support/QuadrillionCarrots-Mac/` | App instalada, `home/` (save/preferences), `Shaders/learnt/`, `sessions/<fecha>/{box.bin,Player.log}`. |
| `/Applications/Quadrillion Carrots.app` | Shortcut (`native/macplayer/shortcut.c`) que abre la app de Application Support. |

### Comandos read-only usados / reproducibles

```sh
# Resumen de la última sesión (o de una carpeta concreta)
cd ~/RE-CARROTS
python3 native/macplayer/session.py "~/Library/Application Support/QuadrillionCarrots-Mac/sessions/20261218-152550"
python3 native/macplayer/session.py "<sesión>" --json
python3 native/macplayer/session.py "<sesión>" --events

# Log crudo de la sesión
tail -100 "~/Library/Application Support/QuadrillionCarrots-Mac/sessions/20261218-152550/Player.log"
grep -E "Warmup|pipelines learnt|shader library took|render pipeline took|Desired shader|glass frames" "<Player.log>"

# Laboratorio ya medido (sin ejecutar nada)
cat build/testruns/air/probe2/lab.txt
cat build/testruns/air/vq-new/lab.txt
cat build/testruns/air/sprint/lab.txt
cat build/testruns/air/save-old/lab.txt build/testruns/air/save2-new/lab.txt

# Estado del repo
git log --oneline -20
git status --short
```

**Falta por medir para cerrar el diagnóstico:** (1) sesión corta con `MAC_FLICKER=1` y captura de video/diff de la textura afectada; (2) perfil de passes `gpulab` a 1920x1080 en el punto exacto donde cae el fps (~min 8-9 de gameplay) y con la cámara mirando el objeto que parpadea; (3) lectura de temperatura/frecuencia del GPU/CPU durante la sesión; (4) A/B de shadow 2048 vs 4096 y de shader de hojas/SSAO en laboratorio para separar causa de parpadeo. Hasta entonces, la bajada de fps está **medida y localizada en GPU**; el parpadeo está **reportado por el dueño pero no instrumentado**.
