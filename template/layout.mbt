///|
/// A layout fragment or named slot with a default fragment.
pub(all) enum LayoutPart {
  Fragment(Template)
  Slot(String, Template)
}

///|
/// A declaration or composition error for an in-memory layout.
#derive(Debug)
pub(all) suberror LayoutError {
  EmptySlot
  DuplicateSlot(String)
  UnknownSlot(String)
}

///|
/// A reusable, ordered layout. Fragments are not rendered or loaded from any
/// external source during construction or composition.
pub struct TemplateLayout {
  parts : Array[LayoutPart]
  names : Set[String]
}

///|
/// Define a layout from a snapshot of its parts. Slot names are exact,
/// nonempty, and unique within this layout.
pub fn TemplateLayout::new(
  parts : Array[LayoutPart],
) -> TemplateLayout raise LayoutError {
  let names : Set[String] = Set([])
  for part in parts {
    if part is Slot(name, _) {
      if name.is_empty() {
        raise LayoutError::EmptySlot
      }
      if names.contains(name) {
        raise LayoutError::DuplicateSlot(name)
      }
      names.insert(name)
    }
  }
  { parts: parts.copy(), names, }
}

///|
/// Assemble a template with optional slot replacements. Unspecified slots
/// keep their defaults; unknown names are errors. Inserted pieces keep their
/// original escaping context, which the caller must choose for each slot.
pub fn TemplateLayout::compose(
  self : TemplateLayout,
  slots~ : Map[String, Template] = Map([]),
) -> Template raise LayoutError {
  for name, _ in slots {
    guard self.names.contains(name) else {
      raise LayoutError::UnknownSlot(name)
    }
  }
  let fragments = []
  for part in self.parts {
    fragments.push(
      match part {
        Fragment(template) => template
        Slot(name, default) => slots.get(name).unwrap_or(default)
      },
    )
  }
  Template::concat(fragments)
}
