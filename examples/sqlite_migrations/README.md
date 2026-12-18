# SQLite migration preview

From the framework checkout on Linux with Moon and SQLite available, run:

```sh
python3 examples/sqlite_migrations/verify.py
```

Python creates disposable rollback-journal databases and seeds a migration
ledger independently of Shanhai. The fixture calls
[`shanhai.py migrate`](../../docs/DEVELOPMENT-LOOP.md#preview-pending-sqlite-migrations)
to preview one pending version from explicit SQL files. It checks that output
is deterministic, changing already-applied SQL is refused, and a missing ledger
does not become an empty one. The original SQLite files and migration inputs
remain unchanged; Python independently checks the seeded data and ledger.

The native package here is the CLI's helper, not a standalone application
migration runner. This first fixture only previews; it does not apply any
migration with Shanhai.

## Review and apply to a new disposable copy

```sh
python3 examples/sqlite_migrations/verify_copy.py
```

This fixture creates a SQLite database and migration ledger with Python, runs
the unified CLI's explicit [copy rehearsal](../../docs/DEVELOPMENT-LOOP.md#apply-to-a-new-disposable-copy-after-review),
and independently reads the new file's data, journal mode, and migration
checksums. A review for a different destination, a changed SQL file or source
schema, and repeat publication are rejected. A failing later migration
produces no file. The original SQLite fixture remains byte-identical.

The helper receives only disposable paths in this test. It runs trusted SQL
and is not a SQL sandbox or a production migration workflow.
