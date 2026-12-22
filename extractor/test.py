"""Build a tiny disc image, extract it, compare the files."""
import struct, subprocess, sys, tempfile
from pathlib import Path

def entry(name, sector, size, flags=0, right=0):
    raw = struct.pack("<HHIIBB", 0, right, sector, size, flags, len(name)) + name.encode()
    return raw + b"\xff" * (-len(raw) % 4)

xex, data = b"XEX2" + bytes(range(256)) * 20, b"hello" * 1000
for base in (0x2080000, 0):
    with tempfile.TemporaryDirectory() as tmp:
        image = Path(tmp, "disc.iso")
        first = entry("default.xex", 40, len(xex))
        root = entry("default.xex", 40, len(xex), right=len(first) // 4) + entry("sub", 34, 2048, 0x10)
        sub = entry("a.dat", 50, len(data))
        with image.open("wb") as f:
            def put(sector, blob):
                f.seek(base + sector * 2048)
                f.write(blob)
            put(32, b"MICROSOFT*XBOX*MEDIA" + struct.pack("<II", 33, len(root)))
            put(33, root)
            put(34, sub.ljust(2048, b"\xff"))
            put(40, xex)
            put(50, data)
        subprocess.run([sys.argv[1], str(image), f"{tmp}/out"], check=True)
        assert Path(tmp, "out/default.xex").read_bytes() == xex
        assert Path(tmp, "out/sub/a.dat").read_bytes() == data
print("ok")
