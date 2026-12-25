# shanhai/db/schema_codegen

`render_row_source` turns explicit `ColumnSpec` declarations into MoonBit source
for one `GeneratedRow` record. Fields keep declaration order, receive a
`field_` prefix, and use option types for nullable columns. Supported scalar
kinds are `Integer`, `Real`, `Text` and `Blob`.

`RowSourceError` reports empty declarations, invalid column names and duplicate
names. A name must use lowercase ASCII letters, digits or underscores. This
package does not read a database, inspect migration SQL, or write files. Use
`RowTypeName::parse` and `render_named_row_source` to emit different
record names in one package. The checked name must start with an uppercase
ASCII letter and contain only ASCII letters or digits. Reserved MoonBit
type names such as `String`, `Int64`, and `Error` are rejected: the compiler
will not let a package declare those types. Callers must still ensure names
are unique within the destination package.

For a record plus a native row decoder, use `render_row_model_source` with
the same checked name and declarations. The destination package imports
`lztxwd6666/shanhai-web/db` as `@db`. The generated decoder uses exact scalar tags
and unique labels, so a required NULL, missing or duplicate label, or a
different value tag rejects the row. A nullable label accepts SQL NULL.

Use `render_table_model_source` to also preview a `RowType::table_schema()`
factory for SQLite or PostgreSQL typed tables. It uses the same declaration
order and exact row decoder. A table column must start with a letter or
underscore, and the selected key must be a declared nonnullable field. This
does not verify uniqueness or create any database objects.

Use `render_table_model_source_with_writable_columns` when a declaration has
read-only fields. The factory retains the full projection and applies a
validated writable subset; the generator still does not inspect a database.
