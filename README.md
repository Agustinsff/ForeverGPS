# ForeverGPS

Addon para **WoW: Forever** que calcula tu posición dentro de las mazmorras, donde el juego no la da,
y la muestra en el mapa de [ForeverDungeonRoutes](https://www.curseforge.com/wow/addons/forever-dungeon-routes).

## Instalación

1. Descargá este repositorio (botón **Code → Download ZIP**) y descomprimilo.
2. Copiá la carpeta `ForeverGPS` a `World of Warcraft\_forever_\Interface\AddOns\`.
3. Instalá también **ForeverDungeonRoutes**: ForeverGPS calcula la posición y ese addon dibuja el mapa.
4. Entrá al juego y activá **ForeverGPS** en la lista de addons.

No hay nada que configurar: se prende solo al entrar a una mazmorra o banda y se apaga al salir.

## Comandos

| Comando | Qué hace |
|---|---|
| `/fgps` | Muestra el estado y la distancia a cada ancla |
| `/fgps badge` | Muestra u oculta un cartelito con el estado (oculto por defecto) |
| `/fgps on` / `/fgps off` | Prende o apaga el localizador |
| `/fgps log` | Graba una posición por segundo; se guarda al hacer `/reload` |

## Cómo funciona

Dentro de las instancias el juego no entrega la posición ni la orientación del jugador. Lo que sí
entrega es la distancia que marca la flecha de navegación hacia el punto que estés siguiendo.

1. El addon sigue un punto de vuelo tras otro (7 en rotación) y anota la distancia a cada uno.
2. Con esas distancias busca el único punto (x, y, z) que las cumple todas: trilateración por
   mínimos cuadrados, como un GPS.
3. De cómo cambian las distancias saca la velocidad y hacia dónde caminás.
4. Le pasa la posición al mapa de ForeverDungeonRoutes.

En las pruebas dentro de Ragefire Chasm el error medio del cálculo fue de unas 1,5 yardas.

## Limitaciones

- **La flecha indica hacia dónde caminás, no hacia dónde mirás.** Si girás en el lugar no gira.
- **Usa tu flecha de navegación** mientras estás en la mazmorra. Al salir devuelve lo que estabas
  siguiendo (misión o punto de ruta).
- **No lo uses junto con DungeonNav**: los dos usan la flecha de navegación y se pisan.
- **Puede dejar de funcionar con un parche.** Depende de que `C_Navigation.GetDistance` siga
  disponible dentro de instancias.
- El comportamiento en combate todavía no está probado.

Si a los 20 segundos de entrar a una mazmorra no consigue posición, el addon avisa en el chat:
es la señal de que un parche del juego lo rompió.

## Contenido del repositorio

- `ForeverGPS/` — el addon.
- `ForeverGPS_Diag/` — addon opcional de diagnóstico (`/fgpsdiag`): muestra qué funciones de
  posición y distancia responden en tu cliente. No hace falta para jugar.
- `tools/gen_anchors.py` — genera `ForeverGPS/Anchors.lua` (coordenadas de los puntos de vuelo) a
  partir de los datos de Guidelime instalados.
- `tools/simulate.py` — ejecuta el localizador fuera del juego con un recorrido simulado, para
  probar cambios en el cálculo. Necesita Python y el paquete `lupa`.

## Créditos

- La idea de medir distancias a puntos de vuelo con la flecha de navegación es de
  [Stiven](https://x.com/Stiven_SRB), autor de DungeonNav. El código de ForeverGPS es propio.
- Las coordenadas de los puntos de vuelo salen de la base de datos de
  [Guidelime](https://github.com/max-ri/Guidelime).
