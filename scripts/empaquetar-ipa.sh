#!/bin/bash
# Comprueba la app compilada para iPhone y la guarda en un IPA sin firma.
set -euo pipefail

fallar() { printf 'Error: %s\n' "$*" >&2; exit 1; }
[[ $# -eq 2 && "$2" == *.ipa ]] || fallar "Uso: $0 <carpeta Release-iphoneos> <destino.ipa>"

app="$1/Tanatl.app"
destino="$2"
[[ -f "$app/Info.plist" ]] || fallar "No se encontró Tanatl.app con Info.plist."
valor() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Info.plist"; }

[[ $(valor CFBundleIdentifier) == com.dvguzman.tanatl ]] || fallar "El identificador no es el de Tanatl."
[[ $(valor CFBundlePackageType) == APPL && $(valor CFBundleSupportedPlatforms:0) == iPhoneOS ]] || fallar "No es una app para iPhone."
[[ -s "$app/Assets.car" && -s "$app/Licencias.txt" ]] || fallar "Faltan los iconos o las licencias."
binario="$app/$(valor CFBundleExecutable)"
[[ -x "$binario" ]] || fallar "Falta el ejecutable."
# El simulador también usa arm64. Esta marca distingue un iPhone real.
xcrun vtool -arch arm64 -show-build "$binario" | awk '$1 == "platform" && $2 == "IOS" { ok = 1 } END { exit !ok }' || fallar "El ejecutable no es para iPhone."
[[ ! -e "$app/_CodeSignature" && ! -e "$app/embedded.mobileprovision" ]] || fallar "La app ya tiene una firma o un perfil."

mkdir -p "$(dirname "$destino")"
trabajo=$(mktemp -d "$(dirname "$destino")/.ipa.XXXXXX")
trap 'rm -rf "$trabajo"' EXIT
mkdir "$trabajo/Payload"
ditto "$app" "$trabajo/Payload/Tanatl.app"
ditto -c -k --norsrc --keepParent "$trabajo/Payload" "$trabajo/Tanatl.ipa"
unzip -tq "$trabajo/Tanatl.ipa"
mv -f "$trabajo/Tanatl.ipa" "$destino"
printf 'IPA de Tanatl %s (%s)\n' "$(valor CFBundleShortVersionString)" "$(valor CFBundleVersion)"
shasum -a 256 "$destino" | awk '{ print "SHA-256 " $1 }'
