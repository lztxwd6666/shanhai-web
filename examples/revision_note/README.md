# Edit a note with a revision

This loopback-only example starts with one SQLite note. Read
`GET /notes/1` to get the current title and revision. Send the observed
revision and new title as JSON to `PUT /notes/1`, for example
`{"title":"Café plan","revision":1}`. The successful response contains the
new title and revision 2. The next edit uses revision 2.

The app uses one parameterized `UPDATE ... WHERE id = ? AND revision = ?
RETURNING ...` statement. It does not read a row first and then overwrite it
without checking the revision. If no row matches, the edit returns 409 with
`revision_conflict`; the caller can fetch the current record and reconcile.
This demo does not distinguish a missing row from a revision mismatch on
PUT. Title validation stays in the handler.

GET and a successful PUT return the same strong ETag for the same note
revision, for example `"note-1-r2"`. This only models stable representations
within this demo, where every edit increments the revision; the edit
precondition is the typed JSON field, not HTTP `If-Match`. The example has
no authentication, is not a production service, and accepts only an
explicit `REVISION_NOTE_DB` path. Use a fresh disposable database only.
SQLite 3.35 or newer is required for `RETURNING`.

From the checkout on Linux, build and verify using the executable path
printed by Moon:

```sh
moon build examples/revision_note --target native --frozen --deny-warn
python3 -B examples/revision_note/check.py PATH_TO_REVISION_NOTE_EXE
```

The fixture owns the IPv4 listener and its SQLite file. It independently
checks two successful edits, matching GET representations and validators,
and exact persisted values at revisions 2 and 3.
