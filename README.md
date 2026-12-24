# Tanatl para iPhone

Tus servidores SSH en el iPhone, dentro de una bóveda que se abre con Face ID. Es la versión para iPhone de [Tanatl para Android y TV](https://github.com/DavidGC026/tanatl-android) y lee los mismos respaldos.

**0.2.1** · Requiere iOS 17 o posterior.

## Qué hace

- **Conectar una PC** que tenga Tanatl con solo leer un código. No hay que copiar llaves ni escribir direcciones.
- **Servidores** con contraseña o llave, grupos y un comando que se escribe al conectar.
- **Terminal** con pestañas, teclas Esc, Tab, Ctrl, Alt y flechas, y colores y programas de pantalla completa.
- **Sesión persistente.** Tu trabajo sigue en el servidor aunque se corte la conexión, y Tanatl vuelve a él por su cuenta.
- **Aviso al terminar.** Pides que te avise cuando acabe el comando que dejaste corriendo.
- **Escritorio.** Ves y manejas la pantalla del equipo por VNC, dentro de la conexión SSH y sin abrir puertos.
- **Llaves** Ed25519 creadas en el iPhone o importadas, con instalación en uno o varios servidores desde la app. También puedes guardar la llave pública de otra computadora, el archivo `.pub`, y elegir después a qué servidores puede entrar.
- **Comandos** guardados, que se escriben o se ejecutan al tocarlos.
- **Huellas** de cada servidor. Si una cambia, Tanatl bloquea la conexión.
- **Sincronización** cifrada con tus otros dispositivos por medio de tu Nextcloud.
- **Respaldo cifrado** `.tanatlvault`, compatible en los dos sentidos con Tanatl para Android.

Todavía no incluye el explorador de archivos ni los túneles. Los túneles que llegan de Android se conservan, aunque esta versión no los muestra.

## Instalar

El IPA no lleva firma. Se instala con [SideStore](https://sidestore.io) o AltStore y tu propio Apple ID.

1. Descarga `Tanatl-sin-firma.ipa` en el iPhone.
2. En SideStore abre **My Apps**, toca **+** y elige el archivo.
3. Con una cuenta gratuita puedes tener tres apps instaladas y hay que renovarlas cada siete días. Renueva antes de que venzan.

Instala las versiones nuevas sobre la anterior y con el mismo Apple ID. Si borras Tanatl o cambias de Apple ID, la bóveda no se puede recuperar sin un respaldo.

## Conectar una PC

Necesita Tanatl para PC 0.13 o posterior.

1. En la PC abre **Centro de control → Conectar celular** y muestra el código.
2. En el iPhone toca **+ → Conectar una PC** y apunta la cámara. También puedes copiar el código en la PC y pegarlo.
3. Compara el número de seis dígitos en las dos pantallas y acepta en la PC.

El iPhone crea una llave propia para esa PC, comprueba su huella y activa la sesión persistente. El código vence en cinco minutos y sirve una sola vez. Desde la PC puedes quitarle el acceso cuando quieras.

## Traer tus servidores de Android

1. En Android abre **Red → Bóveda SSH → ⋮ → Guardar respaldo cifrado** y elige una contraseña de al menos 12 caracteres.
2. Pasa el archivo al iPhone, por ejemplo con tu nube.
3. En el iPhone abre **⋮ → Restaurar respaldo** o toca el archivo en la app Archivos.

Restaurar solo agrega lo que falta. No reemplaza nada. Si quieres que los cambios lleguen solos a todos tus dispositivos, usa la sincronización.

## Sincronizar con Nextcloud

Tanatl guarda en tu Nextcloud un solo archivo cifrado, `Tanatl/boveda.tanatlsync`, con tus servidores, contraseñas, llaves y comandos. Tanatl para Android y TV usa el mismo.

1. En el iPhone abre **⋮ → Sincronizar con Nextcloud** y escribe la dirección de tu nube. Debe usar HTTPS.
2. Inicia sesión en la página de Nextcloud y autoriza a Tanatl. La app recibe un acceso propio y no ve tu contraseña.
3. En el primer dispositivo elige la contraseña de la bóveda, de al menos 12 caracteres. En los demás escribe esa misma.

- **Cuándo.** Al abrir la bóveda, al volver a la app y después de cada cambio. Sin red, el cambio espera.
- **Cambios en dos dispositivos.** Se conservan los dos. Si ambos cambiaron lo mismo, queda el último que sincronizó. Una edición gana a un borrado.
- **Borrar** un servidor, una llave o un comando lo borra también en los demás dispositivos.
- **Dejar de sincronizar** conserva la bóveda del iPhone y retira su acceso a Nextcloud.
- **La contraseña de la bóveda** no se guarda en Nextcloud y no se puede recuperar. Si la olvidas, borra la copia de Nextcloud desde un dispositivo que tenga la bóveda y vuelve a conectar todos.

## Sesión persistente

Se activa en cada servidor, en **⋯ → Ajustes de la terminal**. Necesita `tmux` en el servidor. Si falta, Tanatl te muestra el comando para instalarlo y tú decides si lo ejecutas.

- Cada pestaña tiene su propia sesión: la primera se llama `tanatl`, la segunda `tanatl-2` y así.
- Al volver a la app o recuperar la red, Tanatl reconecta solo. No reintenta si cambió la huella o el servidor no acepta tu acceso.
- Cerrar la pestaña no detiene nada. Para terminar la sesión escribe `exit`.
- Desliza el dedo para ver lo que ya pasó. Vuelve hasta abajo para seguir escribiendo.
- Desde una computadora entras a la misma sesión con `tmux attach -t tanatl`.

La sesión se pierde si el servidor se reinicia.

**Aviso al terminar.** Con un comando corriendo, abre **⋯ → Avisarme cuando termine**. El servidor espera y Tanatl te avisa en cualquier pantalla de la app. iOS corta la conexión cuando sales, así que en ese caso el aviso aparece al volver. Si entraste a otro equipo con `ssh` o abriste otra shell dentro de la terminal, avisa cuando salgas de ella.

## Ver el escritorio

Abre **⋯ → Ver escritorio** en un servidor. Con Tanatl para PC basta activar **Conectar celular → Compartir el escritorio**; no usa puertos ni contraseña aparte. En los demás equipos debe haber un servidor VNC entre los puertos 5900 y 5910; si no hay ninguno, Tanatl te avisa.

- **Linux.** TigerVNC, o `wayvnc` en escritorios Wayland como Hyprland o Sway. Déjalo escuchando solo en `127.0.0.1`: la imagen viaja cifrada por SSH.
- **Mac.** En **Ajustes → General → Compartir → Compartir pantalla**, activa que los visores VNC entren con una contraseña.
- **Windows.** Un servidor VNC como TightVNC y el servidor OpenSSH de Windows.

Toca para hacer clic y separa dos dedos para ampliar. Mantén el dedo quieto para el clic derecho, o arrástralo después para mover ventanas. Con dos dedos usas la rueda. En **Cómo tocar** puedes mover la flecha como en un panel táctil o dejar el escritorio en **Solo ver**.

La contraseña VNC es distinta de la del usuario y puedes guardarla en la bóveda. El sonido y el portapapeles del equipo no se transmiten; para pegar algo del iPhone, usa **⋯ → Escribir el texto copiado**.

## Qué conviene saber

- **iOS corta las conexiones** poco después de salir de la app. Activa la sesión persistente para no perder lo que esté corriendo.
- **Las llaves RSA no funcionan todavía.** Usa Ed25519 o ECDSA. El servidor debe tener también una llave Ed25519 o ECDSA y admitir AES-GCM, como hace OpenSSH de forma predeterminada.
- **Red local.** La primera vez que te conectes a un equipo de tu casa, iOS pedirá permiso. Se cambia en **Ajustes → Privacidad y seguridad → Red local**.

## Seguridad

La bóveda es un archivo cifrado con AES-256-GCM. Su clave está en el llavero del iPhone, que solo la entrega después de Face ID, Touch ID o el código, y nunca sale del dispositivo. La bóveda se bloquea a los cinco minutos de salir de la app y su contenido no aparece en el selector de apps. El respaldo y la copia de Nextcloud se cifran con tu contraseña mediante PBKDF2 con 600 000 rondas, así que Nextcloud solo ve bytes cifrados.

Tanatl se conecta solo a los servidores que agregues y, si lo activas, a tu Nextcloud. No tiene anuncios, cuentas ni estadísticas.

## Compilar

No hace falta una Mac: el workflow **Tanatl para iPhone** compila el IPA en GitHub Actions y prueba la app en un iPhone simulado contra un servidor OpenSSH real y una nube de prueba que responde como Nextcloud.

En una Mac con Xcode 26 ejecuta `scripts/preparar-dependencias.sh <carpeta>` y compila con `-clonedSourcePackagesDirPath <carpeta>`. Ese script cambia el orden en que se piden las llaves del servidor, para que las huellas guardadas en Android también sirvan aquí.

Antes de cada subida, `scripts/revisar-secretos.py` busca llaves, contraseñas, direcciones y rutas personales en los archivos y en el historial.

## Licencias de terceros

Usa [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT) y [SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) (Apache 2.0). Los textos completos están en [Licencias.txt](Tanatl/Licencias.txt) y dentro de la app, en **⋮ → Acerca de Tanatl**.
