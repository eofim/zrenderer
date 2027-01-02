#!/usr/bin/env python3
"""python scripts/entrada_test.py"""
import os
import sqlite3
import struct
import tempfile

import entrada
import novidades


def lub(title, subtitle):
    """mapTbl = {["a.rsw"] = {signName = {subTitle=..., mainTitle=...}, backgroundBmp = "village"}}, compilado"""
    texts = [b"mapTbl", b"a.rsw", b"signName", b"subTitle", subtitle, b"mainTitle", title, b"backgroundBmp", b"village"]
    string = lambda text: struct.pack("<I", len(text) + 1) + text + b"\0"
    put = lambda table, key, value: 9 | table << 6 | value << 14 | (key | 256) << 23
    code = [10, 10 | 1 << 6, 10 | 2 << 6, put(2, 3, 4 | 256), put(2, 5, 6 | 256), put(1, 2, 2), put(1, 7, 8 | 256), put(0, 1, 1), 7, 30]
    return (b"\x1bLua\x51\0\1\4\4\4\x08\0" + string(b"@x") + bytes(12) + struct.pack(f"<I{len(code)}I", len(code), *code) +
            struct.pack("<I", len(texts)) + b"".join(b"\4" + string(text) for text in texts))


def mp3(sound, **tags):
    frames = b"".join(name.encode() + struct.pack(">IH", len(text) + 1, 0) + b"\3" + text.encode() for name, text in tags.items())
    return b"ID3\3\0\0" + bytes((0, 0, len(frames) >> 7, len(frames) & 127)) + frames + sound


with tempfile.TemporaryDirectory() as folder:
    slim, servers = novidades.load_slim(), []
    for name, title, song in (("latam", "Capitólio", mp3(b"\xff\xfbsom")), ("kro", "프론테라", mp3(b"\xff\xfbsom", TIT2="Tema", TALB="Disco", TYER="2001"))):
        client = os.path.join(folder, name)
        os.makedirs(os.path.join(client, "System"))
        os.mkdir(os.path.join(client, "BGM"))
        with open(os.path.join(client, "System", "mapInfo_ptBR.lub" if name == "latam" else "mapInfo_true.lub"), "wb") as file:
            file.write(lub(title.encode("cp1252" if name == "latam" else "cp949"), b""))
        with open(os.path.join(client, "BGM", "08.mp3"), "wb") as file:
            file.write(song)
        with open(os.path.join(client, "BGM", "sobra.mp3"), "wb") as file:
            file.write(b"\xff\xfbsobra")
        slim.write_grf(os.path.join(client, "data.grf"), {entrada.MUSIC: b"//b.rsw#bgm\\\\08.mp3#\r\na.rsw#bgm\\\\08.mp3#\r\n"}.items())
        servers.append({"id": name, "pasta": client, "grf": ["data.grf"], "iteminfo": []})
    db = sqlite3.connect(":memory:")
    db.execute("CREATE TABLE presence(server, kind, id)")
    db.executemany("INSERT INTO presence VALUES(?, 'map', ?)", [("latam", "a"), ("kro", "a"), ("kro", "b")])
    for _ in range(2):  # Rodar de novo não pode duplicar nem perder nada
        entrada.update(db, {"servidores": servers, "saida": folder})
    assert set(db.execute("SELECT * FROM map_titles")) == {("a", "pt", "Capitólio", "", "village"), ("a", "", "프론테라", "", "village")}
    # A mesma música nos dois vira um arquivo, com a etiqueta de quem tem, e o que nenhum mapa toca sai da pasta
    (file, title, info), = db.execute("SELECT * FROM tracks")
    assert (title, info) == ("Tema", "Disco / 2001") and os.listdir(os.path.join(folder, "bgm")) == [file]
    assert open(os.path.join(folder, "bgm", file), "rb").read() == b"\xff\xfbsom"
    assert set(db.execute("SELECT server, id, track FROM map_server")) == {("latam", "a", file), ("kro", "a", file), ("kro", "b", None)}
print("entrada ok")
