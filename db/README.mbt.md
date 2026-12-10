# shanhai/db

A SQL data-access layer that speaks each database's own wire protocol or C
ABI, with no third-party MoonBit dependency. SQLite and PostgreSQL are
first-class; MySQL/MariaDB is supported through its text protocol.

## SQLite

`libsqlite3` is resolved with `dlopen` at first use: no headers at build time,
no `-lsqlite3` at link time.

```moonbit nocheck
let conn = Conn::memory()
conn.exec("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER)")
let insert = conn.prepare("INSERT INTO users (name, age) VALUES (?, ?)")
insert.execute([Text("ada"), Integer(36L)])
let select = conn.prepare("SELECT id, name FROM users WHERE name = ?")
let row = select.first([Text("ada")])          // Row?
```

- **Prepared statements only** for anything a request supplies; `exec` is for
  migrations and pragmas (SQL up to 16 MiB).
- **One `Value` type** (`Null` / `Integer` / `Real` / `Text` / `Blob`) with
  strict accessors: `as_int` refuses fractional, NaN, and out-of-range reals;
  `as_bool` understands `0/1`, `t/f`, and `true/false`.
- **`Row` keeps every column.** It is ordered, addressable by index
  (`at`) or name (`get`, `get_all`), so two joined `id` columns do not collapse.
  `row_map` is the name-keyed compatibility view.
- **Statements reset themselves** after `execute`/`all`/`first` (and on the
  error path), so one prepared statement can be run repeatedly.
- **Transactions** via `Conn::transaction`, rolled back when the block raises.
- **Opening is production-shaped by default:** `PRAGMA foreign_keys=ON`,
  `journal_mode=WAL` for file databases, `synchronous=NORMAL`, and the busy
  timeout. A closed connection reports `Open("connection is closed")` rather
  than passing a zero handle into SQLite.

`Pool` is bounded by a live-connection counter (not just the idle list), drops
closed connections on release, refuses acquisition after `close`, returns the
body's value from `run`, and pins a `:memory:` pool to one connection because
each connection would otherwise get a private database.

### Query builder and typed tables

```moonbit nocheck
///|
let sql = Select::new("users")
  .columns(["id", "name"])
  .where_eq("name", Text("ada"))
  .order_by("id", Asc)
  .limit(10)
  .to_sql() // Sql { text, params }

///|
let stmt = conn.prepare(sql.text)

///|
let rows = stmt.all(sql.params) // Array[Row]

///|
let users = Table::new(
  name="users",
  id_column="id",
  columns=["id", "name", "age"],
  decode=decode_user,
)

///|
let user = users.find(conn, Integer(1L)) // User?

///|
let id = users.insert(conn, [("name", Text("ada")), ("age", Integer(36L))])
```

Every value is a parameter. The only caller text that reaches SQL is an
identifier, validated as `[A-Za-z_][A-Za-z0-9_]*` (dotted segments allowed);
an injection-shaped name is a `DbError::Invalid`, not a statement.

### Write-side predicates

`Update` and `Delete` accept a `Predicate` when `=` is not enough:

```moonbit nocheck
///|
let sql = Update::new("users")
  .set("deleted_at", Text("now"))
  .where_pred(IsNull("deleted_at"))
  .to_sql()
// UPDATE users SET deleted_at = ? WHERE deleted_at IS NULL
```

`Predicate` has ten operators: `Eq`, `Ne`, `Gt`, `Ge`, `Lt`, `Le`, `Like`,
`In`, `IsNull`, `IsNotNull`. Values stay parameters and columns stay
identifiers, so a predicate cannot become SQL injection. Several predicates on
one statement combine with `AND`. The read side keeps its own ten
`Select::where_*` builders; a predicate is the write-side vocabulary, which
used to be `=` alone.

## PostgreSQL

`db/postgres` implements protocol v3 in MoonBit over the async socket; no
`libpq`. See its README.

## MySQL / MariaDB

`db/mysql` binds `libmariadb` with `dlopen` and speaks the text protocol. It
has its own `Conn`; see its README.

## Migrations

`db.migrate` applies versioned SQL steps in order, one transaction per step.
Each row records the SHA-256 of the SQL it ran, so editing an applied migration
is a `Modified` error instead of silent drift; a pre-checksum table is upgraded
and backfilled in place.
