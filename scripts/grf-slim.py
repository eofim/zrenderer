#!/usr/bin/env python3
"""Separa do client só o que o zrenderer usa. O client é apenas lido, nunca alterado.

Uso:  python scripts/grf-slim.py "F:\\Ragnarok 2026" [pasta de saida]

Gera <pasta de saida>/client com os GRFs reduzidos e a pasta System. Copie "client" para a pasta do
zrenderer no servidor e reinicie. Os GRFs reduzidos servem só para o zrenderer, não para o jogo.
"""
import hashlib
import os
import re
import shutil
import struct
import sys
import zlib

# Pastas que o zrenderer e o zrenderer-dataexport leem. Uma pasta nova usada por eles precisa entrar aqui.
KEEP = tuple(
    "data\\" + folder
    for folder in (
        "sprite\\",
        "palette\\",
        "imf\\",
        "luafiles514\\",
        "texture\\effect\\",
        "texture\\유저인터페이스\\item\\",
        "texture\\유저인터페이스\\collection\\",
        "texture\\유저인터페이스\\map\\",
    )
)
KEEP_FILES = ("data\\resnametable.txt",)
WITH_SOUND = ("data\\sprite\\npc\\", "data\\sprite\\몬스터\\")
# O zrenderer junta as tabelas Lua de todos os GRFs, então as versões repetidas também ficam.
MERGED = "data\\luafiles514\\"

HEADER = struct.Struct("<16s14sIIII")
ENTRY = {0x200: struct.Struct("<IIIBI"), 0x300: struct.Struct("<IIIBQ")}


def read_exact(file, size):
    data = file.read(size)
    if len(data) != size:
        raise ValueError(f"{file.name}: arquivo truncado")
    return data


def read_table(file):
    header = read_exact(file, 46)
    version = struct.unpack_from("<I", header, 42)[0]
    signature = header[:15] == b"Master of Magic" or header[:13] == b"Event Horizon"
    if not signature or version not in ENTRY:
        raise ValueError(f"{file.name}: não é um GRF 0x200 ou 0x300")
    offset = struct.unpack_from("<Q" if version == 0x300 else "<I", header, 30)[0]
    file.seek(offset + 46 + (4 if version == 0x300 else 0))
    packed_size = struct.unpack("<II", read_exact(file, 8))[0]
    table = zlib.decompress(read_exact(file, packed_size)) if packed_size else b""

    entry, position = ENTRY[version], 0
    while position < len(table):
        end = table.index(b"\0", position)
        packed, aligned, real, flags, start = entry.unpack_from(table, end + 1)
        yield table[position:end], packed, aligned, real, flags, start + 46
        position = end + 1 + entry.size


def sprite_sounds(sources):
    """Sons citados nos .act de NPCs e monstros, que vão junto quando eles são baixados."""
    sounds, done = set(), set()
    for source in sources:
        with open(source, "rb") as file:
            for name, packed, _, _, flags, start in list(read_table(file)):
                key = name.decode("cp949", "surrogateescape").replace("/", "\\").lower()
                if flags != 1 or key in done or not (key.startswith(WITH_SOUND) and key.endswith(".act")):
                    continue
                done.add(key)
                file.seek(start)
                try:
                    act = zlib.decompress(read_exact(file, packed))
                except zlib.error:
                    continue  # Há clients oficiais com arquivos corrompidos
                for match in re.findall(rb"[^\0]+\.wav", act, re.IGNORECASE):
                    sound = match.decode("cp949", "surrogateescape").replace("/", "\\").lower()
                    # Pode haver lixo antes do nome. Os nomes a mais não existem no client e não mudam nada.
                    sounds.update("data\\wav\\" + sound[i:] for i in range(len(sound)))
    return sounds


def slim(source, target, seen, sounds):
    """Copia as entradas usadas sem recomprimir e guarda uma vez só as de conteúdo igual."""
    entries = []
    with open(source, "rb") as file, open(target, "wb") as out:
        for entry in read_table(file):
            # surrogateescape: nomes que não são CP949 válido continuam diferentes entre si
            key = entry[0].decode("cp949", "surrogateescape").replace("/", "\\").lower()
            if not entry[4] & 1 or not (key.startswith(KEEP) or key in KEEP_FILES or key in sounds):
                continue
            # O primeiro GRF que tem o arquivo vence, como no jogo.
            if key in seen and not key.startswith(MERGED):
                continue
            seen.add(key)
            entries.append(entry)

        out.write(bytes(46))
        table, stored = [], {}
        for name, packed, aligned, real, flags, start in sorted(entries, key=lambda entry: entry[5]):
            file.seek(start)
            data = read_exact(file, aligned)
            content = (flags, hashlib.sha256(data).digest())  # As cifradas só são iguais se os bytes forem
            if flags == 1:
                try:
                    content = hashlib.sha256(zlib.decompress(data[:packed])).digest()
                except zlib.error:
                    pass  # Há clients oficiais com arquivos corrompidos
            if content not in stored:
                stored[content] = packed, aligned, real, flags, out.tell() - 46
                out.write(data)
            table.append(name + b"\0" + ENTRY[0x200].pack(*stored[content]))

        end = out.tell()
        table = b"".join(table)
        compressed = zlib.compress(table)
        out.write(struct.pack("<II", len(compressed), len(table)) + compressed)
        out.seek(0)
        out.write(HEADER.pack(b"Master of Magic", b"", end - 46, 0, len(entries) + 7, 0x200))
    return len(entries)


def write_grf(path, files):
    """files: pares de nome e conteúdo"""
    table, count = [], 0
    with open(path + ".part", "wb") as out:
        out.write(bytes(46))
        for name, content in files:
            data = zlib.compress(content)
            table.append(name.encode("cp949", "surrogateescape") + b"\0" +
                         ENTRY[0x200].pack(len(data), len(data), len(content), 1, out.tell() - 46))
            out.write(data)
            count += 1
        end = out.tell()
        table = b"".join(table)
        packed = zlib.compress(table)
        out.write(struct.pack("<II", len(packed), len(table)) + packed)
        out.seek(0)
        out.write(HEADER.pack(b"Master of Magic", b"", end - 46, 0, count + 7, 0x200))
    os.replace(path + ".part", path)


def data_ini(client):
    """Os GRFs do client, o de maior prioridade primeiro"""
    with open(os.path.join(client, "DATA.INI"), encoding="latin-1") as file:
        order = re.findall(r"^\s*(\d+)\s*=\s*(\S.*?)\s*$", file.read(), re.MULTILINE)
    if not order:
        sys.exit("Nenhum GRF em DATA.INI")
    return [name for _, name in sorted(order, key=lambda entry: int(entry[0]))]


def check_output(output, client):
    # A saída pode ser um atalho para a pasta do jogo: gravar ali destruiria os GRFs originais.
    output, client = (os.path.normcase(os.path.join(os.path.realpath(path), "")) for path in (output, client))
    if output.startswith(client):
        sys.exit(f"A saída ({output}) fica dentro do client. Escolha outra pasta.")


def copy_system(source, target):
    """Só os scripts: o zrenderer não usa as fontes e imagens da pasta."""
    for folder, _, files in os.walk(source):
        for name in files:
            if name.lower().endswith((".lua", ".lub")):
                destination = os.path.join(target, os.path.relpath(folder, source))
                os.makedirs(destination, exist_ok=True)
                shutil.copy2(os.path.join(folder, name), destination)


def main():
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    client = os.path.realpath(sys.argv[1])
    output = os.path.realpath(os.path.join(sys.argv[2] if len(sys.argv) == 3 else "zrenderer", "client"))
    check_output(output, client)
    grfs = data_ini(client)

    os.makedirs(output, exist_ok=True)
    targets = [os.path.join(output, os.path.basename(name)) for name in grfs]
    seen, before, after = set(), 0, 0
    sounds = sprite_sounds([os.path.join(client, name) for name in grfs])
    try:
        for name, target in zip(grfs, targets):
            source = os.path.join(client, name)
            count = slim(source, target + ".part", seen, sounds)
            old, new = os.path.getsize(source), os.path.getsize(target + ".part")
            before, after = before + old, after + new
            print(f"{name:<26}{old / 2**20:>7.0f} MB -> {new / 2**20:>5.0f} MB  {count} arquivos", flush=True)
        # Só troca os antigos depois que todos saíram certos.
        for target in targets:
            os.replace(target + ".part", target)
    finally:
        for target in targets:
            if os.path.exists(target + ".part"):
                os.remove(target + ".part")
    copy_system(os.path.join(client, "System"), os.path.join(output, "System"))
    print(f"{'Total':<26}{before / 2**20:>7.0f} MB -> {after / 2**20:>5.0f} MB")
    print(f"Pronto: copie a pasta {output} para a pasta do zrenderer no servidor e reinicie.")


if __name__ == "__main__":
    main()
