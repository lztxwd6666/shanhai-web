# Shanhai documentation

This page is the map for the guides, package references and runbooks in this
repository. Start with the path that matches your task; the root
[README](../README.md) has the project overview, quick start and compatibility
summary.

## Install

The module is published on mooncakes.io as `lztxwd6666/shanhai-web`. From an
existing MoonBit project:

```sh
moon add lztxwd6666/shanhai-web
```

Import packages under `lztxwd6666/shanhai-web/...`; a tagged source checkout
and `moon.work` workspace remain available for local development. See
[Use Shanhai in an existing project](../README.md#use-shanhai-in-an-existing-project).

## I am new to Shanhai

1. [Root README](../README.md) — what ships, quick start and 1.x boundaries.
2. [Architecture](ARCHITECTURE.md) — package layers, request lifecycle and
   deliberate omissions.
3. [Hello example](../examples/hello) and [Tasks starter](../examples/tasks/README.md)
   — minimal routes and a generated SQLite-backed service.
4. [Protocol behavior](PROTOCOL.md) and [Compatibility](COMPATIBILITY.md) —
   wire behaviour, limits, platform support and stability promises.

## Build an application

| Task | Read |
|---|---|
| Routes, extractors, error mapping | [Extractors](EXTRACTORS.md), [`web`](../web/README.mbt.md), [`router`](../router/README.mbt.md) |
| JSON and form validation | [Validation](../validation/README.mbt.md), [Extractors](EXTRACTORS.md#validation) |
| OpenAPI documents and audits | [OpenAPI](../openapi/README.mbt.md), [OpenAPI scope](COMPATIBILITY.md#openapi-scope) |
| Middleware and authentication | [`middleware`](../middleware/README.mbt.md), [Authentication](AUTHENTICATION.md), [Security matrix](SECURITY-MATRIX.md) |
| Static files, embedded assets and templates | [`files`](../files/README.mbt.md), [`resource`](../resource/README.mbt.md), [`template`](../template/README.mbt.md), [`i18n`](../i18n/README.mbt.md) |
| Database access, codegen and migrations | [Database guide](DATABASE.md), [`db`](../db/README.mbt.md), [Development loop](DEVELOPMENT-LOOP.md) |
| Cache, Redis and object storage | [`cache`](../cache/README.mbt.md), [`redis`](../redis/README.mbt.md), [`storage`](../storage/README.mbt.md) |
| HTTP client, SSE and WebSocket | [`client`](../client/README.mbt.md), [Client boundaries](COMPATIBILITY.md#client-transport-boundaries), [`sse`](../sse/README.mbt.md), [`ws`](../ws/README.mbt.md) |
| HTTP/2, HTTP/3 and TLS | [`http2`](../http2/README.mbt.md), [`quic`](../quic/README.mbt.md), [`server`](../server/README.mbt.md) |
| Metrics, tracing and OTLP | [`observe`](../observe/README.mbt.md), [OTLP access logs](COMPATIBILITY.md#otlp-access-logs) |
| Application tests | [Testing](TESTING.md), [`server` ScriptedTransport](../server/README.mbt.md) |

## Develop, generate and operate

- [Development loop](DEVELOPMENT-LOOP.md) — local rebuild inputs, the generated
  Tasks service, `dev`, SQLite model generation and migration review/apply.
- [Production readiness](PRODUCTION-READINESS.md) — release gates and the
  operational checklist.
- [Security matrix](SECURITY-MATRIX.md) and [Security policy](../SECURITY.md) —
  safe defaults, negative regression coverage and reporting.
- [Linux service](DEPLOY-LINUX.md) and [Container](DEPLOY-CONTAINER.md) —
  deployment recipes for the generated Tasks starter.
- [Performance](PERFORMANCE.md) — workload definitions, benchmarks and
  observation commands.
- [Releasing](RELEASING.md) — release dry runs and tag checklist.
- [Roadmap](ROADMAP.md) — shipped phases and current Now/Next/Later work.

### Command-line help

The local project commands live under `scripts/shanhai.py`. Each subcommand has
built-in help and the details, examples and safety boundaries are covered in
[Development loop](DEVELOPMENT-LOOP.md):

```sh
python3 scripts/shanhai.py --help
python3 scripts/shanhai.py new --help
python3 scripts/shanhai.py generate --help
python3 scripts/shanhai.py migrate --help
python3 scripts/shanhai.py dev --help
python3 scripts/shanhai.py inputs --help
python3 scripts/shanhai.py tasks-check --help
python3 scripts/shanhai.py workspace-plan --help
python3 scripts/shanhai.py version
```

The standalone `scripts/new-project.sh` creates a minimal service without
Python or SQLite; `scripts/new.py` is the Tasks-style generator behind
`shanhai.py new`.

## Design notes and history

- [HTTP response delivery](HTTP-RESPONSE-DELIVERY.md)
- [Composite keys](COMPOSITE-KEYS-DESIGN.md)
- [PostgreSQL streaming](POSTGRES-STREAMING-DESIGN.md)
- [Precise types](PRECISE-TYPES-DESIGN.md)
- [Routing canonicalization](ROUTING-CANONICALIZATION.md)
- [Architecture review](REVIEW-2026-12.md) and
  [production-readiness audit](AUDIT-2026-12-08.md)
- [Contributing](../CONTRIBUTING.md), [conventions](../CONVENTIONS.md) and
  [changelog](../CHANGELOG.md)

## Examples

The [examples directory](../examples) contains self-contained runnable services
and fixtures. Each has a README with build and independent verification
commands. Highlights: [Tasks](../examples/tasks/README.md),
[catalog view](../examples/catalog_view/README.md),
[OpenAPI fixture](../examples/openapi_fixture), [WebSocket client probe](../examples/ws_client_probe/README.md),
[SSE client](../examples/sse_client/README.md),
[SQLite migrations](../examples/sqlite_migrations/README.md),
[SQLite reports](../examples/sqlite_job_counts/README.md),
[OTLP access logs](../examples/otlp_access_logs/README.md) and
[resource demo](../examples/resource_demo).
