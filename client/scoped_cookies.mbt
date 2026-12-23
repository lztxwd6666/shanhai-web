///|
priv struct ScopedCookie {
  host : String
  path : String
  name : String
  value : String
  secure : Bool
  deadline_ms : Int64?
}

///|
struct ScopedCookieJar {
  began : @bench.Timestamp
  mut entries : Array[ScopedCookie]
}

///|
/// Select a fresh private host-only cookie jar with Path and Max-Age support.
/// The legacy public maps are neither read nor changed in this mode. Options
/// copied from the returned Client share this jar, just as legacy options
/// share the maps. Domain and Expires-only cookies are not accepted.
/// Use canonical Set-Cookie attributes, e.g. Path=/catalog; Max-Age=60.
pub fn Client::with_scoped_cookies(self : Client) -> Client {
  {
    ..self,
    scoped_cookies: Some({ began: @bench.monotonic_clock_start(), entries: [], }),
  }
}

///|
fn ScopedCookieJar::elapsed(self : ScopedCookieJar) -> Int64? {
  let us = @bench.monotonic_clock_end(self.began)
  if us.is_nan() || us < 0.0 {
    None
  } else {
    Some((us / 1000.0).to_int64())
  }
}

///|
fn ScopedCookieJar::prune(self : ScopedCookieJar, now : Int64?) -> Unit {
  self.entries = self.entries.filter(entry => {
    match entry.deadline_ms {
      None => true
      Some(deadline) => now is Some(t) && t < deadline
    }
  })
}

///|
fn scoped_default_path(path : String) -> String {
  match path.rev_find("/") {
    Some(i) if i > 0 => path[:i].to_owned()
    _ => "/"
  }
}

///|
fn scoped_path_matches(path : String, cookie_path : String) -> Bool {
  path == cookie_path ||
  (
    path.has_prefix(cookie_path) &&
    (cookie_path.has_suffix("/") || path[cookie_path.length():].has_prefix("/"))
  )
}

///|
fn scoped_cookie_value(value : StringView) -> Bool {
  let octets = if value.length() >= 2 &&
    value.has_prefix("\"") &&
    value.has_suffix("\"") {
    value[1:value.length() - 1]
  } else {
    value
  }
  octets
  .iter()
  .all(ch => {
    ch >= '!' && ch <= '~' && ch != '"' && ch != ',' && ch != ';' && ch != '\\'
  })
}

///|
fn ScopedCookieJar::record(
  self : ScopedCookieJar,
  url : Url,
  name : String,
  value : String,
  path : String?,
  age : Int64?,
  domain : String?,
  expires : String?,
  secure : Bool,
) -> Unit {
  let name = name.trim().to_owned()
  let value = value.trim().to_owned()
  guard domain is None &&
    (expires is None || age is Some(_)) &&
    (!secure || url.scheme == "https") &&
    name.length() + value.length() <= 4095 &&
    @http.is_token(name) &&
    scoped_cookie_value(value) else {
    return
  }
  let path = match path.map(value => value.trim().to_owned()) {
    Some(p) if p.has_prefix("/") => p
    _ => scoped_default_path(url.path)
  }
  guard path.length() <= 1024 else { return }
  let host = @util.to_lower(url.host)
  let now = self.elapsed()
  self.prune(now)
  let mut position = None
  for i, item in self.entries {
    if item.host == host && item.path == path && item.name == name {
      // Do not replace a Secure value from a cleartext response.
      if item.secure && url.scheme != "https" {
        return
      }
      position = Some(i)
      break
    }
  }
  let deadline_ms = match age {
    Some(seconds) if seconds <= 0L => {
      if position is Some(i) {
        ignore(self.entries.remove(i))
      }
      return
    }
    Some(seconds) => {
      guard now is Some(t) else { return }
      Some(t + seconds.min((9223372036854775807L - t) / 1000L) * 1000L)
    }
    None => None
  }
  let item = { host, path, name, value, secure, deadline_ms, }
  if position is Some(i) {
    self.entries[i] = item
  } else if self.entries.length() < 256 {
    self.entries.push(item)
  }
}

///|
fn Client::request_cookie_header(self : Client, url : Url) -> String? {
  guard self.scoped_cookies is Some(jar) else {
    return self.cookie_header(url.host, url.scheme)
  }
  jar.prune(jar.elapsed())
  let matches : Array[(Int32, ScopedCookie)] = []
  let host = @util.to_lower(url.host)
  for i, item in jar.entries {
    if item.host == host &&
      (!item.secure || url.scheme == "https") &&
      scoped_path_matches(url.path, item.path) {
      matches.push((i, item))
    }
  }
  matches.sort_by((a, b) => {
    let order = b.1.path.length().compare(a.1.path.length())
    if order == 0 {
      a.0.compare(b.0)
    } else {
      order
    }
  })
  let pairs = []
  let mut length = 0
  for (_index, item) in matches {
    let pair = item.name + "=" + item.value
    let added = pair.length() + (if pairs.is_empty() { 0 } else { 2 })
    if length + added > 4096 {
      break
    }
    pairs.push(pair)
    length += added
  }
  if pairs.is_empty() {
    None
  } else {
    Some(pairs.join("; "))
  }
}

///|
fn Client::receive_cookie(self : Client, url : Url, wire : String) -> Unit {
  guard self.scoped_cookies is Some(jar) else {
    self.store_cookie(url.host, wire)
    return
  }
  guard wire.length() <= 8192 else { return }
  let parts = wire.split(";")
  guard parts.next() is Some(pair) &&
    pair.split_once("=") is Some((name, value)) else {
    return
  }
  let mut path = None
  let mut age = None
  let mut domain = None
  let mut expires = None
  let mut secure = false
  for part in parts {
    let (name, attr) = part.split_once("=").unwrap_or((part, ""[:]))
    let attr = attr.trim()
    if @util.eq_ignore_case(name.trim(), "path") {
      path = Some(attr.to_owned())
    } else if @util.eq_ignore_case(name.trim(), "max-age") {
      let digits = if attr.has_prefix("-") { attr[1:] } else { attr }
      if !digits.is_empty() && digits.iter().all(ch => ch >= '0' && ch <= '9') {
        let parsed = Some(@string.parse_int64(attr)) catch { _ => None }
        if parsed is Some(_) {
          age = parsed
        }
      }
    } else if @util.eq_ignore_case(name.trim(), "domain") {
      domain = Some(attr.to_owned())
    } else if @util.eq_ignore_case(name.trim(), "expires") {
      expires = Some(attr.to_owned())
    } else if @util.eq_ignore_case(name.trim(), "secure") {
      secure = true
    }
  }
  jar.record(
    url,
    name.trim().to_owned(),
    value.trim().to_owned(),
    path,
    age,
    domain,
    expires,
    secure,
  )
}
