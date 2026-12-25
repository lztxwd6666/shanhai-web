///|
/// The cookies to send to `host` over `scheme`. A cookie set with `Secure` is
/// withheld from an `http` request, so a redirect that downgrades the scheme
/// cannot leak it (RFC 6265 §8.6).
fn Client::cookie_header(
  self : Client,
  host : String,
  scheme : String,
) -> String? {
  match self.cookies.get(host) {
    Some(values) =>
      if values.length() == 0 {
        None
      } else {
        let usable = []
        for pair in values {
          let name = match pair.find("=") {
            Some(i) => pair[:i].to_owned()
            None => pair
          }
          let is_secure = match self.secure_cookies.get(host) {
            Some(names) =>
              match names.get(name) {
                Some(s) => s
                None => false
              }
            None => false
          }
          if !(scheme == "http" && is_secure) {
            usable.push(pair)
          }
        }
        if usable.length() == 0 {
          None
        } else {
          Some(usable.join("; "))
        }
      }
    None => None
  }
}

///|
/// Store one `Set-Cookie` value, replacing an existing cookie with the same
/// name. Only the `name=value` pair is sent back.
///
/// The host-keyed jar honors explicit Max-Age=0 removal, but does not model
/// `Path`, `Domain`, or timed expiry. This is a service client, not a browser
/// cookie store. The `Secure`
/// attribute is remembered so the cookie is withheld from an `http` request.
fn Client::store_cookie(
  self : Client,
  host : String,
  set_cookie : String,
) -> Unit {
  let pair = match set_cookie.find(";") {
    Some(i) => set_cookie[:i].to_owned()
    None => set_cookie
  }
  let name = match pair.find("=") {
    Some(i) => pair[:i]
    None => return
  }
  let attrs = match set_cookie.find(";") {
    Some(i) => set_cookie[i + 1:]
    None => ""[:]
  }
  let mut max_age = None
  let mut secure = false
  for attr in attrs.split(";") {
    if @util.eq_ignore_case(attr.trim(), "secure") {
      secure = true
    } else if attr.find("=") is Some(i) &&
      @util.eq_ignore_case(attr[:i].trim(), "max-age") {
      max_age = Some(attr[i + 1:].trim())
    }
  }
  self.record_host_cookie(
    host,
    name,
    pair,
    remove=max_age is Some("0"),
    secure~,
  )
}

///|
/// Apply the two supported attributes whether the transport returned a raw
/// Set-Cookie field or parsed it into a cookie value.
fn Client::record_host_cookie(
  self : Client,
  host : String,
  name : StringView,
  pair : String,
  remove~ : Bool,
  secure~ : Bool,
) -> Unit {
  let list = match self.cookies.get(host) {
    Some(l) => l
    None => []
  }
  let next = []
  for existing in list {
    let existing_name = match existing.find("=") {
      Some(i) => existing[:i]
      None => existing
    }
    if existing_name != name {
      next.push(existing)
    }
  }
  if remove {
    self.cookies[host] = next
    if self.secure_cookies.get(host) is Some(names) {
      names.remove(name.to_owned())
    }
    return
  }
  next.push(pair)
  self.cookies[host] = next
  if secure {
    let names = match self.secure_cookies.get(host) {
      Some(m) => m
      None => Map([])
    }
    names[name.to_owned()] = true
    self.secure_cookies[host] = names
  }
}
