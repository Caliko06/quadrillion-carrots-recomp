# Quadrillion Carrots en el reproductor oficial de Unity para Mac (ARM64)

UnityPlayer y Metal son los oficiales de Unity 6000.6.11f1. `GameAssembly.dll` (la lógica del juego) va traducida de
x86-64 a ARM64 dentro de `GameAssembly.dylib`, con `bridge.c` entre los dos. Los shaders D3D11 se traducen a Metal con
`native/shaders/macmetal.py`.

| Archivo | Qué hace |
|---|---|
| `build.py` | arma todo en `build/macplayer` (`--urp` conserva el render original; es el modo que se juega) |
| `metal.py` | elige Metal y el hilo de render normal en la copia de los datos |
| `launch.c` | ejecutable de la app: entorno, carpetas, argumentos, y se convierte en UnityPlayer |
| `bootstrap.m` | biblioteca inyectada: arranque sin nib, menú, mouse sin aceleración, sonido medido y silenciado en pruebas |
| `bridge.c`, `unwind.cpp`, `signatures.py` | llamadas y excepciones entre el motor y el código traducido |
| `run.sh` | prueba automática (silenciada, Steam de solo lectura), espera su turno si hay otro juego abierto |
| `fork.sh <nombre>` | copia privada completa en `build/lab/<nombre>` para experimentar sin tocar esta |

```sh
python3 native/macplayer/build.py --urp          # requiere Steam abierto, build/unity-mac y native/build.sh
# shaders: traducir y copiar sobre UnityPlayer.app/Contents/Resources/Data (ver native/shaders/README.md)
native/mac.sh                                    # instala y abre la app que se juega
MAC_FARM=1 MAC_GLASS=6 MAC_WALK=30 SECONDS_LIMIT=120 native/macplayer/run.sh   # mide lo que llega a la pantalla
```

Otras opciones de `run.sh`: `MAC_PSO=1` (cada biblioteca y pipeline que se crea), `MAC_INSERT=<dylib>` (por ejemplo
`armhost/perf/passprof.m` con `CARROTS_PASSPROF=<archivo>`), `MAC_FULL=0` (ventana), `MAC_ACCEL=1` (mouse de macOS).

## Lo que costó descubrir

- El hueco de un constant buffer es su posición en la lista del reproductor: con huecos en la numeración, error de bus.
- Las entradas `_UnityFBInputN` se leen de la memoria de tile; como texturas quedan vacías y sale un velo blanco.
- Un solo bloque por shader costaba unos 1.5 GB: Unity descomprime el bloque entero la primera vez. Van en trozos de 1 MB.
- Sin matemática rápida la GPU gasta 2.5 ms más por cuadro.
- La lista de precalentamiento del juego dice WindowsPlayer/Direct3D11; hay que reetiquetarla para que corra en Mac.
  Compila las bibliotecas, pero no crea los pipelines ("stalled at 0/714").
- Matar el juego con `kill -9` mientras inicia Steam puede dejar Steam trabado.

Sin probar: sesiones largas, escenas fuera del primer campo, escala del mouse con un mouse físico.
