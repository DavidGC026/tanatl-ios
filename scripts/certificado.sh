#!/bin/bash
# Crea una autoridad y un certificado para localhost. Solo sirven para la nube de prueba y desaparecen con ella.
set -euo pipefail
cd "${1:?"Uso: $0 <carpeta>"}"
cat > autoridad.cnf <<FIN
[req]
distinguished_name = nombre
x509_extensions = autoridad
prompt = no
[nombre]
CN = Laboratorio de Tanatl
[autoridad]
basicConstraints = critical, CA:TRUE
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
[servidor]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:localhost, IP:127.0.0.1
FIN
{
  openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 30 -config autoridad.cnf -keyout autoridad.key -out autoridad.crt
  openssl req -newkey rsa:2048 -nodes -sha256 -config autoridad.cnf -subj /CN=localhost -keyout nube.key -out nube.csr
  openssl x509 -req -sha256 -days 30 -in nube.csr -CA autoridad.crt -CAkey autoridad.key -CAcreateserial \
    -extfile autoridad.cnf -extensions servidor -out nube.crt
} 2>/dev/null
openssl verify -CAfile autoridad.crt nube.crt
