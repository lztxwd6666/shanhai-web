# Read two S3 object listing pages

An independent Python peer on an ephemeral loopback port serves two ordinary
ListObjectsV2 responses and the object named by the second page. It checks the
exact canonical URL for the UTF-8 prefix, the opaque continuation token, and
the final object key. The MoonBit example checks ordered decoded keys, the
terminal page and exact object bytes.

```sh
moon build examples/s3_page --target native --frozen --deny-warn
python3 -B examples/s3_page/check.py _build/native/debug/build/examples/s3_page/s3_page.exe
```

The example uses only synthetic local configuration. This peer verifies the
application workflow and wire targets, not signatures or compatibility with a
specific S3 provider.
