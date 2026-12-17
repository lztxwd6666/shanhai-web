///|
async test "CONNECT preserves bytes after a final success head" {
  let parts = [
    b"HTTP/1.1 103 Early Hints\r\n\r\nHTTP/1.1 200 Connection", b" Established\r\n\r\ntunnel-prefix",
  ]
  let mut next = 0
  let remaining = read_https2_connect_response(limit => {
    let chunk = parts[next]
    assert_true(chunk.length() <= limit)
    next += 1
    Some(chunk)
  })
  assert_eq(remaining, b"tunnel-prefix"[:])
  assert_eq(next, 2)
}

///|
async test "CONNECT refusal stops at the response head" {
  let mut reads = 0
  let refused = try {
    ignore(
      read_https2_connect_response(_ => {
        reads += 1
        Some(b"HTTP/1.1 407 Proxy Authentication Required\r\n\r\n")
      }),
    )
    false
  } catch {
    ClientError::Connect(_) => true
    _ => false
  }
  assert_true(refused)
  assert_eq(reads, 1)
}
