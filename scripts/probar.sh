#!/bin/bash
# Ejecuta las pruebas en un iPhone simulado con Face ID.
set -euo pipefail
cd "$(dirname "$0")/.."
uso="Uso: $0 <librerías> <resultados> <TanatlTests|TanatlUITests>"
paquetes=${1:?"$uso"}
resultados=${2:?"$uso"}
grupo=${3:?"$uso"}
mkdir -p "$resultados"

simulador=$(xcrun simctl create Tanatl "iPhone 17 Pro")
xcrun simctl boot "$simulador"
xcrun simctl bootstatus "$simulador" -b >/dev/null
en() { xcrun simctl spawn "$simulador" "$@"; }
en notifyutil -s com.apple.BiometricKit.enrollmentChanged 1
en notifyutil -p com.apple.BiometricKit.enrollmentChanged
xcrun simctl ui "$simulador" appearance dark
# Un rostro que coincide cada pocos segundos. Las pruebas no pueden mandarlo desde el simulador.
while sleep 2; do en notifyutil -p com.apple.BiometricKit_Sim.pearl.match || true; done >/dev/null 2>&1 &
rostro=$!
trap 'kill $rostro 2>/dev/null || true' EXIT

# «if» conserva el resultado de xcodebuild. Con «|| true», PIPESTATUS sería siempre 0 y una falla parecería un éxito.
estado=0
if TEST_RUNNER_TANATL_LAB=/tmp/tanatl-lab xcodebuild test \
  -project Tanatl.xcodeproj -scheme Tanatl -destination "id=$simulador" -only-testing:"$grupo" \
  -clonedSourcePackagesDirPath "$paquetes" -disableAutomaticPackageResolution -skipPackagePluginValidation \
  -derivedDataPath "$resultados/compilacion" -resultBundlePath "$resultados/pruebas.xcresult" \
  -parallel-testing-enabled NO -test-timeouts-enabled YES -default-test-execution-time-allowance 420 \
  COMPILER_INDEX_STORE_ENABLE=NO 2>&1 | tee "$resultados/registro.txt" |
  { grep -E "error:|Test Case.*(passed|failed|skipped)|Executed|\*\* TEST" || true; }
then :; else estado=1; fi
grep -q "\*\* TEST SUCCEEDED \*\*" "$resultados/registro.txt" || estado=1
# Sin el servidor de prueba, las pruebas de SSH se omiten. Aquí eso también es una falla.
if grep -qE "Test Case.* skipped" "$resultados/registro.txt"; then echo "Se omitieron pruebas." >&2; estado=1; fi
xcrun xcresulttool export attachments --path "$resultados/pruebas.xcresult" --output-path "$resultados/capturas" >/dev/null || true
exit "$estado"
