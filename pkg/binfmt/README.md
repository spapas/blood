# binfmt

Pure-Blood readers and writers for native toolchain binary formats (`caps: []`, zero `unsafe`, zero `.copy()`). Every read is bounds-checked and malformed input returns a typed refusal or `None`.

## Files

- `elf64.blood` — ELF64 and `ar` archives
- `macho64.blood`, `codesign.blood` — Mach-O 64 and ad-hoc code signatures
- `pe.blood` — PE32 / PE32+ reader
- `pe_exports.blood` — PE export-table name reader for automatic DLL import mapping
- `pe_writer.blood` — Blood-native PE32+ writer: stdout stub, generic image emitter and import-table builder
- `coff.blood` — COFF relocatable object reader (sections, relocations, symbols, string table)
- `coff_writer.blood` — minimal COFF x86-64 relocatable object writer (sections, relocations, symbols, long names)
- `coff_link.blood` — COFF x64 link core + PE executable: sections, imports/thunks, TLS, built-in UCRT startup, `printf`/`snprintf`
- `dwarf_line.blood` — DWARF line tables
- `x86_isa_scan.blood` — x86-64 instruction scanning
- `endian.blood`, `patch.blood` — endian helpers and binary patching

## Tests

```sh
blood check pkg/binfmt/
blood test pkg/binfmt/
```
