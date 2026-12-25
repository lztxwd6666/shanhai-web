///|
async test "finite H1 response deadline cannot continue after callback cleanup" {
  for
    (wire, tls_close) in [
      (b"HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nonetwo", false),
      (
        b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\none\r\n3\r\ntwo\r\n0\r\n\r\n",
        false,
      ),
      (b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nonetwo", true),
    ] {
    for cancel_head in [true, false] {
      let parked = @async.Semaphore::Semaphore(1, initial_value=0)
      let mut cleaned = false
      let mut reads = 0
      let mut chunks = 0
      let mut published = false
      let wait_for_cancel = async fn() {
        if @async.handle_cancellation(() => parked.acquire()) is None {
          cleaned = true
        }
      }
      let read : async (Int32) -> Bytes? = _ => {
        reads += 1
        if reads == 1 {
          Some(wire)
        } else {
          None
        }
      }
      let expired = try {
        @async.with_timeout(
          100,
          () => {
            ignore(
              receive_h1_stream(
                read,
                "https://catalog.test/report",
                6,
                _ => if cancel_head { wait_for_cancel() },
                _ => {
                  chunks += 1
                  if !cancel_head && chunks == 1 {
                    wait_for_cancel()
                  }
                },
                read_through_tls_close?=if tls_close {
                  Some(read)
                } else {
                  None
                },
              ),
            )
            published = true
          },
          error=ClientError::Timeout,
        )
        false
      } catch {
        ClientError::Timeout => true
        err => raise err
      }
      assert_true(cleaned)
      assert_true(expired)
      assert_false(published)
      assert_eq(chunks, if cancel_head { 0 } else { 1 })
    }
  }
}

///|
async test "owner cancelled response callback cannot deliver next staged H1 chunk" {
  let started = @async.Semaphore::Semaphore(1, initial_value=0)
  let parked = @async.Semaphore::Semaphore(1, initial_value=0)
  let mut cleaned = false
  let mut chunks = 0
  let mut published = false
  let mut reads = 0
  let wire = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\none\r\n3\r\ntwo\r\n0\r\n\r\n"
  @async.with_timeout(1000, () => {
    @async.with_task_group(group => {
      let task = group.spawn(
        () => {
          ignore(
            receive_h1_stream(
              _ => {
                reads += 1
                if reads == 1 {
                  Some(wire)
                } else {
                  None
                }
              },
              "https://catalog.test/report",
              6,
              _ => (),
              _ => {
                chunks += 1
                if chunks == 1 {
                  started.release()
                  if @async.handle_cancellation(() => parked.acquire()) is None {
                    cleaned = true
                  }
                }
              },
            ),
          )
          published = true
        },
        allow_failure=true,
      )
      started.acquire()
      task.cancel()
      let cancelled = try {
        task.wait()
        false
      } catch {
        @async.WaitedTaskAlreadyCancelled => true
        err => raise err
      }
      assert_true(cancelled)
    })
  })
  assert_true(cleaned)
  assert_false(published)
  assert_eq(chunks, 1)
}

///|
async test "verified response stream deadline survives callback cleanup on H1" {
  guard @env.get_env_var("SHANHAI_HTTPS_H1_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  verify_response_stream_cleanup_deadline(origin, ca)
}

///|
async test "verified response stream deadline survives callback cleanup on H2" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(origin) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  verify_response_stream_cleanup_deadline(origin, ca)
}

///|
async fn verify_response_stream_cleanup_deadline(
  origin : String,
  ca : String,
) -> Unit {
  let client = Client::new().tls_root(ca).max_body_bytes(5L).timeout_ms(1000)
  defer client.close()
  let request = Request::new(verb="GET", url=origin + "/head-catalog")
  let parked = @async.Semaphore::Semaphore(1, initial_value=0)
  let mut cleaned = false
  let mut chunks = 0
  let mut published = false
  let expired = try {
    ignore(
      client.receive_stream(
        request,
        on_head=head => assert_eq(head.status, 200),
        on_chunk=part => {
          chunks += 1
          assert_eq(part.to_owned(), b"books")
          if @async.handle_cancellation(() => parked.acquire()) is None {
            cleaned = true
          }
        },
      ),
    )
    published = true
    false
  } catch {
    ClientError::Timeout => true
    err => raise err
  }
  assert_true(cleaned)
  assert_true(expired)
  assert_false(published)
  assert_eq(chunks, 1)
  assert_eq(client.pool_size(), 0)
  let accepted = @buffer.Buffer()
  let head = client
    .timeout_ms(3000)
    .receive_stream(request, on_chunk=part => accepted.write_bytesview(part))
  assert_eq(head.status, 200)
  assert_eq(accepted.to_bytes(), b"books")
  assert_eq(client.pool_size(), 0)
}
