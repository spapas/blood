# FFI, C ABI and WebAssembly

`extern service`, `@export`/`@c_fn` and `std.os.Libc` need `ffi: Ffi { symbols: [...] }` (exact or trailing `*`). List Obj-C selectors/classes, `"_Block_copy"` for `@objc_block`, and `"@indirect"` (never matched by `*`). `std.os.Libc` alone: `Ffi {}`. External FFI deps (even indirect) need `Dep { allow_ffi: true }` or a root `Grant { via, allow_ffi: true }`; list callbacks in `allow_callbacks`. With `allow_ffi`, `main` or tests can `provide` a direct dep's service without `ffi`.

C build: `Ffi.{common,macos,linux,windows}` `Link`s: `c_sources`, `include_dirs`, `c_flags`, `libs`, `lib_dirs`, `frameworks`, `ld_flags`. Native `ld_flags` are `-pthread`, `-Wl,-rpath,<dir>`, `-L<dir>` (no space; a path inside the package such as `vendor/lib`, or one under `/usr/lib`, `/usr/local/lib` or `/opt/homebrew/lib`) and, in `windows`, `-Wl,/SUBSYSTEM:WINDOWS`. On macOS, `-Wl,-rpath,@loader_path/lib` finds a shared library in a `lib` folder next to your program. Linux's `$ORIGIN` is refused.

## Imports: `extern service`

`extern service Name { fn op(p: T) -> R = "c_symbol"; }`

- `x: [T]`/`mut x: [T]`: `(ptr, size_t)`. `@ptr x: [T]`, `@ptr mut x: [T]` and `@ptr x: Option<[T]>`: flat `T *` (`.None` is `NULL`).
- Flat `@repr(C)` structs/tagged enums: `s: S` is `const S *`, `mut s: S` `S *`, `move s: S` `S` by value (`NSRange`); `@repr(transparent)` by value unless `mut`; returns by value (`@export` too).
- A buffer is freed after its last use, even if C still holds its address. To keep it until the block ends, write `defer keep(v)`, where `priv fn keep<T>(_v: T) {}`.
- `std.ffi.CStr`: NUL-terminated `const char *`; `c"..."` static; `from_str`/`from_bytes` need `std.mem.Arena`, fail `std.Malformed` on NUL.
- `fails { std.os.Errno }`: negative result fails with errno.
- `std.ffi.{Ptr, MutPtr}`: `from_raw`/`read`/`write`/arithmetic need `std.Unsafe` (local `ffi` only); `raw`/`null`/`is_null` don't. `CSize.from_u64`/`to_u64`.
- Handles (C ptrs/`@objc`/`@objc_super`; `@objc_class` no `Option`): `@repr(transparent) struct H { priv raw: u64 }` (`priv` required; `pkg/objc`, 1-`priv`-variant `u64` enum). `NULL`/`nil` traps `assertion_failed`; use `Option<H>`.
- `@objc_block("once"|"repeatable") fn mk(f: A -> R) -> objc.ObjcBlock<fn(A) -> R>` (`OnceBlock` for `"once"`, no `fails`): closure parameter, `fn(...)` type argument. Linear 64-bit Darwin heap block; release via `objc.block_release`/`once_block_release` (`BlockSys`, `DarwinBlockRuntime`); `"once"` traps on reuse. Captures copyable values (`"once"` also moves owned; no borrows/`mut`/`linear`/pinned/atomics/align>16); may run off-thread.

## Exports: `@export`, `@c_fn`

`@export("f") pub fn f(s: [u8], mut e: [u8]) -> i32`: non-generic, no `fails`, `needs` only non-`@indirect` `extern service`s. One without `needs` can wire `provide { L }` itself (nest `std.Unsafe` if needed), except in a fetched package. In Blood, only `main`, a test or another such export of the package can call it, so put shared code in a plain `fn`.

- `[T]`/`mut [T]`: `(ptr, size_t)`; `(NULL, 0)` empty, `(NULL, n>0)` traps; `mut` disjoint. No slice returns: `Ptr<u8>` + `mut u32`, or pack `u64`.
- Only `@c_fn` callbacks marked `signal_safe: true` can be signal handlers.
- `NULL` for a `CStr`, `std.ffi.Ptr`, `std.ffi.MutPtr` or struct traps on entry, including wasm32. If C may pass `NULL`, write `p: Option<std.ffi.Ptr<T>>` (`MutPtr` and `CStr` too). Native `staticlib`/`cdylib` entries (except `signal_safe`) return zero on trap. Check `blood_last_trap_code()` immediately on the same thread (0 = success).

## `abi.C`, `bind.Pack`

`@repr(C)` structs/unions and `@repr(C, uN|iN)` payload enums are ABI shapes. Union fields share offset 0: writing with inaccessible private fields/variants needs `std.Unsafe`.

```blood
@repr(C) @derive(abi.C, Copy)
pub struct Quad {
    rect: simd<f32, 4>
    color: u32
}
```

- `abi.C.c_decl(Option<Quad>.None)` -> C11; `abi.c_header("TYPES_H", [d1, d2])` joins them.
- `@derive(abi.C)` on non-generic `fn`/`extern service` -> `C_for_<name>() -> str` (`@export` name).
- `@derive(bind.Pack)`: `v.pack(mut out)`, `bind.reader(b)?`, `bind.Pack.unpack(b, mut r)?`, `bind.finished(b, r)?`.

## Builds

`blood build`:
- `PKG --emit cdylib --emit-header out.h -o libfoo.so`: shared lib, hidden runtime.
- `PKG --emit staticlib --target ios-arm64 -o libfoo.a`: Apple arm64 per slice, Linux x86-64/arm64 (glibc/musl; not Android).
- `app.tick --dev --emit dylib --state-type app.State -o tick.dylib`: hot-reload for `--export-rt` host.
- Apple: `ios-arm64`, `ios-sim-arm64`, `maccatalyst-arm64`; `tvos`/`visionos`/`watchos` + `-arm64`/`-sim-arm64`. SDKs: `BLOOD_IOS_SDK`, `BLOOD_XROS_SIMULATOR_SDK`, etc.
- `--emit-header` roots `@export`s; declares `blood_thread_enter`/`leave`, `blood_last_trap_code`/`msg`, `blood_cdylib_last_trap`. `--rt-prefix NAME` renames; non-`blood` hides `staticlib` internals (unique to link 2+).

## WebAssembly

`blood build app.main --target wasm32-wasip1 -o app.wasm` (or `wasm32-unknown-unknown --emit cdylib`, `--export-memory`). One thread (`Tasks.width() == 1`; `PoolTasks` runs inline). WASI: `std.sys.Stdio` only. SIMD128 on (`BLOOD_CPU=-mno-simd128` off). Wasm `ld_flags`: `--allow-undefined`, `--export-memory`, `-L<dir>` (`-pthread` and `-Wl,-rpath,<dir>` are native-only); else `BLOOD_WASM_LD`.

- Imports: `extern service` + `ffi.symbols`; Wasm `common: Link { ld_flags: ["--allow-undefined"] }` needs its own package.
- Buffers: `[T]`/`mut [T]` or `Option<Ptr<T>>`/`MutPtr` + `CSize`. JS: `u32` signed (`x >>> 0`), `u64` `BigInt`; refresh views on `memory.grow`.
- Scratch: `e.blood_alloc(n, 16) >>> 0` (0 fails), `e.blood_free(p, n)`; call `__wasm_call_ctors()` once if exported.

See also: `blood guide std`, `blood map --sig 'abi.*'`.
