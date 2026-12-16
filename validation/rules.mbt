///|
/// Require a value to be present. For a JSON object use `body.get(key)`:
/// a missing key fails, whereas an explicit JSON null is a present value.
/// Type checks and nonempty-string checks are separate rules.
pub fn[T] required(path : Array[String], value : T?) -> Violation? {
  match value {
    Some(_) => None
    None => Some({ path: path.copy(), code: "missing", args: Map([]), })
  }
}

///|
/// Check the number of Unicode code points against inclusive bounds.
/// Supplementary characters count once; a combining mark counts separately.
/// Neither trimming nor normalization is implicit.
pub fn string_length(
  path : Array[String],
  value : String,
  min? : Int32,
  max? : Int32,
) -> Violation? {
  let min = min.map(n => n.to_int64())
  let max = max.map(n => n.to_int64())
  let units = value.length().to_int64()
  // Every code point occupies one or two UTF-16 units. If the entire
  // possible interval accepts or rejects the value, no exact count is needed.
  let fewest = (units + 1L) / 2L
  if (min is Some(lo) && units < lo) || (max is Some(hi) && fewest > hi) {
    return Some(bounds_violation(path, "length", min, max, int64_arg))
  }
  if !(min is Some(lo) && fewest < lo) && !(max is Some(hi) && units > hi) {
    return None
  }
  bounded(path, "length", value.char_length().to_int64(), min, max, int64_arg)
}

///|
/// Check an array's element count against optional, inclusive bounds.
/// The rule reports length, not the elements, and does not modify the array.
pub fn[T] array_length(
  path : Array[String],
  values : Array[T],
  min? : Int32,
  max? : Int32,
) -> Violation? {
  bounded(
    path,
    "length",
    values.length().to_int64(),
    min.map(n => n.to_int64()),
    max.map(n => n.to_int64()),
    int64_arg,
  )
}

///|
/// Check an integer against either or both inclusive bounds. Comparison
/// stays in Int64, including beyond the exact range of a JSON double.
pub fn int_range(
  path : Array[String],
  value : Int64,
  min? : Int64,
  max? : Int64,
) -> Violation? {
  bounded(path, "range", value, min, max, int64_arg)
}

///|
/// Check a finite Double against optional, inclusive bounds without rounding
/// to an integer. A non-finite value or supplied bound returns a range
/// violation; only finite bounds are included in its arguments.
/// Use `int_range` for exact 64-bit integers.
pub fn number_range(
  path : Array[String],
  value : Double,
  min? : Double,
  max? : Double,
) -> Violation? {
  let lo = min.filter(n => n.is_finite())
  let hi = max.filter(n => n.is_finite())
  let in_domain = value.is_finite() &&
    (min is None || lo is Some(_)) &&
    (max is None || hi is Some(_))
  bounded(path, "range", value, lo, hi, n => @json.Json::number(n), in_domain~)
}

///|
/// Check exact string membership. Report the allowed values in declaration
/// order, not the rejected input. An empty set matches nothing.
pub fn one_of(
  path : Array[String],
  value : String,
  allowed : Array[String],
) -> Violation? {
  if allowed.contains(value) {
    return None
  }
  Some({
    path: path.copy(),
    code: "one_of",
    args: { "allowed": @json.to_json(allowed) },
  })
}

///|
fn[T : Compare] bounded(
  path : Array[String],
  code : String,
  value : T,
  min : T?,
  max : T?,
  encode : (T) -> @json.Json,
  in_domain~ : Bool = true,
) -> Violation? {
  if in_domain &&
    !(min is Some(lo) && value < lo) &&
    !(max is Some(hi) && value > hi) {
    return None
  }
  Some(bounds_violation(path, code, min, max, encode))
}

///|
fn[T] bounds_violation(
  path : Array[String],
  code : String,
  min : T?,
  max : T?,
  encode : (T) -> @json.Json,
) -> Violation {
  let args : Map[String, @json.Json] = Map([])
  if min is Some(lo) {
    args.set("min", encode(lo))
  }
  if max is Some(hi) {
    args.set("max", encode(hi))
  }
  { path: path.copy(), code, args, }
}

///|
/// Encode an exact integer for a custom violation's `args`.
///
/// Like the built-in range rule, this uses a JSON number from -2^53 through
/// 2^53 (inclusive), and a decimal string outside that range.
pub fn int64_arg(value : Int64) -> @json.Json {
  if value < -9007199254740992L || value > 9007199254740992L {
    @json.Json::string(value.to_string())
  } else {
    @json.Json::number(value.to_double())
  }
}
