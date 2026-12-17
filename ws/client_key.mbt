///|
/// Generate a fresh Sec-WebSocket-Key for one opening request (RFC 6455 §4.1).
/// Returns None if the platform cannot supply cryptographic entropy. Abort
/// the opening handshake in that case; there is no fallback random source.
pub fn generate_client_key() -> String? {
  guard @util.crypto_random(16) is Some(bytes) else { return None }
  Some(@base64.encode(bytes, padding=true))
}
