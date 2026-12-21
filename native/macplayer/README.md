# Unity ARM64 con el IL2CPP de Windows

Desde la raíz, el paquete de Unity 6000.6.11f1 en `build/unity-mac`,
el resultado de `native/build.sh`, Python con `pefile` y el entorno UnityPy de
`native/shaders/README.md` ya preparados. Ejecuta lo siguiente.

```sh
python3 native/macplayer/build.py
MAC_FARM=1 native/macplayer/run.sh
```

La primera compilación enlaza dos veces. La primera biblioteca deja que el propio
IL2CPP lea los metadatos y genere las firmas de llamadas mixtas. La segunda incluye
esas firmas. Los módulos levantados son Steam (API local), baselib, GameAssembly y el ejecutable
para la identidad del proceso. UnityPlayer y Metal corren en el reproductor de Mac.
La tabla de módulos corresponde a la compilación de DAISY de este juego. El caché
en `build/macplayer` depende de esa compilación y de los datos originales.

La prueba usa una copia local de la partida, silencia la salida de audio, activa
el backend local de Steam (sin cliente de Steam) y cierra su proceso al terminar. Sin `MAC_FARM`
se puede probar manualmente durante `SECONDS_LIMIT` segundos (32 por defecto).
Los índices de escena impresos al compilar corresponden a `loaded=` en
`build/macplayer/player.log`. Las métricas usan el contador de Unity y el tiempo
de CPU de todo el proceso (100% equivale a un núcleo). No miden presentación en pantalla.

El modo predeterminado usa la ruta gráfica integrada. Faltan los shaders Metal.
Para probar URP con sus referencias originales en la copia, ejecuta el siguiente comando.

```sh
(cd build/macplayer && "$(cd ../shaders && pwd)/venv/bin/python" ../../native/macplayer/metal.py --urp)
```

Sin los kernels de cómputo, URP falla en `ProbeVolumeUploadData`. Omite `--urp`
para volver a la ruta integrada. Burst: `python3 native/burst/burstlib.py` levanta
`lib_burst_generated.dll` (variante SSE2) a `build/burst/lib_burst_generated.bundle`, que va en
`Contents/PlugIns`. Los jobs corren nativos; las llamadas directas desde código administrado siguen en IL2CPP. La prueba no cubre todos los
callbacks, los tipos de valor pasados por valor ni la estabilidad de sesiones largas.


En la prueba local, el índice 2 (Menu) cambia a 3 (World) después de Enter.
El juego genera 19 campos, pero ambas capturas son magenta uniforme. Para evaluar
otra conversión de shaders, usa la carpeta de datos clonada en
`build/macplayer/UnityPlayer.app/Contents/Resources/Data`. Conserva el
`globalgamemanagers` ajustado y los `Resources/unity default resources` de Mac.

## Actualizar a una versión nueva del juego

Con la versión anterior en `build/game-<id>` y la nueva en `game/` (la app instalada tiene los shaders ya convertidos):

```sh
DAISY_OMIT=unityplayer.dll DAISY_SRC_ONLY=1 native/build.sh      # sin el motor de Windows, que este reproductor no usa
(cd build/macshaders && ../shaders/venv/bin/python -I ../../native/shaders/update.py ../game-<id>/Quadrillion_Carrots_Data \
  "<app instalada>/Contents/Resources/Data" ../../game/Quadrillion_Carrots_Data merged)   # copia los shaders que no cambiaron
python3 native/burst/burstlib.py && python3 native/macplayer/build.py --urp
bash native/macplayer/abi.sh ../tools/methods.py && bash native/tools/drive.sh   # nombres de esta versión; pon el de "Continuar" en drive.m
native/tools/airsync.sh upd && LAB=build/lab/upd native/air.sh --nosync <etiqueta> SCRIPT=update SECONDS_LIMIT=46   # prueba en el Air
native/macplayer/install.sh   # respalda la partida, guarda la app anterior en aside/ e instala; --check compara sin tocar nada
```

Las direcciones que dependen de la versión salen de `native/tools/guestaddr.py` por patrón de bytes. Si no encuentra
exactamente una coincidencia, se detiene. El caché `build/macplayer` se mueve aparte antes de empezar.
El nombre ofuscado de "Continuar" en el menú cambia con cada versión (`MenuScreen::dgp` en 27552034, `ddx` en 27417433):
`native/tools/drive.m` lo usa para cargar la partida en las pruebas. Es el método sin parámetros que llama a
`StartGameAsync` con modo 0 y no hace nada si no hay partida guardada; el que usa modo 1 es "Partida nueva" (`gamedis.py MenuScreen`).
El recolector del juego queda apagado hasta el menú (`gcboot.h`). Sin eso, 27552034 falla al arrancar.
Un shader con los mismos bytes da la misma conversión: 72 de 72 comparados entre 27417433 y 27552034.
