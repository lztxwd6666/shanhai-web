///|
/// One managed certificate generation. Keep both native configurations
/// alive until the last TCP handler or native QUIC connection drops its pin.
priv struct ManagedCertificateGeneration {
  tls : @tls.Context
  quic : @quic.Config
  mut pins : Int32
  mut retired : Bool
  mut closed : Bool
}

///|
fn ManagedCertificateGeneration::new(
  tls : @tls.Context,
  quic : @quic.Config,
) -> ManagedCertificateGeneration {
  { tls, quic, pins: 0, retired: false, closed: false, }
}

///|
fn ManagedCertificateGeneration::close_if_unused(
  self : ManagedCertificateGeneration,
) -> Unit {
  if self.retired && self.pins == 0 && !self.closed {
    self.closed = true
    self.quic.close()
    self.tls.close()
  }
}

///|
fn ManagedCertificateGeneration::retire(
  self : ManagedCertificateGeneration,
) -> Unit {
  self.retired = true
  self.close_if_unused()
}

///|
fn release_managed_certificate(
  generation : ManagedCertificateGeneration?,
) -> Unit {
  if generation is Some(value) {
    value.pins -= 1
    value.close_if_unused()
  }
}

///|
/// A live managed listener's certificate replacement handle. The paired
/// listener supplies it only if requested, after both owners have started.
pub struct HttpsH3CertificateReload {
  priv config : Config
  priv h2_configured : Bool
  priv mut current : ManagedCertificateGeneration
  priv mut retired : ManagedCertificateGeneration?
  priv mut enabled : Bool
}

///|
fn HttpsH3CertificateReload::new(
  config : Config,
  h2_configured : Bool,
  tls : @tls.Context,
  quic : @quic.Config,
) -> HttpsH3CertificateReload {
  {
    config,
    h2_configured,
    current: ManagedCertificateGeneration::new(tls, quic),
    retired: None,
    enabled: false,
  }
}

///|
fn HttpsH3CertificateReload::close(self : HttpsH3CertificateReload) -> Unit {
  self.enabled = false
  self.current.retire()
  self.retired = None
}

///|
fn pin_managed_certificate(
  reload : HttpsH3CertificateReload?,
) -> ManagedCertificateGeneration? {
  match reload {
    Some(reload) => {
      let generation = reload.current
      generation.pins += 1
      Some(generation)
    }
    None => None
  }
}

///|
/// Replace the certificate and key for new TLS and QUIC connections. Both
/// providers prepare the caller's immutable PEM files before one publication;
/// active connections and in-flight handshakes retain their selected pair.
/// At most one earlier generation can remain live. If it still has a
/// connection, wait for normal retirement before replacing the pair again.
/// Stop disables new replacements. This does not change TLS, SNI, or client
/// authentication policy. Preparation synchronously reads the supplied files.
pub fn HttpsH3CertificateReload::replace(
  self : HttpsH3CertificateReload,
  cert_path : String,
  key_path : String,
) -> Unit raise StartError {
  guard self.enabled else {
    raise StartError("managed certificate replacement is not available")
  }
  if self.retired is Some(previous) && !previous.closed {
    raise StartError("previous managed certificate generation is still in use")
  }
  let (tls, h2_configured) = prepare_owned_tls(cert_path, key_path, self.config)
  errdefer tls.close()
  guard h2_configured == self.h2_configured else {
    raise StartError("replacement must preserve managed HTTP/2 configuration")
  }
  let quic = prepare_h3_config(cert_path, key_path, self.config)
  let previous = self.current
  // No awaits between preparation, this shared publication, and retirement.
  // Both accept owners select the full generation, never separate handles.
  self.current = ManagedCertificateGeneration::new(tls, quic)
  previous.retire()
  self.retired = if previous.closed { None } else { Some(previous) }
}
