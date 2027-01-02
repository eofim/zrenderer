#!/usr/bin/env python3
"""Descobre o que cada servidor ganhou no GRF novo e atualiza o banco que o site lê.

Uso:  python scripts/novidades.py servidores.json            compara os clients se algum mudou desde a última vez
      python scripts/novidades.py servidores.json --render   também gera a pasta "client" para o zrenderer
      python scripts/novidades.py servidores.json --mapas    refaz a ordem e os minimapas sem esperar um client novo

O client é apenas lido. A primeira leitura de um servidor vira o ponto de partida; a partir da segunda, todo ID que
não existia vira novidade, com a data do arquivo. O exemplo da configuração é o servidores.example.json.
"""
import importlib.util
import json
import os
import re
import shutil
import sqlite3
import struct
import subprocess
import sys
import tempfile
import zlib
from array import array
from concurrent.futures import ThreadPoolExecutor
from datetime import date
from hashlib import sha256

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KINDS = ("item", "hat", "robe", "monster", "npc", "map")
# Tabelas de IDs avulsas, usadas como ponto de partida ("base" na configuração)
BASE_TABLES = {"accessoryid.lub": "hat", "spriterobeid.lub": "robe", "npcidentity.lub": "job"}
MAP_NAMES = "data\\mapnametable.txt"
RESOURCE_NAMES = "data\\resnametable.txt"
# IDs que nenhum client usa, para o zrenderer desenhar as versões. O NPC precisa ficar na faixa dos NPCs
VARIANT_IDS = {"npc": (19000, 19998), "monster": (900000, 909999), "hat": (910000, 919999), "robe": (920000, 929999)}
VARIANT_GRF = "client/variantes.grf"
MINIMAP_GRF = "client/minimapas.grf"
MINIMAPS = "data\\texture\\유저인터페이스\\map\\"

SCHEMA = """
CREATE TABLE IF NOT EXISTS servers(id TEXT PRIMARY KEY, name TEXT, position INT, signature TEXT, date TEXT);
CREATE TABLE IF NOT EXISTS updates(id INTEGER PRIMARY KEY, server TEXT, date TEXT, title TEXT, baseline INT);
CREATE TABLE IF NOT EXISTS assets(kind TEXT, id TEXT, number INT, name TEXT, constant TEXT, description TEXT,
    text_server TEXT, items TEXT, PRIMARY KEY(kind, id)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS presence(server TEXT, kind TEXT, id TEXT, update_id INT,
    PRIMARY KEY(kind, id, server)) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS presence_update ON presence(update_id, kind);
CREATE INDEX IF NOT EXISTS assets_number ON assets(kind, number);
CREATE TABLE IF NOT EXISTS texts(kind TEXT, id TEXT, lang TEXT, name TEXT, description TEXT,
    PRIMARY KEY(kind, id, lang)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS text_sources(id TEXT PRIMARY KEY, signature TEXT);
CREATE TABLE IF NOT EXISTS variants(kind TEXT, id TEXT, render INT UNIQUE, PRIMARY KEY(kind, id)) WITHOUT ROWID;
"""

# Executa os iteminfo do servidor e entrega os itens ao zrenderer. O Zero Global separa textos (tbl_string) e dados.
ITEMINFO = """
function C_MsgString() return "" end
local add, line, costume = AddItem, AddItemIdentifiedDesc, AddItemIsCostume
local seen = {}
-- Com raw, o texto que não é ASCII sai em hexadecimal: só o novidades.py sabe a codificação do servidor
local function hex(text)
    return "<hex:" .. text:gsub(".", function(char) return string.format("%%02x", char:byte()) end) .. ">"
end
local function load(files, raw)
    local function text(value) return raw and value:find("[\\128-\\255]") and hex(value) or value end
    tbl, tbl_string, tbl_data = nil, nil, nil
    for _, file in ipairs(files) do dofile(file) end
    if tbl_string and tbl_data then
        tbl = tbl_data
        for id, text in pairs(tbl_string) do
            for key, value in pairs(tbl[id] or {}) do text[key] = value end
            tbl[id] = text
        end
    end
    for id, item in pairs(tbl) do
        local resource, name = item.identifiedResourceName or "", item.identifiedDisplayName or ""
        -- O jRO traz só o nome: o arquivo vem do próximo servidor que tiver o item
        if type(id) == "number" and not seen[id] and (resource ~= "" or name ~= "") then
            seen[id] = resource ~= "" or nil
            add(id, item.unidentifiedDisplayName or "", item.unidentifiedResourceName or "",
                text(name), resource, item.slotCount or 0, item.ClassNum or 0)
            for _, value in ipairs(item.identifiedDescriptionName or {}) do line(id, text(value)) end
            costume(id, item.costume == true)
        end
    end
end
function main()
%s
    return true, "good"
end
"""


def within(number, *ranges):
    return any(first <= number <= last for first, last in ranges)


def is_job_kind(number, kind):
    """Mesmas faixas de isNPC e isMonster no resolver.d"""
    npc = within(number, (45, 999), (10001, 19999))
    return npc if kind == "npc" else not npc and number > 1000


def newest(paths):
    return date.fromtimestamp(max(os.path.getmtime(path) for path in paths)).isoformat()


def sources(server):
    grfs = [os.path.join(server["pasta"], name) for name in server["grf"]]
    items = [os.path.join(server["pasta"], "System", name) for name in server["iteminfo"]]
    for path in grfs + items:
        if not os.path.isfile(path):
            sys.exit(f"{server['id']}: não achei {path}")
    return grfs, items


def signature(server):
    grfs, items = sources(server)
    return ";".join(f"{os.path.getsize(path)}:{int(os.path.getmtime(path))}" for path in grfs + items) + server.get("codificacao", "")


def write_system(folder, servers, raw=False):
    """Pasta System com o iteminfo de um ou mais servidores, na ordem dada. O primeiro que tem o item vence."""
    system = os.path.join(folder, "System")
    calls = []
    for server in servers:
        target = os.path.join(system, "Oficiais", server["id"])
        os.makedirs(target, exist_ok=True)
        files = []
        for source, name in zip(sources(server)[1], server["iteminfo"]):
            name = os.path.basename(name)
            shutil.copyfile(source, os.path.join(target, name))
            files.append(f'"System/Oficiais/{server["id"]}/{name}"')
        calls.append(f"    load({{ {', '.join(files)} }}{', true' if raw and server.get('codificacao') else ''})")
    with open(os.path.join(system, "Iteminfo.lua"), "w", encoding="utf-8", newline="\n") as file:
        file.write(ITEMINFO % "\n".join(calls))
    return system


def export_crossed(servers, exporter):
    """Lê todos os clients como um só. Assim aparece o que tem o ID na tabela de um servidor e o sprite no GRF de outro.
    Devolve {tipo: {id: (servidor que tem o sprite, constante, itens)}} e a função que separa as versões de um ID."""
    owner, places = {}, {}
    slim = load_slim()
    for server in servers:
        for path in sources(server)[0]:
            with open(path, "rb") as file:
                for name, packed, _, _, flags, start in slim.read_table(file):
                    key = name.decode("cp949", "surrogateescape").replace("/", "\\").lower()
                    owner.setdefault(key, server["id"])
                    if key.startswith("data\\sprite\\"):
                        places.setdefault(key, (path, packed, flags, start))
    with tempfile.TemporaryDirectory() as folder:
        config = os.path.join(folder, "empty.conf")
        open(config, "w").close()
        grfs = [path for server in servers for path in sources(server)[0]]
        done = subprocess.run([exporter, f"--config={config}", "--grf=" + ",".join(grfs), "--mergeclients=true",
                               f"--systempath={write_system(folder, servers)}", f"--outdir={folder}"],
                              cwd=ROOT, capture_output=True)
        path = os.path.join(folder, "json", "assets.json")
        if not os.path.isfile(path):
            raise RuntimeError("Todos juntos: " + (done.stdout + done.stderr).decode("utf-8", "replace")[-1500:])
        with open(path, encoding="utf-8") as file:
            assets = json.load(file)

    robes = {}
    for key in places:
        if key.startswith("data\\sprite\\로브\\") and key.endswith(".spr"):
            robes.setdefault(key.split("\\")[3], []).append(key)

    def content(kind, file):
        """O que o sprite mostra. Um cifrado só é igual a ele mesmo."""
        if kind == "robe":
            keys = sorted(robes[sprite_name(kind, file)])
        else:
            stem = os.path.splitext(file.replace("/", "\\").lower())[0]
            keys = [key for key in (stem + ".spr", stem + ".act") if key in places]
        parts = []
        for key in keys:
            path, packed, flags, start = places[key]
            if flags != 1:
                parts.append(key.encode("utf-8", "surrogateescape"))
                continue
            with open(path, "rb") as source:
                source.seek(start)
                try:
                    parts.append(sha256(zlib.decompress(slim.read_exact(source, packed))).digest())
                except zlib.error:
                    parts.append(key.encode("utf-8", "surrogateescape"))  # Há clients oficiais com arquivos corrompidos
        return set(parts)

    shown = {kind: {id: entry["file"] for id, entry in assets[kind].items()} for kind in VARIANT_IDS}
    return ({kind: {id: (owner[entry["file"].replace("/", "\\").lower()], entry["name"], sorted(entry["items"]))
                    for id, entry in assets[kind].items()} for kind in VARIANT_IDS},
            lambda found: split_variants(found, shown, content))


def sprite_name(kind, file):
    """O nome como está na tabela do client: sem a pasta, e nos chapéus sem o 남 ou 여 do começo"""
    parts = file.lower().replace("\\", "/").split("/")
    if kind == "robe":
        return parts[3]
    name = os.path.splitext("/".join(parts[3:]))[0]
    return name.split("/")[-1][1:] if kind == "hat" else name


def base_id(kind, id):
    """O ID do jogo, sem a versão. Nos mapas o @ faz parte do nome."""
    return id.split("@")[0] if kind in VARIANT_IDS else id


def split_variants(found, shown, content):
    """Com o mesmo ID e outro sprite, o asset de um servidor vira outro: 3297@iro_atroce. O ID puro é o que todos
    juntos mostram."""
    result = dict(found)
    for kind in VARIANT_IDS:
        result[kind] = {}
        for id, entry in found[kind].items():
            file, main = found["file"][kind].get(id), shown[kind].get(id)
            name = sprite_name(kind, file) if file else ""
            same = not file or not main or name == sprite_name(kind, main)
            if not same:
                # A mesma capa pode ter arquivos de mais classes em um servidor
                one, other = content(kind, file), content(kind, main)
                same = one <= other or other <= one
            result[kind][id if same else f"{id}@{name}"] = entry
    return result


def store_variants(db):
    """Dá a cada versão um ID livre, que não muda mais: o zrenderer guarda as imagens por ID"""
    db.execute("DELETE FROM assets WHERE id LIKE '%@%' AND kind<>'map' "
               "AND NOT EXISTS (SELECT 1 FROM presence p WHERE p.kind=assets.kind AND p.id=assets.id)")
    for kind, (first, last) in VARIANT_IDS.items():
        free = (db.execute("SELECT max(render) FROM variants WHERE kind=?", (kind,)).fetchone()[0] or first - 1) + 1
        for (id,) in db.execute("SELECT id FROM assets a WHERE kind=? AND id LIKE '%@%' AND NOT EXISTS "
                                "(SELECT 1 FROM variants v WHERE v.kind=a.kind AND v.id=a.id) ORDER BY number, id", (kind,)).fetchall():
            if free > last:
                raise RuntimeError(f"Acabaram os IDs livres para as versões de {kind}")
            db.execute("INSERT INTO variants VALUES(?,?,?)", (kind, id, free))
            free += 1
    return db.execute("SELECT count(*) FROM assets WHERE id LIKE '%@%' AND kind<>'map'").fetchone()[0]


def write_variants(db, target):
    """Um GRF só com as tabelas das versões. É o último da lista, para não mudar nada dos outros."""
    tables = {"hat": ("accessoryid", "ACCESSORY_IDs", "accname", "AccNameTable"),
              "robe": ("spriterobeid", "SPRITE_ROBE_IDs", "spriterobename", "RobeNameTable"),
              "job": ("npcidentity", "jobtbl", "jobname", "JobNameTable")}
    files = []
    for group, (ids_file, ids, names_file, names) in tables.items():
        rows = db.execute("SELECT v.id, v.render, a.constant FROM variants v JOIN assets a ON a.kind=v.kind AND a.id=v.id "
                          "WHERE v.kind IN (?,?) ORDER BY v.render", ("npc", "monster") if group == "job" else (group, "")).fetchall()
        quote = lambda text: '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'
        texts = {
            ids_file: "VariantOf = VariantOf or {}\n" + ids + " = {\n" + "".join(f"\tVARIANT_{render} = {render},\n" for _, render, _ in rows) +
                      "}\n" + "".join(f"VariantOf[{render}] = {{ {id.split('@')[0]}, {quote(constant)} }}\n" for id, render, constant in rows),
            names_file: names + " = {\n" + "".join("\t[%s.VARIANT_%d] = %s,\n" % (ids, render, quote(id.split("@", 1)[1].replace("/", "\\")))
                                                 for id, render, _ in rows) + "}\n"}
        for name, text in texts.items():
            files.append((f"data\\luafiles514\\lua files\\datainfo\\{name}.lub", text.encode("cp949", "surrogateescape")))
    path = os.path.join(target, VARIANT_GRF)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    load_slim().write_grf(path, files)


def store_crossed(db, servers, crossed, new_server=False):
    """Grava, no servidor que tem o sprite, o que nenhum client mostra sozinho. Devolve quantos entraram."""
    # Na primeira vez, ou com um servidor recém-incluído, eles já existiam: não são novidades
    first = new_server or db.execute("PRAGMA user_version").fetchone()[0] == 0
    days = {server["id"]: newest(sources(server)[0]) for server in servers}
    updates, count = {}, 0
    for kind, entries in crossed.items():
        present = {row[0] for row in db.execute("SELECT id FROM presence WHERE kind=?", (kind,))}
        versions = {base_id(kind, id) for id in present if "@" in id}
        for id, (server, constant, items) in entries.items():
            if id in present:
                continue
            # Um ID que só existia como versão de outro servidor também não é novidade
            old = first or id in versions
            if (server, old) not in updates:
                row = db.execute("SELECT id FROM updates WHERE server=? AND baseline=? AND (baseline=1 OR date=?)",
                                 (server, int(old), days[server])).fetchone()
                updates[server, old] = row[0] if row else db.execute(
                    "INSERT INTO updates(server, date, baseline) VALUES(?,?,?)", (server, days[server], int(old))).lastrowid
            named = next((row for item in items for row in db.execute(
                "SELECT name, description FROM assets WHERE kind='item' AND id=? AND name<>''", (str(item),))), ("", ""))
            db.execute("INSERT INTO presence VALUES(?,?,?,?)", (server, kind, id, updates[server, old]))
            db.execute("REPLACE INTO assets VALUES(?,?,?,?,?,?,?,?)",
                       (kind, id, int(id), named[0], constant, named[1], server, ",".join(map(str, items))))
            count += 1
    db.execute("PRAGMA user_version=1")
    return count


def export(server, exporter):
    """Roda o zrenderer-dataexport e devolve {tipo: {id: (nome, constante, descrição, itens)}}"""
    with tempfile.TemporaryDirectory() as folder:
        system = write_system(folder, [server], raw=True)
        source = os.path.dirname(sources(server)[1][0])
        for name in os.listdir(source):
            if name.lower().startswith("mapinfo") and name.lower().endswith((".lub", ".lua")):
                shutil.copyfile(os.path.join(source, name), os.path.join(system, name))
        config = os.path.join(folder, "empty.conf")
        open(config, "w").close()
        grfs = sources(server)[0] + server.get("sprites", [])
        done = subprocess.run([exporter, f"--config={config}", "--grf=" + ",".join(grfs), f"--systempath={system}",
                               f"--outdir={folder}"], cwd=ROOT, capture_output=True)

        def read(name):
            path = os.path.join(folder, "json", name + ".json")
            if not os.path.isfile(path):
                output = (done.stdout + done.stderr).decode("utf-8", "replace")
                raise RuntimeError(f"{server['id']}: o zrenderer não gerou {name}.json\n{output[-1500:]}")
            with open(path, encoding="utf-8") as file:
                return json.load(file)

        items, assets, maps = read("items"), read("assets"), read("maps")
    if server.get("codificacao"):
        decode_items(items, server["codificacao"])
        decode_maps(maps, server)
    return collect(server, items, assets, maps)


def decode(raw, encoding):
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return raw.decode(encoding, "replace")


def decode_items(items, encoding):
    def fix(text):
        return re.sub(r"<hex:([0-9a-f]+)>", lambda match: decode(bytes.fromhex(match[1]), encoding), text)

    for item in items.values():
        # O jRO põe alguns nomes entre aspas
        item["name"] = re.sub(r'^"(.+)"$', r"\1", fix(item.get("name") or ""))
        item["description"] = [fix(line) for line in item.get("description") or []]


def undo(text, encoding):
    """Desfaz o palpite do zrenderer, que lê como coreano ou português. Devolve vazio se não der."""
    for guess in ("cp949", "cp1252"):
        try:
            return text.encode(guess).decode(encoding)
        except UnicodeError:
            pass
    return ""


def decode_maps(maps, server):
    """O zrenderer já entrega o nome com a codificação errada: o certo vem do mapnametable.txt"""
    names = {}
    for path in sources(server)[0]:
        for line in read_grf(path, {MAP_NAMES}, raw=True)[1].get(MAP_NAMES, b"").splitlines():
            parts = line.split(b"#")
            if len(parts) > 2:
                names.setdefault(parts[0].decode("latin-1").strip().lower(), decode(parts[1], server["codificacao"]).strip())
    for id, entry in maps.items():
        name = entry.get("displayName") or ""
        if not name.isascii():
            entry["displayName"] = names.get(id.lower()) or undo(name, server["codificacao"])


def collect(server, items, assets, maps):
    result = {kind: {} for kind in KINDS}
    result["file"] = {kind: {id: entry["file"] for id, entry in assets[kind].items() if entry.get("file")}
                      for kind in VARIANT_IDS}
    for id, item in items.items():
        result["item"][id] = (item.get("name") or "", item.get("resource") or "",
                              "\n".join(item.get("description") or []), "")
    if server.get("visuais_pelo_iteminfo"):
        # Tabelas de IDs cifradas: o iteminfo diz quais visuais existem
        for id, item in items.items():
            view, number = item.get("view") or 0, int(id)
            kind = ("robe" if within(number, (20500, 20999), (480000, 489999)) else
                    "hat" if within(number, (5000, 5999), (18500, 20499), (31000, 31999), (400000, 439999)) else None)
            if kind == "robe" and view >= 1000:
                kind = "hat"  # As capas têm IDs baixos: é um visual de cabeça vendido na faixa das capas
            if kind and view:
                entry = assets[kind].setdefault(str(view), {"name": item.get("resource") or "", "items": []})
                if number not in entry["items"]:
                    entry["items"].append(number)
    for kind in ("hat", "robe", "monster", "npc"):
        for id, entry in assets[kind].items():
            named = [items[str(item)] for item in sorted(entry["items"]) if items.get(str(item), {}).get("name")]
            text = named[0] if named else {}
            result[kind][id] = (text.get("name", ""), entry["name"], "\n".join(text.get("description") or []),
                                ",".join(map(str, sorted(entry["items"]))))
    if "45" in result["npc"]:
        result["npc"]["45"] = ("Portal", *result["npc"]["45"][1:])  # Efeito do client, sem nome nas tabelas
    for id in assets["map"]:
        result["map"][id] = ((maps.get(id + ".rsw") or {}).get("displayName") or "", id, "", "")
    return result


def read_base(folder):
    """IDs das tabelas avulsas de uma pasta, já descompiladas"""
    ids = {}
    for path, _, files in os.walk(folder):
        for name in files:
            kind = BASE_TABLES.get(name.lower())
            if kind:
                with open(os.path.join(path, name), encoding="latin-1") as file:
                    numbers = [int(number) for number in re.findall(r"=\s*(\d+)", file.read())]
                for target in ("npc", "monster") if kind == "job" else (kind,):
                    ids[target] = {str(number) for number in numbers if kind != "job" or is_job_kind(number, target)}
    return ids


def store(db, servers, server, found, base, crossed={}):
    """Compara com o que está no banco e grava. Devolve quantas novidades há por tipo."""
    name, grfs = server["id"], sources(server)
    since = {kind: dict(db.execute("SELECT id, update_id FROM presence WHERE server=? AND kind=?", (name, kind))) for kind in KINDS}
    known = {kind: set(ids) for kind, ids in since.items()}
    # Trocar de versão (3297 por 3297@iro_atroce) não é perder nem ganhar um ID
    has = {kind: {base_id(kind, id) for id in found[kind]} for kind in KINDS}
    contested = {kind: {id.split("@")[0] for id, in db.execute("SELECT id FROM assets WHERE kind=? AND id LIKE '%@%'", (kind,))} |
                 {id.split("@")[0] for id in found[kind] if "@" in id} for kind in VARIANT_IDS}
    # O sprite que ainda está aqui, com o ID só na tabela de outro servidor, não saiu
    lost = {kind: {id for id in known[kind] - found[kind].keys() if crossed.get(kind, {}).get(id, ("",))[0] != name
                   or id in has[kind]}
            for kind in KINDS}
    for kind in KINDS:
        # Um client lido pela metade não pode apagar o que já existe nem virar novidade na próxima vez.
        if len({id for id in lost[kind] if base_id(kind, id) not in has[kind]}) > len(known[kind]) * 0.2:
            raise RuntimeError(f"{name}: {kind} caiu de {len(known[kind])} para {len(found[kind])}. Nada foi gravado.")

    def add_update(day, baseline):
        return db.execute("INSERT INTO updates(server, date, baseline) VALUES(?,?,?)", (name, day, baseline)).lastrowid

    day = newest(grfs[0] + grfs[1])
    start = db.execute("SELECT id FROM updates WHERE server=? AND baseline=1", (name,)).fetchone()
    start = start[0] if start else add_update(server.get("base_data", day), 1)
    update, news = None, {}
    for kind in KINDS:
        before = known[kind] or base.get(kind)
        had = {base_id(kind, id): update for id, update in since[kind].items()}
        for id in found[kind]:
            if id in known[kind]:
                continue
            target = had.get(base_id(kind, id), start)
            if before and base_id(kind, id) not in (had or before):
                update = update or add_update(day, 0)
                target = update
                news[kind] = news.get(kind, 0) + 1
            db.execute("INSERT INTO presence VALUES(?,?,?,?)", (name, kind, id, target))
        db.executemany("DELETE FROM presence WHERE server=? AND kind=? AND id=?",
                       [(name, kind, id) for id in lost[kind]])

    # O texto vem do servidor que aparece primeiro na configuração. Sem texto, fica o de qualquer outro.
    rank = {entry["id"]: position for position, entry in enumerate(servers)}
    for kind in KINDS:
        current = {row[0]: row[1:] for row in db.execute(
            "SELECT id, name, constant, description, text_server, items FROM assets WHERE kind=?", (kind,))}
        for id, (title, constant, description, items) in found[kind].items():
            old = current.get(id)
            if old:
                items = ",".join(sorted(set(filter(None, (old[4] + "," + items).split(","))), key=int))
                # O texto de quem passou a ter outra versão do ID não serve mais para esta
                left = base_id(kind, id) in contested.get(kind, ()) and not db.execute(
                    "SELECT 1 FROM presence WHERE server=? AND kind=? AND id=?", (old[3], kind, id)).fetchone()
                old = old if not left else ("", "", "", "", old[4])
                first = rank.get(old[3], 99) < rank[name]
                keep = (old[0] and (first or not title)) or (first and not title)
                if keep:
                    title, constant, description, origin = old[0], old[1], old[2], old[3]
                else:
                    origin = name
            else:
                origin = name
            if old != (title, constant, description, origin, items):
                db.execute("REPLACE INTO assets VALUES(?,?,?,?,?,?,?,?)",
                           (kind, id, int(base_id(kind, id)) if base_id(kind, id).isdigit() else 0, title, constant, description, origin, items))
    db.execute("REPLACE INTO servers VALUES(?,?,?,?,?)", (name, server["nome"], rank[name], signature(server), day))
    return news


def text_sources(config, servers):
    """Os "textos" da configuração, cada um como um servidor que usa o iteminfo do outro idioma"""
    by_id = {server["id"]: server for server in servers}
    return [(text["idioma"], {**by_id[text["servidor"]], "iteminfo": by_id[text["servidor"]]["iteminfo"], **text,
                              "id": f"{text['servidor']}-{text['idioma']}"}) for text in config.get("textos", [])]


def store_texts(db, sources_found):
    """Refaz os textos dos outros idiomas. A primeira fonte que tem o nome vence."""
    known = {tuple(row) for row in db.execute("SELECT kind, id FROM assets")}
    db.execute("DELETE FROM texts")
    db.execute("DELETE FROM text_sources")
    for lang, source, found in sources_found:
        for kind in ("item", "hat", "robe", "map"):
            db.executemany("INSERT OR IGNORE INTO texts VALUES(?,?,?,?,?)",
                           [(kind, id, lang, text[0], text[2]) for id, text in found[kind].items()
                            if text[0] and (kind, id) in known])
        db.execute("INSERT INTO text_sources VALUES(?,?)", (source["id"], signature(source)))


def load_slim():
    spec = importlib.util.spec_from_file_location("grf_slim", os.path.join(ROOT, "scripts", "grf-slim.py"))
    slim = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(slim)
    return slim


def read_grf(path, wanted, raw=False):
    """Nomes dos arquivos do GRF e o texto dos que estão em wanted"""
    slim, names, texts = load_slim(), set(), {}
    with open(path, "rb") as file:
        for name, packed, _, _, flags, start in list(slim.read_table(file)):
            key = name.decode("cp949", "surrogateescape").replace("/", "\\").lower()
            names.add(key)
            if key in wanted and flags == 1:
                file.seek(start)
                data = zlib.decompress(slim.read_exact(file, packed))
                texts[key] = data if raw else data.decode("cp949", "replace")
    return names, texts


def merge_ages(tables):
    """Junta listas de mapas, cada uma do mais novo para o mais velho. A primeira manda. Um mapa que só está em outra
    entra perto dos cinco conhecidos que vêm depois dele: o do meio, porque há mapas antigos listados de novo."""
    order = []
    for table in tables:
        table = list(dict.fromkeys(table))
        place = {name: position for position, name in enumerate(order)}
        anchors, before = [], {}
        oldest = place.get(table[-1], len(order)) if table else 0  # Tudo na lista é mais novo que o último dela
        for name in reversed(table):
            if name in place:
                anchors = [place[name], *anchors[:4]]
            else:
                position = min(sorted(anchors)[(len(anchors) - 1) // 2], oldest) if anchors else len(order)
                before.setdefault(position, []).append(name)
        order = [item for position, name in enumerate([*order, None])
                 for item in (*reversed(before.get(position, ())), name) if item]
    return order


def place_by_name(order, names):
    """Fora das tabelas, 1@ep21c fica ao lado de 1@ep21a: o vizinho é o de começo mais parecido"""
    beside = {}
    for name in sorted(set(names) - set(order)):
        size, near = max(((len(os.path.commonprefix((name, other))), other) for other in order), default=(0, ""))
        if size >= 5 and size >= len(name) * 0.6:
            beside.setdefault(near, []).append(name)
    return [item for name in order for item in (name, *beside.get(name, ()))]


def store_map_ages(db, config, servers):
    """O mapnametable.txt recebe os mapas em ordem de lançamento. A posição vai para o number: maior é mais novo."""
    by_id, tables = {server["id"]: server for server in servers}, []
    for source in config.get("idade_dos_mapas", []):
        for path in sources(by_id[source["servidor"]])[0]:
            text = read_grf(path, {MAP_NAMES})[1].get(MAP_NAMES)
            if text:
                names = [line.split(".rsw#")[0].strip().lower() for line in text.splitlines()
                         if ".rsw#" in line and not line.startswith("//")]
                names = names if source["novos_no"] == "inicio" else names[::-1]
                if source.get("desde"):  # Antes deste mapa a tabela não segue a ordem de lançamento
                    names = names[:names.index(source["desde"]) + 1]
                tables.append(names)
                break
    maps = {row[0] for row in db.execute("SELECT id FROM assets WHERE kind='map'")}
    order = place_by_name([name for name in merge_ages(tables) if name in maps], maps)
    # Sem lugar nas tabelas, um mapa que chegou em uma atualização é o mais novo; os outros ficam no fim
    news = {row[0] for row in db.execute("SELECT p.id FROM presence p JOIN updates u ON u.id = p.update_id "
                                         "WHERE p.kind='map' AND u.baseline=0")} - set(order)
    order = sorted(news) + order
    db.execute("UPDATE assets SET number=0 WHERE kind='map'")
    db.executemany("UPDATE assets SET number=? WHERE kind='map' AND id=?",
                   [(len(order) - position, name) for position, name in enumerate(order)])
    return len(order), len(maps)


def is_blank(image):
    """Muitos minimapas do client são um .bmp de uma cor só, ou só de magenta, que o jogo não mostra"""
    start, header, bits = (*struct.unpack_from("<II", image, 10), struct.unpack_from("<H", image, 28)[0])
    width, height = struct.unpack_from("<ii", image, 18)
    end = start + (width * bits + 31) // 32 * 4 * abs(height)  # Há arquivos com bytes sobrando depois disto
    if bits == 8:
        colors = {image[14 + header + index * 4:][:3] for index in set(image[start:end])}
    else:
        step = bits // 8
        colors = {image[position:position + 3] for position in range(start, min(end, len(image)) - step + 1, step)}
    return len(colors) <= 1 or all(blue > 240 and green < 16 and red > 240 for blue, green, red in colors)


def draw_gat(data):
    """Um .bmp de 8 bits com o chão do .gat: cinza onde se anda, azul na água e escuro no resto. A inclinação dá o relevo."""
    width, height = struct.unpack_from("<II", data, 6)
    cell = (len(data) - 14) // (width * height)
    if data[:4] != b"GRAT" or cell != 20:
        return None
    types = data[30::20]
    heights = array("f", data[14:14 + width * height * 20])[::5]
    # O jogo sobe com valores menores. O índice da cor é o tipo do chão mais o relevo, de 0 a 63
    pixels = bytes((64 if kind & 15 in (0, 6) else 128 if kind & 15 in (2, 3, 4) else 0) +
                   max(0, min(63, 40 + int(4 * (before - here)))) if kind & 15 not in (1, 5) else 0
                   for kind, here, before in zip(types, heights, heights[:1] + heights[:-1]))
    colors = [(22, 18, 24)] * 64 + [(90 + i * 2, 88 + i * 2, 86 + i * 2) for i in range(64)] + \
             [(30 + i, 60 + i, 110 + i * 2) for i in range(64)] + [(0, 0, 0)] * 64
    palette = b"".join(bytes((blue, green, red, 0)) for red, green, blue in colors)
    padding = bytes(-width % 4)
    rows = b"".join(pixels[y * width:(y + 1) * width] + padding for y in range(height))
    return (b"BM" + struct.pack("<IHHI", 1078 + len(rows), 0, 0, 1078) +
            struct.pack("<IiiHHIIiiII", 40, width, height, 1, 8, 0, len(rows), 0, 0, 256, 0) + palette + rows)


def write_minimaps(servers, target):
    """Completa os minimapas em um GRF próprio, que vem antes dos outros. O client dá a um mapa a imagem de outro pelo resnametable.txt, e cada servidor
    tem o seu: aqui eles viram um só. O mapa que continua sem imagem, ou com uma em branco, é desenhado do .gat."""
    slim, files, aliases = load_slim(), {}, {}
    for server in servers:
        for path in sources(server)[0]:
            with open(path, "rb") as file:
                for name, packed, _, _, flags, start in slim.read_table(file):
                    key = name.decode("cp949", "surrogateescape").replace("/", "\\").lower()
                    if flags == 1 and (key.startswith(MINIMAPS) or key.endswith((".gat", ".rsw")) and key.count("\\") == 1):
                        files.setdefault(key, (path, packed, start))
            for line in read_grf(path, {RESOURCE_NAMES})[1].get(RESOURCE_NAMES, "").lower().replace("/", "\\").splitlines():
                parts = line.strip().split("#")
                if len(parts) > 2:
                    folder = "data\\texture\\" if parts[0].endswith(".bmp") else "data\\"
                    aliases.setdefault(folder + parts[0], []).append(folder + parts[1])

    def read(key):
        path, packed, start = files[key]
        with open(path, "rb") as file:
            file.seek(start)
            return zlib.decompress(slim.read_exact(file, packed))

    def find(key):
        return next((name for name in (key, *aliases.get(key, ())) if name in files), None)

    folder = os.path.join(target, "minimapas")  # Guarda os desenhos para a próxima vez
    os.makedirs(folder, exist_ok=True)
    lines, blank, drawn = [], {}, []
    for name in sorted(key[5:-4] for key in files if key.endswith(".rsw")):
        image, ground = find(f"{MINIMAPS}{name}.bmp"), find(f"data\\{name}.gat")
        if image and image not in blank:
            blank[image] = is_blank(read(image))
        output = os.path.join(folder, name + ".bmp")
        if image and not blank[image]:
            if os.path.exists(output):
                os.remove(output)  # O client passou a ter a imagem
            if image != f"{MINIMAPS}{name}.bmp":
                texture = MINIMAPS[len("data\\texture\\"):]
                lines.append(f"{texture}{name}.bmp#{image[len('data') + 9:]}#")
        elif ground:
            if not os.path.exists(output) and (drawing := draw_gat(read(ground))):
                with open(output, "wb") as file:
                    file.write(drawing)
            if os.path.exists(output):
                drawn.append(name)

    def content():
        yield RESOURCE_NAMES, ("\n".join(lines) + "\n").encode("cp949", "ignore")
        for name in drawn:
            with open(os.path.join(folder, name + ".bmp"), "rb") as file:
                yield f"{MINIMAPS}{name}.bmp", file.read()

    os.makedirs(os.path.join(target, "client"), exist_ok=True)
    slim.write_grf(os.path.join(target, MINIMAP_GRF), content())
    print(f"Minimapas: {len(lines)} de outro mapa, {len(drawn)} desenhados do .gat")


def render_client(servers, target, personal=None):
    """Junta o que o zrenderer usa de todos os servidores em uma pasta "client" """
    slim = load_slim()
    client = os.path.join(target, "client")
    os.makedirs(client, exist_ok=True)
    grfs = []
    for server in servers:
        for position, path in enumerate(sources(server)[0]):
            grfs.append((path, f"{server['id']}-{position}.grf"))
    sounds = slim.sprite_sounds([path for path, _ in grfs])
    seen, names = set(), []
    for path, name in grfs:
        output = os.path.join(client, name)
        count = slim.slim(path, output + ".part", seen, sounds)
        os.replace(output + ".part", output)
        names.append("client/" + name)
        print(f"{name:<16}{os.path.getsize(output) / 2**20:>7.0f} MB  {count} arquivos", flush=True)
    names = [MINIMAP_GRF, *names, VARIANT_GRF]
    write_system(client, servers)
    write_minimaps(servers, target)
    # O servidor procura esta pasta onde é iniciado
    shutil.copytree(os.path.join(ROOT, "resolver_data"), os.path.join(target, "resolver_data"), dirs_exist_ok=True)
    if os.name == "nt":
        for name in ("zrenderer-server.exe", "libcrypto-1_1-x64.dll", "libssl-1_1-x64.dll"):
            shutil.copy2(os.path.join(ROOT, "bin", name), target)
        with open(os.path.join(target, "ligar.bat"), "w", newline="\r\n") as file:
            file.write('@echo off\ncd /d "%~dp0"\nzrenderer-server.exe --config=zrenderer.oficiais.conf\npause\n')
    with open(os.path.join(target, "zrenderer.oficiais.conf"), "w", encoding="utf-8", newline="\n") as file:
        file.write("; Gerado pelo scripts/novidades.py\ngrf=" + ",".join(names) + "\noutdir=output-oficiais\n"
                   "enableUniqueFilenames=true\nreturnExistingFiles=true\n\n[server]\nhosts=127.0.0.1\nport=11011\n"
                   "tokenfile=accesstokens.conf\nsystempath=client/System\nmergeclients=true\nmapsgrf=mapas/mapas.grf\n" +
                   ("personalconfig=zrenderer.pessoal.conf\n" if personal else ""))
    if personal:
        sys.path.insert(0, os.path.join(ROOT, "scripts"))
        import pessoal
        pessoal.build(slim, personal, target, names)
    print(f"Pronto: {target}")


def main():
    arguments = [argument for argument in sys.argv[1:] if argument not in ("--render", "--mapas")]
    if len(arguments) != 1:
        sys.exit(__doc__)
    with open(arguments[0], encoding="utf-8") as file:
        config = json.load(file)
    if any("patches" in server for server in config["servidores"]):
        sys.path.insert(0, os.path.join(ROOT, "scripts"))
        import patches
        patches.update_all(load_slim(), config)
    servers = config["servidores"]
    exporter = os.path.join(ROOT, "bin", "zrenderer-dataexport" + (".exe" if os.name == "nt" else ""))

    db = sqlite3.connect(config["banco"])
    db.executescript(SCHEMA)
    known = dict(db.execute("SELECT id, signature FROM servers"))
    # Um client novo pode mudar qual é a versão principal de um ID nos outros, então todos são relidos
    changed = servers if any(known.get(server["id"]) != signature(server) for server in servers) else []
    texts = text_sources(config, servers)
    new_texts = changed or {source["id"]: signature(source) for _, source in texts} != dict(
        db.execute("SELECT id, signature FROM text_sources"))
    failed = False
    with ThreadPoolExecutor(4) as pool:
        together = pool.submit(export_crossed, servers, exporter) if new_texts else None
        for server, job in [(server, pool.submit(export, server, exporter)) for server in changed]:
            try:
                base = read_base(server["base"]) if server.get("base") and server["id"] not in known else {}
                with db:
                    news = store(db, servers, server, together.result()[1](job.result()), base, together.result()[0])
                print(f"{server['nome']:<14}", ", ".join(f"{kind} +{count}" for kind, count in news.items()) or
                      "nada novo", flush=True)
            except RuntimeError as error:
                failed = True
                print(error, file=sys.stderr)
    if changed and not failed:
        with db:
            print("Com o ID em um servidor e o sprite em outro:", store_crossed(
                db, servers, together.result()[0], any(server["id"] not in known for server in servers)), "a mais")
            print("Versões com o mesmo ID e outro sprite:", store_variants(db))
    if not changed:
        print("Nenhum client mudou.")

    if changed or "--mapas" in sys.argv:
        with db:
            print("Mapas com idade: %d de %d" % store_map_ages(db, config, servers))
        if "--render" not in sys.argv:
            write_minimaps(servers, config["saida"])

    if new_texts:
        with ThreadPoolExecutor(4) as pool:
            found = list(pool.map(lambda text: together.result()[1](export(text[1], exporter)), texts))
        with db:
            store_texts(db, [(lang, source, assets) for (lang, source), assets in zip(texts, found)])
        print("Textos:", ", ".join(f"{lang} {count}" for lang, count in
                                   db.execute("SELECT lang, count(*) FROM texts GROUP BY lang")) or "nenhum")
    if changed or "--mapas" in sys.argv:
        import entrada
        entrada.update(db, config)
    if changed or "--render" in sys.argv:
        write_variants(db, config["saida"])
    db.execute("VACUUM")
    db.close()
    if "--render" in sys.argv:
        render_client(servers, config["saida"], config.get("pessoal"))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
