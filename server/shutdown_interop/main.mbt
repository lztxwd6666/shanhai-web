///|
async fn main {
  let args = @env.args()
  guard args.length() == 2 else {
    raise Failure("expected private control directory")
  }
  let control = args[1]
  let app = @web.App::new()
    .try_get("/ready", _ => @web.Response::text("ready"))
    .try_get("/report", _ => {
      @fs.write_binary(control + "/entered", b"accepted")
      @async.with_timeout(5_000, async fn() {
        while !@fs.exists(control + "/release") {
          @async.sleep(10)
        }
      })
      @web.Response::text("report complete")
    })
  let config = @server.Config::from_env(
    base=@server.Config::new(host="127.0.0.1"),
  )
  @server.run_with(app, config~)
}
