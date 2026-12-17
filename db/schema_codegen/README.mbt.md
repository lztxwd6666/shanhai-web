# shanhai/db/schema_codegen

`render_row_source` turns explicit `ColumnSpec` declarations into MoonBit source
for one `GeneratedRow` record. Fields keep declaration order, receive a
`field_` prefix, and use option types for nullable columns. Supported scalar
kinds are `Integer`, `Real`, `Text` and `Blob`.

`RowSourceError` reports empty declarations, invalid column names and duplicate
names. A name must use lowercase ASCII letters, digits or underscores. This
package does not read a database, inspect migration SQL, write files, or
generate decoders. Put separately generated records in separate packages to
avoid a duplicate `GeneratedRow` type name.
