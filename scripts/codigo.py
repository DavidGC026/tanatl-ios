#!/usr/bin/env python3
"""Escribe el código de «Conectar celular» para la PC de mentira. Uso: codigo.py LLAVE HUELLA USUARIO PUERTO"""
import base64
import json
import pathlib
import struct
import sys
import time

ruta, huella, usuario, puerto = sys.argv[1:]
cuerpo = "".join(linea for linea in pathlib.Path(ruta).read_text().splitlines() if "-----" not in linea)
datos = base64.b64decode(cuerpo)[len(b"openssh-key-v1\0"):]


def campo(texto):
    largo = struct.unpack(">I", texto[:4])[0]
    return texto[4:4 + largo], texto[4 + largo:]


for _ in range(3):  # Cifrado, derivación y sus opciones.
    _, datos = campo(datos)
_, datos = campo(datos[4:])
secreto = campo(datos)[0][8:]
for _ in range(2):  # Tipo y llave pública.
    _, secreto = campo(secreto)
semilla = campo(secreto)[0][:32]
# La primera dirección no existe, como la de una VPN apagada.
print("tanatl-pc:" + json.dumps({
    "v": 1, "id": "PcDePrueba01", "name": "PC de prueba", "user": usuario, "at": ["192.0.2.1", "127.0.0.1"], "port": int(puerto),
    "host": [huella.removeprefix("SHA256:")], "key": base64.urlsafe_b64encode(semilla).decode().rstrip("="),
    "until": int(time.time()) + 7200}, separators=(",", ":")), end="")
