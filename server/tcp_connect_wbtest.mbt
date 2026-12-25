///|
test "numeric TCP peers preserve explicit ports or use only the supplied default" {
  let v4 = parse_numeric_tcp_peer("127.0.0.1:3128", default_port=80)
  assert_eq(v4.to_string(), "127.0.0.1:3128")
  let v6 = parse_numeric_tcp_peer("[::1]", default_port=80)
  assert_eq(v6.to_string(), "[::1]:80")
  let plain = parse_numeric_tcp_peer("127.0.0.1", default_port=80)
  assert_eq(plain.to_string(), "127.0.0.1:80")
}

///|
test "numeric TCP peers reject hostnames, wildcard addresses and absent ports" {
  for
    authority in [
      "relay.test:3128", "0.0.0.0:3128", "[::]:3128", "127.0.0.1", "127.0.0.1:0",
    ] {
    let rejected = try {
      ignore(parse_numeric_tcp_peer(authority, default_port=0))
      false
    } catch {
      TcpConnectError::BadEndpoint => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
async test "explicit TCP connect rejects a nonpositive deadline before opening" {
  let rejected = try {
    ignore(TcpTransport::connect_numeric("127.0.0.1:1", timeout_ms=0))
    false
  } catch {
    TcpConnectError::InvalidTimeout(0) => true
    _ => false
  }
  assert_true(rejected)
}

///|
async test "concrete fallback checks and tries the two families in order" {
  let v4 = @socket.Addr::parse("127.0.0.1:1234")
  let v6 = @socket.Addr::parse("[::1]:1234")
  for (first, second) in [(v4, v6), (v6, v4)] {
    let dials = []
    let selected = connect_concrete_candidates(
      first,
      fallback=true,
      protocol => {
        assert_true(
          match (first.ip, protocol) {
            (@socket.IpAddr::Ipv4(_), @socket.OnlyV6)
            | (@socket.IpAddr::Ipv6(_, ..), @socket.OnlyV4) => true
            _ => false
          },
        )
        second
      },
      peer => {
        dials.push(peer)
        if peer == first {
          raise Failure("fixture first family unavailable")
        }
        peer
      },
    )
    assert_eq(selected, second)
    assert_eq(dials, [first, second])
  }
}

///|
async test "concrete candidate fallback refuses either wildcard before dialing" {
  let v4 = @socket.Addr::parse("127.0.0.1:1234")
  let v6 = @socket.Addr::parse("[::1]:1234")
  let any4 = @socket.Addr::parse("0.0.0.0:1234")
  let any6 = @socket.Addr::parse("[::]:1234")
  let scoped_any6 = @socket.Addr::Addr(
    @socket.IpAddr::v6(Bytes::make(16, 0), scope_id=1),
    1234,
  )
  for
    (first, second, expected) in [
      (any4, v6, []),
      (any6, v4, []),
      (v4, any6, [v4]),
      (v6, any4, [v6]),
      (scoped_any6, v4, []),
      (v4, scoped_any6, [v4]),
    ] {
    let dials = []
    let refused = try {
      let _result : @socket.Addr = connect_concrete_candidates(
        first,
        fallback=true,
        _ => second,
        peer => {
          dials.push(peer)
          raise Failure("fixture first family unavailable")
        },
      )
      false
    } catch {
      TcpConnectError::BadEndpoint => true
      err => raise err
    }
    assert_true(refused)
    assert_eq(dials, expected)
  }
}

///|
async test "concrete fallback never repeats a candidate and is off by default" {
  let first = @socket.Addr::parse("127.0.0.1:1234")
  for
    (fallback, candidate) in [
      (false, first),
      (true, first),
      (true, @socket.Addr::parse("127.0.0.2:1234")),
      (true, @socket.Addr::parse("[::1]:4321")),
    ] {
    let mut resolves = 0
    let dials = []
    let failed = try {
      ignore(
        connect_concrete_candidates(
          first,
          fallback~,
          _ => {
            resolves += 1
            candidate
          },
          fn(peer) -> @socket.Addr raise {
            dials.push(peer)
            raise Failure("fixture first family unavailable")
          },
        ),
      )
      false
    } catch {
      Failure(_) => true
      err => raise err
    }
    assert_true(failed)
    assert_eq(dials, [first])
    assert_eq(resolves, if fallback { 1 } else { 0 })
  }
  for host in ["127.0.0.1", "0.0.0.0"] {
    assert_true(numeric_tcp_host(host))
  }
  assert_false(numeric_tcp_host("localhost"))
}

///|
async test "existing and opt-in hostname connect reject wildcard literals" {
  for fallback_other_family in [false, true] {
    let refused = try {
      ignore(
        TcpTransport::connect_host_once(
          "0.0.0.0",
          port=1,
          timeout_ms=1000,
          fallback_other_family~,
        ),
      )
      false
    } catch {
      TcpConnectError::BadEndpoint => true
      err => raise err
    }
    assert_true(refused)
  }
  let invalid = try {
    ignore(TcpTransport::connect_host_once("", port=1, timeout_ms=1000))
    false
  } catch {
    TcpConnectError::BadEndpoint => true
    err => raise err
  }
  assert_true(invalid)
}

///|
async test "concrete fallback candidates share the existing connect deadline" {
  let first = @socket.Addr::parse("[::1]:1234")
  let second = @socket.Addr::parse("127.0.0.1:1234")
  for first_stalls in [false, true] {
    let mut resolving_other = false
    let dials = []
    let expired = try {
      ignore(
        connect_tcp_once(100, () => {
          connect_concrete_candidates(
            first,
            fallback=true,
            _ => {
              resolving_other = true
              @async.sleep(100)
              second
            },
            peer => {
              dials.push(peer)
              @async.sleep(if first_stalls { 150 } else { 30 })
              raise Failure("fixture first family unavailable")
            },
          )
        }),
      )
      false
    } catch {
      TcpConnectError::Timeout => true
      err => raise err
    }
    assert_true(expired)
    assert_eq(resolving_other, !first_stalls)
    assert_eq(dials, [first])
  }
}

///|
fn mapped_tcp_fixture_peer(last : Bytes) -> @socket.Addr {
  @socket.Addr::Addr(
    @socket.IpAddr::v6(
      b"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xff\xff" + last,
    ),
    1234,
  )
}

///|
async test "mapped unspecified alternate-mode peers are refused before either fake dial" {
  let any_mapped = mapped_tcp_fixture_peer(b"\x00\x00\x00\x00")
  let v4 = @socket.Addr::parse("127.0.0.1:1234")
  for
    (first, second, expected) in [(any_mapped, v4, []), (v4, any_mapped, [v4])] {
    let dials = []
    let refused = try {
      let _result : @socket.Addr = connect_concrete_candidates(
        first,
        fallback=true,
        _ => second,
        peer => {
          dials.push(peer)
          raise Failure("fixture connect failed")
        },
      )
      false
    } catch {
      TcpConnectError::BadEndpoint => true
      _ => false
    }
    assert_true(refused)
    assert_eq(dials, expected)
  }
}

///|
async test "mapped concrete first result works but cannot cause another effective IPv4 dial" {
  let v4 = @socket.Addr::parse("127.0.0.1:1234")
  let mapped = mapped_tcp_fixture_peer(b"\x7f\x00\x00\x01")
  let different_mapped = mapped_tcp_fixture_peer(b"\x7f\x00\x00\x02")
  let mut resolves = 0
  let dials = []
  let result = connect_concrete_candidates(
    mapped,
    fallback=true,
    _ => {
      resolves += 1
      v4
    },
    peer => {
      dials.push(peer)
      peer
    },
  )
  assert_eq(result, mapped)
  assert_eq(dials, [mapped])
  assert_eq(resolves, 0)
  for
    (first, other, expected_resolves) in [
      (mapped, v4, 0),
      (v4, mapped, 1),
      (v4, different_mapped, 1),
    ] {
    let mut alternate_resolves = 0
    let tried = []
    let failed = try {
      let _result : @socket.Addr = connect_concrete_candidates(
        first,
        fallback=true,
        _ => {
          alternate_resolves += 1
          other
        },
        peer => {
          tried.push(peer)
          if peer == first {
            raise Failure("fixture first connect failed")
          }
          peer
        },
      )
      false
    } catch {
      Failure(_) => true
      _ => false
    }
    assert_true(failed)
    assert_eq(tried, [first])
    assert_eq(alternate_resolves, expected_resolves)
  }
}

///|
async test "default concrete selection keeps the old scoped and mapped fake-candidate guard" {
  let mapped_zero = mapped_tcp_fixture_peer(b"\x00\x00\x00\x00")
  let scoped_zero = @socket.Addr::Addr(
    @socket.IpAddr::v6(Bytes::make(16, 0), scope_id=1),
    1234,
  )
  for peer in [mapped_zero, scoped_zero] {
    let dials = []
    let selected = connect_concrete_candidates(
      peer,
      fallback=false,
      _ => fail("default one-address selection must not resolve again"),
      candidate => {
        dials.push(candidate)
        candidate
      },
    )
    assert_eq(selected, peer)
    assert_eq(dials, [peer])
  }
}
