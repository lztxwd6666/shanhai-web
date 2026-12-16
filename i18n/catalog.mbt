///|
/// An immutable message catalog: the default locale, the supported locales in
/// construction order, and the message tables.
///
/// All fields are private, so a catalog cannot be built without the validation
/// in `Catalog::new` — a misspelled tag or a default outside the supported set
/// fails at startup instead of silently never matching.
pub struct Catalog {
  priv default : LanguageTag
  /// Supported locales in first-appearance order; also the tie-breaker order.
  priv order : Array[LanguageTag]
  /// Normalized tag -> key -> complete message text.
  priv messages : Map[String, Map[String, String]]
}

///|
/// Build and validate a catalog.
///
/// Every tag is parsed (a bad one raises `InvalidLanguageTag` with the trimmed
/// input); repeated blocks for one locale append, and a key defined twice in
/// one locale raises `DuplicateMessage`; the default locale must appear among
/// the blocks, otherwise `MissingDefault`. Tag parameters are written
/// `default=` / `locales=`.
pub fn Catalog::new(
  default~ : String,
  locales~ : Array[(String, Array[(String, String)])],
) -> Catalog raise I18nError {
  let default_tag = match LanguageTag::parse(default) {
    Some(tag) => tag
    None => raise InvalidLanguageTag(default.trim().to_owned())
  }
  let order : Array[LanguageTag] = []
  let messages : Map[String, Map[String, String]] = Map([])
  for pair in locales {
    let (label, entries) = pair
    let tag = match LanguageTag::parse(label) {
      Some(tag) => tag
      None => raise InvalidLanguageTag(label.trim().to_owned())
    }
    let text = tag.text()
    let table = match messages.get(text) {
      Some(table) => table
      None => {
        // First block for this locale: its position in `order` is the
        // construction order, and `locales()` never repeats it.
        order.push(tag)
        let table : Map[String, String] = Map([])
        messages[text] = table
        table
      }
    }
    for entry in entries {
      let (key, value) = entry
      if table.contains(key) {
        raise DuplicateMessage(locale=text, key~)
      }
      table[key] = value
    }
    messages[text] = table
  }
  let mut found = false
  for locale in order {
    if locale.text() == default_tag.text() {
      found = true
    }
  }
  if !found {
    raise MissingDefault(default_tag.text())
  }
  { default: default_tag, order, messages, }
}

///|
/// The default locale. It is always one of `locales()`.
pub fn Catalog::default_locale(self : Catalog) -> LanguageTag {
  self.default
}

///|
/// The supported locales in construction order, without duplicates.
///
/// This is a copy: rewriting it cannot mutate the catalog.
pub fn Catalog::locales(self : Catalog) -> Array[LanguageTag] {
  self.order.copy()
}

///|
/// Whether a tag is refused by some `q=0` range. Refusal is one-way: `en;q=0`
/// refuses `en` and `en-GB`, but `en-GB;q=0` does not refuse `en`.
fn is_refused(candidate : StringView, ranges : Array[LanguageRange]) -> Bool {
  for range in ranges {
    if range.quality == 0 {
      match range.tag {
        Some(t) => if starts_with_subtag(candidate, t) { return true }
        None => ()
      }
    }
  }
  false
}

///|
/// Whether a positive non-wildcard range claims a tag.
///
/// Claiming is bidirectional: `en` and `en-GB` claim each other. A `q=0` range
/// never claims, so it only refuses and never removes a wildcard candidate.
fn is_claimed(candidate : StringView, ranges : Array[LanguageRange]) -> Bool {
  for range in ranges {
    if range.quality > 0 {
      match range.tag {
        Some(t) =>
          if starts_with_subtag(candidate, t) ||
            starts_with_subtag(t, candidate) {
            return true
          }
        None => ()
      }
    }
  }
  false
}

///|
/// The best locale for one range, or `None` when the range matches nothing.
///
/// A concrete range tries an exact tag, then the longest catalog tag it
/// extends (`en-GB` -> `en`), skipping singleton suffixes left by truncation,
/// then the first catalog tag that extends it (`en` -> `en-GB`). A wildcard
/// only offers tags that no positive concrete range claimed, preferring the
/// default.
fn Catalog::select(
  self : Catalog,
  range : LanguageRange,
  ranges : Array[LanguageRange],
) -> LanguageTag? {
  match range.tag {
    Some(t) => {
      // The message map has an entry even for a locale with no messages.
      // Check only the range and its parents before searching in catalog
      // order for a more specific locale.
      for prefix in truncations(t) {
        if self.messages.get_from_string(prefix) is Some(_) &&
          !is_refused(prefix, ranges) {
          return Some(LanguageTag::{ text: prefix.to_owned(), })
        }
      }
      for locale in self.order {
        let text = locale.text()
        if starts_with_subtag(text, t) && !is_refused(text, ranges) {
          return Some(locale)
        }
      }
      None
    }
    None => {
      // A wildcard prefers the default regardless of its catalog position.
      // If it is unavailable, return the first eligible locale in order.
      let default_text = self.default.text()
      if !is_refused(default_text, ranges) && !is_claimed(default_text, ranges) {
        return Some(self.default)
      }
      for locale in self.order {
        let text = locale.text()
        if text != default_text &&
          !is_refused(text, ranges) &&
          !is_claimed(text, ranges) {
          return Some(locale)
        }
      }
      None
    }
  }
}

///|
/// Choose the best supported locale for an `Accept-Language` value.
///
/// Ranges are ordered by RFC 9110 weight (stable on ties); `q=0` refuses its
/// tag and everything more specific; `*` only picks among tags no positive
/// range claimed. The result is always one of `locales()`, so this never
/// answers 406: an empty, malformed, or fully refused header yields the
/// default locale.
pub fn Catalog::negotiate(
  self : Catalog,
  accept_language : StringView,
) -> LanguageTag {
  let ranges = parse_ranges(accept_language)
  for range in ranges {
    if range.quality == 0 {
      continue
    }
    match self.select(range, ranges) {
      Some(locale) => return locale
      None => ()
    }
  }
  self.default
}

///|
/// Look a key up along one tag's truncation chain: `zh-hant-tw` -> `zh-hant`
/// -> `zh`, stopping at the first table that defines it.
fn Catalog::message_in_tag(
  self : Catalog,
  tag : StringView,
  key : String,
) -> (String, StringView)? {
  for prefix in truncations(tag) {
    match self.messages.get_from_string(prefix) {
      Some(table) =>
        match table.get(key) {
          Some(value) => return Some((value, prefix))
          None => ()
        }
      None => ()
    }
  }
  None
}

///|
fn Catalog::lookup_message(
  self : Catalog,
  locale : LanguageTag,
  key : String,
) -> (String, StringView)? {
  match self.message_in_tag(locale.text(), key) {
    Some(result) => Some(result)
    None => self.message_in_tag(self.default.text(), key)
  }
}

///|
/// The message for `key`, or `None` when neither the locale nor the default
/// chain defines it.
///
/// `locale` is truncated to its base language first, then the default locale
/// is truncated the same way. A missing key returns `None`, never the key
/// itself: returning the key would make an untranslated string look delivered.
pub fn Catalog::message(
  self : Catalog,
  locale : LanguageTag,
  key : String,
) -> String? {
  self.lookup_message(locale, key).map(result => result.0)
}

///|
/// Return the message and the catalog locale whose table provided it.
///
/// The tuple is `(text, source_locale)`. Lookup uses the same locale and
/// default chains as `message`; an absent key returns `None`. A fallback's
/// source locale can differ from both the requested locale and the catalog's
/// default locale. This does not change the request's locale.
pub fn Catalog::message_with_locale(
  self : Catalog,
  locale : LanguageTag,
  key : String,
) -> (String, LanguageTag)? {
  self
  .lookup_message(locale, key)
  .map(result => {
    let (value, source) = result
    // Only validated, normalized catalog tags can be table keys.
    (value, LanguageTag::{ text: source.to_owned(), })
  })
}
