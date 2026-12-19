# XboxForge 0.4.0

## XboxForge Play • iPhone and iPad, iOS 26+

Get **XboxForge-Play** from the **XboxForge Play** workflow. This is the build with the Xbox 360 runtime. It is separate from the iOS 17 compiler. No games, console keys or user credentials are bundled.

1. Extract XboxForge-Play.ipa and sign it for development, keeping both embedded extensions. The app asks for extended virtual addressing, increased memory and debugging memory, and a packet tunnel. The app and extensions need separate App IDs. The distribution artifact is signed ad hoc for packaging. The signing profile must support the requested capabilities.
2. Open **Игры → Настройки XeniOS и JIT → Developer Connection** to configure JIT on your own device. XeniOS handles the developer connection and may request approval for its local VPN. No pairing file, game or certificate is needed by GitHub Actions.
3. Use **Добавить игру** to copy your own Xbox 360 ISO, ZAR, supported package or a single extracted folder. Select the entire folder containing default.xex and its resources. Keep GOD packages with their .data directories. A standalone program with another .xex filename can also be imported. Allow space for a local copy.
4. Tap the title to play. Use the ellipsis for per-game settings and the runtime menu to quit. Refresh to rescan. Compatibility and performance depend on the title, OS, device and signing. JIT is required for emulation. A successful import or launch request is not proof that the game rendered a frame.
5. The built-in Pulse demo runs directly without JIT. The compiler tab also exports standalone unsigned apps.

Play hosts the Xbox 360 component of [Xenith emulators-v0.2.0](https://github.com/ibuhs/Xenith/releases/tag/emulators-v0.2.0). The loader, guest CPU, kernel/XAM services, Xenos/Metal renderer, input and audio come from X360iOS (XeniOS/Xenia). The build takes only that component, StikJIT and its two support extensions from the hash-pinned release. See [source and build scripts](https://github.com/ibuhs/Xenith/tree/c6332207adb7951a66606db4ed76d0fd3adc2ca2/emulators/xbox360), Play/Credits.txt and the in-app notices. The dependency stays separate from the compiler-only distribution.

Build with Xcode 26 or later on Apple silicon in a clean checkout using `bash Play/build.sh iphoneos`. The device job checks the actual framework's ABI, architecture, dependent libraries, bundle signatures and IPA contents. The simulator job uses a test-only Objective-C fixture to exercise the host contract and the actual compiled Pulse scoring routine. It cannot run the device framework or establish retail compatibility.

## XboxForge compiler • iOS 17+

Experimental PowerPC static compiler for iOS 17+. It can build small programs on the phone without JIT. The compiler alone cannot run commercial Xbox 360 titles. No game content or signing material is bundled.

## Try the build

Download XboxForge-unsigned under Actions → Build XboxForge IPA. Sign and install XboxForge. Each exported IPA also needs signing.

* **Собрать тест функций** builds PPC Lab. Set r3 to 0 and run. The expected value is 55 (hex 37). Two functions save the link register to a guest stack frame, sum ten numbers with a CTR loop and store the answer in big-endian order. The PPC-Lab-unsigned artifact also contains this app, Sum.ppc and Sum.cpp.
* **Собрать игру Pulse** builds an original timing demo. Press A or tap while the white cursor is inside the green zone. PPC computes the score, streak and lives. SwiftUI handles display, input and timing.
* **Выбрать ISO, XEX или PPC** reads the file locally and exports plain C++17, AArch64 bytes and, if the code fits, a standalone PPC Lab IPA. All PPC Lab exports use the same bundle identifier. Reset the registers between independent tests.

## How it works

The design follows the ahead-of-time analysis and generation approach used in [ReXGlue](https://github.com/rexglue/rexglue-sdk) and [NativeiOSPorts](https://github.com/ibuhs/NativeiOSPorts). XboxForge implements its own small compiler. It does not bundle those projects, Xenith or XeniOS.

1. Read a big-endian .ppc program up to 64 KiB, a plain mapped or Basic XEX2, or root default.xex in an XDVDFS ISO. XEX analysis includes up to 64 KiB on either side of the entry address. Encrypted XEX files stop after metadata. Title ID 5553088C identifies Far Cry 3 only.
2. Discover reachable instructions, direct calls and their continuations. Validate both sides of conditional branches. Reject unsupported instructions and escapes from the window. Return destinations are limited to the 256 allowed call sites and the initial return sentinel.
3. Lower the same graph to C++ and ARM64. The phone packages ARM64 directly into a 256 KiB section of the unsigned runner. It requires no C++ toolchain on the device. Larger outputs can be exported separately if branch ranges permit.

The 0.3 ABI changes both the arguments and the return type. See Runtime/Entry.h. Supply 32 host-endian uint64_t GPRs and a separate 65536-byte RAM buffer. The runner zeros RAM for each invocation and starts r1 at 0xff00 on reset. Guest addresses use the low 32 bits. LR starts at 0xfffffffc, CTR at zero. The compiler supports relative b/bl, blr, CR0 word comparisons, conditional and CTR loops, LR and CTR moves, selected integer arithmetic and logical operations, rlwinm, and immediate byte, halfword, word and doubleword memory transfers. The runner stops after 65536 instructions. A failing run can leave partial register updates.

This compiler does not include a general executable loader, LZX, GOD, Xbox system calls, threads, game memory map, Xenos renderer, audio, or title-specific patches. The test programs exercise the compiler only.

## Verify

Run `bash Tests/graph.sh` on Linux or macOS with Python 3 and a C++17 compiler. It compiles and executes generated C++ and checks rejected inputs. Apple silicon also executes the generated ARM64. GitHub Actions checks XEX and ISO fixtures, validates unsigned IPA contents and tests both apps in iOS Simulator.
