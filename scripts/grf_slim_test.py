"""python scripts/grf_slim_test.py: roda o grf-slim.py em um client falso, em uma pasta temporária."""
import importlib.util
import os
import struct
import subprocess
import sys
import tempfile
import zlib

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "grf-slim.py")
spec = importlib.util.spec_from_file_location("grf_slim", SCRIPT)
grf_slim = importlib.util.module_from_spec(spec)
spec.loader.exec_module(grf_slim)


def write_grf(path, version, files):
    body, table = b"", b""
    for name, text in files.items():
        data = zlib.compress(text, 0 if name.endswith("2.act") else 9)  # O mesmo conteúdo com outro tamanho
        table += name.encode("cp949") + b"\0" + grf_slim.ENTRY[version].pack(len(data), len(data), len(text), 1, len(body))
        body += data
    packed = zlib.compress(table)
    header = b"Master of Magic\0" + bytes(14)
    header += struct.pack("<QII" if version == 0x300 else "<IIII", *([len(body)] + [0] * (1 if version == 0x300 else 2) + [version]))
    extra = bytes(4) if version == 0x300 else b""
    with open(path, "wb") as file:
        file.write(header + body + extra + struct.pack("<II", len(packed), len(table)) + packed)


def read_grf(path):
    with open(path, "rb") as file:
        entries = list(grf_slim.read_table(file))
        result = {}
        for name, packed, _, _, _, start in entries:
            file.seek(start)
            result[name.decode("cp949")] = zlib.decompress(file.read(packed))
        return result, len({entry[5] for entry in entries})


def run(*arguments):
    return subprocess.run([sys.executable, SCRIPT, *arguments], capture_output=True, text=True)


with tempfile.TemporaryDirectory() as root:
    game = os.path.join(root, "game")
    os.makedirs(os.path.join(game, "System", "Font"))
    for name in ("System/Iteminfo.lua", "System/Font/a.otf"):
        open(os.path.join(game, name), "w").close()
    with open(os.path.join(game, "DATA.INI"), "w") as ini:
        ini.write("[Data]\n2=b.grf\n1=a.grf\n")
    icon = "data\\texture\\유저인터페이스\\item\\사과.bmp"
    lua = "data\\luafiles514\\lua files\\x.lub"
    write_grf(os.path.join(game, "a.grf"), 0x200, {icon: b"novo", lua: b"1", "data\\wav\\a.wav": b"som",
        "data\\wav\\npc.wav": b"miau", "data\\sprite\\npc\\gato.act": b"AC\0\1\0lixoNPC.wav\0"})
    write_grf(os.path.join(game, "b.grf"), 0x300, {
        icon.upper(): b"velho", lua: b"2", "data\\sprite\\1.act": b"igual", "data\\sprite\\2.act": b"igual"})
    original = {name: open(os.path.join(game, name), "rb").read() for name in ("a.grf", "b.grf")}

    done = run(game, os.path.join(root, "out"))
    assert done.returncode == 0, done.stderr
    client = os.path.join(root, "out", "client")
    assert read_grf(os.path.join(client, "a.grf")) == (
        {icon: b"novo", lua: b"1", "data\\wav\\npc.wav": b"miau",
         "data\\sprite\\npc\\gato.act": b"AC\0\1\0lixoNPC.wav\0"}, 4)
    # O ícone repetido sai, a tabela Lua fica e os dois sprites iguais dividem o mesmo conteúdo
    assert read_grf(os.path.join(client, "b.grf")) == (
        {lua: b"2", "data\\sprite\\1.act": b"igual", "data\\sprite\\2.act": b"igual"}, 2)
    assert sorted(os.listdir(client)) == ["System", "a.grf", "b.grf"]
    assert os.listdir(os.path.join(client, "System")) == ["Iteminfo.lua"]

    # Um atalho chamado "client" que aponta para o jogo não pode ser usado como saída
    link = os.path.join(root, "server", "client")
    os.makedirs(os.path.dirname(link))
    if os.name == "nt":
        subprocess.run(["cmd", "/c", "mklink", "/J", link, game], check=True, capture_output=True)
    else:
        os.symlink(game, link)
    assert run(game, os.path.dirname(link)).returncode != 0
    assert run(link, os.path.dirname(link)).returncode != 0
    os.rmdir(link) if os.name == "nt" else os.remove(link)
    assert original == {name: open(os.path.join(game, name), "rb").read() for name in original}

print("ok")
