///|
/// AWS Signature Version 4.
///
/// S3 and every S3-compatible store (MinIO, R2, B2) reject a request whose
/// signature is one byte wrong, so this is written against the algorithm's
/// specification rather than a client library, and it is checked against the
/// published test vectors.
///
/// The canonical request has a fixed shape:
///
/// ```
/// METHOD \n
/// canonical-uri \n
/// canonical-query \n
/// canonical-headers \n
/// signed-headers \n
/// hex(sha256(payload))
/// ```
pub struct Credentials {
  access_key : String
  secret_key : String
  region : String
}

///|
/// Build credentials.
pub fn Credentials::new(
  access_key~ : String,
  secret_key~ : String,
  region~ : String = "us-east-1",
) -> Credentials {
  { access_key, secret_key, region, }
}

///|
/// A signed request: the headers to send, ready to merge into the request.
pub struct Signed {
  /// `Authorization` header value.
  authorization : String
  /// `x-amz-date` value (`YYYYMMDDTHHMMSSZ`).
  amz_date : String
  /// `x-amz-content-sha256` value.
  content_sha256 : String
}

///|
pub fn Signed::authorization(self : Signed) -> String {
  self.authorization
}

///|
pub fn Signed::amz_date(self : Signed) -> String {
  self.amz_date
}

///|
pub fn Signed::content_sha256(self : Signed) -> String {
  self.content_sha256
}

///|
pub fn SigError::to_string(self : SigError) -> String {
  match self {
    Invalid(m) => "invalid: " + m
  }
}

///|
pub impl Show for SigError with fn output(self, logger) {
  logger.write_string(SigError::to_string(self))
}

///|
/// SigV4 errors.
#derive(Debug)
pub(all) suberror SigError {
  /// A required input was malformed.
  Invalid(String)
}

///|
/// The hex SHA-256 of a payload, as used in `x-amz-content-sha256`.
pub fn payload_hash(body : BytesView) -> String {
  @util.hex(@util.sha256(body))
}

///|
/// Sign a request.
///
/// `headers` must include `Host`; `x-amz-date` and `x-amz-content-sha256` are
/// added by the signer. `now` is the UTC timestamp in the form `YYYYMMDDTHHMMSSZ`,
/// passed in rather than read from a clock so a test can pin it.
pub fn sign(
  creds : Credentials,
  http_method~ : String,
  uri~ : String,
  query~ : String,
  headers~ : Array[(String, String)],
  payload~ : BytesView,
  now~ : String,
) -> Signed raise SigError {
  let (date, _clock) = split_amz_date(now)
  let content_sha256 = payload_hash(payload)
  // The canonical header set is sorted, lower-cased, and includes the two
  // headers the signer adds.
  // `Host` is required; the signer adds the two `x-amz-*` headers itself. Any
  // `x-amz-date`/`x-amz-content-sha256` the caller passed is replaced, not
  // duplicated: a duplicate in `SignedHeaders` invalidates the signature.
  let all : Array[(String, String)] = []
  for pair in headers {
    let (name, value) = pair
    let lower = @util.to_lower(name)
    if lower != "x-amz-date" && lower != "x-amz-content-sha256" {
      all.push((lower, value.trim().to_owned()))
    }
  }
  all.push(("x-amz-content-sha256", content_sha256))
  all.push(("x-amz-date", now))
  let canonical_headers = canonical_header_block(all)
  let signed_headers = signed_header_names(all)
  let canonical_request = http_method +
    "\n" +
    uri +
    "\n" +
    canonical_query(query) +
    "\n" +
    canonical_headers +
    "\n" +
    signed_headers +
    "\n" +
    content_sha256
  let scope = date + "/" + creds.region + "/s3/aws4_request"
  let string_to_sign = "AWS4-HMAC-SHA256\n" +
    now +
    "\n" +
    scope +
    "\n" +
    @util.hex(@util.sha256(@utf8.encode(canonical_request)))
  let signing_key = derive_signing_key(creds, date)
  let signature = @util.hex(
    @util.hmac_sha256(signing_key, @utf8.encode(string_to_sign)),
  )
  {
    authorization: "AWS4-HMAC-SHA256 Credential=" +
    creds.access_key +
    "/" +
    scope +
    ", SignedHeaders=" +
    signed_headers +
    ", Signature=" +
    signature,
    amz_date: now,
    content_sha256,
  }
}

///|
/// Sort by lower-cased name and render `name:value\n` lines.
fn canonical_header_block(headers : Array[(String, String)]) -> String {
  let sorted = sort_pairs(headers)
  let out = @buffer.Buffer()
  for pair in sorted {
    let (name, value) = pair
    out.write_string_utf8(name)
    out.write_string_utf8(":")
    out.write_string_utf8(value)
    out.write_string_utf8("\n")
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn signed_header_names(headers : Array[(String, String)]) -> String {
  let sorted = sort_pairs(headers)
  let names = []
  for pair in sorted {
    let (name, _) = pair
    names.push(name)
  }
  names.join(";")
}

///|
fn sort_pairs(headers : Array[(String, String)]) -> Array[(String, String)] {
  let items = headers.copy()
  let n = items.length()
  let mut i = 1
  while i < n {
    let cur = items[i]
    let mut j = i
    while j > 0 && compare_pairs(items[j - 1], cur) > 0 {
      items[j] = items[j - 1]
      j = j - 1
    }
    items[j] = cur
    i = i + 1
  }
  items
}

///|
fn compare_pairs(a : (String, String), b : (String, String)) -> Int32 {
  let (an, av) = a
  let (bn, bv) = b
  let c = compare_string(an, bn)
  if c != 0 {
    c
  } else {
    compare_string(av, bv)
  }
}

///|
fn compare_string(a : String, b : String) -> Int32 {
  let n = if a.length() < b.length() { a.length() } else { b.length() }
  for i in 0..<n {
    let x = a.code_unit_at(i).to_int()
    let y = b.code_unit_at(i).to_int()
    if x != y {
      return x - y
    }
  }
  a.length() - b.length()
}

///|
/// Canonicalize a query string: sorted by name, then value, percent-encoded.
///
/// The signer re-encodes every parameter because the incoming text may use a
/// different escape case than the canonical form requires.
fn canonical_query(query : String) -> String {
  if query.length() == 0 {
    return ""
  }
  let pairs : Array[(String, String)] = []
  for part in query.split("&") {
    if part.length() == 0 {
      continue
    }
    let (raw_k, raw_v) = match part.find("=") {
      Some(i) => (part[:i], part[i + 1:])
      None => (part, "")
    }
    let k = percent_encode(percent_decode(raw_k))
    let v = percent_encode(percent_decode(raw_v))
    pairs.push((k, v))
  }
  let sorted = sort_pairs(pairs)
  let parts = []
  for pair in sorted {
    let (k, v) = pair
    parts.push(k + "=" + v)
  }
  parts.join("&")
}

///|

///|
/// Decode a percent escape, leaving an invalid one alone.
fn percent_decode(s : StringView) -> String {
  http_form_decode(s)
}

///|
/// Percent-encode everything except the unreserved set (RFC 3986 §2.3), which
/// is what SigV4 canonicalizes to.
fn percent_encode(s : String) -> String {
  let out = @buffer.Buffer()
  for b in @utf8.encode(s) {
    let n = b.to_int()
    let keep = (n >= 65 && n <= 90) ||
      (n >= 97 && n <= 122) ||
      (n >= 48 && n <= 57) ||
      n == 45 ||
      n == 46 ||
      n == 95 ||
      n == 126
    if keep {
      out.write_byte(b)
    } else {
      out.write_byte(b'%')
      out.write_byte(hex_digit(n / 16))
      out.write_byte(hex_digit(n % 16))
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn hex_digit(n : Int32) -> Byte {
  if n < 10 {
    b'0' + n.to_byte()
  } else {
    b'A' + (n - 10).to_byte()
  }
}

///|
/// Decode `%XX` in a string, tolerating malformed input by returning the
/// original character.
fn http_form_decode(s : StringView) -> String {
  let out = @buffer.Buffer()
  let bytes = @utf8.encode(s)
  let mut i = 0
  while i < bytes.length() {
    let b = bytes[i]
    if b == b'%' && i + 2 < bytes.length() {
      let hi = hex_value(bytes[i + 1])
      let lo = hex_value(bytes[i + 2])
      if hi is Some(h) && lo is Some(l) {
        out.write_byte((h * 16 + l).to_byte())
        i = i + 3
        continue
      }
    }
    out.write_byte(b)
    i = i + 1
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn hex_value(b : Byte) -> Int32? {
  let n = b.to_int()
  if n >= 48 && n <= 57 {
    Some(n - 48)
  } else if n >= 65 && n <= 70 {
    Some(n - 55)
  } else if n >= 97 && n <= 102 {
    Some(n - 87)
  } else {
    None
  }
}

///|
/// `YYYYMMDDTHHMMSSZ` into (`YYYYMMDD`, `HHMMSS`).
fn split_amz_date(now : String) -> (String, String) raise SigError {
  if now.length() < 16 {
    raise SigError::Invalid("timestamp is not YYYYMMDDTHHMMSSZ: " + now)
  }
  (now[:8].to_owned(), now[9:15].to_owned())
}

///|
/// HKDF-like key derivation: HMAC the date, the region, the service, then
/// `aws4_request`.
fn derive_signing_key(creds : Credentials, date : String) -> Bytes {
  let k_date = @util.hmac_sha256(
    @utf8.encode("AWS4" + creds.secret_key),
    @utf8.encode(date),
  )
  let k_region = @util.hmac_sha256(k_date, @utf8.encode(creds.region))
  let k_service = @util.hmac_sha256(k_region, @utf8.encode("s3"))
  @util.hmac_sha256(k_service, @utf8.encode("aws4_request"))
}

///|
/// The result of presigning: the query string a client appends to the URL.
pub struct Presigned {
  /// The query string (without the leading `?`), ready to append to the object
  /// URL. It carries the credential, date, expiry, signed headers, signature,
  /// and any caller-supplied parameters (such as `uploads`).
  query : String
}

///|
pub fn Presigned::query(self : Presigned) -> String {
  self.query
}

///|
/// Presign a URL with SigV4 query-string authentication.
///
/// This is the form a browser uses: the server signs `GET` or `PUT` for one
/// object with an expiry, and the browser uploads or downloads without ever
/// holding the secret key. `expires_s` is how long the URL is valid.
///
/// `uri` must be the canonical path (already percent-encoded where required).
/// The payload hash is `UNSIGNED-PAYLOAD`, which is what a browser PUT sends and
/// what S3-compatible stores accept for presigned requests.
pub fn presign(
  creds : Credentials,
  host~ : String,
  http_method~ : String,
  uri~ : String,
  extra_query~ : Array[(String, String)] = [],
  expires_s~ : Int32 = 3600,
  now~ : String,
) -> Presigned raise SigError {
  let (date, _clock) = split_amz_date(now)
  let scope = date + "/" + creds.region + "/s3/aws4_request"
  let params : Array[(String, String)] = [
    ("X-Amz-Algorithm", "AWS4-HMAC-SHA256"),
    ("X-Amz-Credential", creds.access_key + "/" + scope),
    ("X-Amz-Date", now),
    ("X-Amz-Expires", expires_s.to_string()),
    ("X-Amz-SignedHeaders", "host"),
  ]
  for q in extra_query {
    params.push(q)
  }
  let query_text = canonical_query_pairs(params)
  // The canonical request includes `host:<the authority in the URL>`. It must
  // match the `Host` the client actually sends, so the signer takes it rather
  // than guessing.
  let canonical_request = http_method +
    "\n" +
    uri +
    "\n" +
    query_text +
    "\n" +
    "host:" +
    host +
    "\n\n" +
    "host" +
    "\n" +
    "UNSIGNED-PAYLOAD"
  let string_to_sign = "AWS4-HMAC-SHA256\n" +
    now +
    "\n" +
    scope +
    "\n" +
    @util.hex(@util.sha256(@utf8.encode(canonical_request)))
  let signing_key = derive_signing_key(creds, date)
  let signature = @util.hex(
    @util.hmac_sha256(signing_key, @utf8.encode(string_to_sign)),
  )
  { query: query_text + "&X-Amz-Signature=" + signature, }
}

///|
/// Sort `(name, value)` pairs by encoded name then value and join them.
fn canonical_query_pairs(pairs : Array[(String, String)]) -> String {
  let encoded : Array[(String, String)] = []
  for pair in pairs {
    let (k, v) = pair
    encoded.push((percent_encode(k), percent_encode(v)))
  }
  let sorted = sort_pairs(encoded)
  let parts = []
  for pair in sorted {
    let (k, v) = pair
    parts.push(k + "=" + v)
  }
  parts.join("&")
}
