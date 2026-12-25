# Shanhai documentation

This page lists the guides, package references and runbooks in the repository.
Pick the task you have in mind; the root [README](../README.md) gives the
overview, quick start and platform support.

## Install

The module is published on mooncakes.io as `lztxwd6666/shanhai-web`. Add it to
an existing MoonBit project with:

```sh
moon add lztxwd6666/shanhai-web
```

Import packages under `lztxwd6666/shanhai-web/...`. For local development you
can point `moon.work` at a source checkout. See
[Use Shanhai in an existing project](../README.md#use-shanhai-in-an-existing-project).

## New to Shanhai

1. [Root README](../README.md): what is included, how to run it, and the 1.x
   limits.
2. [Architecture](ARCHITECTURE.md): package dependencies, request lifecycle
   and what is deliberately missing.
3. [Hello example](../examples/hello) and [Tasks starter](../examples/tasks/README.md):
   a few routes first, then a generated SQLite-backed service.
4. [Protocol behavior](PROTOCOL.md) and [Compatibility](COMPATIBILITY.md): wire
   behavior, limits, supported platforms and stability.

## Build an application

| Task | Start with |
|---|---|
| Routes, extractors and error mapping | [Extractors](EXTRACTORS.md), [`web`](../web/README.mbt.md), [`router`](../router/README.mbt.md) |
| JSON and form validation | [Validation](../validation/README.mbt.md), [Extractors](EXTRACTORS.md#validation) |
| OpenAPI documents and audits | [OpenAPI](../openapi/README.mbt.md), [OpenAPI scope](COMPATIBILITY.md#openapi-scope) |
| Middleware and authentication | [`middleware`](../middleware/README.mbt.md), [Authentication](AUTHENTICATION.md), [Security matrix](SECURITY-MATRIX.md) |
| Static files, embedded assets and templates | [`files`](../files/README.mbt.md), [`resource`](../resource/README.mbt.md), [`template`](../template/README.mbt.md), [`i18n`](../i18n/README.mbt.md) |
| Database access, schema generation and migrations | [Database guide](DATABASE.md), [`db`](../db/README.mbt.md), [Development loop](DEVELOPMENT-LOOP.md) |
| Cache, Redis and object storage | [`cache`](../cache/README.mbt.md), [`redis`](../redis/README.mbt.md), [`storage`](../storage/README.mbt.md) |
| HTTP client, SSE and WebSocket | [`client`](../client/README.mbt.md), [Client boundaries](COMPATIBILITY.md#client-transport-boundaries), [`sse`](../sse/README.mbt.md), [`ws`](../ws/README.mbt.md) |
| HTTP/2, HTTP/3 and TLS | [`http2`](../http2/README.mbt.md), [`quic`](../quic/README.mbt.md), [`server/README.mbt.md`](../server/README.mbt.md), [`server/tls`](../server/tls/README.mbt.md) |
| Metrics, tracing and OTLP | [`observe`](../observe/README.mbt.md), [OTLP access logs](COMPATIBILITY.md#otlp-access-logs) |
| Application tests | [Testing](TESTING.md), [`testkit` API](../testkit/pkg.generated.mbti), `server.ScriptedTransport` in [`server`](../server/README.mbt.md) |

## Develop, generate and operate

- [Development loop](DEVELOPMENT-LOOP.md): regenerate local inputs, run and
  inspect the generated Tasks service, use `dev`, generate SQLite models, and
  preview or rehearse migrations.
- [Production readiness](PRODUCTION-READINESS.md): validation commands and the
  deployment checklist.
- [Security matrix](SECURITY-MATRIX.md) and [Security policy](../SECURITY.md):
  defaults, negative regression coverage and how to report a problem.
- [Linux service](DEPLOY-LINUX.md) and [Container](DEPLOY-CONTAINER.md):
  deployment recipes for the generated Tasks starter.
- [Performance](PERFORMANCE.md): what the benchmarks measure and how to rerun
  them.
- [Releasing](RELEASING.md): release dry runs and the tag checklist.
- [Roadmap](ROADMAP.md): shipped phases and the current Now/Next/Later list.

### Command-line help

Project commands live under `scripts/shanhai.py`. Each subcommand has built-in
help, including all options and safety checks. Run `python3 scripts/shanhai.py
--help` for the list. The main entry points are:

```sh
python3 scripts/shanhai.py new --help
python3 scripts/shanhai.py generate --help
python3 scripts/shanhai.py generate-handler --help
python3 scripts/shanhai.py schema-diff --help
python3 scripts/shanhai.py migrate --help
python3 scripts/shanhai.py dev --help
python3 scripts/shanhai.py inputs --help
python3 scripts/shanhai.py tasks-check --help
python3 scripts/shanhai.py workspace-plan --help
python3 scripts/shanhai.py version
```

`generate`, `schema-diff` and `migrate` accept explicit local SQLite snapshots,
not PostgreSQL or MySQL connection flags. For live PostgreSQL or MySQL table
introspection, call `@postgres.render_table_source` or
`@mysql.render_table_source` as described in the [database
guide](DATABASE.md#generate-a-typed-model-from-sqlite).

`scripts/new-project.sh` is the thin wrapper used for local generation: with
one argument it creates the Tasks API by calling `scripts/new.py`, and with two
arguments it creates a minimal HTTP service without Python or SQLite. The same
starters are available from `scripts/shanhai.py new --starter tasks` and
`--starter minimal`.

## Design notes and history

Current behavior and design records:

- [Routing canonicalization](ROUTING-CANONICALIZATION.md): implemented policy
  for raw-path matching, percent decoding and static paths.
- [Composite keys](COMPOSITE-KEYS-DESIGN.md): implemented for SQLite two-integer
  keys through `@db.Int64PairTable` and generated `composite_table()` models.
  PostgreSQL and MySQL composite keys are not implemented.
- [HTTP response delivery](HTTP-RESPONSE-DELIVERY.md): framing rules for the
  HTTP/1.1 forward-proxy response exchange, including HEAD, 103, 204/304 and
  205 responses.

Proposals that are not implemented in 1.x:

- [PostgreSQL streaming](POSTGRES-STREAMING-DESIGN.md): COPY streams are
  rejected and large results are materialized through row-visiting queries.
- [Precise types](PRECISE-TYPES-DESIGN.md): Decimal, exact date/time and JSON
  scalar types are not provided; drivers return the underlying text.

Historical reviews:

- [Architecture review, December 2026](REVIEW-2026-12.md)
- [Production-readiness audit, 2026-12-08](AUDIT-2026-12-08.md)

For contributing rules and release history, see
[CONTRIBUTING.md](../CONTRIBUTING.md), [CONVENTIONS.md](../CONVENTIONS.md) and
[CHANGELOG.md](../CHANGELOG.md).

## Examples

The [examples directory](../examples) contains small services and fixtures. Most
have a README with build and verification commands. The root README highlights
[selected examples](../README.md#examples); good starting points are
[Tasks](../examples/tasks/README.md),
[catalog view](../examples/catalog_view/README.md),
[OpenAPI fixture](../examples/openapi_fixture/README.md),
[WebSocket client probe](../examples/ws_client_probe/README.md),
[SSE client](../examples/sse_client/README.md),
[SQLite migrations](../examples/sqlite_migrations/README.md),
[SQLite reports](../examples/sqlite_job_counts/README.md),
[OTLP access logs](../examples/otlp_access_logs/README.md) and the
[resource demo](../examples/resource_demo/README.md).
