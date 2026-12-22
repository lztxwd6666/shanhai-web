# Conditional counts in one SQLite report

From the checkout with MoonBit, SQLite and Python 3:

```sh
python3 -B examples/sqlite_job_counts/verify.py
```

`Select::count_matching` places a bound filter inside a measure instead of
filtering all report rows. The typed report reads total, open and overdue
open jobs for each team in one statement. A NULL state does not contribute
to either conditional count; it still contributes to the total. An empty
team returns zeros. Python creates disposable STRICT tables, checks the
same counts independently and verifies the file remains unchanged. Other
database engines are not live-verified by this example.
