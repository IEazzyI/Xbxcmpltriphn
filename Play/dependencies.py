"""Stage the Xbox-only runtime from the interpreter build for an iPhone build."""
import argparse
import hashlib
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

REV = "c6332207adb7951a66606db4ed76d0fd3adc2ca2"
RELEASE = "0.5.2"
HEADER_HASH = "7ba93a0c818ef485a7609a1b99f4423c3ccbaec220769ee8f8763fc34620f648"
PLAYER = "com.xboxforge.play"
CORE = "Frameworks/XenithXbox360.framework"
PARTS = (CORE,)

def fetch(url, expected, path):
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".partial")
        subprocess.run(["curl","--proto","=https","--fail","--location","--silent",
                        "--show-error","--retry","3","--max-time","240","-o",str(tmp),url],check=True)
    else:
        tmp = path
    digest = hashlib.sha256()
    with tmp.open("rb") as f:
        for chunk in iter(lambda: f.read(1024*1024),b""):
            digest.update(chunk)
    if digest.hexdigest() != expected:
        raise ValueError(f"Upstream checksum mismatch for {path.name}")
    if tmp != path:
        tmp.replace(path)
    print("Verified",path.name,expected)

def stage(app):
    core = Path("build/engine/XenithXbox360.framework")
    for name in ("Acknowledgements.json", "LICENSE.txt", "XenithXbox360"):
        if not (core/name).is_file():
            raise ValueError("Missing "+name)
    shutil.copytree(core, app/CORE)

def write_info(app, simulator=False):
    info = plistlib.loads(Path("App/Info.plist").read_bytes())
    usage = "Для сетевой игры в локальной сети."
    info.update(
        CFBundleIdentifier=PLAYER, CFBundleDisplayName="XboxForge Play", CFBundleName="XboxForge Play",
        CFBundleExecutable="XboxForgePlay", MinimumOSVersion="26.0",
        CFBundleSupportedPlatforms=["iPhoneSimulator" if simulator else "iPhoneOS"],
        UIDeviceFamily=[1,2], UIFileSharingEnabled=True, LSSupportsOpeningDocumentsInPlace=True,
        CFBundleDocumentTypes=[dict(CFBundleTypeName="Xbox 360",CFBundleTypeRole="Viewer",
            LSHandlerRank="Alternate",LSItemContentTypes=["public.iso-image","public.disk-image",
                "com.xboxforge.iso","com.xboxforge.zar"])],
        UTImportedTypeDeclarations=[
            dict(UTTypeIdentifier="com.xboxforge."+ext,UTTypeDescription="Xbox 360 "+ext.upper(),
                 UTTypeConformsTo=["public.disk-image" if ext=="iso" else "public.data"],
                 UTTypeTagSpecification={"public.filename-extension":[ext]}) for ext in ("iso","zar")],
        UIApplicationSupportsIndirectInputEvents=True, GCSupportsControllerUserInteraction=True,
        GCSupportedGameControllers=[dict(ProfileName="ExtendedGamepad")],GCSupportsGameMode=True,
        UISupportedInterfaceOrientations=["UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationLandscapeLeft","UIInterfaceOrientationLandscapeRight"],
        NSLocalNetworkUsageDescription=usage,
        NSMicrophoneUsageDescription="Микрофон для голосового чата в играх.",
        NSCameraUsageDescription="Камера для сканирования QR-кода профиля в XeniOS.",
        NSFaceIDUsageDescription="Подтверждение входа в профиль XeniOS.",
        NSMotionUsageDescription="Движение головы для пространственного звука игры.",
        NSBluetoothAlwaysUsageDescription="Подключение игровых контроллеров.",
        NSPhotoLibraryAddUsageDescription="Сохранение снимков экрана игры.",
        UISupportedExternalAccessoryProtocols=["com.xiaoji.M2boot"],
        CFBundleVersion="7", CFBundleShortVersionString=RELEASE, ForgeCPU="Interpreter",
        ForgeRuntimeVersion=RELEASE, ForgeRuntimeSource=(
            f"https://github.com/ibuhs/Xenith/tree/{REV}/emulators/xbox360"))
    (app/"Info.plist").write_bytes(plistlib.dumps(info))
    (app/"Credits.txt").write_bytes(Path("Play/Credits.txt").read_bytes())

def sign(app):
    # Ad-hoc packaging only. Real signing and entitlement approval are external.
    def apply(path, ent=None):
        cmd = ["codesign","-f","-s","-","--timestamp=none","--generate-entitlement-der"]
        with tempfile.TemporaryDirectory() as tmp:
            if ent is not None:
                p = Path(tmp)/"entitlements.plist"
                p.write_bytes(plistlib.dumps(ent))
                cmd += ["--entitlements",str(p)]
            subprocess.run(cmd+[str(path)],check=True)
    for path in sorted(app.rglob("*"),key=lambda p: -len(p.parts)):
        if path.suffix in (".framework",".dylib"):
            apply(path)
    apply(app, {"com.apple.developer.kernel."+name:True for name in
                ("increased-memory-limit","extended-virtual-addressing")})
    for part in (*PARTS,""):
        subprocess.run(["codesign","--verify","--strict",str(app/part)],check=True)

def check(app):
    core = app/CORE/"XenithXbox360"
    symbols = subprocess.check_output(["nm","-gU",str(core)],text=True)
    if "_OBJC_CLASS_$_XenithXbox360" not in symbols:
        raise ValueError("Missing Xbox 360 entry class")
    expected = ["openWithDocuments:library:host:", "games", "refreshGames:", "takesFile:",
                "addFile:progress:done:", "play:", "quit", "openSettingsClosed:", "openGame:closed:"]
    data = core.read_bytes()
    if b"XboxForge-PPC-interpreter" not in data:
        raise ValueError("Interpreter not linked")
    if list(app.rglob("*.appex")) or list(app.rglob("StikJIT.framework")):
        raise ValueError("Unexpected debug extension")
    if any(key.encode()+b"\0" not in data for key in expected):
        raise ValueError("Missing Xbox 360 selectors")
    for part in (*PARTS,""):
        root = app/part
        info = plistlib.loads((root/"Info.plist").read_bytes())
        exe = str(root/info["CFBundleExecutable"])
        subprocess.run(["lipo",exe,"-verify_arch","arm64"],check=True)
        deps = subprocess.check_output(["otool","-L",exe],text=True)
        for line in deps.splitlines()[1:]:
            lib = line.strip().split(" (")[0]
            if not lib.startswith("@rpath/") or lib.startswith("@rpath/libswift"):
                continue
            name = lib[len("@rpath/"):]
            if not any((p/"Frameworks"/name).is_file() for p in [app,root]):
                raise ValueError("Unresolved runtime dependency: "+lib)
    if any(p.suffix.lower() in (".iso",".xex",".zar",".mobileprovision") for p in app.rglob("*")):
        raise ValueError("Unexpected content")
    print("PASS Xbox 360 ABI, ARM64, PowerPC interpreter, no debug extensions")

if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("step",choices=["header","stage","finish","simulator"])
    parser.add_argument("app",nargs="?",type=Path)
    args=parser.parse_args()
    cache=Path("build/upstream")
    if args.step=="header":
        fetch(f"https://raw.githubusercontent.com/ibuhs/Xenith/{REV}/emulators/XenithEmulatorPart.h",
              HEADER_HASH,cache/"XenithEmulatorPart.h")
    elif args.step=="stage":
        stage(args.app)
        write_info(args.app)
    elif args.step=="finish":
        check(args.app)
        sign(args.app)
    else:
        write_info(args.app,True)
