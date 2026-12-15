# shanhai/storage

Object storage behind one interface, with a filesystem backend and an
S3-compatible client.

```moonbit nocheck
// A deployment without an object store.
let store = Local::new(root="/var/lib/app/uploads")
Storage::put(store, "avatars/7.png", png)

// MinIO, R2, B2, or S3.
let s3 = S3::new(S3Config::minio(
  endpoint="http://127.0.0.1:9000",
  bucket="uploads",
  access_key="...",
  secret_key="...",
))
S3::put(s3, "avatars/7.png", png, now=@util.now_amz())
```

## Backends

| Backend | Notes |
|---|---|
| `Local` | one directory; keys cannot escape the root |
| `S3` | path-style for MinIO; virtual-hosted for AWS by setting `path_style=false` |

The local backend lists matching top-level names in lexicographic order.
It does not recurse into subdirectories.

## SigV4

The signing is Shanhai's, cross-checked against an independent implementation
and verified end to end against MinIO, which rejects any signature that is one
byte off.

Two compatibility details that decide whether it works at all:

- **`Content-Length` on `PUT`.** MinIO answers `411` without it and will not
  accept a chunked body for an object write.
- **Path-style addressing.** MinIO defaults to `endpoint/bucket/key`; AWS
  defaults to `bucket.endpoint/key`. `S3Config::minio` sets path-style.

## Multipart upload

For an object larger than a single `PUT` should carry:

```moonbit nocheck
let upload = S3::create_multipart(s3, key, now~)
S3::MultipartUpload::upload_part(s3, upload, 1, part1, now~)
S3::MultipartUpload::upload_part(s3, upload, 2, part2, now~)
S3::MultipartUpload::complete(s3, upload, now~)
// Or abandon it: no object is created.
S3::MultipartUpload::abort(s3, upload, now~)
```

Parts may be uploaded in any order and are concatenated by part number. S3
requires every part except the last to be at least 5 MiB
(`EntityTooSmall` otherwise), and the completion request must list each part's
ETag exactly as the store returned it.

## Presigned URLs

For a browser that must upload or download without holding the secret key:

```moonbit nocheck
///|
let url = s3.presign_get(key, now~, expires_s=300)

///|
let upload_url = s3.presign_put(key, now~, expires_s=300)
```

The signature lives in the query string, so the URL is enough. A presigned `PUT`
still needs a `Content-Length` from the client (a browser sends it; MinIO answers
`411` without it).

## Storage as a dependency

`S3` implements `Storage`, so a handler written against `&Storage` works with a
local directory or an object store unchanged:

```moonbit nocheck
///|
fn routes(store : &Storage) -> @web.App {
  ...
}
```

See `examples/storage` for the route-factory wiring.

## Check a real S3-compatible service

Provide a disposable bucket and credentials allowed to list test keys and write, read and delete test
objects. The tests only touch unique keys under `shanhai-live-test/`. Export
`SHANHAI_S3_ENDPOINT`, `SHANHAI_S3_TEST_BUCKET`, `SHANHAI_S3_TEST_ACCESS_KEY` and
`SHANHAI_S3_TEST_SECRET_KEY` in the process environment, then run:

```sh
moon test --package shanhai/shanhai/storage --target native
```

With an explicit endpoint, missing settings or a failed request fail the suite
instead of silently skipping. Without one, the optional local MinIO fixture is
used if reachable.
