///|
fn https2_redirect_fixture(
  url : Url,
  status : Int32,
  headers~ : Array[(String, String)] = [],
  body~ : Bytes = b"",
) -> Response {
  { status, headers, body, url: url.to_string(), }
}

///|
async test "HTTPS2 redirects retain the original authority and resolve each relative target" {
  let calls = []
  let result = follow_https2_chain(
    Url::parse("https://Catalog.Example/library/old"),
    timeout_ms=1000,
    max_hops=2,
    exchange=url => {
      calls.push(url.to_string())
      match url.path {
        "/library/old" =>
          https2_redirect_fixture(url, 308, headers=[
            ("Location", "../index?section=books"),
          ])
        "/index" =>
          https2_redirect_fixture(url, 303, headers=[
            ("location", "HTTPS://catalog.example:443/books#details"),
          ])
        _ => https2_redirect_fixture(url, 200, body=b"books")
      }
    },
  )
  assert_eq(calls, [
    "https://Catalog.Example/library/old", "https://Catalog.Example/index?section=books",
    "https://Catalog.Example/books",
  ])
  assert_eq(result.body, b"books")
  assert_eq(result.url, "https://Catalog.Example/books")
}

///|
async test "HTTPS2 redirects stop before another exchange for another origin or ambiguous Location" {
  for
    headers in [
      [("location", "https://archive.example/books")],
      [("location", "http://catalog.example/books")],
      [("location", "https://catalog.example:8443/books")],
      [("location", "/books"), ("location", "/authors")],
    ] {
    let mut calls = 0
    let refused = try {
      ignore(
        follow_https2_chain(
          Url::parse("https://catalog.example/library"),
          timeout_ms=1000,
          max_hops=1,
          exchange=url => {
            calls += 1
            https2_redirect_fixture(url, 302, headers~)
          },
        ),
      )
      false
    } catch {
      ClientError::BadRedirect(_) => true
      _ => false
    }
    assert_true(refused)
    assert_eq(calls, 1)
  }
}

///|
async test "HTTPS2 redirect hop exhaustion does not call the exchange again" {
  let mut calls = 0
  let stopped = try {
    ignore(
      follow_https2_chain(
        Url::parse("https://catalog.example/library"),
        timeout_ms=1000,
        max_hops=1,
        exchange=url => {
          calls += 1
          https2_redirect_fixture(url, 307, headers=[("location", "/books")])
        },
      ),
    )
    false
  } catch {
    ClientError::TooManyRedirects => true
    _ => false
  }
  assert_true(stopped)
  assert_eq(calls, 2)
}

///|
async test "HTTPS2 redirect deadline does not restart on the second exchange" {
  let mut calls = 0
  let finished_second = Ref(false)
  let timed_out = try {
    ignore(
      follow_https2_chain(
        Url::parse("https://catalog.example/library"),
        // Total budget 600 ms; the first exchange takes ~360 ms, leaving
        // ~240 ms for a second 420 ms exchange (>=180 ms on every side of the
        // deadline, so a slow runner does not decide the outcome).
        timeout_ms=600,
        max_hops=1,
        exchange=url => {
          calls += 1
          @async.sleep(if url.path == "/library" { 360 } else { 420 })
          if url.path == "/library" {
            https2_redirect_fixture(url, 308, headers=[("location", "/books")])
          } else {
            finished_second.val = true
            https2_redirect_fixture(url, 200)
          }
        },
      ),
    )
    false
  } catch {
    ClientError::Timeout => true
    _ => false
  }
  assert_true(timed_out)
  assert_eq(calls, 2)
  assert_false(finished_second.val)
}

///|
async test "HTTPS2 redirect wrapper does not replay a POST" {
  let request = Request::new(verb="POST", url="https://catalog.example/books")
    .header("content-type", "text/plain")
    .body(b"books")
  let refused = try {
    ignore(
      Client::new().send_https2_follow_same_origin(
        request,
        peer="not-a-numeric-peer",
        max_hops=1,
      ),
    )
    false
  } catch {
    ClientError::Io("HTTPS HTTP/2 redirects require GET or HEAD") => true
    _ => false
  }
  assert_true(refused)
}

///|
async test "HTTPS2 redirect CONNECT requires an explicit proxy peer" {
  let request = Request::new(verb="GET", url="https://catalog.example/books")
  let rejected = try {
    ignore(
      Client::new().send_https2_follow_same_origin(
        request,
        max_hops=1,
        http_connect=true,
      ),
    )
    false
  } catch {
    ClientError::Connect("HTTPS HTTP/2 CONNECT requires an explicit peer") =>
      true
    _ => false
  }
  assert_true(rejected)
}

///|
async test "HTTPS2 redirect wrapper guards invalid origins, hop budgets, and deadlines" {
  let get = Request::new(verb="GET", url="https://catalog.example/books")
  let plain = try {
    ignore(
      Client::new().send_https2_follow_same_origin(
        Request::new(verb="GET", url="http://catalog.example/books"),
        max_hops=1,
      ),
    )
    false
  } catch {
    ClientError::BadUrl("HTTPS HTTP/2 redirects require an HTTPS origin") =>
      true
    _ => false
  }
  assert_true(plain)
  for hops in [-1, 17] {
    let stopped = try {
      ignore(Client::new().send_https2_follow_same_origin(get, max_hops=hops))
      false
    } catch {
      ClientError::BadRedirect(message) =>
        message == "HTTPS HTTP/2 max_hops must be between 0 and 16"
      _ => false
    }
    assert_true(stopped)
  }
  let expired = try {
    ignore(
      Client::new()
      .timeout_ms(0)
      .send_https2_follow_same_origin(get, max_hops=1),
    )
    false
  } catch {
    ClientError::Io(message) =>
      message == "unsupported HTTPS HTTP/2 redirect deadline"
    _ => false
  }
  assert_true(expired)
  let cookied = Client::new()
  cookied.store_cookie("catalog.example", "a=b")
  let exchange_rejected = try {
    ignore(cookied.send_https2_follow_same_origin(get, max_hops=1))
    false
  } catch {
    ClientError::Io(message) =>
      message == "one-shot HTTPS HTTP/2 does not send stored cookies"
    _ => false
  }
  assert_true(exchange_rejected)
}
