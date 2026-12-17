///|
/// Follow at most max_hops redirects for one headerless, bodyless HTTPS HTTP/2
/// GET or HEAD. Every hop uses a fresh verified TLS connection, the original
/// HTTPS origin and the same explicit numeric peer (or fixed CONNECT proxy).
/// Client::timeout_ms covers the entire chain. Per-response limits and
/// trust settings match send_https2_once. Zero hops permits only the initial
/// exchange; the maximum is 16. HEAD stays HEAD, including after a 303.
/// No cookies, cross-origin redirects, fallback or retries are attempted.
pub async fn Client::send_https2_follow_same_origin(
  self : Client,
  request : Request,
  peer~ : String,
  max_hops~ : Int32,
  http_connect~ : Bool = false,
) -> Response raise ClientError {
  let (verb, _) = https2_request_shape(request)
  guard verb is (@http.Get | @http.Head) else {
    raise Io("HTTPS HTTP/2 redirects require GET or HEAD")
  }
  let origin = Url::parse(request.url)
  follow_https2_chain(origin, timeout_ms=self.timeout_ms, max_hops~, exchange=url => {
    self.send_https2_once(
      { ..request, url: url.to_string(), },
      peer~,
      http_connect~,
    )
  })
}

///|
/// Separate the chain deadline and redirect policy from the transport.
async fn follow_https2_chain(
  origin : Url,
  timeout_ms~ : Int32,
  max_hops~ : Int32,
  exchange~ : async (Url) -> Response raise ClientError,
) -> Response raise ClientError {
  guard origin.scheme == "https" else {
    raise BadUrl("HTTPS HTTP/2 redirects require an HTTPS origin")
  }
  guard max_hops >= 0 && max_hops <= 16 else {
    raise BadRedirect("HTTPS HTTP/2 max_hops must be between 0 and 16")
  }
  guard timeout_ms > 0 else {
    raise Io("unsupported HTTPS HTTP/2 redirect deadline")
  }
  @async.with_timeout(
    timeout_ms,
    async fn() {
      let mut url = origin
      let mut followed = 0
      for ;; {
        let response = exchange(url)
        if @async.is_being_cancelled() {
          @async.pause()
        }
        let locations = response.headers
          .filter(field => @util.eq_ignore_case(field.0, "location"))
          .map(field => field.1)
        let next = next_http2_redirect(
          url,
          response.status,
          locations,
          can_follow=followed < max_hops,
        ) catch {
          Http2RedirectError::HopLimit => raise ClientError::TooManyRedirects
          Http2RedirectError::CrossOrigin =>
            raise ClientError::BadRedirect(
              "HTTPS HTTP/2 redirect changed origin",
            )
          _ => raise ClientError::BadRedirect("invalid HTTPS HTTP/2 Location")
        }
        guard next is Some(target) else { return response }
        // A different spelling of the same origin must not change SNI,
        // authority, default peer port or the CONNECT destination.
        url = { ..origin, path: target.path, query: target.query, }
        followed += 1
      }
    },
    error=ClientError::Timeout,
  ) catch {
    ClientError::_ as err => raise err
    _ => raise ClientError::Io("HTTPS HTTP/2 redirect chain failed")
  }
}
