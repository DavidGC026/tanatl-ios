# Tanatl para iPhone

Tus servidores SSH en el iPhone, dentro de una bóveda que se abre con Face ID. Es la versión para iPhone de [Tanatl para Android y TV](https://github.com/DavidGC026/tanatl-android) y lee los mismos respaldos.

**0.1.0** · Requiere iOS 17 o posterior.

## Qué hace

- **Servidores** con contraseña o llave, grupos y un comando que se escribe al conectar, como `tmux new -A -s tanatl`.
- **Terminal** con pestañas, teclas Esc, Tab, Ctrl, Alt y flechas, y colores y programas de pantalla completa.
- **Llaves** Ed25519 creadas en el iPhone o importadas, con instalación en el servidor desde la app.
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

## Qué conviene saber

- **iOS corta las conexiones** poco después de salir de la app. Usa `tmux` o `screen` en el servidor para que tu trabajo siga y toca **Reconectar** al volver.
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
