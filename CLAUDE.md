# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project overview

`tailor-server` — centralized management server for `.tlb` (Tess Library) packages. It is a Tess-language application project that will serve the `.tlb` package registry/management API, built on the sibling Tess plugin libraries (`tess.http`, `tess.json`, `tess.thread`, `tess.zip`) supplied as prebuilt `.tlb` files under `libs/`.

**Current state: repository skeleton only** — no source code, manifest, build script, or tests exist yet. The repo currently contains:
- `doc/Tess开发手册-v0.6.7.md` — Tess language and `tessc` toolchain manual (v0.6.7 manual; installed toolchain is `tessc 0.6.15.0`).
- `doc/Tess项目规范.md` — authoritative Tess project specification (layout, layering, naming, `tess.toml`, `build.ps1`, tests, examples, validation loop, language pitfalls, Git rules). Written for L2 plugin library repos and examples; apply its general Tess conventions here and adapt plugin-only parts to whatever build mode the server uses.
- `libs/tess.http.0.1.0.tlb`, `libs/tess.json.0.1.0.tlb`, `libs/tess.thread.0.1.0.tlb`, `libs/tess.zip.0.1.0.tlb` — prebuilt dependency plugin libraries (aliases `tess_http`, `tess_json`, `tess_thread`, `tess_zip`; target `x86_64-pc-windows-msvc`; abiVersion 1). `tess_http` is self-contained (statically embeds `tess_net`).
- `.claude/skills/eazy-rag-*` — EAZY.RAG collaboration skills for project **Tailor Server** (project ID 20); do not modify unless a task asks.
- `.mcp.json` — EAZY.RAG MCP config with auth token; gitignored, never commit.

Reference implementations for Tess project conventions and full export API tables live in sibling repos: `../http`, `../json`, `../thread`, `../zip` (and `../net`).

## Host integration of dependency plugins

A host `tess.toml` declares each `.tlb` dependency (path relative to the manifest, no `..`; the `path` key was removed in v0.6.7 — `E9004`):

```toml
[build]
plugin-mode = "static"

[plugins.tess_http]
tlb = "libs/tess.http.0.1.0.tlb"

[plugins.tess_json]
tlb = "libs/tess.json.0.1.0.tlb"
```

Host source imports `import plugin::<alias>;` and calls exports as `tess_http::server_listen(...)`. Every host-side plugin call returns `Result<T, Error>` regardless of the export's declared return type.

Dependency capabilities (see sibling READMEs for full tables):
- `tess_http` — HTTP/1.1 (cleartext only) client, server helpers (`server_listen`/`server_accept`/`server_read_request`/`server_respond`/`server_respond_text`/`server_write_response`/close), protocol build/parse, URL/header/status/Base64/chunked helpers.
- `tess_json` — RFC 8259 JSON validation/formatting/canonicalization, RFC 6901 JSON Pointer get/set/remove/typed getters, escape helpers. `max_depth = 128`, `max_indent = 8`.
- `tess_thread` — mutex/condvar/rwlock/semaphore/event/atomic/thread lifecycle and `symbol_address`. **Tess runtime is single-threaded: never execute Tess code or allocate Tess memory on worker threads**; threads only take a native entry address (`Int`) + one `Int` param.
- `tess_zip` — ZIP archive read/write/extract, STORED + DEFLATE, CRC-32, ZIP64, deterministic 1980-01-01 timestamps, unsafe-path rejection. Archive read/write is in-memory (whole file).

## Important constraints

- **Tess language traps**: statements end with `;` (block statements don't); conditions always parenthesized (`if (c)`); explicit `return`; empty `{ }` blocks illegal; `unsafe { ... };` needs `;`; no `format!` (use `format(...)`); no `\x` escapes; `"\u{...}"` literals evaluate to empty strings — build expected text via `format("{}", cp as Char)`; no `i++`, ternary, exceptions, `null`, truthiness, overloading, chained `?`; `where` and `match` are reserved words.
- **Module system**: one `.tess` file = one module; `import "path.tess" as alias;` is relative, `/`-separated, `.tess`-suffixed; no re-export; cycles are `E3007`.
- **Borrowing**: `&T`/`&var T` only on function parameters borrowing a local/field; literals must be bound to locals first; no reference captures in lambdas.
- **Cross-module consts / MIR limits**: avoid binary ops between compile-time constants from different modules (bind to typed locals); no const arrays indexed at runtime; `String::is_empty` may be unsupported (use `len() == 0`); index assignment through `&var [T]` params fails (`E4008`).
- **std::fs gaps**: no `mkdir` / `read_bytes`; create directories via a backend (`kernel32!CreateDirectoryW`) or verify availability; binary reads use `fs::read_text` + byte conversion; `fs::remove` returns `Unit`; `std::fs::list_dir` on Windows uses a single static enumeration context and fails on repeated/nested listing — use an independent `FindFirstFileW` enumeration.
- **`extern fn` boundary**: only inside `unsafe { ... }`; params only `Int`/`Float64`, return `Int`/`Float64`/`Unit`; no varargs/callbacks/String/structs; `extern "lib"` must be a bare library name (`E9009`). Windows `Interlocked*` is not exported; POSIX `memset` is an `unsafe` builtin.
- **FFI-safe export types** (if this repo later builds a plugin): `&String`, `&[UInt8]`, `String`, `[UInt8]`, `Int`, `Bool`, `Unit`, `Result<String|Int|Unit|Bool, Error>`; param names must differ from the function name; `[lib.exports]` must match root `pub fn` 1:1.
- **`.tlb` target matching**: all four bundled `.tlb` files are `x86_64-pc-windows-msvc` — host-target builds only (`run`/`test`/plugin bridging are host-target-only, `E4020`). A POSIX build needs POSIX-target `.tlb` rebuilds from the sibling repos (`build.ps1 -Platform posix`).
- **Toolchain loop**: exit codes `0` success, `1` compile/test failure, `2` args/IO/toolchain error. Fix by stable diagnostic codes (`E1xxx`–`E9xxx`, `R1xxx`); `tessc check` fails with `E9007` when a manifest references a `.tlb` not yet present. `tessc build`/`run` accept one file; `check`/`test`/`fmt`/`doc` accept files or dirs. Format with `tessc fmt` (its output is the only canonical format).
- **Git rules**: do not create branches unless explicitly asked; commit only when asked; self-check `git status --short --untracked-files=all` before commit; never commit `.mcp.json`, `.claude/settings.*.json`, `.vs/`, `dist/`, `output/`, `*.exe`, `examples/*.tlb`, `examples/libs/*.tlb` (already in `.gitignore`). Keep `.gitignore`'s `deploy/debain/packages` spelling as-is. Commit messages: clear English imperative title + `Co-Authored-By: Claude Code <noreply@anthropic.com>`.
- **Docs**: do not modify or delete `doc/Tess开发手册-v0.6.7.md`; keep `README.md`, `CLAUDE.md` and `doc/Tess项目规范.md` consistent when conventions change.

## Commands

Currently no buildable source exists. Verify the toolchain with:

```bash
tessc --version        # tessc 0.6.15.0
```

Validation loop prescribed by `doc/Tess项目规范.md` once `src/`, `tests/`, `build.ps1` and `examples/` exist (paths/names depend on the chosen package name):

```bash
tessc fmt src tests examples/src
tessc check --diagnostics=json src/ tests examples/src
tessc test --format=json tests/<name>_logic_test.tess
tessc test --format=json tests/<name>_backend_test.tess
powershell -File build.ps1
powershell -File build.ps1 -Platform posix          # only after POSIX-target .tlb deps exist
tessc run tests/<name>_plugin_smoke.tess
powershell -File examples/build.ps1
examples/dist/<pkg>_examples.exe demo
tessc fmt --check src tests examples/src
```

- `tessc test` only runs `test` blocks in the files passed; imported modules' tests don't run.
- `tessc run` / `tessc test` are host-target only; `tessc build --plugin-mode=dynamic` matches inputs against the manifest, so use repo-relative paths.

## Layout and conventions

- `doc/` holds the language manual and project specification; `libs/` holds external dependency `.tlb` files (the four bundled plugin libs: `tess.http`, `tess.json`, `tess.thread`, `tess.zip`).
- Ignored artifact dirs (per `.gitignore`): `dist/`, `output/`, `examples/dist/`, `examples/libs/`, `compiler/target/`, `compiler-tess/build/`, `runtime/prebuilt/`, `deploy/{debain,win64}/packages`, `*.exe`.
- Planned source layout follows the general part of `doc/Tess项目规范.md`: `VERSION`, `tess.toml`, `build.ps1`, `README.md`, `CLAUDE.md`, `src/`, `tests/`, `examples/`, `doc/`, `libs/`, `dist/`, `output/`. Server code should keep platform-independent logic in pure `.tess` modules (no `extern`) for direct `tessc test` coverage, with OS calls isolated in backend modules.
- Tess naming: types/enum variants `PascalCase`; functions/variables/fields `snake_case`; constants `UPPER_SNAKE_CASE`.
- EAZY.RAG project **Tailor Server** is project ID 20.
