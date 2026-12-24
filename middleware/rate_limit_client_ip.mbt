///|
/// Apply one in-process quota per effective numeric client IP, using caller
/// ticks and a dedicated store. The key omits the source port and treats
/// equivalent spellings in the same address family alike. Forwarding headers
/// are not read: install trusted_proxy first to use its resolved address.
/// A missing or nonnumeric client address returns 403 before the clock or
/// store is read. Quota exhaustion returns 429 and store capacity returns
/// 503; caller tick units do not imply a Retry-After value.
pub fn rate_limit_client_ip(
  store~ : TokenBucketStore,
  now~ : () -> UInt64,
) -> @web.Layer {
  rate_limit_store_by(
    "rate_limit_client_ip",
    store,
    client_ip_bucket_key,
    now,
    _ => 1UL,
  )
}

///|
fn client_ip_bucket_key(req : @web.Request) -> String? {
  guard req.client_addr() is Some(addr) &&
    addr.length() <= MAX_PROXY_TOKEN_BYTES else {
    return None
  }
  guard parse_peer_ip(addr) is Some(ip) else { return None }
  let octets = match ip {
    V4(bytes) | V6(bytes) => bytes
  }
  // Four or sixteen network-order bytes: canonical within each family and
  // distinct between families. No spelling, brackets, or port enters the key.
  Some("ip:" + @util.hex(Bytes::from_array(octets)))
}
