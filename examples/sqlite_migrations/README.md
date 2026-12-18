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

The native package here is the CLI's helper, not an application migration
runner. It reads the private snapshot and calls the existing database
preview. This example does not apply any migration with Shanhai.
