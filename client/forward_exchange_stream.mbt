///|
fn check_forward_exchange_stream(
  request : Request,
  timeout_ms : Int32,
  max_body_bytes : Int64,
) -> Unit raise ClientError {
  guard request.headers.is_empty() &&
    timeout_ms > 0 &&
    max_body_bytes >= 0L &&
    max_body_bytes <= 2147483647L else {
    raise Io(
      "HTTP forward streaming POST exchange requires no caller headers and bounded limits",
    )
  }
}

///|
/// One private plain HTTP connection (explicit origin or configured forward
/// proxy). Stop the producer at the final head; a batch already handed to the
/// raw writer may still complete.
async fn Client::exchange_plain_stream(
  self : Client,
  url : Url,
  proxy : HttpForwardProxy?,
  content_type : String,
  content_length : Int64,
  accept : String?,
  pull : async () -> Bytes?,
  max_body : Int32,
  on_head : async (ResponseStreamHead) -> Unit,
  on_chunk : async (BytesView) -> Unit,
) -> ResponseStreamHead {
  let route = match proxy {
    Some(proxy) => Some(proxy.plan(url.to_string()))
    None => None
  }
  let wire = h1_upload_head(
    url,
    @http.Post,
    content_type,
    Some(content_length),
    accept,
    None,
    forward?=route.map(route => (route, self.proxy_auth)),
  )
  let raw = match route {
    Some(route) =>
      connect_http_forward_tcp(
        route.proxy_authority,
        self.timeout_ms,
        fallback_other_family=true,
      )
    None => connect_plain_origin(url, self.timeout_ms)
  }
  defer @server.Transport::close(raw)
  with_h1_raw_lanes_and_producer(
    raw,
    limit => @server.Transport::read_some(raw, max_len=limit),
    pull,
    (lanes, producer) => {
      h1_plain_upload_with_final(
        lanes,
        wire,
        Some(content_length),
        () => producer.cancel(),
        (read, head, already) => {
          producer.wait() catch {
            @async.WaitedTaskAlreadyCancelled => ()
            err => raise err
          }
          if @async.is_being_cancelled() {
            @async.pause()
          }
          if route is Some(_) && head.status == 407 {
            raise ClientError::Connect(
              "HTTP proxy requires authentication (407)",
            )
          }
          let plan = h1_stream_response_plan(head, max_body)
          consume_h1_stream_final(
            read,
            head,
            already[:],
            plan,
            url.to_string(),
            max_body,
            on_head,
            on_chunk,
          )
        },
      )
    },
  )
}

///|
test "trusted HTTP forward exchange rejects caller headers locally" {
  let request = Request::new(verb="POST", url="http://catalog.test/report")
  check_forward_exchange_stream(request, 1000, 32768L)
  for
    (name, value) in [
      ("Accept", "text/csv"),
      ("Authorization", "Bearer fixture"),
      ("Cookie", "theme=light"),
      ("Content-Type", "text/plain"),
    ] {
    let outcome = Ok(
      check_forward_exchange_stream(request.header(name, value), 1000, 32768L),
    ) catch {
      _ => Err(())
    }
    assert_true(outcome is Err(_))
  }
}
