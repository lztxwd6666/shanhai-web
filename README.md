# 山海 Shanhai

![Shanhai: web framework for MoonBit](docs/assets/readme-hero.svg)

**Build HTTP services in [MoonBit](https://www.moonbitlang.com/) with explicit routing, composable middleware, and a protocol-complete, dependency-free core.**

[![Module version](https://img.shields.io/badge/version-1.2.0-blue)](CHANGELOG.md)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache--2.0-green)](LICENSE)
[![Target compatibility](https://img.shields.io/badge/native%20%7C%20selected%20wasm-packages-lightgrey)](docs/COMPATIBILITY.md)

**English** · [简体中文](README.zh.md) · [日本語](README.ja.md)

Shanhai brings the server, router, request and response types, and application
middleware together in `shanhai/shanhai`. Start with a small JSON API, add
streaming or data access when you need it, and test routes in-process before
starting a server. Shanhai packages use no third-party MoonBit packages; some
native features require system libraries.

[Quick start](#quick-start) · [Build a service](#build-a-service) ·
[Explore examples](#examples) · [Run and deploy](#run-and-deploy) ·
[Contribute](#contribute)

## Quick start

You need the stable MoonBit toolchain and a C toolchain for the native target.
See [platform and system-library requirements](docs/COMPATIBILITY.md) for
feature-specific dependencies.

```sh
git clone https://github.com/lztxwd6666/shanhai-web.git
cd shanhai-web
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 moon run examples/hello --target native
```

In a second terminal:

```console
$ curl http://127.0.0.1:8080/
hello, 山海
$ curl http://127.0.0.1:8080/users/42
{"id":"42","greeting":"welcome"}
```

### Start your own backend

**Minimal service:** generate a standalone app without Python or SQLite. Stop
the hello server before running the new one on the same port.

```sh
sh scripts/new-project.sh ../my-service my/service
cd ../my-service
moon check . --target native --frozen
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 moon run . --target native
```

**Tasks API:** for a fuller starter with SQLite migrations, validation,
pagination, JSON logs and health probes, use
[the Tasks guide](examples/tasks/README.md). From the full source checkout,
use Python 3 and the system SQLite library to generate and run it. Again,
stop any earlier service on port 8080 first:

```sh
python3 scripts/new.py ../my-api
cd ../my-api
moon test cmd/main --target native
TASKS_TOKEN="$(cat .local-token)" SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 \
  moon run cmd/main --target native
```

Check readiness at `http://127.0.0.1:8080/readyz`. The guide shows a complete
create-and-read workflow. Keep `.local-token` private and use a separate secret
for deployment.

### Use Shanhai in an existing project

Use the generated `moon.mod` dependency declaration as a reference. In
`moon.work`, list both your app and the Shanhai source checkout. For sibling
directories, the minimal starter writes:

```text
members = [".", "../shanhai-web"]
```

Relative members are resolved from the workspace file. Move sibling directories
together, or update the checkout member if it moves. The generator uses Moon's
absolute member for non-sibling layouts and checkout names that need escaping.
See the [hello package manifest](examples/hello/moon.pkg) for the imports and
native executable declaration.

## Build a service

The [hello example](examples/hello/main.mbt) registers a text route and a JSON
route on the same app. Here is the full entry point:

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

Route registration and middleware wrapping return an app. Chain the calls or
keep the returned value. A handler receives a request and may raise an error.
Use extractors to read path, query, or body data. If a handler raises an
`HttpError`, `Service::call_or_error` converts it to an HTTP response.

![Request flow: protocol driver, route matching, middleware and handler, response](docs/assets/readme-request-flow.svg)

The diagram shows an ordinary matched request. Protocol handling lives in the
[server](server/README.mbt.md); application dispatch lives in
[`web`](web/README.mbt.md). See the [architecture guide](docs/ARCHITECTURE.md)
for the layer boundaries and request lifecycle.

| I want to… | Start here |
|---|---|
| Register routes, group them, or understand precedence | [Web API](web/README.mbt.md) · [Router](router/README.mbt.md) · [Canonical paths](docs/ROUTING-CANONICALIZATION.md) |
| Parse a request or validate a payload | [Extractors](docs/EXTRACTORS.md) · [Validation](validation/README.mbt.md) |
| Return JSON, errors, or streamed responses | [Web API](web/README.mbt.md) · [HTTP types](http/README.mbt.md) |
| Add logging, CORS, compression, or sessions | [Middleware](middleware/README.mbt.md) |
| Serve files, embed assets, or render templates | [Files](files/README.mbt.md) · [Resources](resource/README.mbt.md) · [Templates](template/README.mbt.md) |
| Localize responses | [Internationalization](i18n/README.mbt.md) |
| Send events or use a bidirectional connection | [SSE](sse/README.mbt.md) · [WebSocket](ws/README.mbt.md) |
| Query SQL, run migrations, or use Redis | [Database guide](docs/DATABASE.md) · [SQLite](db/README.mbt.md) · [PostgreSQL](db/postgres/README.mbt.md) · [MySQL/MariaDB](db/mysql/README.mbt.md) · [Redis](redis/README.mbt.md) · [Database-to-HTTP integration](integrations/README.mbt.md) |
| Add a cache or store objects | [Cache](cache/README.mbt.md) · [Local and S3-compatible storage](storage/README.mbt.md) |
| Expose metrics, trace requests, or make outbound calls | [Observability](observe/README.mbt.md) · [HTTP client](client/README.mbt.md) |
| Test a route without a listening socket | [TestKit guide](docs/TESTING.md) |

Routes are registered explicitly rather than through attributes, values are
extracted from the request, and middleware runs in registration order: the
first `wrap` is outermost. The [extractor guide](docs/EXTRACTORS.md) explains
the handler design.

## Examples

The hello example is the shortest path to a running service. For the others,
start with the linked source or README for setup and prerequisites.

| Example | What it shows |
|---|---|
| [Hello](examples/hello) | Text, JSON, and a path parameter |
| [Tasks](examples/tasks/README.md) | Generated JSON CRUD backend with SQLite and health probes |
| [Demo notes](examples/demo-notes/README.md) | Session login, HTML list, JSON detail, and a route group |
| [Middleware](examples/middleware) | Logging, CORS, compression, sessions, and metrics |
| [WebSocket](examples/websocket) | Echo server with `permessage-deflate` |
| [HTTPS](examples/https) · [Virtual hosts](examples/vhost) | TLS with PEM files; per-host certificates and route groups |
| [HTTP/2](examples/h2) · [HTTP/3](examples/h3) | Cleartext HTTP/2 and HTTP/3 over QUIC, respectively |
| [Storage](examples/storage) | Object storage behind the `Storage` trait |
| [Resource demo](examples/resource_demo) | Assets embedded in the binary |

## Run and deploy

The server runs on the **native** target. Selected libraries, including
`http`, `router`, `web`, and `testkit`, also support **Wasm**; that does not
include the socket server. Check the [compatibility matrix](docs/COMPATIBILITY.md)
before choosing a platform.

| Transport | Where to learn more |
|---|---|
| HTTP/1.x | [Server and configuration](server/README.mbt.md) |
| HTTP/2 over TLS or cleartext (h2c) | [HTTP/2](http2/README.mbt.md) · [TLS](server/tls/README.mbt.md) |
| HTTP/3 over QUIC | [QUIC](quic/README.mbt.md), which requires `libquiche` |
| WebSocket and SSE | [WebSocket](ws/README.mbt.md) · [SSE](sse/README.mbt.md) |

From the generated app, build with `moon build . --target native --release`.
The native release for the minimal `my/service` starter is
`./_build/native/release/build/my/service/service.exe`; the path depends on the
project's module name and build directory. Set the bind host and port for your
environment. For example, to run this starter on loopback:

```sh
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 \
  ./_build/native/release/build/my/service/service.exe
```

Review [timeouts and graceful shutdown](server/README.mbt.md), [wire behavior and
limits](docs/PROTOCOL.md), and the [production readiness
checklist](docs/PRODUCTION-READINESS.md) before deployment. Set connection caps, timeouts, and the shutdown deadline
for your workload. The default HTTP/1.x request body cap is 2 MiB; route
registration can override it. Shanhai does not install security headers
automatically; configure middleware for your application.
[Performance measurements](docs/PERFORMANCE.md) describe their workload and
environment, not a deployment capacity guarantee.

## Contribute

Read the [contributing guide](CONTRIBUTING.md) and
[engineering conventions](CONVENTIONS.md). The repo keeps the MoonBit dependency
surface to the standard library. Use [TestKit](docs/TESTING.md) for application
tests and separate integration tests for wire protocols or backing services.

```sh
moon fmt --check
moon check --target native --deny-warn
moon test --target native
```

Other entry points: [Roadmap](docs/ROADMAP.md), [changelog](CHANGELOG.md),
[editor and agent skills](skills), and [security policy](SECURITY.md).

## License

[Apache-2.0](LICENSE).
