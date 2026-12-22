///|
/// A decoded JSON body failed a shared `JsonObjectContract`.
#derive(Debug, Eq)
pub suberror JsonValidationError {
  Failed(Array[@validation.Violation])
}

///|
/// Opt-in one-step JSON request validation with a shared object contract.
///
/// When `require_content_type` is true, the `Content-Type` header must be
/// `application/json` (case-insensitive, parameters ignored) before the body
/// is decoded; otherwise the request is rejected with `415`. A body over the
/// route's effective JSON limit is `413`; invalid UTF-8 or JSON syntax is `400`.
/// A cleanly decoded object that violates the contract raises
/// `JsonValidationError::Failed`; `Service::call_or_error` maps that to the
/// versioned `422` envelope from `errors_to_json` without extra handler code.
///
/// The method retains original number spellings for integral checks and returns
/// the decoded JSON value on success. Numeric bounds still use Double.
/// It performs no global
/// registration or handler reflection.
pub fn Request::validate_json(
  self : Request,
  contract : @validation.JsonObjectContract,
  require_content_type~ : Bool = false,
) -> @json.Json raise {
  if require_content_type {
    match self.header("content-type") {
      Some(value) => {
        let media = value.split(";").next().unwrap_or("").trim()
        guard @http.ascii_eq_ignore_case(media, "application/json") else {
          raise HttpError::Status(code=415, message="expected application/json")
        }
      }
      None =>
        raise HttpError::Status(
          code=415,
          message="missing content-type for application/json",
        )
    }
  }
  let value = self.checked_json_value(preserve_number_repr=true)
  let errors = contract.validate(value)
  if !errors.is_empty() {
    raise JsonValidationError::Failed(errors)
  }
  value
}
