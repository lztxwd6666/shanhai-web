///|
test "explicit response descriptions preserve text by exact status" {
  let expected : @json.Json = {
    "201": { "description": "Created" },
    "422": { "description": "  Le titre est requis.  " },
  }
  assert_eq(
    @openapi.response_descriptions([
      { status: 201, description: "Created", },
      { status: 422, description: "  Le titre est requis.  ", },
    ]),
    expected,
  )
}

///|
test "explicit responses reject duplicates missing entries and blank descriptions" {
  let duplicate = try
    @openapi.response_descriptions([
      { status: 201, description: "Created", },
      { status: 201, description: "Published", },
    ])
  catch {
    @openapi.ResponseDescriptionError::DuplicateStatus(status) => Some(status)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(duplicate, Some(201))
  let blank = try
    @openapi.response_descriptions([{ status: 200, description: " ", }])
  catch {
    @openapi.ResponseDescriptionError::BlankDescription(status) => Some(status)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(blank, Some(200))
  let empty = try @openapi.response_descriptions([]) catch {
    @openapi.ResponseDescriptionError::EmptyResponses => true
    error => raise error
  } noraise {
    _ => false
  }
  assert_true(empty)
}

///|
test "exact response status range is inclusive" {
  for status in [100, 599] {
    ignore(
      @openapi.response_descriptions([{ status, description: "Example", }]),
    )
  }
  for status in [99, 600] {
    let rejected = try
      @openapi.response_descriptions([{ status, description: "Example", }])
    catch {
      @openapi.ResponseDescriptionError::InvalidStatus(value) => Some(value)
      error => raise error
    } noraise {
      _ => None
    }
    assert_eq(rejected, Some(status))
  }
}
