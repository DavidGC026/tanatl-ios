#!/usr/bin/env python3
"""Escritorio VNC de prueba. Escucha solo en 127.0.0.1, dibuja lo que recibe y lo anota en un archivo.

Uso: escritorio.py PUERTO CLAVE ARCHIVO [ancho alto]

Reparte la imagen entre todas las formas de enviarla. Con la tecla F12 guarda en ARCHIVO.bgr lo que debería verse.
"""
import itertools
import os
import socket
import struct
import sys
import threading
import zlib

# DES con un bloque, que es lo único que pide la contraseña de VNC. Las tablas son las del estándar.
IP = [r - 8 * c for r in (58, 60, 62, 64, 57, 59, 61, 63) for c in range(8)]
FP = [IP.index(i + 1) + 1 for i in range(64)]
E = [(4 * r + c - 1) % 32 + 1 for r in range(8) for c in range(6)]
PERM = [16, 7, 20, 21, 29, 12, 28, 17, 1, 15, 23, 26, 5, 18, 31, 10, 2, 8, 24, 14, 32, 27, 3, 9, 19, 13, 30, 6, 22, 11, 4, 25]
PC1 = [57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18, 10, 2, 59, 51, 43, 35, 27, 19, 11, 3, 60, 52, 44, 36,
       63, 55, 47, 39, 31, 23, 15, 7, 62, 54, 46, 38, 30, 22, 14, 6, 61, 53, 45, 37, 29, 21, 13, 5, 28, 20, 12, 4]
PC2 = [14, 17, 11, 24, 1, 5, 3, 28, 15, 6, 21, 10, 23, 19, 12, 4, 26, 8, 16, 7, 27, 20, 13, 2,
       41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48, 44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32]
SHIFTS = [1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1]
S = [bytes.fromhex("".join("0" + c for c in t)) for t in (
    "e4d12fb83a6c59070f74e2d1a6cb953841e8d62bfc973a50fc8249175b3ea06d",
    "f18e6b34972dc05a3d47f28ec01a69b50e7ba4d158c6932fd8a13f42b67c05e9",
    "a09e63f51dc7b428d709346a285ecbf1d6498f30b12c5ae71ad069874fe3b52c",
    "7de3069a1285bc4fd8b56f03472c1ae9a690cb7df13e52843f06a1d8945bc72e",
    "2c417ab6853fd0e9eb2c47d150fa3986421bad78f9c5630eb8c71e2d6f09a453",
    "c1af92680d34e75baf427c9561de0b389ef528c3704a1db6432c95fabe17608d",
    "4b2ef08d3c975a61d0b7491ae35c2f8614bdc37eaf6805926bd814a7950fe23c",
    "d2846fb1a93e50c71fd8a374c56b0e927b419ce206adf35821e74a8dfc90356b")]


def bits(data):
    return [b >> 7 - i & 1 for b in data for i in range(8)]


def des(key, block):
    half = [bits(key)[i - 1] for i in PC1]
    c, d = half[:28], half[28:]
    text = [bits(block)[i - 1] for i in IP]
    left, right = text[:32], text[32:]
    for n in SHIFTS:
        c, d = c[n:] + c[:n], d[n:] + d[:n]
        sub = [(c + d)[i - 1] for i in PC2]
        wide = [right[i - 1] ^ k for i, k in zip(E, sub)]
        out = []
        for i in range(8):
            b = wide[i * 6:i * 6 + 6]
            v = S[i][(b[0] * 2 + b[5]) * 16 + b[1] * 8 + b[2] * 4 + b[3] * 2 + b[4]]
            out += [v >> 3 & 1, v >> 2 & 1, v >> 1 & 1, v & 1]
        left, right = right, [a ^ out[i - 1] for a, i in zip(left, PERM)]
    last = right + left
    plain = [last[i - 1] for i in FP]
    return bytes(sum(plain[i + j] << 7 - j for j in range(8)) for i in range(0, 64, 8))


def answer(challenge, password):
    key = bytes(int(f"{b:08b}"[::-1], 2) for b in password.encode("latin-1")[:8].ljust(8, b"\0"))
    return des(key, challenge[:8]) + des(key, challenge[8:])


assert des(bytes.fromhex("133457799BBCDFF1"), bytes.fromhex("0123456789ABCDEF")).hex() == "85e813540f0ab405"


class Desktop:
    def __init__(self, width, height, log):
        self.width, self.height, self.log = width, height, log
        self.rows = [bytearray(b"".join(self.wall(x, y) for x in range(width))) for y in range(height)]
        self.box(0, 0, width, 34, (0x3A, 0x22, 0x26))
        self.box(width // 4, height // 5, width // 2, height // 2, (0xF3, 0xE9, 0xDC))
        self.box(width // 4, height // 5, width // 2, 40, (0x7A, 0x1C, 0x28))
        self.lock = threading.Lock()
        self.buttons = 0

    def wall(self, x, y):
        line = x % 80 == 0 or y % 80 == 0
        return bytes((0x38, 0x30, 0x50)) if line else bytes((30 + y * 40 // self.height, 24 + x * 20 // self.width, 60 + x * 60 // self.width))

    def box(self, x, y, w, h, color):
        r, g, b = color
        x, y = max(0, x), max(0, y)
        w, h = min(w, self.width - x), min(h, self.height - y)
        for row in range(y, y + h):
            self.rows[row][x * 3:(x + w) * 3] = bytes((b, g, r)) * w
        return x, y, w, h

    def note(self, text):
        with open(self.log, "a", encoding="utf-8") as out:
            out.write(text + "\n")

    def pointer(self, mask, x, y):
        new, self.buttons = mask & ~self.buttons, mask
        for bit, name, color in ((1, "izquierdo", (0xE8, 0xBC, 0x5A)), (4, "derecho", (0xD2, 0x2A, 0x3A)), (8, "arriba", None), (16, "abajo", None)):
            if new & bit:
                self.note(f"{name} {x} {y}")
                return color and self.box(x - 12, y - 12, 24, 24, color)
        if mask & 1:
            return self.box(x - 3, y - 3, 6, 6, (0xE8, 0xBC, 0x5A))
        if mask == 0:
            self.note(f"flecha {x} {y}")
        return None

    def parts(self, x, y, w, h, size):
        for top in range(y, y + h, size):
            for left in range(x, x + w, size):
                right, bottom = min(left + size, x + w), min(top + size, y + h)
                yield [[bytes(self.rows[r][c * 3:c * 3 + 3]) for c in range(left, right)] for r in range(top, bottom)]

    def zrle(self, x, y, w, h):
        """Cada cuadro usa la forma que le toca, o todos sus colores si no le sirve."""
        out = bytearray()
        for number, tile in enumerate(self.parts(x, y, w, h, 64)):
            pixels = [p for row in tile for p in row]
            colors = list(dict.fromkeys(pixels))
            way = number % 4
            if len(colors) == 1:
                out += b"\x01" + colors[0]
            elif way == 0 and len(colors) <= 16:
                bits = 1 if len(colors) == 2 else 2 if len(colors) <= 4 else 4
                out += bytes([len(colors)]) + b"".join(colors)
                place = {c: i for i, c in enumerate(colors)}
                for row in tile:
                    line = "".join(format(place[p], f"0{bits}b") for p in row)
                    line += "0" * (-len(line) % 8)
                    out += int(line, 2).to_bytes(len(line) // 8, "big")
            elif way < 3:
                small = way == 1 and len(colors) <= 127
                place = {c: i for i, c in enumerate(colors)}
                out += bytes([128 + len(colors)]) + b"".join(colors) if small else b"\x80"
                for color, run in itertools.groupby(pixels):
                    size = len(list(run)) - 1
                    if small and size == 0:
                        out.append(place[color])
                        continue
                    out += bytes([place[color] | 128]) if small else color
                    out += b"\xff" * (size // 255) + bytes([size % 255])
            else:
                out += b"\x00" + b"".join(pixels)
        return bytes(out)

    def hextile(self, x, y, w, h):
        out = bytearray()
        for tile in self.parts(x, y, w, h, 16):
            colors = list(dict.fromkeys(p for row in tile for p in row))
            back = colors[0]
            runs = [(c, r, color, len(list(group))) for r, row in enumerate(tile) for color, items in itertools.groupby(enumerate(row), lambda i: i[1])
                    for group in [list(items)] for c in [group[0][0]] if color != back]
            if len(colors) == 1:
                out += b"\x02" + back + b"\0"
            elif len(runs) > 255:
                out += b"\x01" + b"".join(p + b"\0" for row in tile for p in row)
            elif len(colors) == 2:
                out += b"\x0e" + back + b"\0" + colors[1] + b"\0" + bytes([len(runs)])
                out += b"".join(bytes([c << 4 | r, n - 1 << 4]) for c, r, _, n in runs)
            else:
                out += b"\x1a" + back + b"\0" + bytes([len(runs)])
                out += b"".join(color + bytes([0, c << 4 | r, n - 1 << 4]) for c, r, color, n in runs)
        return bytes(out)

    def raw(self, x, y, w, h):
        return b"".join(bytes(self.rows[r][c * 3:c * 3 + 3]) + b"\0" for r in range(y, y + h) for c in range(x, x + w))

    def scroll(self, up):
        """Mueve el interior de la ventana y devuelve de dónde a dónde, y lo que quedó por pintar."""
        x, y, w, h = self.width // 4, self.height // 5 + 40, self.width // 2, self.height // 2 - 40
        old = [bytes(self.rows[r][x * 3:(x + w) * 3]) for r in range(y, y + h)]
        step = 24
        for i in range(h - step):
            self.rows[y + i + (step if up else 0)][x * 3:(x + w) * 3] = old[i + (0 if up else step)]
        blank = self.box(x, y if up else y + h - step, w, step, (0xF3, 0xE9, 0xDC))
        return (x, y if up else y + step, x, y + step if up else y, w, h - step), blank


def serve(conn, desktop, password):
    stream = conn.makefile("rb")

    def take(size):
        data = stream.read(size)
        if data is None or len(data) < size:
            raise EOFError
        return data

    conn.sendall(b"RFB 003.008\n")
    take(12)
    conn.sendall(b"\x01\x02" if password else b"\x01\x01")
    take(1)
    if password:
        challenge = os.urandom(16)
        conn.sendall(challenge)
        if take(16) != answer(challenge, password):
            desktop.note("clave incorrecta")
            conn.sendall(struct.pack(">II", 1, 5) + b"error")
            return
    conn.sendall(bytes(4))
    take(1)
    name = "Escritorio de prueba".encode()
    conn.sendall(struct.pack(">HH", desktop.width, desktop.height) + bytes(16) + struct.pack(">I", len(name)) + name)
    desktop.note("entró")
    packer = zlib.compressobj(1)
    dirty, moved, asked, arrow = [], [], False, True
    turn = itertools.cycle((0, 1, 2))

    def send():
        nonlocal asked, arrow
        if not asked or not (dirty or moved or arrow):
            return
        body, count = b"", 0
        if arrow:  # Una flecha blanca de 12 × 18 con su máscara.
            shape = [min(i + 1, 12) if i < 12 else max(0, 6 - (i - 12)) for i in range(18)]
            pixels = b"".join((b"\xff\xff\xff\0" if 0 < c < n - 1 else b"\x20\x20\x20\0") for n in shape for c in range(12))
            mask = b"".join(struct.pack(">H", (0xFFFF << 16 - n) & 0xFFFF) for n in shape)
            body += struct.pack(">HHHHi", 0, 0, 12, 18, -239) + pixels + mask
            count, arrow = 1, False
        for fx, fy, x, y, w, h in moved:
            body += struct.pack(">HHHHiHH", x, y, w, h, 1, fx, fy)
            count += 1
        for x, y, w, h in dirty:
            # La imagen completa va en tres franjas. Un cambio pequeño alterna la forma.
            bands = [(0, y, h - 128), (1, y + h - 128, 96), (2, y + h - 32, 32)] if h > 256 else [(next(turn), y, h)]
            for way, top, height in bands:
                body += struct.pack(">HHHHi", x, top, w, height, (16, 5, 0)[way])
                if way == 0:
                    data = packer.compress(desktop.zrle(x, top, w, height)) + packer.flush(zlib.Z_SYNC_FLUSH)
                    body += struct.pack(">I", len(data)) + data
                else:
                    body += desktop.hextile(x, top, w, height) if way == 1 else desktop.raw(x, top, w, height)
                count += 1
        moved.clear()
        dirty.clear()
        asked = False
        conn.sendall(struct.pack(">BxH", 0, count) + body)

    while True:
        kind = take(1)[0]
        if kind == 0:
            take(19)
        elif kind == 2:
            take(struct.unpack(">xH", take(3))[0] * 4)
        elif kind == 3:
            again, x, y, w, h = struct.unpack(">BHHHH", take(9))
            asked = True
            if not again:
                dirty[:] = [(0, 0, desktop.width, desktop.height)]
            send()
        elif kind == 4:
            down, symbol = struct.unpack(">BxxI", take(7))
            desktop.note(f"tecla {symbol:x} {down}")
            if symbol == 0xFFC9 and down:
                with open(desktop.log + ".bgr", "wb") as out:
                    out.write(b"".join(desktop.rows))
                desktop.note(f"imagen {desktop.width} {desktop.height}")
        elif kind == 5:
            mask, x, y = struct.unpack(">BHH", take(5))
            with desktop.lock:
                turned = mask & 24 & ~desktop.buttons
                changed = desktop.pointer(mask, x, y)
                if turned:
                    way, blank = desktop.scroll(bool(turned & 8))
                    # Mover solo sirve si la otra parte ya tiene lo de antes.
                    if asked and not dirty and not moved:
                        moved.append(way)
                        dirty.append(blank)
                    else:
                        dirty.append((way[0], min(way[1], way[3]), way[4], way[5] + 24))
            if changed:
                dirty.append(changed)
            send()
        elif kind == 6:
            take(struct.unpack(">xxxI", take(7))[0])
        else:
            return


def main():
    port, password, log = int(sys.argv[1]), sys.argv[2], sys.argv[3]
    size = [int(v) for v in sys.argv[4:6]] or [1280, 720]
    desktop = Desktop(*size, log)
    server = socket.create_server(("127.0.0.1", port))
    print("listo", port, flush=True)

    def client(conn):
        with conn:
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            try:
                serve(conn, desktop, password)
            except (EOFError, OSError):
                pass
        desktop.note("salió")

    while True:
        threading.Thread(target=client, args=(server.accept()[0],), daemon=True).start()


if __name__ == "__main__":
    main()
