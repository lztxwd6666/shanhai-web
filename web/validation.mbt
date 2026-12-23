///|
/// A decoded JSON body failed a shared JSON contract.
#derive(Debug, Eq)
pub suberror JsonValidationError {
  Failed(Array[@validation.Violation])
}

///|
/// Opt-in one-step JSON request validation with a shared object contract.
/// Delegates to validate_json_rule with the same object semantics and defaults.
pub fn Request::validate_json(
  self : Request,
  contract : @validation.JsonObjectContract,
  require_content_type~ : Bool = false,
) -> @json.Json raise {
  self.validate_json_rule(
    @validation.JsonFieldRule::Object(contract),
    require_content_type~,
  )
}

///|
/// Validate the root JSON value using a shared object, array or scalar rule.
///
/// When `require_content_type` is true, the `Content-Type` header must be
/// `application/json` (case-insensitive, parameters ignored) before the body
/// is decoded; otherwise the request is rejected with `415`. A body over the
/// route's effective JSON limit is `413`; invalid UTF-8 or JSON syntax is `400`.
/// A cleanly decoded value that violates the contract raises
/// `JsonValidationError::Failed`; `Service::call_or_error` maps that to the
/// versioned `422` envelope from `errors_to_json` without extra handler code.
///
/// The method retains original number spellings for integral checks and returns
/// the decoded JSON value on success. Numeric bounds still use Double.
/// It performs no global
/// registration or handler reflection.
pub fn Request::validate_json_rule(
  self : Request,
  rule : @validation.JsonFieldRule,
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
  let errors = rule.validate([], value)
  if !errors.is_empty() {
    raise JsonValidationError::Failed(errors)
  }
  value
}

///|
/// Parse and validate a URL-encoded form with the shared object contract.
/// Media and decoding errors follow Request::form. Contract violations use
/// the same versioned 422 envelope as JSON validation. Unsupported field
/// declarations raise a FormContractError rather than coercing values.
pub fn Request::validate_form(
  self : Request,
  contract : @validation.JsonObjectContract,
) -> @json.Json raise {
  let pairs = self.form().fields()
  let (body, issues) = contract.validate_form_pairs(pairs[:])
  if !issues.is_empty() {
    raise JsonValidationError::Failed(issues)
  }
  body
}

///|
/// Decode and validate the query using the same string/string-array rules as
/// URL-encoded forms, without requiring a body or Content-Type. Repeated array
/// values keep their order; scalar values are not coerced. Query decoding
/// errors follow Request::query, and violations use the versioned 422 envelope.
pub fn Request::validate_query(
  self : Request,
  contract : @validation.JsonObjectContract,
) -> @json.Json raise {
  let pairs = self.query().pairs()
  let (values, issues) = contract.validate_form_pairs(pairs[:])
  if !issues.is_empty() {
    raise JsonValidationError::Failed(issues)
  }
  values
}
