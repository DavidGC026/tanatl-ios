#!/bin/bash
# Ejecuta las pruebas en un iPhone simulado con Face ID.
set -euo pipefail
cd "$(dirname "$0")/.."
uso="Uso: $0 <librerías> <resultados> <TanatlTests|TanatlUITests>"
paquetes=${1:?"$uso"}
resultados=${2:?"$uso"}
grupo=${3:?"$uso"}
mkdir -p "$resultados"

# Con el teclado de iOS en pantalla, como en un iPhone real.
defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false
simulador=$(xcrun simctl create Tanatl "iPhone 17 Pro")
xcrun simctl boot "$simulador"
xcrun simctl bootstatus "$simulador" -b >/dev/null
en() { xcrun simctl spawn "$simulador" "$@"; }
en notifyutil -s com.apple.BiometricKit.enrollmentChanged 1
en notifyutil -p com.apple.BiometricKit.enrollmentChanged
xcrun simctl ui "$simulador" appearance dark
xcrun simctl keychain "$simulador" add-root-cert /tmp/tanatl-lab/autoridad.crt
# Sin la explicación de iOS sobre deslizar el dedo para escribir, que tapa el teclado la primera vez.
en defaults write com.apple.Preferences DidShowContinuousPathIntroduction -bool true
en defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true
# Un rostro que coincide cada pocos segundos. Las pruebas no pueden mandarlo desde el simulador.
# También anota el procesador que usa la app, para descubrir si algo trabaja sin parar.
while sleep 2; do
  en notifyutil -p com.apple.BiometricKit_Sim.pearl.match >/dev/null 2>&1 || true
  ps -axo %cpu=,comm= | awk '/Tanatl\.app\/Tanatl$/ { print $1 }' >> "$resultados/procesador.txt" || true
done 2>/dev/null &
rostro=$!
trap 'kill $rostro 2>/dev/null || true' EXIT

# «if» conserva el resultado de xcodebuild. Con «|| true», PIPESTATUS sería siempre 0 y una falla parecería un éxito.
probar() {
  TEST_RUNNER_TANATL_LAB=/tmp/tanatl-lab xcodebuild test \
    -project Tanatl.xcodeproj -scheme Tanatl -destination "id=$simulador" -only-testing:"$grupo" \
    -clonedSourcePackagesDirPath "$paquetes" -disableAutomaticPackageResolution -skipPackagePluginValidation \
    -derivedDataPath "$resultados/compilacion" -resultBundlePath "$resultados/pruebas.xcresult" \
    -parallel-testing-enabled NO -test-timeouts-enabled YES -default-test-execution-time-allowance 420 \
    COMPILER_INDEX_STORE_ENABLE=NO 2>&1 | tee "$resultados/registro.txt" |
    { grep -E "error:|Test Case.*(passed|failed|skipped)|Executed|Primera búsqueda|\*\* TEST" || true; }
}
estado=0
if probar; then :; else estado=1; fi
# A veces el simulador no alcanza a abrir las pruebas. Solo se repite si no empezó ninguna: una prueba que falla no se repite.
if ((estado)) && grep -q "Simulator device failed to launch" "$resultados/registro.txt" &&
  ! grep -qE "Test Case .* started" "$resultados/registro.txt"; then
  echo "El simulador no abrió las pruebas. Se intenta una vez más."
  mv "$resultados/registro.txt" "$resultados/registro-sin-abrir.txt"
  rm -rf "$resultados/pruebas.xcresult"
  xcrun simctl bootstatus "$simulador" -b >/dev/null
  sleep 30
  estado=0
  if probar; then :; else estado=1; fi
fi
grep -q "\*\* TEST SUCCEEDED \*\*" "$resultados/registro.txt" || estado=1
# Sin el servidor de prueba, las pruebas de SSH se omiten. Aquí eso también es una falla.
if grep -qE "Test Case.* skipped" "$resultados/registro.txt"; then echo "Se omitieron pruebas." >&2; estado=1; fi
xcrun xcresulttool export attachments --path "$resultados/pruebas.xcresult" --output-path "$resultados/capturas" >/dev/null || true
sort -n "$resultados/procesador.txt" 2>/dev/null | awk '{ v[NR] = $1 } END { if (NR) printf "Procesador de la app: mediana %s %%, 90 %% de las veces menos de %s %%, máximo %s %% (%d medidas)\n", v[int((NR+1)/2)], v[int(NR*0.9)+(NR<10)], v[NR], NR }' || true
exit "$estado"
