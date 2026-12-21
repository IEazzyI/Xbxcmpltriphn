# XboxForge 0.6.0

## XboxForge Play • iPhone and iPad, iOS 26+

**Компилятор → Собрать IPA из ISO или XEX** builds an app for one local game, entirely on the phone. The game remains in Documents. Save the original before replacing any app. Sign the resulting IPA from **XboxForge Play → Сборки**, including the embedded frameworks, with the same identity, entitlements and app ID as the builder. Install over it without deleting the app. Open **Игры** and launch the same disc. The launch log reports the first executed ARM64 block. A different game uses the interpreter. The installed app can build another game.

0.6.0 uses a hybrid CPU. A static compiler inspects the entire CODE section and emits ARM64 leaves for register arithmetic, comparisons, rotates, LR/CTR transfers and branches. Other instructions use the existing XeniOS-backed interpreter. Before entry, check every word against current guest memory, including patched imports. Native code runs only from a framework in the installed bundle. Compilation requires a local ISO or XEX2 file (XEX up to 96 MiB, module up to 64 MiB, generated section up to 256 MiB). No JIT. The unsigned output contains generated code and a PC lookup table for the selected disc. Keep it private.

ReXGlue supplies the branch and interrupt conventions. XenonRecomp informs the block analysis. The disc profile follows NativeiOSPorts. For Far Cry 3 the 457 additional function boundaries from F-Cry3-NX require the exact matching XEX. See Play/Credits.txt for revisions and licenses. Profile matching does not confirm playability. The simulator round trip uses a synthetic executable and a fixture loader. The Apple silicon test links generated machine code into an executable and compares it with the interpreter.

0.5.8 shares reservation tracking across guest CPUs and kernel interlocked operations. A store to the same 128-byte region invalidates a reservation even if the old value is restored. VMX element loads now fill the aligned vector. Spin waits can yield to runnable threads. On title reset the interpreter observes cancellation and a blocked audio callback can leave a single-object wait when the mixer stops.

**Журнал запуска → Скопировать последний отчёт** keeps the latest PowerPC fault across app restarts, with the failing instruction, guest registers, recent loads and calls. The same details go to the engine log. Tests use synthetic accesses to 3F800004 and 1337F031. The original log lacked instruction words and registers, so the cause of the failure at 836ADD14 still needs confirmation on an iPhone.

0.5.7 delivers guest data access violations to the Xbox kernel's exception dispatcher. A game handler can repair a pointer or mapping and retry the instruction, or resume at another address. The interpreter stops on an unhandled fault, an invalid continuation or a failed retry. The zero page remains protected. The regression uses the reported PC 8384C6D0, LR 83479920 and zero r10 and r11 with synthetic caller instructions and test handlers. Whether the game handles this fault on device is still unknown.

Tap **Скопировать отчёт** for the complete error, including up to 32 executed instructions and recent calls from the failing interpreter invocation. The launcher also keeps it in **Журнал запуска** for the current session. The history contains guest addresses, instructions, selected register values and kernel export names. This release also corrects wrapping PowerPC word masks and calls kernel export trampolines with their registered signature.

0.5.6 resolves physical RAM aliases for interpreter data accesses. When a physical window has no local allocation, the backing pages and an owning virtual view must both permit the transfer. Explicit protection, reservations and MMIO remain distinct. The regression at PC 0x8384C6D0 uses 0x7D2A592E (`stwx r9,r10,r11`) on a synthetic memory map. The actual game registers were unavailable. The startup check tests indexed stores in local memory. The error alert now includes the guest address, transfer width, failure reason and link register. Tap **Скопировать ошибку** to copy it.

0.5.5 adds the missing VMX integer operations, including halfword merges, saturation, shifts, comparisons, products, reductions and pixel conversion. The regression at PC 0x8241FAC4 runs 0x1000684C (`vmrghh v0,v0,v13`) with overlapping registers. The startup log now reports a short self-test combining this instruction with the VMX128 unpack instruction from 0.5.4 (0x1BE4FFF5). Both tests use synthetic data. Launching the full game on an iPhone is still unverified.

The **XboxForge Play** workflow produces **XboxForge-NoJIT.ipa**. The experimental software CPU reads PowerPC instructions as data and executes them directly. It never generates executable pages. No debugger, VPN, device pairing or JIT helper is used. No game content or signing credentials are bundled.

1. Sign the ad-hoc artifact with your own profile. The application requests increased memory and extended virtual addressing. A missing capability can limit large games.
2. Open the app once. In Files, move an ISO or the entire game folder into **On My iPhone → XboxForge Play**. Leave default.xex and its assets together. Keep GOD packages beside their .data folders. The app plays files in place and scans subfolders, including the older Xbox 360/games location.
3. Return to **Игры**. If a transfer finishes while the app is already visible, tap **Обновить список игр**. The compiler tab lists ISO, XEX and PPC files under **Собрать IPA из ISO или XEX**.
4. Select the game. The menu opens per-game settings. If execution stops, check the log for the guest PC and instruction word.

The [pinned Xenith source](https://github.com/ibuhs/Xenith/tree/c6332207adb7951a66606db4ed76d0fd3adc2ca2/emulators/xbox360) supplies X360iOS (XeniOS/Xenia) for the game loader, filesystem, XAM and kernel exports, Metal graphics, input and audio. Engine/prepare.py replaces the guest CPU backend, removes the dynamic translator from the execution path and excludes the developer components. The interpreter covers a subset of Xenon, including scalar, floating point, VMX and VMX128 instructions. Reservations, exception handling and FP status are incomplete. Expect slow execution. No retail title has been confirmed playable. The built-in Pulse score runs through the same software CPU. The separate compiler tab still supports ahead-of-time compilation.

Run `c++ -std=c++20 -pthread -O2 Tests/PlayerCPU.cpp -o /tmp/ppc && /tmp/ppc` for the portable CPU tests. To package the device app on an Apple silicon Mac with Xcode 26, check out ibuhs/Xenith at the revision in play.yml under build/vendor, then run `bash Engine/build-core.sh && bash Play/build.sh iphoneos` from a clean checkout. The simulator uses an Objective-C fixture to exercise the host contract. It checks the startup scan, file identity for an 8,738,846,720-byte sparse image, nested folders, legacy files, renames and removal. This does not test a physical device or retail disc. It also checks 7,777 rounds of interpreted Pulse against the ahead-of-time ARM64 version. The device framework requires an actual iPhone or iPad.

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
