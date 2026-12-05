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

## SigV4

The signing is Shanhai's, cross-checked against an independent implementation
and verified end to end against MinIO, which rejects any signature that is one
byte off.

Two compatibility details that decide whether it works at all:

- **`Content-Length` on `PUT`.** MinIO answers `411` without it and will not
  accept a chunked body for an object write.
- **Path-style addressing.** MinIO defaults to `endpoint/bucket/key`; AWS
  defaults to `bucket.endpoint/key`. `S3Config::minio` sets path-style.

## Not yet provided

Multipart upload and presigned URLs. Both are S3-specific and land as methods on
the `S3` client; see [docs/ROADMAP.md](../docs/ROADMAP.md).
