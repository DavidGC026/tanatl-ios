#!/usr/bin/env python3
"""Busca datos privados en todo lo que Git publicaría. Ejecútalo antes de cada subida.

En .terminos-privados, que Git ignora, puedes poner una expresión por línea con tus dominios, equipos y nombres.
"""
import pathlib
import re
import subprocess
import sys

REGLAS = {
    "llave privada": r"-----BEGIN [A-Z ]*PRIVATE KEY-----\s*[A-Za-z0-9+/]{16}",
    "token": r"\b(gh[pousr]_\w{20,}|github_pat_\w{20,}|glpat-[\w-]{16,}|sk-[\w-]{20,}|AKIA[0-9A-Z]{16}|AIza[\w-]{30,}|xox[abprs]-[\w-]{10,}|eyJ[\w-]{10,}\.[\w-]{10,}\.)",
    "clave escrita": r"(?i)\b(password|passwd|pwd|secret|token|api_?key|contraseña)\b\s*[:=]\s*[\"'][^\"'\s$({\\]{6,}[\"']",
    "credenciales en una dirección": r"[a-z]+://[^\s/:@\"'<>]+:[^\s/@\"'<>]+@",
    "carpeta personal": r"/(home|Users)/(?!runner\b|tanatl\b|linuxbrew\b)[a-z][\w.-]+",
    "correo": r"\b[\w.+-]+@(?!(\d+x|users\.noreply\.github\.com))[\w-]+(\.[\w-]+)*\.[a-z]{2,}\b",
}
IP = re.compile(r"(?<![\w.])(\d{1,3}(?:\.\d{1,3}){3})(?![\w.])")
# De ejemplo o locales. Cualquier otra se revisa a mano.
IP_LIBRES = re.compile(r"^(127\.|0\.0\.0\.0$|192\.0\.2\.|198\.51\.100\.|203\.0\.113\.|192\.168\.1\.|10\.0\.0\.|172\.(15|16|31|32)\.0\.|169\.254\.1\.)")
CORREO_LIBRE = re.compile(r"@(ejemplo|example)\.|@openssh\.com$|^noreply@")
ARCHIVOS = re.compile(r"\.(tanatlvault|pem|key|p8|p12|cer|mobileprovision|ipa|env)$|(^|/)id_[a-z0-9]+$|^ENCARGO", re.I)


def git(*orden):
    return subprocess.run(["git", *orden], capture_output=True, check=True).stdout


def main():
    raiz = pathlib.Path(git("rev-parse", "--show-toplevel").decode().strip())
    privados = raiz / ".terminos-privados"
    reglas = [(nombre, re.compile(patron)) for nombre, patron in REGLAS.items()]
    if privados.exists():
        reglas += [("término privado", re.compile(linea, re.I)) for linea in privados.read_text().splitlines() if linea.strip()]
    halladas = []

    def revisar(lugar, datos):
        texto = datos.decode("utf-8", "replace")
        for nombre, regla in reglas:
            for hallado in regla.finditer(texto):
                if nombre == "correo" and CORREO_LIBRE.search(hallado.group()):
                    continue
                linea = texto.count("\n", 0, hallado.start()) + 1
                halladas.append(f"{lugar}:{linea}: {nombre}")
        for hallado in IP.finditer(texto):
            if all(int(n) < 256 for n in hallado.group(1).split(".")) and not IP_LIBRES.match(hallado.group(1)):
                halladas.append(f"{lugar}:{texto.count(chr(10), 0, hallado.start()) + 1}: dirección IP")

    nombres = [n for n in git("ls-files", "-z", "--cached", "--others", "--exclude-standard").decode().split("\0") if n]
    for nombre in nombres:
        if ARCHIVOS.search(nombre):
            halladas.append(f"{nombre}: tipo de archivo que no se publica")
        ruta = raiz / nombre
        if ruta.is_file():
            revisar(nombre, ruta.read_bytes())
    # Lo ya registrado también se publica, aunque después se haya borrado.
    if subprocess.run(["git", "rev-parse", "-q", "--verify", "HEAD"], capture_output=True).returncode == 0:
        revisar("historial", git("log", "--all", "-p", "--format=%an <%ae> %cn <%ce>%n%B"))
    # Los valores no se muestran, porque los registros de un repositorio público también son públicos.
    print("\n".join(sorted(set(halladas))) or f"Sin datos privados en {len(nombres)} archivos.")
    sys.exit(bool(halladas))


main()
