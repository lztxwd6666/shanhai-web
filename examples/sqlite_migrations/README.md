# SQLite migration preview

From the framework checkout on Linux with Moon and SQLite available, run:

```sh
python3 examples/sqlite_migrations/verify.py
```

Python creates disposable rollback-journal databases and seeds a migration
ledger independently of Shanhai. The fixture calls
[`shanhai.py migrate`](../../docs/DEVELOPMENT-LOOP.md#preview-pending-sqlite-migrations)
to preview one pending version from explicit SQL files. It checks that output
is deterministic, changing already-applied SQL is refused, and a populated
schema still requires a ledger. On a valid SQLite file with no main schema
objects, standalone preview reports every step pending without creating a
ledger. The original SQLite files and migration inputs
remain unchanged; Python independently checks the seeded data and ledger.
A separate disposable fixture replaces the named database after capture and
checks that the CLI fails without printing the old pending list. A fresh
preview of the replacement reports no pending versions.

The native package here is the CLI's helper, not a standalone application
migration runner. This first fixture only previews; it does not apply any
migration with Shanhai.

For the application's ordinary library path, run
`python3 -B examples/sqlite_migrations/verify_nul_sql.py`. The fixture makes a
private runner that reads two SQL files and calls `@db.run`. Independent SQLite
readback confirms an embedded-NUL migration is rejected without applying its
prefix or recording its version; a clean retry applies both statements and
records their complete checksum. The original snapshot and SQL files never
change.

## Review and apply to a new disposable copy

```sh
python3 examples/sqlite_migrations/verify_copy.py
```

The first scenario starts with an independently initialized empty SQLite file.
It reviews and applies the first two steps to a new file, verifies rows and
ledger checksums, and leaves the original unchanged. A comment-only edit
changes that pending SQL checksum, not its version or name. The stale review
is refused, and the updated review produces the expected rows. A failing
second step does not publish a copy.

Another scenario creates a database and migration ledger with Python, runs
the unified CLI's explicit [copy rehearsal](../../docs/DEVELOPMENT-LOOP.md#apply-to-a-new-disposable-copy-after-review),
and independently reads the new file's data, journal mode, and migration
checksums. A review for a different destination, a changed SQL file or source
schema, and repeat publication are rejected. A failing later migration
produces no file. The fixture also verifies that forward apply refuses a copy
with a pre-existing orphan and publishes the matching valid control. The
original SQLite fixtures remain byte-identical. To verify
a project-local Moon installation, run the fixture by absolute path from that
project with its relative `PATH` and `MOON_HOME` settings. The subprocess
inherits that working directory for both review and apply.

The helper receives only disposable paths in this test. It runs trusted SQL
and is not a SQL sandbox or a production migration workflow.

Run `python3 -B examples/sqlite_migrations/verify_forward_views.py` to check
the final view-preparation gate. A reviewed `DROP TABLE` can leave a dependent
view unreadable even when SQLite quick_check passes. Apply refuses that copy
without changing the source or publishing a ledger. A full plan with a later
step that repairs the view succeeds, and Python reads the repaired view,
unchanged application row and complete migration checksums independently.
Only final main views are prepared; the gate does not execute them, triggers,
or application-defined functions. A view that cannot prepare with this local
SQLite runtime prevents publication, not read-only review. This is not full
dependency validation.

The [schema-diff fixture](verify_schema_diff.py) proves why matching column
metadata is not enough: moving `COLLATE NOCASE` changes which column matches
a case-insensitive search. The CLI refuses that target and emits reproducible
SQL for the actual one-column addition without modifying either snapshot.
`python3 -B scripts/test_schema_diff.py` (from the checkout) also replays the
CLI's quoted `"label" TEXT` and `"order" INTEGER NOT NULL DEFAULT 0` additions
into new files, then checks the exact catalog and existing rows. A new
`COLLATE` clause is still refused.

`python3 -B examples/sqlite_migrations/verify_schema_diff_underscore.py`
uses ordinary leading-underscore table and column names already supported
by the SQLite model generator. It exports both schemas, rehearses the exact
one-column addition against the desired catalog, checks the regenerated
model, compiles and updates a typed row, and independently reads the result
and migration checksums. Both input snapshots remain unchanged.

## Reuse a versioned migration manifest

`python3 -B examples/sqlite_migrations/verify_plan.py` seeds a disposable
SQLite ledger, compares explicit flags with a relative manifest from a
different working directory, checks identical preview and review JSON, then
applies the same digest to a new copy. Python checks the persisted row and
both SQL checksums, leaving the source unchanged. This uses the same
copy-only approval contract, not in-place migration.

## Rehearse reversing a column rename on a new copy

A reviewed copy can rehearse one caller-declared column rename and remove the
latest verified migration from the copy's ledger. Use the complete forward
plan, including the original SQL files. The CLI does **not** execute those
files during a rename rehearsal, infer their inverse, or accept arbitrary
down SQL. It only runs the displayed, structured rename. The latest forward
file must contain only the matching `ALTER TABLE ... RENAME COLUMN ... TO ...`
in the opposite direction, optionally qualified with `main`. Simple names
may be bare or double-quoted. Whitespace and one terminal semicolon are
accepted, but comments and additional statements are not. This prevents
making a compound step pending after undoing only part of it.

```sh
python3 scripts/shanhai.py migrate --sqlite ./forward.sqlite3 \
  --step 2 First ./first.sql --step 5 Rename ./rename.sql \
  --reverse-rename 5 notes title label --review-copy ./rehearsal.sqlite3

python3 scripts/shanhai.py migrate --sqlite ./forward.sqlite3 \
  --step 2 First ./first.sql --step 5 Rename ./rename.sql \
  --reverse-rename 5 notes title label --apply-copy ./rehearsal.sqlite3 \
  --approve-review REVIEW_SHA256
```

Use simple ASCII identifiers and an ordinary column in an ordinary main-schema
table. The destination column must not exist; the migration ledger must have
no triggers or incoming foreign keys. The approved checksum binds the snapshot,
forward plan, destination, selected version, and exact rename. The source
stays untouched. Use a trusted, quiescent snapshot and a destination directory
you control. The result makes the removed migration pending again and is
for rehearsal only, not production rollback or in-place migration.

Before publishing, reverse rename applies the same main-schema foreign-key
and writable `quick_check(1)` gates as forward apply and reverse index.
Run `python3 -B examples/sqlite_migrations/verify_rename_integrity.py` to
check two independently seeded legacy snapshots (a missing parent and a
CHECK violation) and a valid control. Review itself does not test row integrity.

Run `python3 -B examples/sqlite_migrations/verify_rename.py` to exercise the CLI
and verify the schema, data, and retained ledger with Python SQLite. The
fixture then reviews a forward plan ending at the reversed version and
reapplies it to a fourth file. It checks that the original rename
checksum is restored, the later migration remains pending, and none of
the input snapshots change. The rehearsal generates a model from the original
STRICT table and checks `generate --diff` across all copies: the rename changes
`field_label` to `field_title`, the reversal clears the diff, and forward
replay reproduces the same diff bytes. The comparisons leave the model and
database files unchanged.

## Rehearse removing one latest ordinary index

A second bounded inverse is available when the latest verified migration
consists of one ordinary, non-unique, non-partial, single ascending-column
`CREATE INDEX`. Give the same full forward plan and the selected version,
table, index and column. For example, for `CREATE INDEX notes_title_idx ON
notes(title)` at version 5:

```sh
python3 scripts/shanhai.py migrate --sqlite ./forward.sqlite3 \
  --step 2 First ./first.sql --step 5 Index ./index.sql \
  --reverse-index 5 notes notes_title_idx title --review-copy ./without-index.sqlite3

python3 scripts/shanhai.py migrate --sqlite ./forward.sqlite3 \
  --step 2 First ./first.sql --step 5 Index ./index.sql \
  --reverse-index 5 notes notes_title_idx title --apply-copy ./without-index.sqlite3 \
  --approve-review REVIEW_SHA256
```

Review reports the exact generated `DROP INDEX main."notes_title_idx"` and
the captured catalog creation statement. Approval binds the source snapshot,
complete forward plan, source and destination paths, and structured inverse.
The latest verified ledger row and exact simple creation statement must match.
Only the generated inverse is executed on the private working copy; it is
checked for index removal, ledger consistency, foreign keys and quick_check
before exclusive new-file publication. Main views must also prepare in the
reviewer's read-only connection before removal, and again in the working
transaction after removal. For example, a view using `INDEXED BY` on the
removed index prevents publication even when quick_check reports success.
A read-only review validates the existing catalog, not the result of executing
the inverse; apply can still refuse it. The checks do not run the views,
triggers or application-defined functions or certify other dependencies.
If any view cannot prepare with the local SQLite runtime, rehearsal stops.
A successful reversal makes the migration pending again.
No arbitrary down SQL, unique/partial/expression indexes, in-place rollback,
or production database is supported.

Run `python3 -B examples/sqlite_migrations/verify_index_reversal.py` for the
independent disposable SQLite workflow: real forward index creation, stale
approval refusal, reviewed inverse, exact unchanged data and input bytes,
then forward replay restoring the index and original checksum. A view with
quotes in its catalog name remains queryable throughout an ordinary inverse.
Separate fixtures refuse both an already-unreadable view during review and a
view that relies on the removed index during apply, preserving the input ledger,
data and bytes without publishing a destination.


For a normal application dependency check, run
`python3 -B examples/sqlite_migrations/verify_rename_dependencies.py`.
It checks a stable catalog view and an insert-audit trigger across an
approved forward rename, a reviewed reversal, and forward replay, all on
disposable copies. Python verifies the ledger and existing rows, then
uses private in-memory checks to exercise the view and trigger with a
new bound insert. This is a fixture for supported SQLite behavior, not
an assertion that every dependency can be rewritten.
