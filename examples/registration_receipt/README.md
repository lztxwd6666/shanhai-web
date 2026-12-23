# Keep one durable receipt for a repeated registration

This small native app accepts
`POST /registrations` with JSON such as
`{"request_id":"conference-042","title":"Café Architecture"}`. The first
submission returns 201 and a receipt. Submit the same ID and exact decoded
title again to receive the same receipt with status 200, including after an
ordinary process restart. An ID already used with a different title returns
409 instead of modifying the existing registration.

The example uses one parameterized SQLite insert with
`ON CONFLICT(request_id) DO NOTHING RETURNING`. The database's unique
constraint decides whether a new receipt is created. If the insert returns
nothing, a parameterized lookup retrieves the stored receipt. The demo has
no deletion, authentication, key expiry or per-user key scope. It does not
implement an HTTP `Idempotency-Key` header or configure automatic retries.
It is not a production registration service.

Use an owned disposable database only. The binary requires an explicit
`REGISTRATION_DB` path and SQLite 3.35 or later for `RETURNING`.
To verify on managed Linux with procfs, build and pass the executable path
printed by Moon to the independent checker:

```sh
moon build examples/registration_receipt --target native --frozen --deny-warn
python3 -B examples/registration_receipt/check.py PATH_TO_REGISTRATION_RECEIPT_EXE
```

The checker starts the binary on owned IPv4 loopback, submits the command,
repeats it normally, then restarts the binary on the same disposable SQLite
file and repeats it once more. It checks identical receipt bytes and
independently reads exactly one persisted row.
