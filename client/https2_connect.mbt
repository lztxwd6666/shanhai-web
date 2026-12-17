///|
// The selected proxy authorizes this ordinary CONNECT request. Never send TLS
// bytes before a successful final head, or interpret the tunnel as HTTP body.
async fn establish_https2_tunnel(
  origin : Url,
  channel : &@server.Transport,
) -> BytesView raise ClientError {
  let destination = origin.host + ":" + origin.port.to_string()
  let request = @utf8.encode(
    "CONNECT \{destination} HTTP/1.1\r\nHost: \{destination}\r\n\r\n",
  )
  channel.write_all(request[:]) catch {
    _ => raise Connect("cannot write HTTP proxy CONNECT request")
  }
  read_https2_connect_response(max_len => channel.read_some(max_len~))
}

///|
async fn read_https2_connect_response(
  read : async (Int32) -> Bytes?,
) -> BytesView raise ClientError {
  let mut pending = b""[:]
  for attempt = 0; attempt < 5; attempt = attempt + 1 {
    let (head, rest) = receive_forward_head(read, pending) catch {
      _ => raise Connect("invalid HTTP proxy CONNECT response")
    }
    match head.status {
      101 => raise Connect("HTTP proxy CONNECT cannot switch HTTP protocols")
      n if n >= 100 && n < 200 => pending = rest
      n if n >= 200 && n < 300 => return rest
      _ => raise Connect("HTTP proxy refused CONNECT")
    }
  }
  raise Connect("too many interim HTTP proxy responses")
}
