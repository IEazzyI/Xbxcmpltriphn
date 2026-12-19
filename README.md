# XboxForge

Experimental iPhone static compiler for a small subset of Xbox 360 PowerPC instructions. Download XboxForge-unsigned from the Build XboxForge IPA workflow. The IPA contains the compiler itself.

## Local compilation

Select a big-endian .ppc function (up to 64 KiB), an unencrypted uncompressed XEX2 with a directly mapped MZ image, or an XDVDFS ISO containing default.xex at its root. Only the entry function is attempted. The app reads the input locally and offers a share sheet for entry.arm64.bin.

The binary is raw little-endian AArch64 code. The calling convention expects x0 to point to 32 writable host-endian UInt64 registers. Supported instructions include addi, addis, ori, oris, xori, xoris, add, subf, and, or, xor, forward relative b and terminal blr. Unsupported operations stop translation. No JIT or execution of user files on the phone.

## Tests

Test PPC core builds synthetic XEX and ISO fixtures, compares native output and links a fixed test function into an ARM64 harness on macOS. No game data required.

## Limits

No game IPA export, GOD, general PE loader, Xbox kernel, Xenos GPU, audio or controller runtime. Commercial games are not playable.
