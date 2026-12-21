///|
/// Explicit trusted-proxy configuration.
///
/// Only socket peers that match one of `proxies` (an IP address or CIDR) may
/// contribute `Forwarded` / `X-Forwarded-*` data. By default no forwarding
/// header is trusted, and `forwarded_proto` / `forwarded_host` are opt-in.
pub struct TrustedProxyConfig {
  proxies : Array[String]
  forwarded_proto : Bool
  forwarded_host : Bool
}

///|
/// Build a trusted-proxy configuration from IP addresses or CIDRs.
pub fn TrustedProxyConfig::new(proxies~ : Array[String]) -> TrustedProxyConfig {
  { proxies: proxies.copy(), forwarded_proto: false, forwarded_host: false, }
}

///|
/// Opt into reading `X-Forwarded-Proto` / RFC 7239 `proto`.
pub fn TrustedProxyConfig::forwarded_proto(
  self : TrustedProxyConfig,
  enabled : Bool,
) -> TrustedProxyConfig {
  { ..self, forwarded_proto: enabled, }
}

///|
/// Opt into reading `X-Forwarded-Host` / RFC 7239 `host`.
pub fn TrustedProxyConfig::forwarded_host(
  self : TrustedProxyConfig,
  enabled : Bool,
) -> TrustedProxyConfig {
  { ..self, forwarded_host: enabled, }
}

///|
/// A parsed IPv4 or IPv6 address as network-order bytes.
priv enum ProxyIp {
  V4(FixedArray[Byte])
  V6(FixedArray[Byte])
}

///|
priv struct TrustedCidr {
  ip : ProxyIp
  prefix : Int32
}

///|
priv struct ForwardedHop {
  ip : ProxyIp
  text : String
}

///|
const MAX_PROXY_HEADER_BYTES : Int32 = 8192

///|
const MAX_PROXY_HOPS : Int32 = 32

///|
const MAX_PROXY_TOKEN_BYTES : Int32 = 64

///|
/// Resolve the effective client address from explicit trusted proxies.
///
/// When the socket peer matches a configured proxy address/CIDR, the layer
/// parses `Forwarded` (RFC 7239, preferred) or `X-Forwarded-For`, walks the
/// chain from the nearest hop right to left skipping trusted proxies, and
/// stores the first untrusted address for `Request::client_addr()`. Without a
/// trusted peer the forwarding headers are ignored and `client_addr()` falls
/// back to `Request::peer_addr()`.
///
/// `X-Forwarded-Proto` / `X-Forwarded-Host` (or RFC 7239 `proto` / `host`)
/// populate `Request::client_proto()` / `Request::client_host()` only when
/// enabled in the configuration. Malformed or overlong headers are ignored
/// within bounded limits.
///
/// An empty proxy list is a valid no-op (trust nobody); any invalid
/// address/CIDR returns `None`.
pub fn trusted_proxy(config~ : TrustedProxyConfig) -> @web.Layer? {
  let trusted : Array[TrustedCidr] = []
  for entry in config.proxies {
    match parse_cidr(entry) {
      Some(cidr) => trusted.push(cidr)
      None => return None
    }
  }
  Some(
    @web.Layer::new("trusted_proxy", (req, next) => {
      if req.peer_addr() is Some(peer) {
        match parse_peer_ip(peer) {
          Some(peer_ip) if is_trusted(peer_ip, trusted) =>
            match resolve_forwarded(req, config, trusted) {
              Some((client, proto, host)) => {
                req.extensions().set(@web.CLIENT_ADDR_KEY, client)
                if proto is Some(value) {
                  req.extensions().set(@web.CLIENT_PROTO_KEY, value)
                }
                if host is Some(value) {
                  req.extensions().set(@web.CLIENT_HOST_KEY, value)
                }
              }
              None => ()
            }
          _ => ()
        }
      }
      next.call_or_error(req)
    }),
  )
}

///|
fn is_trusted(ip : ProxyIp, trusted : Array[TrustedCidr]) -> Bool {
  for cidr in trusted {
    if cidr_matches(ip, cidr) {
      return true
    }
  }
  false
}

///|
fn cidr_matches(ip : ProxyIp, cidr : TrustedCidr) -> Bool {
  match (ip, cidr.ip) {
    (V4(a), V4(b)) => bytes_match_prefix(a, b, cidr.prefix)
    (V6(a), V6(b)) => bytes_match_prefix(a, b, cidr.prefix)
    _ => false
  }
}

///|
fn bytes_match_prefix(
  a : FixedArray[Byte],
  b : FixedArray[Byte],
  prefix : Int32,
) -> Bool {
  let full = prefix / 8
  let rem = prefix % 8
  for i in 0..<full {
    if a[i] != b[i] {
      return false
    }
  }
  if rem > 0 {
    let mask = (0xFF << (8 - rem)) & 0xFF
    if (a[full].to_int() & mask) != (b[full].to_int() & mask) {
      return false
    }
  }
  true
}

///|
fn parse_cidr(text : String) -> TrustedCidr? {
  let trimmed = text.trim().to_owned()
  let bytes = @utf8.encode(trimmed)
  let n = bytes.length()
  if n == 0 {
    return None
  }
  let mut slash = -1
  for i in 0..<n {
    if bytes[i] == b'/' {
      if slash >= 0 {
        return None
      }
      slash = i
    }
  }
  let ip_end = if slash < 0 { n } else { slash }
  let ip_text = @utf8.decode_lossy(bytes[:ip_end])
  let ip = match parse_ip_any(ip_text) {
    Some(ip) => ip
    None => return None
  }
  let prefix = if slash < 0 {
    match ip {
      V4(_) => 32
      V6(_) => 128
    }
  } else {
    let prefix_text = @utf8.decode_lossy(bytes[slash + 1:])
    if prefix_text.length() == 0 || prefix_text.length() > 3 {
      return None
    }
    let mut value = 0
    for c in prefix_text {
      if c < '0' || c > '9' {
        return None
      }
      value = value * 10 + (c.to_int() - '0'.to_int())
    }
    value
  }
  match ip {
    V4(_) => if prefix < 0 || prefix > 32 { return None }
    V6(_) => if prefix < 0 || prefix > 128 { return None }
  }
  Some({ ip, prefix, })
}

///|
fn parse_ip_any(text : String) -> ProxyIp? {
  let bytes = @utf8.encode(text)
  let mut has_colon = false
  for i in 0..<bytes.length() {
    if bytes[i] == b':' {
      has_colon = true
    }
  }
  if has_colon {
    parse_ipv6_text(text)
  } else {
    parse_ipv4_text(text)
  }
}

///|
fn parse_ipv4_text(text : String) -> ProxyIp? {
  let bytes = @utf8.encode(text)
  match parse_ipv4_bytes(bytes, 0, bytes.length()) {
    Some(ip) => Some(V4(ip))
    None => None
  }
}

///|
fn parse_ipv4_bytes(
  bytes : Bytes,
  start : Int32,
  end : Int32,
) -> FixedArray[Byte]? {
  let out = FixedArray::make(4, b'\x00')
  let mut part = 0
  let mut value = 0
  let mut digits = 0
  for i in start..<end {
    let c = bytes[i]
    if c == b'.' {
      if part >= 3 || digits == 0 {
        return None
      }
      out[part] = value.to_byte()
      part = part + 1
      value = 0
      digits = 0
    } else if c >= b'0' && c <= b'9' {
      if digits >= 3 {
        return None
      }
      if digits == 0 && c == b'0' && i + 1 < end && bytes[i + 1] != b'.' {
        return None
      }
      value = value * 10 + (c.to_int() - b'0'.to_int())
      if value > 255 {
        return None
      }
      digits = digits + 1
    } else {
      return None
    }
  }
  if part != 3 || digits == 0 {
    return None
  }
  out[3] = value.to_byte()
  Some(out)
}

///|
fn parse_ipv6_text(text : String) -> ProxyIp? {
  let bytes = @utf8.encode(text)
  let n = bytes.length()
  if n < 2 || n > 45 {
    return None
  }
  let mut double_at = -1
  let mut i = 0
  while i < n {
    if bytes[i] == b':' {
      let run_start = i
      while i < n && bytes[i] == b':' {
        i = i + 1
      }
      let run = i - run_start
      if run > 2 {
        return None
      }
      if run == 2 {
        if double_at >= 0 {
          return None
        }
        double_at = run_start
      }
    } else {
      let c = bytes[i]
      let ok = (c >= b'0' && c <= b'9') ||
        (c >= b'a' && c <= b'f') ||
        (c >= b'A' && c <= b'F') ||
        c == b'.'
      if !ok {
        return None
      }
      i = i + 1
    }
  }
  let mut left : Array[Int32] = []
  let mut right : Array[Int32] = []
  if double_at < 0 {
    if bytes[0] == b':' || bytes[n - 1] == b':' {
      return None
    }
    match parse_ipv6_side(bytes, 0, n, true) {
      Some(groups) => {
        if groups.length() != 8 {
          return None
        }
        left = groups
      }
      None => return None
    }
  } else {
    if double_at > 0 && bytes[double_at - 1] == b':' {
      return None
    }
    match parse_ipv6_side(bytes, 0, double_at, false) {
      Some(groups) => left = groups
      None => return None
    }
    match parse_ipv6_side(bytes, double_at + 2, n, true) {
      Some(groups) => right = groups
      None => return None
    }
    if left.length() + right.length() >= 8 {
      return None
    }
  }
  let groups : Array[Int32] = []
  for g in left {
    groups.push(g)
  }
  let fill = 8 - left.length() - right.length()
  for _ in 0..<fill {
    groups.push(0)
  }
  for g in right {
    groups.push(g)
  }
  let out = FixedArray::make(16, b'\x00')
  for idx, g in groups {
    out[idx * 2] = ((g >> 8) & 0xFF).to_byte()
    out[idx * 2 + 1] = (g & 0xFF).to_byte()
  }
  Some(V6(out))
}

///|
/// Parse one side of an IPv6 address. `allow_v4` controls whether the final
/// token may be an embedded dotted-quad IPv4 address.
fn parse_ipv6_side(
  bytes : Bytes,
  start : Int32,
  end : Int32,
  allow_v4 : Bool,
) -> Array[Int32]? {
  let groups : Array[Int32] = []
  if start == end {
    return Some(groups)
  }
  let mut pos = start
  while pos < end {
    let mut colon = -1
    for j in pos..<end {
      if bytes[j] == b':' {
        colon = j
        break
      }
    }
    let token_end = if colon < 0 { end } else { colon }
    if token_end == pos {
      return None
    }
    let token = @utf8.decode_lossy(bytes[pos:token_end])
    let mut has_dot = false
    let token_bytes = @utf8.encode(token)
    for j in 0..<token_bytes.length() {
      if token_bytes[j] == b'.' {
        has_dot = true
      }
    }
    if has_dot {
      if !allow_v4 || colon >= 0 {
        return None
      }
      match parse_ipv4_bytes(token_bytes, 0, token_bytes.length()) {
        Some(v4) => {
          groups.push(v4[0].to_int() * 256 + v4[1].to_int())
          groups.push(v4[2].to_int() * 256 + v4[3].to_int())
        }
        None => return None
      }
    } else {
      if token.length() < 1 || token.length() > 4 {
        return None
      }
      let mut value = 0
      for c in token {
        let digit = if c >= '0' && c <= '9' {
          c.to_int() - '0'.to_int()
        } else if c >= 'a' && c <= 'f' {
          c.to_int() - 'a'.to_int() + 10
        } else if c >= 'A' && c <= 'F' {
          c.to_int() - 'A'.to_int() + 10
        } else {
          return None
        }
        value = value * 16 + digit
      }
      groups.push(value)
    }
    if colon < 0 {
      break
    }
    pos = colon + 1
    if pos >= end {
      return None
    }
  }
  Some(groups)
}

///|
fn parse_port(text : String) -> Bool {
  if text.length() == 0 || text.length() > 5 {
    return false
  }
  let mut value = 0
  for c in text {
    if c < '0' || c > '9' {
      return false
    }
    value = value * 10 + (c.to_int() - '0'.to_int())
  }
  value <= 65535
}

///|
/// Parse a peer address (`ip:port` or `[ipv6]:port`) into its IP part.
fn parse_peer_ip(text : String) -> ProxyIp? {
  let trimmed = text.trim().to_owned()
  let bytes = @utf8.encode(trimmed)
  let n = bytes.length()
  if n == 0 {
    return None
  }
  if bytes[0] == b'[' {
    let mut close = -1
    for i in 1..<n {
      if bytes[i] == b']' {
        close = i
        break
      }
    }
    if close < 0 {
      return None
    }
    if close + 1 < n {
      if bytes[close + 1] != b':' ||
        !parse_port(@utf8.decode_lossy(bytes[close + 2:])) {
        return None
      }
    }
    return parse_ip_any(@utf8.decode_lossy(bytes[1:close]))
  }
  // Count colons; one colon means IPv4:port, more means a bare IPv6 peer.
  let mut colons = 0
  let mut colon_at = -1
  for i in 0..<n {
    if bytes[i] == b':' {
      colons = colons + 1
      colon_at = i
    }
  }
  if colons == 1 {
    if !parse_port(@utf8.decode_lossy(bytes[colon_at + 1:])) {
      return None
    }
    return parse_ip_any(@utf8.decode_lossy(bytes[:colon_at]))
  }
  parse_ip_any(trimmed)
}

///|
/// Parse one forwarding token (`192.0.2.1`, `192.0.2.1:8080`,
/// `[2001:db8::1]:4711`, `2001:db8::1`) into its IP and bare address text.
fn parse_forwarded_token(raw : String) -> (ProxyIp, String)? {
  let text = raw.trim().to_owned()
  if text.length() == 0 || text.length() > MAX_PROXY_TOKEN_BYTES {
    return None
  }
  let bytes = @utf8.encode(text)
  let n = bytes.length()
  if bytes[0] == b'[' {
    let mut close = -1
    for i in 1..<n {
      if bytes[i] == b']' {
        close = i
        break
      }
    }
    if close < 0 {
      return None
    }
    if close + 1 < n {
      if bytes[close + 1] != b':' ||
        !parse_port(@utf8.decode_lossy(bytes[close + 2:])) {
        return None
      }
    }
    let inner = @utf8.decode_lossy(bytes[1:close])
    match parse_ip_any(inner) {
      Some(ip) => Some((ip, inner))
      None => None
    }
  } else {
    // Count colons to distinguish IPv4[:port] from a bare IPv6 address.
    let mut colons = 0
    let mut colon_at = -1
    for i in 0..<n {
      if bytes[i] == b':' {
        colons = colons + 1
        colon_at = i
      }
    }
    if colons == 1 && text.contains(".") {
      if !parse_port(@utf8.decode_lossy(bytes[colon_at + 1:])) {
        return None
      }
      let host = @utf8.decode_lossy(bytes[:colon_at])
      match parse_ipv4_text(host) {
        Some(ip) => Some((ip, host))
        None => None
      }
    } else if colons == 0 {
      match parse_ipv4_text(text) {
        Some(ip) => Some((ip, text))
        None => None
      }
    } else {
      match parse_ipv6_text(text) {
        Some(ip) => Some((ip, text))
        None => None
      }
    }
  }
}

///|
/// Split on `sep` outside double-quoted strings. Returns `None` for an
/// unterminated quote or trailing escape so malformed input is ignored.
fn split_unquoted(text : String, sep : Byte) -> Array[String]? {
  let bytes = @utf8.encode(text)
  let parts : Array[String] = []
  let mut start = 0
  let mut in_quotes = false
  let mut escaped = false
  for i in 0..<bytes.length() {
    let b = bytes[i]
    if escaped {
      escaped = false
      continue
    }
    if in_quotes && b == b'\\' {
      escaped = true
      continue
    }
    if b == b'"' {
      in_quotes = !in_quotes
      continue
    }
    if !in_quotes && b == sep {
      parts.push(@utf8.decode_lossy(bytes[start:i]))
      start = i + 1
    }
  }
  if in_quotes || escaped {
    return None
  }
  parts.push(@utf8.decode_lossy(bytes[start:]))
  Some(parts)
}

///|
/// Decode one RFC 7239 parameter value, removing optional surrounding quotes.
fn unquote_param(raw : String) -> String? {
  let text = raw.trim().to_owned()
  if text.length() == 0 {
    return None
  }
  let bytes = @utf8.encode(text)
  if bytes[0] != b'"' {
    // Plain token: reject quotes, whitespace or control characters.
    for i in 0..<bytes.length() {
      let b = bytes[i]
      if b == b'"' || b <= 0x20 || b == 0x7F {
        return None
      }
    }
    return Some(text)
  }
  if bytes.length() < 2 || bytes[bytes.length() - 1] != b'"' {
    return None
  }
  let out = @buffer.Buffer()
  let mut i = 1
  while i < bytes.length() - 1 {
    let b = bytes[i]
    if b == b'\\' {
      i = i + 1
      if i >= bytes.length() - 1 {
        return None
      }
      out.write_byte(bytes[i])
    } else if b == b'"' || b < 0x20 || b == 0x7F {
      return None
    } else {
      out.write_byte(b)
    }
    i = i + 1
  }
  Some(@utf8.decode_lossy(out.to_bytes()))
}

///|
fn header_joined(req : @web.Request, name : String) -> String? {
  let values = req.inner().headers().get_all(name)
  if values.is_empty() {
    return None
  }
  let out = @buffer.Buffer()
  for value in values {
    if out.length() > 0 {
      out.write_string_utf8(",")
    }
    out.write_string_utf8(value)
  }
  if out.length() > MAX_PROXY_HEADER_BYTES {
    return None
  }
  Some(@utf8.decode_lossy(out.to_bytes()))
}

///|
fn valid_proto(text : String) -> String? {
  let bytes = @utf8.encode(text)
  let n = bytes.length()
  if n == 0 || n > 16 {
    return None
  }
  let out = FixedArray::make(n, b'\x00')
  for i in 0..<n {
    let b = bytes[i]
    let folded = if b >= b'a' && b <= b'z' {
      b
    } else if b >= b'A' && b <= b'Z' {
      (b.to_int() + 32).to_byte()
    } else if (b >= b'0' && b <= b'9') || b == b'+' || b == b'-' || b == b'.' {
      b
    } else {
      return None
    }
    out[i] = folded
  }
  Some(@utf8.decode_lossy(Bytes::from_array(out)))
}

///|
fn first_nonempty_part(value : String) -> String? {
  match split_unquoted(value, b',') {
    Some(parts) =>
      for part in parts {
        let trimmed = part.trim()
        if trimmed.length() > 0 {
          return Some(trimmed.to_owned())
        }
      }
    None => ()
  }
  None
}

///|
fn resolve_forwarded(
  req : @web.Request,
  config : TrustedProxyConfig,
  trusted : Array[TrustedCidr],
) -> (String, String?, String?)? {
  match header_joined(req, "forwarded") {
    Some(value) => parse_forwarded_header(value, config, trusted)
    None => parse_x_forwarded(req, config, trusted)
  }
}

///|
fn parse_forwarded_header(
  value : String,
  config : TrustedProxyConfig,
  trusted : Array[TrustedCidr],
) -> (String, String?, String?)? {
  let elements = match split_unquoted(value, b',') {
    Some(parts) => parts
    None => return None
  }
  if elements.length() == 0 || elements.length() > MAX_PROXY_HOPS {
    return None
  }
  let hops : Array[ForwardedHop] = []
  let mut proto : String? = None
  let mut host : String? = None
  for element in elements {
    let params = match split_unquoted(element, b';') {
      Some(parts) => parts
      None => return None
    }
    let mut ip : ProxyIp? = None
    let mut address_text = ""
    for param in params {
      let trimmed = param.trim()
      if trimmed.length() == 0 {
        continue
      }
      let bytes = @utf8.encode(trimmed)
      let mut eq = -1
      for i in 0..<bytes.length() {
        if bytes[i] == b'=' {
          eq = i
          break
        }
      }
      if eq <= 0 {
        return None
      }
      let key = @utf8.decode_lossy(bytes[:eq]).trim().to_owned()
      let raw_value = @utf8.decode_lossy(bytes[eq + 1:])
      let decoded = match unquote_param(raw_value) {
        Some(decoded) => decoded
        None => return None
      }
      if @util.eq_ignore_case(key, "for") {
        match parse_forwarded_token(decoded) {
          Some((parsed, text)) => {
            ip = Some(parsed)
            address_text = text
          }
          None => return None
        }
      } else if @util.eq_ignore_case(key, "proto") && config.forwarded_proto {
        if proto is None {
          proto = valid_proto(decoded)
        }
      } else if @util.eq_ignore_case(key, "host") && config.forwarded_host {
        if host is None {
          host = @http.normalize_host(decoded)
        }
      }
    }
    guard ip is Some(parsed) else { return None }
    hops.push({ ip: parsed, text: address_text, })
  }
  Some((select_hop(hops, trusted), proto, host))
}

///|
fn parse_x_forwarded(
  req : @web.Request,
  config : TrustedProxyConfig,
  trusted : Array[TrustedCidr],
) -> (String, String?, String?)? {
  let chain = match header_joined(req, "x-forwarded-for") {
    Some(value) => value
    None => return None
  }
  let tokens = match split_unquoted(chain, b',') {
    Some(parts) => parts
    None => return None
  }
  if tokens.length() == 0 || tokens.length() > MAX_PROXY_HOPS {
    return None
  }
  let hops : Array[ForwardedHop] = []
  for token in tokens {
    let trimmed = token.trim().to_owned()
    if trimmed.length() == 0 {
      return None
    }
    match parse_forwarded_token(trimmed) {
      Some((ip, text)) => hops.push({ ip, text, })
      None => return None
    }
  }
  let proto = if config.forwarded_proto {
    match header_joined(req, "x-forwarded-proto") {
      Some(value) =>
        match first_nonempty_part(value) {
          Some(part) => valid_proto(part)
          None => None
        }
      None => None
    }
  } else {
    None
  }
  let host = if config.forwarded_host {
    match header_joined(req, "x-forwarded-host") {
      Some(value) =>
        match first_nonempty_part(value) {
          Some(part) => @http.normalize_host(part)
          None => None
        }
      None => None
    }
  } else {
    None
  }
  Some((select_hop(hops, trusted), proto, host))
}

///|
fn select_hop(
  hops : Array[ForwardedHop],
  trusted : Array[TrustedCidr],
) -> String {
  let mut i = hops.length() - 1
  while i > 0 {
    if !is_trusted(hops[i].ip, trusted) {
      return hops[i].text
    }
    i = i - 1
  }
  hops[0].text
}
