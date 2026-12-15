///|
/// A suspending write lets a second task queue for the same connection
/// window. Neither writer can spend the bytes reserved by the other.
async test "buffered and streaming h2 writes share exactly one connection window" {
  let body = Bytes::make(40_000, b'x')
  let app = @web.App::new()
    .try_get("/fixed", _ => @web.Response::bytes(body))
    .try_get("/live", _ => {
      @web.Response::stream(async fn(sink) { @web.BodySink::write(sink, body) })
    })
  let wire = @buffer.Buffer()
  wire.write_bytesview(@http2.client_preface())
  @http2.encode_frame(wire, Settings, 0, 0, b"")
  for (id, path) in [(1, "/fixed"), (3, "/live")] {
    let fields = @http2.encode_fields([
      @http2.Field::{ name: ":method", value: "GET", },
      @http2.Field::{ name: ":scheme", value: "http", },
      @http2.Field::{ name: ":authority", value: "a", },
      @http2.Field::{ name: ":path", value: path, },
    ])
    @http2.encode_frame(
      wire,
      Headers,
      @http2.flag_end_headers() | @http2.flag_end_stream(),
      id,
      fields,
    )
  }
  let script = SlowWriteTransport::new(wire.to_bytes())
  @async.with_timeout(3000, async fn() {
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, () => serve_h2(app, script))
      assert_true(
        h2_wb_wait_until(
          fn() {
            h2_wb_data_body_of(script.output.to_bytes()).length() >= 65535
          },
          1500,
        ),
      )
      // Let any queued 5ms transport writes complete without granting credit.
      @async.sleep(40)
      task.cancel()
      task.wait() catch {
        _ => ()
      }
    })
  })
  assert_eq(h2_wb_data_body_of(script.output.to_bytes()).length(), 65535)
}
