///|
async test "mux connection control: GOAWAY belongs to the connection" {
  let session = muxf_session()
  let payload = muxf_wire_frame(@http2.goaway_frame(1, 0)).payload
  assert_eq(
    muxf_error(session, muxf_raw_frame(@http2.Goaway, 0, 1, payload)),
    "GOAWAY on a stream",
  )
  assert_true(session.closed)
}

///|
async test "mux connection control: a new stream reports the GOAWAY code not the cutoff" {
  let session = muxf_session()
  let accepted = muxf_stream(1, @http.Get)
  let excluded = muxf_stream(3, @http.Get)
  session.streams[1] = accepted
  session.streams[3] = excluded
  session.active_streams = 2
  session.handle_frame(muxf_wire_frame(@http2.goaway_frame(1, 0)))
  assert_true(accepted.failure is None)
  assert_true(excluded.failure is Some(MuxGoaway(0)))
  let code = try {
    session.wait_slot()
    None
  } catch {
    MuxIssue(MuxGoaway(code)) => Some(code)
    _ => fail("expected GOAWAY")
  }
  assert_eq(code, Some(0))
}

///|
async test "mux connection control: evicting a draining retry preserves an accepted sibling" {
  let client = Client::new()
  let session = muxf_session()
  let accepted = muxf_stream(1, @http.Post)
  session.streams[1] = accepted
  session.active_streams = 1
  let key = "https://example.test|system"
  client.h2_mux[key] = { opened_at: 0L, session, }
  session.handle_frame(muxf_wire_frame(@http2.goaway_frame(1, 0)))
  client.remove_mux_session(key)
  assert_false(client.h2_mux.contains(key))
  assert_true(accepted.failure is None)
  assert_false(session.lease.closed)
  session.leave_stream(1)
  assert_true(session.lease.closed)
}

///|
async test "mux connection control: a draining session waits for its last pool borrower" {
  let session = muxf_session()
  session.streams[1] = muxf_stream(1, @http.Post)
  session.active_streams = 1
  session.pool_borrowers = 2
  session.handle_frame(muxf_wire_frame(@http2.goaway_frame(1, 0)))
  session.retire_from_pool()
  session.leave_stream(1)
  assert_false(session.lease.closed)
  session.release_pool_borrower()
  assert_false(session.lease.closed)
  session.release_pool_borrower()
  assert_true(session.lease.closed)
}

///|
/// The fake transport has no native TLS handle. Supply a complete buffered
/// connection frame so even the obsolete admission path cannot enter TLS.
async test "mux connection control: queued admission rechecks GOAWAY before reading" {
  let session = muxf_session()
  session.peer = session.peer.apply([{ id: 3, value: 0, }])
  let wire = @http2.settings_ack_frame()
  session.plain.write_bytesview(wire[:])
  session.pool_borrowers = 1
  let entered = Ref(false)
  let retired_open = Ref(false)
  let code : Ref[Int32?] = Ref(None)
  @async.with_task_group(group => {
    session.read_lock.acquire()
    let waiter = group.spawn(() => {
      defer session.release_pool_borrower()
      entered.val = true
      try {
        session.wait_slot()
        None
      } catch {
        MuxIssue(MuxGoaway(code)) => Some(code)
        _ => fail("expected GOAWAY at admission")
      }
    })
    while !entered.val {
      @async.pause()
    }
    session.handle_frame(muxf_wire_frame(@http2.goaway_frame(0, 0)))
    retired_open.val = !session.lease.closed
    session.read_lock.release()
    code.val = waiter.wait()
  })
  assert_eq(code.val, Some(0))
  assert_eq(session.plain.to_bytes(), wire)
  assert_true(retired_open.val)
  assert_true(session.lease.closed)
}

///|
/// Even a reader with no active stream must hold the lease while parked;
/// the idle probe must then decline the draining session without TLS I/O.
async test "mux connection control: parked idle probe owns the retiring lease" {
  let session = muxf_session()
  let entered = Ref(false)
  let retired_open = Ref(false)
  let live = Ref(true)
  @async.with_task_group(group => {
    session.read_lock.acquire()
    let probe = group.spawn(() => {
      entered.val = true
      session.probe()
    })
    while !entered.val {
      @async.pause()
    }
    session.handle_frame(muxf_wire_frame(@http2.goaway_frame(0, 0)))
    retired_open.val = !session.lease.closed
    session.read_lock.release()
    live.val = probe.wait()
  })
  assert_false(live.val)
  assert_true(retired_open.val)
  assert_true(session.lease.closed)
}

///|
/// A slot becoming available while the admission waits for the read lock
/// is also a reason to skip the obsolete pump.
async test "mux connection control: queued admission rechecks peer capacity" {
  let session = muxf_session()
  session.peer = session.peer.apply([{ id: 3, value: 0, }])
  let wire = @http2.settings_ack_frame()
  session.plain.write_bytesview(wire[:])
  let entered = Ref(false)
  @async.with_task_group(group => {
    session.read_lock.acquire()
    let waiter = group.spawn(() => {
      entered.val = true
      session.wait_slot()
    })
    while !entered.val {
      @async.pause()
    }
    // Model the settings applied by the preceding reader.
    session.peer = session.peer.apply([{ id: 3, value: 1, }])
    session.read_lock.release()
    waiter.wait()
  })
  assert_eq(session.plain.to_bytes(), wire)
  assert_eq(session.read_owners, 0)
}

///|
async test "mux connection control: cancelled admission releases its retiring lease" {
  let session = muxf_session()
  session.peer = session.peer.apply([{ id: 3, value: 0, }])
  session.pool_borrowers = 1
  let entered = Ref(false)
  @async.with_task_group(group => {
    session.read_lock.acquire()
    let waiter = group.spawn(allow_failure=true, () => {
      defer session.release_pool_borrower()
      entered.val = true
      session.wait_slot()
    })
    while !entered.val {
      @async.pause()
    }
    session.handle_frame(muxf_wire_frame(@http2.goaway_frame(0, 0)))
    // Keep the lock held until cancellation actually removes its waiter.
    // Unlocking first allows ordinary GOAWAY dispatch to win the race.
    defer session.read_lock.release()
    waiter.cancel()
    @async.with_timeout(1000, () => waiter.wait()) catch {
      @async.WaitedTaskAlreadyCancelled => ()
      err => raise err
    }
  })
  assert_eq(session.read_owners, 0)
  assert_eq(session.pool_borrowers, 0)
  assert_true(session.lease.closed)
}

///|
async test "default HTTP/2 graceful GOAWAY preserves an accepted POST while opening a fresh session" {
  guard @env.get_env_var("SHANHAI_H2_MUX_URL") is Some(url) &&
    @env.get_env_var("SHANHAI_H2_MUX_CA") is Some(ca) else {
    return
  }
  let client = Client::new().tls_root(ca).timeout_ms(5000)
  defer client.close()
  @async.with_task_group(group => {
    let held = group.spawn(() => {
      client.send(
        Request::new(verb="POST", url=url + "/drain/hold")
        .header("Content-Type", "text/plain")
        .body(b"order"),
      )
    })
    // The peer sends GOAWAY before replying to this GET. The POST remains
    // open on that session until the next GET reaches the new one.
    let notice = mux_get(client, url + "/drain/notice")
    assert_eq(notice.status, 200)
    assert_eq(notice.body, b"draining")
    assert_eq(notice.header("x-fixture-last-stream"), Some("3"))
    let fresh = mux_get(client, url + "/drain/release")
    assert_eq(fresh.status, 200)
    assert_eq(fresh.body, b"fresh session")
    assert_eq(fresh.header("x-fixture-stream"), Some("1"))
    let accepted = held.wait()
    assert_eq(accepted.status, 201)
    assert_eq(accepted.body, b"applied once")
    assert_eq(accepted.header("x-fixture-posts"), Some("1"))
    for response in [notice, fresh, accepted] {
      assert_eq(response.header("x-fixture-protocol"), Some("h2"))
    }
    guard notice.header("x-fixture-session") is Some(old) &&
      fresh.header("x-fixture-session") is Some(new_id) else {
      fail("missing verified HTTP/2 session identity")
    }
    assert_eq(accepted.header("x-fixture-session"), Some(old))
    assert_true(old != new_id)
  })
  println(
    "GOAWAY: accepted POST finished once on the old session; fresh GET used stream 1",
  )
}
