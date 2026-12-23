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

With `Local`, `put` and `get` work with nested keys under an existing root,
but `list(prefix)` only filters the names of immediate entries at that root.
It returns matching file and directory names in lexicographic order. A prefix
such as `avatars/` does not select a directory to walk.

```mbt check
///|
async test "local listings show directory entries, not nested object keys" {
  let root = @fs.tmpdir(prefix="shanhai-storage-guide-")
  defer @fs.remove(root, recursive=true)
  let store = @storage.Local::new(root~)
  @storage.Storage::put(store, "avatars/7.txt", b"avatar")
  assert_eq(@storage.Storage::get(store, "avatars/7.txt"), Some(b"avatar"))
  assert_eq(@storage.Storage::list(store, "avatars"), ["avatars"])
  assert_eq(@storage.Storage::list(store, "avatars/"), [])
}
```

S3 listing prefixes are decoded object key strings, not pre-encoded URL text.
S3 listings decode predefined and numeric XML character references once in
ordinary scalar key text, so a key can be reused in later storage operations.
This is not a general XML parser: it does not handle CDATA, DTDs, or custom
entities or request URL-encoded responses. The generic `Storage::list` still
returns only the first page.

### Explicit S3 pages

`S3::list_page(prefix, now~)` returns an `S3ListPage` with ordered `keys`
and optional `next_token`. Pass the token unchanged as
`continuation_token=` with the same caller-selected prefix and bucket.
Tokens are opaque; do not use one as an object key or pre-encode it.
The caller decides how many pages to request. Each call reads one page with
at most 1000 keys, a 16 MiB XML body, a 1024-byte prefix and an 8192-byte
decoded continuation token.

See the [owned loopback example](../examples/s3_page/README.md)
and the [ListObjectsV2 API](https://docs.aws.amazon.com/AmazonS3/latest/API/API_ListObjectsV2.html).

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

To finish a two-part upload, start it with `S3::create_multipart`, upload
both numbered parts, then complete it. `MultipartUpload` is a type in the
`lztxwd6666/shanhai-web/storage` package, not nested under `S3`.

```mbt check
///|
pub async fn upload_two_parts(
  s3 : @storage.S3,
  key : String,
  part1 : BytesView,
  part2 : BytesView,
  now : String,
) -> Unit raise @storage.StorageError {
  let upload = s3.create_multipart(key, now~)
  @storage.MultipartUpload::upload_part(s3, upload, 1, part1, now~)
  @storage.MultipartUpload::upload_part(s3, upload, 2, part2, now~)
  @storage.MultipartUpload::complete(s3, upload, now~)
}
```

Amazon S3 can finish processing after sending HTTP 200. An embedded
`Error` response document is reported as `StorageError::Refused`; HTTP 200
alone does not establish that completion succeeded. This call does not retry.

To abandon an upload that is still in progress, abort it **instead of**
completing it:

```mbt check
///|
pub async fn abandon_upload(
  s3 : @storage.S3,
  upload : @storage.MultipartUpload,
  now : String,
) -> Unit raise @storage.StorageError {
  @storage.MultipartUpload::abort(s3, upload, now~)
}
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
moon test --package lztxwd6666/shanhai-web/storage --target native
```

With an explicit endpoint, missing settings or a failed request fail the suite
instead of silently skipping. Without one, the optional local MinIO fixture is
used if reachable.
