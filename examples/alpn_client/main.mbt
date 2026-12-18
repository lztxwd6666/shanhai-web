///|
async fn main {
  guard @env.args() is [_, url, ..] else {
    println("usage: alpn_client https://hostname/path [ca.pem]")
    return
  }
  let client = @client.Client::new()
  let client = match @env.args() {
    [_, _, ca, ..] => client.tls_root(ca)
    _ => client
  }
  defer client.close()
  let response = client.send(@client.Request::new(verb="GET", url~))
  println("status: \{response.status}")
  println(response.text())
}
