# 山海 Shanhai

![山海：面向 MoonBit 的 Web 框架](docs/assets/readme-hero.svg)

**面向 [MoonBit](https://www.moonbitlang.com/) 的 Web 框架：HTTP/1.0 到 HTTP/3、WebSocket、SSE、TLS、SQL、Redis、S3 兼容存储与 HTTP 客户端都在同一个仓库里，MoonBit 依赖只有 `moonbitlang/core`。**

[![version](https://img.shields.io/badge/version-0.4.0-blue)](CHANGELOG.md)
[![license](https://img.shields.io/badge/license-Apache--2.0-green)](LICENSE)
[![targets](https://img.shields.io/badge/targets-native%20%7C%20wasm-lightgrey)](docs/COMPATIBILITY.md)
[![CI](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml/badge.svg)](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml)

[English](README.md) · **简体中文** · [日本語](README.ja.md)

山海是一个用 MoonBit 编写的 native-first Web 框架。路由、中间件、TLS、协议驱动、SQL 与 Redis 客户端、对象存储、可观测性和 HTTP 客户端都在 `lztxwd6666/shanhai-web` 中，标准库之外不引入第三方 MoonBit 包。

代码里有两条一以贯之的原则。线协议编解码是对字节数组的普通函数，同一份解析器同时用于 TCP、TLS、进程内测试和脚本化传输；文档写出的能力尽量可验证——编解码测试断言具体字节，协议行为对照独立实现检查，覆盖率、性能和发布检查都放在 CI 里。

## 一览

| | |
|---|---|
| 语言 | MoonBit（稳定版工具链） |
| MoonBit 依赖 | 仅 `moonbitlang/core` |
| 协议 | HTTP/1.0、HTTP/1.1、HTTP/2（ALPN 与 h2c）、基于 QUIC 的 HTTP/3、WebSocket、SSE |
| 数据与存储 | SQLite、PostgreSQL、MySQL/MariaDB、Redis、LRU/Redis 缓存、本地与 S3 兼容对象存储 |
| Native 目标 | Linux；系统库通过 `dlopen` 加载（OpenSSL、SQLite、`libmariadb`、`libquiche`、zlib） |
| Wasm 包 | `cache`（仅进程内 LRU）、`http`、`http2`、`router`、`util`、`files`、`sse`、`template`、`validation`、`web`、`testkit`、`i18n`、`resource`、`openapi` |
| Wasm-GC | 支持 [`http`、`http2`、`router`、`validation`](docs/COMPATIBILITY.md#platform-support)，不含套接字服务端 |
| 包 | [各包的稳定性承诺](docs/COMPATIBILITY.md#stability-by-package) |
| 测试结果 | [按提交查看 native、Wasm 和真实服务测试结果](#按提交查看测试结果) |
| 分发 | mooncakes.io `lztxwd6666/shanhai-web` · 源码 tag / checkout · Apache-2.0 |

## 核心特点

### 协议栈在仓库内闭环

HTTP/1.0、HTTP/1.1、HTTP/2（HPACK、分帧、流控，支持 ALPN 与明文 h2c）、基于 QUIC 的 HTTP/3、带 `permessage-deflate` 的 WebSocket、SSE。HTTP 之下还有分块编码、HTTP-date 解析、Cookie、multipart、URI 处理、路由、JSON，以及基于 OpenSSL 内存 BIO 的 TLS。底层只有 `moonbitlang/core`。

### 编解码与 I/O 分离

`http`、`router`、`http2`、`ws`、`sse` 都不打开 socket。驱动把字节交给它们，测试也把字节数组交给它们——包括在每个边界切开输入，此时解析器必须回答“还不完整”，而不是猜一个结果。`server.ScriptedTransport` 用内存队列跑真实的 HTTP/1.1 连接循环，TestKit 则不需要监听端口就能请求应用。

### 用独立实现验证协议行为

HTTP/2 对照 curl/nghttp2 与 hyper-h2；WebSocket 对照 Python `websockets`；HTTP/3 用 `aioquic` 验证 `libquiche`；TLS 对照 curl、Node.js 与 OpenSSL；默认客户端对照独立的 Node.js HTTP/2 服务端与代理 fixture。DoS 冒烟测试对运行中的服务端打开缓慢请求头、停滞请求体和空闲连接，确认正常请求仍返回 200、半截请求收到 408、空闲连接被静默关闭。

### 一套类型化数据层，边界写明白

SQLite、PostgreSQL 与 MySQL/MariaDB 共享类型化表声明、CRUD 语义、事务处理器与 schema 代码生成。共享的 `@db.Filter` 构建器用于组合 SELECT/UPDATE/DELETE 谓词，三个后端的类型化表都提供 `list_filter`/`count_filter`/`update_filter`/`delete_filter`。共享查询构建器还支持聚合内条件计数、带过滤的别名 `LEFT JOIN` 以及组合两个投影的 `UNION ALL`。SQLite 另外提供生成的双整数复合主键模型与 savepoint 内的显式提交/回滚决策。MySQL 另外提供类型化绑定、二进制列解码，以及共用渲染器的 live codegen。PostgreSQL 实现 v3 线协议（SCRAM-SHA-256、扩展查询、TLS）。某个后端在 1.x 做不到的事——MySQL 的 `update_get`/`delete_get`/`insert_get_atomic`，或迁移执行 runner——文档写明边界，API 不提供，而不是假装支持。Redis、LRU/Redis 缓存和本地/S3 兼容存储（SigV4、分片上传、预签名 URL）与 SQL 驱动并列。

### 运维与安全内置

服务端带请求头、请求体与空闲超时，限制请求体大小与头部数量/字节数，并为 HTTP/1.x、HTTP/2 `GOAWAY` 和 WebSocket close 1001 提供优雅排空；HTTP/3 在关闭时释放 UDP 端口。可观测性包括 JSON 访问日志、Prometheus 指标、延迟直方图、W3C `traceparent` span，以及指标、链路和有界访问日志的 OTLP/HTTP 导出。中间件覆盖安全响应头（需显式 `security_headers()`）、CORS、gzip、签名会话与服务端会话、CSRF、Bearer 与 HS256 JWT 认证、令牌桶与 Redis 固定窗口限流、i18n。

### 默认客户端支持 HTTP/2 多路复用，一次性 API 保持显式

`Client::send` 上符合条件的已验证 HTTPS 请求按 origin 与信任配置共享一条 HTTP/2 连接：流并发与窗口限制、流控额度、PING、GOAWAY 排空、RST_STREAM、trailer、取消重置、空闲探测与连接池清理。其有界默认形态包括条件 GET/HEAD、范围请求（含强 ETag 的 `If-Range`）、缓冲 `PATCH`/`PUT`、无 body `DELETE`、零字节 `POST` 以及按请求生效的 jar Cookie。`send_h2_upload` 以流控背压流式发送请求体，并能在 producer 挂起时提前返回完整的最终响应；`proxy_auth` 只对代理请求发送 Basic 凭据。`consume_sse` 在冻结的纯 HTTP/1.1 `consume_sse_once` 响应边界之外增加已验证 HTTPS，`consume_sse_batches` 协调调用方确认的有限批次。显式的 `send_https2_once`、`http2_get_once*` 与正向代理 `exchange_once*` 仍由调用方自有。

### WebSocket 与 SSE 提供自持有的客户端路径

冻结的底层 `ws` helper 保持不变。新增的实验性 `ws.ClientSession` 自持一条受信任的明文或已验证 WSS 连接，重组接收分片、发送有界分片的文本/二进制消息、在 Ping/Pong 期间保留待发消息、提供有序子协议协商，并可显式要求无状态 `permessage-deflate`。

读取单个 SSE 响应可用 `consume_sse_once` 或 `consume_sse`；需由调用方确认每一批时，用 `consume_sse_batches`。若要在 HTTP 200 响应正常结束后自动重连同一 URL，请用 [`Client::subscribe_sse`](examples/sse_client/README.md#bounded-automatic-reconnect)。订阅受响应次数和总时限约束，收到 204 即停止，传输失败不重试。

## 快速开始

需要稳定版 MoonBit 工具链；native 目标还需要 C 工具链。各功能依赖的系统库见
[平台与系统库要求](docs/COMPATIBILITY.md)。

```sh
git clone https://github.com/lztxwd6666/shanhai-web.git
cd shanhai-web
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 moon run examples/hello --target native
```

在另一个终端里：

```console
$ curl http://127.0.0.1:8080/
hello, 山海
$ curl http://127.0.0.1:8080/users/42
{"id":"42","greeting":"welcome"}
```

### 创建自己的后端

**最小服务：** 生成一个不依赖 Python 与 SQLite 的独立应用。在同一端口上运行新服务前，先停掉 hello。

```sh
sh scripts/new-project.sh ../my-service my/service
cd ../my-service
moon check . --target native --frozen
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 moon run . --target native
```

**Tasks API：** 需要 SQLite 迁移、校验、分页、JSON 日志和健康探针时，使用
[Tasks 指南](examples/tasks/README.md)。在完整源码 checkout 中，用 Python 3 和系统 SQLite 库生成并运行。同样，先停掉占用 8080 的旧服务：

```sh
python3 scripts/new.py ../my-api
cd ../my-api
moon test cmd/main --target native
TASKS_TOKEN="$(cat .local-token)" SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 \
  moon run cmd/main --target native
```

就绪检查在 `http://127.0.0.1:8080/readyz`。指南里有完整的创建与读取流程。`.local-token` 请保密，部署时换用单独的密钥。

### 在现有项目中使用

从 mooncakes.io 安装已发布模块：

```sh
moon add lztxwd6666/shanhai-web
```

也可以直接在 `moon.mod` 中添加依赖：

```text
import {
  "lztxwd6666/shanhai-web@0.4.0",
}
```

包导入路径为 `lztxwd6666/shanhai-web/...`，例如 `lztxwd6666/shanhai-web/web`。`moon add` 会从注册表选择当前发布版本；上面的显式版本与当前检出对应。

如果基于本地源码 checkout 开发，在 `moon.work` 中同时列出你的应用和 Shanhai 源码 checkout，并保留上面的 `moon.mod` 依赖声明。工作区成员指定本地源码，但不会替你的应用声明依赖。对兄弟目录布局，最小服务生成器写入：

```text
members = [".", "../shanhai-web"]
```

相对成员路径从 workspace 文件所在目录解析。移动目录时请一起移动兄弟目录，或更新 checkout 成员路径。非兄弟目录布局以及包含需转义字符的 checkout 名称，生成器会使用 Moon 的绝对路径成员。导入方式与 native 可执行声明见
[hello 包清单](examples/hello/moon.pkg)。

## 编写服务

[hello 示例](examples/hello/main.mbt)在同一个 app 上注册了一个文本路由和一个 JSON 路由。完整入口如下：

```moonbit
async fn main {
  let app = @web.App::new()
    .try_get("/", _ => @web.Response::text("hello, 山海"))
    .try_get("/users/{id}", req => {
      @web.Response::json({
        "id": req.param("id").unwrap_or(""),
        "greeting": "welcome",
      })
    })
  try {
    let config = @server.Config::from_env(base=@server.Config::new())
    @server.run_with(app, config~)
  } catch {
    err => {
      eprintln("server error: " + err.to_string())
      @env.exit(1)
    }
  }
}
```

路由注册和中间件包装都会返回 app，可以链式调用，也可以保留返回值。处理器接收一个请求，并允许抛出错误；提取器负责读取路径、查询或请求体数据。处理器抛出 `HttpError` 时，`Service::call_or_error` 会把它转换成对应的 HTTP 响应。

中间件按层注册，第一个 `wrap` 位于最外层：

```moonbit
app
.wrap(@mw.security_headers())
.wrap(@mw.logger())
.wrap(@mw.cors(config=@mw.CorsConfig::permissive()))
.wrap(@mw.compress())
.wrap(@observe.metrics(registry))
```

这里的 `@mw` 是 `lztxwd6666/shanhai-web/middleware`，`registry` 是一个 `@observe.Registry`。中间件清单、提取器和错误映射见
[web/README.mbt.md](web/README.mbt.md)、[docs/EXTRACTORS.md](docs/EXTRACTORS.md) 与
[docs/PROTOCOL.md](docs/PROTOCOL.md)。

![请求流程：协议驱动、路由匹配、中间件与处理器、响应](docs/assets/readme-request-flow.svg)

协议处理在 [server](server/README.mbt.md)，应用分发在
[`web`](web/README.mbt.md)。分层边界与请求生命周期见
[架构指南](docs/ARCHITECTURE.md)。

## 能力地图

| 领域 | 提供的能力 | 从这里读起 |
|---|---|---|
| 路由 | 静态、`{param}`、`{path:*}` 以及闭类约束 `{id:\d+}` / `{name:\w+}`；静态优先的确定性优先级；405 + `Allow`；自动 OPTIONS；命名路由与反向 URL；可选的末尾斜杠重定向；精确 host 虚拟主机 | [Router](router/README.mbt.md) · [Web API](web/README.mbt.md) · [规范路径](docs/ROUTING-CANONICALIZATION.md) |
| 请求与校验 | 处理器 `async (Request) -> Response`（可抛出错误）；路径/查询/表单/multipart/JSON 提取器；带版本化 422 信封的共享 JSON 与 URL 编码表单校验契约（含 closed 对象与根规则）；显式的 OpenAPI 3.0.3 命名路由元数据，支持 schema components、media、响应头、响应链接与路由覆盖审计 | [Extractors](docs/EXTRACTORS.md) · [Validation](validation/README.mbt.md) · [OpenAPI](openapi/README.mbt.md) |
| 中间件 | 安全响应头、访问日志（文本/JSON/OTLP）、CORS、gzip、签名会话与服务端会话、CSRF、Bearer 与 HS256 JWT 认证、策略组合、令牌桶与 Redis 固定窗口限流、i18n、请求 ID、指标、链路追踪、ETag 重验证 | [Middleware](middleware/README.mbt.md) · [认证](docs/AUTHENTICATION.md) |
| 文件、模板、i18n | 带 ETag、条件请求与范围请求的静态文件，超过 1 MiB 自动流式发送，目录穿越防护；编译进二进制的资源包；转义安全的编程式模板；BCP 47 语言协商 | [Files](files/README.mbt.md) · [Resource](resource/README.mbt.md) · [Template](template/README.mbt.md) · [i18n](i18n/README.mbt.md) |
| 数据与存储 | SQLite、PostgreSQL、MySQL/MariaDB 的类型化表、共享过滤、条件聚合、带过滤的别名 join、`UNION ALL` 组合、SQLite 复合主键模型、只读视图解码器、savepoint 决策、事务、schema 代码生成与迁移工具（SQLite/PostgreSQL 有执行 runner，三后端均可只读 preview）；Redis RESP；LRU/Redis 缓存；本地与 S3 兼容存储 | [数据库指南](docs/DATABASE.md) · [Storage](storage/README.mbt.md) |
| 可观测性 | Prometheus 文本指标、延迟直方图、结构化日志、W3C traceparent span、指标、链路与有界访问日志的 OTLP/HTTP 导出 | [Observability](observe/README.mbt.md) · [性能](docs/PERFORMANCE.md) |
| 客户端 | 连接池 HTTP/1.1；多路复用的已验证 HTTPS/2；有界条件请求、范围请求及各方法请求；流式上传；Basic 代理认证；单响应与有限批次 SSE；WebSocket 底层原语与实验性自持有会话 | [HTTP 客户端](client/README.mbt.md) · [客户端边界](docs/COMPATIBILITY.md#client-transport-boundaries) |
| 运维 | 超时、按路由的请求体上限、请求头与消息大小限制、优雅关闭、`SO_REUSEPORT` 多进程、环境变量配置、TLS 证书热重载 | [Server](server/README.mbt.md) · [生产就绪清单](docs/PRODUCTION-READINESS.md) |

## 测试

路由、中间件与响应可以用 [TestKit](docs/TESTING.md) 在进程内测试：

```moonbit
async test "a new widget returns JSON" {
  let app = @web.App::new().post("/widgets", req => {
    let count : Int32 = req.json()
    @web.Response::json(count + 1).status(201)
  })
  let response = @testkit.TestRequest::new(@http.Post, "/widgets")
    .with_json(@json.parse("4"))
    .send(app)
  assert_eq(response.status(), 201)
  assert_eq(response.header("content-type"), Some("application/json"))
  assert_eq(response.json(), @json.parse("5"))
}
```

按 [docs/TESTING.md](docs/TESTING.md) 建好测试包后，运行
`moon test widget_tests --target native --deny-warn`。线协议层使用
`server.ScriptedTransport` 从脚本化字节驱动真实的连接循环；协议与外部提供方则对照真实对端检查。

仓库门禁：

```sh
moon fmt --check
moon check --target native --deny-warn
moon check --target wasm --deny-warn
moon test --target native
moon test --target native --release
moon test --target wasm
python3 scripts/load/tasks_smoke.py
```

除单元测试外，CI 还运行独立实现互操作（curl、hyper-h2、Python `websockets`、aioquic、Node HTTP/2 与代理 fixture）、字节级编解码与截断测试、确定性解析器 fuzz 测试、DoS 冒烟测试、[绝对覆盖率下限](scripts/ci/coverage-absolute.txt)与[逐包回归基线](scripts/ci/coverage-baseline.txt)、基于相对倍率的性能门禁、发布 dry-run 与契约门禁。

### 按提交查看测试结果

运行 `git rev-parse --short HEAD` 查看当前提交号，打开对应的 [CI 运行记录](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml)。
在 `check (ubuntu-latest)` 作业里，`Tests (debug)` 和 `Tests (wasm)` 的日志分别给出 native 和 Wasm 测试数。
真实数据库测试看同一次运行中的 `database drivers (live)`；跳过或取消的作业不算通过。

## 示例

| 示例 | 展示内容 |
|---|---|
| [Hello](examples/hello) | 文本、JSON 与路径参数 |
| [Tasks](examples/tasks/README.md) | 生成的 JSON CRUD 后端，带 SQLite 与健康检查 |
| [Demo notes](examples/demo-notes/README.md) | 会话登录、HTML 列表、JSON 详情与路由组 |
| [Catalog view](examples/catalog_view) | 服务端渲染的目录搜索、对比表单、尾斜杠重定向与条件 HTML/文本预览 |
| [Middleware](examples/middleware) | 日志、CORS、压缩、会话、指标与 ETag 重验证 |
| [WebSocket](examples/websocket) · [WS client probe](examples/ws_client_probe) | 带 `permessage-deflate` 的回显服务器；WS/WSS 上的底层客户端 helper 与 `ClientSession`，含子协议和压缩 |
| [SSE client](examples/sse_client) | 纯 HTTP 与已验证 HTTPS 上的单响应 SSE，以及调用方确认的有限批次 |
| [HTTPS](examples/https) · [Virtual hosts](examples/vhost) | 使用 PEM 文件的 TLS；按域名选择证书与路由组 |
| [HTTP/2](examples/h2) · [HTTP/3](examples/h3) · [ALPN client](examples/alpn_client) | 明文 HTTP/2、基于 QUIC 的 HTTP/3，以及默认客户端的 HTTPS GET/POST |
| [MySQL table](examples/mysql_table) · [MySQL bytes](examples/mysql_bytes) · [MySQL transactions](examples/mysql_transaction) | 面向 MySQL/MariaDB 的类型化 CRUD、二进制列解码与请求事务 |
| [SQLite reports](examples/sqlite_job_counts) | 条件计数、带过滤的别名 `LEFT JOIN`、`UNION ALL` 报表与事务化库存写入 |
| [SQLite migrations](examples/sqlite_migrations) · [SQLite model](examples/sqlite_model) | 迁移预览/回退与生成的类型化模型 |
| [Storage](examples/storage) | 通过 `Storage` trait 访问对象存储，含有界 multipart 预览 |
| [Resource demo](examples/resource_demo) | 编译进二进制的资源 |
| [OTLP access logs](examples/otlp_access_logs) | 导出带匹配 server span 的有界访问日志批次 |
| [OpenAPI fixture](examples/openapi_fixture) | 命名路由 OpenAPI 文档、实时校验、multipart 上传与集合工作流 |

## 运行与部署

服务端运行在 **native** 目标上。包括 `http`、`router`、`web`、`testkit` 在内的部分库也支持
**Wasm**，但不包含 socket 服务端。选择平台前请先看[兼容性矩阵](docs/COMPATIBILITY.md)。

| 传输 | 延伸阅读 |
|---|---|
| HTTP/1.x | [Server 与配置](server/README.mbt.md) |
| HTTP/2（TLS 或明文 h2c） | [HTTP/2](http2/README.mbt.md) · [TLS](server/tls/README.mbt.md) |
| 基于 QUIC 的 HTTP/3 | [QUIC](quic/README.mbt.md)，需要 `libquiche` |
| WebSocket 与 SSE | [WebSocket](ws/README.mbt.md) · [SSE](sse/README.mbt.md) |

在生成的应用中执行 `moon build . --target native --release`。最小服务 `my/service` 的 release 产物位于
`./_build/native/release/build/my/service/service.exe`；具体路径取决于模块名与构建目录。按环境设置监听地址与端口，例如在回环地址上运行这个最小服务：

```sh
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 \
  ./_build/native/release/build/my/service/service.exe
```

TLS、SQLite、MariaDB、QUIC 与 zlib 的本地库在运行时通过 `dlopen` 加载，而不是在构建期链接。受支持的 TLS 提供方是 Linux OpenSSL 3.x，在 Ubuntu 22.04 与 24.04 上验证过。

部署前请阅读[超时与优雅关闭](server/README.mbt.md)、[线协议行为与限制](docs/PROTOCOL.md)以及[生产就绪清单](docs/PRODUCTION-READINESS.md)。HTTP/1.x 默认请求体上限是 2 MiB，可在路由上覆盖。框架不会自动安装安全响应头，需要包装 `security_headers()` 或编写自己的策略。[性能测量](docs/PERFORMANCE.md)记录的是测试负载与环境，不是部署容量承诺。

## 1.x 边界

这些边界是有意为之，并记录在 [COMPATIBILITY.md](docs/COMPATIBILITY.md) 中：

- 分发渠道包括 mooncakes.io 上的 `lztxwd6666/shanhai-web`，以及源码 tag 或 checkout。
- Linux 是唯一受支持的 native 操作系统；部分库包可在 Wasm 上编译与运行，socket 服务端不在其中。
- 路由显式注册。MoonBit 没有用户自定义属性宏；OpenAPI 文档来自显式的命名路由元数据，而不是处理器反射。
- 内置认证到 Basic、Bearer 与 HS256 `jwt_hs256` 为止；JWKS/RS256、OIDC discovery 与 OAuth2 流程交给应用 verifier 或外部网关。
- MySQL 的 `update_get`、`delete_get`、`insert_get_atomic` 与迁移执行 runner 在 1.x 不支持；in-place CLI 迁移、通用 down migration 与零停机 dev runner 是 1.x 非目标。SQLite 支持 preview、freshness 检查与经审阅的 new-copy 演练，包括一次结构化反向重命名或反向删除索引。
- 冻结的 WebSocket 客户端 helper 仍是调用方自有的底层原语；实验性的 `ws.ClientSession` 另外提供自持有的明文/WSS 会话、有界分片、Ping/Pong、子协议协商与无状态 permessage-deflate，但不属于 1.x 稳定性承诺。`consume_sse` 在冻结的纯 HTTP/1.1 `consume_sse_once` 边界之外增加已验证 HTTPS，`consume_sse_batches` 协调调用方确认的有限批次，二者都不自动重连或使用代理。没有 actor 系统、后台任务队列、gRPC/WebTransport、HTTP/3 客户端，也没有 SQL Server/Oracle 驱动。

## 文档与参与贡献

先从[文档索引](docs/README.md)开始，再按任务阅读：

- 构建与测试：[测试](docs/TESTING.md) · [提取器](docs/EXTRACTORS.md) · [数据库](docs/DATABASE.md) · [OpenAPI](openapi/README.mbt.md) · [认证](docs/AUTHENTICATION.md) · [安全矩阵](docs/SECURITY-MATRIX.md)
- 开发与部署：[开发循环](docs/DEVELOPMENT-LOOP.md) · [生产就绪](docs/PRODUCTION-READINESS.md) · [Linux 服务](docs/DEPLOY-LINUX.md) · [容器](docs/DEPLOY-CONTAINER.md) · [发布](docs/RELEASING.md)
- 参考资料：[架构](docs/ARCHITECTURE.md) · [协议细节](docs/PROTOCOL.md) · [兼容性](docs/COMPATIBILITY.md) · [性能](docs/PERFORMANCE.md) · [路线图](docs/ROADMAP.md) · [变更日志](CHANGELOG.md) · [安全策略](SECURITY.md) · [编辑器与智能体技能](skills)

提交改动前先读 [CONTRIBUTING.md](CONTRIBUTING.md) 与 [CONVENTIONS.md](CONVENTIONS.md)。MoonBit 依赖面保持在标准库。应用测试使用 [TestKit](docs/TESTING.md)，线协议和真实后端使用单独的集成测试。

```sh
moon fmt --check
moon check --target native --deny-warn
moon test --target native
```

## 许可证

[Apache-2.0](LICENSE)。
