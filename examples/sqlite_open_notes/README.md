# Count open notes without losing empty projects

Run from a checkout with MoonBit, SQLite, and Python 3:

```sh
python3 -B examples/sqlite_open_notes/verify.py
```

The verifier creates a disposable SQLite file and runs the typed report.
It prints the open-note count for each project in a selected team. Using
`left_join_as_filter` puts the note state in the join's `ON` clause.
`COUNT(n.id)` then returns zero for projects with only closed notes or
no notes. Putting the state condition in `WHERE` would drop those
projects. All values are bound; the report opens the database read-only.

Python independently computes the expected counts via a correlated
subquery and verifies that the database bytes are unchanged.
