///|
fn with_catalog_attachment(
  app : @web.App,
  metadata : @validation.JsonObjectContract,
) -> @web.App raise {
  // A single application-owned in-memory slot; no input selects a path/key.
  let stored : Ref[(Json, Bytes)?] = Ref(None)
  app
  .try_post(
    "/catalog/attachments",
    req => {
      let fields : Array[(String, String)] = []
      let mut file : Bytes? = None
      for
        part in req.multipart(
          limits=@http.MultipartLimits::new(
            parts=2,
            part_bytes=4096,
            total_bytes=8192L,
          ),
        ) {
        match (part.name, part.filename, file) {
          ("file", Some(_), None) => file = Some(part.data)
          ("title", None, _) => {
            let value = @utf8.decode(part.data) catch {
              _ => raise @web.HttpError::BadRequest("title must be UTF-8")
            }
            fields.push(("title", value))
          }
          _ => raise @web.HttpError::BadRequest("expected a title and one file")
        }
      }
      guard file is Some(bytes) else {
        raise @web.HttpError::BadRequest("missing file")
      }
      let (title, issues) = metadata.validate_form_pairs(fields[:])
      if !issues.is_empty() {
        return @web.Response::json(@validation.errors_to_json(issues)).status(
          422,
        )
      }
      let created = stored.val is None
      stored.val = Some((title, bytes))
      if created {
        @web.Response::json(title)
        .status(201)
        .header("Location", "/catalog/attachments/current")
      } else {
        @web.Response::json(title)
      }
    },
    body_limit=8192L,
  )
  .name_route("uploadAttachment", @http.Post, "/catalog/attachments")
  .try_get("/catalog/attachments/current", _ => {
    guard stored.val is Some((_, bytes)) else {
      return @web.Response::text("No attachment").status(404)
    }
    @web.Response::bytes(bytes).header(
      "Content-Type", "application/octet-stream",
    )
  })
  .name_route("downloadAttachment", @http.Get, "/catalog/attachments/current")
  .try_get("/catalog/attachments/current/metadata", _ => {
    guard stored.val is Some((title, _)) else {
      return @web.Response::text("No attachment").status(404)
    }
    @web.Response::json(title)
  })
  .name_route(
    "attachmentMetadata",
    @http.Get,
    "/catalog/attachments/current/metadata",
  )
}

///|
fn attachment_metadata_contract() -> @validation.JsonObjectContract raise {
  @validation.JsonObjectContract::new(
    [{ name: "title", kind: String, required: true, }],
    lengths=Map([("title", @validation.JsonStringLength::new(min=1, max=64))]),
  ).closed()
}

///|
fn attachment_request_schema(
  metadata : @validation.JsonObjectContract,
) -> Json raise {
  guard metadata.schema() is @json.Object(object) &&
    object.get("properties") is Some(@json.Object(properties)) else {
    abort("expected attachment metadata object schema")
  }
  let fields = properties.copy()
  fields["file"] = { "type": "string", "format": "binary" }
  let schema = object.copy()
  schema["properties"] = @json.Json::object(fields)
  schema["required"] = ["title", "file"]
  @json.Json::object(schema)
}
