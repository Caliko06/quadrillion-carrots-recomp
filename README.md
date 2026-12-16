# Quadrillion Carrots en Apple Silicon

Abre Steam para macOS con la cuenta propietaria del juego. Desde esta carpeta ejecuta `open "Quadrillion Carrots.app"`. Conserva la aplicación junto a `game/`, `steam/`, `armhost/` y `build/`.

La aplicación usa el ejecutable original de Steam 5152560. Wine ARM64 y FEX traducen el código x86-64 durante la ejecución. DXMT presenta Direct3D 11 en Metal. El puente de Steam usa el cliente real de macOS. La recompilación estática experimental en `native/` es independiente.

- Comprueba la sesión y la licencia con `steam/run.sh --probe`.
- El juego abre a la resolución nativa de la pantalla. En 4K, preset High y Render Scale 100%, un M4 base da unos 28 FPS (no llega a 60 a 4K nativo en este equipo): bájalo en Settings → Render Scale. Evita 50% exacto, porque el filtro automático de URP pasa a "nearest" y se ve pixelado.
- `armhost/run.sh` es el lanzador de desarrollo: corre silenciado (`CARROTS_MUTE=0` activa el sonido) y también necesita Steam.
- `armhost/slim.sh` deja los archivos del programa en `build/slim` sin símbolos de depuración; la aplicación los usa si existen. `armhost/slim.sh dedupe build/fex/prefix` hace que las copias de DLL del prefijo compartan espacio (no toca tu partida). Vuelve a correr ambos después de `armhost/setup.sh`.
- `armhost/testrun.sh <etiqueta> 82 armhost/tools/bench.input` mide FPS, memoria y capturas sobre una copia de tu partida, con Steam en solo lectura.
- Consulta `build/fex/launch.log` y `build/fex/Player.log` si el juego se cierra.
- Las partidas están en `build/fex/prefix/drive_c/users/$USER/AppData/LocalLow/OWN IT SOLUTIONS/Quadrillion Carrots/`. Conserva el prefijo.
- Para reconstruir en una instalación limpia con los archivos de Windows en `game/`, ejecuta `armhost/setup.sh`, `steam/setup.sh` y `packaging/build_app.sh`, en ese orden. Requiere las herramientas de Xcode, Python 3 con pefile, mingw-w64 y llvm (Homebrew) para `armhost/slim.sh`.

Fuentes del runtime en [Wine para Apple Silicon](https://github.com/Irz-Z/wine-macos-native), [DXMT](https://github.com/3Shain/dxmt) y [NotProton](https://github.com/jhthorp/notproton).
