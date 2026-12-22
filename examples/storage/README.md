# storage

Object storage behind the `Storage` trait, wired the way a service does it: the
handlers take a `&Storage` and do not know whether the bytes are on local disk,
in MinIO, or in S3.

```bash
moon run examples/storage --target native
```

The example creates `./uploads` relative to its working directory on first
run. Set `SHANHAI_STORAGE_DIR` to use another directory. Missing parents are
created as needed, and an existing directory and its contents are reused.
If the directory can't be created, for example because the path is a file,
the program prints the path and exits before opening a listener.
An invalid server setting such as a nonnumeric `SHANHAI_PORT` also exits nonzero before binding.

The default port is 8082 (`SHANHAI_PORT` overrides it). This example writes
to local disk and needs no storage server.

## Routes

| Method | Path | Behavior |
|---|---|---|
| `PUT` | `/files/{key}` | stores up to 8 MiB; `204` on success, `413` above the limit, `400` on a bad key |
| `GET` | `/files/{key}` | returns the bytes, `404` when absent |
| `POST` | `/upload-preview` | accepts one multipart file in a 64 KiB body and returns its field, display filename and byte count without saving it |

The example buffers the upload and sets `body_limit` on the `PUT` route.
The server rejects an oversized request before the storage handler runs, so
it does not replace an existing file.

## Verify

```console
$ curl -X PUT --data-binary 'hello storage' -i http://127.0.0.1:8082/files/hello.txt
HTTP/1.1 204 No Content
$ curl http://127.0.0.1:8082/files/hello.txt
hello storage
$ curl -i http://127.0.0.1:8082/files/missing.txt
HTTP/1.1 404 Not Found
$ curl -X PUT --data-binary 'x' -i 'http://127.0.0.1:8082/files/..%2Fescape.txt'
HTTP/1.1 400 Bad Request
```

The last check matters: a key that tries to climb out of the root is rejected,
not resolved. The stored file is plain `hello.txt` under the root.

The independent `scripts/load/storage_example.py` checks the PUT/GET sequence
and sends a valid multipart file named `notes; December.txt`. It verifies the
exact filename and byte count in the JSON preview and confirms that no file
was created for the preview.

```sh
moon build examples/storage --target native --release --target-dir _build/storage_example
python3 -B scripts/load/storage_example.py
```

Run the directory setup, round-trip, and upload limit tests with
`moon test examples/storage --target native`.
