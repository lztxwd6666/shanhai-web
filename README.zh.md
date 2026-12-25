# 山海 Shanhai

![山海：面向 MoonBit 的 Web 框架，一份仓库涵盖 HTTP/1.0 到 HTTP/3、WebSocket、SSE、TLS、SQL、Redis、S3 兼容存储与 HTTP 客户端](docs/assets/readme-hero.svg)

**面向 [MoonBit](https://www.moonbitlang.com/) 的 Web 框架：HTTP/1.0 到 HTTP/3、WebSocket、SSE、TLS、SQL、Redis、S3 兼容存储与 HTTP 客户端都在同一个仓库里，MoonBit 依赖只有 `moonbitlang/core`。**

[![模块版本](https://img.shields.io/badge/version-0.5.0-blue)](CHANGELOG.md)
[![许可证：Apache 2.0](https://img.shields.io/badge/license-Apache--2.0-green)](LICENSE)
[![目标兼容性](https://img.shields.io/badge/native%20%7C%20selected%20wasm-packages-lightgrey)](docs/COMPATIBILITY.md)
[![CI](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml/badge.svg)](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml)

[English](README.md) · **简体中文** · [日本語](README.ja.md)

山海（Shanhai，意为“山与海”）是一个用 MoonBit 编写的 native-first Web 框架。路由、中间件、协议驱动、类型化数据访问、对象存储与可观测性都在同一个模块里，所以服务只需一个依赖起步，而不必堆叠第三方包。

## 快速开始

在 Linux 上从源码检出目录运行 hello 服务，需要 MoonBit 工具链与 C 编译器。

```sh
git clone https://github.com/lztxwd6666/shanhai-web.git
cd shanhai-web
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 moon run examples/hello --target native --frozen
```

在第二个终端里：

```console
$ curl http://127.0.0.1:8080/
hello, 山海
$ curl http://127.0.0.1:8080/users/42
{"id":"42","greeting":"welcome"}
```

上面的响应来自同一个 `App` 上的两条路由：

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

### 在现有项目中使用

```sh
moon add lztxwd6666/shanhai-web
```

也可以把依赖直接写进 `moon.mod`：

```text
import {
  "lztxwd6666/shanhai-web@0.5.0",
}
```

导入路径为 `lztxwd6666/shanhai-web/...`，例如 `lztxwd6666/shanhai-web/web`。`moon add` 会选择当前发布版本；上面显式写出的版本与当前检出对应。

若基于本地源码 checkout 开发，请在 `moon.work` 中同时列出应用与 Shanhai checkout，并保留上面的 `moon.mod` 依赖——工作区成员只选择本地源码，并不会替应用声明依赖。对于兄弟目录布局，最小服务生成器会写入：

```text
members = [".", "../shanhai-web"]
```

相对成员从 workspace 文件所在目录解析。移动目录时请一并移动兄弟目录，或更新 checkout 成员；统一 Python CLI 写入相对工作区成员路径；旧版 shell 生成器在非兄弟目录布局或名称需要转义时可能使用 Moon 的绝对成员路径。导入方式与 native 可执行声明见 [hello 包清单](examples/hello/moon.pkg)。

### 从生成的后端开始

每个示例均从框架的源码检出目录运行。先停止自己之前启动的 8080 服务，或将 `SHANHAI_PORT` 设置为空闲端口。

**最小服务**（生成与开发时使用 Python，无需 SQLite）：

```sh
python3 scripts/shanhai.py new --starter minimal ../my-service
cd ../my-service
moon test . --target native --frozen
moon run . --target native --frozen -- --check-config
moon run . --target native --frozen
```

访问 `http://127.0.0.1:8080` 的 `/` 和 `/users/7`。配置预检不会绑定端口。前台重新构建/重启与中间件示例见 `new` 输出的 `dev` 命令及[开发指南](docs/DEVELOPMENT-LOOP.md#minimal-http-starter)。不使用 Python 时，可执行旧版 `sh scripts/new-project.sh ../my-service my/service` 生成更简单的服务，直接使用 Moon 命令运行，但不包含统一 CLI 的 TestKit 测试、配置预检或前台运行器。

**Tasks API**（SQLite 迁移、校验、分页、JSON 日志与健康探针）：

```sh
python3 scripts/shanhai.py new ../my-api
cd ../my-api
TASKS_TOKEN="$(cat .local-token)" SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 \
  moon run cmd/main --target native --frozen
```

就绪检查在 `http://127.0.0.1:8080/readyz`；`.local-token` 请保密，部署时换用单独的密钥。[Tasks 指南](examples/tasks/README.md)给出创建与读取流程以及生产说明。

## 请求如何流转

![请求路径：GET /users/42 进入服务端协议驱动，在路由中匹配 /users/{id}，经过可选中间件运行处理器，并返回带 JSON 的 200 OK](docs/assets/readme-request-flow.svg)

在图里，`curl` 发送 `GET /users/42`；服务端解析请求头、读取请求体并写回响应，应用路由到 `/users/{id}`，在处理器外层运行可选中间件，并把错误转换为响应。

处理器接收 `Request`、返回 `Response`，并且可以抛出错误。处理器抛出 `HttpError` 时，`Service::call_or_error` 会把它转换为对应的 HTTP 响应；类型化提取器负责读取路径、查询、表单、multipart 与 JSON 数据。中间件按层注册在处理器外层，第一个 `wrap` 位于最外层。

代码里有两条一以贯之的原则：

- **协议编解码和路由匹配与 I/O 分离。** 纯解析函数处理字节，不打开 socket；驱动（包括实验性的自持有 WebSocket 会话）使用服务端传输层。测试将字节数组在各个边界切开，此时解析器必须报告“还不完整”，而不是给出错误的值。`server.ScriptedTransport` 用内存队列驱动真实的 HTTP/1.1 连接循环；TestKit 不绑定端口也能测试应用。
- **协议行为对照独立实现检查。** HTTP/2 对照 curl/nghttp2 与 hyper-h2；WebSocket 对照 Python `websockets`；HTTP/3 对照 `aioquic` 与 `libquiche`；TLS 对照 curl、Node.js 与 OpenSSL；默认客户端对照 Node.js HTTP/2 服务端与代理 fixture。CI 工作流还定义了字节级截断测试、确定性解析器 fuzz 测试、DoS 冒烟测试，以及覆盖率与性能门禁。

## 能力一览

| 领域 | 提供的能力 | 从这里读起 |
|---|---|---|
| 协议 | HTTP/1.0、HTTP/1.1、HTTP/2（ALPN 与 h2c）、基于 QUIC 的 HTTP/3（包括可选启用的单端口 HTTPS/HTTP/3 服务）、带 `permessage-deflate` 的 WebSocket 与 SSE——均在本仓库内实现。 | [协议细节](docs/PROTOCOL.md) · [Server](server/README.mbt.md) |
| 路由与请求 | 静态段、类型化 `{param}`、`{path:*}` 与约束段；静态优先的优先级；带 `Allow` 的 405；自动 OPTIONS；命名路由与反向 URL；支持单标签通配符的虚拟主机；类型化路径/查询/表单/multipart/JSON 提取器；有界流式表单提取与共享校验；带版本化 422 信封的共享 JSON 与表单校验；显式的命名路由 OpenAPI 3.0.3 元数据。 | [Router](router/README.mbt.md) · [提取器](docs/EXTRACTORS.md) · [校验](validation/README.mbt.md) · [OpenAPI](openapi/README.mbt.md) |
| 中间件与认证 | 可选启用的安全响应头、CORS、gzip、签名会话与服务端会话、CSRF、Basic、Bearer 与 HS256 JWT 认证、策略组合、令牌桶与 Redis 固定窗口限流、请求 ID、指标、链路追踪与 ETag 重验证。 | [中间件](middleware/README.mbt.md) · [认证](docs/AUTHENTICATION.md) |
| 数据与存储 | SQLite、PostgreSQL 与 MySQL/MariaDB 的类型化表、共享过滤、条件聚合、带过滤的别名 join、`UNION ALL` 组合、事务、schema 代码生成与迁移工具（SQLite/PostgreSQL 有执行 runner，三后端均支持只读预览）；Redis RESP；LRU/Redis 缓存；本地与 S3 兼容对象存储，支持 SigV4、分页列举、分片上传与预签名 URL。 | [数据库指南](docs/DATABASE.md) · [存储](storage/README.mbt.md) |
| 文件、模板与 i18n | 带 ETag、条件请求与范围请求的静态文件，超过 1 MiB 自动流式发送并带目录穿越防护；编译进二进制的资源包；支持流式输出的转义安全模板；BCP 47 语言协商。 | [文件](files/README.mbt.md) · [资源](resource/README.mbt.md) · [模板](template/README.mbt.md) · [i18n](i18n/README.mbt.md) |
| 可观测性 | Prometheus 指标、延迟直方图、结构化日志、W3C `traceparent` span，以及指标、链路与有界访问日志的 OTLP/HTTP 导出。 | [可观测性](observe/README.mbt.md) · [性能](docs/PERFORMANCE.md) |
| HTTP 客户端 | 连接池 HTTP/1.1；对符合条件的 `Client::send` 请求使用多路复用的已验证 HTTPS/2；条件、范围、缓冲与流式请求，以及符合条件的 HTTPS 请求的带认证 CONNECT；已知长度（`send_upload`）与未知长度（`send_stream`）上传；可选启用的仅主机 Cookie jar；单响应、自动重连、有限批次与有界同 URL SSE（`subscribe_sse`）；实验性 WebSocket `ClientSession`。 | [HTTP 客户端](client/README.mbt.md) |
| 运维 | 请求头、请求体与空闲超时；按路由的请求体上限；请求头与消息大小限制；优雅关闭与排空；`SO_REUSEPORT` worker；环境变量配置、显式监听器配置文件；TLS 证书热重载；可选启用的单端口 HTTPS/HTTP/3，提供协调排空与证书替换。 | [Server](server/README.mbt.md) · [生产就绪清单](docs/PRODUCTION-READINESS.md) |

## 平台与 1.x 范围

Linux 是唯一受支持的 native 服务平台，各功能所需系统库在运行时通过 `dlopen` 加载：OpenSSL 3.x、SQLite、`libmariadb`、`libquiche` 与 zlib。部分库包也可编译到 Wasm——`cache`（仅进程内 LRU）、`http`、`http2`、`router`、`util`、`db/schema_codegen`、`files`、`sse`、`template`、`validation`、`web`、`testkit`、`i18n`、`resource` 与 `openapi`；其中 `http`、`http2`、`router` 与 `validation` 可在 Wasm-GC 上运行。Wasm 上没有 socket 服务端。[宿主负责网络的 SSE 示例](scripts/wasm_http_host/sse/README.md) 实测了禁用网络的线性 Wasm 客体解码有限 HTTP 响应及处理游标。Shanhai 通过 mooncakes.io 以 `lztxwd6666/shanhai-web` 分发，也可用源码 tag 或 checkout，许可证为 Apache-2.0。

这些边界是有意为之，记录在 [COMPATIBILITY.md](docs/COMPATIBILITY.md) 中：

- Linux OpenSSL 3.x 的支持范围已在 Ubuntu 22.04/24.04 环境验证；HTTP/3 已在托管环境以 libquiche 0.30.1/aioquic 1.9.3 验证。见[原生运行库要求](docs/COMPATIBILITY.md#native-tls-and-quic-providers)。仍需验证实际部署镜像与业务负载；Linux 服务和容器的 Tasks 示例不代表通用容量或运行库认证。
- 路由与 OpenAPI 元数据都是显式的，因为 MoonBit 没有用户自定义属性宏；文档不来自处理器反射。
- 内置认证止于 Basic、Bearer 与 HS256 `jwt_hs256`。JWKS/RS256、OIDC discovery 与 OAuth2 流程交由应用 verifier 或外部网关。
- SQLite 与 MySQL 是同步驱动，会阻塞调用线程；高并发网络数据库 I/O 优先使用异步 PostgreSQL。MySQL 的类型化参数编码和原始字节解码仍使用文本协议，不支持服务端预处理语句或二进制结果协议。
- 1.x 中 MySQL 缺少 `update_get`、`delete_get`、`insert_get_atomic` 与迁移执行 runner。in-place CLI 迁移、通用 down migration 与零停机 dev runner 是非目标；SQLite 支持预览、freshness 检查与经审阅的 new-copy 演练。
- 冻结的 WebSocket helper 仍是调用方自有的底层原语；`ws.ClientSession` 是实验性的，不承诺 1.x 稳定性、自动重连、代理或并发操作。单响应 SSE 不会自动重连；独立的有界订阅不扩展单响应接口的稳定性承诺。
- 没有 actor 系统、后台任务队列、gRPC/WebTransport、HTTP/3 客户端，也没有 SQL Server/Oracle 驱动。

## 示例

[examples](examples) 目录包含可运行的服务与 fixture，各自带有检查。下面列出几个重点示例：

| 示例 | 展示内容 |
|---|---|
| [Hello](examples/hello) | 最初的文本与 JSON 路由，以及路径参数 |
| [Tasks](examples/tasks/README.md) | 生成的 JSON CRUD 后端，带 SQLite、校验、分页、JSON 日志与健康探针 |
| [Demo notes](examples/demo-notes/README.md) | 会话登录、HTML 列表、JSON 详情与路由组 |
| [Catalog view](examples/catalog_view) | 服务端渲染的目录搜索、对比表单、尾斜杠重定向与条件 HTML/纯文本预览 |
| [Middleware](examples/middleware) | 日志、CORS、压缩、会话、指标与 ETag 重验证 |
| [WebSocket](examples/websocket) · [WS client probe](examples/ws_client_probe) | 带 `permessage-deflate` 的回显服务器；WS/WSS 上调用方自有的客户端 helper 与实验性 `ClientSession` |
| [SSE client](examples/sse_client) | HTTP 与已验证 HTTPS 上的单响应 SSE，以及调用方确认的有限批次和有界订阅 |
| [HTTPS](examples/https) · [Virtual hosts](examples/vhost) | 使用 PEM 文件的 TLS；按 host 的证书与路由组 |
| [HTTP/2](examples/h2) · [HTTP/3](examples/h3) · [ALPN client](examples/alpn_client) | 明文 HTTP/2、基于 QUIC 的 HTTP/3，以及默认客户端的 HTTPS GET/POST |
| [MySQL table](examples/mysql_table) · [MySQL bytes](examples/mysql_bytes) · [MySQL transactions](examples/mysql_transaction) | 面向 MySQL/MariaDB 的类型化 CRUD、文本协议下区分原始字节/空 BLOB/NULL，以及请求事务 |
| [SQLite reports](examples/sqlite_job_counts) · [SQLite migrations](examples/sqlite_migrations) · [SQLite model](examples/sqlite_model) | 条件聚合与 join、`UNION ALL` 报表、迁移预览/演练与生成模型 |
| [Storage](examples/storage) · [Resource demo](examples/resource_demo) | `Storage` trait 背后的对象存储；编译进二进制的资源 |
| [OTLP access logs](examples/otlp_access_logs) · [OpenAPI fixture](examples/openapi_fixture) | 带匹配 span 的有界 OTLP 访问日志导出；命名路由 OpenAPI、实时校验与 multipart 上传 |

## 文档与参与贡献

从[文档索引](docs/README.md)开始。

- 构建与测试：[测试](docs/TESTING.md) · [提取器](docs/EXTRACTORS.md) · [数据库](docs/DATABASE.md) · [OpenAPI](openapi/README.mbt.md) · [认证](docs/AUTHENTICATION.md) · [安全矩阵](docs/SECURITY-MATRIX.md)
- 开发与部署：[开发循环](docs/DEVELOPMENT-LOOP.md) · [生产就绪](docs/PRODUCTION-READINESS.md) · [Linux 服务](docs/DEPLOY-LINUX.md) · [容器](docs/DEPLOY-CONTAINER.md) · [发布](docs/RELEASING.md)
- 参考资料：[架构](docs/ARCHITECTURE.md) · [协议细节](docs/PROTOCOL.md) · [兼容性](docs/COMPATIBILITY.md) · [性能](docs/PERFORMANCE.md) · [路线图](docs/ROADMAP.md) · [变更日志](CHANGELOG.md) · [安全策略](SECURITY.md) · [编辑器与智能体技能](skills)

### 按提交查看测试结果

[CI 工作流](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml) 对配置的分支推送和 pull request 定义了 native 与 Wasm 测试、真实数据库测试以及独立客户端检查。要查看某次提交的结果，请打开对应的实际 CI 运行：`Tests (debug)` 与 `Tests (wasm)` 分别给出 native 与 Wasm 的测试总数，`database drivers (live)` 给出真实数据库通过数。未运行、跳过或取消的作业不算通过。

提交改动前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md) 与 [CONVENTIONS.md](CONVENTIONS.md)。应用测试使用 [TestKit](docs/TESTING.md)，线协议或后备服务使用单独的集成测试。MoonBit 依赖面保持在标准库。

## 许可证

[Apache-2.0](LICENSE)。
