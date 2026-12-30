#!/usr/bin/env python3
"""Junta em um .tar o que o zrenderer dos servidores oficiais precisa no Ubuntu: o código, os GRFs e o banco do site.

Uso:  python scripts/pacote-vps.py servidores.json [arquivo.tar]

Rode depois do novidades.py com --render. O token não vai junto: o servidor cria o dele na primeira vez.
"""
import io
import json
import os
import subprocess
import sys
import tarfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FOLDER = "zrenderer-oficiais"
# Tudo que está na pasta gerada e vai para o Ubuntu. O accesstokens.conf e as imagens prontas ficam de fora.
GENERATED = ("client", "data", "zrenderer.oficiais.conf", "ragna.sqlite")
PERSONAL = ("client-pessoal", "zrenderer.pessoal.conf")  # Só com "pessoal" no servidores.json


def code_files():
    """O código como está agora, com o que ainda não foi para o Git, mas sem o que o .gitignore deixa de fora"""
    for folder in ("", "LuaD"):
        listed = subprocess.run(["git", "-c", "core.quotepath=off", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                                cwd=os.path.join(ROOT, folder), capture_output=True, check=True).stdout.decode("utf-8")
        for name in filter(None, listed.split("\0")):
            path = os.path.join(ROOT, folder, name)
            if os.path.isfile(path) and "__pycache__" not in name:
                yield path, os.path.join(folder, name).replace("\\", "/")


def main():
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    with open(sys.argv[1], encoding="utf-8") as file:
        output = json.load(file)["saida"]
    target = sys.argv[2] if len(sys.argv) == 3 else os.path.join(output, FOLDER + ".tar")
    with open(os.path.join(output, "zrenderer.oficiais.conf"), encoding="utf-8") as file:
        lines = file.read().splitlines()
    generated = GENERATED + (PERSONAL if any(line.startswith("personalconfig=") for line in lines) else ())
    grfs = next(line for line in lines if line.startswith("grf="))[4:].split(",")
    for name in (*grfs, "client/System/Iteminfo.lua", *generated):
        if not os.path.exists(os.path.join(output, name)):
            sys.exit(f"Falta {os.path.join(output, name)}. Rode antes: python scripts/novidades.py {sys.argv[1]} --render")

    with tarfile.open(target + ".part", "w", encoding="utf-8") as tar:
        for path, name in code_files():
            with open(path, "rb") as file:
                data = file.read()
            if b"\0" not in data:
                data = data.replace(b"\r\n", b"\n")  # O Git do Windows troca o fim de linha, e o bash e o make não aceitam
            info = tarfile.TarInfo(f"{FOLDER}/{name}")
            info.size, info.mtime = len(data), int(os.path.getmtime(path))
            info.mode = 0o755 if data.startswith(b"#!") else 0o644
            tar.addfile(info, io.BytesIO(data))

        def clean(info):
            info.uid = info.gid = 0
            info.uname = info.gname = ""
            info.mode = 0o755 if info.isdir() else 0o644
            return None if info.name.endswith(".part") else info

        for name in generated:
            tar.add(os.path.join(output, name), f"{FOLDER}/{name}", filter=clean)
    os.replace(target + ".part", target)
    print(f"{target}: {os.path.getsize(target) / 2**20:.0f} MB")


if __name__ == "__main__":
    main()
