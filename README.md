# Quadrillion Carrots en Apple Silicon

## Puerto nativo recomendado (sin Steam)

```sh
native/mac.sh --open   # abre "native/build/mac/Quadrillion Carrots.app" ya instalada (instala con native/mac.sh si falta)
```

No necesita Steam abierto, cuenta, internet ni modo offline: usa un backend local de Steam. La partida está en `native/build/mac/home`.

## Versión con Wine (requiere Steam)

Abre Steam para macOS con la cuenta propietaria del juego. Desde esta carpeta ejecuta `open "Quadrillion Carrots.app"`. Conserva la aplicación junto a `game/`, `steam/`, `armhost/` y `build/`.

La aplicación usa el ejecutable original de Steam 5152560. Wine ARM64 y FEX traducen el código x86-64 durante la ejecución. DXMT presenta Direct3D 11 en Metal. El puente de Steam usa el cliente real de macOS. Hay además una versión nativa sin Wine (abajo).

- Comprueba la sesión y la licencia con `steam/run.sh --probe`.
- El juego abre a la resolución nativa de la pantalla. En 4K, preset High y Render Scale 100%, un M4 base da unos 28 FPS (no llega a 60 a 4K nativo en este equipo): bájalo en Settings → Render Scale. Evita 50% exacto, porque el filtro automático de URP pasa a "nearest" y se ve pixelado.
- `armhost/run.sh` es el lanzador de desarrollo: corre silenciado (`CARROTS_MUTE=0` activa el sonido) y también necesita Steam.
- `armhost/slim.sh` deja los archivos del programa en `build/slim` sin símbolos de depuración; la aplicación los usa si existen. `armhost/slim.sh dedupe build/fex/prefix` hace que las copias de DLL del prefijo compartan espacio (no toca tu partida). Vuelve a correr ambos después de `armhost/setup.sh`.
- `armhost/testrun.sh <etiqueta> 82 armhost/tools/bench.input` mide FPS, memoria y capturas sobre una copia de tu partida, con Steam en solo lectura.
- Consulta `build/fex/launch.log` y `build/fex/Player.log` si el juego se cierra.
- Las partidas están en `build/fex/prefix/drive_c/users/$USER/AppData/LocalLow/OWN IT SOLUTIONS/Quadrillion Carrots/`. Conserva el prefijo.
- Para reconstruir en una instalación limpia con los archivos de Windows en `game/`, ejecuta `armhost/setup.sh`, `steam/setup.sh` y `packaging/build_app.sh`, en ese orden. Requiere las herramientas de Xcode, Python 3 con pefile, mingw-w64 y llvm (Homebrew) para `armhost/slim.sh`.

## Versión nativa ARM64 (sin Wine)

El juego recompilado de x86-64 a ARM64, con su propio runtime de Windows y Direct3D 11 sobre Metal (parte de [DAISY](https://github.com/nullmoth/daisy) v1.3, licencia PolyForm Noncommercial).

```sh
native/play.sh    # con Steam abierto: instala y abre "native/build/play/Quadrillion Carrots Nativo.app"
```

- En un M4 base a 1920x1080 corre a 60 FPS en el menú y en la granja.
- Usa su propia partida (`native/build/play/data/AppData/`), copiada una vez de la de Wine. Steam queda en solo lectura: sin logros ni nube.
- Se compila sin recuperar fallos de memoria al detalle: un fallo que Windows atraparía cierra el juego. Revisa `native/build/play/data/Player.log`.
- Reconstruir desde cero (unos 6 GB libres, cerca de una hora): `git clone https://github.com/nullmoth/daisy build/daisy-src && git -C build/daisy-src checkout ad7f83d && git -C build/daisy-src apply ../../native/patches/daisy-v1.3-carrots.diff`, luego `native/symbols.sh` y `native/build.sh`. Si solo cambió el runtime: `native/relink.py <archivos de w64>`.
- Probar (silenciado, sobre una copia de la partida): `native/testrun.sh <etiqueta> 40 native/farm.input`.

Fuentes del runtime en [Wine para Apple Silicon](https://github.com/Irz-Z/wine-macos-native), [DXMT](https://github.com/3Shain/dxmt) y [NotProton](https://github.com/jhthorp/notproton).
