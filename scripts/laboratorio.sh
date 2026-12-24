#!/bin/bash
# Pone un servidor OpenSSH real en la Mac temporal de GitHub Actions. Las llaves y la contraseña se crean
# en cada ejecución y desaparecen con la Mac.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true ]] || { echo "Crea un usuario del sistema. Solo se usa en GitHub Actions." >&2; exit 1; }

lab=/tmp/tanatl-lab
usuario=tanatl
clave=$(openssl rand -hex 16)
frase=$(openssl rand -hex 8)
echo "::add-mask::$clave"
echo "::add-mask::$frase"
mkdir -p "$lab/llaves" "$lab/salida"
chmod 1777 "$lab/salida"

sudo sysadminctl -addUser "$usuario" -password "$clave" -shell /bin/zsh 2>/dev/null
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
{ "puerto": 2222, "usuario": "$usuario", "clave": "$clave", "frase": "$frase", "ecdsa": "$(huella ecdsa)", "ed25519": "$(huella ed25519)" }
FIN
ssh-keyscan -T 5 -p 2222 127.0.0.1 2>/dev/null | wc -l | awk '{ exit !($1 >= 2) }'
echo "Servidor de prueba listo."
