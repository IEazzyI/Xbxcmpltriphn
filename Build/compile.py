"""Compile the same C++ core for a native ARM64 test process and an iPhone."""
import subprocess as sp,sys,os,concurrent.futures as cf
from pathlib import Path

kind=sys.argv[1]
target={'macosx':'arm64-apple-macos15.0','iphoneos':'arm64-apple-ios18.0',
        'iphonesimulator':'arm64-apple-ios18.0-simulator'}[kind]
dst=Path('build')/kind
dst.mkdir(exist_ok=True,parents=True)
sdk=sp.check_output(['xcrun','--sdk',kind,'--show-sdk-path'],text=True).strip()
flags=['-target',target,'-isysroot',sdk]
paths=['Core','build/stage','SDK/include','SDK/thirdparty/disasm','SDK/src/codegen',
       'SDK/src','SDK/thirdparty','SDK/thirdparty/excrypt/src',
       'SDK/thirdparty/libmspack/libmspack/mspack']
includes=['-I'+p for p in paths]
src=list(Path('Core').glob('*.cpp'))+list(Path('build/stage').rglob('*.cpp'))
src+=list(map(Path,['SDK/src/codegen/ppc/'+n for n in ('disasm.cpp','opcode.cpp','ppc_dis_access.c')]))
src+=list(map(Path,['SDK/thirdparty/disasm/disasm.c','SDK/src/filesystem/xex.cpp','SDK/src/filesystem/lzx.cpp',
                    'SDK/thirdparty/libmspack/libmspack/mspack/lzxd.c']))
src+=list(map(Path,['SDK/thirdparty/excrypt/src/'+n for n in ('excrypt_aes.c','excrypt_sha.c','rijndael.c','excrypt_mem.cpp')]))

def compile(path):
    obj=dst/(path.name+'.o')
    options=['clang++','-std=c++23','-include','cstring','-include','algorithm'] if path.suffix=='.cpp' else ['clang','-std=gnu17']
    cmd=['xcrun',*options,*flags,*includes,'-DNDEBUG','-O1','-w','-c',str(path),'-o',str(obj)]
    sp.run(cmd,check=True)
    return str(obj)

with cf.ThreadPoolExecutor(max_workers=min(os.cpu_count() or 2,4)) as pool:
    objects=list(pool.map(compile,src))
assert len(set(objects))==len(objects)
lib=str(dst/'libRePower.a')
sp.run(['xcrun','libtool','-static','-o',lib,*objects],check=True)
if kind=='macosx':
    sp.run(['xcrun','clang++','-std=c++23',*flags,'-ICore','Tests/cli.cpp',lib,'-lz','-o',str(dst/'rp')],check=True)
