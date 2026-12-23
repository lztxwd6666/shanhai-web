///|
/// Normalize a trailer response before its first wire head. Legacy responses
/// are unchanged. 406 means HTTP/1.1 did not opt in; 501 means the selected
/// protocol/provider cannot carry the required field section.
fn prepare_trailer_response(
  response : @web.Response,
  verb : @http.Method,
  unavailable : Int32?,
) -> @web.Response {
  guard response.trailers() is Some(trailers) else { return response }
  let status = response.inner().status().code
  if response.take_upgrade() is Some(_) ||
    (verb is @http.Method::Connect && status >= 200 && status < 300) {
    return @web.Response::text(
      "trailers cannot accompany a connection takeover",
    ).status(500)
  }
  if !should_run_producer(verb, response.inner().status()) {
    return trailers.initial_response(response, announce=false)
  }
  if unavailable is Some(status) {
    return @web.Response::text("response trailers are unavailable").status(
      status,
    )
  }
  trailers.initial_response(response, announce=true)
}

///|
/// Trailer-enabled producers see the existing BodySink, but end only seals
/// DATA. Look at the underlying sink health and this sticky failure before
/// collecting metadata. The mutex orders all write/end/seal operations.
priv struct TrailerSink {
  data_sink : &@web.BodySink
  lock : @async.Mutex
  mut data_ended : Bool
  mut failed : Bool
}

///|
fn TrailerSink::new(data_sink : &@web.BodySink) -> TrailerSink {
  { data_sink, lock: @async.Mutex(), data_ended: false, failed: false, }
}

///|
impl @web.BodySink for TrailerSink with fn write(self, data) {
  self.lock.acquire()
  defer self.lock.release()
  if self.data_ended || self.failed {
    return
  }
  errdefer {
    self.failed = true
  }
  self.data_sink.write(data)
}

///|
impl @web.BodySink for TrailerSink with fn end(self) {
  self.lock.acquire()
  defer self.lock.release()
  self.data_ended = true
}

///|
async fn TrailerSink::seal(self : TrailerSink) -> Bool {
  @web.BodySink::end(self)
  !self.failed
}

///|
fn request_accepts_trailers(request : @http.Request) -> Bool {
  for field in request.headers().get_all("te") {
    for entry in @http.split_list(field) {
      if @util.eq_ignore_case(entry, "trailers") {
        return true
      }
    }
  }
  false
}
