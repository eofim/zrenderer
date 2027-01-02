#!/usr/bin/env python3
"""O que o jogo mostra e toca quando alguém entra em um mapa: o letreiro com o nome da cidade, a música e o tamanho.

Uso:  python scripts/entrada.py servidores.json     o novidades.py também chama este script quando um client muda

Grava no banco do site as tabelas map_titles, map_server e tracks, e em <saida>/bgm as músicas, que vão para midia/bgm do site.
A mesma música em vários servidores vira um arquivo só. O nome, o álbum e o ano vêm da etiqueta do próprio .mp3.
O tamanho do mapa vem do mapas.grf: rode antes o mapas.py.
"""
import json
import os
import re
import sqlite3
import struct
import sys
import zlib
from hashlib import md5

import novidades

# O "codificacao" do servidores.json vale para todos os textos, e no thRO só os letreiros novos estão em tailandês
ENCODINGS = {"thro": "cp874"}
LANGS = {"pt": "ptBR", "en": "enUS", "es": "esES"}
MUSIC = "data\\mp3nametable.txt"
SCHEMA = """
DROP TABLE IF EXISTS map_titles; DROP TABLE IF EXISTS map_server; DROP TABLE IF EXISTS tracks;
CREATE TABLE map_titles(id TEXT, lang TEXT, title TEXT, subtitle TEXT, frame TEXT, PRIMARY KEY(id, lang)) WITHOUT ROWID;
CREATE TABLE map_server(server TEXT, id TEXT, track TEXT, width INT, height INT, PRIMARY KEY(id, server)) WITHOUT ROWID;
CREATE TABLE tracks(file TEXT PRIMARY KEY, title TEXT, info TEXT) WITHOUT ROWID;
"""


def read_lub(data):
    """As tabelas globais de um .lub compilado que só monta tabelas, como o mapInfo. Textos em bytes"""
    at = 12

    def take(layout):
        nonlocal at
        value, = struct.unpack_from("<" + layout, data, at)
        at += struct.calcsize("<" + layout)
        return value

    def string():
        return take(f"{take('I')}s")[:-1]

    if data[:6] != b"\x1bLua\x51\0":
        raise ValueError("não é um .lub do Lua 5.1")
    string()
    take("12s")
    code = [take("I") for _ in range(take("I"))]
    constants = []
    for _ in range(take("I")):
        kind = take("B")
        constants.append(string() if kind == 4 else take("d") if kind == 3 else take("B") == 1 if kind == 1 else None)
    registers, tables, rk = {}, {}, lambda n: constants[n & 255] if n & 256 else registers.get(n)
    for step in code:
        a, c, b = step >> 6 & 255, step >> 14 & 511, step >> 23
        operation = step & 63
        if operation == 1:
            registers[a] = constants[step >> 14]
        elif operation == 2:
            registers[a] = b == 1
        elif operation == 7:
            tables[constants[step >> 14]] = registers.get(a)
        elif operation == 9:
            registers[a][rk(b)] = rk(c)
        elif operation == 10:
            registers[a] = {}
        elif operation == 30:
            break
        elif operation != 36:  # 36 cria uma função, que não interessa
            raise ValueError(f"instrução desconhecida no .lub: {operation}")
    return tables


def read_signs(path, encoding):
    """{mapa: (título, subtítulo, moldura)}"""
    with open(path, "rb") as file:
        tables = read_lub(file.read())
    signs = {}
    for name, entry in (tables.get(b"mapTbl") or tables.get(b"mapTbl_string") or {}).items():
        sign = entry.get(b"signName") or {}
        text = lambda key: novidades.decode(sign.get(key) or b"", encoding).strip()
        frame = entry.get(b"backgroundBmp") or b""
        signs[name.decode("latin-1").lower().removesuffix(".rsw")] = text(b"mainTitle"), text(b"subTitle"), frame.decode("latin-1").lower()
    return signs


def system_file(server, name):
    folder = os.path.join(server["pasta"], "System")
    return next((os.path.join(folder, file) for file in os.listdir(folder) if file.lower() == name.lower()), None)


def all_signs(servers, own):
    """{(mapa, idioma): (título, subtítulo)} e {mapa: moldura}. Sem idioma é o texto original. O primeiro servidor vence"""
    titles, frames = {}, {}
    for server in servers:
        files = [(lang, system_file(server, f"mapInfo_{suffix}.lub")) for lang, suffix in LANGS.items()]
        main = system_file(server, "mapInfo_true.lub") or system_file(server, "mapInfo.lub")
        # Sem um arquivo por idioma, o texto principal é o do idioma do servidor, se ele estiver em "textos"
        files.append((own.get(server["id"], "") if not any(path for _, path in files) else "", main))
        for lang, path in files:
            for name, (title, subtitle, frame) in (read_signs(path, server.get("codificacao") or ENCODINGS.get(server["id"]) or ("cp1252" if lang else "cp949")) if path else {}).items():
                if title or subtitle:
                    titles.setdefault((name, lang), (title or subtitle, subtitle if title else ""))
                if frame:
                    frames.setdefault(name, frame)
    return titles, frames


def read_tags(data):
    """Etiqueta ID3v2 do .mp3: {campo: texto}, e onde começa o som"""
    if data[:3] != b"ID3":
        return {}, 0
    size = lambda raw: raw[0] << 21 | raw[1] << 14 | raw[2] << 7 | raw[3]
    end, at, tags = 10 + size(data[6:10]), 10, {}
    while at + 10 < end and data[3] > 2 and data[at]:
        length = size(data[at + 4:at + 8]) if data[3] == 4 else int.from_bytes(data[at + 4:at + 8], "big")
        value = data[at + 10:at + 10 + length]
        if data[at:at + 1] == b"T" and value and value[0] < 4:
            encoding = ("cp949", "utf-16", "utf-16-be", "utf-8")[value[0]]
            tags[data[at:at + 4].decode("latin-1")] = value[1:].decode(encoding, "replace").split("\0")[0].strip()
        at += 10 + length
    return tags, end


def read_music(server):
    """{mapa: nome do .mp3}, do primeiro GRF que tem a tabela"""
    for path in novidades.sources(server)[0]:
        table = novidades.read_grf(path, {MUSIC}, raw=True)[1].get(MUSIC)
        if table:
            break
    else:
        return {}
    music = {}
    for line in table.decode("latin-1").lower().splitlines():
        parts = line.split("#")
        if len(parts) > 1 and not line.startswith("//"):
            file = re.split(r"[\\/]+", parts[1].strip())[-1]
            music.setdefault(parts[0].strip().removesuffix(".rsw"), file if file.endswith(".mp3") else file + ".mp3")
    return music


def store_music(server, folder, tracks):
    """Copia as músicas do servidor sem a etiqueta e devolve {nome do .mp3: arquivo}"""
    source, files = os.path.join(server["pasta"], "BGM"), {}
    for name in os.listdir(source) if os.path.isdir(source) else []:
        if not name.lower().endswith(".mp3"):
            continue
        with open(os.path.join(source, name), "rb") as file:
            data = file.read()
        tags, start = read_tags(data)
        sound = (data[start:-128] if data[-128:-125] == b"TAG" else data[start:]).strip(b"\0")
        if not sound:
            continue
        file = files[name.lower()] = md5(sound).hexdigest()[:12] + ".mp3"
        info = " / ".join(filter(None, (tags.get("TALB"), tags.get("TYER") or tags.get("TDRC"), tags.get("TPE1"))))
        # Um servidor pode ter apagado a etiqueta que o outro manteve
        if not tracks.get(file, ("",))[0]:
            tracks[file] = tags.get("TIT2", ""), info
        path = os.path.join(folder, file)
        if not os.path.exists(path):
            with open(path + ".part", "wb") as output:
                output.write(sound)
            os.replace(path + ".part", path)
    return files


def map_sizes(slim, path):
    """{(servidor, mapa): (largura, altura)}, do começo do .gat de cada um"""
    if not os.path.isfile(path):
        print("Sem o mapas.grf, os mapas ficam sem o tamanho. Rode o mapas.py", file=sys.stderr)
        return {}
    sizes, known = {}, {}
    with open(path, "rb") as file:
        table = {name.decode("cp949", "surrogateescape"): (start, packed) for name, packed, _, _, _, start in slim.read_table(file)}
        for name, (start, packed) in table.items():
            if not name.startswith("mapas\\"):
                continue
            file.seek(start)
            listing = zlib.decompress(file.read(packed)).decode("cp949", "surrogateescape")
            gat = next((line.split("\t")[1] for line in listing.splitlines() if line.split("\t")[0].endswith(".gat")), None)
            if gat and gat not in known:
                file.seek(table[gat][0])
                head = zlib.decompressobj().decompress(file.read(min(table[gat][1], 256)), 14)
                known[gat] = struct.unpack_from("<II", head, 6) if head[:4] == b"GRAT" and len(head) == 14 else None
            if known.get(gat):
                sizes[tuple(name[6:-4].split("\\"))] = known[gat]
    return sizes


def update(db, config):
    servers, folder = config["servidores"], os.path.join(config["saida"], "bgm")
    os.makedirs(folder, exist_ok=True)
    own = {text["servidor"]: text["idioma"] for text in config.get("textos", []) if "iteminfo" not in text}
    titles, frames = all_signs(servers, own)
    sizes, tracks, rows = map_sizes(novidades.load_slim(), os.path.join(config["saida"], "mapas", "mapas.grf")), {}, []
    for server in servers:
        music, files = read_music(server), store_music(server, folder, tracks)
        for id, in db.execute("SELECT id FROM presence WHERE server=? AND kind='map'", (server["id"],)):
            rows.append((server["id"], id, files.get(music.get(id.lower())), *sizes.get((server["id"], id.lower()), (None, None))))
    used = {row[2] for row in rows}
    db.executescript(SCHEMA)
    with db:
        db.executemany("INSERT INTO map_titles VALUES(?,?,?,?,?)",
                       [(name, lang, *text, frames.get(name, "")) for (name, lang), text in titles.items()])
        db.executemany("INSERT INTO map_server VALUES(?,?,?,?,?)", rows)
        db.executemany("INSERT INTO tracks VALUES(?,?,?)", [(file, *text) for file, text in tracks.items() if file in used])
    size = sum(os.path.getsize(os.path.join(folder, file)) for file in tracks if file in used)
    print(f"Entrada nos mapas: {len({name for name, _ in titles})} letreiros, {sum(1 for row in rows if row[2])} de {len(rows)} mapas com música, "
          f"{len(used - {None})} músicas ({size / 2**20:.0f} MB)")
    for file in os.listdir(folder):
        if file.endswith(".mp3") and file not in used:
            os.remove(os.path.join(folder, file))  # Só este script grava nesta pasta


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    with open(sys.argv[1], encoding="utf-8") as file:
        config = json.load(file)
    import patches
    patches.update_all(novidades.load_slim(), config)
    db = sqlite3.connect(config["banco"])
    update(db, config)
    db.close()


if __name__ == "__main__":
    main()
