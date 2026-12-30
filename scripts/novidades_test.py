#!/usr/bin/env python3
"""python scripts/novidades_test.py"""
import os
import sqlite3
import struct
import tempfile

import novidades


def found(**kinds):
    return {kind: {id: (name, "c", "d", "") for id, name in kinds.get(kind, {}).items()} for kind in novidades.KINDS}


with tempfile.TemporaryDirectory() as folder:
    servers = []
    for id in ("a", "b"):
        os.makedirs(os.path.join(folder, id, "System"))
        for name in ("data.grf", "System/iteminfo.lub"):
            open(os.path.join(folder, id, name), "w").close()
        servers.append({"id": id, "nome": id, "pasta": os.path.join(folder, id), "grf": ["data.grf"],
                        "iteminfo": ["iteminfo.lub"]})
    a, b = servers
    db = sqlite3.connect(":memory:")
    db.executescript(novidades.SCHEMA)
    store = novidades.store
    name = lambda id: db.execute("SELECT name FROM assets WHERE kind='hat' AND id=?", (id,)).fetchone()[0]

    # A primeira leitura é o ponto de partida, a não ser que exista uma base
    assert store(db, servers, b, found(hat={"1": "b1", "2": "b2"}), {}) == {}
    assert store(db, servers, a, found(hat={"1": "a1", "3": ""}, npc={"50": "x"}), {"hat": {"1"}}) == {"hat": 1}
    assert name("1") == "a1" and name("2") == "b2"  # o servidor a tem prioridade

    # Só o que não existia é novo, e um texto vazio não apaga o que já havia
    assert store(db, servers, b, found(hat={"1": "x", "2": "b2", "3": "b3", "4": "b4"}), {}) == {"hat": 2}
    assert name("1") == "a1" and name("3") == "b3"
    assert db.execute("SELECT count(*) FROM updates WHERE baseline=0").fetchone()[0] == 2
    assert store(db, servers, b, found(hat={"1": "x", "2": "b2", "3": "b3", "4": "b4"}), {}) == {}

    # Sem nome em nenhum, a constante também é a do servidor com prioridade
    db.execute("DELETE FROM assets WHERE kind='npc'")
    hats = {"a": {"1": "a1", "3": ""}, "b": {"1": "x", "2": "b2", "3": "b3", "4": "b4"}}
    for server in (b, a, b):
        id = server["id"]
        store(db, servers, server, {**found(hat=hats[id]), "npc": {"50": ("", "de " + id, "", "")}}, {})
    assert db.execute("SELECT constant FROM assets WHERE kind='npc'").fetchone()[0] == "de a"

    db.execute("DELETE FROM presence WHERE kind='npc'")

    # O ID só na tabela de um e o sprite só no outro: ponto de partida na primeira vez, novidade nas seguintes
    where = lambda id: db.execute("SELECT p.server, u.baseline FROM presence p JOIN updates u ON u.id = p.update_id "
                                  "WHERE p.kind='hat' AND p.id=?", (id,)).fetchall()
    crossed = {"hat": {"1": ("a", "c", []), "70": ("b", "c70", [])}}
    assert novidades.store_crossed(db, servers, crossed) == 1 and where("70") == [("b", 1)]
    crossed["hat"]["71"] = ("b", "c71", [])
    assert novidades.store_crossed(db, servers, crossed) == 1 and where("71") == [("b", 0)]
    crossed["hat"]["72"] = ("b", "c72", [])
    assert novidades.store_crossed(db, servers, crossed, new_server=True) == 1 and where("72") == [("b", 1)]
    # Reler o servidor não apaga nem repete, a não ser que o sprite tenha saído
    assert store(db, servers, b, found(hat=hats["b"]), {}, crossed) == {} and where("70") == [("b", 1)]
    assert novidades.store_crossed(db, servers, crossed) == 0
    del crossed["hat"]["70"]
    store(db, servers, b, found(hat=hats["b"]), {}, crossed)
    assert where("70") == [] and where("71") == [("b", 0)]

    # O mesmo ID com outro sprite vira uma versão, sem virar novidade. Arquivo de outro nome e mesmo desenho não vira
    shown = {kind: {} for kind in novidades.VARIANT_IDS}
    shown["hat"] = {"1": "data/sprite/악세사리/남/남_x.spr", "2": "data/sprite/악세사리/남/남_y.spr"}
    entry = {**found(hat=hats["b"]), "file": {kind: {} for kind in novidades.VARIANT_IDS}}
    entry["file"]["hat"] = {"1": "data/sprite/악세사리/여/여_other.spr", "2": "data/sprite/악세사리/남/남_same.spr"}
    split = novidades.split_variants(entry, shown, lambda kind, file: {"other"} if "other" in file else {"same"})
    assert set(split["hat"]) == {"1@_other", "2", "3", "4"}
    assert store(db, servers, b, split, {}, crossed) == {} and where("1@_other") == [("b", 1)] and where("1") == [("a", 1)]
    assert novidades.store_variants(db) == 1 and novidades.store_variants(db) == 1
    assert db.execute("SELECT id, render FROM variants").fetchall() == [("1@_other", 910000)]
    novidades.write_variants(db, folder)
    tables = novidades.read_grf(os.path.join(folder, novidades.VARIANT_GRF),
                                {"data\\luafiles514\\lua files\\datainfo\\accname.lub"})[1]
    assert '[ACCESSORY_IDs.VARIANT_910000] = "_other"' in list(tables.values())[0]
    db.execute("INSERT INTO presence SELECT server, kind, '80@_z', update_id FROM presence WHERE kind='hat' AND id='1@_other'")
    assert novidades.store_crossed(db, servers, {"hat": {"80": ("a", "c80", [])}}) == 1 and where("80") == [("a", 1)]
    db.execute("DELETE FROM presence WHERE id='80@_z'")
    # O servidor volta a usar o sprite principal: a versão some
    assert store(db, servers, b, found(hat=hats["b"]), {}, crossed) == {} and novidades.store_variants(db) == 0
    assert where("1@_other") == [] and len(where("1")) == 2

    # Um client lido pela metade é recusado
    try:
        store(db, servers, b, found(hat={"1": "x"}), {})
        raise SystemExit("deveria recusar")
    except RuntimeError:
        pass

    # Outros idiomas: a primeira fonte vence, e só entra o que existe no banco
    source = novidades.text_sources({"textos": [{"idioma": "en", "servidor": "a"}]}, servers)[0][1]
    store_texts = [("en", source, found(hat={"1": "hat", "99": "x"})), ("en", {**source, "id": "b-en"}, found(hat={"1": "no", "2": "two"}))]
    novidades.store_texts(db, store_texts)
    assert dict(db.execute("SELECT id, name FROM texts WHERE lang='en'")) == {"1": "hat", "2": "two"}
    # Idade dos mapas: a primeira lista manda, e os que faltam entram perto dos vizinhos
    assert novidades.merge_ages([["c", "a"], ["d", "c", "b", "a", "z"]]) == ["d", "c", "b", "a", "z"]
    old = list("abcdefgh")
    assert novidades.merge_ages([old, ["new", "h", "a", "b", "c", "d"]])[2] == "new"  # o h relistado não o leva para o fim
    assert novidades.place_by_name(["1@ep21a", "izlude"], {"1@ep21c", "xyz"}) == ["1@ep21a", "1@ep21c", "izlude"]
    # Minimapa a partir do .gat: anda, não anda e água têm cores diferentes
    gat = b"GRAT\x01\x02" + struct.pack("<II", 3, 1) + b"".join(struct.pack("<4fI", 0, 0, 0, 0, kind) for kind in (0, 1, 3))
    image = novidades.draw_gat(gat)
    assert len(set(image[1078:1081])) == 3 and not novidades.is_blank(image)
    assert novidades.is_blank(image[:1078] + bytes(4))
    assert novidades.is_blank(image[:54] + b"\xff\0\xff\0\xfe\0\xff\0" + image[62:1078] + bytes((0, 1, 0, 0, 2)))
    # Textos na codificação do servidor
    items = {"1": {"name": '"<hex:8b8c>"', "description": ["a <hex:e381a8>"]}}
    novidades.decode_items(items, "cp932")
    assert items["1"] == {"name": b"\x8b\x8c".decode("cp932"), "description": ["a と"]}
    assert novidades.undo("夏日".encode("cp950").decode("cp1252"), "cp950") == "夏日"
print("ok")
