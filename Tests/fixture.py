"""Create original, tiny, plaintext Xbox 360 test inputs. Requires no game."""
import struct, sys
from pathlib import Path

out=Path(sys.argv[1])
out.mkdir(parents=True,exist_ok=True)
# r3=0; for (CTR=r4=10; CTR; --CTR) r3 += r4--; store and reload big-endian.
def ppc(words):
    return b''.join(struct.pack('>I',w) for w in words)
sample=ppc([0x38600000,0x3880000a,0x7c8903a6,0x7c632214,0x3884ffff,
            0x4200fff8,0x90600080,0x80a00080,0x4e800020])
(out/'Sum.ppc').write_bytes(sample)
(out/'Bad.ppc').write_bytes(b'abc')
(out/'Mixed.ppc').write_bytes(sample+ppc([1]))
(out/'Vector.ppc').write_bytes(ppc([0x1000684c,0xfc22182a,0x102214c4,0x4e800020]))
head=bytearray(4096)
def word(offset,*values): head[offset:offset+4*len(values)]=ppc(values)
word(0,0x58455832,1,len(head),0,0x100,4)
word(24,0x10100,0x82001000,0x10201,0x82000000,0x40006,0x60,0x3ff,0x80)
word(0x60,0x11223344,0,0,0x52505453)
word(0x80,8,0)
word(0x100,0x1b4,0x2000)
word(0x20c,0x10000000,0x82000000)
word(0x280,2,0x13)
word(0x29c,0x11)
image=bytearray(8192)
image[:4]=b'MZ\x90\0'
struct.pack_into('<I',image,60,128)
struct.pack_into('<4sHHIIIHH',image,128,b'PE\0\0',0x1f2,1,0,0,0,224,0x102)
struct.pack_into('<H',image,152,0x10b)
struct.pack_into('<IIIIII',image,152+16,0x1000,0x1000,0,0x82000000,4096,512)
struct.pack_into('<II',image,152+56,len(image),4096)
struct.pack_into('<8sIIII12xI',image,152+224,b'.text',len(sample),4096,4096,4096,0x60000020)
image[4096:4096+len(sample)]=sample
xex=head+image
(out/'Sum.xex').write_bytes(xex)
(out/'Bad.xex').write_bytes(xex[:30])
base=0x2080000
with (out/'Test.ISO').open('wb') as f:
    f.truncate(8738846720)
    f.seek(base+32*2048)
    f.write(b'MICROSOFT*XBOX*MEDIA'+struct.pack('<II',34,2048))
    f.seek(base+34*2048)
    f.write(struct.pack('<HHIIBB',0,0,36,len(xex),0,11)+b'DeFaUlT.XeX')
    f.seek(base+36*2048)
    f.write(xex)
