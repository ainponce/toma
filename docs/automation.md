# Automatizar Toma: la línea de comandos y el servidor MCP

Un proyecto de Toma se puede leer, editar y exportar sin abrir la app: desde Terminal con el comando `toma`, o desde un
agente (Claude Code, Claude Desktop o cualquier cliente MCP) con su servidor MCP, `toma mcp`. Los dos usan la misma API
que la app: los mismos comandos que los gestos del editor (cada uno un paso que se deshace con Edición ▸ Deshacer) y el
mismo export (voz limpia, sonoridad, máscaras de la cámara y música, preparados igual).

El formato del paquete, los comandos y los códigos de error están en [`docs/format/README.md`](format/README.md) («La API
y sus errores»); el esquema de los comandos, en
[`docs/format/schema/edit-command.schema.json`](format/schema/edit-command.schema.json).

## Instalar la línea de comandos

Toma lleva el comando adentro, en `Toma.app/Contents/Helpers/toma`. En Ajustes ▸ General, «Instalar la línea de
comandos» crea un enlace a él:

- en `/usr/local/bin/toma`, si esa carpeta existe y se puede escribir sin contraseña;
- si no, en `~/.local/bin/toma` (crea la carpeta). Esa carpeta tiene que estar en el `PATH`: por ejemplo, sumar
  `export PATH="$HOME/.local/bin:$PATH"` a `~/.zshrc`.

Nunca pide una contraseña ni pisa un `toma` ajeno. Si se mueve Toma.app, el enlace queda apuntando a la vieja: volver a
apretar el botón lo arregla. También se puede usar el binario directo, sin instalar nada:
`/Applications/Toma.app/Contents/Helpers/toma --version`.

```sh
toma --version        # 1.0
toma --help           # los subcomandos y los códigos de salida
```

## Los subcomandos

`<proyecto>` es la ruta de un paquete `.toma` (absoluta o desde la carpeta actual).

| Subcomando | Qué hace |
|---|---|
| `toma info <proyecto>` | Describe el proyecto: título, duración, tomas y pistas, la secuencia de clips, marcadores, capítulos, zoom, estilo, cámara, música, transcripción y, si la tiene, la traducción de los subtítulos |
| `toma validate <proyecto>` | Comprueba que abre, las reglas de su documento, sus registros y los archivos que nombra; sale con 1 si no es válido |
| `toma transcript <proyecto>` | El texto que dice la salida; con `--json`, cada palabra con sus tiempos |
| `toma markers <proyecto>` | Los marcadores: su tiempo en la salida, su id y su nombre |
| `toma chapters <proyecto> [--youtube]` | Los capítulos que escribe el export (de los marcadores con nombre); con `--youtube`, como los lista una descripción de YouTube |
| `toma edit <proyecto> '<comando>'` | Aplica un comando JSON, por ejemplo `'{"command":"setAspect","aspect":"9:16"}'` |
| `toma edit <proyecto> --file <archivo>` | Aplica una lista de comandos en orden (`-` lee la entrada estándar); para en el primero que falla y lo hecho antes queda |
| `toma undo <proyecto>`, `toma redo <proyecto>` | Deshace o rehace el último paso, también uno hecho en la app |
| `toma export <proyecto> <salida>` | Exporta como la app (ver abajo); con `--fcpxml`, también los archivos para un editor externo |
| `toma mcp` | El servidor MCP por la entrada y la salida estándar (ver abajo) |
| `toma share <proyecto> [--list \| --delete <id>]` | Sube el video a tu almacenamiento y da el link (ver «Compartir») |
| `toma script set \| hold \| release`, `toma take start \| stop \| status \| wait`, `toma pointer move \| click` | Manejan una toma con Toma abierta: guion, grabación, espera de un pie y puntero (ver «Tomas dirigidas») |

Todos (menos `mcp`) aceptan `--json`: la salida estándar tiene entonces exactamente un documento JSON, el resultado o
`{"error": {"code": "…", "message": "…"}}`. Sin `--json`, un texto para leer; `edit` escribe una línea por comando a
medida que lo guarda.

Lo que el documento escrito tiene y la lectura deja afuera (un archivo de música o de una anotación fuera de `assets/`,
una regla del documento rota, un `edit.json` ilegible, un `edit-log.jsonl` dañado) no pasa en silencio: `validate` lo da
como problema (no válido), `info` y el resultado de `export` lo dicen en `warnings`, `edit` rechaza (`refused`) lo que
Toma abre de solo lectura, y el primer comando que deja aparte un `edit.json` o un registro dañados lo dice en el
`warnings` de su resultado.

**Códigos de salida:** 0 bien; 1 un error; 2 un error de uso (argumentos que no son los del subcomando, o un comando que
no es de la API: `invalidCommand`); 3 el proyecto lo está editando otro proceso que no es Toma (`locked`).

### Con el proyecto abierto en Toma

Si Toma tiene el proyecto abierto en el editor, tiene su `edit.lock`, y `toma` no escribe en el paquete: le pide a la app
que haga el cambio, por su socket de control (`~/Library/Application Support/dev.toma.Toma/control.sock`, solo de tu
usuario). `toma edit`, `toma undo` y `toma redo` (y `apply_commands`, `undo` y `redo` del MCP) se ven al instante en el
editor, como si fueran gestos: Edición ▸ Deshacer los deshace de a uno (cada comando es su propio paso, como sin la
app), y el resultado dice `"via": "app"`. La respuesta llega cuando el cambio ya está en el disco.

- `toma info`, `transcript`, `markers`, `chapters` y `export` le piden antes a la app que guarde lo que muestra, así leen
  y exportan el último cambio.
- Por la app no se hacen `transcribe` ni un `setBackground` con una imagen de afuera del proyecto: dan `notAvailable`
  (hacerlo en Toma, o cerrar ahí el proyecto y volver a correr el comando).
- `translateCaptions` sí se hace por la app: traduce con la traducción de la Mac, igual que sin ella, y queda un solo
  paso que Edición ▸ Deshacer deshace («Deshacer Idioma de los subtítulos»). Ver «Subtítulos en otro idioma».
- Mientras se arrastra algo en el editor (un bloque, un borde, la cámara), un comando no cambia nada y da `refused`
  («…try again in a moment»): volver a correrlo cuando termine el gesto.
- `locked` (código 3) quiere decir que no se hizo nada: el que tiene el `edit.lock` no es Toma (otro `toma`, otra Mac por
  una carpeta compartida), o Toma no tiene ese proyecto abierto para editar. Se puede volver a intentar cuando lo suelte.
- `refused` (código 1) con «Toma did not answer…» quiere decir que Toma está abierta pero no contestó a tiempo (30 s, y 5
  minutos para una lista con `translateCaptions`) o cortó la conexión: el cambio pudo haberse hecho. Antes de repetirlo,
  leer el proyecto (`toma info`, `project_info`): un `cut` repetido corta dos veces.
- Si el que tiene el `edit.lock` no es Toma (otro `toma`, otra Mac por una carpeta compartida), o no hay una Toma que
  conteste, sigue siendo `locked`. Si Toma contesta pero no a tiempo (30 s), es `refused`: puede que igual lo haga, así
  que leer el proyecto (`info`, `project_info`) antes de volver a mandarlo, o se hace dos veces.
- Un proyecto con una toma que se está grabando (o que un cierre inesperado dejó a medio grabar y Toma todavía no
  recuperó) se puede leer, y `info` lo dice en `warnings`, pero editarlo y exportarlo dan `locked` (salida 3): en el disco
  está solo lo grabado hasta ese momento. `list_projects` lo dice en `problem`.

### Tomas dirigidas

Un agente (Claude Code, Playwright, computer use, un script) puede manejar Toma mientras graba: carga el guion en el
teleprompter, arranca la toma, espera a que la voz de quien lee llegue a cada punto del guion y, en cada uno, mueve la app
que se graba. Toma graba la voz, el cursor, los clics y el zoom como si los hiciera una persona. Sirve para cualquier app.
Estos subcomandos y herramientas necesitan **Toma abierta** (hablan con ella por el socket de control); sin la app dan
`notAvailable` («Toma isn't open»), y con una Toma sin esta función, «This Toma doesn't have agent takes. Update Toma.».

| Subcomando | Herramienta MCP | Qué hace |
|---|---|---|
| `toma script set <archivo\|-> [--language <id>]` | `script_set` (`script` o `path`, `language`?) | Carga el guion y prende el teleprompter y «Seguir la voz». Vuelve al instante; avisa (`warning`, en stderr en la CLI) si falta el modelo de voz del idioma |
| `toma script hold` / `release` | `script_hold` / `script_release` | Detiene el teleprompter en la línea donde está (muestra «Un momento…») o lo suelta |
| `toma take start [--area x,y,w,h] [--display n \| --window <id\|app[/título]>] [--no-countdown]` | `take_start` (`area` `{x,y,width,height}`?, `display`?, `window`?, `countdown`?) | Empieza la toma y vuelve cuando ya graba, pasada la cuenta regresiva |
| `toma take stop [--open-editor]` | `take_stop` (`open_editor`?) | Termina la toma y da la ruta del paquete, sola, en la salida estándar (`{"project": …}` en el MCP) |
| `toma take status [--json]` | `take_status` | El estado de la toma y de la voz |
| `toma take wait --cue <nombre> [--timeout <s>]` | `take_wait` (`cue`, `timeout`?) | Espera a que la voz llegue al pie |
| `toma pointer move <x> <y> [--ms n]` | `pointer_move` (`x`, `y`, `ms`?) | Mueve el puntero real |
| `toma pointer click <x> <y>` | `pointer_click` (`x`, `y`) | Hace clic en ese punto |

Ninguna de las herramientas toma un `project`: la toma todavía no tiene paquete, y así no se serializan con las ediciones.
Todos los subcomandos aceptan `--json`.

- **Pies.** En el guion, `[[nombre]]` (letras, números, `.`, `_` y `-`; cada nombre una sola vez) marca un pie: no se
  muestra en el teleprompter y vale como la palabra que le sigue. `[[end]]`, después de la última palabra, se dispara al
  decirla. Un pie «llegó» cuando la voz alcanzó esa palabra, la misma posición que mueve el teleprompter; si ya pasó,
  `take wait` vuelve al instante. Un pie que no existe, o una voz que no sigue el guion, dan un error al instante.
- **Esperar.** `toma take wait` sale con 0 al llegar, y con 1 y `refused` si vence el `--timeout` (180 s por defecto;
  la CLI espera 5 s más que eso). `take_wait` del MCP espera de 1 a 50 s (30 por defecto) porque Claude Desktop corta una
  llamada a los 60 s, y al vencer **no** da un error: devuelve `{"reached": false, "status": …}` para que el agente
  vuelva a llamarla. Al llegar, `{"reached": true, "status": …}`.
- **Hold.** Es solo del teleprompter: no pausa la toma, y la voz sigue escuchando. Se suelta solo al terminar la toma o a
  los 60 s.
- **Fuente.** Sin opciones graba la pantalla principal. `--area` son puntos desde arriba a la izquierda de la pantalla
  principal; con `--display` el área tiene que estar en esa pantalla (1 es la principal), y con `--window` es un error.
  `--window` es un id de ventana o `app/título`. La toma usa el micrófono (la voz) y los ajustes rápidos de la isla; si
  falta el permiso de Grabación de pantalla o del micrófono, no abre ningún pedido del sistema: da `notAvailable` con lo que
  hay que hacer. Mientras dura, el panel del teleprompter deja pasar los clics a la app de abajo.
- **Puntero.** Lo mueve la app, con una curva suave que acelera y frena (la duración sale de la distancia, o se da con
  `--ms`), y el cursor grabado lo ve como de una persona. `pointer click` se mueve primero si hace falta y luego baja y
  sube el botón sin moverse. Es el único lugar donde un agente actúa sobre tu Mac fuera de Toma, así que está **apagado por
  defecto**: se prende en Ajustes ▸ Grabación ▸ «Permitir que agentes muevan el puntero», y además pide el permiso de
  Accesibilidad (la misma fila que «Seguir el teclado»). Sin eso, da `notAvailable`.
- **Idioma de la voz.** La voz sigue el guion en el idioma de `--language` (`en-US`, `es-MX`…); sin él, la CLI lo detecta
  del texto, y en el MCP es el de Subtítulos. Un guion en inglés necesita macOS 26 y un modelo de inglés en la Mac: el
  Dictado en inglés del sistema, o «Descargar el idioma» en Subtítulos. Si falta, `script set` avisa y `take status` dice
  `missingLanguage:en-US`.
- **`take status --json`.** `{"phase", "countdown", "elapsed", "project", "held", "voice": {"following", "language", "word",
  "words", "lastCue", "nextCue", "problem"}}`. `phase` es `idle`, `countingDown`, `starting`, `recording` o `stopping`;
  `word` de `words` son las palabras dichas del guion (sin los pies); `problem` es `null`, o `off`, `needsMacOS26`,
  `missingLanguage:<id>`, `noMicrophone` o `failed`.

Una sesión, con la CLI, que graba una ventana de prueba mientras se lee un guion:

```sh
cat > guion.txt <<'TXT'
[[inicio]] Esto es el panel de ventas. [[filtro]] Con este filtro vemos solo el último mes. [[end]]
TXT
toma script set guion.txt                                  # detecta «es»; los pies no se ven
toma take start --window "Safari/Ventas"                   # vuelve cuando ya graba
toma take wait --cue inicio
toma pointer move 640 220 --ms 700                         # sobre el panel
toma take wait --cue filtro
toma pointer click 912 148                                 # abre el filtro, con el clic grabado
toma take wait --cue end --timeout 60
toma take stop                                             # imprime /Users/ana/Movies/Toma/Ventas.toma
toma edit /Users/ana/Movies/Toma/Ventas.toma '{"command":"addMarker","at":2,"name":"Filtro"}'
```

Lo mismo con el MCP: `script_set` con `{"script": "[[inicio]] Esto es…"}`, `take_start` con `{"window": "Safari/Ventas"}`,
`take_wait` con `{"cue": "inicio"}` (si vuelve `reached: false`, otra vez), `pointer_move` con `{"x": 640, "y": 220, "ms":
700}`, y `take_stop`, que devuelve `{"project": "/Users/ana/Movies/Toma/Ventas.toma"}` para pasarlo como `project` a
`apply_commands` y el resto.

### Subtítulos en otro idioma

Los subtítulos salen de la transcripción, en el idioma hablado. `translateCaptions` los muestra en otro idioma: en el
video, en la pista del editor y en el `.srt`/`.vtt`. La transcripción no cambia, así que se puede seguir cortando por
texto, corrigiendo y volviendo a transcribir. Hay dos modos:

- **Traducidos en la Mac**, con `{"command":"translateCaptions","language":"en"}`. Las frases de lo que queda en la
  secuencia se traducen en un solo lote con la traducción de Apple, que necesita macOS 26.
  - Toma nunca baja un idioma. Si el par no está en la Mac, da `notAvailable` y dice dónde bajarlo (Ajustes del
    Sistema ▸ General ▸ Idioma y región ▸ Idiomas de traducción).
  - Antes de macOS 26, o si la Mac no traduce ese par, también da `notAvailable`.
- **Con la traducción del guion**, con `script`: una lista de párrafos `{"said": "…", "caption": "…"}`.
  - `said` es lo que se dice, en el idioma de la transcripción, y puede llevar los pies `[[nombre]]` del guion, que no
    cuentan. `caption` es su subtítulo, en `language`.
  - Toma busca cada párrafo en lo dicho y muestra su `caption` mientras suena. Si `said` y `caption` tienen la misma
    cantidad de oraciones, cada oración del subtítulo va con la suya.
  - Un salto de línea en `caption` empieza un subtítulo nuevo, y cuenta como final de oración.
  - Un párrafo salteado no corre los tiempos de los demás, y lo improvisado (3 palabras seguidas o más) se traduce en la
    Mac. Si el par no está en la Mac, eso queda sin subtítulo y el resultado lo avisa.
  - Los tropiezos al leer son del párrafo: un arranque en falso («Con este filtro… con este filtro vemos…») o una
    oración leída dos veces, al principio o al final, no se traducen, y el subtítulo del párrafo los cubre. Lo improvisado
    después de un párrafo se traduce entero, aunque repita sus últimas palabras.
  - Un párrafo de dos palabras o más necesita que se oigan al menos dos: un «y» suelto no lo encuentra.
  - Un guion que cubre todo lo dicho no usa la traducción de la Mac. Un `caption` vacío no da subtítulo, a propósito.

Lo que conviene saber:

- **Avisos.** El resultado trae `warnings`, en inglés:
  - uno por cada párrafo que no se oyó, contados desde 1, con sus primeras palabras:
    `paragraph 7 was not heard: "Ahora vamos a ver el reporte…"`;
  - cuántas palabras de fuera del guion se tradujeron en la Mac, o quedaron sin subtítulo y por qué;
  - un `caption` de más de 2000 caracteres, que se recorta.
- **Errores.**
  - Sin transcripción, `refused`.
  - Un `language` vacío o del idioma de la transcripción (`es-AR` en una transcripción `es-MX`), `invalidCommand`.
  - Un `script` vacío, de más de 2000 párrafos o con un `said` vacío, `invalidCommand`.
  - Un guion y una transcripción demasiado largos para alinear, `outOfRange`.
  - Si no saldría ningún subtítulo, `refused`, o `notAvailable` cuando la razón es que la Mac no traduce lo dicho.
- **Después.** `translateCaptions` reemplaza la traducción que haya, y con el mismo resultado responde `changed: false`.
  - Los cortes, las pausas acortadas y las velocidades que vengan después mueven cada subtítulo con su frase.
  - Si se corta más de la mitad de lo dicho en una frase o un párrafo (de sus palabras), su subtítulo desaparece.
    Acortar las pausas o cortar los silencios de adentro no lo oculta. Si se corta menos, se sigue mostrando entero: para
    que coincida, volver a traducir después de editar.
  - `removeCaptionTranslation` vuelve al idioma hablado.
  - Poner, cambiar y sacar la traducción se deshace de a un paso («Idioma de los subtítulos»).
- **Lo que se lee.** `toma info` (y `project_info`) dice `captions.translation`: el idioma, el de la transcripción, la
  cantidad de segmentos y cuántos vienen del guion. `toma transcript` sigue en el idioma hablado.
- **Por la app.** Con el proyecto abierto en Toma, la app lo hace con la traducción de la Mac, igual que sin ella.

Un ejemplo: un recorrido que un agente graba en español, con subtítulos en inglés que trae el guion.

- El guion se carga con `--language es-MX`, y se transcribe en `es-MX`: para el español de América, es el modelo de
  voz que tiene la Mac.
- `transcribe` también acepta `es-AR` o `es-419`, y los lleva a `es-MX`, como la app; antes iban a `es-ES`. Sin
  `--language`, `toma script set` detecta el idioma del texto y, si es el de la Mac, usa su región (`es` en una Mac en
  `es-AR` da `es-AR`).
- Después de `take stop`, el agente manda un lote con un marcador por cada pie (13 en este recorrido), la transcripción,
  la traducción del guion y las pausas acortadas.

```sh
toma script set guion.txt --language es-MX
toma take start --window "Safari/Ventas"
# … take wait y pointer en cada pie …
toma take stop                                             # imprime /Users/ana/Movies/Toma/Ventas.toma
toma edit /Users/ana/Movies/Toma/Ventas.toma --file lote.json
```

`lote.json`:

```json
[
  {"command": "addMarker", "at": 0.8, "name": "Inicio"},
  {"command": "addMarker", "at": 6.2, "name": "Panel"},
  {"command": "addMarker", "at": 12.5, "name": "Filtro"},
  {"command": "addMarker", "at": 18.1, "name": "Pedidos"},
  {"command": "addMarker", "at": 24.9, "name": "Detalle"},
  {"command": "addMarker", "at": 31.4, "name": "Cliente"},
  {"command": "addMarker", "at": 37.0, "name": "Mapa"},
  {"command": "addMarker", "at": 43.6, "name": "Reportes"},
  {"command": "addMarker", "at": 50.2, "name": "Exportar"},
  {"command": "addMarker", "at": 56.7, "name": "Ajustes"},
  {"command": "addMarker", "at": 62.3, "name": "Usuarios"},
  {"command": "addMarker", "at": 68.8, "name": "Ayuda"},
  {"command": "addMarker", "at": 74.1, "name": "Cierre"},
  {"command": "transcribe", "language": "es-MX"},
  {"command": "translateCaptions", "language": "en", "script": [
    {"said": "[[inicio]] Este es el panel de ventas.", "caption": "This is the sales panel."},
    {"said": "[[filtro]] Con este filtro vemos solo el último mes. Y acá, los pedidos.",
     "caption": "With this filter we only see last month. And here, the orders."}
  ]},
  {"command": "shortenPauses", "longerThan": 1.2}
]
```

- Las marcas van primero, porque sus tiempos son los de la grabación, antes de acortar nada.
- El `script` es el mismo texto del guion, partido en párrafos (acá se ven solo los dos primeros).
- `shortenPauses` va al final, y los subtítulos se mueven con sus frases.
- Si el lote para en `translateCaptions` (por ejemplo, con `notAvailable`), lo de antes queda hecho. Se puede volver a
  mandar desde ahí.
- Toma tiene que estar abierta para la toma, pero sin el proyecto abierto en el editor (`take stop` sin
  `--open-editor`): por la app, `transcribe` da `notAvailable`.

### Exportar

```sh
toma export Demo.toma ~/Desktop/demo                       # ~/Desktop/demo.mp4, H.264 1080p
toma export Demo.toma demo.mov --codec prores4444         # fondo transparente
toma export Demo.toma demo.gif --gif --size 640 --fps 15  # un GIF animado
toma export Demo.toma ~/Desktop/demo --fcpxml             # demo.mp4, demo.fcpxml y demo.toma-metadata.json
```

- `--codec`: `h264` (por defecto) y `hevc` escriben un `.mp4`; `prores422`, `prores422hq`, `prores4444` y
  `hevc-alpha` un `.mov` (los dos últimos con el fondo transparente).
- `--size`: el lado corto de un video (720, 1080, 1440 o 2160; 1080 por defecto) o el lado largo de un GIF (480, 640,
  800, 1080, 1280 o 1920; 800 por defecto).
- `--fps`: el del proyecto por defecto (24, 25, 30, 50 o 60); para un GIF, 10, 15, 20, 25 o 30 (15 por defecto).
- `--quality`: `standard` o `high`.
- `--fcpxml`: junto al video escribe `<nombre>.fcpxml` (FCPXML 1.11, para Final Cut Pro o DaVinci Resolve: el video como
  un solo clip, un `chapter-marker` por marcador, los clics y los bloques de zoom como marcadores) y
  `<nombre>.toma-metadata.json` (`metadata-1`, para After Effects, Motion o un script: el cursor en cada cuadro, los
  clics, la cámara del zoom, los marcadores y los cortes, en píxeles y cuadros del video). No va con `--gif`. Si ya hay
  archivos con esos nombres, el export se rechaza sin escribir nada, salvo con `--replace`.

Sin extensión se agrega la del formato; otra extensión es un error de uso. Un export nunca escribe dentro de un `.toma`;
un archivo que ya está en la salida se reemplaza cuando el nuevo está entero. El progreso sale por la salida de errores
como `progress: N %`, y ⌃C corta el export sin dejar archivo.

## El servidor MCP

`toma mcp` habla [MCP](https://modelcontextprotocol.io) (versión del protocolo `2025-06-18`) por la entrada y la salida
estándar: JSON-RPC 2.0, un mensaje por línea. La salida estándar lleva solo esos mensajes; cualquier otra cosa va a la
salida de errores. Cuando se cierra su entrada, termina lo que está haciendo (responde cada llamada y espera los exports
en segundo plano) y sale con 0. Con SIGTERM (o ⌃C) sale enseguida: cancela lo que está haciendo, y un export a medio hacer
no deja archivo. No abre ningún puerto ni usa la red.

### Conectarlo a Claude Code

```sh
claude mcp add toma -- toma mcp
```

Con `--scope user` queda para todos los proyectos de Claude Code, no solo para la carpeta actual. Si `toma` no está en
el `PATH`, se le da la ruta entera: `claude mcp add toma -- /Applications/Toma.app/Contents/Helpers/toma mcp`. Dentro de
Claude Code, `/mcp` muestra si está conectado y sus herramientas.

### Conectarlo a Claude Desktop

En Claude Desktop, Ajustes ▸ Desarrollador ▸ Editar configuración abre
`~/Library/Application Support/Claude/claude_desktop_config.json`. Sumar el servidor:

```json
{
  "mcpServers": {
    "toma": {
      "command": "/usr/local/bin/toma",
      "args": ["mcp"]
    }
  }
}
```

y reiniciar Claude Desktop. Claude Desktop no lee el `PATH` de la terminal: `command` va con la ruta absoluta (con
`~/.local/bin`, `/Users/<usuario>/.local/bin/toma`; sin instalar, `/Applications/Toma.app/Contents/Helpers/toma`).
La carpeta de trabajo del servidor no es la de ningún proyecto: las rutas que se le pasan a las herramientas van
absolutas (o con `~`).

**El límite de 60 segundos.** Claude Desktop da por perdida una llamada que tarda más de 60 s: la cancela
(`notifications/cancelled`, «Request timed out») y el servidor para lo que estaba haciendo. Un export de más de un minuto
o dos de video tarda más que eso, así que desde Claude Desktop se exporta en segundo plano: `export_video` con
`background: true` responde enseguida con un `jobId`, y `export_status {jobId}` dice cómo va (el modelo lo consulta cada
tanto hasta que diga `done` o `failed`). La descripción de la herramienta ya se lo pide al modelo. Claude Code espera mucho
más (se cambia con la variable `MCP_TOOL_TIMEOUT`), pero el segundo plano también sirve ahí.

### Otros clientes

Cualquier cliente MCP por stdio: el comando es `toma` y el argumento `mcp`. El servidor responde `initialize` (siempre con
la versión `2025-06-18`), `ping`, `tools/list` y `tools/call`, y recibe las notificaciones `notifications/initialized` y
`notifications/cancelled`. Responde aunque no haya llegado `initialize`. Un arreglo de mensajes (un lote) es un error
`-32600`; una herramienta que no existe, `-32602`; un método que no existe, `-32601`; una línea que no es JSON, `-32700`
con `id: null`.

### Las herramientas

| Herramienta | Argumentos | Qué hace |
|---|---|---|
| `list_projects` | `folder`? | Los proyectos de la biblioteca (`~/Movies/Toma`) o de esa carpeta, hasta 4 niveles: ruta, nombre, duración, versión del documento, última modificación, o el problema que no lo deja abrir. Solo lee |
| `project_info` | `project` | Lo que dice `toma info --json`. Solo lee |
| `get_transcript` | `project`, `from`?, `to`?, `words`? | La transcripción por partes: idioma, duración de la salida y las frases (o las palabras entre dos pausas) con su comienzo y su fin en segundos de la salida; con `words: true`, cada palabra con sus tiempos. Sin transcripción, `refused`. Solo lee |
| `get_markers` | `project` | Los marcadores, los capítulos y los capítulos como los lista YouTube. Solo lee |
| `apply_commands` | `project`, `commands` | Los comandos de la API, en orden, cada uno su paso; para en el primero que falla |
| `undo`, `redo` | `project` | Deshace o rehace el último paso del proyecto |
| `export_video` | `project`, `output`, `codec`?, `size`?, `fps`?, `quality`?, `gif`?, `background`? | Exporta como `toma export`; con `background: true`, responde enseguida con un `jobId` y exporta en segundo plano |
| `export_fcpxml` | `project`, `output`, `codec`?, `size`?, `fps`?, `quality`?, `replace`?, `background`? | Exporta como `toma export --fcpxml`: el video y, junto a él, el `.fcpxml` y el `.toma-metadata.json`; el resultado trae las tres rutas (`path`, `fcpxml`, `metadata`); `background: true` como en `export_video` |
| `export_status` | `jobId`? | Cómo va un export en segundo plano: `running` con `progress` de 0 a 1, `done` con `result` (ruta, duración, tamaño, capítulos) o `failed` con `error`; sin `jobId`, todos los de este servidor. Solo lee |
| `share` | `project`, `list`? | Sube el video al almacenamiento de Ajustes ▸ Compartir y devuelve el link; con `list: true`, lista los links del proyecto. Nunca borra (ver «Compartir») |
| `script_set` | `script` o `path`, `language`? | Carga el guion del teleprompter (con sus pies `[[nombre]]`). Ver «Tomas dirigidas» |
| `script_hold`, `script_release` | — | Detiene el teleprompter en su línea, o lo suelta |
| `take_start` | `area`? (`x`, `y`, `width`, `height`), `display`?, `window`?, `countdown`? | Empieza la toma; responde con su estado cuando ya graba |
| `take_stop` | `open_editor`? | Termina la toma y devuelve `{"project": …}`, el paquete |
| `take_status` | — | La fase, el tiempo, el paquete, el hold y la voz. Solo lee |
| `take_wait` | `cue`, `timeout`? (1 a 50, 30 por defecto) | Espera a que la voz llegue al pie. Devuelve `{"reached": true, "status": …}`, o al vencer, sin error, `{"reached": false, "status": …}` |
| `pointer_move` | `x`, `y`, `ms`? | Mueve el puntero real (pide el ajuste «Permitir que agentes muevan el puntero» y Accesibilidad) |
| `pointer_click` | `x`, `y` | Hace clic en ese punto, con las mismas condiciones |

- **Resultados.** Cada resultado trae el JSON en `structuredContent` y el mismo JSON como texto en `content`. Las
  herramientas que solo leen llevan `readOnlyHint: true`.
- **Errores.** Lo que una herramienta rechaza vuelve como resultado con `isError: true` y
  `{"error": {"code": "…", "message": "…"}}`, con los códigos estables de la API (`notAProject`, `locked`,
  `invalidCommand`, `outOfRange`, `refused`…). Un argumento que la herramienta no toma, uno que falta o uno de otro tipo es
  `invalidCommand`. `apply_commands` con un comando que falla devuelve, con `isError: true`, los resultados de los que
  corrieron (`results`), el que falló (`failedIndex`, desde 0) y su `error`; un comando que no es de la API hace que no
  corra ninguno.
- **Tiempos.** En segundos de la salida tal como se reproduce cuando corre el comando: después de un `cut`, el resto se
  corre. Para encontrarlos sirven `project_info`, `get_transcript` (cada frase, o cada palabra con `words: true`, con su
  `start` y `end`) y `get_markers`.
- **La transcripción, por partes.** Claude Code avisa cuando el resultado de una herramienta pasa los 10.000 tokens y lo
  corta en 25.000 (se cambia con `MAX_MCP_OUTPUT_TOKENS`); la transcripción de unos minutos con cada palabra lo pasaría.
  Por eso `get_transcript` da partes de unos 7.000 tokens: `from` y `to` (segundos de la salida) piden una parte, `duration`
  es lo que dura toda la salida, y si una parte se llena antes de `to`, `nextFrom` dice desde dónde pedir la siguiente.
  Una frase o una palabra está en la parte si suena en ella. Las palabras que las ediciones cortaron no salen.
- **Progreso.** Un `export_video` o un `export_fcpxml` puede tardar minutos. Si la llamada trae `_meta.progressToken`, el
  servidor manda `notifications/progress` con ese token, `progress` de 0 a 1 (sube con cada aviso) y `total: 1`, y ninguno
  después de la respuesta ni después de cancelarla. `notifications/cancelled` con el `requestId` de la llamada la cancela: el export para,
  no queda archivo y no hay respuesta. Con `background: true` no hay avisos: el progreso lo da `export_status`.
- **Exports en segundo plano.** Viven lo que vive el servidor: al cerrarse su entrada, el servidor los espera; con SIGTERM,
  los cancela (sin dejar archivo). Un `jobId` es de un servidor: otro `toma mcp` no lo conoce.
- **Rutas.** `project` es un paquete `.toma` con su `manifest.json`; ni el paquete ni el manifiesto pueden ser enlaces, y
  una ruta con `..` se rechaza (`notAProject`). `output` nunca puede caer dentro de un paquete (`refused`). Las rutas
  relativas son desde la carpeta de trabajo del servidor; `~` es la carpeta personal.
- **Un proyecto a la vez.** Las llamadas corren a la vez, pero las de un mismo paquete (aunque lleguen por rutas
  distintas) esperan su turno, en el orden en que llegaron. Ninguna deja el proyecto abierto entre llamadas: lo abre, hace
  lo suyo y lo cierra. Un export ocupa el proyecto solo mientras lo lee: después, las llamadas que siguen (leer, editar)
  corren mientras exporta, y el export es del proyecto como estaba al pedirlo. Dos exports al mismo archivo, aunque sean de
  proyectos distintos, van de a uno.
- **La app.** Si Toma tiene el proyecto abierto, tiene su `edit.lock`: `apply_commands`, `undo` y `redo` se los pide a
  la app, que los hace en su editor (se ven al instante, se deshacen con Edición ▸ Deshacer y el resultado dice
  `"via": "app"`), y leer y exportar le piden antes que guarde lo que muestra (ver «Con el proyecto abierto en Toma»).
  `transcribe` y una imagen de afuera para el fondo dan `notAvailable` por ese camino (`translateCaptions` sí lo hace la
  app), y un comando mientras se arrastra algo en el editor, `refused`. Si el `edit.lock` lo tiene otro proceso, `locked` (no se hizo nada); si Toma no contesta,
  `refused` (pudo haberse hecho: leer el proyecto antes de repetirlo).

### Sesión de ejemplo: Claude Code

Con el servidor agregado, en Claude Code:

> **Yo:** listá mis proyectos de Toma
>
> *Claude llama a `list_projects` sin argumentos:*
> `{"folder": "/Users/ana/Movies/Toma", "projects": [{"name": "Lanzamiento", "path": "/Users/ana/Movies/Toma/Lanzamiento.toma", "duration": 42.6, "documentVersion": 5, …}, …]}`
>
> **Claude:** Tenés 3 proyectos: «Lanzamiento» (42,6 s), …
>
> **Yo:** en Lanzamiento, cortá del segundo 2 al 4 y agregá un marcador «Demo» donde empieza el corte
>
> *Claude llama a `apply_commands`:*
> `{"project": "/Users/ana/Movies/Toma/Lanzamiento.toma", "commands": [{"command": "cut", "from": 2, "to": 4}, {"command": "addMarker", "at": 2, "name": "Demo"}]}`
> *y recibe los dos pasos:*
> `{"results": [{"command": "cut", "changed": true, "label": "delete", "duration": 40.6, …}, {"command": "addMarker", "changed": true, "created": "m-3f9a0c1e", "label": "marker.add", "duration": 40.6, …}]}`
>
> **Yo:** exportalo a MP4 en el Escritorio
>
> *Claude llama a `export_video` con `{"project": "…/Lanzamiento.toma", "output": "~/Desktop/Lanzamiento.mp4"}`; el
> resultado:*
> `{"path": "/Users/ana/Desktop/Lanzamiento.mp4", "format": "mp4", "codec": "h264", "width": 1920, "height": 1080, "duration": 40.6, "chapters": 2, …}`

Al abrir el proyecto en Toma se ven el corte y el marcador, y Edición ▸ Deshacer los deshace uno por uno. El video tiene
el capítulo «Demo», y antes uno de introducción («Introducción» si la transcripción está en español, «Intro» si no).

### Sesión de ejemplo: JSON-RPC a mano

Lo que pasa por la entrada (→) y la salida (←) de `toma mcp`, una línea por mensaje (acortadas con `…`):

```text
→ {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"demo","version":"1"}}}
← {"id":1,"jsonrpc":"2.0","result":{"capabilities":{"tools":{"listChanged":false}},"instructions":"Toma's screen recordings are .toma packages. …","protocolVersion":"2025-06-18","serverInfo":{"name":"toma","title":"Toma","version":"1.0"}}}
→ {"jsonrpc":"2.0","method":"notifications/initialized"}
→ {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"apply_commands","arguments":{"project":"/tmp/Demo.toma","commands":[{"command":"setTitle","title":"Prueba"},{"command":"cut","from":4,"to":3}]}}}
← {"id":2,"jsonrpc":"2.0","result":{"content":[{"text":"{\"error\":{\"code\":\"outOfRange\",…},\"failedIndex\":1,\"results\":[…]}","type":"text"}],"isError":true,"structuredContent":{"error":{"code":"outOfRange","message":"cut: from has to be before to"},"failedIndex":1,"results":[{"changed":true,"command":"setTitle",…}]}}}
→ {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"export_video","arguments":{"project":"/tmp/Demo.toma","output":"/tmp/demo.mp4","size":720},"_meta":{"progressToken":"e1"}}}
← {"jsonrpc":"2.0","method":"notifications/progress","params":{"progress":0,"progressToken":"e1","total":1}}
← {"jsonrpc":"2.0","method":"notifications/progress","params":{"progress":0.01,"progressToken":"e1","total":1}}
← …
← {"id":3,"jsonrpc":"2.0","result":{"content":[…],"isError":false,"structuredContent":{"bytes":412977,"chapters":0,"codec":"h264","duration":10,"format":"mp4","framesPerSecond":30,"height":720,"path":"/tmp/demo.mp4","warnings":[],"width":1280}}}
```

Para probarlo a mano:
`printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_projects","arguments":{}}}' | toma mcp`
(al cerrarse la entrada, el servidor responde lo que le pidieron y termina).

## Variables de entorno

`toma` y `toma mcp` usan las mismas carpetas que la app: las cachés de análisis, la música, los estilos guardados, la
biblioteca y el socket de control. Para pruebas (o para usuarios avanzados), cada una se cambia con su variable:

| Variable | Por defecto |
|---|---|
| `TOMA_CACHES_ROOT` | Las cachés de análisis de los proyectos, `~/Library/Caches/dev.toma.Toma/Projects` |
| `TOMA_MUSIC_ROOT` | La caché de la biblioteca de música, `~/Library/Caches/dev.toma.Toma/Music` |
| `TOMA_STYLES` | Los estilos guardados en la app, `~/Library/Application Support/Toma/Styles` |
| `TOMA_PROJECTS_FOLDER` | La biblioteca, `~/Movies/Toma` (lo que lista `list_projects` sin carpeta) |
| `TOMA_CONTROL_SOCKET` | `~/Library/Application Support/dev.toma.Toma/control.sock` |

Con Claude Code: `claude mcp add toma -e TOMA_PROJECTS_FOLDER=/ruta/a/proyectos -- toma mcp`. En Claude Desktop, una clave
`"env": {"TOMA_PROJECTS_FOLDER": "/ruta/a/proyectos"}` junto a `command` y `args`.

## Compartir

`toma share` sube el video de un proyecto a **tu** almacenamiento compatible con S3 (R2, S3, B2 o MinIO) y escribe el
link a una página con el video. Usa lo que dejaste en Toma ▸ Ajustes ▸ Compartir (servicio, endpoint, bucket, prefijo,
Access Key ID, URL pública y vencimiento) y la calidad de Ajustes ▸ Exportación; la clave secreta se lee del Llavero. Sin
Compartir configurado dice «Share is not set up: open Toma ▸ Settings ▸ Share.» (`notAvailable`) y no exporta ni sube nada.

```sh
toma share Demo.toma                 # exporta H.264 1080p, sube y escribe el link
toma share Demo.toma --json          # {"id","url","public","expiresAt","bytes","createdAt"}
toma share Demo.toma --list          # los links del proyecto (no se conecta a nada)
toma share Demo.toma --delete k3m7q2x4za   # lo borra del almacenamiento y del proyecto
```

- **El Llavero.** La primera vez, macOS pregunta si `toma` puede leer la clave del Llavero: «Permitir siempre» y no vuelve a
  preguntar. La clave nunca sale por la salida, un registro ni un error.
- **El link.** Sale por la salida estándar y debajo «Public link.» o «Link expires <fecha local>.». El progreso sale por la
  salida de errores como `progress: N %`; ⌃C cancela y borra lo que se alcanzó a subir.
- **`--list`** da una línea por link (`id`, link, vencimiento); con `--json`, un arreglo con los mismos campos que arriba.
  **`--delete <id>`** (diez letras y dígitos base 32) borra los tres objetos del almacenamiento y la fila de `shares.json`;
  un id que el proyecto no tiene es un error, y un link de otro almacenamiento que el de Ajustes no se borra.
- **Códigos.** 0 bien; 1 un error; 2 uso (`--list` con `--delete`, un id que no es uno). Sin configurar o sin la clave,
  `notAvailable`; credenciales o bucket rechazados, `refused`; la red o el almacenamiento fallan, o el link no se pudo
  guardar en `shares.json` (lo subido se borra), `uploadFailed`; el export falla, `exportFailed`.
- Lo único que escribe en el paquete es `shares.json`. Con el proyecto abierto en la app funciona igual: lee lo que hay en disco.

**La herramienta MCP `share`** (`project`, `list`?) hace lo mismo que `toma share` y devuelve el mismo JSON (con
`list: true`, `{"shares": [...]}`); con `progressToken` manda `notifications/progress`, y cancelarla borra lo subido. No
borra links: eso queda en tus manos (el editor o `toma share --delete`). Sus errores son los de arriba, con `isError: true`.
## IA local: capítulos, título y resumen

`toma ai` y la herramienta `suggest_chapters` le piden al modelo del Mac (Apple Intelligence, macOS 26 o más; nada sale
del equipo) una propuesta a partir de la transcripción. **Solo proponen**: no tocan el proyecto. El resultado trae los
comandos listos (`addMarker`, `setTitle`, `setSummary`) para que quien los revisó los aplique con `toma edit --file` o
`apply_commands`.

| Subcomando | Qué propone |
|---|---|
| `toma ai chapters <proyecto> [--transcribe]` | Capítulos de 30 s en adelante, con título corto (hasta 40 caracteres) en el idioma de la transcripción, uno por línea con su tiempo |
| `toma ai title <proyecto> [--transcribe] [--variation N]` | Un título de hasta 70 caracteres; `--variation` 1, 2… da otros |
| `toma ai summary <proyecto> [--transcribe] [--variation N]` | Un resumen de 2 a 4 frases |

- **Transcripción.** Hace falta una. Sin ella, el error dice cómo hacerla; `--transcribe` la hace primero (edita el
  proyecto, en un paso que se deshace: con el proyecto abierto en Toma, sale con 3, `locked`).
- **Sin el modelo.** Sin Apple Intelligence, antes de macOS 26 o con un idioma que el modelo no escribe, sale con 1 y el
  código `notAvailable`, con el motivo («Apple Intelligence is not turned on», «the on-device model requires macOS 26»…).
  Lo mismo para un video de menos de un minuto (`too short for chapters`).
- **Tiempo.** Los capítulos de un video de 20 minutos tardan unos 30 segundos; el progreso va a la salida de errores
  (`progress: part 2 of 3`).

```
$ toma ai chapters ~/Movies/Toma/Tutorial.toma
00:00 Introducción
02:14 Instalar el paquete
05:40 Configurar el editor

$ toma ai chapters ~/Movies/Toma/Tutorial.toma --json > capitulos.json
$ python3 -c 'import json; print(json.dumps(json.load(open("capitulos.json"))["commands"]))' > comandos.json
$ toma edit ~/Movies/Toma/Tutorial.toma --file comandos.json
```

Con `--json`, `toma ai chapters` da `{"language", "chapters": [{"at", "time", "title"}], "skippedParts", "commands"}`
(`at` en segundos de la salida; `commands`, un `addMarker` por capítulo) y `title` y `summary` dan
`{"kind", "text", "command"}` con `setTitle` o `setSummary`.

**Desde un agente (MCP).** `suggest_chapters{project}` devuelve el mismo informe de capítulos (solo lee, y manda
`notifications/progress` por parte si la llamada trae `progressToken`). Un error vuelve con `isError: true` y su código,
`notAvailable` si falta el modelo o la transcripción. El agente muestra los capítulos y, con el visto bueno, manda los
`commands` a `apply_commands`:

```
→ tools/call suggest_chapters {"project": "~/Movies/Toma/Tutorial.toma"}
← {"chapters": [{"at": 0, "time": "0:00", "title": "Introducción"}, {"at": 134, "time": "2:14", "title": "Instalar el paquete"}],
   "commands": [{"command": "addMarker", "at": 0, "name": "Introducción"}, {"command": "addMarker", "at": 134, "name": "Instalar el paquete"}], …}
→ tools/call apply_commands {"project": "~/Movies/Toma/Tutorial.toma", "commands": [← los "commands" de arriba]}
```
