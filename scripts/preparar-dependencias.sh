#!/bin/bash
# Descarga las librerías y cambia el orden en que se piden las llaves del servidor.
#
# Un servidor SSH suele tener varias llaves y cada una tiene su huella. Tanatl para Android pide primero la
# ECDSA P-256 y guarda esa huella. SwiftNIO SSH pide primero la Ed25519 y no deja elegir, así que un respaldo
# de Android parecería venir de otro servidor. Con el mismo orden, la huella guardada sirve en los dos.
set -euo pipefail

cd "$(dirname "$0")/.."
paquetes=${1:?"Uso: $0 <carpeta para las librerías>"}
xcodebuild -resolvePackageDependencies -project Tanatl.xcodeproj -scheme Tanatl -clonedSourcePackagesDirPath "$paquetes" -skipPackagePluginValidation

archivo="$paquetes/checkouts/swift-nio-ssh/Sources/NIOSSH/Key Exchange/SSHKeyExchangeStateMachine.swift"
antes='"ssh-ed25519", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp521",'
ahora='"ecdsa-sha2-nistp256", "ssh-ed25519", "ecdsa-sha2-nistp521", "ecdsa-sha2-nistp384",'
if ! grep -qF "$ahora" "$archivo"; then
  [[ $(grep -cF "$antes" "$archivo") == 1 ]] || { echo "SwiftNIO SSH cambió. Revisa el orden de las llaves del servidor." >&2; exit 1; }
  chmod u+w "$archivo"
  ANTES="$antes" AHORA="$ahora" perl -0pi -e 's/\Q$ENV{ANTES}\E/$ENV{AHORA}/' "$archivo"
fi
grep -qF "$ahora" "$archivo"
echo "Librerías listas en $paquetes"
