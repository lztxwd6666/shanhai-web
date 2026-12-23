///|
/// One bounded ListObjectsV2 page in service order. An absent continuation
/// means the service reports the listing complete.
pub(all) struct S3ListPage {
  keys : Array[String]
  next_token : String?
}

///|
let s3_list_page_max_bytes : Int32 = 16 * 1024 * 1024

///|
fn s3_list_scalar(
  xml : StringView,
  name : String,
) -> StringView? raise StorageError {
  let open = "<" + name + ">"
  let close = "</" + name + ">"
  guard xml.find(open) is Some(i) else { return None }
  let rest = xml[i + open.length():]
  guard rest.find(close) is Some(end) &&
    !rest[:end].contains("<") &&
    !rest[end + close.length():].contains(open) else {
    raise StorageError::Refused("ListObjectsV2: bad pagination field")
  }
  Some(rest[:end])
}

///|
fn s3_decode_list_page(xml : String) -> S3ListPage raise StorageError {
  let keys = xml_keys(xml, max_keys=1000)
  let next_token = match s3_list_scalar(xml, "IsTruncated") {
    Some("false") => None
    Some("true") => {
      guard s3_list_scalar(xml, "NextContinuationToken") is Some(raw) &&
        raw.length() <= 49152 &&
        decode_s3_key_xml_text(raw) is Some(token) &&
        s3_valid_list_token(token) else {
        raise StorageError::Refused(
          "ListObjectsV2: missing or invalid continuation",
        )
      }
      Some(token)
    }
    _ =>
      raise StorageError::Refused(
        "ListObjectsV2: missing or invalid IsTruncated",
      )
  }
  { keys, next_token, }
}

///|
fn s3_valid_list_token(token : String) -> Bool {
  !token.is_empty() &&
  token.length() <= 8192 &&
  @utf8.encode(token).length() <= 8192
}

///|
/// Read one ListObjectsV2 page: at most 1000 keys and 16 MiB of XML.
/// Pass next_token back unchanged with the same prefix and bucket. This
/// operation makes one HTTP request and does not fetch additional pages.
pub async fn S3::list_page(
  self : S3,
  prefix : String,
  continuation_token? : String,
  now~ : String,
) -> S3ListPage raise StorageError {
  guard prefix.length() <= 1024 && @utf8.encode(prefix).length() <= 1024 else {
    raise StorageError::Refused("ListObjectsV2: prefix exceeds 1024 bytes")
  }
  let pairs = [("list-type", "2"), ("prefix", prefix), ("max-keys", "1000")]
  if continuation_token is Some(token) {
    guard s3_valid_list_token(token) else {
      raise StorageError::Refused("ListObjectsV2: invalid continuation token")
    }
    pairs.push(("continuation-token", token))
  }
  let path = if self.config.path_style { "/" + self.config.bucket } else { "/" }
  let query = canonical_query_pairs(pairs)
  let request_headers = self.sign_request("GET", path, query, [], b"", now)
  let (response, connection) = self.client.get_stream(
    self.url(path, query),
    extra_headers=request_headers,
  ) catch {
    _ => {
      if @async.is_being_cancelled() {
        @async.pause()
      }
      raise StorageError::Unavailable("request failed")
    }
  }
  defer connection.close()
  guard response.code >= 200 && response.code < 300 else {
    raise StorageError::Refused("ListObjectsV2 -> " + response.code.to_string())
  }
  let buffer = @buffer.Buffer()
  let chunk = FixedArray::make(16384, b'\x00')
  let mut total = 0
  for ;; {
    let n = connection.read_into(chunk.mut_view()) catch {
      _ => {
        if @async.is_being_cancelled() {
          @async.pause()
        }
        raise StorageError::Unavailable("ListObjectsV2 response read failed")
      }
    }
    if n == 0 {
      break
    }
    guard n <= s3_list_page_max_bytes - total else {
      raise StorageError::Refused("ListObjectsV2: response exceeds 16 MiB")
    }
    total += n
    buffer.write_bytesview(Bytes::from_array(chunk[:n]))
  }
  let xml = @utf8.decode(buffer.to_bytes()) catch {
    _ => raise StorageError::Refused("ListObjectsV2: bad response")
  }
  s3_decode_list_page(xml)
}

///|
test "page decodes key and opaque continuation exactly once" {
  let page = s3_decode_list_page(
    "<ListBucketResult><IsTruncated>true</IsTruncated><Contents><Key>exports/Café &amp; Tea.txt</Key></Contents><NextContinuationToken>p/+=&amp;amp;</NextContinuationToken></ListBucketResult>",
  )
  assert_eq(page.keys, ["exports/Café & Tea.txt"])
  assert_eq(page.next_token, Some("p/+=&amp;"))
}
