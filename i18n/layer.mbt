///|
/// The request-extension key holding the negotiated locale text.
///
/// Public so logging or tracing middleware that only has a `Request` can read
/// the language without holding a `Catalog`.
pub const LOCALE_KEY : String = "i18n.locale"

///|
/// Read a valid stored locale. A raw extension can be malformed if it was
/// restored by an application without using `set_locale`.
fn recorded_locale(req : @web.Request) -> LanguageTag? {
  req.extensions().get(LOCALE_KEY).bind(text => LanguageTag::parse(text))
}

///|
/// The locale to use for this request.
///
/// An explicit locale recorded with `set_locale` wins when it parses; a
/// malformed value is ignored and the request falls back to negotiating the
/// merged `Accept-Language` fields.
pub fn Catalog::locale_of(self : Catalog, req : @web.Request) -> LanguageTag {
  match recorded_locale(req) {
    Some(tag) => tag
    None => self.negotiate(accept_language_of(req))
  }
}

///|
/// Record an explicit locale for this request.
///
/// A session or user-preference layer wrapped before `i18n.layer` calls this
/// before delegating; the negotiation layer preserves valid explicit locales.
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
/// Negotiate a locale per request and label the response.
///
/// On the way in, an absent or malformed locale is replaced with the
/// negotiated locale. On the way out, `Vary: Accept-Language` is merged
/// into the cache key, and `Content-Language` is appended for body-carrying
/// responses unless the handler set it. The layer calls `call_or_error`,
/// so a raised `HttpError` and the router's synthetic answers are labeled
/// the same way.
pub fn layer(catalog : Catalog) -> @web.Layer {
  @web.Layer::new("i18n", (req, next) => {
    if recorded_locale(req) is None {
      set_locale(req, catalog.negotiate(accept_language_of(req)))
    }
    let response = next.call_or_error(req).vary("Accept-Language")
    // Re-read the extension: a handler may have changed the locale.
    if response.inner().status().allows_body() &&
      !response.inner().headers().contains("content-language") {
      response.header("Content-Language", catalog.locale_of(req).text())
    } else {
      response
    }
  })
}
