# Standalone Win64 backend (fork work log)

Goal: build and run Blood programs on Windows x86-64 without Visual Studio Build Tools, an
SDK, Clang, LLVM-C.dll, or an external linker.

## Current design

- `compiler/asm/native` lowers direct BIR to native x64 machine code. Fastcc follows the Win64
  ABI: four positional GP/XMM slots, 32-byte shadow space, stack arguments after the slots, one
  to three words returned in `rax, rdx, rcx`, and larger results through a hidden `sret` pointer
  in `rcx`. C calls use the Win64 C ABI and generated `jmp [rip+IAT]` thunks for `.System`
  imports.
- Standalone Windows executables are native `DevUnit`s packed directly into PE32+ images by
  `compiler/dev_x64/pe.blood` and `pkg/binfmt`. There is no COFF link step on this path. The COFF
  object writer and native linker remain available for `--emit obj` and Linux probes.
- `compiler/emit/dev/x64.blood` accepts standalone output only when the graph has no companion
  units, uses only supported type glue, and the entry function is a simple `main` (`()` or `u8`,
  no parameters/caller site), a Windows fallible `main` (unit or `u8` Ok result) whose Result
  ABI is scalar, word-pair, or sret (alignment <= 16, size <= 64 KiB), or a Windows test batch
  dispatch unit `(idx: u64, words: u64..., [mut std.Tape]) -> u64` (0 pass, else error tag). The
  fallible or test entry ABI rides in a reserved `__blood_entry_abi` const so warm snapshots
  invalidate with the consts; the PE entry stub calls `main` with `rcx = result` when sret,
  checks tag `0` for Ok, loads the `u8` Ok payload when present, and exits `0` on Ok, the Ok
  code, or `1` on failure. Unsupported fallible result ABIs (niche, single/three-word coerced,
  invalid tag width, invalid sret size/alignment, or scalar with `u8` payload) and unsupported
  test batch report shapes fail with a specific `entry` error before provider probing; Windows
  standalone declines report their underlying reason.
  A fallible `main` failure prints `blood failure: <error type>\n` to stderr via UCRT `_write`
  using the reserved `__blood_entry_errors` name table (`error_count` in the entry ABI), then
  exits `1`. For a test batch the stub parses strict decimal u64 `argv[1..]` into the Win64
  argument slots (`rcx, rdx, r8, r9` plus stack words); empty, signed, whitespace, trailing, or
  overflowing words exit `2` before any test runs. It supports `-r <dispatch> <start> <count>`
  seed ranges and `-b <dispatch>...` multi-dispatch runs that pre-validate every index, zero-pad
  trailing words, and stop on the first nonzero returned tag. The stub exits `1` on a nonzero
  error tag, writes the `BLOOD_TEST_DONE1` sentinel through UCRT
  `getenv`/`_open`/`_write`/`_close` on exit `0`, and maps `__blood_dev_check` to the trap stub
  (exit `101`). A taped Win64 batch records the optional trailing parameter in
  `__blood_entry_abi` and the five property helper pointers in `__blood_entry_prop_rt`. Its `-p`
  mode accepts `-p <dispatch> <seed> <target> <max> <mode> <zero_probe> <nonce> <slot> [token]`,
  runs zero-probe/live/strict-replay trials, writes 64-byte checksum progress slots through the
  helpers, exits `2` on harness/argument or replay-drift errors and `125` when a terminal slot
  write fails, and jumps to the completion sentinel only on a clean exit `0`. Windows K2 tests
  route standalone publications directly to `K2Exec.Binary(dest)`; the default Windows x86-64
  test backend is direct `x64`, including taped and property tests.
- Runtime state needs no external provider module: per-thread `RtTls` plus 18 state slots live in
  a lazily allocated 656-byte `TlsAlloc` block, process-wide slot 2 (`ARENA_CAP`) is 1 MiB in PE
  `.data`, and the first thread block seeds the entry arena block.
- Runtime helpers are staged through SysV-style `.A0..A5` lanes. On Win64 `call_sym` remaps them
  into Win64 argument registers and stack slots, and `RtAlloc`/`RtFree` use the same staged call
  path before `malloc`/`free`. The callee-saved GP mask includes `rdi`/`rsi`;
  FP allocation is limited to volatile `xmm2..xmm5`.
- On Windows the dev projection lowers non-`std.rt` std units and every `std.rt` unit directly,
  except `std.rt.print_*` (`printf`/`putchar` are not bridged in the standalone PE). Direct
  runtime bodies include allocator/slab/arena, strings, buffers, sync/task, and thread state.
  Only units reachable from the entry through direct bodies, explicit runtime units seeded from
  the bundle, and resolved unit refs are lowered; traversal stops at provider boundaries, so
  unreachable `std.tasks` helpers pulled into the closed graph by a provider body do not enter the
  direct cut and do not require their provider symbols. Win64 direct units whose type table has
  `str` or `buf` also bind `std.rt.buf_alloc_exact_buf` so inline string/buffer operations can
  allocate through the runtime store.
- On Win64, captureless closures with no `requires` checks become direct `.Tail` function pointers;
  captured closures without a task-packet shape, including failing-forwarding closures (whose
  trailing publish bool and `CallbackResult` return use the ordinary parameter and return ABI)
  and `requires`-checking closures, emit local native `qfnthunk_*` adapters. A `requires`-checking
  body receives the host caller name and sentinel `-1` site lanes from the adapter. Task packets
  keep using LLVM glue.
- The PE image has four sections: `.text`, `.rdata`, `.data`, `.idata`. Writable runtime state
  lives in `.data`:
  - compiler step counter at offset 32
  - TLS block at offset 64 (512 bytes), initialized with `TLS_FLAG_EXT_512`
  - `RtRoot` at offset 576
  - `tid` at offset 1600
  - contiguous 22-slot runtime state table at offset 1616 (`standalone_state_bytes() == 1792`),
    shared by address getters and `__blood_rt_state_get`/`__blood_rt_state_set`; heap and copy
    deadlines initialize to `u64.MAX`; slots 18 and 19 cache the standalone Win32 I/O event and
    waitable timer handles; slot 20 holds the per-thread runtime block TLS index and slot 21 the
    unique-id counter
  - the PE entry stub runs UCRT `_set_app_type(_crt_console_app)`, `_configure_narrow_argv(1)`,
    `_initialize_narrow_environment`, then mirrors `__p___argc`, `__p___argv`, and
    `_get_initial_narrow_environment` into state slots `ARGC`, `ARGV`, and `ENVIRON` before
    calling `main`
- Standalone stubs:
  - static type glue (`drop_t`, `drop_slice`, `retain_t`, `rehome_t`, `buf_cow_t`, `dispose_t`,
    `dispose_cell_t`) and `__blood_blame` are no-ops, except Win64 `drop`/`retain` for `str`,
    `buf`, fixed arrays, tuples, structs, tagged enums, payload-wide niche enums, recursive
    cell enums, and `RuntimeCell` (`Shared`, `Channel`, `Sink`, `SlabArena`), `rehome` for
    inline-string holders, local arena `drop_slice` helpers, and `buf_cow` for `buf<T>`
    (composite recursion is capped at depth 8; union structs are a no-op because their members
    are plain; dispose glue stays unused by the direct path)
  - `std.rt.block_token_none`, `std.rt.enter_blocking`, `std.rt.affinity_cpus`,
    `std.rt.pool_host_wait_slice_ns`, `std.rt.cancel_scope_state`, and `std.rt.lockdep_*` return
    zero tokens
  - `std.rt.exit_blocking`, `std.rt.pool_block_hint`, `std.rt.poll_cancel_wake`,
    `std.rt.park_point`, `std.rt.cancel_wait_unregister`, `std.rt.net_wake_discard_mode`,
    `std.rt.net_wake_tls_install`, `std.rt.wake_cell_dec`, `std.rt.wake_check_live`,
    `blood_dev_arena_restore`, `blood_dev_arena_link_drop`, and `blood_dev_arena_release` return
  - `std.rt.cancel_poll_arm`, `std.rt.cancel_wait_register`, and `std.rt.cancel_poll_trackable`
    return `true` (no task cancellation scope in standalone)
  - `std.rt.temp_nonce` uses `rdtsc | 1`; `__blood_rt_trap` exits 101; the legacy
    `blood_dev_arena_alloc` stub still calls `_aligned_malloc(max(bytes, 1), max(align, 16))`
  - Win64 native lowering replaces the arena runtime hooks with an inline linked-block arena:
    allocations carry a 32-byte header and chain through state slot 6, restore/release walks drop
    nodes through state slot 3 and frees reached blocks, and owned arena slice element types get
    local `__blood_drop_slice_<tag>` helpers that drop elements at restore
  - synthetic aligned zero blob `__blood_buf_empty`
- Native Win64 runtime lowering intercepts `std.rt.cell_alloc_aligned` /
  `cell_free_aligned` with `_aligned_malloc` / `_aligned_free` (wide alignments store the base
  word eight bytes before the returned cell and charge `bytes + align + 8`, matching the runtime
  byte accounting), `rt_host_alloc_aligned` / `block_fresh` with `_aligned_malloc`,
  `arena_block_free` with `_aligned_free`, `RtFreeGuarded` with `_aligned_free`, guard/scrub/
  profiler calls as no-ops, `rt_sanitize_flags` as `0`, `hot_cell_wipe` with `memset`, treats
  inline park/wake ops and futex park/wake calls as single-threaded no-ops, and computes
  `std.rt.root_at` from `blood_dev_rt_root_address`.
  `std.rt.cpu_count` calls `GetActiveProcessorCount(0xffff)` and falls back to `1`.
  `std.rt.win_fls_io_event` and `win_fls_waitable_timer` cache handles in state slots 18/19 via
  `CreateEventW` / `CreateWaitableTimerExW`, `win_fls_discard_timer` closes and clears the timer
  handle, and `win_closesocket` calls the Winsock `closesocket` C import.
- Native Win64 lowering accepts `try_crypto_sha512_blocks`, `try_crypto_sha1_blocks`,
  `try_crypto_aes_ctr_xor`, and `try_crypto_ghash_blocks` after checking their bounds, returning
  false so `std.crypto` takes its pure-Blood fallback paths; `crc32_ieee_update` lowers to a
  bytewise reflected polynomial loop.
- Native string and buffer lowering:
  - UTF-8 validation inline (RFC 3629)
  - owned string copy, borrowed slices, characters, concatenation, pushes, interpolation
  - guarded heap allocation/growth for any element size using constant division for
    non-power-of-two strides; supports `Vec<str>` and 24-byte structs
  - `BufFilled` allocates any element layout inline: class-rounded payload up to 4 KiB,
    8-byte guard word, and `_aligned_malloc` with the element alignment (`> 16` honored);
    `BufGrowU8`/`BufPush` pass wide alignment the same way, and ZST push/reserve growth
    allocate guard-only class-0 blocks and round capacity inline without runtime helpers
  - `std.rt.buf_free_sized`/`buf_free_bytes` free non-null blocks with `_aligned_free`;
    `std.rt.buf_regrow_u8_val[_aligned]` allocates guarded blocks with exact requested capacity
    (class-0 32-byte blocks for ZST), copies the kept prefix, frees owned old blocks, and writes
    `(data, len, cap)`
  - Win64 inline lowering of the public `std.rt` string helpers `str_reserve`,
    `str_with_capacity`, `str_clear`, `str_zeroize`, `str_copy_bytes`,
    `str_clone_val`, `str_free_val`, `str_cap`, `str_equal`, `str_join`,
    `str_slice_v2`, `str_char`, `str_utf8_valid`, `str_push_bytes`, and
    `str_push_slow_place`, plus the `str_spare_*` and
    `str_slot_addr`/`str_place_parts` spare-buffer helpers; allocation uses
    `_aligned_malloc` with the 8-byte guard word and copies use `memmove`/`memcpy`
  - every Win64 inline allocation (strings, buffers, `BufFilled`, aligned cells) checks the
    `STATE_HEAP_ALLOCS` deadline before allocating and charges `STATE_HEAP_ALLOCS` /
    `STATE_HEAP_BYTES` on success; replaced owned string and buffer blocks are freed with
    `_aligned_free`
  - `std.rt.read_map_*` and `std.rt.ReadMap.close` lower directly using the Windows mapping
    helpers
  - `std.text.trim` / `contains`, `std.bytes.to_str` / `into_str`, `std.text.with_capacity`
    / `reserve` / `clear` / `zeroize` / `push_utf8` / `into_bytes` work standalone when their
    budgeted runtime state is available; `std.rt.str_into_buf` and its
    `priv.std_rt.str_buf_from_parts` intrinsic lower in the direct cut
  - Win64 raw `t_Str_` drop/retain glue lowers inline instead of calling the PE stub: drop frees
    a positive-cap heap block with `_aligned_free` (static, SSO, and borrowed caps skip); retain
    deep-copies owned or borrowed non-empty strings into a class-sized guarded `_aligned_malloc`
    block with heap gating/charging, and zeroes empty ones; composite type glue still uses stubs
  - Win64 raw `t_Buf_` drop/retain glue lowers inline for any element layout: drop walks owned
    elements through element glue, then frees a nonzero-capacity block; retain leaves static cap 0
    shared, zeroes empty owned headers, otherwise allocates a class-rounded guarded block with
    heap gating/charging, copies it, and retains elements; ZST buffers use a class-0 guard block
  - Win64 `Buf` copy-on-write glue lowers inline for any element layout: it allocates a
    class-rounded guarded block for `alloc_len`, copies the clamped `copy_len` prefix, retains
    copied elements, updates the handle, and returns the fresh data pointer; ZST buffers take a
    class-0 guard block
  - Win64 fixed-array, tuple, and struct drop/retain glue lowers inline from BIR layouts: arrays
    run element glue over a constant stride, tuples and structs run owned field glue at their
    layout offsets from a saved base pointer; composite recursion is depth-capped at 8, and
    union structs are a no-op because their members are plain
  - Win64 enum drop/retain glue lowers inline for tagged enums by reading the tag and running
    owned variant-field glue, for payload-wide niche enums by testing the niche word and running
    payload or single-field unit-variant glue, and for recursive cell variants by heap-allocating
    or freeing a headerless cell and recursively handling its owned fields; cell allocation uses
    `_aligned_malloc` with heap gating/charging; unsupported niche forms fall back to the stub
  - Win64 `RuntimeCell` glue lowers inline: `Shared`/`Channel`/`Sink` use an atomic refcount,
    drop owned payloads or channel buffers on the last reference (freeing buffers and cells with
    `_aligned_free`, honoring wide base words), and `SlabArena` drops through
    `std.rt.slab_free` while retaining traps
  - Win64 rehome glue lowers inline for `str`, fixed arrays, tuples, structs, tagged non-cell
    enums, and payload-wide niche enums, rewriting copied inline-string headers to borrow their
    source bytes; buffers, cells, and closures are left unchanged

## Completed commits

- `86bcc98b` Publish standalone Win64 PE images
- `21f8ffdc` Resolve system imports in standalone PE images
- `702dbe7a` Stub static Win64 type glue in standalone PE
- `fe080439` Remap Win64 C helper call arguments
- `6621e3b9` Lower Win64 string slices natively
- `61f4fea4` Lower Win64 string pushes natively
- `b5b629cd` Lower Win64 string constructors natively
- `6aff92af` Grow Win64 buffers without runtime helpers
- `49353122` Lower std units and byte growth on Win64
- `192de2a9` Lower Win64 buffer growth for item sizes
- `83d2ed6c` Validate UTF-8 and seed empty buffers on Win64
- `3f4cd9d0` Add runtime state cells to standalone Win64 PE
- `f1ec247a` Run stdio programs in standalone Win64 PE
- `af47fd7c` Grow Win64 buffers for any element size
- `8440c05b` Support fallible main in standalone Win64 PE
- `9d9c8328` Lower Win64 `std.rt` string reserve helpers inline
- `420289f2` Record latest standalone Win64 progress
- `e7bf33de` Stub dispose glue in standalone Win64 PE
- `b4855d59` Name missing glue in standalone decline
- `83f41ef6` Emit native Win64 closure adapters
- `aeec50fc` Support Fs I/O in standalone Win64 PE
- `4036f2f7` Lower clock and wipe helpers on Win64
- `b80fbbf3` Support arguments in standalone Win64 PE
- `43ac6b33` Lower str_copy_bytes natively on Win64
- `a117a508` Lower read-map helpers on Win64
- `bfd234d6` Stage Win64 allocations through C ABI
- `8387bdba` Decline native crypto intrinsics on Win64
- `13c2f56c` Lower CRC-32 updates natively on Win64
- `872cde06` Implement FLS event and timer cache on Win64
- `47a001f3` Support standalone Win64 time sleep
- `37aa7fc4` Pull runtime helpers into Win64 direct cut
- `23b85abb` Support Win64 standalone string spare helpers
- `4c33b3ea` Support Win64 standalone network runtime helpers
- `97d7e37b` Merge upstream `dev` into fork `dev`
- `e84da103` Lower Win64 slab and hot runtime helpers
- `abf63c98` Emit Win64 forwarding closure adapters
- `6560662f` Stub Win64 cancel scope state helper
- `b938be5c` Support standalone Win64 blood test dispatch
- `1c8785cb` Lower Win64 buffer fill and growth for all layouts
- `bd39bdbe` Lower Win64 cell and Shared offset helpers
- `537373f0` Lower Win64 buffer free and regrow helpers
- `6d7583aa` Accept Win64 slice drop glue stubs
- `83efc09a` Merge upstream `dev` into fork `dev`
- `1e552034` Restore Win64 standalone hot and net probes
- `d0f480913` Report fallible main errors in Win64 PE
- `6ad096e25` Support Win64 test batch multi-dispatch
- `f4dbe0bda` Charge Win64 heap counters and free old blocks
- `42a722ca9` Reject unsupported Win64 entry ABIs cleanly
- `353016266` Close standalone Win64 sockets with closesocket
- `1982b34db` Support std.text.into_bytes in standalone Win64
- `ede75fa92` Lower Win64 string drop and retain glue
- `0b0130135` Lower Win64 buffer drop and retain glue
- `32fa4b0c8` Lower Win64 array, tuple, and struct glue
- `cbe5289e3` Lower Win64 enum drop and retain glue
- `e69de9509` Lower Win64 buffer copy-on-write glue
- `917dcf972` Lower Win64 rehome glue
- `70455ebf6` Let Win64 closure adapters pass caller site
- `fcc42f779` Lower Win64 recursive cell enum glue
- `4a2de2aa2` Lower Win64 arena allocation and slice drops
- `e849c0023` Lower Win64 RuntimeCell glue and cell allocation
- `60f1904e6` Lower Win64 runtime string helpers inline

Verified manually without `LLVM-C.dll` (renamed): string interpolation (including `u64`, `i64`,
`f64`, `bool` holes), `str.push`/`show`, `std.text.trim`/`contains`, `std.text.split`/`join`/
`repeat`, `Bytes.to_str`/`into_str`, `Vec<u8/u16/u64/bool/str/Big>`, `Map<str, u64>`,
`std.json.decode<std.json.Value>` / `std.json.encode`, `std.sys.SystemStdio` output, simple
`main() -> u8` programs, captured `u64`/`bool` closure probes, `std.sys.Fs.exists`/`stat`/
`write_atomic`/`read_text`/`list`/`make_dir_all`/`rename`/`remove`/`remove_tree` and descriptor
I/O via `Fs.open`/`write_all`/`sync`/`read_at`/`write_at`/`truncate`/`close`, captured
`std.os.args` and `argv0_bytes` (including quoted arguments), `std.time` wall/timer formatting and
`std.time.sleep(50ms)` timing through the `Clock.Live` waitable timer, `std.Uuid.v4`, `std.rand`, `std.crypto.sha256`, `std.crypto.sha512`, `std.crypto.sha1`,
`std.crypto.aes_gcm_seal`/`aes_gcm_open`, `std.enc.hex_32`/`base64_str`, `std.hash.xxh64`,
`std.hash.crc32` short/long/continued inputs,
`std.path`, `std.os.mmap_ro`/`ReadMap.close`, `std.sys.Process.pid`/`self_path`/`run` with captured
stdout, `std.sys.Net` TCP and UDP sockets with `local_addrs`, `std.compress.gzip`/`zstd`
compression and decompression, `std.bigint` parse/add/format, `std.enc` push helpers,
`std.text` split/join/replace/repeat and `std.json`, and `std.f64.sqrt`. Fallible stub failure
paths exit 1;
fallible `main() -> u8` returns its Ok exit code. String builders exercise `with_capacity`,
`reserve`, `push_utf8`, `clear`, and `zeroize` with heap, SSO, and static origins. Slab/arena
allocation, growth, reset, release and aligned allocations pass standalone (`slabprobe`,
`arenaprobe`), as do `std.hot` box create/take/put/drop (`hotprobe`). Stdio probes exercise the
native Win64 forwarding-closure adapter through the console-write path without `LLVM-C.dll`.
Standalone `blood test` runs plain, multi-test cohort, failing (exit `101`), `-r` seeded, and
`-b` multi-dispatch tests without Clang/LLVM (`testprobe`, `hello`, and
multiprobe/failtest/seedprobe fixtures); `obj_coff64_tests` covers the test batch entry
ABI/stub imports and `native_dev_tests` covers the Windows default direct test backend. Strict
standalone `obj_coff64_tests` passes 36/36, `native_dev_tests` passes 24/24,
`native_zst_buf_tests` 3/3, `native_fast_tests` 17/17, `native_unwind_tests` 3/3, and
`elf_tests` 8/8 on Windows without Clang/LLVM provider symbols.
After merging upstream `dev` the compiler and sealed `std-store` (388 source files) rebuild on
Windows, and standalone probes (`hello`, `miscprobe`, `fsops`, `strslice`, `encprobe`,
`crcprobe`, `cryptoprobe`, `hotprobe`, `netprobe`, `sleeponly`) and `blood test` (`hello`,
`testprobe`) pass. `failprobe` prints `blood failure: failprobe.Boom` and exits `1`.
A five-test probe verifies `-b` runs selected indices in order in one process, writes the
sentinel only on success, stops after a failing case, and exits `2` for malformed or overflowing
indices without running any test; normal and `-r` modes share the same strict parsing.
Standalone taped and property tests run through `blood test --engine native --dev` without
Clang/LLVM, including mixed plain/taped cohorts, seed spans, prop trials, deliberate failures and
all-rejected campaigns. Manual `-p` checks cover live modes, zero probe, strict replay token and
drift, 64-byte slot records with nonce/trial/seed/counters and matching checksums, sentinel
behavior, and exits `0/1/2/125`; `test_entry_tests` covers taped dispatch and trailing
`std.Tape` report-parameter validation, and `obj_coff64_tests` covers the taped entry ABI/stub.
After rebuilding compiler `#099a4d46` and the sealed `std-store`, a standalone `heapcounter` probe
checks `with_capacity`/`reserve`/`push` allocation and byte deltas across repeated growth,
`budgettrap` (`@budget(max_heap_allocs: 1)` with two allocations) exits `101`, and `budgetok` (one
allocation) exits `0`. Compiler `#4205aca2` rejects niche, single-word, and three-word fallible
main results with `entry` errors while `failprobe` and supported fallible mains still build and
run; `dev_x64_tests` covers the rejection reasons. Compiler `#ba349c26` lowers
`std.rt.win_closesocket` to the Winsock `closesocket` import; a `closebind` probe rebinds the
same ephemeral TCP port immediately after close, and `netprobe` and `hello` still pass. Compiler
`#119003c8` lowers `std.rt.str_into_buf` and `priv.std_rt.str_buf_from_parts`; a `bytesprobe`
checks `std.text.into_bytes` for owned, static, empty, long, and short strings. Strict
`obj_coff64_tests` (37/37), `native_dev_tests` (24/24), and `native_fast_tests` (17/17) pass.
Compiler `#fca676f6` inlines raw Win64 `t_Str_` drop/retain glue: a `strglue2` probe observes
one heap allocation for a borrowed owned `str` clone, none for static/SSO clones, correct
contents after the source drops, and repeated frees across loops; `budretain1` passes a
one-allocation budget and `budretain2` exits `101` on a second clone allocation. `hello`,
`strslice`, `miscprobe`, `fsops`, `encprobe`, `crypto2probe`, `crcprobe`, `fmtprobe`,
`urlprobe`, `bigprobe`, `broadprobe`, `compprobe`, `mathprobe`, `minwin`, `closureprobe`,
`hotprobe`, `arenaprobe`, `slabprobe`, `netprobe`, `processprobe`, `mmapprobe`, `mutexprobe`,
and `perfprobe` still build and exit `0`. Strict `obj_coff64_tests` is now 38/38.
Compiler `#eb8547e2` inlines raw Win64 `t_Buf_` drop/retain glue: a `bufglue2` probe clones
`buf<u8>` (one heap allocation) and `buf<str>` (block plus two element copies), checks copied
contents, and stress-drops retained and source buffers across 300 iterations; rebuilding the
same probes (`hello`, `strslice`, `miscprobe`, `fsops`, `encprobe`, `crypto2probe`, `crcprobe`,
`fmtprobe`, `urlprobe`, `bigprobe`, `broadprobe`, `compprobe`, `mathprobe`, `minwin`,
`closureprobe`, `hotprobe`, `arenaprobe`, `slabprobe`, `netprobe`, `processprobe`,
`mmapprobe`, `mutexprobe`, `perfprobe`) still exits `0`. Strict `obj_coff64_tests` is 39/39.
Compiler `#099140ed` inlines Win64 array, tuple, and struct drop/retain glue: a `compglue2`
probe clones a `str`-holding struct (one extra allocation), a `(str, str)` tuple and a `[str; 2]`
array (two each), and a `Vec<str>` (one block plus two string copies), checks contents, and
stress-drops nested composite values across 200 iterations; the same probe set still builds and
exits `0`. Strict `obj_coff64_tests` is 40/40.
Compiler `#370ad5f9` inlines Win64 enum drop/retain glue: an `enumglue2` probe clones
`Option<str>` (one extra allocation) and a tagged `Wrap.Text` enum (one extra), checks contents,
drops `Option.None`, and stress-drops both across 200 iterations; the same probe set still builds
and exits `0`. Strict `obj_coff64_tests` is 41/41.
Compiler `#4848efba` inlines Win64 `buf_cow` glue for `buf<T>`; the same probe set still builds
and exits `0`, and strict `obj_coff64_tests` is 42/42.
Compiler `#f2487ff3` inlines Win64 rehome glue for strings and composites; the same probe set
still builds and exits `0`, and strict `obj_coff64_tests` is 43/43.
Compiler `#0dfc5eda` routes Win64 `requires`-checking closures through the native adapter; a
`reqclos` probe calls a `requires` function from captureless and captured closures and exits `0`,
and `closureprobe` still exits `0`.
Compiler `#3ab5bff8` allocates Win64 cells inline and lowers recursive cell enum drop/retain; a
`cellprobe` clones and drops recursive `List` enum chains of depth 6 and 20 over repeated loops,
and builds and exits `0`; the same probe set still exits `0`.
Compiler `#58fe259e` lowers Win64 arena allocation/teardown inline and emits local arena slice-drop
helpers; an `arenaprobe2` probe allocates `[u64]` and `[str]` slices in `provide { std.mem.Arena }`
blocks across 200 restores and exits `0`. Compiler `#211cdda3` adds inline Win64 `RuntimeCell`
glue, fixes aligned cell layout/heap accounting and `RtFreeGuarded`, and directly lowers shared
sync, poll/backing, and wake accessors; standalone `std.sync.shared_tests` runs 25 native tests
(0 failures, only thread/task tests refused), and the full standalone probe batch
(`arenaprobe`, `assertprobe`, `batchprobe`, `bigprobe`, `broadprobe`, `compprobe`, `crcprobe`,
`crypto2probe`, `cryptoprobe`, `encprobe`, `fmtprobe`, `fsops`, `fsprobe2`, `hello`, `hotprobe`,
`ioprobe`, `mathprobe`, `minwin`, `miscprobe`, `mmapprobe`, `mutexprobe`, `netprobe`, `perfprobe`,
`processprobe`, `slabprobe`, `sleep`, `sleeponly`, `strslice`, `testprobe`, `urlprobe`) exits `0`.
Compiler `#2ccbdc21` lowers the remaining public Win64 `std.rt` string helpers inline; a temporary
standalone runtime-helper test covering equal/join/slice/char/utf8/clone/cap/free/push passes
11/11 (and `std.rt.str_tests` runs 10 native tests with 0 failures, the rest blocked by
test-internal provider symbols). Strict `obj_coff64_tests` is 45/45, `native_dev_tests` 24/24,
and `native_fast_tests` 17/17.
Standalone Win64 now lowers all eight tagged-pointer `std.Box<T>` primitives directly and emits
inline `std.Box` drop/retain glue; `std.rt.box_alloc_cell`, `box_alloc_16`, and `box_free_16` are
intercepted with class-rounded heap accounting, and `std.mem.box_tests` passes 22/22 native
tests (the cross-thread `PoolTasks` test is the only refusal). Per-thread arena state is backed
by a `TlsAlloc` block and a new state slot 20 (`blood_dev_arena_state_tls_address`, state bytes
1784), removing cross-thread arena corruption; `std.sys.thread_tests` passes 10/10, while
`fs_io_tests` 3/3, `rename_tests` 13/13, `io_tests` 25/25, `paths_tests` 25/25, `fs_tests` 2/2,
`tls_roots_tests` 17/17, `net_tests` 5/6 (one `OffPoolTasks` refusal), and the strict compiler
tests remain green. Standalone `std.sync` suites run their non-task tests without failures but
refuse tests whose `std.tasks` `PoolTasks`/cancel/exchange provider symbols have no standalone
runtime.
Per-thread `RtTls` now lives in the same lazily allocated 576-byte Win64 block (512-byte `RtTls`
plus 64-byte arena state) addressed via state slot 20 (`blood_dev_rt_tls_address`), and state
slot 21 (`blood_dev_unique_id_address`, state bytes 1792) backs an intercepted
`std.rt.alloc_unique_id`; `std.mem.box_tests` stays 22/22 and strict `obj_coff64_tests` 45/45.

Latest standalone Win64 slice (compiler `#55453e2a`, rebuilt 388-source sealed `std-store`):
- Win64 string language operations allocate through direct `std.rt.buf_alloc_exact_buf` and release
  through `std.rt.str_free_val` (slice, concat, push, unchecked conversion, clone/retain and drop
  glue); `prepare_direct` injects the allocator binding into Windows units carrying `str`/`buf`.
  Hand-built native object probes with empty `m.runtime` and no source sites keep the old inline
  lowering path used by `obj_coff64_tests`; tests that asserted old heap-state symbol relocations
  were updated because heap state is now inlined into each thread block.
- The first Win64 per-thread state block creates the entry arena block (`_aligned_malloc(cap, 64)`,
  zero tail words, `STATE_ARENA_BASE` slot 0), matching the LLVM Windows entry; later threads skip
  it through the process-wide state-table flag. `thread_spawn_raw`, `thread_join`,
  `thread_is_finished`, `thread_spawn_cleanup`, and `thread_join_cleanup` are no longer intercepted,
  so the full direct `std.rt` thread bodies run (including `PoolTasks` join yield and blocking
  tokens).
- Verified native counts with the rebuilt compiler/store: `std.rt.arena_tests` 27/27,
  `str_tests` 30/30, `buf_tests` 140/140, `slab_tests` 38/38, `sync_tests` 167/167,
  `lockdep_tests` 30/30, `guard_tests` 33/33, `det_tests` 26/26, `io_tests` 7/7, `cstr_tests` 2/2,
  `buf_realloc_tests` 12/12, `thread_tests` 7/7, `term_exit/host_tests` 13/13,
  `bytes_tests` 38/38, `std.mem.box_tests` 23/23, plus blocking 16/16, futex 21/21, interrupt 24/24,
  wait_line 24/24, width_ctl 58/58, lent_token 10/10, args 14/14, scratch 4/4, inj_grow 5/5,
  slab_torture 5/5, lockdep_waker 7/7. Compiler native suites: `obj_coff64_tests` 45/45,
  `native_dev_tests` 24/24, `native_fast_tests` 17/17, `native_zst_buf_tests` 3/3,
  `native_unwind_tests` 3/3, `elf_tests` 8/8; one Windows arm64 Mach-O fixture in
  `dev_x64_tests` still exits 1 independently of this slice. Standalone probes `slabprobe`,
  `hotprobe`, `hello`, `encprobe`, `broadprobe`, `miscprobe`, `fmtprobe`, `arenaprobe`, and
  `strslice` build and exit 0 (the stale `strprobe` fixture names an unbound
  `std.probe_copy_str`).

## Open work

1. `std.rt.print_*` stays a provider boundary because standalone PE has no `printf`/`putchar`
   bridge; direct-path type glue stubs left for path-unused `dispose`/`dispose_cell` symbols have
   no callers.

## Checks

- Linux Docker: `blood check` and `blood test` for `compiler/asm/obj_coff64_tests.blood` (and
  changed compiler test files), using a fresh DB and `BLOOD_STD_STORE=0 BLOOD_OBJ_CACHE=0`.
- Windows: `F:\blood-work\dist-b2\bin\blood.exe --db <fresh> test compiler\asm\obj_coff64_tests.blood`.
- Rebuild B2 compiler and std-store after compiler source changes (see session workflow).
- Run `hello` test/build/run, including with `LLVM-C.dll` renamed for standalone verification.
