# Tailor Server

`.tlb`（Tess Library）包集中管理服务端：一个用 Tess 语言编写的 HTTP API 服务，基于 `libs/` 下预构建的 4 个插件库（`tess_http`、`tess_json`、`tess_thread`、`tess_zip`），参考主流依赖管理服务（npm registry / crates.io / NuGet）的核心逻辑，提供 **`.tlb` 包的上传（发布）、查询、下载与删除**能力，并对写操作提供可选的 Bearer Token 鉴权。

Tess 语言工程，宿主平台 Windows x86-64（`tessc 0.6.20.0`，手册 v0.6.7+）。

## 能力清单

- **发布（上传）**：分片上传会话 + 版本级不可变语义（同名版本重复发布返回 409）；发布时校验 `.tlb` 归档（合法 ZIP、含 `tlb.json` / `plugin.mb`、`tess-tlb/1` 元数据结构），并自动提取 `alias` / `target` / `entry` / `abiVersion` / `files` 数量入库。
- **查询**：健康检查、包列表（支持 `?q=` 关键字模糊筛选包名/描述，忽略大小写）、包详情（全部版本元数据，SemVer 降序、`latest` 标记）、单版本元数据（支持 `latest` 别名）。
- **下载**：原始 `application/octet-stream` 响应（curl / 浏览器 / 通用 HTTP 客户端），以及 `?encoding=base64` 的 JSON 响应（供 Tess `tess_http` 客户端无损读取二进制）。
- **删除**：按版本删除；最后一个版本删除后自动清理包记录、包目录与索引。
- **鉴权**：通过 `--token` 或环境变量 `TAILOR_TOKEN` 配置；非空时 `POST`/`PUT`/`DELETE` 写操作必须携带 `Authorization: Bearer <token>`，读操作开放。
- **配置**：`--data-dir`、`--token` 均支持环境变量 `TAILOR_DATA_DIR`、`TAILOR_TOKEN` 指定，命令行参数优先于环境变量。
- **包语义**：包名 `[a-z0-9][a-z0-9._-]{0,63}`；版本严格 SemVer 2.0.0（`MAJOR.MINOR.PATCH[-PRERELEASE][+BUILD]`）；`latest` 取最高 SemVer（含预发布版本按 SemVer 优先级比较）；未配置时间源，不记录上传时间戳。
- **统一错误格式**：`{"error":{"code":"...","message":"..."}}`，配合 400 / 401 / 404 / 405 / 409 / 413 / 500 状态码。
- **插件库使用**：`tess_http`（监听/请求解析/响应/HTTP 客户端）、`tess_json`（元数据与 `tlb.json` 解析、严格 JSON 转义）、`tess_zip`（`.tlb` 归档条目检查与 `tlb.json` 提取、CRC-32）、`tess_thread`（启动基准 `thread_tick_ms` 用于 `uptime_ms`）。

## 设计边界与已知限制

- **仅 HTTP/1.1 明文**：`tess_http` 不支持 TLS；生产环境请置于反向代理（HTTPS）之后。服务为单线程同步模型，逐请求串行处理。
- **请求体大小限制（重要）**：本服务经 `tess_http` 0.1.4 的零 String 原生缓冲导出 `server_read_request_into` 读取请求（宿主原生缓冲上限 64 KiB，启动时分配一次并在请求间复用；请求行直接由 `load_u8` 从原生缓冲解析，仅需要 query/headers/body 的路由才解码整条请求文本；超过上限返回 400 `invalid_request`）。因此**发布必须走分片上传**：每片请求体为 Base64 文本，最多 `16384` 个字符（解码后最多 `12288` 字节）；单个包（合并后）上限 16 MiB，分片数上限 4096。
- **请求处理内存优化**：`serve` 的全部 HTTP 端点（`/health`、`/api/v1/...` 以及 404/405/400 错误）均由宿主原生层处理，热路径零插件导出调用、零 Tess 堆对象：`native_net.tess` 直接调用 Winsock/kernel32，`native_fs.tess` 调用宽字符文件 API，`native_buf.tess`/`native_validate.tess`/`native_json.tess`/`native_zip.tess` 提供缓冲、校验、JSON 与 ZIP/DEFLATE 能力，`native_api.tess` 实现全部业务端点；请求/响应/文件/JSON/ZIP 缓冲在上下文 `ctx` 中常驻复用。实测各接口预热后每请求内存增量为 0 B。旧插件管线（`api.tess`/`store.tess`/`uploads.tess`/`tlbcheck.tess`）保留供兼容与测试，服务循环不再使用；兼容包装 `read_request_text` 仍走 `tess_http` 供冒烟测试读取请求。详见 `output/memory/memory-leak-report-root-path-0.1.4-root-cause.md` 与 `output/memory/memory-leak-report-all-endpoints.md`。
- **下载原始字节**：服务端响应可逐字节写出原始 `.tlb`（已实测通过）；但 `tess_http` 客户端读取响应时同样按 UTF-8 解码，且 `tess_json` 解析大 JSON 文档为二次复杂度，**Tess 客户端请使用 `?encoding=base64&limit=12288` 分页下载**（每页 Base64 ≤ 16384 字符）。原始下载响应在服务端由宿主拼接完整响应文本（头部 + 正文），属于 O(n) 开销，适用于 curl/Python 等通用客户端；`encoding=base64` 不分页的整包响应适合小包或非 Tess 客户端。
- **Base64 下载响应的构造**：受 Tess 字符串拼接 O(n²) 限制，服务端先线性编码为字节数组，再经 `data_dir/tmp/encode.tmp` 临时文件转为字符串（用完即删）。单线程模型下临时文件不冲突；请勿并发运行多个同 `data_dir` 的服务实例。
- **临时数据**：上传会话存放在 `data_dir/tmp/uploads/`；正常完成或被 `DELETE` 中止时会清理。若客户端中途放弃，需要手动清理 `data_dir/tmp/` 下残留会话。
- **无时间戳**：运行时未提供墙钟时间接口（`tess_thread::thread_tick_ms` 为单调毫秒），元数据不包含 `created_at` 等字段；`/health` 的 `uptime_ms` 为进程启动以来的单调毫秒。
- **版本内容不做深度 ABI 校验**：仅校验 `.tlb` 归档结构与 `tlb.json` 必需字段，不校验 `plugin.mb` 与 `.tessabi.json` 的内容或哈希一致性。
- **`std::fs` 限制**：无递归建目录（`store::ensure_dir` 逐级 `mkdir`），无 `list_dir`（包索引使用 `data/packages/index.json` 维护，避免 Windows 单上下文枚举问题）；`fs::remove` 只能删除文件或空目录，删除流程按"文件 → 空目录"顺序清理。
- **平台**：当前 `libs/*.tlb` 均为 `x86_64-pc-windows-msvc` 目标，插件管线（`build.ps1` 与兼容 API）仅支持 Windows 宿主构建与运行；Linux 部署走不依赖插件的原生路径，由 `deploy/docker/build.ps1` 在临时暂存目录中用 `tessc build --target x86_64-unknown-linux-gnu` 交叉编译出 ELF 可执行文件（`native_net_posix.tess` / `native_fs_posix.tess` 通过 libc `extern` 提供 POSIX 网络与文件实现），详见下文「Docker 部署（Linux 交叉编译）」。

## 目录结构

```text
VERSION                       版本号（0.1.1，与 tess.toml 一致）
tess.toml                     宿主清单：[package] / [build] plugin-mode = "static" / 4 个 [plugins.*] tlb
build.ps1                     构建脚本：校验 libs/*.tlb 存在与目标平台匹配 → tessc build 产出 dist/tailor_server[.exe]
README.md                     本文件
CLAUDE.md                     AI/开发者速查（现状、约束、命令、布局）
LICENSE
doc/
  Tess开发手册-v0.6.7.md       语言与工具链手册
  Tess项目规范.md               Tess 项目规范
libs/                         依赖插件 .tlb（tess.http 0.1.4 / tess.json 0.1.1 / tess.thread 0.1.0 / tess.zip 0.1.1）
src/
  main.tess                   入口：CLI 选项（--host / --port / --data-dir / --token）、--help / --version 与配置装配（无子命令，直接启动服务）
  validate.tess               纯逻辑：包名/SemVer 校验与比较、Base64 编解码、百分号解码、上传 ID/分片校验、十六进制格式化
  routes.tess                 纯逻辑：方法 + 路径 → Route 枚举与 405 Allow
  store.tess                  存储层：包索引/包元数据 JSON、版本文件读写、目录创建、删除清理（std::fs + tess_json）
  tlbcheck.tess               校验层：.tlb ZIP 检查、tlb.json 提取与字段校验（tess_zip + tess_json）
  uploads.tess                上传会话层：会话创建/读取、分片落盘、合并与清理
  reqline.tess                传输辅助：原生缓冲 UTF-8 解码（16 码点批量 format）与请求行解析（热路径 parse_native_request_line 直读原生缓冲；兼容路径 request_line_into）
  api.tess                    API 层：路由分发（按路由懒解析请求部件、借用单出口）、鉴权、JSON 解析/构造、查询/下载/删除/上传端点处理
  native_net.tess             原生传输：Winsock/kernel32 extern、监听/接受/收发/关闭、原生堆缓冲、单调 tick（Int 接口，零插件调用、零 Tess 堆分配）
  native_http.tess            原生 HTTP 帧扫描（header_end / Content-Length / chunked 完成判定）与路由字面量表
  native_buf.tess             原生基础：可增长状态缓冲、字节比较/搜索、JSON 字符串转义、整数解析/格式化、状态内 Int 单元
  native_fs.tess              原生文件系统：kernel32 宽字符文件 API 封装（读写/存在/目录/删除/逐级建目录）与 UTF-8→UTF-16LE 路径转换
  native_validate.tess        原生校验：包名/SemVer 校验与比较、Base64 编解码、百分号/查询串解码、CRC-32
  native_json.tess            原生 JSON 节点池解析与只读访问（键查找、数组遍历、字符串反转义、整数读取）
  native_zip.tess             原生 ZIP 中央目录定位与条目读取（STORED / DEFLATE 固定与动态 Huffman）及 CRC 校验
  native_api.tess             原生 API：ctx 常驻缓冲、路由匹配与全部端点实现（健康检查/查询/下载/删除/分片上传/错误与鉴权）
  server.tess                 传输层：serve 走 native_net 接受循环，请求读取后统一交 native_api::handle 并直接发送原生响应；兼容包装 read_request_text/write_response 保留
  native_net_posix.tess       原生传输（Linux POSIX 实现）：libc socket/accept/recv/send/close/setsockopt、calloc/free、clock_gettime、usleep；接口与 native_net.tess 一致
  native_fs_posix.tess        原生文件系统（Linux POSIX 实现）：libc open/read/write/lseek/stat/mkdir/rmdir/unlink/close；接口与 native_fs.tess 一致
  server_posix.tess           无插件服务循环（Linux 交叉编译版，语义同 server.tess 的 serve）
  main_posix.tess             无插件入口（Linux 交叉编译版，CLI 与 native_fs 建目录逻辑）
deploy/
  docker/
    build.ps1                 交叉编译 Linux 二进制并生成 output/{tailor_server,Dockerfile,build.sh}
    output/                   部署输出（不纳入 Git；复制到 Linux 服务器后执行 sh build.sh）
tests/
  tailor_logic_test.tess      纯逻辑层单元测试（tessc test，直接导入 src/validate.tess 与 src/routes.tess）
  tailor_plugin_smoke.tess    同进程 TCP 回环端到端冒烟（tessc run，经 native_api 覆盖全部端点与错误路径）
dist/                         根构建产物（不纳入 Git）
output/                       临时校验输出（不纳入 Git）
data/                         默认包存储目录（运行时创建；请加入本地忽略或通过 --data-dir 指定）
```

分层与依赖方向（单向无环）：纯逻辑层（`validate` / `routes`，无插件、无 `extern`，可直接 `tessc test`）← 存储/校验/会话层（`store` / `tlbcheck` / `uploads`）← API 层（`api`，使用传输辅助 `reqline`）← 传输层（`server`，使用 `api` 与 `reqline`）← 入口（`main`）。服务热路径另有一条不依赖任何插件的原生链：原生基础层（`native_buf` / `native_fs` / `native_validate` / `native_json` / `native_zip`，仅 kernel32 `extern` 与 `native_net` 堆分配）← `native_api` ← `server`（`serve`）；`server` 同时保留旧 `api` 兼容包装。

## 构建

```powershell
# Windows 宿主（win-x64）：产出 dist/tailor_server.exe
powershell -File build.ps1

# 指定输出目录 / 目标平台（POSIX 需先把 POSIX 目标 .tlb 放入 libs/）
powershell -File build.ps1 -OutputDir dist
powershell -File build.ps1 -Platform posix
```

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `-OutputDir` | `dist` | 产物输出目录（相对仓库根，不存在自动创建） |
| `-Platform` | 宿主平台 | `win`（win-x64）或 `posix`（posix-x64）；校验 `libs/*.tlb` 的 `tlb.json` `target` |

- 脚本逐步回显 `> 命令`，任一步失败立即终止；产物：`dist/tailor_server.exe`（POSIX 为 `dist/tailor_server`）。
- 静态插件模式会把 4 个 `.tlb` 的源码编入单个可执行文件；首次编译耗时较长（数分钟），产物约 1.8 MB。
- 也可直接运行 `tessc build --plugin-mode=static -o dist/tailor_server.exe src/main.tess`（仓库根目录）。

### Docker 部署（Linux 交叉编译）

```powershell
# 在仓库根目录生成 deploy/docker/output/{tailor_server,Dockerfile,build.sh}
powershell -File deploy/docker/build.ps1
```

```sh
# 把 deploy/docker/output/ 整个目录复制到 Linux 服务器后执行
sh build.sh            # docker build -t tailor-server:0.1.1 -t tailor-server:latest .
docker run -d --name tailor-server -p 8080:8080 -v tailor-data:/data tailor-server:latest
# 可选：启用写操作鉴权
docker run -d --name tailor-server -p 8080:8080 -v tailor-data:/data -e TAILOR_TOKEN=secret tailor-server:latest
# 可选：通过环境变量覆盖数据目录（镜像默认 TAILOR_DATA_DIR=/data）
docker run -d --name tailor-server -p 8080:8080 -v tailor-data:/data -e TAILOR_DATA_DIR=/data tailor-server:latest
```

- 脚本先复制 `src/*.tess` 到系统临时目录，用 `native_net_posix.tess` / `native_fs_posix.tess` 覆盖为 Linux 后端，写入无 `[plugins.*]` 的清单，再 `tessc build-runtime --target x86_64-unknown-linux-gnu` 生成 Linux 运行时归档并 `tessc build --target x86_64-unknown-linux-gnu -o tailor_server src/main_posix.tess`；暂存目录在 `finally` 中清理，任一步失败即终止。
- 产物 `tailor_server` 为 Linux x86-64 ELF（动态链接 `libc.so.6`，约 0.9 MB）；`Dockerfile` 基于 `debian:bookworm-slim`，以非 root 用户 `tailor`（uid 1000）运行，默认 `--host 0.0.0.0 --port 8080` 并经 `ENV TAILOR_DATA_DIR=/data` 指定数据目录，声明 `VOLUME ["/data"]` 与 `EXPOSE 8080`。
- `build.sh` 为 LF 换行的 POSIX sh 脚本，支持 `IMAGE_NAME` / `IMAGE_TAG` 环境变量覆盖镜像名与标签（默认 `tailor-server` / 清单版本 `0.1.1`）。使用宿主机目录绑定挂载 `/data` 时需保证该目录对容器内 uid 1000 可写。
- 交叉编译依赖本机 `tessc`（含 `build-runtime --target x86_64-unknown-linux-gnu`）与 `tess-link`，无需 Linux 环境；首次在 Windows 上运行需能写出临时目录。

## 运行

```powershell
# 启动服务（默认 127.0.0.1:8080，数据目录 data，写操作不鉴权）
dist\tailor_server.exe

# 自定义监听地址、端口、数据目录与写操作 Token
dist\tailor_server.exe --host 0.0.0.0 --port 8080 --data-dir data --token secret

# 数据目录与 Token 也可来自环境变量 TAILOR_DATA_DIR / TAILOR_TOKEN（命令行参数优先）
$env:TAILOR_DATA_DIR = "output/demo-data"; $env:TAILOR_TOKEN = "secret"; dist\tailor_server.exe
```

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `--host` | `127.0.0.1` | 监听地址 |
| `--port` | `8080` | 监听端口（1..65535） |
| `--data-dir` | 环境变量 `TAILOR_DATA_DIR`（无或为空则为 `data`） | 包存储与临时上传目录 |
| `--token` | 环境变量 `TAILOR_TOKEN`（无则为空） | 写操作 Bearer Token；为空表示写操作开放 |

启动后输出监听地址、数据目录与鉴权状态；每个请求打印一行 `METHOD /path -> status`。`--version` 输出版本，`--help` 输出用法。

### 存储布局

```text
<data-dir>/
  packages/
    index.json                              {"packages":["name",...]}（按名称排序）
    <name>/
      package.json                          {"name","description","versions":[VersionRecord...]}
      versions/
        <version>/
          <name>.<version>.tlb              上传的原始 .tlb 字节
  tmp/
    uploads/<upload_id>/
      session.json                          {"id","name","version","description","chunk_count"}
      <index>.part                          第 index 片解码后的原始字节
    upload-check.tlb                        校验期间的临时文件（用后即删）
    encode.tmp                              Base64 下载编码临时文件（用后即删）
```

`VersionRecord` 字段：`name`、`version`、`filename`、`alias`、`target`、`entry`、`abi_version`、`size`、`crc32`（8 位小写十六进制，整文件 CRC-32）、`files_count`（`tlb.json` 的 `files` 条数）。

## HTTP API

### 端点

| 方法与路径 | 鉴权 | 说明 | 成功状态 |
| --- | --- | --- | --- |
| `GET /health` | 否 | `{"status":"ok","service":"tailor-server","version":"0.1.1","packages":N,"uptime_ms":M}` | 200 |
| `GET /api/v1/packages?q=<关键词>` | 否 | 包列表：`{"total":N,"packages":[{"name","description","latest","version_count"}]}`；`q` 对包名/描述做忽略大小写子串匹配 | 200 |
| `GET /api/v1/packages/{name}` | 否 | 包详情：`{"name","description","latest","version_count","versions":[VersionMeta...]}`，版本按 SemVer 降序 | 200 |
| `GET /api/v1/packages/{name}/versions/{version}` | 否 | 版本元数据；`version` 可为 `latest` | 200 |
| `GET /api/v1/packages/{name}/versions/{version}/download` | 否 | 原始 `.tlb` 字节，`Content-Type: application/octet-stream`，带 `Content-Disposition: attachment; filename="<file>"` 与 `X-Checksum-CRC32` | 200 |
| `GET /api/v1/packages/{name}/versions/{version}/download?encoding=base64[&offset=<字节>&limit=<字节>]` | 否 | JSON：`{"name","version","filename","size","crc32","encoding":"base64","offset","count","total","data":"<Base64>"}`。默认返回完整内容；`offset`/`limit` 对原始字节分页（`offset` 0..size，`limit` > 0，超出末尾自动截断）。**Tess 客户端请按 `limit=12288` 分页读取**（单页 Base64 ≤ 16384 字符） | 200 |
| `POST /api/v1/packages/{name}/versions/{version}/uploads` | 是 | 创建分片上传会话。正文 `{"chunk_count":N,"description":"可选"}`（`chunk_count` 1..4096；`description` ≤ 2000 字节）。返回 `{"upload_id","name","version","chunk_count","max_chunk_chars"}` | 201 |
| `GET /api/v1/uploads/{upload_id}` | 否 | 上传会话状态：`{"upload_id","name","version","chunk_count","received_chunks","max_chunk_chars"}` | 200 |
| `PUT /api/v1/uploads/{upload_id}/chunks/{index}` | 是 | 上传第 `index` 片（0 起始，无前导零）。**正文为纯 Base64 文本**（允许空白，≤ 16384 字符 / 解码后 ≤ 12288 字节）；可重复上传同片覆盖。返回 `{"upload_id","index","size"}` | 200 |
| `PUT /api/v1/uploads/{upload_id}/complete` | 是 | 合并全部 `chunk_count` 片并校验入库；缺片返回 400 `incomplete_upload`（会话保留，可补传后重试）；校验失败或成功都会清理会话。返回版本元数据 | 201 |
| `DELETE /api/v1/uploads/{upload_id}` | 是 | 中止并清理上传会话。返回 `{"upload_id","aborted":true}` | 200 |
| `DELETE /api/v1/packages/{name}/versions/{version}` | 是 | 删除版本（`latest` 不允许）；返回 `{"name","version","deleted":true,"remaining_versions":N}`；删除最后一个版本后包整体移除 | 200 |

`VersionMeta` 字段：`name`、`version`、`filename`、`alias`、`target`、`entry`、`abi_version`、`size`、`crc32`、`files_count`、`latest`。

### 错误响应

```json
{"error":{"code":"invalid_base64","message":"base64 contains an illegal character"}}
```

| 状态码 | `code` | 触发场景 |
| --- | --- | --- |
| 400 | `invalid_name` | 包名不符合 `[a-z0-9][a-z0-9._-]{0,63}` |
| 400 | `invalid_version` | 版本不是合法 SemVer，或在删除接口使用了 `latest` |
| 400 | `invalid_upload_id` | 上传会话 ID 不符合 `[a-z0-9][a-z0-9-]{0,63}` |
| 400 | `invalid_chunk_index` | 分片序号非法、越界或带前导零 |
| 400 | `invalid_json` | 创建上传会话的 JSON 正文非法 |
| 400 | `invalid_payload` | 缺少 `chunk_count`/字段类型错误、`chunk_count` 越界、分片或整体内容为空、`description` 过长 |
| 400 | `invalid_base64` | 分片正文不是合法 Base64（非法字符、长度、填充） |
| 400 | `invalid_tlb` | 合并后的字节不是合法 `.tlb`（非 ZIP、缺 `tlb.json`/`plugin.mb`、`tlb.json` 元数据不合法） |
| 400 | `incomplete_upload` | `complete` 时存在未上传的分片 |
| 400 | `invalid_path` | 路径含非法百分号转义或空段 |
| 400 | `invalid_request` | 无法解析方法行的 HTTP 请求 |
| 400 | `invalid_argument` | 下载接口的 `encoding` 不是 `raw`/`base64`（或空）；`offset`/`limit` 非法或用于 `raw` 下载 |
| 401 | `unauthorized` | 已配置写 Token 但请求缺失/错误 `Authorization: Bearer <token>`（响应含 `WWW-Authenticate: Bearer`） |
| 404 | `not_found` | 包/版本/上传会话不存在，或端点不存在 |
| 405 | `method_not_allowed` | 路径存在但方法不允许（响应含 `Allow` 头） |
| 409 | `version_exists` | 同一 `name@version` 已存在 |
| 413 | `payload_too_large` | 单片解码后超过 12288 字节，或整体超过 16 MiB |
| 500 | `internal_error` | 存储/环境内部错误 |

### 分片上传流程与示例

分片大小：每片原始字节 ≤ 12288（Base64 文本 ≤ 16384 字符），`chunk_count = ceil(size / 12288)`。

```python
import base64, json, urllib.request

BASE = "http://127.0.0.1:8080"
TOKEN = "secret"
AUTH = {"Authorization": "Bearer " + TOKEN}

name, version = "tess.thread", "0.1.0"
data = open("libs/tess.thread.0.1.0.tlb", "rb").read()
chunk = 12288
count = (len(data) + chunk - 1) // chunk

def call(method, path, body=None, headers=None):
    h = dict(headers or {})
    raw = None
    if isinstance(body, (dict, list)):
        raw = json.dumps(body).encode(); h["Content-Type"] = "application/json"
    elif isinstance(body, str):
        raw = body.encode()
    req = urllib.request.Request(BASE + path, data=raw, method=method, headers=h)
    with urllib.request.urlopen(req) as r:
        return r.status, r.read()

_, b = call("POST", f"/api/v1/packages/{name}/versions/{version}/uploads",
            {"chunk_count": count, "description": "Tess.Thread"}, AUTH)
upload_id = json.loads(b)["upload_id"]

for i in range(count):
    part = base64.b64encode(data[i * chunk:(i + 1) * chunk]).decode()
    call("PUT", f"/api/v1/uploads/{upload_id}/chunks/{i}", part, AUTH)

status, b = call("PUT", f"/api/v1/uploads/{upload_id}/complete", "", AUTH)   # 201 + VersionMeta
```

下载：

```bash
# 原始字节（curl）
curl -sS -o tess.thread.0.1.0.tlb \
  http://127.0.0.1:8080/api/v1/packages/tess.thread/versions/0.1.0/download

# 分页 Base64（Tess 客户端用法：offset 递增 12288）
curl -sS "http://127.0.0.1:8080/api/v1/packages/tess.thread/versions/0.1.0/download?encoding=base64&offset=0&limit=12288"

# 查询
curl -sS http://127.0.0.1:8080/health
curl -sS "http://127.0.0.1:8080/api/v1/packages?q=thread"
curl -sS http://127.0.0.1:8080/api/v1/packages/tess.thread
curl -sS http://127.0.0.1:8080/api/v1/packages/tess.thread/versions/latest

# 删除（需 Token）
curl -sS -X DELETE -H "Authorization: Bearer secret" \
  http://127.0.0.1:8080/api/v1/packages/tess.thread/versions/0.1.0
```

## 测试

```bash
tessc fmt src tests
tessc check --diagnostics=json src/ tests
tessc test --format=json tests/tailor_logic_test.tess
powershell -File build.ps1
tessc run tests/tailor_plugin_smoke.tess
tessc fmt --check src tests
```

- `tests/tailor_logic_test.tess`：纯逻辑单元测试（包名/SemVer 校验与比较、排序与 latest、Base64 编解码与填充校验、百分号解码、CRC 格式化、路由表、上传 ID/分片序号校验）。
- `tests/tailor_plugin_smoke.tess`：在进程内用 `tess_http` 建立真实 TCP 回环，覆盖健康检查、分片上传/状态/中止/缺片重试、查询与搜索、Base64 与原始下载（状态与响应头）、鉴权 401、各类 400/404/405/409 错误、删除与包清理。
- 端到端验收：启动 `dist/tailor_server.exe --port 8080 --data-dir output/demo-data` 后，按上文「分片上传流程与示例」的 Python 脚本与 curl 命令对构建产物执行发布、查询、下载与删除验证。

## 平台与依赖说明

- 依赖 `libs/` 下 4 个预构建 `.tlb`：`tess.http.0.1.4.tlb`（别名 `tess_http`）、`tess.json.0.1.1.tlb`（`tess_json`）、`tess.thread.0.1.0.tlb`（`tess_thread`）、`tess.zip.0.1.1.tlb`（`tess_zip`），均为 `x86_64-pc-windows-msvc` / `abiVersion 1`；`tess_http` 自包含（静态合并 `tess_net` 0.1.3；0.1.4 关闭流/监听/UDP 字节释放句柄控制块——关闭后句柄立即失效，头部/构建 helper 改借用，新增零 String 请求行导出 `request_line_into`，共 88 个导出，既有导出签名与返回语义不变；0.1.3 提供 `buffer_alloc` / `buffer_free` / `server_read_request_into` / `client_read_response_into`，建议 `tessc 0.6.18+`，0.1.4 以 `tessc 0.6.20` 构建）。`libs/` 中保留旧版 `tess.http.0.1.0.tlb` / `tess.http.0.1.1.tlb` / `tess.http.0.1.2.tlb` / `tess.http.0.1.3.tlb` / `tess.json.0.1.0.tlb` / `tess.zip.0.1.0.tlb` 仅作参考，清单不再引用。
- 宿主清单 `tess.toml` 的 `[plugins.<alias>]` 使用 `tlb = "libs/..."`（相对清单目录，不含 `..`）；源码以 `import plugin::<alias>;` 引入，宿主侧每次插件调用均返回 `Result<T, Error>`。
- 仅 Windows 宿主可运行当前产物；POSIX 支持需从兄弟仓库（`../http`、`../json`、`../thread`、`../zip`）以 `-Platform posix` 重新构建对应 `.tlb` 后替换 `libs/`。
