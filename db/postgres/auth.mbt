///|
/// PostgreSQL authentication: MD5 (legacy) and SCRAM-SHA-256 (the default since
/// PostgreSQL 10).
///
/// Both are pure functions from the server's challenge and the password to the
/// bytes the client must answer with, so they are tested against the published
/// exchanges without a live server.

///|
/// `md5(md5(password + user) + salt)` as `"md5" + hex`, the response to an
/// `AuthenticationMD5Password` request (PostgreSQL protocol §52.3).
pub fn md5_password(
  user : String,
  password : String,
  salt : BytesView,
) -> String {
  let inner = hex(@util.md5(@utf8.encode(password + user)))
  let outer_input = @buffer.Buffer()
  outer_input.write_bytesview(@utf8.encode(inner))
  outer_input.write_bytesview(salt)
  "md5" + hex(@util.md5(outer_input.to_bytes()))
}

///|
/// The client-first SCRAM message the client sends after the server's nonce.
pub(all) struct ScramFirst {
  /// The bare `client-first-message-bare`, needed for the auth message.
  bare : String
  /// The full `client-first-message`, sent to the server.
  message : String
}

///|
/// Build the SCRAM client-first message (RFC 5802 §7).
///
/// The username is *not* sent (`n=` is empty) because PostgreSQL already got it
/// in the startup message; SCRAM's optional channel binding is not used, which
/// is the `n` gs2 header. This is the documented, interoperable form.
pub fn scram_client_first(client_nonce : String, user : String) -> ScramFirst {
  ignore(user)
  let bare = "n=,r=" + client_nonce
  { bare, message: "n,," + bare, }
}

///|
/// The server-first message split into its fields.
pub(all) struct ScramServerFirst {
  nonce : String
  salt : Bytes
  iterations : Int32
  /// The server's message exactly as received. SCRAM hashes the literal string,
  /// so re-encoding the fields (for example with different base64 padding)
  /// would produce a proof the server rejects.
  raw : String
}

///|
/// Parse `r=nonce,s=salt,i=iterations` (base64 salt, per RFC 5802).
pub fn parse_scram_server_first(
  message : String,
) -> ScramServerFirst raise PgError {
  let mut nonce = ""
  let mut salt_text = ""
  let mut iterations = 0
  for part in message.split(",") {
    // Split on the first `=` only: a base64 salt ends with `=` padding, so a
    // plain `split("=")` would drop the tail.
    let eq = match part.find("=") {
      Some(i) => i
      None => raise Protocol("bad SCRAM server-first field")
    }
    let key = part[:eq]
    let value = part[eq + 1:]
    if key == "r" {
      nonce = value.to_owned()
    } else if key == "s" {
      salt_text = value.to_owned()
    } else if key == "i" {
      iterations = @string.parse_int(value) catch {
        _ => raise Protocol("bad SCRAM iteration count")
      }
    }
  }
  guard nonce.length() > 0 && salt_text.length() > 0 && iterations > 0 else {
    raise Protocol("SCRAM server-first missing a required field")
  }
  let salt = @base64.decode(salt_text, ignore_whitespace=false) catch {
    _ => raise Protocol("bad SCRAM salt")
  }
  { nonce, salt, iterations, raw: message, }
}

///|
/// The client-final message and the expected server signature.
pub(all) struct ScramFinish {
  message : String
  /// `ServerSignature`, base64: the client must compare it to the server-final.
  server_signature : String
}

///|
/// Compute the SCRAM client-final message and the expected server signature.
///
/// `SaltedPassword = Hi(password, salt, i)`; then the client key, stored key,
/// auth message, and proofs. The `Hi` function is PBKDF2-HMAC-SHA256 with a
/// single block, which is exactly what `util.pbkdf2_sha256` computes.
pub fn scram_client_final(
  password : String,
  first : ScramFirst,
  server_first : ScramServerFirst,
) -> ScramFinish {
  scram_final_with_gs2(password, first, server_first, "biws")
}

///|
let scram_plus_header = "p=tls-server-end-point,,"

///|
fn scram_mechanism(offers : String, plus : Bool) -> String raise PgError {
  let expected = if plus { "SCRAM-SHA-256-PLUS" } else { "SCRAM-SHA-256" }
  for offer in offers.split("\u0000") {
    if offer == expected {
      return expected
    }
  }
  if plus {
    raise Auth("scram_plus_required")
  }
  raise Auth("server offers no supported SASL mechanism")
}

///|
fn scram_plus_final(
  password : String,
  first : ScramFirst,
  server_first : ScramServerFirst,
  channel_binding : Bytes,
) -> ScramFinish {
  let input = @buffer.Buffer()
  input.write_string_utf8(scram_plus_header)
  input.write_bytesview(channel_binding[:])
  let gs2 = @base64.encode(input.to_bytes(), padding=true)
  scram_final_with_gs2(password, first, server_first, gs2)
}

///|
fn scram_final_with_gs2(
  password : String,
  first : ScramFirst,
  server_first : ScramServerFirst,
  gs2 : String,
) -> ScramFinish {
  let salted = @util.pbkdf2_sha256(
    @utf8.encode(password),
    server_first.salt,
    server_first.iterations,
    32,
  )
  let client_key = @util.hmac_sha256(salted, b"Client Key")
  let stored_key = @util.sha256(client_key)
  let without_proof = "c=" + gs2 + ",r=" + server_first.nonce
  // The auth message hashes the server's message verbatim, not a re-encoding of
  // its fields.
  let auth_message = first.bare + "," + server_first.raw + "," + without_proof
  let client_signature = @util.hmac_sha256(
    stored_key,
    @utf8.encode(auth_message),
  )
  let proof = xor(client_key, client_signature)
  let server_key = @util.hmac_sha256(salted, b"Server Key")
  let server_signature = @util.hmac_sha256(
    server_key,
    @utf8.encode(auth_message),
  )
  {
    message: without_proof + ",p=" + @base64.encode(proof, padding=true),
    server_signature: @base64.encode(server_signature, padding=true),
  }
}

///|
/// Parse `v=<base64 server signature>` (or `e=<error>`) and return the signature.
///
/// A server that rejects the proof sends `e=` inside a SASLContinue/SASLFinal
/// payload. That is an authentication failure, not a protocol error, and is
/// reported as `Auth`.
pub fn parse_scram_server_final(message : String) -> String raise PgError {
  // Split on the first `=` only; the signature is base64 and ends with padding.
  let eq = match message.find("=") {
    Some(i) => i
    None => raise Protocol("bad SCRAM server-final message")
  }
  let key = message[:eq]
  let value = message[eq + 1:].to_owned()
  if key == "e" {
    raise Auth("server rejected SCRAM: " + value)
  }
  guard key == "v" else {
    raise Protocol("SCRAM server-final is not a signature")
  }
  value
}

///|
fn xor(a : BytesView, b : BytesView) -> Bytes {
  let out = @buffer.Buffer(capacity=a.length())
  for i in 0..<a.length() {
    out.write_byte((a[i].to_int() ^ b[i].to_int()).to_byte())
  }
  out.to_bytes()
}

///|
fn hex(bytes : BytesView) -> String {
  @util.hex(bytes)
}
