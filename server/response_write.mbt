///|
/// A complete final response handed to the local writer, not a peer ACK.
priv enum LocalResponseWrite {
  Confirmed
  ConfirmedH2UpgradeFallback
  Unconfirmed
}

///|
fn LocalResponseWrite::checked(written : Bool) -> LocalResponseWrite {
  if written {
    Confirmed
  } else {
    Unconfirmed
  }
}

///|
fn notify_response_write(
  observer : ((@web.WireProtocol, Int32, String?) -> Unit raise)?,
  wire : @web.WireProtocol,
  outcome : LocalResponseWrite,
  status : Int32,
  route_pattern : String?,
) -> Unit {
  if observer is Some(notify) {
    let actual_status = match outcome {
      Confirmed => status
      ConfirmedH2UpgradeFallback => 501
      Unconfirmed => return
    }
    guard actual_status >= 200 || (wire is Http11 && actual_status == 101) else {
      return
    }
    notify(wire, actual_status, route_pattern) catch {
      _ => ()
    }
  }
}
