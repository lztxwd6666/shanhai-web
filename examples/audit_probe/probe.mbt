///|
async test "range over cap" {
  let dir = "/tmp/audit_probe_files"
  let handler = @files.files(@files.FilesConfig::new(dir))
  let app = @web.App::new()
  let app = app.get("/f.txt", handler) catch { _ => return }
  let many = "bytes=" + Array::make(200, "0-").join(",")
  let h = @http.Headers::new()
  h.add("Range", many)
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Method::Get,
      target="/f.txt",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  println(
    "over-cap status: " + app.handle(req).inner().status().code.to_string(),
  )
  let over = "bytes=" + Array::make(16, "0-").join(",")
  let h2 = @http.Headers::new()
  h2.add("Range", over)
  let req2 = @web.Request::new(
    @http.Request::new(
      verb=@http.Method::Get,
      target="/f.txt",
      version=@http.Http11,
      headers=h2,
      body=b"",
    ),
    [],
  )
  println(
    "overhead-cap status: " + app.handle(req2).inner().status().code.to_string(),
  )
}
