# Validate an assignment before updating a review queue

Run from the checkout with MoonBit, SQLite and Python 3:

```sh
python3 -B examples/sqlite_review_queue/verify.py
```

The typed table validates the reviewer field, then updates unassigned items
for one team if they are ready **or** urgent. The validator sees only the
assignment, not the eligibility fields. The grouped filter stays in the
bound SQL update, so other teams, ineligible items, and previously
assigned items are unchanged. The fixture checks the affected count and
independently reads the exact rows from the disposable SQLite file.
