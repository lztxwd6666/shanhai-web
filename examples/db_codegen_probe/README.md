# db_codegen_probe

Internal executable used by [`scripts/load/db_codegen_loopback.py`](../../scripts/load/db_codegen_loopback.py)
to exercise live PostgreSQL/MySQL `render_table_source` output against
disposable loopback tables. It is not a general CLI: `render` creates one
supported table and prints the generated MoonBit source, and `cleanup` drops
it. Connection settings use `SHANHAI_PG_*` and `SHANHAI_MYSQL_*`.
