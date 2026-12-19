"""Generate two equivalent sets of test functions from the production compiler."""
import ctypes as c
import re
import struct
import sys
from pathlib import Path

work = Path(sys.argv[1])
lib = c.CDLL(str(work / "compiler.so"))
lib.forge_compile.argtypes = [c.c_char_p,c.c_size_t,c.c_uint32,c.c_uint32]
lib.forge_compile.restype = lib.forge_bytes.restype = c.c_void_p
lib.forge_length.restype = c.c_size_t
lib.forge_message.restype = lib.forge_source.restype = c.c_char_p
source = Path("Core/Package.swift").read_text()
def sample(start, end):
    chunk = source.split(start,1)[1].split(end,1)[0]
    return [int(w,16) for w in re.findall(r'0x[0-9a-f]{8}',chunk)]

ret = 0x4e800020
fixtures = {
    "sum10": sample("static let sum = AOT.encode([","]"),
    "pulse": sample("let words: [UInt32] = [","]"),
    "timeout": [0x38600000,0x2c030000,0x4182fffc,ret],
    "badstore": [0x3880ffff,0x90640000,ret],
    "crossEnd": [0x6064fffd,0x80640000,ret],
    "badlr": [0x7c6803a6,ret],
    "badcr": [0x41820004,ret],
    "earlier": [0x38630001,ret,0x7c0802a6,0x4bfffff5,0x7c0803a6,ret],
    "words": [0x3c608001,0x6063fffe,0x90600001,0x88800001,0xa8a00003,
              0xa0c00003,0x80e00001,0x54e8103a,ret],
    "signedLoop": [0x3860fff6,0x38630001,0x2c030000,0x4180fff8,ret],
    "nested": [0x7c0802a6,0x4800000d,0x7c0803a6,ret,0x7ca802a6,
               0x4800000d,0x7ca803a6,ret,0x38630007,ret],
    "mathOps": [0x3860fffe,0x1c83fffd,0x7ca321d6,0x7c6620f8,ret],
    "skip": [0x48000008,0xffffffff,ret],
}
invalid = [[0], [0x48000000], [0x4bfffffc], [0x48000009,ret],
           [0x84630004,ret], [0x94200004,ret], [0x4e800420], [0x38600001],
           [0x48000006,ret], [0x4182000c,ret], [0x7c632215,ret]]
def translate(words, start=0):
    data = b"".join(struct.pack(">I", w) for w in words)
    p = c.c_void_p(lib.forge_compile(data,len(data),0x82000000,0x82000000+start))
    try:
        code = c.string_at(lib.forge_bytes(p),lib.forge_length(p))
        return code, lib.forge_source(p).decode(), lib.forge_message(p).decode()
    finally:
        lib.forge_release(p)

for words in invalid:
    code, cpp, message = translate(words)
    assert not code and not cpp and message, words
with (work/"programs.cpp").open("w") as host, (work/"programs.s").open("w") as arm:
    host.write("#include <stdint.h>\n")
    arm.write(".text\n")
    for name, words in fixtures.items():
        code,cpp,message = translate(words,8 if name=="earlier" else 0)
        assert code and cpp, (name,message)
        host.write("namespace test_"+name+" {\n"+cpp.replace("forge_entry",name)+"}\n")
        arm.write(f".p2align 2\n.globl _{name}\n_{name}:\n.byte "+",".join(map(str,code))+"\n")
print(f"{len(fixtures)} programs translated, {len(invalid)} malformed inputs rejected")
