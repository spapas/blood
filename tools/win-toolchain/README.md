# Bundled Windows toolchain (fork)

Goal: a Blood Windows archive that builds and tests programs on a clean
Windows 10/11 x64 machine without Visual Studio Build Tools, the Windows SDK,
Clang, or a separate LLVM install. The fork carries its own LLVM runtime and
system libraries, the way Go ships its own linker.

Layout in `blood-<ver>-windows-x86_64.zip`:

```
bin/blood.exe                compiler (built by GitHub CI or a prior Blood)
bin/LLVM-C.dll               in-process code generation backend (LLVM 21.1.8)
bin/bdev.exe                 maintenance build tool
share/blood/win-x64/bin/lld-link.exe
share/blood/win-x64/lib/*.lib  import/CRT sysroot (MinGW-w64 derived)
share/blood/std-store/...    precompiled standard library
```

Compiler changes in this fork:

- `compiler/emit/cc_digest.blood`: enables the in-process libLLVM backend on
  Windows for Dev, Test and Release, so `blood build`/`blood test` never spawn
  `clang.exe`.
- `compiler/drive_core/toolchain/win_lld.blood`: discovers the bundled
  `share/blood/win-x64/{bin/lld-link.exe,lib}` next to the installed
  `blood.exe` (or `$BLOOD_WIN_TOOLCHAIN`) before probing Clang, and adds
  `/alternatename:__image_base__=__ImageBase` plus
  `/alternatename:__chkstk=___chkstk_ms` for the sysroot CRT.
- `bin/LLVM-C.dll` is already discovered by `compiler/emit/libllvm/locate.blood`
  as a sibling of `blood.exe`.
- `tools/install/package-windows.ps1` accepts `-LLVMDll` and
  `-WindowsToolchainDir`; `tools/install/install.ps1` installs and reports the
  bundled `share/blood/win-x64` directory.

## Reproduce the sysroot

On Ubuntu 24.04 (or inside Docker):

```sh
apt-get update
apt-get install -y mingw-w64-x86-64-dev gcc-mingw-w64-x86-64
sh tools/win-toolchain/make-sysroot.sh /tmp/sysroot/lib
```

Then stage it as `<toolchain>/lib` with `lld-link.exe` under
`<toolchain>/bin` and pass both to `package-windows.ps1`.

## Known limits for this milestone

- No Clang is bundled. Packages with `c_sources` (C FFI) still need a
  separate C compiler; plain Blood programs, `std`, `blood test` and
  `blood build` do not.
- `pkg/ui` GPU desktop packages may need additional import libraries (D3D12,
  DirectWrite, etc.); the base sysroot carries the libraries the compiler and
  standard library link (`kernel32`, `synchronization`, `bcrypt`, `ws2_32`,
  `ucrt`/`msvcrt`, `vcruntime`).
- A self-hosted COFF linker/backend in Blood is out of scope for this step.
