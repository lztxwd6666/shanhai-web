///|
/// The declared custom completion fields retained after a buffered wire
/// upload. None means no collected section. Streamed and synthetic requests
/// have no automatically collected snapshot. This is separate from the head.
/// Never use trailers for routing, auth, framing or representation policy.
pub fn Request::completed_trailers(self : Request) -> Array[(String, String)]? {
  self.request_trailer_fields.map(fields => fields.copy())
}

///|
/// Attach a snapshot as a wire driver or caller-owned synthetic fixture.
/// Bounds apply to driver collection; a manual caller supplies its fields.
/// This hook does not merge or replace the initial request headers.
pub fn Request::with_completed_trailers(
  self : Request,
  fields : Array[(String, String)],
) -> Request {
  if self.payload is Some(_) {
    self
  } else {
    { ..self, request_trailer_fields: Some(fields.copy()), }
  }
}
