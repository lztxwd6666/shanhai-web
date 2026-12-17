///|
test "client response head reads interim and final HPACK field sections" {
  let decoder = Decoder::new()
  let interim = encode_fields([
    Field::{ name: ":status", value: "103", },
    { name: "link", value: "</catalog.css>; rel=preload", },
  ])
  guard parse_client_response_head(decoder.decode(interim)) is Some(hint) else {
    fail("expected informational response")
  }
  assert_eq(hint.status, 103)
  assert_eq(hint.fields.map(f => f.name), ["link"])
  let final_block = encode_fields([
    Field::{ name: ":status", value: "200", },
    { name: "content-type", value: "text/plain", },
    { name: "set-cookie", value: "layout=list", },
    { name: "set-cookie", value: "sort=title", },
  ])
  guard parse_client_response_head(decoder.decode(final_block)) is Some(head) else {
    fail("expected final response")
  }
  assert_eq(head.status, 200)
  assert_eq(head.fields.map(f => (f.name, f.value)), [
    ("content-type", "text/plain"),
    ("set-cookie", "layout=list"),
    ("set-cookie", "sort=title"),
  ])
}
