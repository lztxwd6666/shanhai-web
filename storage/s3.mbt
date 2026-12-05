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
fn S3::host(self : S3) -> String {
  // `endpoint` has a scheme; the Host header and the signature want the
  // authority alone.
  match self.config.endpoint.find("://") {
    Some(i) => self.config.endpoint[i + 3:].to_owned()
    None => self.config.endpoint
  }
}

///|
/// The path part of the URL for an object key.
fn S3::object_path(self : S3, key : String) -> String {
  if self.config.path_style {
    "/" + self.config.bucket + "/" + key
  } else {
    "/" + key
  }
}

///|
/// Sign a request and turn it into the header map the HTTP client wants.
fn S3::signed_headers(
  self : S3,
  http_method : String,
  path : String,
  extra : Array[(String, String)],
  payload : BytesView,
  now : String,
) -> (Array[(String, String)], Signed) raise StorageError {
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
    query="",
    headers~,
    payload~,
    now~,
  ) catch {
    e => raise StorageError::Refused("signing failed: " + e.to_string())
  }
  (headers, signed)
}

///|
pub async fn S3::put(
  self : S3,
  key : String,
  data : BytesView,
  now~ : String,
) -> Unit raise StorageError {
  let path = self.object_path(key)
  let (headers, signed) = self.signed_headers("PUT", path, [], data, now)
  let request_headers : Map[@http.CaseInsensitiveString, String] = Map([])
  for pair in headers {
    let (k, v) = pair
    request_headers[@http.CaseInsensitiveString(k)] = v
  }
  request_headers[@http.CaseInsensitiveString("x-amz-date")] = signed.amz_date()
  request_headers[@http.CaseInsensitiveString("x-amz-content-sha256")] = signed.content_sha256()
  request_headers[@http.CaseInsensitiveString("Authorization")] = signed.authorization()
  // MinIO answers 411 without a Content-Length (it will not accept a chunked
  // body for a PUT), and S3 requires the signed payload length too.
  request_headers[@http.CaseInsensitiveString("Content-Length")] = data
    .length()
    .to_string()
  let (response, _body) = self.client.put_binary(
    self.config.endpoint + path,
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
pub async fn S3::get(
  self : S3,
  key : String,
  now~ : String,
) -> Bytes? raise StorageError {
  let path = self.object_path(key)
  let (headers, signed) = self.signed_headers("GET", path, [], b"", now)
  let request_headers : Map[@http.CaseInsensitiveString, String] = Map([])
  for pair in headers {
    let (k, v) = pair
    request_headers[@http.CaseInsensitiveString(k)] = v
  }
  request_headers[@http.CaseInsensitiveString("x-amz-date")] = signed.amz_date()
  request_headers[@http.CaseInsensitiveString("x-amz-content-sha256")] = signed.content_sha256()
  request_headers[@http.CaseInsensitiveString("Authorization")] = signed.authorization()
  let (response, body) = self.client.get(
    self.config.endpoint + path,
    extra_headers=request_headers,
  ) catch {
    _ => raise StorageError::Unavailable("request failed")
  }
  if response.code == 404 {
    return None
  }
  if response.code < 200 || response.code >= 300 {
    raise StorageError::Refused(
      "GET " + key + " -> " + response.code.to_string(),
    )
  }
  let bytes = body.binary()
  Some(bytes)
}

///|
pub async fn S3::delete(
  self : S3,
  key : String,
  now~ : String,
) -> Unit raise StorageError {
  let path = self.object_path(key)
  let (headers, signed) = self.signed_headers("DELETE", path, [], b"", now)
  let request_headers : Map[@http.CaseInsensitiveString, String] = Map([])
  for pair in headers {
    let (k, v) = pair
    request_headers[@http.CaseInsensitiveString(k)] = v
  }
  request_headers[@http.CaseInsensitiveString("x-amz-date")] = signed.amz_date()
  request_headers[@http.CaseInsensitiveString("x-amz-content-sha256")] = signed.content_sha256()
  request_headers[@http.CaseInsensitiveString("Authorization")] = signed.authorization()
  let (response, _) = self.client.request_binary(
    @http.RequestMethod::Delete,
    self.config.endpoint + path,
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
