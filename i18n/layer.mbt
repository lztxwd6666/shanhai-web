///|
/// The request-extension key holding the negotiated locale text.
///
/// Public so logging or tracing middleware that only has a `Request` can read
/// the language without holding a `Catalog`.
pub const LOCALE_KEY : String = "i18n.locale"

///|
/// The locale to use for this request.
///
/// An explicit locale recorded with `set_locale` wins when it parses; a
/// malformed value is ignored and the request falls back to negotiating the
/// merged `Accept-Language` fields.
pub fn Catalog::locale_of(self : Catalog, req : @web.Request) -> LanguageTag {
  match req.extensions().get(LOCALE_KEY) {
    Some(text) =>
      match LanguageTag::parse(text) {
        Some(tag) => tag
        None => self.negotiate(accept_language_of(req))
      }
    None => self.negotiate(accept_language_of(req))
  }
}

///|
/// Record an explicit locale for this request.
///
/// A session or user-preference layer wrapped before `i18n.layer` calls this
/// before delegating; the negotiation layer never overwrites an existing value.
pub fn set_locale(req : @web.Request, locale : LanguageTag) -> Unit {
  req.extensions().set(LOCALE_KEY, locale.text())
}

///|
/// Every `Accept-Language` field, merged in order.
///
/// `Request::header` returns only the first field, and a client may split its
/// preferences across several, so reading it would silently ignore the rest.
fn accept_language_of(req : @web.Request) -> String {
  req.inner().headers().get_all("accept-language").join(", ")
}

///|
/// Whether any `Vary` field already lists the token (case-insensitively).
fn has_vary_token(response : @web.Response, token : StringView) -> Bool {
  for field in response.inner().headers().get_all("vary") {
    for candidate in @http.split_list(field) {
      if @http.ascii_eq_ignore_case(candidate, token) {
        return true
      }
    }
  }
  false
}

///|
/// Negotiate a locale per request and label the response.
///
/// On the way in, an absent extension is filled from `Accept-Language`. On the
/// way out, `Vary: Accept-Language` is appended unless already present, and
/// `Content-Language` is appended for body-carrying responses unless the
/// handler set it. The layer calls `call_or_error`, so a raised `HttpError`
/// and the router's synthetic answers are labeled the same way.
pub fn layer(catalog : Catalog) -> @web.Layer {
  @web.Layer::new("i18n", (req, next) => {
    if req.extensions().get(LOCALE_KEY) is None {
      set_locale(req, catalog.negotiate(accept_language_of(req)))
    }
    let response = next.call_or_error(req)
    let response = if has_vary_token(response, "accept-language") {
      response
    } else {
      response.header("Vary", "Accept-Language")
    }
    // Re-read the extension: a handler may have changed the locale.
    if response.inner().status().allows_body() &&
      !response.inner().headers().contains("content-language") {
      response.header("Content-Language", catalog.locale_of(req).text())
    } else {
      response
    }
  })
}
