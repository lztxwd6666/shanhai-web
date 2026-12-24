///|
/// Conditional-request evaluation (RFC 9110 §13.2).
///
/// The order matters and is prescribed: `If-None-Match` beats
/// `If-Modified-Since`, and `If-Match` beats `If-Unmodified-Since`. Getting the
/// order wrong on a `PUT` turns a lost update into a success.
#derive(Eq, Debug)
pub(all) enum Verdict {
  /// Send the full body (200).
  Proceed
  /// Not modified; answer 304 (GET/HEAD) or 412 (other methods).
  NotModified
  /// Precondition failed; answer 412.
  PreconditionFailed
}

///|
/// Evaluate `If-None-Match` / `If-Modified-Since` after selecting an existing
/// representation for GET or HEAD. Handle missing resources before calling.
///
/// `etag` and `last_modified` are the current validators, when available.
pub fn evaluate_safe(
  req : @web.Request,
  etag? : String,
  last_modified? : Int64,
) -> Verdict {
  // RFC 9110 §§5.2 and 13.1.2: If-None-Match is a list-valued
  // field, so each field line participates in the weak validator comparison.
  let given = req.inner().headers().get_all("if-none-match")
  if !given.is_empty() {
    // A wildcard tests for the representation, not for an ETag field.
    if given is [line] && @http.trim_field_ows(line) == "*" {
      return Verdict::NotModified
    }
    if etag is Some(current) {
      for line in given {
        if etag_list_contains(line, current) {
          return Verdict::NotModified
        }
      }
    }
    return Verdict::Proceed
  }
  match req.header("if-modified-since") {
    Some(date_text) =>
      match (@http.parse_http_date(date_text), last_modified) {
        (Some(since), Some(lm)) =>
          if lm <= since {
            Verdict::NotModified
          } else {
            Verdict::Proceed
          }
        _ => Verdict::Proceed
      }
    None => Verdict::Proceed
  }
}

///|
/// Evaluate `If-Match` / `If-Unmodified-Since` for an unsafe method.
///
/// An `If-Match: *` requires the resource to exist; a listed tag must match
/// strongly (weak tags never match here).
pub fn evaluate_unsafe(
  req : @web.Request,
  etag? : String,
  last_modified? : Int64,
  exists~ : Bool = true,
) -> Verdict {
  let given = req.inner().headers().get_all("if-match")
  match given {
    [] =>
      match req.header("if-unmodified-since") {
        Some(date_text) =>
          match (@http.parse_http_date(date_text), last_modified) {
            (Some(since), Some(lm)) =>
              if lm <= since {
                Verdict::Proceed
              } else {
                Verdict::PreconditionFailed
              }
            _ => Verdict::Proceed
          }
        None => Verdict::Proceed
      }
    [line] if line.trim() == "*" =>
      if exists {
        Verdict::Proceed
      } else {
        Verdict::PreconditionFailed
      }
    _ => {
      if etag is Some(current) {
        for line in given {
          if etag_list_contains_strong(line, current) {
            return Verdict::Proceed
          }
        }
      }
      Verdict::PreconditionFailed
    }
  }
}

///|
fn etag_list_contains(list : StringView, etag : String) -> Bool {
  // Weak comparison: `W/"x"` matches `"x"`.
  for part in list.split(",") {
    let t = part.trim()
    if t == etag {
      return true
    }
    if t.has_prefix("W/") && t[2:] == etag {
      return true
    }
  }
  false
}

///|
fn etag_list_contains_strong(list : StringView, etag : String) -> Bool {
  for part in list.split(",") {
    let t = part.trim()
    if t == etag && !t.has_prefix("W/") {
      return true
    }
  }
  false
}

///|
test "if none match" {
  let h = @http.Headers::new()
  h.add("If-None-Match", "\"abc\"")
  let inner = @http.Request::new(
    verb=Get,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = @web.Request::new(inner, [])
  assert_eq(evaluate_safe(req, etag="\"abc\""), Verdict::NotModified)
  assert_eq(evaluate_safe(req, etag="\"def\""), Verdict::Proceed)
}

///|
test "weak etag matches" {
  let h = @http.Headers::new()
  h.add("If-None-Match", "W/\"abc\"")
  let inner = @http.Request::new(
    verb=Get,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = @web.Request::new(inner, [])
  assert_eq(evaluate_safe(req, etag="\"abc\""), Verdict::NotModified)
}

///|
test "if match strong" {
  let h = @http.Headers::new()
  h.add("If-Match", "\"abc\"")
  let inner = @http.Request::new(
    verb=Put,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = @web.Request::new(inner, [])
  assert_eq(evaluate_unsafe(req, etag="\"abc\""), Verdict::Proceed)
  assert_eq(evaluate_unsafe(req, etag="\"zzz\""), Verdict::PreconditionFailed)
}

///|
test "weak does not satisfy if-match" {
  let h = @http.Headers::new()
  h.add("If-Match", "W/\"abc\"")
  let inner = @http.Request::new(
    verb=Put,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = @web.Request::new(inner, [])
  assert_eq(evaluate_unsafe(req, etag="\"abc\""), Verdict::PreconditionFailed)
}
