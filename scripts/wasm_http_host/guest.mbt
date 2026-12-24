///|
/// The host passes its raw request-target string as an opaque Wasm externref.
#external
type HostTarget

///|
fn code_at(value : HostTarget, index : Int32) -> Int32 = "orders" "code_at"

///|
let order_route : @router.Pattern = @router.Pattern::compile(
  "/orders/{id:\\d+}",
) catch {
  _ => abort("invalid constant order route")
}

///|
/// Return the validated order ID (1..100) or a negative HTTP status.
/// Only the GET target is passed; the host owns methods, sockets and HTTP framing.
#export_name("order_id")
pub fn lookup_order(target : HostTarget, length : Int32) -> Int32 {
  guard length > 0 && length <= 1024 else { return -400 }
  let text = StringBuilder()
  for i in 0..<length {
    let code = code_at(target, i)
    guard code >= 0x21 && code <= 0x7e else { return -400 }
    text.write_char(code.unsafe_to_char())
  }
  let (path, _) = @http.split_target(text.to_string())
  guard order_route.match_path(path) is Some([("id", value)]) else {
    return -404
  }
  let id = @string.parse_int64(value) catch { _ => return -422 }
  guard @validation.int_range(["id"], id, min=1L, max=100L) is None else {
    return -422
  }
  id.to_int()
}
