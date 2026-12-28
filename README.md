# Héctor Apunta Domino RD

Pizarra oficial para anotar partidas de dominó dominicano (2 y 4 jugadores), con reglas callejeras e historia.

App web instalable (PWA). Abre el enlace en Chrome (Android) o Safari (iPhone) y elige "Instalar app" o "Agregar a inicio".

## Mesa Online

Botón **🎮 Mesa Online** en el encabezado. Arriba a la derecha: 🌐 Sala Online, libro (Reglas e Historia) y rueda (Configuración).

- **Estilo de juego de celular:** mesa verde, fichas blancas con puntos, barra superior blanca, fichas en forma de serpiente que se achican solas para caber (todos los celulares ven la misma figura), fichas del rival boca abajo y las tuyas en gris cuando no se pueden jugar. En Configuración se cambia el fondo de mesa y el estilo de fichas (Blancas, Negras, Marfil).
- **Practicar solo (sin internet):** fondos de mesa (Colmado, Paño Verde, Orgullo Patrio, Nocturno), configuración (meta 100/150/200, pase corrido, capicúa) y 7 fichas para jugar con la regla del 6-6 y la capicúa.
- **Jugar con amigos (🌐 Sala Online):** crea una mesa de **parejas (4)** o **cara a cara (2)**, comparte el código `RD-XXXX` o el enlace por WhatsApp y juega. El servidor reparte, valida turnos, fichas y lados, y cuenta los puntos (pegada, trancue, regla de los 30 al salir, capicúa +30, zapatera, meta). Si recargas o se te cierra la página, vuelves a tu mesa con tus mismas fichas.

### Cómo está protegido

- Cada celular genera un código secreto al azar (se queda en ese celular; en el servidor solo se guarda su huella). No hay cuentas ni contraseñas.
- Las tablas están cerradas: **nadie puede leerlas ni escribirlas directamente**. Todo pasa por funciones del servidor (`dom_crear`, `dom_unirse`, `dom_estado`, `dom_jugar`, `dom_pasar`, `dom_siguiente`, `dom_nueva_partida`, `dom_salir`) que validan cada jugada.
- Cada jugador recibe **solo sus fichas**; de los demás solo ve cuántas les quedan. Las manos se muestran cuando termina la mano.
- Límites contra abusos (salas por celular y por hora, intentos de código) y las mesas se borran solas después de un día sin uso.
- Usa su **propio proyecto de Supabase** (`hector-domino-rd`), aparte del gimnasio. El esquema completo está en `supabase/esquema.sql`.

> Nota: los proyectos gratuitos de Supabase se pausan si pasan varios días sin uso; si la Sala Online dice que no hay conexión, entra al panel de Supabase y toca "Restore project".
