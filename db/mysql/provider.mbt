///|
/// Diagnostics for the Connector/C library loaded by this process.
/// The library string is a loader candidate, not an installed file identity.
pub struct ProviderInfo {
  library : String
  release : String
}

///|
/// Report the selected client library and its reported release without
/// connecting to a server. None means the adapter could not obtain both.
/// The release is not the server version or evidence of prepared-bind ABI
/// compatibility.
pub fn provider_info() -> ProviderInfo? {
  guard read_provider_info(0) is Some(library) &&
    read_provider_info(1) is Some(release) else {
    return None
  }
  Some({ library, release, })
}

///|
fn read_provider_info(field : Int32) -> String? {
  let buf = Bytes::from_array(FixedArray::make(512, b'\x00'))
  let length = sh_mysql_provider_info(field, buf, buf.length())
  if length > 0 {
    Some(@utf8.decode_lossy(buf[:length]))
  } else {
    None
  }
}

///|
#borrow(buf)
extern "C" fn sh_mysql_provider_info(
  field : Int32,
  buf : Bytes,
  capacity : Int32,
) -> Int32 = "sh_mysql_provider_info"
