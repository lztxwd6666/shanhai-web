# 山海 Shanhai

![山海：面向 MoonBit 的 Web 框架](docs/assets/readme-hero.svg)

**一个面向 [MoonBit](https://www.moonbitlang.com/)、开箱即用的 Web 框架，设计参考 [actix-web](https://actix.rs/)。**

[![version](https://img.shields.io/badge/version-1.1.0-blue)](CHANGELOG.md)
[![license](https://img.shields.io/badge/license-Apache--2.0-green)](LICENSE)
[![targets](https://img.shields.io/badge/targets-native%20%7C%20wasm-lightgrey)](docs/COMPATIBILITY.md)
[![CI](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml/badge.svg)](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml)

[English](README.md) · **简体中文** · [日本語](README.ja.md)

山海是一套用 MoonBit 从零编写的完整 HTTP 技术栈。线协议编解码、路由、中间件
管道、静态文件、WebSocket、Server-Sent Events、会话、TLS、HTTP/2、HTTP/3、
SQL 驱动、Redis、S3 对象存储与指标监控，全部位于本仓库，并且只构建在
`moonbitlang/core` 之上——**不依赖任何第三方 MoonBit 包**。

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

```console
$ curl localhost:8080/users/42
{"id":"42","greeting":"welcome"}
```

---

## 目录

- [为什么选择山海](#为什么选择山海)
- [功能概览](#功能概览)
- [快速开始](#快速开始)
- [功能导览](#功能导览)
- [配置与部署](#配置与部署)
- [限制与默认值](#限制与默认值)
- [协议支持](#协议支持)
- [整体架构](#整体架构)
- [包结构](#包结构)
- [示例](#示例)
- [测试与质量门禁](#测试与质量门禁)
- [从 actix-web 迁移](#从-actix-web-迁移)
- [参与贡献](#参与贡献)
- [路线图](#路线图)
- [许可证](#许可证)

---

## 为什么选择山海

MoonBit 已经有异步运行时和 HTTP 客户端，但还没有 Web 框架。山海把 actix-web
的结构带到 MoonBit，并补齐了真实服务需要、而 MoonBit 或 actix 都没有集中提供的
能力：SSE、CORS、签名会话、安全响应头、CSRF、指标监控、对象存储与静态文件服务。

四个原则塑造了每一个设计决策：

- **掌控整条链路。** 框架的核心价值在于协议行为，因此山海自行实现 HTTP/1.1
  编解码器、路由、WebSocket 分帧、HTTP/2（HPACK）、TLS 绑定与压缩协商。
  正确性从不依赖他人的接口变动。
- **纯编解码，与 IO 分离。** `http`、`router`、`ws`、`sse`、`http2` 从不打开
  套接字。同一套解析器服务于 TCP、TLS 与测试，每个解析器都能用一段字节数组
  验证。
- **默认即安全。** 每个请求都有超时，每个请求体都有大小上限，每种头部都有数量
  上限，安全响应头只需加上一次 `wrap(@middleware.security_headers())` 即可启用
  （不会自动安装）。
- **只暴露诚实的接口。** 写进文档的功能都是真实且有测试的功能。CI 会编译
  README 中的每个代码片段，因此文档不会与 API 脱节。

---

## 功能概览

| 领域 | 提供的能力 |
|---|---|
| **路由** | 静态、`{param}`、`{path:*}` 三种模式，遵循 actix-web 优先级；自动 `405` + `Allow`、`404` 与 `OPTIONS` |
| **处理器** | 统一形态 `async (Request) -> Response`；以方法形式提取（`param`、`param_typed`、`query`、`json`、`form`、`multipart`）；抛出的 `HttpError` 会映射为对应状态码 |
| **响应** | `text`、`html`、`json`、`bytes`、`stream`、重定向、`204`、Cookie；单一 `HttpError` 自动映射为正确状态码 |
| **中间件** | 访问日志（文本或 JSON）、CORS、gzip、签名会话与服务端会话、安全响应头、CSRF、Bearer 认证、指标 |
| **协议** | HTTP/1.0、HTTP/1.1、HTTP/2（ALPN 与 h2c）、基于 QUIC 的 HTTP/3、WebSocket（含 `permessage-deflate`）、SSE |
| **静态文件** | 范围请求、ETag、条件请求、目录列表、MIME 表、目录穿越防护（**整文件 GET 会读进内存**，大文件请用 `Response::stream`） |
| **TLS** | 基于内存 BIO 的自包含 OpenSSL 绑定，通过 `dlopen` 解析——无构建期依赖 |
| **数据** | SQLite、PostgreSQL（SCRAM-SHA-256）、MySQL/MariaDB；Redis；缓存 trait（LRU + Redis）；SQL 迁移；类型化行 |
| **存储** | `Storage` trait，提供本地后端与兼容 S3 的客户端（SigV4、分片上传、预签名 URL） |
| **可观测性** | Prometheus 指标与 OTLP/HTTP 导出；延迟直方图；W3C traceparent 传播与 OTLP/HTTP 链路跟踪 |
| **安全** | 默认 CSP/HSTS、CSRF 双提交令牌、Bearer 认证、scrypt 密码哈希、常量时间比较 |
| **客户端** | 带连接池、重定向与 Cookie 罐的 HTTP 客户端 |
| **运维** | 优雅关闭、按路由限制请求体、超时、`SO_REUSEPORT` 多进程、环境变量配置 |

---

## 快速开始

### 环境要求

- MoonBit 工具链（稳定版），用 `moon version` 检查。
- 使用 native 目标时需要 C 工具链，因为 TLS、SQLite、MySQL 与 QUIC 绑定会编译
  少量 C 桩代码。

### 从源码运行示例

```bash
git clone https://github.com/lztxwd6666/shanhai-web.git
cd shanhai-web
moon run examples/hello --target native
```

```console
$ curl localhost:8080/
hello, 山海
$ curl localhost:8080/users/7
{"id":"7","greeting":"welcome"}
```

### 创建自己的后端项目

先停掉 `hello`，或给新服务设置不同的 `SHANHAI_PORT`。准备好 Python 3 和系统
SQLite 动态库后，在框架仓库根目录运行：

```sh
python3 scripts/new.py ../my-api
cd ../my-api
moon test cmd/main --target native
TASKS_TOKEN="$(cat .local-token)" moon run cmd/main --target native
```

在另一个终端进入刚生成的项目目录，创建一条任务：

```sh
curl -i http://127.0.0.1:8080/readyz
curl -i -H "Authorization: Bearer $(cat .local-token)" \
  -H 'Content-Type: application/json' \
  -d '{"title":"Ship the API","done":false}' http://127.0.0.1:8080/api/tasks
```

[任务 API](examples/tasks/README.md) 自带 Bearer 认证、增删改查、类型校验、分页、
SQLite 迁移、JSON 日志和健康检查。生成器不会覆盖已有目录。`.local-token` 仅供
本地开发，只有当前用户可读，已加入项目的 Git 忽略列表。部署时请另配密钥并启用 TLS。

只想从空白 HTTP 服务开始？在仓库根目录运行
`sh scripts/new-project.sh ../my-service my/service`，再执行 `cd ../my-service`
和 `moon run . --target native`。这个精简版不带认证，不需要 Python 或 SQLite。

### 作为依赖使用

生成的 `moon.work` 把应用和框架源码列为同一工作区的成员，不需要从包仓库下载。
精简版脚手架在 `shanhai-web/` 旁创建同级目录 `my-service/` 时，会在
`my-service/moon.work` 中写入相对路径。两个目录一起移动时，无需修改文件：

```text
members = [".", "../shanhai-web"]
```

如果目录不同级，或框架目录名包含需要转义的字符，精简版脚手架会保留 Moon 生成的
绝对路径。相对路径以 `moon.work` 所在目录为准。若框架路径有变，只需更新对应的
条目。移动后，在应用目录运行：

```sh
moon check . --target native --frozen
```

已有项目可参照这一[本地工作区配置](https://docs.moonbitlang.com/en/stable/toolchain/moon/module.html)，
并把生成的 `moon.mod` 中的 `shanhai/shanhai` 依赖声明复制过去。页首示例的
`moon.pkg` 如下：

```text
supported_targets = "-all+native"

import {
  "moonbitlang/core/env",
  "shanhai/shanhai/server",
  "shanhai/shanhai/web",
}

pkgtype(kind: "executable")
```

---

## 功能导览

### 路由

| 模式 | 匹配 | 捕获 |
|---|---|---|
| `/` | 仅 `/` | — |
| `/users` | 仅 `/users` | — |
| `/users/` | 仅 `/users/`（结尾斜杠有区分意义） | — |
| `/users/{id}` | 一个非空路径段 | `id` |
| `/files/{path:*}` | `/files/` 之后的全部内容 | `path` |

优先级遵循 actix-web：**静态模式优先**，其次按前导静态段的数量对动态模式排序；
前导静态段数相同的动态模式由注册顺序决定。无守卫的通配路由先注册时，会让同前缀
的动态路由不可达（`App::check` 在启动时拒绝该注册）；后注册时，它只服务更早路由
不匹配的路径。带守卫的路由可能拒绝请求，因此它从不能证明会遮蔽后注册的路由，
`App::check` 也会接受该注册。静态路由不会被通配路由遮蔽，无论两者谁先注册。

```moonbit
let app = @web.App::new()
let app = app.get("/users/me", _ => @web.Response::text("me")) catch { _ => return }
let app = app.get("/users/{id}", req => @web.Response::text(req.param("id").unwrap_or(""))) catch { _ => return }
// GET /users/me -> "me"：即使动态路由后注册，静态路由仍然胜出。
```

路径匹配到路由但方法不匹配时，返回带 `Allow` 头的 `405`。注册返回一个新的 `App`
（默认不可变），因此示例都使用 `let app = app.get(...)` 链式写法。

### 处理器与提取器

处理器是 `async (Request) -> Response`。会抛出错误的提取器用 `catch`/`try`
调用，抛出的 `HttpError` 会经由框架唯一的转换点变成对应的状态码。

```moonbit
let id = req.param("id")                        // String?
let id : Int64 = req.param_typed("id")          // 解析后的值；非法值返回 400
let page = req.query_int("page")                // Int64?
let q = req.query()                             // @http.Query，已做百分号解码
let payload : Map[String, @json.Json] = req.json()
let bytes = req.body()                          // Bytes
let auth = req.require_header("Authorization")  // 缺失时抛出 400
```

请求体解码器会校验内容类型，而不是想当然：

```moonbit
let form = req.form()        // application/x-www-form-urlencoded
let parts = req.multipart()  // multipart/form-data；超限返回 413，类型不符返回 415
```

### 响应与错误

```moonbit
@web.Response::text("hi")
@web.Response::html("<h1>hi</h1>")
@web.Response::json({"ok": true})
@web.Response::bytes(png)
@web.Response::text("no").status(404).header("X-Reason", "missing")

@web.Response::created("/users/7")       // 201 + Location
@web.Response::no_content()              // 204
@web.Response::redirect("/login")        // 302 + Location
```

直接抛出错误往往比构造响应更简洁：

```moonbit
let app = app.get("/users/{id}", req => {
  let id = match req.param("id") {
    Some(v) => v
    None => raise @web.HttpError::BadRequest("missing id")
  }
  @web.Response::json({"id": id})
}) catch { _ => return }
```

`HttpError` 的固定变体映射到 400/401/403/404/405/413/500；`HttpError::Status(code, message)` 可携带任意状态码（例如 415 或 422），因此固定列表并非全部。`Internal` 只把细节写进日志、只发送 “internal server error”；`Status` 的 message 原样发给客户端，所以 5xx 的 `Status` 里不要放内部细节。

### 流式处理

在 HTTP/1.x 和 HTTP/2 下，可以边接收上传数据边统计字节数。对于设置了
`streaming=true` 的路由，HTTP/3 驱动会返回 `501`。

```moonbit
let app = app.try_post(
  "/upload",
  req => {
    guard req.body_stream() is Some(payload) else {
      raise @web.HttpError::Internal("missing upload stream")
    }
    let mut count = 0L
    while payload.read() is Some(chunk) {
      count = count + chunk.length().to_int64()
    }
    @web.Response::text("got " + count.to_string() + " bytes")
  },
  streaming=true,
  body_limit=8L * 1024L * 1024L,
)
```

在路由上用 `body_limit` 把默认的 2 MiB 上限提高到 8 MiB。
`read_all(limit=…)` 会把整个请求体读入内存，不能提高路由上限。
让框架处理读取错误。在 HTTP/1.1 下，请求体未达到声明的长度就结束时返回 `400`，
超过上限时返回 `413`。

`Response::stream(producer, length=…)` 用于流式响应体；可选的 `length` 让它以
`Content-Length`（而非分块编码）定界（可用 `Response::stream_length` 读回），
SSE 包便构建在生产者收到的 sink 之上。

### 中间件

中间件是一个 `Layer`：一个名字，外加 `async (Request, Service) -> Response`。
**第一个** `wrap` 是最外层（按注册顺序从上到下）。这与 actix-web 相反——actix 里最后一个 `wrap` 最外层，从 actix 抄来的栈会反向执行。

```moonbit
let app = app
  .wrap(@middleware.security_headers())
  .wrap(@middleware.logger())
  .wrap(@middleware.cors(config=@middleware.CorsConfig::permissive()))
  .wrap(@middleware.compress())
  .wrap(@observe.metrics(registry))
```

按上述顺序，请求依次经过 安全头 → 日志 → CORS → 压缩 → 指标 → 处理器；响应则按
相反顺序返回。

| 中间件 | 行为 |
|---|---|
| `security_headers` | CSP、HSTS、`nosniff`、`X-Frame-Options`、Referrer 与 Permissions 策略；`plaintext()` 去掉 HSTS |
| `logger` | 每个请求一行访问日志；`LoggerConfig::json()` 输出 JSON |
| `cors` | 预检应答、来源策略、凭据、`Vary` |
| `compress` | `Accept-Encoding` 协商（支持 q 值），超过阈值的响应 gzip 压缩 |
| `session` | 签名会话 Cookie（HMAC-SHA256，常量时间校验） |
| `session_store` | 服务端会话：Cookie 中只放不透明 id，数据存于任意 `cache.Cache` |
| `csrf` | 双提交令牌；安全方法豁免 |
| `bearer` | Bearer 令牌认证；身份写入请求扩展 |
| `metrics` | 计数器、处理中请求数、延迟直方图 |

你也可以自行构造 `Layer`：

```moonbit
let layer = @web.Layer::new("request-id", (req, next) => {
  req.extensions().set("request-id", @util.random_token(16).unwrap_or(""))
  next.call_or_error(req)
})
```

### 本地化

`i18n` 会依据 `Accept-Language` 与消息目录协商语言，把选中的区域设置保存在请求
中，并为响应打上标记，避免共享缓存混用不同语言。

```moonbit
let catalog = @i18n.Catalog::new(
  default="en",
  locales=[
    ("en", [("hello", "Hello")]),
    ("zh", [("hello", "你好")]),
  ],
) catch {
  _ => return
}
let app = app.wrap(@i18n.layer(catalog))
let app = app.get("/hello", req => {
  let locale = catalog.locale_of(req)
  @web.Response::text(catalog.message(locale, "hello").unwrap_or("Hello"))
})
```

该层会为它处理的每个响应（包括抛出的错误以及路由合成的 404/405/400）加上
`Vary: Accept-Language`，并为其中带响应体的响应加上 `Content-Language`
（204 与 304 没有响应体，因此不加）。外层会话或偏好层通过
`@i18n.set_locale` 显式设置的语言优先于请求头。协商从不会返回 406：空、格式错误
或全部被拒绝的请求头都会得到默认语言；当没有任何消息表定义某个键时，
`Catalog::message` 返回 `None`（而不是键本身）。复数形式通过键的选择表达
（`item_one` / `item_other`）；没有 CLDR 格式化或插值引擎。

### 静态文件

```moonbit
let app = app.get("/static/{path:*}", @files.files(
  @files.FilesConfig::new("/srv/www"),
  prefix="/static",
)) catch { _ => return }
```

内置范围请求、`ETag`/`Last-Modified` 条件请求、目录索引文件、MIME 表以及目录穿越
防护。`..` 路径段会在百分号解码之后被拒绝，反斜杠与 NUL 字节同样被拒绝。超过
`FilesConfig.stream_threshold`（默认 1 MiB）的文件会按 64 KiB 分块流式发送，而
不是先缓冲；长度超过该阈值的范围请求同样流式发送；流式响应不做压缩。

### 内嵌资源

把资源编译进二进制，而不是在二进制旁边附带目录。`scripts/resource_pack` 把源
目录转换成构建 `Pack` 的 `generated*.mbt` 源码；其字节与标识随产物一起发布。

```moonbit
let app = app.get(
  "/assets/{path:*}",
  @resource.pack_handler(assets, prefix="/assets"),
) catch { _ => return }
println(assets.digest())            // 本次构建的资源标识
let css = assets.get("app.css")     // Entry?，含内容与内容类型
```

生成器是仓库内的工具，对源目录运行并输出到目标目录：

```sh
sh scripts/resource_pack.sh examples/resource_demo/assets examples/resource_demo
```

`Entry::new` 会推导每个条目的内容摘要，`Pack::new` 对条目排序并计算一个包摘要，
因此 `Pack::get` 是 O(log n) 查找，`Pack::digest` 是 O(1)。CI 每次构建都会重新
生成示例的包；陈旧或被手工修改的 `generated*.mbt` 会导致格式化门禁失败。

它在路径清洗、未命中、ETag、条件请求与单范围请求上与 `files()` 一致，但有意
声明以下差异：

- 没有 `Last-Modified`：编译后的字节没有修改时间，因此忽略
  `If-Modified-Since` 与 `If-Unmodified-Since`。
- 多范围 `Range` 请求退化为完整的 `200` 响应体（不生成 `multipart/byteranges`）；
  `files` 会返回 `206` 多范围响应。
- 没有目录索引或目录列表：路径不指向任何条目时返回 `404`。
- 非 GET/HEAD 方法在 handler 层返回 `405`，并带 `Allow: GET, HEAD`。

内嵌包应保持较小（生成器限制单个资源 2 MiB、整包 8 MiB、条目数 4000；建议总量
约 1 MiB）。超过这些限制时，请用 `files()` 从磁盘提供文件。

### WebSocket

```moonbit
let app = app.get("/ws", req => {
  let key = @ws.validate(req) catch {
    _ => return @web.Response::text("not a websocket upgrade").status(400)
  }
  let deflate = @ws.negotiate(req)
  @ws.accept(req, key, deflate?, async fn(conn) {
    while conn.recv() is Some(message) {
      conn.send_text(@utf8.decode_lossy(message.payload))
    }
  })
}) catch { _ => return }
```

`accept` 会构造 `101` 响应，在客户端提供时协商 `permessage-deflate`，并在升级后的
连接上运行你的循环。

### Server-Sent Events

```moonbit
let event = @sse.Event::new(data="{\"tick\":1}", kind="tick", id="1")
event.encode()   // "id: 1\nevent: tick\ndata: {\"tick\":1}\n\n"
```

### 会话、安全与认证

```moonbit
let secret = @util.crypto_random(32).unwrap_or(@utf8.encode("dev-only"))
let config = @middleware.SessionConfig::new(secret=secret)
app.wrap(@middleware.session(config=config))
```

签名 Cookie 是**签名而非加密**：载荷对客户端可见，因此只应存放标识符或不敏感的
状态。需要更大或可吊销的会话时，改用基于 LRU 或 Redis 缓存的 `session_store`，
并同时把 `security_headers`、`csrf`、`bearer` 加入中间件栈。

```moonbit
let store_config = @middleware.SessionStoreConfig::default().ttl(3600L).unwrap_or(
  @middleware.SessionStoreConfig::default(),
)
app.wrap(@middleware.session_store(cache, config=store_config))
```

`SessionStoreConfig::ttl` 只接受正的寿命。`session_store` 还会为“请求加载时所在
的会话”设置 `SESSION_ID_KEY`：它是**加载时身份，写入后即陈旧**（id 会轮换），且
等价于 bearer 凭证，**绝不记录日志**。注销必须同时删除记录（`revoke_session`）并
自行用带 `Max-Age=0` 的 `Set-Cookie` 清除 Cookie；中间件不会在撤销时清除 Cookie，
下面的片段也只做撤销：

```moonbit
match req.extensions().get(@middleware.SESSION_ID_KEY) {
  Some(sid) => @middleware.revoke_session(cache, sid)
  None => ()
}
```

撤销是**尽力而为**的，可靠性取决于背后的缓存：进程内 LRU 只在自身进程内生效，
需要让所有进程都看到撤销时，应使用 Redis 等共享后端。空闲超时与单用户会话列表
属于应用自身的状态，以不透明载荷中的应用登录 id 为键，而不是以轮换的会话 id 为键。

密码哈希位于 `util`：

```moonbit
let stored = @util.hash_password("correct horse battery staple")
let ok = @util.verify_password("correct horse battery staple", stored)
```

### TLS、HTTP/2 与 HTTP/3

```moonbit
@server.run_tls(app, "cert.pem", "key.pem", config=@server.Config::new(port=8443))
```

- **无构建期 OpenSSL。** `libssl` 在首次使用时通过 `dlopen` 解析。
- **一个端口，多种协议。** 开启 `http2`（默认开启）后，TLS 上通过 ALPN 提供
  HTTP/2，明文监听器通过嗅探 HTTP/2 前言支持 h2c。
- **HTTP/3 按需启用。** `@server.run_h3` 在运行时绑定 `libquiche`
  （`SHANHAI_QUICHE_LIB` 或系统加载路径）。没有它的主机仍可提供 HTTP/1.x 与
  HTTP/2。

### 数据：SQL、Redis 与缓存

```moonbit
let conn = @db.Conn::memory()
defer conn.close()
conn.exec("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT)")
let insert = conn.prepare("INSERT INTO users (name) VALUES (?)")
defer insert.finalize()
insert.execute([@db.Text("ada")])
```

SQLite 与 PostgreSQL 共享可移植的 `Value` 模型并绑定参数；MySQL/MariaDB 有独立
的 `Conn`，参数是 `Array[String]`，返回文本行，值在客户端转义后拼接进 SQL。它
不使用 `Value` 或查询构建器。能力矩阵见 [docs/DATABASE.md](docs/DATABASE.md)。
Redis、缓存 trait（`Lru` 与 `RedisCache`）、类型化行解码以及带版本号的 SQL
迁移，共同构成了数据层。

```moonbit
let conn = @redis.Conn::connect(host="127.0.0.1", port=6379) catch { _ => return }
@redis.set(conn, "greeting", "hello", ex=60L)
```

### 对象存储

```moonbit
let store = @storage.Local::new(root="/var/lib/app/uploads")
@storage.Storage::put(store, "avatars/7.png", png)
```

把 `@storage.S3` 换成 MinIO、R2、B2 或 S3，`&Storage` 接口保持不变——处理器无需
改动。客户端实现了 SigV4、分片上传与预签名 URL。

### 可观测性

要提供 Prometheus 文本，请运行返回的 app：`wrap` 和 `try_get` 都会返回新的 app。
先请求一个已有路由，再读取 `/metrics` 查看计数。参见[可验证示例](observe/README.mbt.md)。

```moonbit
let registry = @observe.Registry::new()
let app = app
  .wrap(@observe.metrics(registry))
  .try_get("/metrics", _ => @web.Response::text(registry.render_prometheus()))
```

```moonbit
// 或者把 OTLP/HTTP JSON 推送到收集器
@observe.export_metrics(registry, config=@observe.ExporterConfig::new(
  endpoint="http://127.0.0.1:4318/v1/metrics",
))

// 跟踪请求：接续 W3C traceparent 并缓冲服务端 span
let buffer = @observe.SpanBuffer::new()
let app = app.wrap(@observe.tracing(buffer)).wrap(@middleware.logger())
@observe.export_spans(buffer.drain(), config=@observe.ExporterConfig::new(
  endpoint="http://127.0.0.1:4318/v1/traces",
))
```

tracing 必须在 logger 外层。`Trace::of_request` 只读 tracing 层写入的
extensions，logger 若在 tracing 外层只会得到 `None`，而不会拿到错误的父
span。span 只覆盖 dispatch 之后的中间件链与处理器；dispatch 之前的阶段
（head 解析、路由、请求体读取，以及 400/408/413/417/431 早退）不在 trace 内。

访问日志每个请求输出一行：

```
GET /users/42 200 3ms 31B id=6f0a...
```

### HTTP 客户端

```moonbit
let client = @client.Client::new()
defer client.close()
let response = client.send(@client.Request::new(verb="GET", url="https://example.com/"))
println(response.status)
println(response.text())
```

内置连接池、遵循 RFC 9110 方法改写的重定向跟随，以及按主机隔离的 Cookie 罐。

---

## 配置与部署

[上线检查清单与发布条件](docs/PRODUCTION-READINESS.md)

在 POSIX shell 中切换到快速开始生成的 `my-service/` 目录。以下命令构建
`my/service` 的原生发布版本，并只在本机回环地址上监听。如果模块名或构建输出位置
不同，请使用 `moon build` 输出的可执行文件路径。

```bash
moon build . --target native --release
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT="${SHANHAI_PORT:-8080}" \
SHANHAI_MAX_CONNECTIONS=2048 \
  ./_build/native/release/build/my/service/service.exe
```

| 变量 | 含义 | 接受范围 |
|---|---|---|
| `SHANHAI_HOST` | 监听地址 | 任意非空字符串 |
| `SHANHAI_PORT` | 监听端口 | `1..65535` |
| `SHANHAI_MAX_CONNECTIONS` | 连接数上限 | `>= 1` |
| `SHANHAI_HEAD_TIMEOUT_MS` | 请求头超时 | `>= 1` |
| `SHANHAI_BODY_TIMEOUT_MS` | 请求体超时 | `>= 1` |
| `SHANHAI_IDLE_TIMEOUT_MS` | keep-alive 空闲超时 | `>= 1` |
| `SHANHAI_REUSE_PORT` | 跨进程共享端口 | `1` 或 `true`；其他值为 false |
| `SHANHAI_SHUTDOWN_TIMEOUT_MS` | 优雅排空的硬期限 | `>= 0`；`0` 关闭期限（默认 `30000`） |

**工作进程。** MoonBit 的异步运行时是单线程且协作式的，因此一个进程使用一个核。
`SHANHAI_REUSE_PORT=1` 让 N 个进程绑定同一端口，由内核分发连接——没有共享状态，
也不需要锁。按核数运行进程即可。

在代码中，`Config::from_env(base~)` 读取相同的变量，遇到非法值会抛出清晰的
`StartError`。

---

## 限制与默认值

每个解析器都接受显式限制；默认值集中存放在各包的一个位置。

| 项目 | 默认值 | 来源 |
|---|---|---|
| 请求头 | 16 KiB | `http.default_limits.head` |
| 头部字段数 | 100 | `http.default_limits.fields` |
| 单行头部 | 8 KiB | `http.default_limits.line` |
| 请求体（缓冲或流式） | 2 MiB | `server.default_body_limit` |
| 头部 / 请求体 / 空闲超时 | 10 秒 / 30 秒 / 15 秒 | `server.Config` |
| WebSocket 载荷 | 64 KiB | `ws.frame.default_limits` |
| 最大连接数 | 1024 | `server.Config` |
| gzip 阈值 | 512 字节 | `middleware.CompressConfig` |

对于 HTTP/1.x，如果 `Content-Length` 超过请求体上限，服务器仅凭请求头即可拒绝，
在发送 `100 Continue` 之前返回 `413`。对于分块上传，服务器在读取时检查解码后的
累计大小；读取超限且错误未被捕获时，返回 `413`。缓冲和流式请求均适用该上限，
注册路由时可用 `body_limit=` 覆盖。

请求头超过大小上限返回 `431`；超过期限仍
未完成的请求头返回 `408`（若尚未缓冲任何字节则静默关闭）。同时带有
`Content-Length` 与 `Transfer-Encoding` 的消息会被拒绝——这种歧义正是请求走私。

---

## 协议支持

| 版本 | 状态 |
|---|---|
| HTTP/1.0 | 支持：默认关闭长连接、按连接关闭定界请求体、不发送分块编码 |
| HTTP/1.1 | 支持：分块传输、长连接、流水线、`Expect: 100-continue` |
| HTTP/2 | 支持 TLS（ALPN `h2`）与明文（h2c）；HPACK、流控、`SETTINGS`/`GOAWAY`/`RST_STREAM` |
| HTTP/3（QUIC） | 支持基于 `libquiche` 的 QUIC；已用 `aioquic` 端到端验证 |
| WebSocket | RFC 6455，含 `permessage-deflate`（RFC 7692） |

只有经过真实客户端测试的版本才会被标记为“支持”。HTTP/2 每次推送都用 `curl --http2` 与
Python 的 `hyper-h2` 验证；HTTP/3 用 `aioquic` 验证，本地可用，CI 上只有提供
`libquiche` 的 runner 才会真正跑（裸 runner 上 CI `h3` job 会直接绿，因此对 HTTP/3
不构成证明）；HTTP/1.x 使用脚本化传输驱动测试与基于原始套接字的 DoS 测试脚本；
`curl` 仅用于 HTTP/2（TLS + ALPN）路径。

---

## 整体架构

```
             ┌──────────────────────────────────────────────┐
             │                  server/                     │
             │  TCP/TLS 接受循环 · HTTP/1.x、2、3 驱动        │
             └───────────────┬──────────────────────────────┘
                             │  Connection（字节缓冲）
             ┌───────────────▼──────────────────────────────┐
             │                   http/                      │
             │  方法 · 状态 · 头部 · 解析 · 请求体 ·         │
             │  日期 · 编码 · URI                           │
             └───────────────┬──────────────────────────────┘
                             │  Request / Response
             ┌───────────────▼──────────────────────────────┐
             │                    web/                      │
             │  App · Route · Service · Layer · Extract ·   │
             │  Guard · HttpError · Response                │
             └───────┬──────────────────────────────┬───────┘
                     │                              │
        ┌────────────▼───────────┐      ┌───────────▼───────────┐
        │ router · files · ws ·  │      │ middleware · observe ·│
        │ sse · http2 · quic     │      │ util · cache          │
        └────────────────────────┘      └───────────────────────┘
```

分层是单向的：`http` 不知道 `web`；`web` 不知道 `server`；只有 `server` 打开
套接字。任何指向上一层的导入都会在评审中被拦截。纯包（`http`、`router`、`util`、
`files`、`sse`、`template`、`http2`、`validation`、`web`、`i18n`、`resource`）
可编译到 `wasm`；`ws` 依赖 `util/deflate`（zlib）只能 native，服务端仅支持 native。

---

## 包结构

| 包 | 内容 | 依赖 |
|---|---|---|
| `http/` | HTTP/1.x 线类型与纯编解码：方法、状态、头部、请求头解析、请求体定界、分块编码、HTTP 日期、Cookie、表单、multipart、百分号编码、查询串 | util |
| `http2/` | HTTP/2 线协议：HPACK（静态 + 动态 + Huffman）、分帧、流控、流状态 | util |
| `router/` | 模式编译（`/users/{id}`、`/files/{path:*}`）与带优先级的路由表 | 仅标准库 |
| `util/` | 时钟、随机令牌、SHA-1/256、HMAC、PBKDF2、scrypt、密码哈希、deflate、请求级扩展 | 仅标准库 |
| `web/` | 框架层：`App`、`Route`、`Service`、`Layer`、提取器、守卫、`HttpError`、`Response` | http、router、util |
| `server/` | 异步 TCP/TLS 接受循环与 HTTP 驱动（1.x、2、3），含长连接、流水线与各项限制 | http、http2、quic、web、server/tls、util |
| `server/tls` | 服务端 TLS：基于内存 BIO 的自包含 OpenSSL 绑定 | http + C 桩 |
| `files/` | 静态文件服务：范围请求、ETag、条件请求、目录列表、穿越防护 | http、web、util |
| `resource/` | 内嵌资源包：条目表、构建摘要，以及复用 `files` 语义的 handler | files、http、web、util |
| `ws/` | WebSocket：分帧编解码、握手、消息重组、ping/pong、关闭、`permessage-deflate` | http、web、util |
| `sse/` | Server-Sent Events 分帧与流式写入器 | http、web |
| `middleware/` | 日志、CORS、gzip、会话、会话存储、安全响应头、CSRF、Bearer 认证 | http、web、util、cache |
| `observe/` | 指标注册表（Prometheus 文本、OTLP 导出、指标中间件），以及带定容 span 缓冲的 W3C/OTLP 链路跟踪 | web、util |
| `i18n/` | `Accept-Language` 协商、带回退的消息目录与请求作用域的语言层 | http、web、util |
| `db/` | SQL：基于 `dlopen` 的 SQLite 驱动、可移植 `Value`、事务、连接池、类型化行、迁移 | util + C 桩 |
| `db/postgres/` | PostgreSQL 线协议：MD5 与 SCRAM-SHA-256 认证、简单查询与扩展查询、SQLSTATE 错误 | db、util |
| `db/mysql/` | 通过 `dlopen` 的 `libmariadb` 连接 MySQL/MariaDB；文本协议，值始终转义 | 标准库 + C 桩 |
| `redis/` | 纯 MoonBit 的 Redis 客户端：RESP 编解码、类型化命令、连接池 | 标准库 |
| `cache/` | 缓存 trait，含带容量上限的 LRU 与 Redis 后端，以及 `get_or_load` | redis、util |
| `storage/` | 对象存储：本地后端与 S3 客户端（SigV4、分片上传、预签名 URL） | http、util |
| `template/` | 默认转义的 HTML 渲染 | 仅标准库 |
| `validation/` | 以普通函数表达的值规则：`Violation` 记录与版本化的 `422` 信封 | 仅标准库 |
| `client/` | 带连接池、重定向与 Cookie 的 HTTP 客户端 | util |
| `quic/` | 基于 QUIC 的 HTTP/3：`libquiche` 绑定与自包含 UDP 套接字 | 运行时依赖 libquiche |
| `integrations/` | 那些不能相互导入的层之间的接缝，把驱动与连接池错误映射为 HTTP | db、db/mysql、db/postgres、web |

每个包都有一个由 `moon doc` 渲染的 `README.mbt.md`——这是了解该包公开接口的第
一站。

---

## 示例

| 示例 | 展示内容 |
|---|---|
| `examples/hello` | 一个文本路由、一个带路径参数的 JSON 路由 |
| [`examples/tasks`](examples/tasks/README.md) | 带认证的 JSON 增删改查、类型化 SQLite 访问、数据库迁移与健康检查 |
| `examples/https` | 使用 PEM 证书通过 TLS 提供相同服务 |
| `examples/middleware` | 日志、CORS、压缩、会话、指标 |
| `examples/websocket` | 带 `permessage-deflate` 的回显服务器 |
| `examples/h2` | 明文 HTTP/2 与多路复用 |
| `examples/h3` | 基于 QUIC 的 HTTP/3 |
| `examples/vhost` | 虚拟主机：一个 TLS 监听器上提供两个域名、按域名选择证书（SNI），以及带 `HostGuard` 的路由组 |
| `examples/storage` | 以 `&Storage` 依赖注入的对象存储 |
| `examples/demo-notes` | 只用公开 API 搭建的会话登录、HTML 页面与路由组下的 JSON API |
| `examples/resource_demo` | 编译进二进制的资源，由 `pack_handler` 提供，并带 `verify` 模式 |

用 `moon run examples/<name> --target native` 运行任一示例。

---

## 测试与质量门禁

用 [`shanhai/testkit`](docs/TESTING.md) 在进程内测试路由、中间件和响应，无需监听端口。协议与真实后端仍用集成测试验证。

```bash
moon test   --target native
moon test   --target native --release
moon check  --target native --deny-warn
moon check  --target wasm --deny-warn
moon fmt --check
python3 scripts/load/tasks_smoke.py   # 生成、构建并验证独立后端项目
```

CI 强制的远不止单元测试：

- **文档门禁。** README 与 `docs/` 中每个可编译代码块都在
  `examples/doc_snippets` 中有对应镜像，因此一旦文档与 API 脱节，构建就会失败。
- **字节级编解码测试。** 解析器对序列化后的字节做断言，并且每个解析器都会接收
  在尴尬边界处切分的输入（必须返回 `Incomplete`，绝不给出错误答案）。
- **脚本化传输。** 使用内存字节队列驱动真实的连接循环，覆盖长连接、流水线、
  分块请求体与 `400` 处理。
- **互操作任务。** HTTP/2 使用 `curl` 与 `hyper-h2`，WebSocket 使用 Python 的
  `websockets` 库，HTTP/3 在 runner 提供 `libquiche`（`SHANHAI_QUICHE_LIB`）时使用
  `aioquic`；缺少该库时 HTTP/3 任务报告跳过而非通过。
- **DoS 抗性。** 冒烟脚本打开缓慢滴入的请求头、停滞的请求体与空闲连接，然后断言
  正常请求仍能拿到 `200 OK`。

---

## 从 actix-web 迁移

| actix-web | 山海 |
|---|---|
| `#[get("/")]` | `app.get("/", handler)`（无宏；MoonBit 没有宏） |
| `Handler<Args>` + `web::Path<T>` | 统一处理器形态；`req.param` / `param_typed` |
| `web::Json<T>` | `let v : T = req.json()` |
| `App::data::<T>()` | 通过 `&Deps` 参数的路由工厂 |
| `wrap(mw)` | `wrap(layer)`，最外层最先执行 |
| `awc` | `shanhai/client` |

处理器模型为何不同，见 [docs/EXTRACTORS.md](docs/EXTRACTORS.md)；分层图与请求
生命周期见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

---

## 参与贡献

先读 [CONVENTIONS.md](CONVENTIONS.md)——它很短，而且会被强制执行。最让人意外的
一条规则：**禁止第三方 MoonBit 包。** 如果标准库缺少某个能力，就在这里实现，并
另行提议向上游贡献。

提交 Pull Request 之前：

```bash
moon fmt --check
moon check --target native --deny-warn
moon test  --target native
```

完整流程见 [CONTRIBUTING.md](CONTRIBUTING.md)，安全策略见
[SECURITY.md](SECURITY.md)。

---

## 路线图

1.0 版本已提供从 HTTP/1.0 到 HTTP/3、WebSocket 压缩、HTTP 客户端、
SQLite/PostgreSQL/MySQL、Redis、缓存、迁移、S3 存储、OpenTelemetry 与密码哈希。
分阶段计划与有意延后的项目（过程宏路由、泛型 `Handler<Args>`、actor 集成、
OpenAPI 生成）见 [docs/ROADMAP.md](docs/ROADMAP.md)。

配套文档：

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — 分层图、请求生命周期、关键类型。
- [docs/PROTOCOL.md](docs/PROTOCOL.md) — 精确的 HTTP、WebSocket 与 TLS 行为。
- [docs/EXTRACTORS.md](docs/EXTRACTORS.md) — 不依赖 `Handler<Args>` 的提取方式。
- [docs/DATABASE.md](docs/DATABASE.md) — 驱动形态、连接池、缓存与迁移。
- [docs/PERFORMANCE.md](docs/PERFORMANCE.md) — 实测吞吐与性能预算。
- [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md) — 版本策略与平台支持。

### 编辑器与智能体支持

仓库在 `skills/` 下提供三个技能，并附带 Claude Code 插件清单：

| 技能 | 适用场景 |
|---|---|
| `shanhai-web-framework` | 构建服务：路由、中间件、TLS、静态文件 |
| `shanhai-router` | 路由未匹配，或涉及优先级问题 |
| `shanhai-testing` | 为山海编写或修复测试 |

---

## 许可证

Apache-2.0，见 [LICENSE](LICENSE)。
