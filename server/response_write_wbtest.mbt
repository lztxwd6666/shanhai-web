///|
test "response write observer maps only confirmed local dispositions" {
  let seen : Array[(@web.WireProtocol, Int32, String?)] = []
  let observer : ((@web.WireProtocol, Int32, String?) -> Unit raise)? = Some((
    wire,
    status,
    route,
  ) => seen.push((wire, status, route)))
  let route = Some("/report")
  notify_response_write(
    observer,
    Http11,
    LocalResponseWrite::checked(true),
    200,
    route,
  )
  notify_response_write(observer, Http2, ConfirmedH2UpgradeFallback, 101, route)
  notify_response_write(observer, Http3, Unconfirmed, 200, route)
  notify_response_write(None, Http3, Confirmed, 200, route)
  assert_eq(seen, [(Http11, 200, route), (Http2, 501, route)])
  assert_eq(@web.RequestOutcomeKind::Completed.label(), "completed")
}
