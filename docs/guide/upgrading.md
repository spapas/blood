# Upgrading Blood

Pre-alpha; no backward compatibility before 1.0. Order: compiler, notes, lockfile, rewrites, checks (see 4 for `--to` vs `RULES.blood`).

## 1. Compiler and pin

```sh
blood update --check # 0 current/no rollout, 1 available, 2 error
blood update # stable; installs + sets default (POSIX)
blood toolchain use X.Y.Z # pin manifest (pass --from in step 4 if run first)
```

- `blood update` flags: `--check`, `--offline` (plus non-store globals like `--json`; `--offline`/`BLOOD_OFFLINE=1` exits 2). `--check` also exits 0 when newer, paused, or outside a rollout cohort. POSIX updates only `~/.blood/toolchains/`, prints `UPGRADE.md` path if present, never edits `toolchain:`. Windows prints `install.ps1` steps.
- `blood toolchain`: `install|default|use <X.Y.Z>` (no `v`), `list`. Windows lacks `install`, auto-download, `default`. Env vars: `blood guide packages`.

## 2. Notes, API diff, and skill

Archives ship migrations and a stamped skill (also GitHub Release assets: `UPGRADE.md`, `api-diff.txt`):

| Platform | Default root | Migrations | Skill |
|---|---|---|---|
| Linux/macOS | `~/.blood/toolchains/v<X.Y.Z>/` | `share/migrations/{UPGRADE.md,api-diff.txt,to-*.blood}` | `share/skill/` |
| Windows | `%LOCALAPPDATA%\Programs\Blood\` | `share/blood/migrations/{UPGRADE.md,api-diff.txt,to-*.blood}` | `share/blood/skill/` |

Read `UPGRADE.md` and `api-diff.txt` first. Skill dir: `SKILL.md`, `references/`, `examples/`, `std.sig`, `pkg.sig`, `.version`; refresh local copies.

## 3. Packages

```sh
blood pkg update [NAME] # re-resolve all/one; rewrites package.lock only
blood pkg fetch # fetch and verify existing package.lock
```

- `source: .Blood` locks to active `refs/tags/v<X.Y.Z>` (no `@ref`/`--tag`/`--branch`/`--rev`). Run `blood pkg update` (`--dry-run`, `--offline`; refuses `--frozen`) after switching compilers.
- `blood pkg fetch` (`--offline`) never rewrites `package.lock`; `--frozen` verifies cache read-only, no network.

## 4. `blood rewrite`

```sh
blood rewrite --list # built-in passes (standalone; --json ok)
blood rewrite --to X.Y.Z [--from A.B.C] [--apply] # bundled (from, to]; stops at bridge
blood rewrite --pass NAME [--apply] [--in DIR]... # preview by default
blood rewrite RULES.blood [--from A.B.C] [--apply] # Migration file
```

- `--to`/`--pass`/`RULES.blood`: Linux/macOS live fs only (Windows exits 2); repeatable relative `--in DIR`; `--json` ok. `--list` rejects other flags.
- `--pass` and pass-only `RULES.blood` commit per file (earlier edits stay on error); `--to` commits in one batch and bumps an existing `toolchain:` pin (skipped with `--in`; unpinned or pre-bumped needs `--from`).
- `--apply` needs a clean Git tree (untracked counts; commit prior edits or pass `--allow-dirty`; one untracked `RULES.blood` is allowed).

Idempotent passes:

| Pass | Rewrites |
|---|---|
| `namespace-semicolon` | Strips trailing `;` on top-level `namespace` lines |
| `explicit-visibility` | Adds `pub` to bare top-level items (not `test`/`impl`) and bare fields of non-`priv` structs |
| `bare-match-variant` | Drops empty `{}`/`{ .. }` on leading-dot variants in `match`, `is`, `let ... else` |
| `callable-type` | Pipe closure types to arrow (`A -> R`); drops redundant single-param parens |
| `attribute-syntax` | `=`-keyed attr args (`@target(os = "linux")`) to `:`; drops empty `@attr()` parens |

**`flip-visibility` is disabled:** reserved one-shot, non-idempotent cutover for private-by-default; omitted from `--list` and refused by `blood rewrite` (exit 2) until the flip.

`Migration` (`schema_version` default `1`; optional `to`, `bridge`, `.Pass.from_before`, `origin`: `.Std`/`.Blood`/`.Workspace`/`.Git`):

```text
Migration { rules: [
  .Rename { from: "cache.Old", to: "cache.New", origin: .Blood }
  .Note { symbol: "cache.gone", message: "use cache.New", origin: .Blood }
  .Pass { name: "namespace-semicolon" }
] }
```

- `RULES.blood` matches staged public symbols (skips absent; run before bumping). `--to` also overlays removed external symbols. `.Rename` re-stages in memory (blocked: exit 1, nothing written); `.Pass` runs after `.Rename`.
- Not shipped: `.Replace`. Dot-calls (`x.method()`) are not rewritten (block unpaired local moves; note external/merge; paired owner+companion allowed).

## 5. `blood lint --fix` and verify

```sh
blood lint --fix --dry-run # preview (--dry-run requires --fix)
blood lint --fix # writes after in-memory re-check
```

- Writes immediately (no clean-tree check); aborts if overlay check fails. `--frozen` rejects `--fix` without `--dry-run`.
- Autofixable (4): `redundant_self_copy`, `needless_clone` (read-borrow advice gated out), `dead_provide_arena`, `needless_get_cloned`. `unmarked_copy` excluded (`@derive(Copy)` changes ownership).
- Finish: `blood test`, `blood check`, `blood lint` (`blood build` for binaries).
