"""Prepara o client pessoal para o zrenderer dos servidores oficiais. Usado pelo novidades.py quando o servidores.json tem
"pessoal". Os arquivos dele vêm antes de todos os outros e só saem para o token com personalFiles."""
import os
import shutil
import zlib

FOLDER = "client-pessoal"
CONFIG = "zrenderer.pessoal.conf"
# A mesma ordem em que o zrenderer procura
ITEMINFOS = ("iteminfo.lua", "iteminfo.lub", "iteminfo_true.lub", "iteminfo_true.lua", "iteminfo_new.lub")
RESOURCE_NAMES = "data\\resnametable.txt"

ITEMINFO = """-- Gerado pelo scripts/pessoal.py: o item pessoal vale, e os oficiais completam o que falta
local mine, personal = {}, true
for _, name in ipairs({ "AddItem", "AddItemIdentifiedDesc", "AddItemUnidentifiedDesc", "AddItemEffectInfo", "AddItemIsCostume" }) do
    local original = _G[name]
    if original then
        _G[name] = function(id, ...)
            if personal then
                if name == "AddItem" then
                    local _, unidentified, _, identified = ...
                    mine[id] = (unidentified or "") ~= "" or (identified or "") ~= "" or nil
                end
            elseif mine[id] then
                return true, "good"
            end
            return original(id, ...)
        end
    end
end
function main()
    dofile("System/%s")
    local ok, message = main()
    personal = false
    dofile("System/Iteminfo_oficiais.lua")
    main()
    return ok, message
end
"""


def korean(name):
    """Nome gravado no Windows com os bytes do coreano lidos como latinos: ÀÎ°£Á· é 인간족"""
    try:
        return b"".join(bytes([ord(char)]) if ord(char) < 256 else char.encode("cp1252") for char in name).decode("cp949")
    except UnicodeError:
        return name


def loose_files(client):
    """{nome no GRF: caminho} da pasta data do client, que vem antes dos GRFs"""
    files = {}
    for folder, _, names in os.walk(os.path.join(client, "data")):
        for name in names:
            path = os.path.join(folder, name)
            files.setdefault("\\".join(korean(part) for part in os.path.relpath(path, client).split(os.sep)).lower(), path)
    return files


def entries(slim, paths):
    """{nome: (GRF, tamanho no GRF, com alinhamento, tamanho real, início)} do primeiro GRF que tem o arquivo"""
    found = {}
    for path in paths:
        with open(path, "rb") as file:
            for name, packed, aligned, real, flags, start in slim.read_table(file):
                key = name.decode("cp949", "surrogateescape").replace("/", "\\").lower()
                if flags & 1:
                    found.setdefault(key, (path, packed, aligned, real, flags, start))
    return found


def same_as_official(slim, mine, official):
    """O que é idêntico ao arquivo oficial não precisa ir duas vezes para o servidor"""
    files, same = {}, set()
    try:
        for key, entry in sorted(mine.items(), key=lambda item: (item[1][0], item[1][5])):
            other = official.get(key)
            if other is None or key.startswith(slim.MERGED) or other[3:5] != (entry[3], 1) or entry[4] != 1:
                continue
            data = []
            for path, packed, _, _, _, start in (entry, other):
                if path not in files:
                    files[path] = open(path, "rb")
                files[path].seek(start)
                data.append(slim.read_exact(files[path], packed))
            try:
                if data[0] == data[1] or zlib.decompress(data[0]) == zlib.decompress(data[1]):
                    same.add(key)
            except zlib.error:
                pass  # Corrompido em um dos dois: vai como está
    finally:
        for file in files.values():
            file.close()
    return same


def build(slim, client, target, official):
    """official: os GRFs reduzidos já prontos em target, na ordem do conf. O client é apenas lido."""
    output = os.path.join(target, FOLDER)
    system = os.path.join(output, "System")
    names = slim.data_ini(client)
    slim.check_output(output, client)
    os.makedirs(output, exist_ok=True)

    loose = os.path.join(output, "solto.tmp")
    try:
        files = loose_files(client)
        theirs = entries(slim, [os.path.join(target, name) for name in official])
        paths = [os.path.join(client, name) for name in names]
        mine = entries(slim, paths)

        # Só vale um resnametable.txt: o oficial com o pessoal por cima
        tables = []
        with open(os.path.join(target, "data", "resnametable.txt"), "rb") as file:
            tables.append(file.read())
        if RESOURCE_NAMES in files:
            with open(files.pop(RESOURCE_NAMES), "rb") as file:
                tables.append(file.read())
        elif RESOURCE_NAMES in mine:
            path, packed, _, _, _, start = mine[RESOURCE_NAMES]
            with open(path, "rb") as file:
                file.seek(start)
                tables.append(zlib.decompress(slim.read_exact(file, packed)))

        def loose_content():
            yield RESOURCE_NAMES, b"\r\n".join(tables)
            for name, path in files.items():
                if name.startswith(slim.KEEP + ("data\\wav\\",)):
                    with open(path, "rb") as file:
                        yield name, file.read()

        slim.write_grf(loose, loose_content())
        paths.insert(0, loose)
        mine = entries(slim, paths)
        sounds = slim.sprite_sounds(paths)
        seen = same_as_official(slim, mine, theirs)
        grfs = []
        for path, name in zip(paths, ["solto.grf", *map(os.path.basename, names)]):
            place = os.path.join(output, name)
            count = slim.slim(path, place + ".part", seen, sounds)
            os.replace(place + ".part", place)
            grfs.append(f"{FOLDER}/{name}")
            print(f"pessoal {name:<24}{os.path.getsize(place) / 2**20:>7.0f} MB  {count} arquivos", flush=True)
    finally:
        if os.path.exists(loose):
            os.remove(loose)

    def minimaps():
        for folder, _, found in os.walk(os.path.join(target, "data", "texture")):
            for name in found:
                path = os.path.join(folder, name)
                with open(path, "rb") as file:
                    yield os.path.relpath(path, target).replace(os.sep, "\\"), file.read()

    # Na pasta data eles viriam antes dos arquivos pessoais
    slim.write_grf(os.path.join(output, "minimapas.grf"), minimaps())
    grfs.append(f"{FOLDER}/minimapas.grf")

    if os.path.isdir(system):
        shutil.rmtree(system)
    slim.copy_system(os.path.join(client, "System"), system)
    found = {name.lower(): name for name in os.listdir(system)}
    main = next(found[name] for name in ITEMINFOS if name in found)
    renamed = "Iteminfo_pessoal" + os.path.splitext(main)[1]
    os.replace(os.path.join(system, main), os.path.join(system, renamed))
    shutil.copytree(os.path.join(target, "client", "System", "Oficiais"), os.path.join(system, "Oficiais"), dirs_exist_ok=True)
    shutil.copyfile(os.path.join(target, "client", "System", "Iteminfo.lua"), os.path.join(system, "Iteminfo_oficiais.lua"))
    with open(os.path.join(system, "Iteminfo.lua"), "w", encoding="utf-8", newline="\n") as file:
        file.write(ITEMINFO % renamed)

    with open(os.path.join(target, CONFIG), "w", encoding="utf-8", newline="\n") as file:
        file.write("; Gerado pelo scripts/novidades.py. O zrenderer.oficiais.conf liga este junto\ngrf=" +
                   ",".join(grfs + list(official)) + f"\nresourcepath={FOLDER}\noutdir=output-pessoal\n"
                   "enableUniqueFilenames=true\nreturnExistingFiles=true\n\n[server]\nhosts=127.0.0.1\nport=11011\n"
                   f"systempath={FOLDER}/System\nmergeclients=true\n")
