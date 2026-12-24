# DOSSIER REAL DE ESTADO ACTUAL — Quadrillion Carrots ARM64 (Mac player)

> **Nota histórica (documento de trabajo, en español):** instantánea del 2026-12-19. Algunas cifras, rutas y estados descritos ya cambiaron (por ejemplo, el shadow map quedó en 1024 y el instalador es `native/macplayer/install.sh`). La referencia actual es el [README](../README.md).

**Fecha de corte:** 2026-12-19 23:30 CST  
**Repo auditado:** `~/RE-CARROTS` (`-> /Volumes/re-carrots/RE-CARROTS`), rama `main`, HEAD `8b2601c` + cambio sin commitear en `native/shaders/macmetal.py` (`[[position, invariant]]` en vertex shaders).  
**App instalada real:** `~/Library/Application Support/QuadrillionCarrots-Mac/Quadrillion Carrots.app`  
**Equipo de medición:** Mac mini **Apple M4**, 10-core GPU, 16 GB RAM unificada, pantalla 4K (app limitada a `1920x1080` por `launch.c`).  
**Regla de evidencia:** `FACT` = leído directamente de archivos, `box.bin`, `Player.log`, binarios propios, salidas del lab Air o microbenchmark read-only de esta auditoría; `INFERENCIA/PROYECCIÓN` = deducción explícita a partir de esos datos; `UNMEASURED/UNKNOWN` = no existe medición todavía. **No se modificó código ni la app instalada ni se lanzó el juego.**  
**REA: N/A** (auditoría de código fuente del port, logs, `box.bin`, artefactos propios de compilación y microbenchmark read-only de archivos `.bin` Metal; sin desensamblado ni inspección de binarios terceros).

---

## 0. Resumen ejecutivo (la foto real hoy)

1. **Divergencia crítica contra el repo y contra `DOSSIER_CARROTS_ARM.md` (18-dic 20:15):** la app instalada hoy **ya no es la misma** del dossier de ayer:
   - El **18-dic 22:34** se reconstruyeron los shaders en `Data/` con `[[position, invariant]]` (cambio dirty en `native/shaders/macmetal.py`; `resources.assets` pasó de `0` a `33` ocurrencias; respaldo en `aside/pre-stable-20261218/`).
   - El **19-dic 01:14** se bajó el shadow map principal de **2048 → 1024** (`High Shadow` y `PC_RPAsset` = `1024`), aunque `native/macplayer/build.py` en git sigue marcando `2048`.
   - Hay **3 sesiones nuevas** del 19-dic (`20261219-010803`, `20261219-011554`, `20261219-232519`) y **20 corridas `phase2-*`** en el laboratorio Air.
2. **Los tirones al iniciar en M4 son 100% reales, severos y reproducibles en los mismos frames exactos cada arranque (`FACT`):**
   - **5.13 – 6.77 segundos** de arranque frío antes del Frame 1 (`t=0 → f=1`), de los cuales **684.8 ms medidos** se van solo en cargar **378 archivos `MTLBinaryArchive` individuales** (`Shaders/learnt/*.bin`) uno por uno de forma síncrona.
   - Entre `f=1` y `t=22 s`, el juego acumula **2,952 – 4,111 ms de congelamiento en main thread** repartidos en **19–23 frames >30 ms**:
     - `f=1`: **377–561 ms** (`312–342 ms` CPU puro en `GameAssembly.dylib` levantado por DAISY).
     - `f=7`: **284–312 ms** (`194–211 ms` CPU; decodificación Ogg Vorbis `fmod_tremor_mdct_backward` en main thread + GameAssembly).
     - `f=8`: **101–174 ms** (`dyld4::APIs::dlsym` → `MachOFile::trieWalk`, resolviendo los **2,755 símbolos exportados** de `lib_burst_generated.bundle`).
     - `f=9`: **116–197 ms** (`98–177 ms` de main thread bloqueado en `semaphore_wait_trap` esperando al Render Thread).
     - `f=28`: **184–200 ms** (GameAssembly/DAISY).
     - `f=84–89`: **118–188 ms** + **59–94 ms** (aparición del menú, espera al Render Thread + pico GPU de `71–123 ms`).
     - `f=316/335`: **292–346 ms** (carga/activación de escena World).
     - `f=317/336`: **143–322 ms** (`49–263 ms` esperando al Render Thread + GPU `69–86 ms`).
     - `f=318/337`: **825–905 ms** (**750–789 ms de CPU puro** en `GameAssembly.dylib` / dispatcher DAISY, coincidiendo con el spawn del mundo y 119 errores de NavMesh).
     - **Compilaciones tardías en vivo:** `Warmup` de Unity se traba en **`0/714 variants`**; cualquier PSO no visto (`Polyart/Dreamscape CliffAuto` **222 ms** en `f=595` de `232519`; `Terrain/Lit (Base Pass)` **183 ms** en `f=404` de `010803`; `shader library` **117 ms** en `011554`) congela el main thread esperando al Render Thread.
3. **El gameplay sostenido en M4 hoy alcanza 59.7 fps, pero sin margen para un M1 (`FACT` + `PROYECCIÓN`):**
   - En `20261219-011554` (20.43 min, 73,100 frames, sombras 1024, 1080p): **59.7 fps**, `p50 16.7 ms`, `p99 17.1 ms`, GPU **7.8 W**, pero **GPU busy ya está en 85% p50 / 95% p90** en un M4 de 10 núcleos GPU, y **main thread CPU ya gasta 6.5 ms p50 / 8.4 ms p99** (picos de 11.5–17.6 ms al entrar al mundo).
   - **Huella de RAM (`phys_footprint`):** **4.89–5.02 GB ya en Frame 1** y **8.51–8.64 GB en World** (incluso con `Data/` pesando 2.93 GB totales en disco).
   - **Diagnóstico para Apple M1:** en un M1 base (8 GB RAM, 7–8 core GPU, 68 GB/s, CPU ~1.6× más lento) el port actual **se desplomará por los 4 frentes simultáneos**: swap severo por 8.5 GB de RAM, GPU saturada (~25–35 fps a 1080p), CPU al límite (10–14 ms/frame base + tirones de inicio de **1.4–1.6 s**), y arranque frío >10–15 s + recompilación en vivo de cientos de PSOs para Apple GPU Family 7.

---

## 1. Arquitectura actual y divergencias en disco (`FACT`)

### 1.1 Qué corre realmente el dueño

```
/Applications/Quadrillion Carrots.app (shortcut.c)
  └─ open ~/Library/Application Support/QuadrillionCarrots-Mac/Quadrillion Carrots.app
       ├─ Contents/MacOS/Carrots (launch.c, 70 KB)
       │    - HOME/CFFIXED_USER_HOME → .../home, W64_ROOT → .../data
       │    - W64_EAGER=1, CARROTS_STEAM_OFFLINE=1, CARROTS_STEAM_READONLY=1
       │    - UNITY_USE_METAL_DISPLAY_LINK=1, log vía pipe a proceso hijo (log_pump)
       │    - Cap lógico a 1920x1080 (-screen-fullscreen 1 -screen-width 1920 -screen-height 1080)
       │    - DYLD_INSERT_LIBRARIES = Startup.dylib → execv UnityPlayer
       ├─ Contents/MacOS/UnityPlayer (Unity 6000.6.11f1 ARM64 oficial, 51 KB)
       ├─ Contents/Frameworks/UnityPlayer.dylib (30.6 MB): motor, Metal, URP, PhysX, FMOD
       ├─ Contents/Frameworks/GameAssembly.dylib (596.7 MB):
       │    - IL2CPP Windows (GameAssembly.dll 61 MB + baselib + steam + exe) levantado por DAISY
       │    - __TEXT = 466.1 MB (__text = 462.95 MB, 7.2× el DLL x86-64)
       │    - __DATA_CONST = 52.2 MB (~3.26M entradas {orig, fn} con fixups dyld)
       │    - __DATA = 80.1 MB (__a64img = 68.58 MB imágenes PE + 10.8 MB bss)
       │    - bridge.c + signatures.inc + unwind.cpp + runtime w64
       ├─ Contents/Frameworks/Startup.dylib (131 KB, bootstrap.m):
       │    - blackbox.h (recorder mmap box.bin), input.h, shadercache.h,
       │      metalopt.h (3 sombras opacas), glass.h (4 texturas propias + blit),
       │      pacing.h (solo medición bajo glass), vquery.h (fix GC VirtualQuery)
       ├─ Contents/PlugIns/lib_burst_generated.bundle (4.8 MB):
       │    - Burst Windows levantado función completa (SSE2, 2,755 símbolos exportados)
       │    - Jobs nativos; direct calls desde C# desactivados (direct calls managed)
       └─ Contents/Resources/
            ├─ Data/ (2,929.9 MB en disco): assets URP convertidos a Metal (platform 14)
            │    - boot.config: gfx-enable-gfx-jobs=0, gfx-threading-mode=2, gc-max-time-slice=3
            │    - High RenderScale=100% (auto), High Shadow=1024 (4 cascadas, soft shadows)
            └─ Shaders/
                 ├─ libraries.bin (12.54 MB: 685 bibliotecas Metal únicas, 0 duplicados)
                 └─ pipelines.bin (0.84 MB: MTLBinaryArchive base)
            + ~/Library/Application Support/QuadrillionCarrots-Mac/home/.../Shaders/learnt/
                 └─ 378 archivos .bin individuales (32.08 MB total; mediana 103.6 KB)
```

### 1.2 Desalineaciones entre el repo git y la app instalada

| Componente | En el repo (`HEAD 8b2601c`) | En la app instalada real | Impacto |
|---|---|---|---|
| `native/shaders/macmetal.py` | Sin `invariant` en commit | **Dirty en working tree** (`[[position, invariant]]` en VS); aplicado a la app el 18-dic 22:34 | Reconstruir desde git limpio revertiría el parche |
| Shadow map (`resources.assets` + `globalgamemanagers.assets`) | `build.py` aplica `shadowmap.py data 2048` | **Parcheado a `1024`** el 19-dic 01:14 (`50.0m, 4 cascadas, soft=1, sq=3, res=1024`) | Explicó la baja de 12.86 W → 7.8 W GPU y el salto de 53.1 → 59.7 fps |
| Ruta de instalación (`native/mac.sh`) | Apunta a `native/build/mac/` (no existe) | Instalada en `~/Library/Application Support/QuadrillionCarrots-Mac/` | Riesgo de sobrescribir/probar la copia equivocada |
| Simbolización en `native/macplayer/session.py:27` | Solo busca `UnityPlayer.dylib` en `native/build/mac` o `build/macplayer` | No existen → **todos los stacks se imprimían como `'game code'`** | Ocultaba los stacks reales de `UnityPlayer`, `dyld` y `semaphore_wait` |
| Resúmenes `atexit_b` (`shadercache.h`, `glass.h`, `pacing.h`, `metalopt.h`) | Registrados con `atexit_b` | Unity sale por `_exit()`, saltando `atexit_b` | Nunca se imprimen los contadores finales de cache hits/misses, `depth-only pipelines`, ni `glass frames` |

---

## 2. Evolución longitudinal de las 12 sesiones reales en el mini M4 (`FACT`)

Fuente: `python3 native/macplayer/session.py <sesión>/box.bin --json` + `Player.log` en `~/Library/Application Support/QuadrillionCarrots-Mac/sessions/`.

| Sesión | Min | Frames | FPS | p50 ms | p99 ms | max ms | gpu50 | main50 | cpu50 | Missed | Skip | GPU% (58+) | GPU W | CPU W | RAM max (MB) | Learnt | Notas clave |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `20261217-093106` | 47.56 | 84,848 | 33.9 | 21.5 | 50.0 | 334,914 | 45.9 | 12.1 | — | 192 | 224 | — | — | — | 8,951 | — | Pre-glass, pre-vquery/log_pump |
| `20261217-170237` | 44.20 | 73,771 | 39.0 | 16.7 | 49.8 | 97,915 | 43.5 | 10.9 | — | 57 | 296 | — | — | — | 8,832 | — | Pre-glass |
| `20261217-190858` | 51.61 | 23,643 | 17.8 | 33.3 | 66.5 | 654,416 | 48.9 | 10.2 | — | 252 | 43 | — | — | — | 8,889 | — | Stalls de `write()` en log |
| `20261217-200217` | 0.57 | 1,965 | 57.5 | 16.7 | 16.8 | 399.6 | 11.8 | 3.5 | — | 10 | 6 | — | — | — | 6,755 | — | Prueba corta |
| `20261217-200704` | 0.38 | 1,267 | 55.4 | 16.7 | 17.4 | 804.9 | 13.1 | 4.4 | — | 9 | 1 | — | — | — | 6,784 | — | Prueba corta |
| `20261217-233832` | 0.02 | 2 | 0.7 | 1464.9 | 1464.9 | 1,464.9 | 9.7 | 1458.6 | — | 1 | 0 | — | — | — | 5,264 | — | Crash/cierre arranque glass2 |
| `20261217-233909` | 0.05 | 2 | 0.4 | 2806.4 | 2806.4 | 2,806.4 | 13.2 | 2789.6 | — | 1 | 0 | — | — | — | 5,365 | — | Crash/cierre arranque glass2 |
| `20261218-002637` | 38.59 | 124,547 | 53.8 | 16.7 | 33.1 | 1,359.3 | 30.6 | 11.0 | — | 7,397 | 871 | — | — | — | 8,903 | — | Glass viejo (descartaba frames) |
| `20261218-152550` | 17.37 | 55,316 | 53.1 | 16.7 | 33.4 | 1,495.9 | 30.1 | 10.1 | 8.0 | 3,576 | 0 | 92% | 12.86 | 7.17 | 8,686 | 374 | Glass actual, sombras **2048** |
| `20261219-010803` | 7.35 | 25,479 | 54.5 | 16.7 | 35.6 | 825.2 | 13.9 | 15.4 | 6.3 | 34 | 0 | 87% | 7.33 | 3.31 | 8,641 | 51 | Tras `invariant` (22:34), 1er run |
| **`20261219-011554`** | **20.43** | **73,100** | **59.7** | **16.7** | **17.1** | **842.9** | **13.7** | **7.2** | **6.5** | **115** | **0** | **85%** | **7.80** | **2.73** | **8,627** | **49** | **Sombras 1024 (01:14), gameplay largo** |
| **`20261219-232519`** | **0.24** | **642** | **44.0** | **16.7** | **196.9** | **905.2** | **12.2** | **8.9** | **7.0** | **28** | **0** | **67%** | **2.33** | **6.23** | **8,509** | **1** | **Arranque reciente (21 s) con tirones** |

*Nota sobre telemetría engañosa en `session.py`:*
- `unanswered_by_input` (`key W down: 223`, etc.) **no significa inputs perdidos**: el detector considera "respondido" solo si el juego invoca uno de los 14 icalls en `bridge.c:noted[]` (`SetActive`, `AudioSource::Play`, `Animator`, etc.) en `<0.4 s`; caminar con `W` no dispara esos icalls.
- `false_that_arrived_as_garbage` (`!false GameObject::GetComponentsInternal_In`: 20,230 en `011554`) indica bools con basura en bytes altos limpiados correctamente por `bridge.c:116`; `box_engine()` deduplica por frame.
- `flicker_seconds: 0` en las 12 sesiones solo indica que `MAC_FLICKER` está apagado por defecto en `launch.c`.

---

## 3. Autopsia de los tirones al iniciar (`t=0 → t=22 s`, `FACT`)

### 3.1 Fase A — Arranque frío antes del Frame 1 (`5.13 – 6.77 s` en M4)

`box.uptime` se toma en `box_install()` (`bootstrap.m:75`), justo antes de `shaders_install()` y `[app run]`. El tiempo hasta el inicio del Frame 1 medido en `box.bin` es:
- `20261219-010803`: **5.494 s** (RAM en `f=1`: **4,886 MB**)
- `20261219-011554`: **5.132 s**
- `20261219-232519`: **6.774 s** (RAM en `f=1`: **5,023 MB**)

**Qué corre en esos 5.1–6.8 segundos (medido + verificado en fuente):**
1. **`shadercache.h` cargando 378 `MTLBinaryArchive` individuales síncronamente — `689.0 ms` MEDIDOS hoy en este M4:**
   - Microbenchmark read-only contra los archivos reales instalados (usando `MTLDevice newBinaryArchiveWithDescriptor:` sobre `Apple M4`):
     - `pipelines.bin` (1 archivo, 840 KB): **4.2 ms**
     - `learnt/*.bin` (**378 archivos**, 32.08 MB): **684.8 ms** (**1.81 ms/archivo**, `378 ok / 0 fail`)
     - Lectura de `libraries.bin` (12.54 MB, 685 registros únicos, 0 duplicados): **5.8 ms**
   - Es un costo **O(N archivos)** en el main thread antes de crear la ventana. Cada nuevo pipeline aprendido añade otro `.bin` y empeora el arranque permanentemente.
2. **Carga de `GameAssembly.dylib` (596.7 MB) y constructor `map_images()` (`w64/a64glue.c:51-79`):**
   - `dyld` mapea 466 MB de `__TEXT` y tiene que aplicar **~3.26 millones de fixups/rebases de punteros** en `__DATA_CONST` (`__const` = 52.14 MB, tabla `a64_entry64` de 16 bytes/bloque básico).
   - `map_images()` hace `mmap` anónimo + `memcpy` de **68.58 MB** (`__a64img`) + `idx_build()` (escanea los 3.26M bloques y aloca ~16 MB para `g_idx[]`).
   - Luego `w64_load()` inicializa `steam_api64.dll`, `baselib.dll`, `gameassembly.dll`, IL2CPP metadata y `EntityIdStore` (reserva 4 GB virtuales, commit explícito).
   - `cpuW` en `box.bin` de `232519` durante `t=1..6 s` muestra **1.35 → 4.49 → 3.36 → 2.64 → 2.21 → 3.82 W** de CPU del juego antes del Frame 1 (`UNMEASURED` el split exacto entre `dyld`/`map_images`/Unity init/escena 0).
3. **Warmup de Unity roto (`Player.log` en las 3 sesiones):**
   - `[GfxState] Warmup started: OSXPlayer/Metal, 714 variants, cache-miss tracing: False.`
   - Inmediatamente falla: **`[GfxState] Warmup stalled at 0/714 variants. Continuing startup.`**
   - También aparecen **10** avisos `Desired shader compiler platform 14 is not available in shader blob` antes de la escena 0.

### 3.2 Fase B — Congelamientos en los primeros 22 segundos (`f=1 .. f=642`)

Resumen acumulado de frames con gap o main `>30 ms` en los primeros 22 segundos:

| Sesión | Frames >30 ms | Suma gaps | Suma `main_ms` | Suma `main_cpu` (CPU puro) | Suma `wait` (bloqueado) |
|---|---:|---:|---:|---:|---:|
| `20261219-010803` | 20 | **3,419 ms** | 3,234 ms | **1,892 ms** (58%) | **1,343 ms** (42%) |
| `20261219-011554` | 19 | **2,952 ms** | 2,834 ms | **1,959 ms** (69%) | **876 ms** (31%) |
| `20261219-232519` | 23 | **4,111 ms** | 3,778 ms | **2,045 ms** (54%) | **1,733 ms** (46%) |

**Desglose frame-por-frame con stacks ARM64 simbolizados (`20261219-232519`, replicado casi idéntico en `010803` y `011554`):**

| Frame | Momento (`232519`) | Gap (`010803` / `011554` / `232519`) | `main_cpu` (`232519`) | `wait` (`232519`) | Stacks simbolizados reales (`atos` + `dladdr`) y causa raíz (`FACT`) |
|---:|---:|---|---:|---:|---|
| **`f=1`** | 6.77 s | 481 / 377 / **561 ms** | **342.4 ms** | 194.0 ms | **47/55 samples en `GameAssembly.dylib`** (`il2cpp_runtime_invoke` → `bridge.c:invoke` → `a64_go` `0x3ac06c` → bloques levantados). Inicialización gestionada de sistemas globales. |
| **`f=7`** | 7.44 s | 285 / 284 / **312 ms** | **211.0 ms** | 98.6 ms | **11/31 en `UnityPlayer.dylib`** (incl. **`fmod_tremor_mdct_backward ← fmod_tremor_mapping_inverse ← fmod_tremor_dsp_synthesis`** — decodificación Ogg Vorbis en main thread!) + 10/31 `GameAssembly` + 5/31 `WaitRenderThread` + `read()`. |
| **`f=8`** | 7.75 s | 140 / 101 / **174 ms** | 55.2 ms | 107.7 ms | **10/15 samples en `/usr/lib/dyld`**: `dyld4::APIs::dlsym` → `Loader::hasExportedSymbol` → **`dyld3::MachOFile::trieWalk`** + `fcntl`. Resolución de símbolos de `lib_burst_generated.bundle` (2,755 exports) / plugins vía `dlsym`. |
| **`f=9`** | 7.92 s | 156 / 116 / **197 ms** | 18.8 ms | **176.7 ms** | **17/18 samples en `semaphore_wait_trap ← _dispatch_semaphore_wait_slow ← UnityPlayer+0x131ddf0`**: Main Thread congelado esperando al Render Thread (creación de bibliotecas/PSOs Metal al pasar a escena `0 1`). |
| **`f=28`** | 8.42 s | 200 / 184 / **193 ms** | **130.4 ms** | 59.1 ms | **14/17 samples en `GameAssembly.dylib` + `a64_go`** (activación de escena menú `LoadSceneAsync`). |
| **`f=84–89`** | 9.57–9.80 s | 175+59 / 118+80 / **188+94 ms** | 76.2+11.8 ms | **111.8+81.4 ms** | `WaitRenderThread` (12/25) + GPU spike (`71–123 ms`) + `GameAssembly` + `memset`: primer render del menú (`loaded= 0 1 2`). |
| **`f=193–214`** | 12.04 s | 68 / 90 / **43 ms** | 3.8 ms | 39.0 ms | Inicio de carga del Mundo (`LoadSceneAsync` a escena 3). |
| **`f=316/335`** | 14.11 s | 297 / 292 / **346 ms** | **166.1 ms** | **179.5 ms** | Activación de World (`loaded= 0 1 3`): mezcla de `UnityPlayer` (11), `GameAssembly+DAISY` (13), `WaitRenderThread` (8), `memmove` (2). |
| **`f=317/336`** | 14.45 s | 156 / 143 / **322 ms** | 58.3 ms | **262.5 ms** | **19/32 samples en `WaitRenderThread`** + GPU `85.9 ms` (`69–86 ms` en las 3 sesiones) + 9 `GameAssembly`: subida inicial de recursos/PSOs del mundo en Render Thread. |
| **`f=318/337`** | 14.77 s | 825 / 843 / **905 ms** | **788.5 ms** | 116.3 ms | **PEOR TIRÓN DEL ARRANQUE:** **72/91 samples en `GameAssembly.dylib` + `a64_go`** (`CPU puro = 750–789 ms` en un P-core M4). Coincide exactamente con el spawn del mundo y **`104× Failed to create agent because it is not close enough to the NavMesh` + `15× no valid NavMesh`** en `Player.log`. |
| **`f=342..443`** | 15.7–17.8 s | 82 + varios de 30–67 ms | 11.5–34.1 ms | 1–47 ms | Al empezar a moverse tras el spawn: varios frames seguidos con **`main_cpu = 13.4–17.6 ms`** (ya tocando el límite de 16.6 ms en M4) + picos GPU de 50–67 ms. |
| **`f=595`** (`f=404` en `010803`) | 20.31 s | 194 / — / **234 ms** | **8.9 ms** | **224.0 ms** | **23/23 samples en `WaitRenderThread`**: un solo PSO no cacheado (`Polyart/Dreamscape CliffAuto`: **222 ms**; en `010803`: `Terrain/Lit (Base Pass)` **183 ms**) congeló el main thread casi 1/4 de segundo. |

### 3.3 Trampas estructurales en `shadercache.h` que amplifican los hitches

1. **Búsqueda en 379 archivos por cada `newRenderPipelineStateWithDescriptor:` (`shadercache.h:139`):** cada creación de PSO pasa el `NSArray` de **379 `MTLBinaryArchive`s** a Metal.
2. **Doble compilación en cada cache miss (`shadercache.h:140-146`):**
   - Primero intenta `MTLPipelineOptionFailOnBinaryArchiveMiss` (recorriendo los 379 archivos).
   - Si falla, lanza `shaders_learn(d, y)` en background (compila el PSO una vez para guardarlo en un nuevo `<uuid>.bin` **y** llama `rp(d, p, x, err)` síncronamente en el Render Thread — con `x.binaryArchives` todavía apuntando a los 379 archivos — compilándolo una **segunda vez** mientras el Main Thread espera!).
3. **Un archivo nuevo por cada PSO aprendido:** `shadercache.h:11-12` explica que se separó 1-por-archivo porque un archivo compartido dejaba de serializar tras un PSO rechazado (`"expecting 'fragment' stage"`). Eso pasa justamente cuando `metalopt.h` (envuelto encima de `shadercache.h` en `bootstrap.m:78-80`) elimina `fragmentFunction` en sombras depth-only y llama al wrapper de `shadercache.h`.

---

## 4. Autopsia de rendimiento sostenido (CPU, GPU, Memoria, Presentación)

### 4.1 CPU: el cuello de botella estructural de `GameAssembly.dylib`

- **Medición real en M4 (`20261219-011554`, 20.4 min, 59.7 fps):**
  - `main_cpu_ms`: **6.5 ms p50 / 8.4 ms p99** (solo el main thread; `cpu%` total del proceso en `Player.log`: **102–139%** en gameplay estable, **160–224%** al cargar/spawnear).
  - En los primeros segundos de movimiento del mundo (`20261219-232519`, `f=349..443`), `main_cpu` sube a **11.5–17.6 ms**.
- **Por qué gasta tanta CPU (`FACT` en `build/daisy-src/pe2mac/lift_a64.py` y `w64/a64glue.c`):**
  1. **Lifting bloque-básico-a-función-C (`lift_a64.py:9-19`):** cada bloque básico x86-64 se emite como una función C separada `void blk(cpu_t *c)` que carga/almacena todos los registros usados hacia/desde memoria `cpu_t *c` en cada borde de bloque.
  2. **Overhead de `ret` y llamadas indirectas:** cada `ret` y llamada virtual x86-64 salta a `a64_go` → `block_at()` → `reg_at()` → lookup en `g_idx[]` → escaneo lineal `while (m[i].orig < a)` → salto indirecto (`0x3ac06c`/`0x3ac258`, omnipresente en los stacks de stall). Pierde el predictor hardware Return Address Stack (RAS) de ARM64.
  3. **Explosión de código (`7.2×`):** `GameAssembly.dll` (64 MB) se convierte en **462.95 MB de `__text`** ARM64, castigando L1i/L2 cache y TLB.
  4. **Burst parcial (`native/burst/rt.c:107`):** `lib_burst_generated.bundle` (levantado función completa por `native/tools/lift.py`, solo 4.8 MB) ejecuta los Unity Jobs, pero las **llamadas directas desde C#** están desactivadas (`BURST_DIRECT` off → `direct calls managed`), por lo que caen al código lento de DAISY.
  5. **Threading gráfico limitado (`boot.config` vía `metal.py:42-46`):** `gfx-enable-gfx-jobs=0`, `gfx-threading-mode=2` (se apagó el modo 6 por bus error en `ConstantBuffersMetal::PrepareConstantBuffer`). Todo el encoding Metal corre en un único Render Thread.

### 4.2 GPU: cerca del techo en M4 incluso con sombras a 1024

- **Medición real en M4 (`1920x1080`, RenderScale 100%):**
  - Con sombras **2048** (`20261218-152550`): GPU **92–100% busy**, **12.86 W**, caída sostenida a **45–51 fps** (`3,576 missed_refreshes`).
  - Con sombras **1024** (`20261219-011554`): **59.7 fps** (`115 missed_refreshes`), GPU **7.80 W**, pero **GPU busy sigue en 85% p50 / 95% p90** (solo queda ~5–15% de holgura en un M4 10-core).
- **Desglose de passes GPU a `1920x1080` (`build/testruns/air/phase2-heavy1024/lab.txt`):**

| Pass | Trabajo | Draws / Inst | Formato / Storage | Vert ms | Frag ms | Observación clave |
|---|---|---:|---|---:|---:|---|
| `001` | Shadow map `1024x1024` (4 cascadas `512x512`) | 884 / 4,151 | `d:1024x1024/f250/sm2` | **1.12** | **1.05** | En zonas con mucho follaje (`Polyart/Dreamscape/Foliage/Leaves`, alpha-test `discard`), este pass domina el frame (en `probe2`/`sprint` a 4096 fue 18.92 ms; quitar `discard` lo bajó a 2.39 ms). |
| `003` | Opaque / GBuffer `1920x1080` (3 color RTs) | 431 / 5,053 | `c0:f72/sm0`, `c1:f71/sm3`, `c2:sm0` | **0.68** | **3.71** | **Mayor costo de pixel en 1080p.** `c0` y `c2` están en `MTLStorageModeShared` (`sm0`)! |
| `006` | Deferred / lighting `1920x1080` (2 color RTs) | 2 / 2 | `c0:f65/sm0`, `c1:f70/sm0`, `d:sm2` | 0.01 | **2.29** | Segundo mayor costo de pantalla completa. También en `sm0` (`Shared`)! |
| `030` | Pass `128x1` (`f25`) | 0 / 0 | `c0:128x1/f25/sm0` | 0.00 | **1.00** | Anomalía de 1.00 ms en textura `128x1` (en `probe2` llegó a 11.03 ms); sin investigar aún. |
| `012` | Post / SSAO / bloom `1920x1080` | 1 / 1 | `c0:1920x1080/f92/sm0` | 0.00 | **0.64** | `sm0` (`Shared`). |
| Resto (`000,002,005,007-014,031`) | Partículas, LUT, blurs, UI | ~30 / 30 | Mayoría `sm0` | ~0.05 | ~1.46 | Blits per frame: 3.8 (77.2 KB). |

- **Oportunidad GPU gigante ya probada en lab pero NO activada (`FACT`):**
  - En `build/testruns/air/rtpriv/lab.txt` vs `zfar/lab.txt` (misma escena, 27 draws), activar `GPULAB_PRIVATE=1` (cambiar render targets de `MTLStorageModeShared` → `MTLStorageModePrivate`, 24 RTs convertidos) bajó pass 003 frag **de 0.73 ms → 0.12 ms (6×)** y el frame total **de 2.19 → 1.49 ms (-32%)**.
  - En producción (`phase2-heavy1024`), **`render targets made private 0`**: la optimización nunca se llevó a `Startup.dylib`. (Requiere comprobar que ningún pass del juego hace CPU readback de un RT.)
- **Presentación (`glass.h`):**
  - 4 texturas propias (`GLASS_N=4`), copia final por blit al `nextDrawable` real cuando el GPU termina (~0.2 ms), fuerza `layer.framebufferOnly = NO` (desactiva compresión lossless de framebuffer en la capa de salida).
  - Latencia `start_to_glass_ms_p50`: **49.5–68.1 ms** (3–4 frames), 0 frames descartados (`skipped_by_pacing: 0`).

### 4.3 Memoria: 8.5–8.7 GB `phys_footprint` (`FACT` + hueco `UNMEASURED`)

- **Observado en TODAS las sesiones recientes en M4 (16 GB) y en Air:**
  - Frame 1 (`t=5–7 s`): **4,886 – 5,023 MB** (en Air `phase2-realbase3` pico de **7,625 MB** ya a `t=3 s`!).
  - En World (`t=18 s+`): **8,509 – 8,686 MB** (en Air `phase2-heavy1024`: **7,697 MB**).
  - Sin fuga de memoria en 20 min (estable entre 8,410 y 8,627 MB en `20261219-011554`).
- **Contabilidad conocida vs brecha no explicada:**
  - `GameAssembly.dylib` en disco: **596.7 MB** (`__TEXT` 466 MB + `__DATA_CONST` 52 MB + `__DATA` 80 MB) + copia anónima de `__a64img` (**68.6 MB**) + `g_idx[]` (~16 MB) = ~680 MB (aunque `__TEXT` es file-backed clean, los 3.26M rebases ensucian los 52 MB de `__DATA_CONST`!).
  - `Data/` entero en disco: **2,929.9 MB** (destacan `sharedassets3.assets.resS` 810 MB, `sharedassets0.assets` 438 MB, `sharedassets0.assets.resS` 431 MB, `sharedassets2.assets.resS` 430 MB, `sharedassets6.assets.resS` 161 MB, `resources.assets.resS` 124 MB, `sharedassets3.assets` 107 MB, `sharedassets3.resource` 79 MB, `APVStreamingAssets` 59 MB).
  - **`UNMEASURED` (~4.5 – 5.0 GB sin atribución exacta):** aún no existe un `vmmap -summary` / `footprint` de una sesión viva. Candidatos: texturas/meshes cargados sin streaming o descomprimidos, chunks LZ4 de shaders descomprimidos que Unity retiene en RAM (pese a `CHUNK=1MB` de `macmetal.py`), buffers/RTs Metal `Shared`, heap de Boehm GC / IL2CPP, y commits de `EntityIdStore`.

---

## 5. Proyección a Apple M1 (Base 8 GB / 16 GB) vs M4 medido

> **Advertencia de rigor:** las cifras de M4 son `FACT` medido en este equipo; la columna M1 es `PROYECCIÓN` analítica basada en diferencias de silicio (M1: CPU single-core ~1.55–1.65× más lento, GPU 7/8-core Apple7 ~2.2–2.8× menor throughput y sin Dynamic Caching, memoria 68 GB/s vs 120 GB/s = 1.76× menor ancho de banda). Debe validarse en un M1 real.

| Dimensión | M4 medido hoy (1080p, sombras 1024) | Proyección M1 16 GB | Proyección M1 8 GB (peor caso) | Veredicto para M1 hoy |
|---|---|---|---|---|
| **RAM (`phys_footprint`)** | 5.0 GB (f=1) → **8.5–8.6 GB** (World) | 8.5 GB (cabe, presión media) | **Excede 8 GB físicos → 2–4 GB en compresión/swap SSD** | **BLOQUEADOR CRÍTICO en 8 GB** |
| **GPU sostenida (1080p 100%)** | **85% p50 / 95% p90** (59.7 fps, 7.8 W) | **100% saturada → ~25–35 fps** | **100% saturada + thrash de memoria → <20–30 fps** | **BLOQUEADOR CRÍTICO** |
| **CPU main thread sostenida** | **6.5 ms p50 / 8.4 ms p99** (picos 17.6 ms) | **~10–14 ms p50 / 13–17 ms p99** | Igual + page faults de swap | **Sin margen para 60 fps** |
| **Arranque frío pre-f=1** | **5.1–6.8 s** (incl. 685 ms de 378 archives) | **~8–11 s** | **~12–20 s** (presión RAM + paging de 597 MB dylib) | **Mala experiencia** |
| **Peor tirón al iniciar (`f=337`)** | **825–905 ms** (789 ms CPU puro) | **~1,300–1,500 ms** | **>1,800–2,500 ms** | **Tirones graves** |
| **Primer arranque PSOs (Apple7)** | 378 learnt ya en disco (0–1 nuevos) | `pipelines.bin` / `learnt/` de M4 son **incompatibles con Apple7** → recompila **~375 PSOs en vivo** (`Warmup 0/714` roto) | Igual + presión RAM del compilador Metal | **Tormenta de tirones de 50–300 ms** |

---

## 6. Mapa priorizado de optimizaciones (hoja de ruta propuesta, SIN ejecutar todavía)

Ordenado por **impacto real × certeza**, atacando primero los tirones de inicio en M4 y después el techo GPU/CPU/RAM necesario para que corra fluido en M1:

### Bloque 1 — Eliminar los tirones de inicio (M4 y M1)

| # | Palanca | Evidencia actual | Impacto esperado | Riesgo |
|---|---|---|---|---|
| **1A** | **Compactar los 378 `learnt/*.bin` en 1 solo `MTLBinaryArchive` validado** (aislando solo la validación de nuevos PSOs y evitando doble compilación en miss) | **684.8 ms medidos** vs **4.2 ms** (163×) al arranque + búsqueda lineal en 379 archives por PSO | **-680 ms** arranque frío en M4 (>-1.2 s en M1) + menor overhead al crear PSOs | Bajo |
| **1B** | **Diagnosticar y arreglar `Warmup stalled at 0/714 variants`** + precarga/compilación asíncrona de PSOs en pantalla de carga | Hoy el warmup aborta en 0/714 y cada PSO nuevo congela el main thread **183–222 ms** (`f=404`, `f=595`) | Elimina hitches de PSO en juego y la tormenta de primer arranque en M1 | Medio |
| **1C** | **Atacar `f=337` (788 ms CPU) y `f=1` (342 ms CPU) + `f=8` (`dlsym` 163 ms) + `f=7` (`fmod_tremor` 310 ms)** | Simbolización directa en `box.bin`: ~2.0 s de CPU puro + 119 errores NavMesh + 2,755 exports en `lib_burst_generated.bundle` | Reduce drásticamente los 3–4 s de tirones en los primeros 20 s | Medio |

### Bloque 2 — Bajar la carga GPU de 85–95% (M4) a <40% (M4) / <80% (M1)

| # | Palanca | Evidencia actual | Impacto esperado | Riesgo |
|---|---|---|---|---|
| **2A** | **Promover render targets `MTLStorageModeShared` → `MTLStorageModePrivate`** (habilitar en `metalopt.h` con whitelist/guard de readback) | Lab `rtpriv` vs `zfar`: **-32% frame GPU** y **6× más rápido en pass 003** (`0.73 → 0.12 ms`); hoy en producción `made private = 0` | **Enorme en M4 y crítico en M1** (habilita lossless compression / menor tráfico DRAM 68 GB/s) | Medio (validar 0 readbacks CPU) |
| **2B** | **Investigar pass `030` (`128x1`, 1.00–11.03 ms)** y **store actions innecesarias (`[d-store 1]` / `Memoryless`)** | Pass `030` costó 1.00 ms en `phase2-heavy1024` y 11.03 ms en `probe2`; varios passes guardan depth/color intermedios | **1–3+ ms GPU** ahorrados sin pérdida visual | Bajo-Medio |
| **2C** | **Optimizar sombras de follaje (`Leaves` `discard`) en cascadas lejanas (`zfar` / depth-only)** | `Leaves` domina el shadow pass por `discard` (18.92 → 2.39 ms sin `discard` en `sprint`); `metalopt.h` solo cubre 3 opacos | **Fuerte ahorro GPU en zonas de bosque** sin bajar resolución de sombra | Bajo-Medio (validar visual) |
| **2D** | **Perfiles de resolución / Render Scale inteligentes por chip** (p. ej. 75–85% `linear`/`fsr` en M1, 1080p 100% en M4; nunca 50% exacto por `nearest`) + opción de 720p | 1080p = 2.07M px; 80% = 1.33M px (-36% píxeles), 720p = 0.92M px (-56% píxeles) con UI a resolución nativa | **Necesario para 60 fps estables en M1 7/8-core** | Bajo |

### Bloque 3 — Reducir CPU de `GameAssembly.dylib` y código de arranque

| # | Palanca | Evidencia actual | Impacto esperado | Riesgo |
|---|---|---|---|---|
| **3A** | **Probar y habilitar `BURST_DIRECT=1`** (llamadas directas de C# a Burst en vez de caer al IL2CPP de DAISY) | `rt.c:107` lo apaga por defecto (`direct calls managed`); el mecanismo ya existe | Menos CPU en main thread y menos presión en `GameAssembly.dylib` | Medio (validar estabilidad/ABI) |
| **3B** | **Optimizar `lift_a64.py` / `a64glue.c` (lifting por función o fast-path de retornos/llamadas)** | `__text` = **462.95 MB** (7.2× bloat), 3.26M bloques y fixups `dyld`; `a64_go` domina stalls y `main_cpu` = 6.5–8.4 ms en M4 | **Mayor palanca estructural**: baja `main_cpu` 30–50%+, reduce binary size, cold start y RAM dirty | Alto (requiere rebuild DAISY ~1 h + pruebas ABI) |
| **3C** | **Revisit `gfx-enable-gfx-jobs` / `ConstantBuffersMetal::PrepareConstantBuffer`** | Desactivado en `metal.py:42` por bus error en modo 6 | Paralelizaría encoding Metal si se arregla el slot/bounds | Medio-Alto |

### Bloque 4 — Bajar la huella de RAM de 8.5 GB para M1 8 GB

| # | Palanca | Evidencia actual | Impacto esperado | Riesgo |
|---|---|---|---|---|
| **4A** | **Primero medir el desglose real de los 8.5 GB** (`vmmap -summary` + `footprint` en `f=1` y en World) | **~4.5–5.0 GB siguen `UNMEASURED`** | Identifica exactamente dónde cortar 3–4 GB sin adivinar | Nulo (solo medición) |
| **4B** | **Atacar los mayores consumidores que revele `vmmap`**: `__a64img` duplicado (68.6 MB) + `__DATA_CONST` 3.26M rebases dirty (52 MB), streaming/calidad de texturas (`QualitySettings.globalTextureMipmapLimit` para 8 GB), chunks de shaders y `MTLStorageModePrivate`/heap sizing | RAM actual 8.5–8.7 GB (imposible en M1 8 GB sin swap) | Llevar World a **<4.5–5.5 GB** en Macs de 8 GB | Medio |

### Bloque 5 — Higiene y observabilidad (prerequisito rápido)

- Reconciliar git vs app instalada (decidir si `[[position, invariant]]` y shadow 1024 se commitean o parametrizan por tier de GPU, y unificar la ruta de `native/mac.sh`).
- Corregir `session.py:27` para buscar `UnityPlayer.dylib` (y símbolos de `GameAssembly.dylib`) en `~/Library/Application Support/QuadrillionCarrots-Mac/`.
- Mover los logs finales de `atexit_b` al hook `box_exit` (`_exit`) para que `shadercache`, `metalopt`, `glass` y `pacing` siempre escriban sus totales en `Player.log`.

---

## 7. Huecos `UNKNOWN` / `UNMEASURED` que conviene medir primero al pasar a ejecución

1. **Desglose real de los 8.5 GB de RAM** (`footprint` + `vmmap -summary` en `f=1` y en World).
2. **Desglose exacto de los 5.1–6.8 s pre-Frame 1** (cuántos ms son `dyld` + `map_images()` + `idx_build()` vs `w64_load` vs Unity init; ya sabemos que `689 ms` son `shadercache.h`).
3. **Qué métodos C# exactos corren en `f=337` (788 ms CPU) y `f=1` (342 ms CPU)** (mapear los PCs de `GameAssembly.dylib` contra el mapa de funciones levantadas y `global-metadata.dat`).
4. **Causa raíz exacta de `Warmup stalled at 0/714 variants`** y de los 10 `platform 14 is not available in shader blob`.
5. **Medición real en hardware M1** (o simulación de budget 720p/80% + `GPULAB_PRIVATE` + `BURST_DIRECT` en el M4/Air antes de probar en M1).
