#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Makes an image of a USB memory stick with files on it, and checks one after the simulated host has used it.

  stick_image.py make <image>
  stick_image.py check <image> <output of the usb sample>
  stick_image.py games <image> <machine> <file with the data of its demo>

The stick has one partition with FAT16. Its files have long names, one is in a folder, and one is not in one piece. With
"games", it has the demo of a machine's sample, as a game that the "games" program finds.
"""

import gzip
import io
import random
import re
import struct
import sys
import tarfile
import zipfile
import zlib

SECTOR = 512
START = 63  # of the partition
CLUSTER = 4  # sectors
RESERVED, FATS, FAT_SECTORS, ROOT_ENTRIES = 1, 2, 32, 512
SECTORS = RESERVED + FATS * FAT_SECTORS + ROOT_ENTRIES * 32 // SECTOR + 8000 * CLUSTER
ROOT = RESERVED + FATS * FAT_SECTORS
DATA = ROOT + ROOT_ENTRIES * 32 // SECTOR


def files():
    rng = random.Random(1760)
    return {
        "COPY ME.BIN": rng.randbytes(70001),
        "A game with a long name (1987).tap": rng.randbytes(49179),
        "empty.txt": b"",
        "one sector.bin": rng.randbytes(512),
        "Games/Another one, in a folder.sna": rng.randbytes(6000),
        "short.txt": b"Hello from the memory stick\n",
    }


def zipped(tree):
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in tree.items():
            archive.writestr(name, data)
    return out.getvalue()


def tarred(tree):
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w:gz") as archive:
        for name, data in tree.items():
            info = tarfile.TarInfo(name)
            info.size = len(data)
            archive.addfile(info, io.BytesIO(data))
    return out.getvalue()


def games(machine, source):
    """The demo in one form for each machine, among files that the menu must not show."""
    with open(source, encoding="utf-8") as text:
        arrays = re.split(r"\[\] = {", re.sub(r"/\*.*?\*/", "", text.read(), flags=re.S))
    data = [bytes(int(n, 0) for n in re.findall(r"\b(?:0x[0-9A-Fa-f]+|\d+)\b", part)) for part in arrays]
    data = [part for part in data if part]
    demo = data[0]
    if machine == "lynx":
        archive = zipped({"readme.txt": b"no", "a/demo.o": demo})
        return {"emu/lynx/a readme.txt": b"no game", "emu/lynx/Demo.zip": archive, "emu/lynx/a folder/x.txt": b""}
    if machine == "c64":
        return {"c64/More.tar.gz": tarred({"a.txt": b"no", "a.crt": b"no cartridge", "The demo.crt": demo}),
                "c64/a.nes": b"not for the C64"}
    if machine == "nes":
        return {"nes/a folder/none.txt": b"", "nes/Demo.nes.gz": gzip.compress(demo)}
    if machine == "sms":
        return {"a folder/Demo.sms": demo, "Zoo.zip": zipped({"none.txt": b""})}
    return {"roms/spectrum/zx48.rom": demo.ljust(16384, b"\0"), "spectrum/another.sna": b"too short",
            "spectrum/Demo.tap": data[1]}


def entry(short, attributes, cluster, size):
    return short + bytes([attributes, 0]) + bytes(9) + struct.pack("<HHHI", 0x4000, 0x5A21, cluster, size)


def directory(names):
    """Entries with long names. names: (name, attributes, cluster, size)"""
    out = b""
    for number, (name, attributes, cluster, size) in enumerate(names):
        short = f"FILE{number:04d}".encode() + name.upper().rpartition(".")[2][:3].ljust(3).encode()
        if attributes & 0x10:
            short = f"DIR{number:05d}   ".encode()
        total = 0
        for byte in short:
            total = ((total >> 1) + ((total & 1) << 7) + byte) & 0xFF
        text = name.encode("utf-16-le") + b"\0\0"
        text += b"\xff" * (-len(text) % 26)
        parts = [text[i : i + 26] for i in range(0, len(text), 26)]
        if len(name) % 13 == 0:
            parts = [text[i : i + 26] for i in range(0, len(name) * 2, 26)]
        for i in reversed(range(len(parts))):
            order = i + 1 | (0x40 if i == len(parts) - 1 else 0)
            part = parts[i]
            out += bytes([order]) + part[:10] + bytes([15, 0, total]) + part[10:22] + b"\0\0" + part[22:]
        out += entry(short, attributes, cluster, size)
    return out


def make(path, tree):
    disk = bytearray((START + SECTORS) * SECTOR)
    fat = [0xFFF8, 0xFFFF] + [0] * 8000
    free = iter(range(2, 8000))

    def put(data, scattered=False):
        count = -(-len(data) // (CLUSTER * SECTOR))
        chain = [next(free) for _ in range(2 * count if scattered else count)][:: 2 if scattered else 1]
        for i, cluster in enumerate(chain):
            fat[cluster] = chain[i + 1] if i + 1 < count else 0xFFFF
            at = (START + DATA + (cluster - 2) * CLUSTER) * SECTOR
            part = data[i * CLUSTER * SECTOR :][: CLUSTER * SECTOR]
            disk[at : at + len(part)] = part
        return chain[0] if chain else 0

    folders = {"": []}
    for name, data in tree.items():
        folder = name.rpartition("/")[0]
        while folder not in folders:
            folders[folder] = []
            folder = folder.rpartition("/")[0]
        cluster = put(data, scattered=name.startswith("COPY"))
        folders[name.rpartition("/")[0]].append((name.rpartition("/")[2], 0x20, cluster, len(data)))
    # The innermost folders come first, because the others need their places.
    for folder in sorted(filter(None, folders), key=lambda name: -name.count("/")):
        content = directory(folders[folder])
        dots = entry(b".          ", 0x10, 0, 0) + entry(b"..         ", 0x10, 0, 0)
        cluster = put(dots + content)
        struct.pack_into("<H", disk, (START + DATA + (cluster - 2) * CLUSTER) * SECTOR + 26, cluster)
        parent, _, name = folder.rpartition("/")
        folders[parent].append((name, 0x10, cluster, 0))
    root = folders[""]

    boot = bytearray(SECTOR)
    boot[:62] = struct.pack(
        "<3s8sHBHBHHBHHHIIBBBI11s8s",
        b"\xeb\x3c\x90", b"MSDOS5.0", SECTOR, CLUSTER, RESERVED, FATS, ROOT_ENTRIES, SECTORS, 0xF8, FAT_SECTORS,
        63, 255, START, 0, 0x80, 0, 0x29, 0x1760, b"NO NAME    ", b"FAT16   ",
    )  # fmt: skip
    boot[510:] = b"\x55\xaa"
    disk[446:462] = struct.pack("<B3sB3sII", 0, b"\1\1\0", 6, b"\xfe\xff\xff", START, SECTORS)
    disk[510:512] = b"\x55\xaa"
    disk[START * SECTOR : (START + 1) * SECTOR] = boot
    table = struct.pack(f"<{len(fat)}H", *fat).ljust(FAT_SECTORS * SECTOR, b"\0")
    for i in range(FATS):
        at = (START + RESERVED + i * FAT_SECTORS) * SECTOR
        disk[at : at + len(table)] = table
    data = directory(root)
    at = (START + ROOT) * SECTOR
    disk[at : at + len(data)] = data
    with open(path, "wb") as out:
        out.write(disk)


def read(path):
    """The files on an image, by path"""
    with open(path, "rb") as source:
        disk = source.read()
    part = disk[struct.unpack_from("<I", disk, 454)[0] * SECTOR :]
    tables = [part[(RESERVED + i * FAT_SECTORS) * SECTOR :][: FAT_SECTORS * SECTOR] for i in range(FATS)]
    if tables[0] != tables[1]:
        sys.exit("FAIL stick/tables: the two allocation tables differ")
    fat = struct.unpack(f"<{FAT_SECTORS * SECTOR // 2}H", tables[0])
    used = set()

    def chain(cluster):
        data = b""
        while cluster and cluster < 0xFFF0:
            if cluster in used:
                sys.exit(f"FAIL stick/clusters: cluster {cluster} is used twice")
            used.add(cluster)
            data += part[(DATA + (cluster - 2) * CLUSTER) * SECTOR :][: CLUSTER * SECTOR]
            cluster = fat[cluster]
        return data

    def walk(data, prefix):
        found, name = {}, ""
        for at in range(0, len(data), 32):
            item = data[at : at + 32]
            if item[0] == 0:
                break
            if item[0] == 0xE5:
                name = ""
            elif item[11] == 15:
                name = (item[1:11] + item[14:26] + item[28:32]).decode("utf-16-le", "replace") + name
            elif item[0] != ord("."):
                long, name = name.partition("\0")[0], ""
                long = long or (item[:8].decode().rstrip() + "." + item[8:11].decode().rstrip()).rstrip(".")
                cluster, size = struct.unpack_from("<HI", item, 26)
                if item[11] & 0x10:
                    found |= walk(chain(cluster), prefix + long + "/")
                else:
                    found[prefix + long] = chain(cluster)[:size]
        return found

    found = walk(part[ROOT * SECTOR : DATA * SECTOR], "")
    lost = [i for i in range(2, len(fat)) if fat[i] and i not in used]
    if lost:
        sys.exit(f"FAIL stick/clusters: {len(lost)} clusters belong to no file")
    return found


def check(path, log):
    expected = files()
    with open(log, encoding="utf-8", errors="replace") as source:
        lines = [line.split() for line in source if line.startswith("file ")]
    seen = {" ".join(line[1:-2]): (int(line[-2]), int(line[-1], 16)) for line in lines}
    wanted = {name: (len(data), zlib.crc32(data)) for name, data in expected.items()}
    if seen != wanted:
        sys.exit(f"FAIL stick/files: the host read {seen}, not {wanted}")
    expected["a copy of it.bin"] = expected["COPY ME.BIN"]
    found = read(path)
    if found != expected:
        sys.exit(f"FAIL stick/contents: {sorted(found)} afterwards, or other contents")
    print(f"RESULT {len(seen)} files read, one written")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "make":
        make(sys.argv[2], files())
    elif len(sys.argv) == 5 and sys.argv[1] == "games":
        make(sys.argv[2], games(sys.argv[3], sys.argv[4]))
    elif len(sys.argv) == 4 and sys.argv[1] == "check":
        check(sys.argv[2], sys.argv[3])
    else:
        sys.exit(__doc__)
