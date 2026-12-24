# Tanatl para iPhone

Tus servidores SSH en el iPhone, dentro de una bóveda que se abre con Face ID. Es la versión para iPhone de [Tanatl para Android y TV](https://github.com/DavidGC026/tanatl-android) y lee los mismos respaldos.

**0.1.0** · Requiere iOS 17 o posterior.

## Qué hace

- **Servidores** con contraseña o llave, grupos y un comando que se escribe al conectar.
- **Terminal** con pestañas, teclas Esc, Tab, Ctrl, Alt y flechas, y colores y programas de pantalla completa.
- **Sesión persistente.** Tu trabajo sigue en el servidor aunque se corte la conexión, y Tanatl vuelve a él por su cuenta.
- **Escritorio.** Ves y manejas la pantalla del equipo por VNC, dentro de la conexión SSH y sin abrir puertos.
- **Llaves** Ed25519 creadas en el iPhone o importadas, con instalación en el servidor desde la app. También puedes pegar la llave pública de otra computadora y autorizarla en un servidor.
- **Comandos** guardados, que se escriben o se ejecutan al tocarlos.
- **Huellas** de cada servidor. Si una cambia, Tanatl bloquea la conexión.
- **Respaldo cifrado** `.tanatlvault`, compatible en los dos sentidos con Tanatl para Android.

Todavía no incluye el explorador de archivos ni los túneles. Los túneles de un respaldo de Android se conservan, aunque esta versión no los muestra.

## Instalar

El IPA no lleva firma. Se instala con [SideStore](https://sidestore.io) o AltStore y tu propio Apple ID.

1. Descarga `Tanatl-sin-firma.ipa` en el iPhone.
2. En SideStore abre **My Apps**, toca **+** y elige el archivo.
3. Con una cuenta gratuita puedes tener tres apps instaladas y hay que renovarlas cada siete días. Renueva antes de que venzan.

Instala las versiones nuevas sobre la anterior y con el mismo Apple ID. Si borras Tanatl o cambias de Apple ID, la bóveda no se puede recuperar sin un respaldo.

## Traer tus servidores de Android

1. En Android abre **Red → Bóveda SSH → ⋮ → Guardar respaldo cifrado** y elige una contraseña de al menos 12 caracteres.
2. Pasa el archivo al iPhone, por ejemplo con tu nube.
3. En el iPhone abre **⋮ → Restaurar respaldo** o toca el archivo en la app Archivos.

Restaurar solo agrega lo que falta. No reemplaza nada.

## Sesión persistente

Se activa en cada servidor, en **⋯ → Ajustes de la terminal**. Necesita `tmux` en el servidor. Si falta, Tanatl te muestra el comando para instalarlo y tú decides si lo ejecutas.

- Cada pestaña tiene su propia sesión: la primera se llama `tanatl`, la segunda `tanatl-2` y así.
- Al volver a la app o recuperar la red, Tanatl reconecta solo. No reintenta si cambió la huella o el servidor no acepta tu acceso.
- Cerrar la pestaña no detiene nada. Para terminar la sesión escribe `exit`.
- Desliza el dedo para ver lo que ya pasó. Vuelve hasta abajo para seguir escribiendo.
- Desde una computadora entras a la misma sesión con `tmux attach -t tanatl`.

La sesión se pierde si el servidor se reinicia.

## Ver el escritorio

Abre **⋯ → Ver escritorio** en un servidor. El equipo debe tener un servidor VNC activo entre los puertos 5900 y 5910; si no hay ninguno, Tanatl te avisa.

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

La bóveda es un archivo cifrado con AES-256-GCM. Su clave está en el llavero del iPhone, que solo la entrega después de Face ID, Touch ID o el código, y nunca sale del dispositivo. La bóveda se bloquea a los cinco minutos de salir de la app y su contenido no aparece en el selector de apps. El respaldo se cifra con tu contraseña mediante PBKDF2 con 600 000 rondas.

Tanatl se conecta solo a los servidores que agregues. No tiene anuncios, cuentas ni estadísticas.

## Compilar

No hace falta una Mac: el workflow **Tanatl para iPhone** compila el IPA en GitHub Actions y prueba la app en un iPhone simulado contra un servidor OpenSSH real.

En una Mac con Xcode 26 ejecuta `scripts/preparar-dependencias.sh <carpeta>` y compila con `-clonedSourcePackagesDirPath <carpeta>`. Ese script cambia el orden en que se piden las llaves del servidor, para que las huellas guardadas en Android también sirvan aquí.

Antes de cada subida, `scripts/revisar-secretos.py` busca llaves, contraseñas, direcciones y rutas personales en los archivos y en el historial.

## Licencias de terceros

Usa [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT) y [SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) (Apache 2.0). Los textos completos están en [Licencias.txt](Tanatl/Licencias.txt) y dentro de la app, en **⋮ → Acerca de Tanatl**.
