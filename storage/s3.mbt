///|
/// An S3-compatible client.
///
/// One implementation covers AWS S3, MinIO, Cloudflare R2, and Backblaze B2,
/// because they share the API; what differs is addressing and credentials,
/// which are configuration here rather than separate code paths.
///
/// It uses the async HTTP client from the standard library: the signing is
/// Shanhai's, the transport is not.
pub struct S3Config {
  /// e.g. `http://127.0.0.1:9000` for MinIO, `https://s3.amazonaws.com` for AWS.
  endpoint : String
  bucket : String
  region : String
  access_key : String
  secret_key : String
  /// Path-style (`endpoint/bucket/key`) — required by MinIO.
  path_style : Bool
}

///|
/// Build a config for MinIO or any path-style endpoint.
pub fn S3Config::minio(
  endpoint~ : String,
  bucket~ : String,
  access_key~ : String,
  secret_key~ : String,
) -> S3Config {
  {
    endpoint,
    bucket,
    region: "us-east-1",
    access_key,
    secret_key,
    path_style: true,
  }
}

///|
/// The client.
pub struct S3 {
  config : S3Config
  client : @http.Client
}

///|
pub fn S3::new(config : S3Config) -> S3 {
  { config, client: @http.Client::Client(), }
}

///|
/// The Host header value.
///
/// `endpoint` has a scheme; the Host header and the signature want the
/// authority alone. Virtual-hosted addressing moves the bucket into the
/// hostname (`bucket.s3.amazonaws.com`); path-style keeps it in the path
/// (`127.0.0.1:9000/bucket`), which MinIO requires.
fn S3::host(self : S3) -> String {
  let authority = match self.config.endpoint.find("://") {
    Some(i) => self.config.endpoint[i + 3:].to_owned()
    None => self.config.endpoint
  }
  if self.config.path_style {
    authority
  } else {
    self.config.bucket + "." + authority
  }
}

///|
/// The path part of the URL for an object key.
///
/// SigV4 signs the canonical URI, so the path in the signature and the path on
/// the wire must be the same bytes. Every key segment is RFC 3986 encoded once
/// here and the result is used for both: an unencoded space or `?` would split
/// the request target, and a pre-encoded-looking `%20` in a key would decode to
/// a different key on the server.
fn S3::object_path(self : S3, key : String) -> String raise StorageError {
  let encoded = encode_key(key)
  if self.config.path_style {
    "/" + self.config.bucket + "/" + encoded
  } else {
    "/" + encoded
  }
}

///|
/// Reject a key that is empty or has a `.`/`..` segment, then encode each
/// segment.
///
/// Dot segments are rejected rather than normalized: a server that normalizes
/// them would resolve a signed `/a/../b` to `/b` and break the signature, and
/// one that does not would let a key address a sibling of the bucket.
fn encode_key(key : String) -> String raise StorageError {
  if key.length() == 0 {
    raise StorageError::InvalidKey(key)
  }
  let out = @buffer.Buffer()
  let mut first = true
  for seg in key.split("/") {
    if seg == "." || seg == ".." {
      raise StorageError::InvalidKey(key)
    }
    if !first {
      out.write_byte(b'/')
    }
    out.write_string_utf8(@web.percent_encode_path(seg))
    first = false
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Sign a request with an optional query string and return the header map the
/// async HTTP client wants.
///
/// Every call goes through here so the signing, the header set, and the
/// content-length rule are defined once. A query string is part of the
/// signature, so a presigned or multipart request is indistinguishable from an
/// ordinary one at this layer.
fn S3::sign_request(
  self : S3,
  http_method : String,
  path : String,
  query : String,
  extra : Array[(String, String)],
  payload : BytesView,
  now : String,
) -> Map[@http.CaseInsensitiveString, String] raise StorageError {
  let creds = Credentials::new(
    access_key=self.config.access_key,
    secret_key=self.config.secret_key,
    region=self.config.region,
  )
  let headers = [("Host", self.host())]
  for pair in extra {
    headers.push(pair)
  }
  let signed = sign(
    creds,
    http_method~,
    uri=path,
    query~,
    headers~,
    payload~,
    now~,
  ) catch {
    e => raise StorageError::Refused("signing failed: " + e.to_string())
  }
  let request_headers : Map[@http.CaseInsensitiveString, String] = Map([])
  for pair in headers {
    let (k, v) = pair
    request_headers[@http.CaseInsensitiveString(k)] = v
  }
  request_headers[@http.CaseInsensitiveString("x-amz-date")] = signed.amz_date()
  request_headers[@http.CaseInsensitiveString("x-amz-content-sha256")] = signed.content_sha256()
  request_headers[@http.CaseInsensitiveString("Authorization")] = signed.authorization()
  request_headers[@http.CaseInsensitiveString("Content-Length")] = payload
    .length()
    .to_string()
  request_headers
}

///|
/// Build a URL with the query string appended.
///
/// The authority is the one `host()` returns, so the URL a virtual-hosted
/// client sends is `bucket.endpoint/key`, matching the signed Host header.
/// `endpoint`'s scheme is kept, as it decides http or https.
fn S3::url(self : S3, path : String, query : String) -> String {
  let scheme = match self.config.endpoint.find("://") {
    Some(i) => self.config.endpoint[:i + 3].to_owned()
    None => "https://"
  }
  let base = scheme + self.host() + path
  if query.length() == 0 {
    base
  } else {
    base + "?" + query
  }
}

///|
pub async fn S3::put(
  self : S3,
  key : String,
  data : BytesView,
  now~ : String,
) -> Unit raise StorageError {
  let path = self.object_path(key)
  // MinIO answers 411 without a Content-Length (it will not accept a chunked
  // body for a PUT), and S3 signs the payload length too.
  let request_headers = self.sign_request("PUT", path, "", [], data, now)
  let (response, _body) = self.client.put_binary(
    self.url(path, ""),
    data,
    extra_headers=request_headers,
  ) catch {
    _ => raise StorageError::Unavailable("request failed")
  }
  if response.code < 200 || response.code >= 300 {
    raise StorageError::Refused(
      "PUT " + key + " -> " + response.code.to_string(),
    )
  }
}

///|
/// Read a complete object, or return `None` when it is missing.
/// An unexpected partial-content reply is refused.
pub async fn S3::get(
  self : S3,
  key : String,
  now~ : String,
) -> Bytes? raise StorageError {
  let path = self.object_path(key)
  let request_headers = self.sign_request("GET", path, "", [], b"", now)
  let (response, body) = self.client.get(
    self.url(path, ""),
    extra_headers=request_headers,
  ) catch {
    _ => raise StorageError::Unavailable("request failed")
  }
  if accept_s3_get_status(key, response.code) {
    Some(body.binary())
  } else {
    None
  }
}

///|
fn accept_s3_get_status(
  key : String,
  status : Int32,
) -> Bool raise StorageError {
  if status == 404 {
    return false
  }
  // A complete-object GET did not request a range.
  if status == 206 || status < 200 || status >= 300 {
    raise StorageError::Refused("GET " + key + " -> " + status.to_string())
  }
  true
}

///|
pub async fn S3::delete(
  self : S3,
  key : String,
  now~ : String,
) -> Unit raise StorageError {
  let path = self.object_path(key)
  let request_headers = self.sign_request("DELETE", path, "", [], b"", now)
  let (response, _) = self.client.request_binary(
    @http.RequestMethod::Delete,
    self.url(path, ""),
    b"",
    extra_headers=request_headers,
  ) catch {
    _ => raise StorageError::Unavailable("request failed")
  }
  // S3 answers 204 for a delete; a missing key is still 204.
  if response.code < 200 || response.code >= 300 {
    raise StorageError::Refused(
      "DELETE " + key + " -> " + response.code.to_string(),
    )
  }
}

///|
/// A presigned URL: the full URL plus the query it carries.
pub struct PresignedUrl {
  url : String
}

///|
pub fn PresignedUrl::url(self : PresignedUrl) -> String {
  self.url
}

///|
/// Presign a `GET` for one object, so a browser can download it without
/// credentials. Expires after `expires_s` seconds.
pub fn S3::presign_get(
  self : S3,
  key : String,
  now~ : String,
  expires_s~ : Int32 = 3600,
) -> PresignedUrl raise StorageError {
  let path = self.object_path(key)
  let creds = Credentials::new(
    access_key=self.config.access_key,
    secret_key=self.config.secret_key,
    region=self.config.region,
  )
  let signed = presign(
    creds,
    host=self.host(),
    http_method="GET",
    uri=path,
    expires_s~,
    now~,
  ) catch {
    e => raise StorageError::Refused("presign failed: " + e.to_string())
  }
  { url: self.url(path, signed.query()), }
}

///|
/// Presign a `PUT` for one object, so a browser can upload directly. The
/// server never sees the bytes, and the browser never sees the secret key.
pub fn S3::presign_put(
  self : S3,
  key : String,
  now~ : String,
  expires_s~ : Int32 = 3600,
) -> PresignedUrl raise StorageError {
  let path = self.object_path(key)
  let creds = Credentials::new(
    access_key=self.config.access_key,
    secret_key=self.config.secret_key,
    region=self.config.region,
  )
  let signed = presign(
    creds,
    host=self.host(),
    http_method="PUT",
    uri=path,
    expires_s~,
    now~,
  ) catch {
    e => raise StorageError::Refused("presign failed: " + e.to_string())
  }
  { url: self.url(path, signed.query()), }
}

// ---------------------------------------------------------------------------
// Multipart upload
// ---------------------------------------------------------------------------

///|
/// One in-progress multipart upload.
///
/// `upload_id` is the server's handle. `parts` records the ETag of each part,
/// because the completion request must list them and a part that is not listed
/// is discarded by the store.
pub struct MultipartUpload {
  key : String
  upload_id : String
  mut parts : Array[(Int32, String)]
}

///|
pub fn MultipartUpload::key(self : MultipartUpload) -> String {
  self.key
}

///|
pub fn MultipartUpload::upload_id(self : MultipartUpload) -> String {
  self.upload_id
}

///|
/// Begin a multipart upload for `key` and return its handle.
///
/// The object does not exist until `complete` is called; abandoning the upload
/// leaves no object, so an interrupted upload is not a half-written object.
pub async fn S3::create_multipart(
  self : S3,
  key : String,
  now~ : String,
) -> MultipartUpload raise StorageError {
  let path = self.object_path(key)
  let request_headers = self.sign_request("POST", path, "uploads", [], b"", now)
  let (response, body) = self.client.post_binary(
    self.url(path, "uploads"),
    b"",
    extra_headers=request_headers,
  ) catch {
    _ => raise StorageError::Unavailable("request failed")
  }
  if response.code < 200 || response.code >= 300 {
    raise StorageError::Refused(
      "CreateMultipartUpload " + key + " -> " + response.code.to_string(),
    )
  }
  let xml = body.text() catch {
    _ => raise StorageError::Refused("CreateMultipartUpload: bad response")
  }
  let upload_id = match xml_tag(xml, "UploadId") {
    Some(id) => id
    None => raise StorageError::Refused("CreateMultipartUpload: no UploadId")
  }
  { key, upload_id, parts: [], }
}

///|
fn multipart_query(upload_id : String, part_number? : Int32) -> String {
  let params = [("uploadId", upload_id)]
  if part_number is Some(number) {
    params.push(("partNumber", number.to_string()))
  }
  canonical_query_pairs(params)
}

///|
/// Upload one part. Part numbers start at 1; the store concatenates them in
/// numeric order, regardless of arrival order.
pub async fn MultipartUpload::upload_part(
  s3 : S3,
  self : MultipartUpload,
  part_number : Int32,
  data : BytesView,
  now~ : String,
) -> Unit raise StorageError {
  if part_number < 1 || part_number > 10000 {
    raise StorageError::Refused("part number out of range")
  }
  let path = s3.object_path(self.key)
  let query = multipart_query(self.upload_id, part_number~)
  let request_headers = s3.sign_request("PUT", path, query, [], data, now)
  let (response, _) = s3.client.put_binary(
    s3.url(path, query),
    data,
    extra_headers=request_headers,
  ) catch {
    _ => raise StorageError::Unavailable("request failed")
  }
  if response.code < 200 || response.code >= 300 {
    raise StorageError::Refused(
      "UploadPart " +
      part_number.to_string() +
      " -> " +
      response.code.to_string(),
    )
  }
  let etag = match response.headers.get(@http.CaseInsensitiveString("etag")) {
    Some(v) => v
    None => raise StorageError::Refused("UploadPart: no ETag")
  }
  // Replace the entry if the same part number is uploaded again, so `complete`
  // lists each part once.
  self.parts = self.parts.filter(fn(pair) {
    let (n, _) = pair
    n != part_number
  })
  self.parts.push((part_number, etag))
}

///|
/// Finish the upload. The parts are sent sorted by number, which is the order
/// the store requires.
pub async fn MultipartUpload::complete(
  s3 : S3,
  self : MultipartUpload,
  now~ : String,
) -> Unit raise StorageError {
  let payload = multipart_completion_xml(self.parts)
  let path = s3.object_path(self.key)
  let query = multipart_query(self.upload_id)
  let request_headers = s3.sign_request("POST", path, query, [], payload, now)
  request_headers[@http.CaseInsensitiveString("Content-Type")] = "application/xml"
  let (response, body) = s3.client.post_binary(
    s3.url(path, query),
    payload,
    extra_headers=request_headers,
  ) catch {
    _ => raise StorageError::Unavailable("request failed")
  }
  check_multipart_completion(response.code, body.binary())
}

///|
fn multipart_completion_xml(parts : Array[(Int32, String)]) -> Bytes {
  let sorted = sort_parts(parts)
  let body = @buffer.Buffer()
  body.write_string_utf8("<CompleteMultipartUpload>")
  for pair in sorted {
    let (number, etag) = pair
    body.write_string_utf8("<Part><PartNumber>")
    body.write_string_utf8(number.to_string())
    body.write_string_utf8("</PartNumber><ETag>")
    for c in etag {
      match c {
        '&' => body.write_string_utf8("&amp;")
        '<' => body.write_string_utf8("&lt;")
        '>' => body.write_string_utf8("&gt;")
        _ => body.write_char_utf8(c)
      }
    }
    body.write_string_utf8("</ETag></Part>")
  }
  body.write_string_utf8("</CompleteMultipartUpload>")
  body.to_bytes()
}

///|
fn check_multipart_completion(
  status : Int32,
  body : Bytes,
) -> Unit raise StorageError {
  if status < 200 || status >= 300 {
    raise StorageError::Refused(
      "CompleteMultipartUpload -> " +
      status.to_string() +
      ": " +
      @utf8.decode_lossy(body),
    )
  }
  // S3 can send 200 before it knows whether completion succeeded.
  if multipart_completion_error_root(@utf8.decode_lossy(body)) {
    raise StorageError::Refused(
      "CompleteMultipartUpload: error in successful HTTP response",
    )
  }
}

///|
/// Check the root name, not occurrences of error text in a success document.
fn multipart_completion_error_root(text : String) -> Bool {
  let mut root = text[:].trim_start()
  if root.has_prefix("<?xml") &&
    root.length() > 5 &&
    completion_xml_space(root.code_unit_at(5)) {
    guard root.find("?>") is Some(end) else { return false }
    root = root[end + 2:].trim_start()
  }
  guard root.has_prefix("<Error") && root.length() > 6 else { return false }
  let boundary = root.code_unit_at(6)
  boundary == 0x3e ||
  completion_xml_space(boundary) ||
  root[6:].has_prefix("/>")
}

///|
fn completion_xml_space(unit : UInt16) -> Bool {
  unit == 0x20 || unit == 0x9 || unit == 0xa || unit == 0xd
}

///|
/// Abandon the upload. The store discards the parts; no object is created.
pub async fn MultipartUpload::abort(
  s3 : S3,
  self : MultipartUpload,
  now~ : String,
) -> Unit raise StorageError {
  let path = s3.object_path(self.key)
  let query = multipart_query(self.upload_id)
  let request_headers = s3.sign_request("DELETE", path, query, [], b"", now)
  let (response, _) = s3.client.request_binary(
    @http.RequestMethod::Delete,
    s3.url(path, query),
    b"",
    extra_headers=request_headers,
  ) catch {
    _ => raise StorageError::Unavailable("request failed")
  }
  if response.code < 200 || response.code >= 300 {
    raise StorageError::Refused(
      "AbortMultipartUpload -> " + response.code.to_string(),
    )
  }
}

///|
fn sort_parts(parts : Array[(Int32, String)]) -> Array[(Int32, String)] {
  let items = parts.copy()
  let n = items.length()
  let mut i = 1
  while i < n {
    let cur = items[i]
    let mut j = i
    while j > 0 && compare_pair(items[j - 1], cur) > 0 {
      items[j] = items[j - 1]
      j = j - 1
    }
    items[j] = cur
    i = i + 1
  }
  items
}

///|
fn compare_pair(a : (Int32, String), b : (Int32, String)) -> Int32 {
  let (an, _) = a
  let (bn, _) = b
  an - bn
}

///|
/// Extract the text of the first `<tag>…</tag>` in an XML document.
///
/// A full XML parser is not needed: S3 responses are machine-generated,
/// single-namespace, and the caller only wants a handful of scalar fields.
pub fn xml_tag(xml : String, tag : String) -> String? {
  let open = "<" + tag + ">"
  let close = "</" + tag + ">"
  let start = match xml.find(open) {
    Some(i) => i + open.length()
    None => return None
  }
  let rest = xml[start:]
  let end = match rest.find(close) {
    Some(i) => i
    None => return None
  }
  Some(rest[:end].to_owned())
}

///|
/// Every `<Key>…</Key>` in a `ListObjectsV2` response, in document order.
fn xml_keys(
  xml : String,
  max_keys? : Int32,
) -> Array[String] raise StorageError {
  let out = []
  let open = "<Key>"
  let close = "</Key>"
  let mut rest = xml[:]
  for ;; {
    let start = match rest.find(open) {
      Some(i) => i + open.length()
      None => break
    }
    if max_keys is Some(maximum) && out.length() >= maximum {
      raise StorageError::Refused("ListObjectsV2: too many keys in page")
    }
    let after = rest[start:]
    guard after.find(close) is Some(end) &&
      decode_s3_key_xml_text(after[:end]) is Some(key) else {
      raise StorageError::Refused("ListObjectsV2: bad response")
    }
    out.push(key)
    rest = after[end + close.length():]
  }
  out
}

///|
/// The `S3` client as the framework's `Storage` dependency.
///
/// A handler that takes a `&Storage` does not know whether the object lives on
/// local disk or in MinIO; the route factory decides. Listings use
/// `ListObjectsV2` with `prefix=` and one page of up to 1000 keys, which is the
/// common case; use S3::list_page for explicit continuation.
pub impl Storage for S3 with fn put(self, key, data) {
  S3::put(self, key, data, now=@util.now_amz())
}

///|
pub impl Storage for S3 with fn get(self, key) {
  S3::get(self, key, now=@util.now_amz())
}

///|
pub impl Storage for S3 with fn delete(self, key) {
  S3::delete(self, key, now=@util.now_amz())
}

///|
fn s3_list_query(prefix : String) -> String {
  canonical_query_pairs([("list-type", "2"), ("prefix", prefix)])
}

///|
pub impl Storage for S3 with fn list(self, prefix) {
  let path = if self.config.path_style { "/" + self.config.bucket } else { "/" }
  let query = s3_list_query(prefix)
  let request_headers = self.sign_request(
    "GET",
    path,
    query,
    [],
    b"",
    @util.now_amz(),
  )
  let (response, body) = self.client.get(
    self.url(path, query),
    extra_headers=request_headers,
  ) catch {
    _ => raise StorageError::Unavailable("request failed")
  }
  if response.code < 200 || response.code >= 300 {
    raise StorageError::Refused("ListObjectsV2 -> " + response.code.to_string())
  }
  let xml = body.text() catch {
    _ => raise StorageError::Refused("ListObjectsV2: bad response")
  }
  xml_keys(xml)
}
