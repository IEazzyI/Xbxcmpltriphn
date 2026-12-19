"""Stage the Xbox-only runtime from a pinned upstream release for an iPhone build."""
import argparse
import hashlib
from pathlib import Path, PurePosixPath
import plistlib
import shutil
import stat
import subprocess
import tempfile
import zipfile

REV = "c6332207adb7951a66606db4ed76d0fd3adc2ca2"
RELEASE = "emulators-v0.2.0"
ASSET = "Xenith-Emulators-Only.ipa"
ASSET_HASH = "1e2635e98a6920879bd8db4400d2b63fea12a063600ff12733a6799dc52d6c1f"
HEADER_HASH = "7ba93a0c818ef485a7609a1b99f4423c3ccbaec220769ee8f8763fc34620f648"
PLAYER = "com.xboxforge.play"
CORE = "Frameworks/XenithXbox360.framework"
BRIDGE = "Frameworks/StikJIT.framework"
TUNNEL = "PlugIns/X360iOSTunnel.appex"
HELPER = "Extensions/X360iOSJITHelper.appex"
PARTS = (CORE, BRIDGE, TUNNEL, HELPER)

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

def extract(ipa, app):
    # The app executable, other consoles, game data, streaming services and
    # original signing profiles are never included.
    with zipfile.ZipFile(ipa) as z:
        selected = [p for p in z.namelist() if p.endswith("/"+CORE+"/Info.plist")]
        if len(selected) != 1:
            raise ValueError("Expected exactly one Xbox 360 framework")
        prefix = selected[0][:-len(CORE+"/Info.plist")]
        for item in z.infolist():
            if item.is_dir() or not item.filename.startswith(prefix):
                continue
            rel = item.filename[len(prefix):]
            if not any(rel.startswith(part+"/") for part in PARTS):
                continue
            path = PurePosixPath(rel)
            mode = item.external_attr >> 16
            if path.is_absolute() or ".." in path.parts or stat.S_ISLNK(mode):
                raise ValueError("Invalid dependency path")
            if "_CodeSignature" in path.parts or path.name == "embedded.mobileprovision":
                continue
            out = app / rel
            out.parent.mkdir(parents=True,exist_ok=True)
            with z.open(item) as src, out.open("xb") as dest:
                shutil.copyfileobj(src,dest)
            if mode & 0o111:
                out.chmod(0o755)
    for part in PARTS:
        bundle = app / part
        info = plistlib.loads((bundle/"Info.plist").read_bytes())
        binary = bundle/info["CFBundleExecutable"]
        binary.chmod(0o755)
        print(part,info["CFBundleExecutable"],info.get("MinimumOSVersion"),binary.stat().st_size)
        if part in (TUNNEL,HELPER):
            info["CFBundleIdentifier"] = PLAYER + (".Tunnel" if part==TUNNEL else ".JITHelper")
            info["CFBundleVersion"] = "4"
            info["CFBundleShortVersionString"] = "0.4.0"
            (bundle/"Info.plist").write_bytes(plistlib.dumps(info))
    notices = app/CORE/"DeveloperNotices"
    if not (app/CORE/"Acknowledgements.json").is_file() or not list(notices.glob("*.txt")):
        raise ValueError("Missing runtime notices")

def write_info(app, simulator=False):
    info = plistlib.loads(Path("App/Info.plist").read_bytes())
    usage = "Для настройки подключения разработчика на устройстве и локальной игры."
    info.update(
        CFBundleIdentifier=PLAYER, CFBundleDisplayName="XboxForge Play", CFBundleName="XboxForge Play",
        CFBundleExecutable="XboxForgePlay", MinimumOSVersion="26.0",
        CFBundleSupportedPlatforms=["iPhoneSimulator" if simulator else "iPhoneOS"],
        UIDeviceFamily=[1,2], UIFileSharingEnabled=True, LSSupportsOpeningDocumentsInPlace=True,
        UIApplicationSupportsIndirectInputEvents=True, GCSupportsControllerUserInteraction=True,
        GCSupportedGameControllers=[dict(ProfileName="ExtendedGamepad")],GCSupportsGameMode=True,
        UISupportedInterfaceOrientations=["UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationLandscapeLeft","UIInterfaceOrientationLandscapeRight"],
        NSLocalNetworkUsageDescription=usage, NSBonjourServices=["_http._tcp",
            "_remotepairing._tcp","_remotepairing-pairable-host._tcp"],
        NSMicrophoneUsageDescription="Микрофон для голосового чата в играх.",
        NSCameraUsageDescription="Камера для сканирования QR-кода профиля в XeniOS.",
        NSFaceIDUsageDescription="Подтверждение входа в профиль XeniOS.",
        NSMotionUsageDescription="Движение головы для пространственного звука игры.",
        NSBluetoothAlwaysUsageDescription="Подключение игровых контроллеров.",
        NSPhotoLibraryAddUsageDescription="Сохранение снимков экрана игры.",
        UISupportedExternalAccessoryProtocols=["com.xiaoji.M2boot"],
        BGTaskSchedulerPermittedIdentifiers=[PLAYER+".pairing"],
        UIBackgroundModes=["processing"],LSApplicationQueriesSchemes=["stikjit"],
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
    def requests(suffix):
        caps = {"application-identifier":PLAYER+suffix,"get-task-allow":True}
        if suffix != ".JITHelper":
            caps["com.apple.developer.networking.networkextension"]=["packet-tunnel-provider"]
        if not suffix:
            for k in ("increased-memory-limit","increased-debugging-memory-limit","extended-virtual-addressing"):
                caps["com.apple.developer.kernel."+k]=True
        return caps
    apply(app/TUNNEL,requests(".Tunnel"))
    apply(app/HELPER,requests(".JITHelper"))
    apply(app,requests(""))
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
    print("PASS Xbox 360 ABI, ARM64, embedded libraries and extensions")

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
        fetch(f"https://github.com/ibuhs/Xenith/releases/download/{RELEASE}/{ASSET}",ASSET_HASH,cache/ASSET)
        extract(cache/ASSET,args.app)
        write_info(args.app)
    elif args.step=="finish":
        check(args.app)
        sign(args.app)
    else:
        write_info(args.app,True)
