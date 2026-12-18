///|
async fn main {
  guard @env.args() is [_, url, ..] else {
    println("usage: alpn_client https://hostname/path [ca.pem] [post]")
    return
  }
  let client = @client.Client::new()
  let client = match @env.args() {
    [_, _, ca, ..] => client.tls_root(ca)
    _ => client
  }
  defer client.close()
  let request = match @env.args() {
    [_, _, _, "post", ..] =>
      @client.Request::new(verb="POST", url~)
      .header("Content-Type", "application/json")
      .header("Accept", "application/json")
      .body(b"{\"book\":7}")
    _ => @client.Request::new(verb="GET", url~)
  }
  let response = client.send(request)
  println("status: \{response.status}")
  println(response.text())
}
