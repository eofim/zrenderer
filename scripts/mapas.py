#!/usr/bin/env python3
"""Junta em um GRF só os mapas 3D de todos os servidores, para o site mostrar e entregar um mapa por vez.

Uso:  python scripts/mapas.py servidores.json [mapa ...]     com mapas, gera só eles, para testar

Grava <saida>/mapas/mapas.grf. Entra só o que os mapas usam: .rsw, .gnd, .gat, modelos, texturas, água, sons e as tabelas de
efeitos. Se o client guarda os mapas em um GRF antigo (0x10x), ponha o nome dele em "mapas", no servidores.json.
O arquivo igual em vários servidores entra uma vez, em data\\. O que é diferente fica em <servidor>\\data\\. A lista de cada mapa
é mapas\\<servidor>\\<mapa>.txt: o nome no client, um tab e o nome neste GRF. Roda no Windows, como o patches.py.
"""
import json
import os
import re
import struct
import sys
import tempfile
import zlib

import novidades
import patches

UI = "data\\texture\\유저인터페이스\\"
WATER = "data\\texture\\워터\\water%d%02d.jpg"
EFFECTS = "data\\luafiles514\\lua files\\effecttool\\%s.lub"
ALIASES = "data\\resnametable.txt"
FOG = "data\\fogparametertable.txt"
IMAGE = re.compile(rb"[^\0-\x1f\"*<>|?:]+\.(?:bmp|tga|png|jpg)", re.IGNORECASE)


def text(raw):
    """Nome de um campo de tamanho fixo"""
    return raw.split(b"\0")[0].decode("cp949", "surrogateescape").replace("/", "\\").lower()


class Reader:
    def __init__(self, data):
        self.data, self.at = data, 0

    def take(self, layout):
        values = struct.unpack_from("<" + layout, self.data, self.at)
        self.at += struct.calcsize("<" + layout)
        return values if len(values) > 1 else values[0]

    def skip(self, size):
        self.at += size  # Em função, para somar depois de ler o tamanho, que também anda

    def string(self):
        return text(self.take(f"{self.take('I')}s"))


def read_rsw(data):
    """(.gnd, .gat, modelos, sons, tipo da água ou None)"""
    file = Reader(data)
    magic, major, minor = file.take("4sBB")
    version = major * 10 + minor
    if magic != b"GRSW":
        raise ValueError("não é um .rsw")
    build = file.take("I") if version >= 25 else 0
    if version >= 22:
        file.take("B")
    file.take("40s")
    ground, walk = text(file.take("40s")), text(file.take("40s"))
    if version >= 14:
        file.take("40s")
    water = None
    if version < 26:
        water = 0
        if version >= 13:
            file.take("f")
        if version >= 18:
            water = file.take("ifff")[0]
        if version >= 19:
            file.take("i")
    if version >= 15:
        file.take("ii6f")
    if version >= 17:
        file.take("f")
    if version >= 16:
        file.take("4i")
    if version >= 27 and build >= 221:
        file.skip(4 * file.take("I"))
    models, sounds = set(), set()
    for _ in range(file.take("I")):
        kind = file.take("i")
        if kind == 1:
            if version >= 13:
                file.take("40sifi")
            if version >= 26 and build >= 186:
                file.take("B")
            if version >= 27:
                file.take("i")
            models.add(text(file.take("80s")))
            file.take("80s9f")
        elif kind == 2:
            file.take("80s3f3if")
        elif kind == 3:
            sounds.add(text(file.take("80s80s")[1]))
            file.take("4f2if")
            if version >= 20:
                file.take("f")
        elif kind == 4:
            file.take("80s3fi5f")
        else:
            raise ValueError(f".rsw {major}.{minor} com um objeto desconhecido: {kind}")
    return ground, walk, models, sounds, water


def read_gnd(data):
    """(texturas, tipos da água)"""
    file = Reader(data)
    magic, major, minor, width, height, _, count, length = file.take("4sBBIIfII")
    if magic != b"GRGN":
        raise ValueError("não é um .gnd")
    textures = {text(file.take(f"{length}s")) for _ in range(count)}
    waters = set()
    if major * 10 + minor >= 18:
        count, x, y, cell = file.take("4I")
        file.skip(count * x * y * cell * 4)
        file.skip(file.take("I") * 40)
        file.skip(width * height * 28)
        waters.add(file.take("fifffi")[1])
        columns, rows = file.take("II")
        if major * 10 + minor >= 19:
            waters |= {file.take("fifffi")[1] for _ in range(columns * rows)}
    return textures, waters


def read_rsm(data):
    """Texturas do modelo"""
    file = Reader(data)
    magic, major, minor = file.take("4sBB")
    if magic not in (b"GRSM", b"GRSX"):
        raise ValueError("não é um .rsm")
    file.take("ii")
    if major < 2:
        file.take("B16s" if minor >= 4 else "16s")
        return {text(file.take("40s")) for _ in range(file.take("I"))}
    file.take("Bf")
    textures = {file.string() for _ in range(file.take("I"))} if minor <= 2 else set()
    for _ in range(file.take("I")):
        file.string()
    for _ in range(file.take("I") if minor > 2 else 0):
        file.string(), file.string()
        textures |= {file.string() for _ in range(file.take("I"))}
        file.take("12f")
        file.skip(file.take("I") * 12)
        file.skip(file.take("I") * 12)
        for _ in range(file.take("I")):
            file.skip(file.take("I"))
        for _ in range(3):  # Quadros de tamanho, rotação e posição
            file.skip(file.take("I") * 20)
        for _ in range(file.take("I")):
            file.take("i")
            for _ in range(file.take("I")):
                file.take("i")
                file.skip(file.take("I") * 8)
    return textures


class Client:
    """Os arquivos de um servidor, o primeiro GRF que tem vence"""

    def __init__(self, slim, server, lib, folder):
        self.slim, self.files, self.aliases, self.open = slim, {}, {}, {}
        interface = UI.encode("cp949").decode("cp1252")
        names = (r"^data\\((?!" + re.escape(interface[5:]) + r")(texture|model|wav)\\|[^\\]+\.(rsw|gnd|gat|txt)$|"
                 r"luafiles514\\lua files\\effecttool\\)")
        for number, path in enumerate(novidades.sources(server)[0]):
            old = False
            with open(path, "rb") as file:
                for name, packed, _, real, flags, start in slim.read_table(file):
                    key = name.decode("cp949", "surrogateescape").replace("/", "\\").lower()
                    if flags & 1 and key not in self.files and self.wanted(key):
                        self.files[key] = (path, start, packed, real) if flags == 1 else None
                        old = old or flags != 1
            if old:
                output = os.path.join(folder, f"{server['id']}-{number}.bin")
                patches.unpack(lib, path, output, "-OnlyOld", names)
                for name, start, size in patches.entries(output):
                    if self.files.get(name.lower(), 0) is None:
                        self.files[name.lower()] = output, start, None, size
        for name in server.get("mapas", []):  # GRFs 0x10x, que o grf-slim.py não lê. Valem só para o que falta nos outros
            output = os.path.join(folder, f"{server['id']}-{name}.bin")
            patches.unpack(lib, os.path.join(server["pasta"], name), output, "-OnlyNames", names)
            for name, start, size in patches.entries(output):
                if self.wanted(name.lower()):
                    self.files[name.lower()] = self.files.get(name.lower()) or (output, start, None, size)
        for line in (self.read(ALIASES) or b"").decode("cp949", "surrogateescape").lower().replace("/", "\\").splitlines():
            parts = line.strip().split("#")
            if len(parts) > 2:
                self.aliases[parts[0]] = parts[1]

    @staticmethod
    def wanted(key):
        return (key.startswith(("data\\texture\\", "data\\model\\", "data\\wav\\", EFFECTS[:-6])) and not key.startswith(UI) or
                key.count("\\") == 1 and key.endswith((".rsw", ".gnd", ".gat")) or key in (ALIASES, FOG))

    def find(self, folder, name):
        """Onde está o arquivo. O resnametable.txt empresta o de outro nome"""
        for option in (name, self.aliases.get(name)):
            if option and self.files.get(folder + option):
                return folder + option
        return None

    def raw(self, key):
        path, start, packed, real = self.files[key]
        file = self.open.get(path) or self.open.setdefault(path, open(path, "rb"))
        file.seek(start)
        return self.slim.read_exact(file, real if packed is None else packed)

    def read(self, key):
        if not self.files.get(key):
            return None
        data = self.raw(key)
        return data if self.files[key][2] is None or not self.files[key][3] else zlib.decompress(data)

    def packed(self, key):
        """(tamanho, soma do conteúdo) e uma função que o entrega comprimido"""
        data, (_, _, packed, real) = self.raw(key), self.files[key]
        if packed is None:
            return (real, zlib.adler32(data)), lambda: zlib.compress(data)
        # Os últimos 4 bytes do zlib são a soma do conteúdo: não precisa abrir para comparar
        return (real, int.from_bytes(data[-4:], "big") if real else 1), lambda: data

    def close(self):
        for file in self.open.values():
            file.close()


class Writer:
    """GRF 0x300, que passa de 4 GB"""

    def __init__(self, path):
        self.path, self.file, self.table, self.stored = path, open(path + ".part", "wb"), [], {}
        self.file.write(bytes(46))

    def add(self, server, key, identity, content):
        """Devolve o nome com que o arquivo ficou"""
        for name in (key, f"{server}\\{key}"):
            if self.stored.get(name) == identity:
                return name
            if name not in self.stored:
                break
        data = content()
        self.stored[name] = identity
        self.table.append(name.encode("cp949", "surrogateescape") + b"\0" +
                          struct.pack("<IIIBQ", len(data), len(data), identity[0], 1, self.file.tell() - 46))
        self.file.write(data)
        return name

    def close(self):
        end, table = self.file.tell(), b"".join(self.table)
        packed = zlib.compress(table)
        self.file.write(bytes(4) + struct.pack("<II", len(packed), len(table)) + packed)
        self.file.seek(0)
        self.file.write(struct.pack("<30sQII", b"Event Horizon", end - 46, len(self.table), 0x300))
        self.file.close()
        os.replace(self.path + ".part", self.path)


def files_of(client, name, cache):
    """[(nome no client, onde está)] de um mapa e o que faltou"""
    found, missing = {}, set()

    def want(folder, name):
        key = client.find(folder, name) if name else None
        if key:
            found[folder + name] = key
        elif name:
            missing.add(folder + name)
        return key

    def parsed(read, key):
        place = read, *client.files[key]
        if place not in cache:
            try:
                cache[place] = read(client.read(key))
            except (ValueError, struct.error, zlib.error) as error:
                print(f"  {key}: {error}", file=sys.stderr)
                cache[place] = None
        return cache[place]

    world = parsed(read_rsw, want("data\\", name + ".rsw"))
    if not world:
        return None, missing
    ground, walk, models, sounds, water = world
    # O client procura o .gnd e o .gat pelo nome do mapa. O nome de dentro do .rsw serve quando eles não existem
    key = want("data\\", name + ".gnd") or want("data\\", ground)
    want("data\\", name + ".gat") or want("data\\", walk)
    textures, waters = (key and parsed(read_gnd, key)) or (set(), set())
    for model in models:
        key = want("data\\model\\", model)
        textures = textures | ((key and parsed(read_rsm, key)) or set())
    for texture in textures:
        want("data\\texture\\", texture)
    for kind in waters or {water}:
        for frame in range(32):
            key = WATER % (kind or 0, frame)
            if client.files.get(key):
                found[key] = key
    for sound in sounds:
        want("data\\wav\\", sound)
    if client.files.get(EFFECTS % name):
        key = found[EFFECTS % name] = EFFECTS % name
        for image in IMAGE.findall(client.read(key)):
            want("data\\texture\\", text(image))
    return found, missing


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    with open(sys.argv[1], encoding="utf-8") as file:
        config = json.load(file)
    only, slim = {name.lower() for name in sys.argv[2:]}, novidades.load_slim()
    patches.update_all(slim, config)
    target = os.path.join(config["saida"], "mapas")
    os.makedirs(target, exist_ok=True)
    writer = Writer(os.path.join(target, "teste.grf" if only else "mapas.grf"))
    for server in config["servidores"]:
        with tempfile.TemporaryDirectory(dir=target) as folder:
            client, cache, done, lost = Client(slim, server, config["ropatch"], folder), {}, 0, set()
            names = sorted(key[5:-4] for key in client.files if key.endswith(".rsw") and client.files[key])
            kept = {}
            for name in names:
                if only and name not in only:
                    continue
                found, missing = files_of(client, name, cache)
                lost |= missing
                if not found:
                    continue
                for key in found.values():
                    if key not in kept:
                        kept[key] = writer.add(server["id"], key, *client.packed(key))
                listing = "".join(f"{shown}\t{kept[key]}\n" for shown, key in sorted(found.items())).encode("cp949", "surrogateescape")
                writer.add(server["id"], f"mapas\\{server['id']}\\{name}.txt", (len(listing), zlib.adler32(listing)),
                           lambda: zlib.compress(listing))
                done += 1
            client.close()
            print(f"{server['nome']:<14}{done:>5} mapas  {writer.file.tell() / 2**20:>6.0f} MB até aqui  "
                  f"{len(lost)} arquivos citados não existem no client", flush=True)
    writer.close()
    print(f"Pronto: {writer.path}")


if __name__ == "__main__":
    main()
