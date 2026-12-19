///|
/// Serve one scripted forward-proxy response on an owned loopback port.
async fn with_proxy_loopback(
  respond : async (@socket.Tcp) -> Unit,
  body : async (UInt16, Ref[Bytes]) -> Unit,
) -> Unit {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer server.close()
  let port = server.local_addr().port
  let request = Ref(b"")
  @async.with_timeout(5000, async fn() {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, () => {
        let peer = server.accept()
        defer peer.close()
        let head = peer.read_until(b"\r\n\r\n", include_delimiter=true) catch {
          _ => None
        }
        request.val = match head {
          Some(data) => data
          None => b""
        }
        respond(peer)
      })
      body(port, request)
    })
  })
}

///|
async test "loopback forward proxy sends an absolute-form GET and returns it" {
  let response = @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nX-Test: yes\r\n\r\nhello",
  )
  with_proxy_loopback(
    async fn(peer) { peer.write(response) catch { _ => () } },
    async fn(port, request) {
      let proxy = HttpForwardProxy::parse(
        "http://127.0.0.1:" + port.to_string(),
      ) catch {
        _ => fail("proxy parse")
      }
      let client = Client::new().http_forward_proxy(proxy).timeout_ms(2000)
      defer client.close()
      let result = client.send(
        Request::new(verb="GET", url="http://origin.test/books?x=1"),
      ) catch {
        _ => fail("forwarded GET")
      }
      assert_eq(result.status, 200)
      assert_eq(result.body, b"hello")
      assert_eq(result.header("x-test"), Some("yes"))
      assert_eq(result.url, "http://origin.test/books?x=1")
      assert_eq(
        request.val,
        @utf8.encode(
          "GET http://origin.test/books?x=1 HTTP/1.1\r\nHost: origin.test\r\n\r\n",
        ),
      )
    },
  )
}

///|
async test "loopback forward proxy decodes chunked GET and bodyless HEAD" {
  let chunked = @utf8.encode(
    "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n",
  )
  with_proxy_loopback(
    async fn(peer) { peer.write(chunked) catch { _ => () } },
    async fn(port, request) {
      let proxy = HttpForwardProxy::parse(
        "http://127.0.0.1:" + port.to_string(),
      ) catch {
        _ => fail("proxy parse")
      }
      let client = Client::new().http_forward_proxy(proxy).timeout_ms(2000)
      defer client.close()
      let result = client.send_http_via_proxy(
        Request::new(verb="GET", url="http://origin.test/items"),
        proxy~,
      ) catch {
        _ => fail("chunked forward")
      }
      assert_eq(result.status, 200)
      assert_eq(result.body, b"hello")
      assert_true(
        @utf8.decode_lossy(request.val).has_prefix(
          "GET http://origin.test/items HTTP/1.1\r\n",
        ),
      )
    },
  )
  let head_reply = @utf8.encode("HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n")
  with_proxy_loopback(
    async fn(peer) { peer.write(head_reply) catch { _ => () } },
    async fn(port, request) {
      let proxy = HttpForwardProxy::parse(
        "http://127.0.0.1:" + port.to_string(),
      ) catch {
        _ => fail("proxy parse")
      }
      let client = Client::new().http_forward_proxy(proxy).timeout_ms(2000)
      defer client.close()
      let result = client.send_http_via_proxy(
        Request::new(verb="HEAD", url="http://origin.test/items"),
        proxy~,
      ) catch {
        _ => fail("HEAD forward")
      }
      assert_eq(result.status, 200)
      assert_eq(result.body, b"")
      assert_true(
        @utf8.decode_lossy(request.val).has_prefix(
          "HEAD http://origin.test/items HTTP/1.1\r\n",
        ),
      )
    },
  )
}

///|
async test "loopback forward proxy rejects invalid requests, 407, overflow, malformed responses, and unreachable proxies" {
  let proxy = HttpForwardProxy::parse("http://127.0.0.1:1") catch {
    _ => fail("proxy parse")
  }
  for
    request in [
      Request::new(verb="GET", url="http://origin.test/x").header("X-Test", "1"),
      Request::new(verb="GET", url="http://origin.test/x").body(b"x"),
    ] {
    let refused = try {
      ignore(Client::new().send_http_via_proxy(request, proxy~))
      false
    } catch {
      ClientError::Io(message) =>
        message == "HTTP proxy requests must be headerless and bodyless"
      _ => false
    }
    assert_true(refused)
  }
  let put = try {
    ignore(
      Client::new().send_http_via_proxy(
        Request::new(verb="PUT", url="http://origin.test/x"),
        proxy~,
      ),
    )
    false
  } catch {
    ClientError::Io(message) =>
      message == "HTTP proxy requests require GET or HEAD"
    _ => false
  }
  assert_true(put)
  for client in [Client::new().timeout_ms(0), Client::new().max_body_bytes(-1L)] {
    let refused = try {
      ignore(
        client.send_http_via_proxy(
          Request::new(verb="GET", url="http://origin.test/x"),
          proxy~,
        ),
      )
      false
    } catch {
      ClientError::Io(message) =>
        message == "unsupported HTTP proxy exchange limits"
      _ => false
    }
    assert_true(refused)
  }
  let reservation = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  let dead_port = reservation.local_addr().port
  reservation.close()
  let dead_proxy = HttpForwardProxy::parse(
    "http://127.0.0.1:" + dead_port.to_string(),
  ) catch {
    _ => fail("dead proxy parse")
  }
  let refused_connect = try {
    ignore(
      Client::new()
      .timeout_ms(2000)
      .send_http_via_proxy(
        Request::new(verb="GET", url="http://origin.test/x"),
        proxy=dead_proxy,
      ),
    )
    false
  } catch {
    ClientError::Connect(message) => message == "cannot connect to HTTP proxy"
    _ => false
  }
  assert_true(refused_connect)
  let forbidden = @utf8.encode(
    "HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n",
  )
  with_proxy_loopback(
    async fn(peer) { peer.write(forbidden) catch { _ => () } },
    async fn(port, _request) {
      let proxy = HttpForwardProxy::parse(
        "http://127.0.0.1:" + port.to_string(),
      ) catch {
        _ => fail("proxy parse")
      }
      let refused = try {
        ignore(
          Client::new()
          .timeout_ms(2000)
          .send_http_via_proxy(
            Request::new(verb="GET", url="http://origin.test/x"),
            proxy~,
          ),
        )
        false
      } catch {
        ClientError::Connect(message) => message.contains("407")
        _ => false
      }
      assert_true(refused)
    },
  )
  let big = @utf8.encode(
    "HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\n0123456789",
  )
  with_proxy_loopback(async fn(peer) { peer.write(big) catch { _ => () } }, async fn(
    port,
    _request,
  ) {
    let proxy = HttpForwardProxy::parse("http://127.0.0.1:" + port.to_string()) catch {
      _ => fail("proxy parse")
    }
    let capped = try {
      ignore(
        Client::new()
        .timeout_ms(2000)
        .max_body_bytes(3L)
        .send_http_via_proxy(
          Request::new(verb="GET", url="http://origin.test/x"),
          proxy~,
        ),
      )
      false
    } catch {
      ClientError::BodyTooLarge(limit) => limit == 3L
      _ => false
    }
    assert_true(capped)
  })
  for payload in [b"garbage\r\n\r\n", b""] {
    with_proxy_loopback(
      async fn(peer) {
        if payload.length() > 0 {
          peer.write(payload) catch {
            _ => ()
          }
        }
      },
      async fn(port, _request) {
        let proxy = HttpForwardProxy::parse(
          "http://127.0.0.1:" + port.to_string(),
        ) catch {
          _ => fail("proxy parse")
        }
        let failed = try {
          ignore(
            Client::new()
            .timeout_ms(2000)
            .send_http_via_proxy(
              Request::new(verb="GET", url="http://origin.test/x"),
              proxy~,
            ),
          )
          false
        } catch {
          ClientError::Io(message) => message == "HTTP proxy exchange failed"
          _ => false
        }
        assert_true(failed)
      },
    )
  }
}

///|
async test "loopback forward proxy maps its deadline to Timeout" {
  with_proxy_loopback(async fn(_peer) { @async.sleep(1000) }, async fn(
    port,
    _request,
  ) {
    let proxy = HttpForwardProxy::parse("http://127.0.0.1:" + port.to_string()) catch {
      _ => fail("proxy parse")
    }
    let timed_out = try {
      ignore(
        Client::new()
        .timeout_ms(60)
        .send_http_via_proxy(
          Request::new(verb="GET", url="http://origin.test/x"),
          proxy~,
        ),
      )
      false
    } catch {
      ClientError::Timeout => true
      _ => false
    }
    assert_true(timed_out)
  })
}
