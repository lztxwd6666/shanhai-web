///|
/// Pin the entire HTTP/1 header block with a deterministic Date.
test "stream heads distinguish unknown size, declared zero and bodyless methods" {
  let response = Response::builder(200).with_header(
    "Date", "Sat, 01 Jan 2000 00:00:00 GMT",
  )
  let buf = @buffer.Buffer()
  response.write_stream_head(buf, Http11, Head, length=None)
  response.write_stream_head(buf, Http10, Get, length=None)
  response.write_stream_head(buf, Http11, Get, length=None)
  response.write_stream_head(buf, Http11, Head, length=Some(0L))
  response.write_stream_head(buf, Http10, Get, length=Some(8L), cookies=["a=1"])
  let date = "Date: Sat, 01 Jan 2000 00:00:00 GMT\r\n\r\n"
  assert_eq(
    @utf8.decode(buf.to_bytes()),
    "HTTP/1.1 200 OK\r\n" +
    date +
    "HTTP/1.0 200 OK\r\n" +
    date +
    "HTTP/1.1 200 OK\r\nDate: Sat, 01 Jan 2000 00:00:00 GMT\r\nTransfer-Encoding: chunked\r\n\r\n" +
    "HTTP/1.1 200 OK\r\nDate: Sat, 01 Jan 2000 00:00:00 GMT\r\nContent-Length: 0\r\n\r\n" +
    "HTTP/1.0 200 OK\r\nDate: Sat, 01 Jan 2000 00:00:00 GMT\r\nSet-Cookie: a=1\r\nContent-Length: 8\r\n\r\n",
  )
}
