#!/usr/bin/env python3
# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Makes archives with Python's own modules, lets our reader open them, and compares. Then it damages them.

  check_archives.py <program> <work folder> [seed]
"""

import errno
import gzip
import io
import pathlib
import random
import subprocess
import sys
import tarfile
import warnings
import zipfile
import zlib

MOST = 300_000
warnings.filterwarnings("ignore")


def contents(rng):
    """Bytes of all kinds: random, text-like, runs, and distant repeats."""
    size = rng.choice([0, 1, rng.randrange(400), rng.randrange(5000), rng.randrange(120_000)])
    kind = rng.randrange(4)
    if kind == 0:
        return rng.randbytes(size)
    if kind == 1:
        return bytes(rng.choices(b"etaoin shrdlu,.\n", k=size))
    if kind == 2:
        return b"".join(bytes([rng.randrange(256)]) * rng.randrange(1, 700) for _ in range(size // 350))
    part = rng.randbytes(min(size, 31_000))
    return (part + b"-" + part + part[::-1] + part)[: size * 2]


def name(rng):
    letters = "abcXYZ019 _-()é"
    longest = rng.choice([8, 8, 40, 90, 220])
    parts = ["".join(rng.choices(letters, k=rng.randrange(1, 30))) for _ in range(rng.randrange(1, 4))]
    return "/".join(parts)[:longest].strip("/ ") or "x"


def deflate(rng, data):
    level, strategy = rng.randrange(10), rng.choice([0, 0, zlib.Z_FIXED, zlib.Z_HUFFMAN_ONLY, zlib.Z_RLE])
    packer = zlib.compressobj(level, zlib.DEFLATED, -rng.randrange(9, 16), rng.randrange(1, 10), strategy)
    out = b""
    for at in range(0, len(data), 40_000):      # several blocks
        out += packer.compress(data[at:at + 40_000]) + packer.flush(rng.choice([zlib.Z_NO_FLUSH, zlib.Z_FULL_FLUSH]))
    return out + packer.flush()


def make_zip(rng, files):
    out = io.BytesIO()
    if rng.randrange(4) == 0:
        out.write(rng.randbytes(rng.randrange(300)))
    with zipfile.ZipFile(out, "a" if out.tell() else "w") as archive:
        for path, data in files:
            method = rng.choice([zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED])
            archive.writestr(path, data, method, rng.randrange(1, 10) if method else None)
            if rng.randrange(5) == 0:
                archive.writestr("a folder/", b"")
        if rng.randrange(3) == 0:
            archive.comment = rng.randbytes(rng.randrange(3000))
    return out.getvalue()


def make_gzip(rng, data):
    flags = rng.randrange(32) & ~2
    out = bytes([0x1F, 0x8B, 8, flags]) + rng.randbytes(6)
    if flags & 4:
        out += b"\x05\0extra"
    if flags & 8:
        out += b"a name\0"
    if flags & 16:
        out += b"a comment\0"
    return out + deflate(rng, data) + zlib.crc32(data).to_bytes(4, "little") + len(data).to_bytes(4, "little")


def make_tar(rng, files):
    out = io.BytesIO()
    kind = rng.choice([tarfile.USTAR_FORMAT, tarfile.GNU_FORMAT, tarfile.PAX_FORMAT])
    with tarfile.open(fileobj=out, mode="w", format=kind) as archive:
        for path, data in files:
            info = tarfile.TarInfo(path)
            info.size = len(data)
            archive.addfile(info, io.BytesIO(data))
            other = tarfile.TarInfo("other")
            other.type = rng.choice([tarfile.DIRTYPE, tarfile.SYMTYPE])
            other.linkname = "x"
            archive.addfile(other)
    return out.getvalue()


def listing(files):
    lines = ["open 0"]
    for path, data in files:
        lines.append(f"file 0 {path.encode()[:255].hex()}. {len(data)} {zlib.adler32(data):08x}")
    return [*lines, "end 0"]


def damage(rng, data):
    data = bytearray(data)
    for _ in range(rng.randrange(1, 5)):
        # Most of what is interesting is at the two ends.
        start, end = rng.randrange(min(60, len(data))), len(data) - 1 - rng.randrange(min(90, len(data)))
        at = rng.choice([rng.randrange(len(data)), start, end])
        data[at] = rng.choice([0, 255, rng.randrange(256), data[at] ^ 1 << rng.randrange(8)])
    return bytes(data[: rng.randrange(len(data))] if rng.randrange(4) == 0 else data)


def cases(rng):
    """Yields (name, file, what the reader must say, or None if it only has to survive)."""
    for number in range(90):
        files = [(f"{number}{i}{name(rng)}", contents(rng)) for i in range(rng.randrange(1, 6))]
        yield f"zip{number}", make_zip(rng, files), listing(files)
        try:
            tar = make_tar(rng, files)
        except ValueError:      # a name that the oldest format cannot have
            tar = None
        if tar and len(tar) <= MOST:
            yield f"tar{number}", make_gzip(rng, tar), listing(files)
        data = b"!" + files[0][1]
        yield f"gz{number}", make_gzip(rng, data), listing([("", data)])
        yield f"python-gz{number}", gzip.compress(data), listing([("", data)])
        broken = bytearray(make_gzip(rng, data))
        broken[-8 + rng.randrange(8)] ^= 1 << rng.randrange(8)
        yield f"gz-check{number}", bytes(broken), [f"open {-errno.EINVAL}"]
    files = [("wrong", b"0123456789"), ("right", b"abc")]
    broken = make_zip(random.Random(1), files).replace(b"0123456789", b"0123456780")
    bad = listing(files)
    bad[1] = f"file {-errno.EINVAL} {b'wrong'.hex()}. 0 00000001"
    yield "zip-check", broken, bad if b"0123456780" in broken else None
    yield "empty-zip", make_zip(random.Random(2), []), listing([])
    yield "neither", b"no archive" * 9, [f"open {-errno.EINVAL}"]
    yield "too-big", make_gzip(rng, bytes(MOST + 1)), [f"open {-errno.ENOSPC}"]
    big = make_zip(rng, [("big", bytes(MOST + 1))])
    yield "too-big-in-zip", big, ["open 0", f"file {-errno.ENOSPC} {b'big'.hex()}. 0 00000001", "end 0"]


def main():
    program, folder = sys.argv[1], pathlib.Path(sys.argv[2])
    rng = random.Random(int(sys.argv[3]) if len(sys.argv) > 3 else 1)
    folder.mkdir(parents=True, exist_ok=True)
    good = list(cases(rng))
    bad = [(f"damaged{i}", damage(rng, rng.choice(good)[1]), None) for i in range(1500)]
    failed = 0
    for start in range(0, len(good + bad), 100):
        group = (good + bad)[start:start + 100]
        for i, (_, data, _) in enumerate(group):
            (folder / f"{i}").write_bytes(data)
        run = subprocess.run([program, str(MOST), *(str(folder / f"{i}") for i in range(len(group)))],
                             capture_output=True, text=True, check=False)
        results = ("\n" + run.stdout).split("\nopen ")[1:]
        if run.returncode != 0:
            at = max(len(results) - 1, 0)
            (folder / "crash").write_bytes(group[at][1])
            print(f"FAIL archive/{group[at][0]}: the reader stopped, see {folder / 'crash'}\n{run.stderr[:2000]}")
            return 1
        for (what, _, expected), result in zip(group, results, strict=True):
            lines = ("open " + result).splitlines()
            if expected is not None and lines != expected:
                failed += 1
                pairs = zip(lines, expected, strict=False)
                wrong = next((pair for pair in pairs if pair[0] != pair[1]), (lines[-1], "more"))
                print(f"FAIL archive/{what}: {wrong[0][:90]}, not {wrong[1][:90]}")
    print(f"RESULT {len(good) - failed} of {len(good)} archives, and {len(bad)} damaged ones did no harm")
    return failed != 0


if __name__ == "__main__":
    sys.exit(main())
