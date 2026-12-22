///|
/// Object storage as a dependency, the way a real service wires it.
///
/// The handlers take a `&Storage`; they do not know whether the object is on
/// local disk, in MinIO, or in S3. `routes` is the only place that decides, so a
/// test can pass a local backend and production can pass S3 without the handlers
/// changing.
///
/// Run it:
///
/// ```text
/// SHANHAI_STORAGE_DIR=uploads moon run examples/storage --target native
/// curl -X PUT --data-binary 'hello' localhost:8082/files/hello.txt
/// curl localhost:8082/files/hello.txt
/// ```
async fn main {
  let dir = match @env.get_env_var("SHANHAI_STORAGE_DIR") {
    Some(v) if v.length() > 0 => v
    _ => "uploads"
  }
  let config = @server.Config::from_env(
    base=@server.Config::new(host="127.0.0.1", port=8082),
  ) catch {
    err => {
      eprintln("bad configuration: \{err.to_string()}")
      @env.exit(1)
    }
  }
  let store = prepare_local_store(dir) catch {
    err => {
      eprintln("cannot create storage directory \{dir}: \{err.to_string()}")
      @env.exit(1)
    }
  }
  let app = routes(store)
  @server.run(app, config~) catch {
    err => eprintln("server error: \{err}")
  }
}

///|
/// The local backend resolves its root during key lookup, so initialize it
/// before accepting requests. Existing directories are left in place.
async fn prepare_local_store(root : String) -> @objstore.Local {
  @fs.mkdir(root, permission=0o700, recursive=true, allow_existing=true)
  @objstore.Local::new(root~)
}

///|
/// A route factory: the storage dependency arrives as a parameter, so nothing
/// is global and a test can supply a temporary backend.
fn routes(store : &@objstore.Storage) -> @web.App {
  let app = @web.App::new()
  // Use a route limit so the driver enforces the cap before dispatch.
  let app = app.route(
    @http.Method::Put,
    "/files/{key}",
    req => {
      let key = match req.param("key") {
        Some(k) => k
        None => return @web.Response::text("missing key").status(400)
      }
      @objstore.Storage::put(store, key, req.body()) catch {
        @objstore.StorageError::InvalidKey(_) =>
          return @web.Response::text("bad key").status(400)
        _ => return @web.Response::text("storage unavailable").status(503)
      }
      @web.Response::no_content()
    },
    body_limit=8L * 1024L * 1024L,
  ) catch {
    err => {
      eprintln("PUT route registration failed: \{err}")
      app
    }
  }
  // Preview one upload without treating its display filename as a storage key.
  let app = app.route(
    @http.Method::Post,
    "/upload-preview",
    req => preview_upload(req),
    body_limit=65536L,
  ) catch {
    err => {
      eprintln("preview route registration failed: \{err}")
      app
    }
  }
  // GET /files/{key} returns it, 404 when absent.
  app.get("/files/{key}", req => {
    let key = match req.param("key") {
      Some(k) => k
      None => return @web.Response::text("missing key").status(400)
    }
    let found = @objstore.Storage::get(store, key) catch {
      _ => return @web.Response::text("storage unavailable").status(503)
    }
    match found {
      Some(bytes) => @web.Response::bytes(bytes)
      None => @web.Response::text("not found").status(404)
    }
  }) catch {
    _ => app
  }
}

///|
#derive(ToJson)
priv struct UploadPreview {
  field : String
  filename : String
  bytes : Int32
}

///|
fn preview_upload(req : @web.Request) -> @web.Response raise {
  let parts = req.multipart(
    limits=@http.MultipartLimits::new(
      parts=1,
      part_bytes=65536,
      total_bytes=65536L,
    ),
  )
  guard parts is [part] && part.filename is Some(filename) else {
    return @web.Response::text("expected one file").status(400)
  }
  let preview : UploadPreview = {
    field: part.name,
    filename,
    bytes: part.data.length(),
  }
  @web.Response::json(preview)
}
