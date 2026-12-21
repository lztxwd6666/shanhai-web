///|
/// Verify a Bearer JWT signed with HMAC-SHA256 (HS256) and apply the
/// application's issuer/audience/time policies. Only HS256 is accepted; the
/// header must say alg="HS256", and tokens with a crit header are rejected.
/// Missing or invalid credentials get 401 with a Bearer challenge and no
/// identity is written. Configuration with an empty secret, empty key/claim,
/// empty configured issuer/audience, or negative leeway returns None.
pub fn jwt_hs256(
  secret~ : String,
  issuer? : String,
  audience? : String,
  leeway_s~ : Int64 = 0L,
  now~ : () -> Int64 = fn() { @util.now_secs() },
  key~ : String = "identity",
  claim~ : String = "sub",
) -> @web.Layer? {
  if secret.is_empty() || leeway_s < 0L || key.is_empty() || claim.is_empty() {
    return None
  }
  match issuer {
    Some(value) if value.is_empty() => return None
    _ => ()
  }
  match audience {
    Some(value) if value.is_empty() => return None
    _ => ()
  }
  let secret_bytes = @utf8.encode(secret)
  Some(
    @web.Layer::new("jwt_hs256", (req, next) => {
      let values = req.inner().headers().get_all("authorization")
      guard values is [header] && bearer_credential(header) is Some(token) else {
        return bearer_challenge()
      }
      let subject = verify_hs256_token(
        token,
        secret_bytes,
        issuer,
        audience,
        leeway_s,
        now(),
        claim,
      )
      match subject {
        Some(name) => {
          req.extensions().set(key, name)
          next.call_or_error(req)
        }
        None => bearer_challenge()
      }
    }),
  )
}

///|
const MAX_JWT_BYTES : Int32 = 8192

///|
priv enum ClaimNumber {
  Absent
  Present(Double)
  Invalid
}

///|
fn verify_hs256_token(
  token : String,
  secret : BytesView,
  issuer : String?,
  audience : String?,
  leeway_s : Int64,
  now_s : Int64,
  claim : String,
) -> String? {
  if token.is_empty() || token.length() > MAX_JWT_BYTES {
    return None
  }
  let parts = token.split(".").collect()
  if parts.length() != 3 {
    return None
  }
  guard decode_json_segment(parts[0]) is Some(header) else { return None }
  guard header.get("alg") is Some(@json.String("HS256")) else { return None }
  guard !header.contains("crit") else { return None }
  guard is_base64url_segment(parts[2]) else { return None }
  let signature = @base64.decode(
    parts[2],
    ignore_whitespace=false,
    url_safe=true,
  ) catch {
    _ => return None
  }
  guard @base64.encode(signature, padding=false, url_safe=true)[:] == parts[2] else {
    return None
  }
  let signing_input = parts[0].to_owned() + "." + parts[1].to_owned()
  let expected = @util.hmac_sha256(secret, @utf8.encode(signing_input))
  guard @util.constant_time_eq(expected, signature) else { return None }
  guard decode_json_segment(parts[1]) is Some(payload) else { return None }
  let now_f = now_s.to_double()
  let leeway_f = leeway_s.to_double()
  match claim_number(payload, "exp") {
    Invalid => return None
    Present(value) => if now_f >= value + leeway_f { return None }
    Absent => ()
  }
  match claim_number(payload, "nbf") {
    Invalid => return None
    Present(value) => if now_f + leeway_f < value { return None }
    Absent => ()
  }
  match claim_number(payload, "iat") {
    Invalid => return None
    Present(value) => if value > now_f + leeway_f { return None }
    Absent => ()
  }
  match issuer {
    Some(expected_issuer) => {
      guard payload.get("iss") is Some(@json.String(actual)) &&
        actual == expected_issuer else {
        return None
      }
    }
    None => ()
  }
  match audience {
    Some(expected_audience) => {
      let matched = match payload.get("aud") {
        Some(@json.String(actual)) => actual == expected_audience
        Some(@json.Array(values)) =>
          values.any(value => {
            match value {
              @json.String(actual) => actual == expected_audience
              _ => false
            }
          })
        _ => false
      }
      guard matched else { return None }
    }
    None => ()
  }
  guard payload.get(claim) is Some(@json.String(subject)) && !subject.is_empty() else {
    return None
  }
  Some(subject)
}

///|
fn claim_number(fields : Map[String, @json.Json], name : String) -> ClaimNumber {
  match fields.get(name) {
    None => Absent
    Some(@json.Number(value, repr=_)) if value.is_finite() => Present(value)
    _ => Invalid
  }
}

///|
fn is_base64url_segment(segment : StringView) -> Bool {
  if segment.is_empty() {
    return false
  }
  for ch in segment {
    match ch {
      'A'..<='Z' | 'a'..<='z' | '0'..<='9' | '-' | '_' => ()
      _ => return false
    }
  }
  true
}

///|
fn decode_json_segment(segment : StringView) -> Map[String, @json.Json]? {
  guard is_base64url_segment(segment) else { return None }
  let bytes = @base64.decode(segment, ignore_whitespace=false, url_safe=true) catch {
    _ => return None
  }
  guard @base64.encode(bytes, padding=false, url_safe=true)[:] == segment else {
    return None
  }
  let text = @utf8.decode(bytes) catch { _ => return None }
  let value = @json.parse(text) catch { _ => return None }
  match value {
    @json.Object(fields) => Some(fields)
    _ => None
  }
}
