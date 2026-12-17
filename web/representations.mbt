///|
/// A configuration error in a representation handler's offered media types.
#derive(Debug)
pub(all) suberror RepresentationError {
  EmptyOffers
  InvalidOffer(String)
  DuplicateOffer(String)
}

///|
/// Build one handler from ordered bare media-type offers. Only the selected
/// handler runs. No matching offer uses the supplied fallback, or a 406.
/// Every response gains Vary: Accept, preserving prior dimensions and *.
/// The selected handler still owns content type, status, body and headers.
/// Offers are validated and snapshotted before returning the handler.
pub fn representations(
  offers : Array[(String, Handler)],
  fallback? : Handler,
) -> Handler raise RepresentationError {
  guard !offers.is_empty() else { raise RepresentationError::EmptyOffers }
  let media_types = []
  let handlers : Map[String, Handler] = Map([])
  for (media, handler) in offers {
    guard media_pair(media) is Some((major, minor)) &&
      !major.contains("*") &&
      !minor.contains("*") else {
      raise RepresentationError::InvalidOffer(media)
    }
    let key = @util.to_lower(media)
    guard !handlers.contains(key) else {
      raise RepresentationError::DuplicateOffer(media)
    }
    media_types.push(media)
    handlers[key] = handler
  }
  async fn(req) {
    let selected = req.negotiate_media_type(media_types)
    let response = match selected {
      Some(media) =>
        match handlers.get(@util.to_lower(media)) {
          Some(handler) => handler(req)
          None => representation_fallback(req, fallback)
        }
      None => representation_fallback(req, fallback)
    }
    response.vary("Accept")
  }
}

///|
async fn representation_fallback(
  req : Request,
  fallback : Handler?,
) -> Response {
  match fallback {
    Some(handler) => handler(req)
    None => Response::text("not acceptable").status(406)
  }
}
