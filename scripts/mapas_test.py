#!/usr/bin/env python3
"""python scripts/mapas_test.py"""
import os
import struct
import tempfile
import zlib

import mapas
import novidades


def rsw(model):
    """.rsw 2.1 com um modelo"""
    return (struct.pack("<4sBB40s40s40s40s", b"GRSW", 2, 1, b"", b"a.gnd", b"a.gat", b"") + struct.pack("<fifffi", 0, 3, 1, 1, 1, 1) +
            bytes(32) + bytes(4) + bytes(16) + struct.pack("<II40sifi80s80s9f", 1, 1, b"", 0, 1, 0, model, b"", *[0] * 9))


def gnd(texture):
    return struct.pack("<4sBBIIfII80s", b"GRGN", 1, 7, 1, 1, 10, 1, 80, texture)


def rsm(texture):
    return struct.pack("<4sBBiiB16sI40s", b"GRSM", 1, 4, 0, 0, 255, b"", 1, texture)


HOUSE, WALL = "프론테라\\집.rsm".encode("cp949"), "벽.bmp".encode("cp949")
with tempfile.TemporaryDirectory() as folder:
    slim, writer, lists = novidades.load_slim(), mapas.Writer(os.path.join(folder, "mapas.grf")), {}
    for server, ground in (("um", b"1"), ("dois", b"2")):
        os.mkdir(os.path.join(folder, server))
        slim.write_grf(os.path.join(folder, server, "data.grf"), {
            "data\\a.rsw": rsw(HOUSE), "data\\a.gnd": gnd(b"chao.bmp"), "data\\a.gat": b"gat", "data\\texture\\chao.bmp": ground,
            "data\\model\\프론테라\\집.rsm": rsm(WALL), "data\\texture\\벽.bmp": b"igual", "data\\texture\\sobra.bmp": b"x",
            "data\\texture\\워터\\water300.jpg": b"agua"}.items())
        client = mapas.Client(slim, {"id": server, "pasta": os.path.join(folder, server), "grf": ["data.grf"], "iteminfo": []}, "", folder)
        found, missing = mapas.files_of(client, "a", {})
        assert not missing and len(found) == 7 and "data\\texture\\sobra.bmp" not in found
        lists[server] = {shown: writer.add(server, key, *client.packed(key)) for shown, key in found.items()}
        client.close()
    writer.close()
    assert lists["um"]["data\\texture\\벽.bmp"] == lists["dois"]["data\\texture\\벽.bmp"] == "data\\texture\\벽.bmp"
    assert lists["dois"]["data\\texture\\chao.bmp"] == "dois\\data\\texture\\chao.bmp"
    with open(writer.path, "rb") as file:
        table = {name.decode("cp949"): (start, packed) for name, packed, _, _, _, start in slim.read_table(file)}
        assert len(table) == 8
        file.seek(table["dois\\data\\texture\\chao.bmp"][0])
        assert zlib.decompress(file.read(table["dois\\data\\texture\\chao.bmp"][1])) == b"2"
print("ok")
