#!/usr/bin/env python3
"""python scripts/patches_test.py"""
import os
import struct
import tempfile

import novidades
import patches

LIST = ("10 2026-01-01a.gsf\r\n\t//11 2026-01-02b.gsf\r\n13 2026-01-04_live_client_2.rgz\r\n"
        "12 2026-01-03_live_client_1.gsf\r\n14 2026-01-04_Ragexe_1.rgz\r\n15 ../2026-01-05x.gsf\r\n")
assert patches.pending(LIST, 10) == [(12, "2026-01-03_live_client_1.gsf"), (13, "2026-01-04_live_client_2.rgz")]
assert patches.pending(LIST, 13) == []


def save(path, files):
    with open(path, "wb") as file:
        for name, data in files.items():
            name = name.encode("cp949")
            file.write(struct.pack("<i", len(name)) + name + struct.pack("<i", len(data)) + data)


with tempfile.TemporaryDirectory() as folder:
    first, second, target, system = (os.path.join(folder, name) for name in ("1", "2", "x.grf", "System"))
    save(first, {"data\\악세사리.txt": b"velho", "data\\vazio.txt": b"", "System\\itemInfo.lub": b"1"})
    save(second, {"DATA\\악세사리.txt": "novo".encode(), "System\\itemInfo.lub": b"2", "Ragexe.exe": b"x"})
    slim = novidades.load_slim()
    patches.merge(slim, [first, second], target, system)
    names, texts = novidades.read_grf(target, {"data\\악세사리.txt", "data\\vazio.txt"})
    assert names == {"data\\악세사리.txt", "data\\vazio.txt"}
    assert texts == {"data\\악세사리.txt": "novo", "data\\vazio.txt": ""}
    with open(os.path.join(system, "itemInfo.lub"), "rb") as file:
        assert file.read() == b"2"

    save(first, {"System\\..\\..\\fora.lub": b"x"})
    try:
        patches.merge(slim, [first], target, system)
        raise SystemExit("deveria recusar")
    except RuntimeError:
        pass
print("ok")
