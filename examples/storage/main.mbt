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
  // The local backend is enough for the example; swapping in `S3::new(...)`
  // yields the identical `&Storage` and no handler changes.
  let store = @objstore.Local::new(root=dir)
  let app = routes(store)
  let config = @server.Config::from_env(
    base=@server.Config::new(host="127.0.0.1", port=8082),
  ) catch {
    err => {
      eprintln("bad configuration: \{err.to_string()}")
      return
    }
  }
  @server.run(app, config~) catch {
    err => eprintln("server error: \{err}")
  }
}

///|
/// A route factory: the storage dependency arrives as a parameter, so nothing
/// is global and a test can supply a temporary backend.
fn routes(store : &@objstore.Storage) -> @web.App {
  let app = @web.App::new()
  // PUT /files/{key} stores the body.
  let app = app.route(@http.Method::Put, "/files/{key}", req => {
    let key = match req.param("key") {
      Some(k) => k
      None => return @web.Response::text("missing key").status(400)
    }
    let body = req.body()
    if body.length() > 8 * 1024 * 1024 {
      return @web.Response::text("too large").status(413)
    }
    @objstore.Storage::put(store, key, body) catch {
      @objstore.StorageError::InvalidKey(_) =>
        return @web.Response::text("bad key").status(400)
      _ => return @web.Response::text("storage unavailable").status(503)
    }
    @web.Response::no_content()
  }) catch {
    err => {
      eprintln("PUT route registration failed: \{err}")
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
