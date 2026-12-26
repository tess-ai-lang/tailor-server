# Tailor Server 示例工程

独立示例宿主（自带 `tess.toml` 与 `build.ps1`），以 `tess_http` 客户端身份演示 Tailor Server 的 TLB 包管理 API：分片发布、查询、下载（Base64 无损传输）与删除。

## 子命令

| 子命令 | 说明 |
| --- | --- |
| `health [base_url]` | `GET /health` 并打印响应 |
| `list [base_url]` | 列出包 |
| `query <base_url> <name>` | 查看包详情（全部版本元数据） |
| `publish <base_url> <name> <version> <tlb_file> [description]` | 分片上传并完成发布（自动分片、Base64 编码） |
| `download <base_url> <name> <version> <out_file>` | 以 `?encoding=base64` 下载并还原为原始字节写入文件 |
| `delete <base_url> <name> <version>` | 删除版本（需服务端 Token 时从 `TAILOR_TOKEN` 读取） |
| `demo [base_url]` | 一次完成「健康检查 → 发布 → 查询 → 下载逐字节比对 → 删除 → 404 确认」自检，输出 `tailor_server: ok` |

`base_url` 省略时默认 `http://127.0.0.1:8080`。写操作鉴权通过环境变量 `TAILOR_TOKEN` 传递（服务端未配置 Token 时可不设）。

## 目录结构

```text
examples/
  tess.toml                独立示例清单（[plugins.tess_http]/[plugins.tess_json]/[plugins.tess_thread]）
  build.ps1                构建脚本：从仓库 libs/ 复制依赖 .tlb 到 libs/ 后编译
  src/main.tess            单入口示例宿主（子命令 + demo）
  libs/                    依赖 .tlb 副本（build.ps1 自动生成，不纳入 Git）
  dist/                    示例可执行产物（不纳入 Git）
```

## 准备 `.tlb`、构建与运行

示例依赖的 `tess.http.0.1.0.tlb`、`tess.json.0.1.0.tlb`、`tess.thread.0.1.0.tlb` 由 `examples/build.ps1` 自动从仓库根 `libs/` 复制到 `examples/libs/`（无需手动放置）。

```powershell
# 1. 在仓库根构建服务端并启动（监听 8080）
powershell -File build.ps1
dist\tailor_server.exe serve --port 8080 --data-dir output\demo-data

# 2. 另开终端，在仓库根构建并运行示例
powershell -File examples/build.ps1
examples\dist\tailor_server_examples.exe demo http://127.0.0.1:8080
```

`demo` 预期输出（版本号中的末尾数字由 `thread_tick_ms` 生成，每次不同）：

```text
health   : tailor-server 0.1.0
published: tess.thread@0.0.123456 (197845 bytes, crc32 1234abcd)
query    : latest=0.0.123456
download : verified 197845 bytes
delete   : ok (404 after delete)
tailor_server: ok
```

若服务端启用了写 Token：

```powershell
$env:TAILOR_TOKEN = "secret"
dist\tailor_server.exe serve --port 8080 --data-dir output\demo-data --token secret
examples\dist\tailor_server_examples.exe demo http://127.0.0.1:8080
```

## 检查与格式化

```bash
tessc fmt --check examples/src
cd examples && tessc check src/main.tess
```

> 说明：`demo` 会自动定位第一个存在的 `.tlb` 作为上传样本（优先 `libs/tess.thread.0.1.0.tlb`，其次 `examples/libs/tess.thread.0.1.0.tlb`、`libs/tess.json.0.1.0.tlb`），因此在仓库根或 `examples/` 目录下运行均可。示例以 Base64 下载验证逐字节一致性，是因为 `tess_http` 客户端读取响应时会按 UTF-8 解码，无法无损读取原始二进制响应体。
