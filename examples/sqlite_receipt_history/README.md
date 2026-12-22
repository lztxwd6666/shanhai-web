# Combine current and archived receipts

From the checkout with MoonBit and Python 3, run:

```sh
python3 -B examples/sqlite_receipt_history/verify.py
```

The report reads a disposable SQLite file and combines the two newest
current receipts with archived receipts for a selected team. Each
branch projects the same labels explicitly; `union_all_sql` preserves
both copies of a receipt present in both sources. Its outer order is
independent of the current-branch limit. SQLite values are bound.

Python checks the result with two independent selections and confirms
that the database bytes did not change.
