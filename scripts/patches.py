"""Traz os patches que o client ainda não aplicou e abre o que a Gravity cifrou, em GRFs comuns que o zrenderer lê.

O novidades.py chama isto nos servidores com "patches" na configuração. O client é apenas lido. Só funciona no Windows:
a cifra dos .gsf é aberta pela GRF.dll do RoPatchDownloader ("ropatch" na configuração).
"""
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime

SITES = {  # Lista de patches e pasta dos arquivos, as mesmas do RoPatchDownloader
    "kro": ("https://ropatch.gnjoy.com/PatchInfo/patch2.txt", "https://ropatch.gnjoy.com/Patch/"),
    "jro": ("https://patch2.gungho.jp/patch30/patchbbs/patch2.txt", "http://patch2.gungho.jp/pub/dl-gunghoftp/roftp/"),
}
GRAVITY = 0x80  # Marca da cifra GPakEx na tabela do GRF


def pending(text, applied):
    """[(número, arquivo)] do que veio depois do último patch do client. Linha com // está desativada."""
    found = re.findall(r"^\s*(\d+)\s+(\d{4}-\d\d-\d\d[\w.-]*\.(?:gsf|gpf|grf|rgz))\s*$", text, re.MULTILINE | re.ASCII)
    return sorted((int(number), name) for number, name in found
                  if int(number) > applied and not re.search("_rag(exe|hash)_", name, re.IGNORECASE))


def download(url, path):
    if os.path.exists(path):
        return
    with urllib.request.urlopen(url, timeout=60) as response, open(path + ".part", "wb") as file:
        shutil.copyfileobj(response, file)
        size = response.headers["Content-Length"]
    if size and os.path.getsize(path + ".part") != int(size):
        raise OSError(f"{url}: o download veio incompleto")
    os.replace(path + ".part", path)


def unpack(lib, archive, output, *options):
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "decodificar.ps1")
    done = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script, "-Lib", lib,
                           "-Archive", archive, "-Output", output, *options], capture_output=True)
    if done.returncode:
        raise RuntimeError(done.stderr.decode("utf-8", "replace").strip())


def entries(path):
    """Nome, posição e tamanho de cada arquivo que o decodificar.ps1 gravou"""
    with open(path, "rb") as file:
        while head := file.read(4):
            name = file.read(struct.unpack("<i", head)[0]).decode("cp949", "surrogateescape").replace("/", "\\")
            size = struct.unpack("<i", file.read(4))[0]
            yield name, file.tell(), size
            file.seek(size, os.SEEK_CUR)


def merge(slim, unpacked, target, system=None):
    """Junta os patches em um GRF, o último vence. Os scripts da pasta System vão para system."""
    files = {}
    for path in unpacked:
        for name, start, size in entries(path):
            files[name.lower()] = name, path, start, size

    def content(path, start, size):
        with open(path, "rb") as file:
            file.seek(start)
            return slim.read_exact(file, size)

    slim.write_grf(target, ((name, content(*place)) for key, (name, *place) in files.items() if key.startswith("data\\")))
    for key, (name, *place) in files.items():
        if system and key.startswith("system\\") and key.endswith((".lub", ".lua")):
            output = os.path.realpath(os.path.join(system, *name.split("\\")[1:]))
            if not output.startswith(os.path.join(os.path.realpath(system), "")):
                raise RuntimeError(f"Nome inválido no patch: {name}")
            os.makedirs(os.path.dirname(output), exist_ok=True)
            with open(output, "wb") as file:
                file.write(content(*place))


def open_grf(slim, lib, source, target, folder):
    """Abre o que está cifrado no GRF do client. Devolve se há algo."""
    stamp = os.stat(source).st_mtime_ns
    if not os.path.exists(target) or os.stat(target).st_mtime_ns != stamp:
        with open(source, "rb") as file:
            encrypted = any(entry[4] & GRAVITY for entry in slim.read_table(file))
        output = os.path.join(folder, "client.bin")
        if encrypted:
            unpack(lib, source, output, "-OnlyEncrypted")
        merge(slim, [output] if encrypted else [], target)
        os.utime(target, ns=(stamp, stamp))
    with open(target, "rb") as file:
        return any(True for _ in slim.read_table(file))


def update(slim, server, lib, target):
    """Põe os GRFs abertos na frente dos do client, e troca o iteminfo pelo dos patches"""
    folder, client = os.path.join(target, "patches", server["id"]), server["pasta"]
    downloads, system = os.path.join(folder, "baixados"), os.path.join(folder, "System")
    os.makedirs(downloads, exist_ok=True)
    listing, files = SITES[server["patches"]]
    with open(os.path.join(client, "Patch.inf"), "rb") as file:
        applied = struct.unpack("<I", slim.read_exact(file, 4))[0]
    with urllib.request.urlopen(listing, timeout=60) as response:
        text = response.read().decode("latin-1")
    patches = pending(text, applied)
    if not re.search(r"^\s*\d+\s+\S+\.\w+\s*$", text, re.MULTILINE):
        raise RuntimeError(f"{listing} não é uma lista de patches")

    with tempfile.TemporaryDirectory(dir=folder) as temporary:
        grfs = []
        for name in server["grf"]:
            opened = os.path.join(folder, os.path.basename(name))
            if open_grf(slim, lib, os.path.join(client, name), opened, temporary):
                grfs.append(opened)
            grfs.append(name)

        if patches:
            merged, state = os.path.join(folder, "patches.grf"), os.path.join(folder, "estado.txt")
            wanted, done = f"{applied} {patches}", None
            if os.path.exists(state):
                with open(state, encoding="utf-8") as file:
                    done = file.read()
            if done != wanted:
                def fetch(patch):
                    path, output = os.path.join(downloads, patch[1]), os.path.join(temporary, f"{patch[0]}.bin")
                    download(files + patch[1], path)
                    unpack(lib, path, output)
                    return output

                with ThreadPoolExecutor(4) as pool:
                    unpacked = list(pool.map(fetch, patches))
                if done is not None:
                    os.remove(state)  # Se parar no meio, a próxima vez refaz
                slim.copy_system(os.path.join(client, "System"), system)
                merge(slim, unpacked, merged, system)
                # A novidade sai com a data do patch. O número vira os segundos: um patch novo sempre muda a assinatura
                day = datetime.fromisoformat(patches[-1][1][:10]).timestamp() + patches[-1][0]
                for path in (merged, *(os.path.join(system, name) for name in server["iteminfo"])):
                    os.utime(path, (day, day))
                with open(state, "w", encoding="utf-8") as file:
                    file.write(wanted)
            grfs.insert(0, merged)
            server["iteminfo"] = [os.path.join(system, name) for name in server["iteminfo"]]
    server["grf"] = grfs
    print(f"{server['nome']:<14} {len(patches)} patches depois do {applied} do client", flush=True)


def update_all(slim, config):
    for server in config["servidores"]:
        if "patches" in server:
            try:
                update(slim, server, config["ropatch"], config["saida"])
            except (OSError, RuntimeError, ValueError) as error:
                # Seguir sem eles apagaria do banco o que só existe nos patches
                sys.exit(f"{server['id']}: não consegui ler os patches, e nada foi gravado no banco.\n{error}")
