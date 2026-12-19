# XboxForge 0.2

Experimental iPhone PowerPC compiler, targeting iOS 17 and up. No game assets, certificates or JIT required for the bundled test. Get the unsigned archives from Build XboxForge IPA under Actions.

## Quick check

* Sign and install XboxForge. Select **Собрать игру Pulse**, then save Pulse.ipa, sign and install it. Alternatively use the prebuilt Pulse-unsigned artifact. Press the button or gamepad A while the white cursor overlaps the green zone.
* Pulse is an original compiler test. The score, streak and lives are computed by the translated PPC function. SwiftUI handles display, input and timing. A successful Pulse launch does not demonstrate compatibility with retail Xbox 360 titles.
* Importing a different supported function exports PPC Lab, a standalone register test with an editable r3. It uses the same bundle identifier for subsequent tests. The original binary export is still available.
* To inspect Far Cry 3, import the Xbox 360 ISO or default.xex and share the log. XboxForge recognizes title ID 5553088C. Header recognition is independent of executable support. No files are uploaded.

## Scope

The compiler processes a single big-endian .ppc function of up to 64 KiB, an entry window of a plain mapped or Basic XEX2, or default.xex at the root of an XDVDFS image. It cannot run Far Cry 3. Missing pieces include the general loader, GOD, LZX, memory and thread runtime, Xbox system libraries, game-specific initialization, Xenos rendering, game audio and input APIs. Encrypted images stop at metadata. Files using unsupported instructions fail explicitly.

The native code takes a pointer to 32 host-endian UInt64 GPRs in x0. The subset includes addi, addis, ori, oris, xori, xoris, add, subf, and, or, xor, forward relative b, CR0 cmpwi/cmplwi fused with a forward conditional branch and blr. No calls or loops. A reserved section in our unsigned ARM64 runner receives the compiler output at packaging time. Sign the completed IPA externally.

## Verification

Test PPC core builds synthetic XEX and ISO fixtures. Build XboxForge IPA checks ZIP integrity, executable permissions, plist, ARM64 and exact emitted bytes, then executes the same Pulse code on Apple silicon across 7,777 cursor/target pairs. These tests do not use a retail game.
