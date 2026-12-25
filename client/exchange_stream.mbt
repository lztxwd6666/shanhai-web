///|
/// Send a bounded known-length POST and consume its final response without
/// buffering it, over one private verified HTTPS connection, direct or through
/// configured CONNECT, or trusted-network explicit HTTP (direct or through a
/// configured forward proxy). The request has an empty buffered body. Verified
/// HTTPS accepts optional Accept and one explicit origin Bearer Authorization;
/// direct HTTP accepts optional Accept without credentials. Plain forward
/// requests cannot carry caller headers. Supply Content-Type and
/// Content-Length separately. The producer stops after the exact length or an
/// earlier final response; it is joined before any response callback.
/// Response callback cancellation cleanup cannot resume delivery or return
/// normal completion after an expired deadline.
/// No credential storage, cookies, redirects, retries, replay or pool.
/// Verified H1 also accepts close-delimited responses only through a TLS
/// close-notify; plain HTTP responses stay fixed-length or chunked.
/// This is a sequential handoff, not a duplex API.
pub async fn Client::exchange_stream(
  self : Client,
  request : Request,
  content_type~ : String,
  content_length~ : Int64,
  next_chunk~ : async () -> Bytes?,
  on_head~ : async (ResponseStreamHead) -> Unit = _ => (),
  on_chunk~ : async (BytesView) -> Unit,
) -> ResponseStreamHead raise ClientError {
  let url = Url::parse(request.url)
  let target_length = url.path.length() +
    (if url.query.is_empty() { 0 } else { 1 + url.query.length() })
  let forward = if url.scheme == "http" && self.connect_proxy is None {
    self.forward_proxy
  } else {
    None
  }
  let direct_http = self.direct_http_stream_transport_ok(url)
  guard request.verb == "POST" &&
    request.body.is_empty() &&
    content_length > 0L &&
    content_length <= 32768L &&
    h2_upload_valid_content_type(content_type) &&
    target_length + "POST  HTTP/1.1".length() <= @http.default_limits.line &&
    url.authority.length() <= 1024 &&
    (
      forward is Some(_) ||
      direct_http ||
      self.mux_transport_ok(
        url,
        allow_connect=true,
        require_idle=false,
        validate_jar=false,
      )
    ) else {
    raise Io(
      if url.scheme == "http" &&
        self.connect_proxy is None &&
        self.forward_proxy is None {
        "unsupported direct HTTP streaming POST exchange"
      } else {
        "unsupported verified HTTPS streaming POST exchange"
      },
    )
  }
  let (accept, authorization) = if forward is Some(_) {
    check_forward_exchange_stream(request, self.timeout_ms, self.max_body_bytes)
    (None, None)
  } else if direct_http {
    (h2_upload_accept(request), None)
  } else {
    exchange_stream_headers(request)
  }
  let max_body = self.max_body_bytes.to_int()
  @async.with_timeout(
    self.timeout_ms,
    () => {
      let mut remaining = content_length
      let pull = async fn() {
        if remaining == 0L {
          return None
        }
        guard next_chunk() is Some(bytes) &&
          !bytes.is_empty() &&
          bytes.length() <= 16384 &&
          bytes.length().to_int64() <= remaining else {
          raise ClientError::Io(
            "invalid streaming POST producer chunk or length",
          )
        }
        remaining -= bytes.length().to_int64()
        Some(bytes)
      }
      if forward is Some(_) || direct_http {
        return self.exchange_plain_stream(
          url, forward, content_type, content_length, accept, pull, max_body, on_head,
          on_chunk,
        )
      }
      let (lease, raw) = self.open_response_stream_tcp_lease(url)
      let mut handed_off = false
      defer (if !handed_off { lease.close() })
      match lease.protocol {
        H1 => {
          let wire = h1_upload_head(
            url,
            @http.Post,
            content_type,
            Some(content_length),
            accept,
            None,
            authorization?,
          )
          with_h1_raw_lanes_and_producer(raw, lease.read_wire, pull, (
            lanes,
            producer,
          ) => {
            let (response, _, _) = h1_pump_with_final(
              lease.handle,
              lanes,
              wire,
              Some(content_length),
              () => producer.cancel(),
              (head, already) => {
                producer.wait() catch {
                  @async.WaitedTaskAlreadyCancelled => ()
                  err => raise err
                }
                if @async.is_being_cancelled() {
                  @async.pause()
                }
                consume_h1_verified_exchange_final(
                  lease.handle,
                  lanes,
                  head,
                  already[:],
                  url.to_string(),
                  max_body,
                  on_head,
                  on_chunk,
                )
              },
            )
            response
          })
        }
        H2 => {
          handed_off = true
          let session = H2MuxSession::open(lease)
          defer session.abort_session(MuxClosed)
          let stream = session.start_upload_stream(
            url,
            content_type,
            Some(content_length),
            pull,
            accept,
            max_body,
            pull_response=true,
            authorization?,
          )
          defer session.leave_stream(stream.id)
          @async.with_task_group(group => {
            session.drive_stream_state(stream, group~, stop_after_upload=true)
          })
          if @async.is_being_cancelled() {
            @async.pause()
          }
          session.consume_h2_stream(stream, url, max_body, on_head, on_chunk)
        }
      }
    },
    error=ClientError::Timeout,
  ) catch {
    ClientError::_ as err => raise err
    H2MuxError::MuxIssue(issue) => raise issue.client_error()
    HttpForwardExchangeError::Decode(Delivery(BodyLimitExceeded(limit~, ..))) =>
      raise BodyTooLarge(limit)
    _ => {
      if @async.is_being_cancelled() {
        @async.pause()
      }
      raise Io(
        if forward is Some(_) {
          "HTTP forward streaming POST exchange failed"
        } else if direct_http {
          "direct HTTP streaming POST exchange failed"
        } else {
          "verified HTTPS streaming POST exchange failed"
        },
      )
    }
  }
}

///|
/// Hand off the final verified H1 response within the same TLS owner. The
/// producer has already joined, and a close-delimited response must end
/// with authenticated TLS close-notify, just like the verified GET stream.
async fn consume_h1_verified_exchange_final(
  handle : Int64,
  lanes : H1RawLanes,
  head : @http.ResponseHead,
  rest : BytesView,
  url : String,
  max_body : Int32,
  on_head : async (ResponseStreamHead) -> Unit,
  on_chunk : async (BytesView) -> Unit,
) -> ResponseStreamHead {
  let plan = h1_stream_response_plan(head, max_body) catch {
    Decode(Delivery(UnsupportedFraming(@http.CloseDelimited))) as err => {
      guard head.status != 205 && !head.headers.contains("transfer-encoding") else {
        raise err
      }
      return consume_h1_tls_close_body(
        limit => {
          h1_pump_response_read(handle, lanes, limit, require_close_notify=true)
        },
        head,
        rest,
        url,
        max_body,
        on_head,
        on_chunk,
      )
    }
    err => raise err
  }
  consume_h1_stream_final(
    limit => h1_pump_response_read(handle, lanes, limit),
    head,
    rest,
    plan,
    url,
    max_body,
    on_head,
    on_chunk,
  )
}

///|
fn exchange_stream_headers(
  request : Request,
) -> (String?, String?) raise ClientError {
  let mut accept = None
  let mut authorization = None
  for (name, value) in request.headers {
    if @util.eq_ignore_case(name, "accept") &&
      accept is None &&
      https2_valid_accept(value) {
      accept = Some(value)
    } else if @util.eq_ignore_case(name, "authorization") &&
      authorization is None &&
      valid_client_bearer_authorization(value) {
      authorization = Some(value)
    } else {
      raise Io(
        "streaming POST exchange accepts only one Accept and one bearer Authorization",
      )
    }
  }
  (accept, authorization)
}

///|
test "streaming POST exchange local header admission remains bounded" {
  let request = Request::new(verb="POST", url="https://localhost/report")
  let accepted = request
    .header("Accept", "text/csv")
    .header("Authorization", "bEaReR report.v1+/=")
  assert_eq(
    exchange_stream_headers(accepted),
    (Some("text/csv"), Some("bEaReR report.v1+/=")),
  )
  assert_eq(exchange_stream_headers(request), (None, None))
  for
    headers in [
      [("Authorization", "Basic report")],
      [("Authorization", "Bearer " + "x".repeat(4097))],
      [("Authorization", "Bearer report"), ("authorization", "Bearer another")],
      [("X-Request-Id", "report-1")],
      [("Cookie", "theme=light")],
    ] {
    let rejected = { ..request, headers, }
    let rejected = try {
      ignore(exchange_stream_headers(rejected))
      false
    } catch {
      ClientError::Io(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
test "direct HTTP streaming POST exchange accepts only bounded Accept" {
  let request = Request::new(verb="POST", url="http://catalog.test/report")
  let url = Url::parse(request.url)
  let client = Client::new()
  let proxy = HttpForwardProxy::parse("http://127.0.0.1:1")
  assert_true(client.direct_http_stream_transport_ok(url))
  assert_false(
    client.https_connect_proxy(proxy).direct_http_stream_transport_ok(url),
  )
  assert_false(
    client.http_forward_proxy(proxy).direct_http_stream_transport_ok(url),
  )
  assert_eq(h2_upload_accept(request), None)
  assert_eq(
    h2_upload_accept(request.header("aCcEpT", "text/csv")),
    Some("text/csv"),
  )
  for
    (name, value) in [
      ("Authorization", "Bearer fixture"),
      ("Proxy-Authorization", "Basic Zml4dHVyZQ=="),
      ("Cookie", "theme=stored"),
      ("X-Request-Id", "report.42"),
    ] {
    assert_true(
      (Ok(h2_upload_accept(request.header(name, value))) catch { _ => Err(()) })
      is Err(_),
    )
  }
}
