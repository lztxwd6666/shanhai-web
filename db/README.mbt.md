# shanhai/db

A SQL driver that speaks the database's own wire protocol or C ABI, with no
third-party MoonBit dependency.

## SQLite

`libsqlite3` is resolved with `dlopen` at first use: no headers at build time,
no `-lsqlite3` at link time.

```moonbit nocheck
let conn = Conn::memory()
conn.exec("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT)")
let insert = conn.prepare("INSERT INTO users (name) VALUES (?)")
insert.execute([Text("ada")])
let select = conn.prepare("SELECT id, name FROM users WHERE name = ?")
let row = select.first([Text("ada")])          // Map[String, Value]?
```

- **Prepared statements only** for anything a request supplies; `exec` is for
  migrations and pragmas.
- **One `Value` type** (`Null` / `Integer` / `Real` / `Text` / `Blob`) with typed
  accessors (`as_int`, `as_text`, `as_blob`, `as_json`).
- **Transactions** via `Conn::transaction`, rolled back with `errdefer` when the
  block raises.
- **Handles cross the C boundary as `Int64`.** MoonBit's `Int` is 32-bit; passing
  a pointer through it truncates and crashes.

`Pool::run` lends a connection and always returns it.

## MySQL / MariaDB

`db/mysql` binds `libmariadb` the same way (`dlopen`, no headers) and speaks the
text protocol. It has its own `Conn`; see its README.

Not yet provided: a query builder, schema migrations, and typed row decoding
into user structs. See [docs/ROADMAP.md](../docs/ROADMAP.md).
