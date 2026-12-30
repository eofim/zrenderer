"""python scripts/pessoal_test.py: prepara um client pessoal falso, em uma pasta temporária."""
import os
import sys
import tempfile
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import novidades
import pessoal

slim = novidades.load_slim()
SPRITE = "data\\sprite\\몬스터\\"


def read(path):
    files = pessoal.entries(slim, [path])
    result = {}
    with open(path, "rb") as file:
        for name, (_, packed, _, _, _, start) in files.items():
            file.seek(start)
            result[name] = zlib.decompress(file.read(packed))
    return result


def save(*parts, text=b""):
    path = os.path.join(*parts)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as file:
        file.write(text)


with tempfile.TemporaryDirectory() as root:
    game, target = os.path.join(root, "game"), os.path.join(root, "saida")
    latin = "몬스터".encode("cp949").decode("latin-1")
    assert pessoal.korean(latin) == "몬스터" and pessoal.korean("몬스터") == "몬스터" and pessoal.korean("item") == "item"
    save(game, "data", "sprite", latin, "solto.spr", text=b"solto")
    save(game, "data", "interface", "x.bmp")
    save(game, "DATA.INI", text=b"[Data]\n1=meu.grf\n")
    save(game, "System", "itemInfo_true.lub", text=b"meu")
    slim.write_grf(os.path.join(game, "meu.grf"), [
        (SPRITE + "solto.spr", b"do grf"), (SPRITE + "igual.spr", b"igual"), (SPRITE + "outro.spr", b"meu"),
        ("data\\resnametable.txt", b"meu#nome#"), ("data\\luafiles514\\a.lub", b"igual")])

    save(target, "client", "System", "Iteminfo.lua", text=b"oficial")
    save(target, "client", "System", "Oficiais", "kro", "a.lub")
    save(target, "data", "resnametable.txt", text=b"oficial#nome#")
    save(target, "data", "texture", "mapa.bmp", text=b"mapa")
    slim.write_grf(os.path.join(target, "client", "kro-0.grf"), [
        (SPRITE + "igual.spr", b"igual"), (SPRITE + "outro.spr", b"oficial"), ("data\\luafiles514\\a.lub", b"igual")])

    pessoal.build(slim, game, target, ["client/kro-0.grf"])
    output = os.path.join(target, "client-pessoal")
    # O arquivo solto vence o GRF, e a tabela pessoal fica por cima da oficial
    assert read(os.path.join(output, "solto.grf")) == {
        "data\\resnametable.txt": b"oficial#nome#\r\nmeu#nome#", SPRITE + "solto.spr": b"solto"}
    # Só sai o que é igual ao oficial, menos as tabelas Lua, que são juntadas
    assert read(os.path.join(output, "meu.grf")) == {SPRITE + "outro.spr": b"meu", "data\\luafiles514\\a.lub": b"igual"}
    assert read(os.path.join(output, "minimapas.grf")) == {"data\\texture\\mapa.bmp": b"mapa"}
    assert sorted(os.listdir(os.path.join(output, "System"))) == [
        "Iteminfo.lua", "Iteminfo_oficiais.lua", "Iteminfo_pessoal.lub", "Oficiais"]
    with open(os.path.join(target, "zrenderer.pessoal.conf"), encoding="utf-8") as file:
        assert ("grf=client-pessoal/solto.grf,client-pessoal/meu.grf,client-pessoal/minimapas.grf,client/kro-0.grf\n"
                in file.read())

print("ok")
