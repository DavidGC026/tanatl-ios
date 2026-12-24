#!/bin/bash
# Pone un servidor OpenSSH real en la Mac temporal de GitHub Actions. Las llaves y la contraseña se crean
# en cada ejecución y desaparecen con la Mac.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true ]] || { echo "Crea un usuario del sistema. Solo se usa en GitHub Actions." >&2; exit 1; }

lab=/tmp/tanatl-lab
usuario=tanatl
clave=$(openssl rand -hex 16)
frase=$(openssl rand -hex 8)
visor=$(openssl rand -hex 4)
echo "::add-mask::$clave"
echo "::add-mask::$frase"
echo "::add-mask::$visor"
mkdir -p "$lab/llaves" "$lab/salida"
# Las sesiones persistentes necesitan tmux en el servidor.
command -v tmux >/dev/null || HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install --quiet tmux >/dev/null
tmux -V
chmod 1777 "$lab/salida"

sudo sysadminctl -addUser "$usuario" -password "$clave" -shell /bin/zsh 2>/dev/null
# macOS solo deja entrar por SSH a los miembros de este grupo, si existe.
if dscl . -read /Groups/com.apple.access_ssh >/dev/null 2>&1; then
  echo "El grupo com.apple.access_ssh limita el acceso. Se agrega el usuario de prueba."
  sudo dseditgroup -o edit -a "$usuario" -t user com.apple.access_ssh
fi
sudo createhomedir -c -u "$usuario" >/dev/null
for tipo in ecdsa ed25519; do ssh-keygen -q -t "$tipo" -N '' -C laboratorio -f "$lab/host_$tipo"; done

# Las variantes que alguien puede traer de su computadora.
nueva() { ssh-keygen -q -C prueba -f "$lab/llaves/$1" "${@:2}"; }
nueva ed25519 -t ed25519 -N ''
nueva ed25519-frase -t ed25519 -N "$frase"
nueva ecdsa256-frase -t ecdsa -b 256 -N "$frase"
nueva ecdsa384 -t ecdsa -b 384 -N ''
nueva ecdsa521-cbc-frase -t ecdsa -b 521 -N "$frase" -Z aes256-cbc
nueva ecdsa256-pem -t ecdsa -b 256 -N '' -m PEM
nueva ecdsa384-pkcs8 -t ecdsa -b 384 -N '' -m PKCS8
nueva rsa -t rsa -b 2048 -N ''

cat > "$lab/sshd_config" <<FIN
Port 2222
ListenAddress 127.0.0.1
HostKey $lab/host_ed25519
HostKey $lab/host_ecdsa
PidFile $lab/sshd.pid
UsePAM yes
PasswordAuthentication yes
KbdInteractiveAuthentication no
AuthorizedKeysFile .ssh/authorized_keys
MaxStartups 60
PerSourcePenalties no
LogLevel VERBOSE
FIN
sudo /usr/sbin/sshd -t -f "$lab/sshd_config"
sudo /usr/sbin/sshd -f "$lab/sshd_config" -E "$lab/sshd.log"
huella() { ssh-keygen -lf "$lab/host_$1.pub" | awk '{ print $2 }'; }
cat > "$lab/datos.json" <<FIN
{ "puerto": 2222, "usuario": "$usuario", "clave": "$clave", "frase": "$frase", "ecdsa": "$(huella ecdsa)", "ed25519": "$(huella ed25519)", "tmux": "$(command -v tmux)", "escritorio": "$visor", "nube": "localhost:8443" }
FIN
ssh-keyscan -T 5 -p 2222 127.0.0.1 2>/dev/null | wc -l | awk '{ exit !($1 >= 2) }'

# Primero entra el ssh de la Mac. Si él no puede, el problema es del laboratorio y no de Tanatl.
printf '#!/bin/bash\nprintf "%%s\\n" "$TANATL_CLAVE"\n' > "$lab/responder.sh"
chmod 700 "$lab/responder.sh"
if ! TANATL_CLAVE="$clave" SSH_ASKPASS="$lab/responder.sh" SSH_ASKPASS_REQUIRE=force ssh -F none -p 2222 \
  -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no -o PreferredAuthentications=password \
  -o NumberOfPasswordPrompts=1 -o ConnectTimeout=10 "$usuario@127.0.0.1" 'echo "ssh entró como $(id -un)"' < /dev/null; then
  sudo tail -40 "$lab/sshd.log"
  exit 1
fi

# Un escritorio VNC que solo escucha en esta Mac, como los que se ven por SSH.
nohup python3 "$(dirname "$0")/escritorio.py" 5903 "$visor" "$lab/salida/escritorio.txt" > "$lab/escritorio.log" 2>&1 < /dev/null &
for _ in $(seq 20); do grep -q listo "$lab/escritorio.log" && break; sleep 0.5; done
grep listo "$lab/escritorio.log" || { cat "$lab/escritorio.log"; exit 1; }
# Un Nextcloud de mentira con HTTPS. probar.sh agrega su autoridad al iPhone simulado.
bash "$(dirname "$0")/certificado.sh" "$lab"
nohup node "$(dirname "$0")/nube.mjs" "$lab" 8443 > "$lab/nube.log" 2>&1 < /dev/null &
for _ in $(seq 20); do [[ -f "$lab/nube.listo" ]] && break; sleep 0.5; done
[[ -f "$lab/nube.listo" ]] || { cat "$lab/nube.log"; exit 1; }
curl -sS --cacert "$lab/autoridad.crt" -o /dev/null -w 'La nube de prueba respondió %{http_code}\n' https://localhost:8443/

# Una PC con Tanatl: otro servidor SSH, su propio programa «tanatl», una llave de un solo uso y un escritorio sin contraseña.
mkdir -p "$lab/bin"
install -m 755 "$(dirname "$0")/tanatl-pc.sh" "$lab/bin/tanatl"
ssh-keygen -q -t ed25519 -N '' -C laboratorio -f "$lab/host_pc"
ssh-keygen -q -t ed25519 -N '' -C codigo -f "$lab/llaves/codigo"
sed -e '/^HostKey/d' -e 's/^Port .*/Port 2224/' -e 's/sshd\.pid/sshd-pc.pid/' "$lab/sshd_config" > "$lab/sshd_pc"
echo "HostKey $lab/host_pc" >> "$lab/sshd_pc"
sudo /usr/sbin/sshd -f "$lab/sshd_pc" -E "$lab/sshd.log"
echo "restrict,command=\"$lab/bin/tanatl --link-phone\" $(cat "$lab/llaves/codigo.pub")" |
  sudo -H -u "$usuario" sh -c "cd && umask 077 && mkdir -p .ssh && cat >> .ssh/authorized_keys && echo 'PATH=\$PATH:$lab/bin' >> .zshenv"
python3 "$(dirname "$0")/codigo.py" "$lab/llaves/codigo" "$(huella pc)" "$usuario" 2224 > "$lab/codigo.txt"
nohup python3 "$(dirname "$0")/escritorio.py" 5923 "" "$lab/salida/escritorio-pc.txt" > "$lab/escritorio-pc.log" 2>&1 < /dev/null &
for _ in $(seq 20); do grep -q listo "$lab/escritorio-pc.log" && break; sleep 0.5; done
grep listo "$lab/escritorio-pc.log" || { cat "$lab/escritorio-pc.log"; exit 1; }
echo "Servidor de prueba listo."
