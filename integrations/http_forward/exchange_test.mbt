///|
struct CountedChannel {
  scripted : @server.ScriptedTransport
  mut close_count : Int32
}

///|
fn counted_channel(input : Bytes) -> CountedChannel {
  { scripted: @server.ScriptedTransport::new(input), close_count: 0, }
}

///|
impl @server.Transport for CountedChannel with fn read_some(self, max_len~) {
  @server.Transport::read_some(self.scripted, max_len~)
}

///|
impl @server.Transport for CountedChannel with fn write_all(self, bytes) {
  @server.Transport::write_all(self.scripted, bytes)
}

///|
impl @server.Transport for CountedChannel with fn peer_addr(_self) {
  None
}

///|
impl @server.Transport for CountedChannel with fn close(self) {
  self.close_count += 1
  @server.Transport::close(self.scripted)
}

///|
async test "owned forward exchange acquires only the proxy and closes on success" {
  let proxy = @client.HttpForwardProxy::parse("http://relay.test:3128")
  let channel = counted_channel(
    b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello",
  )
  let mut selections = 0
  let result = @http_forward.exchange_owned(
    proxy,
    @client.Get,
    "http://catalog.test/items",
    acquire=authority => {
      selections += 1
      assert_eq(authority, "relay.test:3128")
      channel
    },
    max_body_bytes=5,
    timeout_ms=1000,
  )
  assert_eq(selections, 1)
  assert_eq(
    channel.scripted.written(),
    b"GET http://catalog.test/items HTTP/1.1\r\nHost: catalog.test\r\n\r\n",
  )
  assert_eq(result.body, b"hello")
  assert_eq(channel.close_count, 1)
}

///|
async test "owned forward exchange closes once on a short reply without reacquiring" {
  let proxy = @client.HttpForwardProxy::parse("http://relay.test:3128")
  let channel = counted_channel(
    b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhe",
  )
  let mut selections = 0
  let eof = try {
    ignore(
      @http_forward.exchange_owned(
        proxy,
        @client.Get,
        "http://catalog.test/items",
        acquire=_ => {
          selections += 1
          channel
        },
        max_body_bytes=5,
        timeout_ms=1000,
      ),
    )
    false
  } catch {
    @client.HttpForwardExchangeError::UnexpectedEof => true
    _ => false
  }
  assert_true(eof)
  assert_eq(selections, 1)
  assert_eq(channel.close_count, 1)
}

///|
async test "an acquisition finishing after the forward deadline is closed before writing" {
  let proxy = @client.HttpForwardProxy::parse("http://relay.test:3128")
  let channel = counted_channel(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")
  let mut selections = 0
  let parked : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let timeout = try {
    ignore(
      @http_forward.exchange_owned(
        proxy,
        @client.Head,
        "http://catalog.test/items",
        acquire=async fn(_) {
          selections += 1
          ignore(@async.handle_cancellation(async fn() { parked.get() }))
          channel
        },
        max_body_bytes=0,
        timeout_ms=15,
      ),
    )
    false
  } catch {
    @client.HttpForwardExchangeError::Timeout => true
    _ => false
  }
  assert_true(timeout)
  assert_eq(selections, 1)
  assert_eq(channel.scripted.written(), b"")
  assert_eq(channel.close_count, 1)
}

///|
async test "an unsupported HTTPS destination never reaches the acquisition callback" {
  let proxy = @client.HttpForwardProxy::parse("http://relay.test:3128")
  let channel = counted_channel(b"")
  let mut selections = 0
  let rejected = try {
    ignore(
      @http_forward.exchange_owned(
        proxy,
        @client.Get,
        "https://catalog.test/items",
        acquire=_ => {
          selections += 1
          channel
        },
        max_body_bytes=5,
        timeout_ms=1000,
      ),
    )
    false
  } catch {
    @client.HttpForwardExchangeError::Request(_) => true
    _ => false
  }
  assert_true(rejected)
  assert_eq(selections, 0)
  assert_eq(channel.close_count, 0)
  assert_eq(channel.scripted.written(), b"")
}
