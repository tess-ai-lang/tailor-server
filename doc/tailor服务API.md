# Tailor Server API 对接文档

- 适用服务版本：`0.1.0`（`GET /health` 返回的 `version` 字段）
- 服务定位：`.tlb`（Tess Library）包集中管理服务端，提供包的发布（分片上传）、查询、下载、删除与健康检查能力
- 文档依据：当前仓库 `src/` 源码实现（`native_api.tess`、`routes.tess`、`native_validate.tess`、`native_http.tess`、`server.tess`、`main.tess`）

## 1. 概述

Tailor Server 以 HTTP/1.1 REST 风格接口管理 `.tlb` 包仓库，主要特性：

- **发布（上传）**：分片上传会话 + 版本级不可变语义；同一 `name@version` 重复发布返回 `409 version_exists`；完成上传时校验 `.tlb` 归档并自动提取 `alias`/`target`/`entry`/`abiVersion`/`files` 等元数据。
- **查询**：健康检查、包列表（`?q=` 关键字筛选）、包详情（全部版本元数据，SemVer 降序并标记 `latest`）、单版本元数据（支持 `latest` 别名）。
- **下载**：原始二进制响应（`application/octet-stream`）与 Base64 JSON 响应（`?encoding=base64`，支持 `offset`/`limit` 分页）。
- **删除**：按版本删除；删除最后一个版本后自动移除包记录、包目录与索引。
- **鉴权**：配置写操作 Token 后，全部写接口（`POST`/`PUT`/`DELETE`）需要 `Authorization: Bearer <token>`，读接口开放。
- **传输**：仅 HTTP/1.1 明文（不支持 TLS）；JSON 为 UTF-8 编码；服务为单线程同步模型，逐请求串行处理，每个响应均带 `Connection: close`（短连接）。

## 2. 服务地址与启动配置

默认监听 `http://127.0.0.1:8080`；Docker 镜像默认以 `--host 0.0.0.0 --port 8080` 启动。

```text
tailor_server [--host <addr>] [--port <port>] [--data-dir <dir>] [--token <token>]
tailor_server --version
tailor_server --help
```

| 参数 / 环境变量 | 默认值 | 说明 |
| --- | --- | --- |
| `--host` | `127.0.0.1` | 监听地址 |
| `--port` | `8080` | 监听端口（1..65535） |
| `--data-dir` / `TAILOR_DATA_DIR` | `data` | 包存储与临时上传目录（环境变量为空串时按未设置处理） |
| `--token` / `TAILOR_TOKEN` | 空 | 写操作 Bearer Token；为空表示写操作开放 |

配置优先级：**命令行参数 > 环境变量 > 默认值**。启动后控制台输出监听地址、数据目录与鉴权状态，每个请求打印一行 `METHOD /path -> status`。

## 3. 通用约定

### 3.1 Base URL

```text
http://<host>:<port>
```

下文示例统一使用 `http://127.0.0.1:8080`。

### 3.2 请求格式

- 路径与方法为**大小写敏感**的 ASCII 文本：方法必须为 `GET` / `POST` / `PUT` / `DELETE` 中的大写形式。
- 路径分段支持百分号解码（如 `%20`）；非法百分号转义、内部空段（`//`）会返回 `400 invalid_path`；路径末尾多余的 `/` 会被忽略。
- 查询串键值支持百分号解码，`+` 解码为空格；`q`、`encoding`、`offset`、`limit` 的值会先去除首尾空白。
- 请求体支持 `Content-Length` 与 `Transfer-Encoding: chunked` 两种方式。
- **请求总大小上限为 64 KiB**（请求行 + 请求头 + 请求体需完整落入服务端 65536 字节原生缓冲）；超限或连接在请求完整前关闭返回 `400 invalid_request`。因此发布必须走分片上传，且不要附加过大的自定义请求头。

### 3.3 鉴权

当服务端配置了 `--token` 或 `TAILOR_TOKEN`（非空）时，以下写接口要求携带请求头：

```http
Authorization: Bearer <token>
```

| 需要鉴权（写接口） | 不需要鉴权（读接口） |
| --- | --- |
| `POST /api/v1/packages/{name}/versions/{version}/uploads` | `GET /health` |
| `PUT /api/v1/uploads/{upload_id}/chunks/{index}` | `GET /api/v1/packages` |
| `PUT /api/v1/uploads/{upload_id}/complete` | `GET /api/v1/packages/{name}` |
| `DELETE /api/v1/uploads/{upload_id}` | `GET /api/v1/packages/{name}/versions/{version}` |
| `DELETE /api/v1/packages/{name}/versions/{version}` | `GET /api/v1/packages/{name}/versions/{version}/download` |
| | `GET /api/v1/uploads/{upload_id}` |

- 请求头名称不区分大小写；`Bearer ` 前缀与 Token 值须精确匹配。
- Token 缺失、格式错误或不匹配时返回 `401 unauthorized`，响应头包含 `WWW-Authenticate: Bearer`。
- 服务端未配置 Token 时不校验写接口鉴权，客户端是否携带该请求头均可。
- 鉴权校验先于参数校验执行：写接口在未通过鉴权时不会校验路径参数或请求体。

### 3.4 响应格式

- JSON 响应：`Content-Type: application/json; charset=utf-8`。
- 原始下载响应：`Content-Type: application/octet-stream`，并带 `Content-Disposition: attachment; filename="<filename>"` 与 `X-Checksum-CRC32: <8 位小写十六进制>`。
- 所有响应均包含 `Content-Length` 与 `Connection: close`。
- 成功响应体为 JSON（原始下载除外）；错误响应统一为：

```json
{
  "error": {
    "code": "invalid_base64",
    "message": "base64 contains an illegal character"
  }
}
```

- `code` 为稳定错误码，`message` 为便于排查的可读说明（可能包含具体参数值）。
- `405 method_not_allowed` 响应带 `Allow` 头列出该路径允许的方法。

### 3.5 错误码表

| HTTP 状态码 | `code` | 触发场景 |
| --- | --- | --- |
| 400 | `invalid_name` | 包名不符合 `[a-z0-9][a-z0-9._-]{0,63}` |
| 400 | `invalid_version` | 版本不是合法 SemVer，或在删除接口使用了 `latest` |
| 400 | `invalid_upload_id` | 上传会话 ID 不符合 `[a-z0-9][a-z0-9-]{0,63}` |
| 400 | `invalid_chunk_index` | 分片序号非法（非数字、带前导零、超长）或超出 `0..chunk_count-1` |
| 400 | `invalid_json` | 创建上传会话的请求体不是合法 JSON |
| 400 | `invalid_payload` | 请求体不是 JSON 对象、缺少 `chunk_count` 或类型错误、`chunk_count` 越界、`description` 过长、分片或整体内容为空、chunked 编码非法 |
| 400 | `invalid_base64` | 分片请求体不是合法 Base64（非法字符、长度非 4 的倍数、填充非法、填充位非规范） |
| 400 | `invalid_tlb` | 合并后的内容不是合法 `.tlb`（非 ZIP、缺少 `tlb.json`/`plugin.mb`、`tlb.json` 元数据不合法） |
| 400 | `incomplete_upload` | `complete` 时存在尚未上传的分片 |
| 400 | `invalid_path` | 路径含非法百分号转义或空段 |
| 400 | `invalid_request` | HTTP 请求格式非法、请求超过 64 KiB 缓冲上限、连接提前关闭 |
| 400 | `invalid_argument` | 下载接口的 `encoding` 不是 `raw`/`base64`（或空）；`offset`/`limit` 非法或用于 `raw` 下载；`limit` 非正数 |
| 401 | `unauthorized` | 已配置写 Token，但缺少或提供了错误的 `Authorization: Bearer <token>` |
| 404 | `not_found` | 包 / 版本 / 上传会话 / 版本文件不存在，或接口端点不存在 |
| 405 | `method_not_allowed` | 路径存在但 HTTP 方法不允许（响应含 `Allow` 头） |
| 409 | `version_exists` | 同一 `name@version` 已存在（创建上传会话或完成上传时） |
| 413 | `payload_too_large` | 单片解码后超过 12288 字节，或合并后整体超过 16 MiB |
| 500 | `internal_error` | 存储读写失败、元数据/索引损坏等内部错误 |

### 3.6 接口总览

| 方法与路径 | 鉴权 | 说明 | 成功状态 |
| --- | --- | --- | --- |
| `GET /health` | 否 | 健康检查 | 200 |
| `GET /api/v1/packages?q=<关键词>` | 否 | 包列表 / 关键字搜索 | 200 |
| `GET /api/v1/packages/{name}` | 否 | 包详情（含版本列表） | 200 |
| `GET /api/v1/packages/{name}/versions/{version}` | 否 | 版本元数据（`version` 可为 `latest`） | 200 |
| `GET /api/v1/packages/{name}/versions/{version}/download` | 否 | 下载版本文件（原始字节或 Base64 JSON） | 200 |
| `POST /api/v1/packages/{name}/versions/{version}/uploads` | 是 | 创建分片上传会话 | 201 |
| `GET /api/v1/uploads/{upload_id}` | 否 | 查询上传会话状态 | 200 |
| `PUT /api/v1/uploads/{upload_id}/chunks/{index}` | 是 | 上传第 `index` 片（Base64 文本） | 200 |
| `PUT /api/v1/uploads/{upload_id}/complete` | 是 | 合并分片、校验 `.tlb` 并入库 | 201 |
| `DELETE /api/v1/uploads/{upload_id}` | 是 | 中止并清理上传会话 | 200 |
| `DELETE /api/v1/packages/{name}/versions/{version}` | 是 | 删除版本 | 200 |

## 4. 数据模型

### 4.1 VersionMeta（版本元数据）

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `name` | string | 包名 |
| `version` | string | 版本号（SemVer 原文） |
| `filename` | string | 存储文件名，固定为 `<name>.<version>.tlb` |
| `alias` | string | 来自 `tlb.json` 的 `alias` |
| `target` | string | 来自 `tlb.json` 的 `target`（如 `x86_64-pc-windows-msvc`） |
| `entry` | string | 来自 `tlb.json` 的 `entry` |
| `abi_version` | int | 来自 `tlb.json` 的 `abiVersion` |
| `size` | int | `.tlb` 文件总字节数 |
| `crc32` | string | 整文件 CRC-32，8 位小写十六进制 |
| `files_count` | int | `tlb.json` 中 `files` 数组的元素个数 |
| `latest` | bool | 是否为该包最高 SemVer 版本（部分接口返回） |

> 服务不记录上传时间戳，元数据中不包含 `created_at` 等字段。

### 4.2 PackageSummary（包列表项）

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `name` | string | 包名 |
| `description` | string | 包描述（无描述时为空串） |
| `latest` | string | 最高 SemVer 版本号；包无版本时为空串 |
| `version_count` | int | 版本数量 |

### 4.3 PackageDetail（包详情）

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `name` | string | 包名 |
| `description` | string | 包描述 |
| `latest` | string | 最高 SemVer 版本号 |
| `version_count` | int | 版本数量 |
| `versions` | VersionMeta[] | 全部版本元数据（含 `latest` 字段），按 SemVer **降序**排列 |

### 4.4 UploadSessionStatus（上传会话状态）

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `upload_id` | string | 上传会话 ID |
| `name` | string | 目标包名 |
| `version` | string | 目标版本号 |
| `chunk_count` | int | 约定分片总数 |
| `received_chunks` | int | 已落盘分片数量（按存在的分片文件计数，不保证连续） |
| `max_chunk_chars` | int | 单片 Base64 文本上限，固定为 `16384` |

## 5. 接口明细

### 5.1 健康检查

```http
GET /health
```

成功响应 `200`：

```json
{
  "status": "ok",
  "service": "tailor-server",
  "version": "0.1.0",
  "packages": 3,
  "uptime_ms": 123456
}
```

| 字段 | 说明 |
| --- | --- |
| `status` | 固定为 `"ok"` |
| `service` | 固定为 `"tailor-server"` |
| `version` | 服务版本号 |
| `packages` | 当前包数量（读取包索引计数） |
| `uptime_ms` | 进程启动以来的单调毫秒数（非墙钟时间） |

其他方法返回 `405`，`Allow: GET`。

### 5.2 包列表 / 搜索

```http
GET /api/v1/packages?q=<关键词>
```

| 查询参数 | 必填 | 说明 |
| --- | --- | --- |
| `q` | 否 | 关键字：对**包名**与**包描述**做 ASCII 忽略大小写的子串匹配；缺省或 trim 后为空时返回全部包；结果无分页 |

成功响应 `200`：

```json
{
  "total": 2,
  "packages": [
    {
      "name": "tess.thread",
      "description": "Tess.Thread",
      "latest": "0.1.0",
      "version_count": 1
    },
    {
      "name": "tess.zip",
      "description": "ZIP archive helpers",
      "latest": "0.1.1",
      "version_count": 2
    }
  ]
}
```

- 列表顺序与包索引一致（按包名字节序升序）。
- 索引或包元数据损坏时返回 `500 internal_error`。
- 其他方法返回 `405`，`Allow: GET`。

### 5.3 包详情

```http
GET /api/v1/packages/{name}
```

成功响应 `200`：

```json
{
  "name": "tess.thread",
  "description": "Tess.Thread",
  "latest": "0.1.0",
  "version_count": 2,
  "versions": [
    {
      "name": "tess.thread",
      "version": "0.1.1",
      "filename": "tess.thread.0.1.1.tlb",
      "alias": "tess_thread",
      "target": "x86_64-pc-windows-msvc",
      "entry": "tess_thread_init",
      "abi_version": 1,
      "size": 10240,
      "crc32": "1a2b3c4d",
      "files_count": 4,
      "latest": true
    },
    {
      "name": "tess.thread",
      "version": "0.1.0",
      "filename": "tess.thread.0.1.0.tlb",
      "alias": "tess_thread",
      "target": "x86_64-pc-windows-msvc",
      "entry": "tess_thread_init",
      "abi_version": 1,
      "size": 9216,
      "crc32": "5e6f7a8b",
      "files_count": 4,
      "latest": false
    }
  ]
}
```

错误场景：

- 包名非法：`400 invalid_name`
- 包不存在：`404 not_found`
- 其他方法：`405 method_not_allowed`，`Allow: GET`

### 5.4 版本元数据

```http
GET /api/v1/packages/{name}/versions/{version}
```

- `{version}` 既可以是具体 SemVer 版本号，也可以是别名 `latest`。
- `latest` 解析为包内**最高 SemVer 版本**（预发布版本按 SemVer 优先级参与比较；build 元数据不参与优先级）。
- 路径中的 `{name}`、`{version}` 支持百分号编码（含 `+` 的 version 建议编码为 `%2B`）。

成功响应 `200`：返回单个 `VersionMeta` 对象（字段见 4.1，含 `latest` 字段）。

```json
{
  "name": "tess.thread",
  "version": "0.1.0",
  "filename": "tess.thread.0.1.0.tlb",
  "alias": "tess_thread",
  "target": "x86_64-pc-windows-msvc",
  "entry": "tess_thread_init",
  "abi_version": 1,
  "size": 9216,
  "crc32": "5e6f7a8b",
  "files_count": 4,
  "latest": true
}
```

错误场景：

- 包名/版本合法性错误：`400 invalid_name` / `400 invalid_version`
- 包不存在、包无版本或版本不存在：`404 not_found`
- 其他方法：`405 method_not_allowed`，`Allow: GET, DELETE`

### 5.5 下载版本文件

```http
GET /api/v1/packages/{name}/versions/{version}/download
```

`{version}` 同样支持 `latest`。

#### 原始字节模式（默认 / `encoding=raw`）

不带 `encoding` 或 `encoding=raw` 时，直接返回 `.tlb` 原始字节：

```http
HTTP/1.1 200 OK
Content-Type: application/octet-stream
Content-Disposition: attachment; filename="tess.thread.0.1.0.tlb"
X-Checksum-CRC32: 5e6f7a8b
Content-Length: 9216
Connection: close

<二进制 .tlb 内容>
```

- 可通过 `X-Checksum-CRC32`（或元数据中的 `crc32`）校验完整性。
- 原始模式**不支持** `offset`/`limit`，带了返回 `400 invalid_argument`。

#### Base64 JSON 模式（`encoding=base64`）

```http
GET /api/v1/packages/{name}/versions/{version}/download?encoding=base64&offset=<字节偏移>&limit=<字节数>
```

| 查询参数 | 必填 | 说明 |
| --- | --- | --- |
| `encoding` | 否 | `raw`（默认）或 `base64`；大小写敏感，其他值返回 `400 invalid_argument` |
| `offset` | 否 | 仅 `encoding=base64` 可用；原始字节起始偏移，整数，范围 `0..size`（含 `size`），默认 `0` |
| `limit` | 否 | 仅 `encoding=base64` 可用；本次读取的原始字节数，必须为正整数，默认 `size - offset`（因此 `offset=size` 时需显式提供正整数 `limit`）；超出末尾自动截断 |

成功响应 `200`：

```json
{
  "name": "tess.thread",
  "version": "0.1.0",
  "filename": "tess.thread.0.1.0.tlb",
  "size": 9216,
  "crc32": "5e6f7a8b",
  "encoding": "base64",
  "offset": 0,
  "count": 9216,
  "total": 9216,
  "data": "UEsDBBQAAAAIA..."
}
```

| 字段 | 说明 |
| --- | --- |
| `name` / `version` / `filename` | 版本标识与文件名 |
| `size` | 文件总字节数 |
| `crc32` | 整文件 CRC-32（8 位小写十六进制） |
| `encoding` | 固定为 `"base64"` |
| `offset` | 本页起始原始字节偏移 |
| `count` | 本页 `data` 解码后的**原始字节数**（`min(limit, size - offset)`；显式传入 `offset=size` 与正整数 `limit` 时为 0，`data` 为空串） |
| `total` | 文件总字节数（与 `size` 相同） |
| `data` | 本页原始字节 `[offset, offset + count)` 的标准 Base64 文本 |

分页读取方式：令 `offset` 从 `0` 开始，每次递增 `limit`，直到 `offset >= size`。

> **Tess 客户端请使用 `encoding=base64&limit=12288` 分页下载**：`tess_http` 客户端会按 UTF-8 解码响应，`tess_json` 解析大 JSON 文档为二次复杂度；`limit=12288` 保证单页 Base64 文本 ≤ 16384 字符。curl / Python 等通用客户端也可直接使用原始字节模式。

错误场景：

- `encoding` 不是 `raw`/`base64`/空：`400 invalid_argument`
- `offset`/`limit` 非整数、`offset` 超范围、`limit <= 0`（含 `offset=size` 且未传 `limit`）：`400 invalid_argument`
- 原始模式携带 `offset`/`limit`：`400 invalid_argument`
- 包/版本不存在或版本文件缺失：`404 not_found`
- 包名/版本非法：`400 invalid_name` / `400 invalid_version`

### 5.6 创建上传会话

```http
POST /api/v1/packages/{name}/versions/{version}/uploads
Authorization: Bearer <token>          # 配置了写 Token 时必填
Content-Type: application/json
```

请求体：

```json
{
  "chunk_count": 1,
  "description": "Tess.Thread"
}
```

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `chunk_count` | int | 是 | 分片总数，范围 `1..4096`；建议按 `ceil(size / 12288)` 计算 |
| `description` | string | 否 | 包描述，UTF-8 解码后不超过 2000 **字节**；发布完成时非空则更新包描述，空或省略时保留原包描述（新包则为空串） |

成功响应 `201`：

```json
{
  "upload_id": "u123456789-1",
  "name": "tess.thread",
  "version": "0.1.0",
  "chunk_count": 1,
  "max_chunk_chars": 16384
}
```

- `upload_id` 由服务端生成（格式 `u<单调毫秒>-<尝试序号>`，符合 `[a-z0-9][a-z0-9-]{0,63}`），用于后续分片、状态、完成与中止接口。
- 创建前会检查 `name@version` 是否已存在，已存在返回 `409 version_exists`。
- `description` 不支持修改已发布版本的描述；包描述为包级字段。

错误场景：

- `401 unauthorized`
- `400 invalid_name` / `400 invalid_version`
- `409 version_exists`
- `400 invalid_json`（请求体不是合法 JSON）
- `400 invalid_payload`（非 JSON 对象、缺字段、类型错误、`chunk_count` 越界、`description` 超长、chunked 编码非法）
- 其他方法：`405 method_not_allowed`，`Allow: POST`

### 5.7 查询上传会话状态

```http
GET /api/v1/uploads/{upload_id}
```

无需鉴权。成功响应 `200`：

```json
{
  "upload_id": "u123456789-1",
  "name": "tess.thread",
  "version": "0.1.0",
  "chunk_count": 4,
  "received_chunks": 2,
  "max_chunk_chars": 16384
}
```

- `received_chunks` 为当前已落盘的分片**数量**（即使分片不连续也按数量统计）。
- 错误：`400 invalid_upload_id`、`404 not_found`（会话不存在）。
- 其他方法：`405 method_not_allowed`，`Allow: GET, DELETE`。

### 5.8 上传分片

```http
PUT /api/v1/uploads/{upload_id}/chunks/{index}
Authorization: Bearer <token>          # 配置了写 Token 时必填
Content-Type: text/plain
```

- `{index}`：分片序号，从 `0` 开始；必须是无前导零的十进制整数（`0` 或 `[1-9][0-9]*`，最多 6 位），且满足 `0 <= index < chunk_count`。
- 请求体：**纯 Base64 文本**（不是 JSON，不要加引号）；允许空格、制表符、CR、LF 空白；填充须规范（`=` 最多 2 个且位于末尾）；去除空白后长度须为 4 的倍数。
- 分片内容解码后为原始 `.tlb` 字节片段；单片解码后上限 `12288` 字节（对应 Base64 文本 ≤ `16384` 字符），空分片返回 `400 invalid_payload`。
- 同一 `index` 可重复上传，后一次覆盖前一次；建议分片大小固定为 `12288` 原始字节，最后一片按剩余长度截断。

成功响应 `200`：

```json
{
  "upload_id": "u123456789-1",
  "index": 0,
  "size": 12288
}
```

`size` 为本片解码后的原始字节数。

错误场景：

- `401 unauthorized`（鉴权先于参数校验）
- `400 invalid_upload_id`
- `400 invalid_chunk_index`（格式非法或越界）
- `404 not_found`（会话不存在）
- `400 invalid_payload`（chunked 编码非法或分片为空）
- `400 invalid_base64`（Base64 非法）
- `413 payload_too_large`（单片解码后超过 12288 字节）
- 其他方法：`405 method_not_allowed`，`Allow: PUT`

### 5.9 完成上传

```http
PUT /api/v1/uploads/{upload_id}/complete
Authorization: Bearer <token>          # 配置了写 Token 时必填
```

- 无需请求体（可发送空体 `Content-Length: 0`）。
- 服务端按 `0..chunk_count-1` 顺序读取并合并分片，校验 `.tlb` 归档后入库。

成功响应 `201`：返回新版本的 `VersionMeta`（字段见 4.1，含 `latest` 字段；该响应中 `latest` 恒为 `true`，真实最新版本以查询接口按最高 SemVer 计算的结果为准）。

```json
{
  "name": "tess.thread",
  "version": "0.1.0",
  "filename": "tess.thread.0.1.0.tlb",
  "alias": "tess_thread",
  "target": "x86_64-pc-windows-msvc",
  "entry": "tess_thread_init",
  "abi_version": 1,
  "size": 9216,
  "crc32": "5e6f7a8b",
  "files_count": 4,
  "latest": true
}
```

**会话清理规则**：

| 结果 | 会话是否保留 |
| --- | --- |
| 成功完成（201） | 清理 |
| `400 incomplete_upload`（存在缺片） | **保留**，补传缺失分片后可再次调用 complete |
| `409 version_exists` | **保留**（可中止或删除后重试） |
| `400 invalid_tlb`、`413 payload_too_large`、`400 invalid_payload`（合并后为空） | 清理（需重新创建上传会话） |
| 写文件/保存元数据等 `500 internal_error` | 多数情况下清理，但不要依赖 |

错误场景：

- `401 unauthorized`
- `400 invalid_upload_id`
- `404 not_found`（会话不存在）
- `409 version_exists`
- `400 incomplete_upload`（`message` 形如 `upload is incomplete: missing chunk N`）
- `413 payload_too_large`（合并后超过 16 MiB）
- `400 invalid_tlb`（非 ZIP、缺少 `tlb.json`/`plugin.mb`、`tlb.json` 字段不合法）
- `400 invalid_payload`（合并后内容为空）
- 其他方法：`405 method_not_allowed`，`Allow: PUT`

`.tlb` 校验要求（合并后 ZIP 归档）：

1. 合法 ZIP 归档（支持 STORED 与 DEFLATE 压缩）。
2. 根目录存在 `tlb.json` 与 `plugin.mb` 两个条目。
3. `tlb.json` 为 JSON 对象，且：
   - `schema` 为字符串 `"tess-tlb/1"`；
   - `alias`、`target`、`entry` 为非空字符串；
   - `abiVersion` 为整数；
   - `files` 为非空数组（其元素个数记录为 `files_count`）。

服务端不校验 `plugin.mb` 或 `.tessabi.json` 的内容与哈希一致性。

### 5.10 中止上传会话

```http
DELETE /api/v1/uploads/{upload_id}
Authorization: Bearer <token>          # 配置了写 Token 时必填
```

删除会话的分片文件与 `session.json`。成功响应 `200`：

```json
{
  "upload_id": "u123456789-1",
  "aborted": true
}
```

错误：`401 unauthorized`、`400 invalid_upload_id`、`404 not_found`（会话不存在或已中止）。
其他方法：`405 method_not_allowed`，`Allow: GET, DELETE`。

### 5.11 删除版本

```http
DELETE /api/v1/packages/{name}/versions/{version}
Authorization: Bearer <token>          # 配置了写 Token 时必填
```

- `{version}` 必须是具体 SemVer 版本号；`latest` 不允许（返回 `400 invalid_version`）。
- 删除版本文件与版本目录；若删除后该包无剩余版本，同时移除 `package.json`、包目录与包索引中的包名。

成功响应 `200`：

```json
{
  "name": "tess.thread",
  "version": "0.1.0",
  "deleted": true,
  "remaining_versions": 0
}
```

错误场景：

- `401 unauthorized`
- `400 invalid_name` / `400 invalid_version`（含使用 `latest`）
- `404 not_found`（包或版本不存在）
- 其他方法：`405 method_not_allowed`，`Allow: GET, DELETE`

### 5.12 通用路由行为

- 不存在的端点：`404 not_found`，`message` 形如 `no such endpoint: <METHOD> <PATH>`。
- 路径存在但方法不匹配：`405 method_not_allowed`，响应头带 `Allow`（如 `GET`、`GET, DELETE`、`POST`、`PUT`）。
- 路径格式非法（非法 `%` 转义、空段）：`400 invalid_path`。
- 请求行无法解析或请求超过缓冲上限：`400 invalid_request`。

## 6. 分片上传完整流程

上传计算与步骤：

1. 计算分片：每片原始字节 `<= 12288`（Base64 文本 `<= 16384` 字符），`chunk_count = ceil(size / 12288)`，且 `1 <= chunk_count <= 4096`、总大小 `<= 16 MiB`。
2. `POST /api/v1/packages/{name}/versions/{version}/uploads` 创建会话，记录 `upload_id`。
3. 对每个分片执行 `PUT /api/v1/uploads/{upload_id}/chunks/{index}`，请求体为对应字节片段的标准 Base64 文本；失败可重试，同片重复上传会覆盖。
4. 可选 `GET /api/v1/uploads/{upload_id}` 查看已收到分片数。
5. `PUT /api/v1/uploads/{upload_id}/complete` 合并并校验入库；若返回 `400 incomplete_upload` 则补传缺失分片后重试 complete；若不再继续可调用 `DELETE /api/v1/uploads/{upload_id}` 中止。

### 6.1 Python 完整示例

```python
import base64
import json
import urllib.error
import urllib.request

BASE = "http://127.0.0.1:8080"
TOKEN = "secret"  # 服务端未配置 Token 时可为空串
CHUNK = 12288


def call(method, path, body=None, headers=None):
    h = dict(headers or {})
    if TOKEN:
        h["Authorization"] = "Bearer " + TOKEN
    raw = None
    if isinstance(body, (dict, list)):
        raw = json.dumps(body).encode("utf-8")
        h["Content-Type"] = "application/json"
    elif isinstance(body, str):
        raw = body.encode("utf-8")
    req = urllib.request.Request(BASE + path, data=raw, method=method, headers=h)
    try:
        with urllib.request.urlopen(req) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def publish(name, version, file_path, description=""):
    with open(file_path, "rb") as f:
        data = f.read()

    chunk_count = (len(data) + CHUNK - 1) // CHUNK
    payload = {"chunk_count": chunk_count}
    if description:
        payload["description"] = description
    status, body = call(
        "POST", f"/api/v1/packages/{name}/versions/{version}/uploads", payload
    )
    if status != 201:
        raise RuntimeError(f"create upload failed: {status} {body.decode()}")
    upload_id = json.loads(body)["upload_id"]

    for i in range(chunk_count):
        part = data[i * CHUNK:(i + 1) * CHUNK]
        b64 = base64.b64encode(part).decode("ascii")
        status, body = call(
            "PUT", f"/api/v1/uploads/{upload_id}/chunks/{i}", b64
        )
        if status != 200:
            call("DELETE", f"/api/v1/uploads/{upload_id}")
            raise RuntimeError(f"chunk {i} failed: {status} {body.decode()}")

    status, body = call("PUT", f"/api/v1/uploads/{upload_id}/complete", "")
    if status != 201:
        raise RuntimeError(f"complete failed: {status} {body.decode()}")
    return json.loads(body)


if __name__ == "__main__":
    meta = publish("tess.thread", "0.1.0", "libs/tess.thread.0.1.0.tlb", "Tess.Thread")
    print(json.dumps(meta, ensure_ascii=False, indent=2))
```

### 6.2 curl 分步示例（假设只有 1 片）

```bash
BASE=http://127.0.0.1:8080
TOKEN=secret

# 1. 创建上传会话
curl -sS -X POST -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"chunk_count":1,"description":"Tess.Thread"}' \
  "$BASE/api/v1/packages/tess.thread/versions/0.1.0/uploads"

# 2. 上传第 0 片（先自行生成 data.b64）
curl -sS -X PUT -H "Authorization: Bearer $TOKEN" \
  --data-binary @data.b64 \
  "$BASE/api/v1/uploads/u123456789-1/chunks/0"

# 3. 完成上传
curl -sS -X PUT -H "Authorization: Bearer $TOKEN" \
  "$BASE/api/v1/uploads/u123456789-1/complete"
```

## 7. 查询与下载示例

```bash
BASE=http://127.0.0.1:8080

# 健康检查
curl -sS "$BASE/health"

# 关键字搜索
curl -sS "$BASE/api/v1/packages?q=thread"

# 包详情 / 版本元数据（支持 latest）
curl -sS "$BASE/api/v1/packages/tess.thread"
curl -sS "$BASE/api/v1/packages/tess.thread/versions/latest"

# 原始字节下载
curl -sS -o tess.thread.0.1.0.tlb \
  "$BASE/api/v1/packages/tess.thread/versions/0.1.0/download"

# Base64 分页下载（Tess 客户端推荐：offset 每次递增 limit）
curl -sS "$BASE/api/v1/packages/tess.thread/versions/0.1.0/download?encoding=base64&offset=0&limit=12288"

# 删除版本
curl -sS -X DELETE -H "Authorization: Bearer secret" \
  "$BASE/api/v1/packages/tess.thread/versions/0.1.0"
```

Python 分页下载并校验 CRC-32：

```python
import base64
import json
import urllib.request
import zlib

BASE = "http://127.0.0.1:8080"


def download(name, version):
    buf = bytearray()
    offset = 0
    while True:
        url = (f"{BASE}/api/v1/packages/{name}/versions/{version}/download"
               f"?encoding=base64&offset={offset}&limit=12288")
        with urllib.request.urlopen(url) as r:
            page = json.loads(r.read())
        buf.extend(base64.b64decode(page["data"]))
        offset += page["count"]
        if offset >= page["total"]:
            break
    if format(zlib.crc32(bytes(buf)) & 0xFFFFFFFF, "08x") != page["crc32"]:
        raise RuntimeError("crc32 mismatch")
    return bytes(buf)
```

## 8. 校验规则与限制汇总

### 8.1 命名与版本规则

| 对象 | 规则 |
| --- | --- |
| 包名 `{name}` | 1..64 字节；首字符为 `[a-z0-9]`，其余字符为 `[a-z0-9._-]`（即 `[a-z0-9][a-z0-9._-]{0,63}`） |
| 版本 `{version}` | 1..64 字节；严格 SemVer 2.0.0：`MAJOR.MINOR.PATCH[-PRERELEASE][+BUILD]`；三段核心数字标识符不允许前导零（`0` 除外）、每段最多 18 位；预发布标识符由 `[0-9A-Za-z-]+` 以 `.` 分隔，纯数字标识符不允许前导零且最多 18 位；build 标识符由 `[0-9A-Za-z-]+` 以 `.` 分隔，允许前导零 |
| `latest` | 取包内最高 SemVer 版本（预发布版本参与比较，build 元数据被忽略）；仅查询/下载接口支持，删除接口拒绝 `latest` |
| 上传 ID `{upload_id}` | `[a-z0-9][a-z0-9-]{0,63}`；实际由服务端生成，形如 `u<单调毫秒>-<尝试序号>` |
| 分片序号 `{index}` | 十进制数字，最多 6 位，无前导零（`0` 除外），范围 `0..chunk_count-1` |

### 8.2 大小与数量限制

| 限制项 | 上限 | 超限错误 |
| --- | --- | --- |
| 单个 HTTP 请求（请求行 + 请求头 + 请求体） | 64 KiB（65536 字节） | `400 invalid_request` |
| 单个分片 Base64 文本 | 16384 字符（去掉空白后） | 解码后超过 12288 字节时报 `413 payload_too_large` |
| 单个分片解码后原始字节 | 12288 字节 | `413 payload_too_large` |
| `chunk_count` | 1..4096 | `400 invalid_payload` |
| 合并后 `.tlb` 总大小 | 16 MiB（16777216 字节） | `413 payload_too_large` |
| `description` | 2000 字节（UTF-8 解码后） | `400 invalid_payload` |
| Base64 解码后分片 | 不可为空 | `400 invalid_payload` |

### 8.3 包与版本语义

- 版本不可变：已存在的 `name@version` 不允许重复发布（创建会话与完成上传时都会检查）。
- 同一包可包含多个版本；包描述为包级字段，发布时 `description` 非空会更新包描述，空则保留原描述。
- 删除最后一个版本后，包记录、包目录与索引项被一并清理。
- `GET /api/v1/packages` 的 `q` 为 ASCII 忽略大小写子串匹配，中文描述可做字节子串匹配但不做大小写转换。

## 9. 对接注意事项

- **Tess 客户端下载**：请使用 `?encoding=base64&limit=12288` 分页下载并拼接（每页 Base64 ≤ 16384 字符），避免 `tess_http` 响应 UTF-8 解码与 `tess_json` 二次复杂度解析导致的大包性能问题；原始字节下载适合 curl / Python 等通用客户端。
- **分组与连接**：每个响应都带 `Connection: close`，客户端不要复用同一连接发送多个请求；服务端单线程串行处理请求，高并发场景请使用多个客户端连接或反代排队。
- **明文传输**：服务仅支持 HTTP/1.1 明文，不提供 TLS；生产部署请置于 HTTPS 反向代理之后。
- **单实例**：同一 `data-dir` 不要同时运行多个服务实例（下载 Base64 编码与校验使用固定临时文件）；请勿并发写同一数据目录。
- **上传会话清理**：正常完成、校验失败或 `DELETE` 中止会清理 `data_dir/tmp/uploads/` 下的会话；客户端中途放弃的会话会残留，需手动清理或重新创建。
- **请求缓冲限制**：分片请求体为 Base64 文本，请保持每片 ≤ 12288 原始字节（16384 Base64 字符）并避免超大请求头，否则可能触发 64 KiB 请求缓冲上限。
- **无墙钟时间戳**：版本元数据不含创建/更新时间；`/health` 的 `uptime_ms` 为单调毫秒，不能作为绝对时间使用。
- **错误处理**：所有非 2xx 响应均为统一 JSON 错误体，请按 `error.code` 分支处理（`error.message` 仅供排查，可能随实现细化）。
- **`.tlb` 校验范围**：只校验 ZIP 结构与 `tlb.json` 必需字段，不校验 `plugin.mb` / `.tessabi.json` 内容一致性；请在打包端自行保证产物完整。
