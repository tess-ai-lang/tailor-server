# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project overview

`tailor-server` — centralized management server for `.tlb` (Tess Library) packages. It is a Tess-language host application (`tess.toml` without `[lib]`; built with `plugin-mode = "static"`), serving the `.tlb` package registry HTTP API on top of the sibling Tess plugin libraries (`tess.http`, `tess.json`, `tess.thread`, `tess.zip`) supplied as prebuilt `.tlb` files under `libs/`.

**Current state: v0.1.1 implemented** — REST-style `/api/v1` registry with chunked upload, list/search, package/version metadata, raw + Base64 download, version delete, optional Bearer token for writes.

- `doc/Tess开发手册-v0.6.7.md` — Tess language and `tessc` toolchain manual (v0.6.7 manual; installed toolchain is `tessc 0.6.20.0`).
- `doc/Tess项目规范.md` — authoritative Tess project specification (layout, layering, naming, `tess.toml`, `build.ps1`, tests, examples, validation loop, language pitfalls, Git rules). Written for L2 plugin library repos and examples; this repo applies its general Tess conventions (the root manifest declares only `[package]`/`[build]`/`[plugins.*]`, no `[lib]`).
- `libs/tess.http.0.1.4.tlb`, `libs/tess.json.0.1.1.tlb`, `libs/tess.thread.0.1.0.tlb`, `libs/tess.zip.0.1.1.tlb` — prebuilt dependency plugin libraries used by `tess.toml` (aliases `tess_http`, `tess_json`, `tess_thread`, `tess_zip`; target `x86_64-pc-windows-msvc`; abiVersion 1). `tess_http` is self-contained (statically embeds `tess_net` 0.1.3). Old `libs/tess.http.0.1.0.tlb` / `libs/tess.http.0.1.1.tlb` / `libs/tess.http.0.1.2.tlb` / `libs/tess.http.0.1.3.tlb` / `libs/tess.json.0.1.0.tlb` / `libs/tess.zip.0.1.0.tlb` are kept in `libs/` for reference.
- `.claude/skills/eazy-rag-*` — EAZY.RAG collaboration skills for project **Tailor Server** (project ID 20); do not modify unless a task asks.
- `.mcp.json` — EAZY.RAG MCP config with auth token; gitignored, never commit.

Reference implementations for Tess project conventions and full export API tables live in sibling repos: `../http`, `../json`, `../thread`, `../zip` (and `../net`).

## Source layout and responsibilities

Single-direction layering (no cycles): pure logic ← storage/validation/session ← API ← transport ← entry.

| File | Layer | Responsibility |
| --- | --- | --- |
| `src/validate.tess` | pure logic (no plugin, no extern; directly `tessc test`) | constants, package-name/SemVer validation, SemVer compare/sort/latest, strict Base64 encode/decode (String + linear byte-array encoder), percent-decode, upload id/chunk index validation, CRC hex format |
| `src/routes.tess` | pure logic | method + path → `Route` enum, percent-decoded segments, 405 `Allow` values |
| `src/store.tess` | wrapper (`std::fs`, `tess_json`) | `data/packages/index.json` + per-package `package.json`, version `.tlb` files, recursive `ensure_dir`, delete cleanup, metadata JSON (de)serialization |
| `src/tlbcheck.tess` | wrapper (`tess_zip`, `tess_json`, `tess_http`) | validates `.tlb` ZIP (contains `tlb.json` + `plugin.mb`), extracts `schema/alias/target/entry/abiVersion/files` |
| `src/uploads.tess` | wrapper (`std::fs`, `tess_json`) | upload sessions under `data/tmp/uploads/<id>/` (`session.json`, `<index>.part`), create/load/write/assemble/cleanup |
| `src/reqline.tess` | wrapper (`tess_http`) | native-buffer UTF-8 decode (`buffer_text`, 16-codepoint `format` batches into 128-char chunks, `unsafe load_u8`), hot-path native request-line parse (`parse_native_request_line` directly from the reused request buffer, same semantics as plugin `request_path`), and compat `parse_request_line` via `request_line_into` (legacy `request_method`/`request_path` fallback) |
| `src/api.tess` | wrapper (`tess_http`, `tess_json`, `tess_thread`, `tess_zip`) | route dispatch with lazy request-part parsing (hot path `handle_request_from_buffer(method, path, req_buf, req_len, cfg)` decodes request text only when needed; compat `handle_request_with_meta(&request, cfg, scratch, cap)` for tests/`handle_request`), Bearer auth (header parsing skipped when token disabled), safe-ASCII JSON errors (plain error body built with a single `format`, no `json_quote`), health/list/detail/version/download/delete/create-upload/chunk/complete/status/abort handlers |
| `src/native_net.tess` | wrapper (extern `ws2_32.dll`/kernel32) | native socket transport for `serve`: Winsock startup, listener/accept/recv/send/close with native buffers (`GetProcessHeap`/`HeapAlloc`), IPv4/localhost host parsing, client timeouts, `tick_ms` (`GetTickCount64`); all entry points take/return Ints only (no plugin calls, no Tess heap allocation) |
| `src/native_http.tess` | pure logic over native buffers | native request framing (`header_end`, `request_complete` with Content-Length/chunked scan) and route literal table used by `server`/`native_api` |
| `src/native_buf.tess` | pure logic over native buffers | growable reusable state buffers (`data`/`cap`/`len`/`owned`), byte compare/search (ASCII CI), JSON string escaping, integer parse/format, CRC hex, state cell access |
| `src/native_fs.tess` | wrapper (extern kernel32 W APIs) | `CreateFileW`/`ReadFile`/`WriteFile`/`GetFileSizeEx`/`CloseHandle`/`GetFileAttributesW`/`CreateDirectoryW`/`RemoveDirectoryW`/`DeleteFileW`; UTF-8→UTF-16LE path conversion, recursive `fs_ensure_dir`; all Int interfaces |
| `src/native_validate.tess` | pure logic over native buffers | package name / SemVer / upload id / chunk index validation, SemVer compare, strict Base64 encode/decode, percent & query decoding, ASCII CI contains, CRC-32 table/bytes |
| `src/native_json.tess` | pure logic over native buffers | JSON node-pool parser + read accessors (key lookup, array iteration, string unescape incl. surrogate pairs, integer value) |
| `src/native_zip.tess` | pure logic over native buffers | ZIP central directory locate (incl. basic ZIP64), entry read (STORED / DEFLATE fixed+dynamic Huffman), length & CRC32 checks, zip-style error messages |
| `src/native_api.tess` | wrapper over native modules | `ctx` persistent buffers + full API contract on native buffers: route match/segment decode, `/health`, list/search, detail, version meta, raw/Base64 downloads, delete version, upload create/chunk/status/complete/abort, 404/405/400 errors & auth; response assembled in native output buffer |
| `src/server.tess` | wrapper (native transport + `tess_http` compat) | `serve` accept loop over `native_net` with reused 64 KiB request buffer and route literal table; every complete request goes to `native_api::handle` (zero plugin calls, zero Tess heap allocations, logging via `buffer_text`+`format`), overflow/closed errors via native error response, sends native output buffer; compat `read_request_text`/`write_response` still use `tess_http` for smoke tests |
| `src/main.tess` | entry | CLI options (`--host`, `--port`, `--data-dir`, `--token`; no subcommand — running with no args starts the server), `--version`, `--help`, env `TAILOR_DATA_DIR` / `TAILOR_TOKEN` (CLI overrides env), startup |
| `src/native_net_posix.tess` | wrapper (extern libc) | Linux POSIX variant of `native_net.tess` (same public Int API): libc `socket`/`bind`/`listen`/`accept`/`recv`/`send` (MSG_NOSIGNAL)/`close`/`setsockopt` (16-byte `timeval` timeouts)/`getsockname`, `calloc`/`free`, `usleep`, `clock_gettime(CLOCK_MONOTONIC)`; errno via `__errno_location` |
| `src/native_fs_posix.tess` | wrapper (extern libc) | Linux POSIX variant of `native_fs.tess` (same public API): libc `open`/`read`/`write`/`lseek`/`stat`/`mkdir`/`rmdir`/`unlink`/`close`; `wide` buffer holds NUL-terminated UTF-8 paths; `tmp` param unused |
| `src/server_posix.tess` | wrapper (native transport, no plugins) | Plugin-free `serve` loop for the Linux cross build (same flow as `server.tess` serve, own `Config` struct, ASCII log decode) |
| `src/main_posix.tess` | entry (Linux cross build) | Plugin-free CLI entry (same options; env `TAILOR_DATA_DIR` / `TAILOR_TOKEN`); ensures `data/` `data/packages` `data/tmp` via `native_fs::fs_ensure_dir`, uses `native_net::tick_ms()` |
| `deploy/docker/build.ps1` | deploy script | Stages `src/*.tess` in temp dir, swaps in POSIX backends and plugin-free `tess.toml`, builds Linux runtime archive, cross-compiles `x86_64-unknown-linux-gnu` ELF, writes `deploy/docker/output/{tailor_server,Dockerfile,build.sh}` (LF, UTF-8 no BOM); `output/` is gitignored |

Data dir default `data/` (or `TAILOR_DATA_DIR` when set; runtime-created; the repo root `data/` dir is not gitignored — use `--data-dir output/...` or `TAILOR_DATA_DIR` for local runs or clean up). Temp upload/encode files live under `<data_dir>/tmp/`.

## Host integration of dependency plugins

A host `tess.toml` declares each `.tlb` dependency (path relative to the manifest, no `..`; the `path` key was removed in v0.6.7 — `E9004`):

```toml
[build]
plugin-mode = "static"

[plugins.tess_http]
tlb = "libs/tess.http.0.1.4.tlb"
```

Host source imports `import plugin::<alias>;` and calls exports as `tess_http::server_listen(...)`. **Every host-side plugin call returns `Result<T, Error>` regardless of the export's declared return type** — this includes `Unit`-returning exports (`server_close_stream`, `zip_buffer_close`) and value exports (`string_to_bytes`, `json_quote`, `zip_crc32`, `request_method`, ...). Use `?` or `match`.

Host-side capabilities used here (see sibling READMEs for full tables):
- `tess_http` — HTTP/1.1 (cleartext only) server helpers (`server_listen`/`accept`/`read_request`/`respond`/`write_response`/`close_stream`/`close_listener`, 0.1.3 zero-String `buffer_alloc`/`buffer_free`/`server_read_request_into`, 0.1.4 zero-String `request_line_into`), protocol parse (`request_method`/`path`/`query`/`headers`/`body`, `build_request`/`build_response`, `header_get`/`header_set`, `query_get`), Base64 helpers, client helpers (`client_connect`/`client_send_request`/`client_read_response`/`client_close`, `request_url`).
- `tess_json` — validate/type/pointer getters, `json_quote`/`json_escape`. `max_depth = 128`. Parser is pure Tess with O(n²) string building: keep JSON documents small.
- `tess_thread` — `thread_tick_ms` used for health `uptime_ms` and upload-id seed. **Tess runtime is single-threaded: never execute Tess code or allocate Tess memory on worker threads**; threads only take a native entry address (`Int`) + one `Int` param.
- `tess_zip` — `zip_list_entries`/`zip_entry_exists`/`zip_read_entry`/`zip_buffer_bytes`/`zip_buffer_close` (validate uploaded `.tlb`), `zip_crc32`, archive creation (`zip_create_archive`/`zip_add_bytes` used in tests). Archive read/write is in-memory (whole file).

## Important constraints

### Performance constraints discovered on tessc 0.6.15 (drive the API shape)

> On tessc 0.6.16 the MIR backend reclaims fresh `String` temporaries (`+`, `format`, `trim`/`to_lower`, `byte_slice`, ...) and plugin 0.1.1 avoids per-char `+` building; the API shape (chunked upload, paged Base64 download) is still kept because `String` `+` remains O(n²) and large responses are costly. See `output/memory-leak-report-0.6.16.md` for re-test data.

> `tess_http` 0.1.2 (statically merged `tess_net` 0.1.1) routes reads/writes through `tess_net` text-passthrough exports (`stream_read_text_timeout` / `stream_write_all_text`) instead of per-byte `[UInt8]` push chains, and export functions pass `&String`/`&[UInt8]` borrows straight through (no per-call copies). Public export API signatures/semantics are unchanged. Behavior notes: write paths (`server_respond` / client send) no longer enforce `timeout_ms` (parameter retained for compatibility), and read decoding is chunked at ≤ 8192 bytes so a multi-byte UTF-8 char split across a read boundary becomes U+FFFD (only affects large non-ASCII messages).

> `tess_http` 0.1.3 (statically merged `tess_net` 0.1.2; built for `tessc 0.6.18+`) single-exit read loops, range-scanned header parsing (no full header-block slice), and adds zero-String native-buffer exports `buffer_alloc`/`buffer_free`/`server_read_request_into`/`client_read_response_into` (87 exports; existing signatures/semantics unchanged). This server uses `server_read_request_into` with a 64 KiB native buffer and decodes UTF-8 to a host `String` in `server.tess` (`unsafe load_u8`, chunked `format`); `api.tess` lazily parses method/path/query/headers/body per route and embeds safe ASCII error code/message without `json_quote`. `tessc 0.6.18` also fixes plugin String return ownership / early-return reassignment release, which is why the 0.1.3 plugin requires it.

> `tess_http` 0.1.4 (statically merged `tess_net` 0.1.3; built with `tessc 0.6.20`) frees the `tess_net` stream/listener/UDP handle control blocks on close (closed handles are immediately invalid — never reuse or double-close), borrows headers/body in `build_response`/`build_request`, and adds zero-String `request_line_into(request, dst, dst_cap)` (writes `method + "\n" + path`, `Result<Int>` bytes written, 88 exports; existing signatures/semantics unchanged). Host changes for `output/memory/memory-leak-report-root-path-0.1.3.md`: `reqline::buffer_text` decodes in 16-codepoint `format` batches; `server::serve` allocates one 64 KiB buffer once and reuses it for reading; `reqline::parse_native_request_line` parses method/path straight from that native buffer and `api::handle_request_from_buffer` lazily decodes the full request text (`reqline::buffer_text`) only for routes that need query/headers/body, so `/` 404 and `/health` never allocate a fresh full-request `String` (empirically on tessc 0.6.20, any fresh full-request `String` passed to a host/plugin/`std::string` function — by value or `&String`, even single-exit — keeps its buffer retained ≈1× request length; compat `api::handle_request_with_meta` still takes `&String` and uses `request_line_into` via `reqline::parse_request_line`); `api.tess` helpers are borrow/single-exit with a single-`format` plain error body; `server::write_response` assembles the whole HTTP/1.1 response in the host (same status phrases / header order / `Content-Length` / `Connection: close` as plugin `build_response`) and calls `server_write_response`; `routes::match_route` takes `&String` borrows.

- **Native zero-allocation path for ALL routes**: tessc 0.6.20 leaks on every static plugin bridge call (the MIR never releases the Result object returned by `plugin::<alias>::*`, ~40 B/call; nested `tess_http`→`tess_net` calls double it and payload Strings/structs inside unowned Results are retained), and host MIR conservatively retains fresh Strings when passed to user functions (by value or `&String`), returned in struct fields, or reassigned through `var`. `serve` therefore bypasses plugin exports and Tess heap allocation for every request: `native_net`/`native_fs` handle sockets and files, `native_buf`/`native_validate`/`native_json`/`native_zip` provide checked byte/JSON/ZIP logic, and `native_api` implements all endpoints using persistent growable buffers in `ctx` (zero `native_alloc` on the request path). Legacy `api.tess`/`store.tess`/`uploads.tess`/`tlbcheck.tess` remain for compatibility/tests only; see `output/memory/memory-leak-report-root-path-0.1.4-root-cause.md` and `output/memory/memory-leak-report-all-endpoints.md`. `extern` declarations in `native_net.tess` must use `extern fn` for kernel32 symbols and `extern "ws2_32.dll"` for Winsock, otherwise the linker reports duplicate library declarations. Native state blocks (32 B: data/cap/len/owned) must only be read/written through their data buffer (`state_data`), never by overwriting the header; JSON parser cursor key spans must be copied to locals before recursing.
- **Tess `String` concatenation (`+`) is O(n²)**; `tess_json::json_quote` / `_escape` and `tess_http::bytes_to_string` / `base64_encode` build strings per-char or per-chunk. Measured: 16 KB concat ≈ 47 ms, 16 KB text `bytes_to_string` ≈ 94 ms (quadratic beyond that); 263 KB Base64 decode ≈ 140 ms, 197 KB `fs::read_text`/`string_to_bytes` ≈ 16–62 ms, `tess_zip` list+read ≈ 125 ms, `build_response` + `string_to_bytes` ≈ 62 ms.
- **`tess_http::server_read_request` returns a String decoded as UTF-8** (0.1.2: `tess_net` text passthrough in ≤ 8192-byte chunks — no per-byte array building, but still lossy: invalid bytes / cross-chunk chars → U+FFFD). This server instead reads requests via `server_read_request_into` into a 64 KiB native buffer allocated once at startup and reused (same lossy UTF-8 decoding, worst-case 3× expansion per ≤8192-byte read) and decodes it to a host `String` via `reqline::buffer_text`; requests exceeding the buffer are rejected with 400 `invalid_request`. Therefore: request bodies must stay small (hence **chunked upload**, each chunk body ≤ 16384 Base64 chars ≈ 12 KB raw); raw binary request bodies are not usable.
- **Response binary is byte-exact on the wire**: `fs::read_text` preserves raw bytes in `String`, `server::write_response` concatenates the host-built response text and `server_write_response` writes bytes verbatim. However `tess_http` client `client_read_response` UTF-8-decodes responses — so downloads offer `?encoding=base64` for Tess clients.
- **Building large ASCII Strings** (download `?encoding=base64`): encode into `[UInt8]` linearly (`validate::base64_encode_array`), then convert via a temp file (`fs::write_bytes` → `fs::read_text` → `fs::remove`) in `api::bytes_to_text_via_file`. Single-threaded server makes the fixed temp filename safe. `?encoding=base64&offset=&limit=` pages raw bytes so Tess clients can keep each response small (≤ 12288 raw bytes ≈ 16384 Base64 chars); raw download rejects `offset`/`limit`.
- **No `std::fs::list_dir`** (Windows single static enumeration context); package listing uses `data/packages/index.json` instead.
- **`std::fs` available in 0.6.15**: `read_text` (raw bytes preserved), `write_text`, `write_bytes(path, [UInt8])`, `mkdir(path)` (single-level, errors `File exists` if present), `exists`, `is_dir`, `remove` (file or empty dir only), `copy`. No recursive mkdir (`store::ensure_dir` creates segment by segment). Note CLAUDE.md-era note said no `mkdir`; it does exist in 0.6.15.

### Tess language traps

- Statements end with `;` (block statements don't); conditions always parenthesized (`if (c)`); explicit `return`; empty `{ }` blocks illegal; `unsafe { ... };` needs `;`; **no `format!` macro — only `format(...)`** (typing `format!` gives E2001); no `\x` escapes; `"\u{...}"` literals evaluate to empty strings — build expected text via `format("{}", cp as Char)`; no `i++`, ternary, exceptions, `null`, truthiness, overloading, chained `?`; `where` and `match` are reserved words. `match`/`if` are statements, not expressions (don't `let x = match ...`).
- **Module system**: one `.tess` file = one module; `import "path.tess" as alias;` is relative, `/`-separated, `.tess`-suffixed; no re-export; cycles are `E3007`.
- **Borrowing**: `&T`/`&var T` only on function parameters borrowing a local/field; literals must be bound to locals first (including plugin calls expecting `&String`/`&[UInt8]`); no reference captures in lambdas.
- **Cross-module consts / MIR limits**: avoid binary ops/formatting directly on `pub const` from another module and on const-initialized `var`s — bind to a typed local first (`let x: Int = validate::MAX_CHUNK_COUNT;`, `var host: String = DEFAULT_HOST;`) to avoid MIR `E4008` "cannot determine the MIR type"/"not a first-class MIR value"; no const arrays indexed at runtime; `String::is_empty` may be unsupported (use `len() == 0`); index assignment through `&var [T]` params fails (`E4008`); `&var self` can't forward to helpers expecting `&var Struct`.
- **`extern fn` boundary** (only inside `unsafe { ... }`; params only `Int`/`Float64`; return `Int`/`Float64`/`Unit`; `extern "lib"` bare library name `E9009`). This repo uses no `extern`; the only `unsafe` block is `load_u8` in `src/reqline.tess` (`load_buffer_byte`) reading the native request buffer.
- **Plugin call results on host** are always `Result<T, Error>` (see above).
- **Toolchain loop**: exit codes `0` success, `1` compile/test failure, `2` args/IO/toolchain error. `tessc check` fails with `E9007` when a manifest references a missing `.tlb` (the root `tess.toml` references `libs/*.tlb`, which are checked in). `tessc build`/`run` accept one file; `check`/`test`/`fmt`/`doc` accept files or dirs. Format with `tessc fmt` (its output is the only canonical format).
- **Static plugin build is slow**: `tessc build --plugin-mode=static` compiles all 4 plugins in one process (several minutes, multi-GB RAM); use generous timeouts/background runs when rebuilding.

### Git rules

- Do not create branches unless explicitly asked; commit only when asked; self-check `git status --short --untracked-files=all` before commit; never commit `.mcp.json`, `.claude/settings.*.json`, `.vs/`, `dist/`, `output/`, `*.exe` (already in `.gitignore`). Keep `.gitignore`'s `deploy/debain/packages` spelling as-is. Commit messages: clear English imperative title + `Co-Authored-By: Claude Code <noreply@anthropic.com>`.
- **Docs**: do not modify or delete `doc/Tess开发手册-v0.6.7.md`; keep `README.md`, `CLAUDE.md` and `doc/Tess项目规范.md` consistent when conventions change.

## Commands

```bash
# Toolchain
tessc --version                     # tessc 0.6.20.0

# Validation loop
tessc fmt src tests
tessc check --diagnostics=json src/ tests
tessc test --format=json tests/tailor_logic_test.tess
powershell -File build.ps1          # -> dist/tailor_server.exe (slow static build)
powershell -File deploy/docker/build.ps1   # -> deploy/docker/output/{tailor_server (Linux ELF), Dockerfile, build.sh}
tessc run tests/tailor_plugin_smoke.tess   # in-process TCP loopback smoke, run from repo root
dist/tailor_server.exe --port 8080 --data-dir output/demo-data
tessc fmt --check src tests
```

- `tessc test` only runs `test` blocks in the files passed; imported modules' tests don't run.
- `tessc run` / `tessc test` are host-target only; `tessc build --plugin-mode=static` from the repo root uses the root `tess.toml`.
- End-to-end acceptance of the built binary uses `dist/tailor_server.exe [options]` (no subcommand) plus curl/Python (see `README.md` "分片上传流程与示例" and download curl commands).
- POSIX builds require POSIX-target `.tlb`s in `libs/` (rebuild from sibling repos with `build.ps1 -Platform posix`); `build.ps1 -Platform posix` validates targets.
- **Linux Docker cross build (`deploy/docker/build.ps1`) bypasses plugins entirely**: plugin-mode builds reject non-host targets (`E4020`), and plugin libs are Windows-target, so the script stages `src/*.tess` in a temp dir, overwrites `native_net.tess`/`native_fs.tess` with the `*_posix.tess` variants, writes a plugin-free `tess.toml`, runs `tessc build-runtime --target x86_64-unknown-linux-gnu` into `<stage>/runtime/prebuilt/x86_64-unknown-linux-gnu/libtessrt.a` (tessc requires that project-local layout; `TESS_RUNTIME_ARCHIVE`/absolute Windows paths failed), then `tessc build --target x86_64-unknown-linux-gnu -o tailor_server src/main_posix.tess` from the stage cwd (use relative forward-slash `-o` paths — `build-runtime` fails on absolute Windows paths). Output ELF links `libc.so.6` + `/lib64/ld-linux-x86-64.so.2`; `Dockerfile` uses `debian:bookworm-slim`. Cross-compiled binaries cannot be run on Windows (no WSL/Docker here) — verify on the Linux host with `sh build.sh` + `docker run` + `GET /health`.
- `tessc check src/ tests` also checks the plugin-free `*_posix.tess`/`main_posix.tess`/`server_posix.tess` on the Windows host (they import the standard module names, so `src/` stays valid); no changes to the Windows build path.

## API quick reference

- `GET /health` → `{"status","service","version","packages","uptime_ms"}`.
- `GET /api/v1/packages?q=` / `GET /api/v1/packages/{name}` / `GET /api/v1/packages/{name}/versions/{version|latest}`.
- `GET /api/v1/packages/{name}/versions/{version|latest}/download` (raw octet-stream) or `?encoding=base64[&offset=&limit=]` (JSON with `data`/`offset`/`count`/`total`; Tess clients page with `limit=12288` because `tess_http` response decoding and `tess_json` parsing are O(n²)).
- Publish (write auth): `POST /api/v1/packages/{name}/versions/{version}/uploads` `{"chunk_count":N,"description":"..."}` → `upload_id`; `PUT /api/v1/uploads/{id}/chunks/{index}` body = raw Base64 text (≤ 16384 chars); `PUT /api/v1/uploads/{id}/complete` → 201; `DELETE /api/v1/uploads/{id}` abort; `GET /api/v1/uploads/{id}` status.
- `DELETE /api/v1/packages/{name}/versions/{version}` (write auth; `latest` not allowed).
- Auth: when `--token`/`TAILOR_TOKEN` is set, write endpoints require `Authorization: Bearer <token>` → 401 `unauthorized`. Errors are `{"error":{"code","message"}}`; codes: `invalid_name`, `invalid_version`, `invalid_upload_id`, `invalid_chunk_index`, `invalid_json`, `invalid_payload`, `invalid_base64`, `invalid_tlb`, `incomplete_upload`, `invalid_path`, `invalid_request`, `invalid_argument`, `unauthorized`, `not_found`, `method_not_allowed`, `version_exists`, `payload_too_large`, `internal_error`.

## Layout and conventions

- `doc/` holds the language manual and project specification; `libs/` holds external dependency `.tlb` files; `deploy/docker/` holds the Linux Docker deployment script and its generated `output/` (gitignored).
- Ignored artifact dirs (per `.gitignore`): `dist/`, `output/`, `compiler/target/`, `compiler-tess/build/`, `runtime/prebuilt/`, `deploy/{debain,win64}/packages`, `*.exe`.
- Naming: types/enum variants `PascalCase`; functions/variables/fields `snake_case`; constants `UPPER_SNAKE_CASE`.
- Error message convention in store/upload/tlbcheck layers: `{kind}: {detail}` (e.g. `not found: package 'x'`); API maps these to HTTP status/codes.
- EAZY.RAG project **Tailor Server** is project ID 20.
