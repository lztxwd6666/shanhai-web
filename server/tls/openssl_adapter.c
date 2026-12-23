/*
 * Shanhai TLS: a self-contained OpenSSL server binding.
 *
 * Why: the MoonBit toolchain's async TLS exposes only a client, and its server
 * helper is gated internal. Shanhai speaks to OpenSSL itself so HTTPS does not
 * depend on another async runtime.
 *
 * Design: memory BIOs + explicit pumping. TLS never blocks here; every step
 * consumes ciphertext we fed in or produces ciphertext we drain out. Callers
 * drive it from an async loop.
 *
 * OpenSSL is resolved with dlopen at first use: no headers at build time,
 * no -lssl at link time.
 *
 * Copyright 2026 Shanhai contributors. Apache-2.0.
 */

#if defined(__linux__)
#include <errno.h>
#include <sys/socket.h>
#endif

#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <dlfcn.h>

typedef struct ssl_ctx_st SSL_CTX;
typedef struct ssl_st SSL;
typedef struct ssl_method_st SSL_METHOD;
typedef struct bio_st BIO;
typedef struct bio_method_st BIO_METHOD;
typedef struct x509_st X509;
typedef struct x509_store_st X509_STORE;
typedef struct ssl_cipher_st SSL_CIPHER;
typedef struct comp_method_st COMP_METHOD;

#define SSL_FILETYPE_PEM 1
#define SSL_CTRL_PENDING 10
#define SSL_CTRL_SET_MIN_PROTO_VERSION 123
#define SSL_CTRL_GET_MIN_PROTO_VERSION 130
#define SSL_CTRL_GET_VERIFY_MODE 167
#define TLS1_2_VERSION 0x0303
/* SSL_OP_BIT(n) is (1UL << n); SSL_OP_NO_COMPRESSION is bit 17, and
 * SSL_OP_NO_RENEGOTIATION is bit 30 (OpenSSL >= 1.1.1). Both are read with
 * SSL_CTX_set_options, which returns the new option mask. */
#define SSL_OP_BIT(n) (1UL << n)
#define SSL_OP_NO_COMPRESSION SSL_OP_BIT(17)
#define SSL_OP_NO_RENEGOTIATION SSL_OP_BIT(30)
#define SSL_TLSEXT_ERR_OK 0
#define SSL_TLSEXT_ERR_ALERT_FATAL 2
#define SSL_AD_INTERNAL_ERROR 80

/* OpenSSL's server-name extension controls (openssl/ssl.h). */
#define SSL_CTRL_SET_TLSEXT_SERVERNAME_CB 53
#define SSL_CTRL_SET_TLSEXT_SERVERNAME_ARG 54
#define TLSEXT_NAMETYPE_host_name 0

/* Return codes */
#define SH_OK 0
#define SH_WANT_READ 2
#define SH_WANT_WRITE 3
#define SH_ZERO_RETURN 6
#define SH_ERROR 9
#define SH_LOAD_FAIL 1
#define SH_ABI_FAIL 2
#define SH_ARG_FAIL 3
#define SH_CTX_FAIL 4
#define SH_HANDSHAKE_FAIL 5
#define SH_IO_FAIL 6

static void *libssl = 0;
static int loaded = -1;
static char last_error[256] = {0};

static const SSL_METHOD *(*p_TLS_server_method)(void);
static SSL_CTX *(*p_SSL_CTX_new)(const SSL_METHOD *);
static void (*p_SSL_CTX_free)(SSL_CTX *);
static int (*p_SSL_CTX_use_certificate_chain_file)(SSL_CTX *, const char *);
static int (*p_SSL_CTX_use_PrivateKey_file)(SSL_CTX *, const char *, int);
static int (*p_SSL_CTX_check_private_key)(const SSL_CTX *);
static SSL *(*p_SSL_new)(SSL_CTX *);
static void (*p_SSL_free)(SSL *);
static void (*p_SSL_set_bio)(SSL *, BIO *, BIO *);
static void (*p_SSL_set_accept_state)(SSL *);
static int (*p_SSL_do_handshake)(SSL *);
static int (*p_SSL_read)(SSL *, void *, int);
static int (*p_SSL_write)(SSL *, const void *, int);
static int (*p_SSL_get_error)(const SSL *, int);
static int (*p_SSL_shutdown)(SSL *);
static BIO *(*p_SSL_get_rbio)(const SSL *);
static BIO *(*p_SSL_get_wbio)(const SSL *);
static const char *(*p_SSL_get_version)(const SSL *);
static long (*p_SSL_CTX_ctrl)(SSL_CTX *, int, long, void *);
static void (*p_SSL_CTX_set_verify)(SSL_CTX *, int, int (*)(int, void *));
static int (*p_SSL_CTX_load_verify_locations)(SSL_CTX *, const char *, const char *);
static int (*p_SSL_CTX_get_verify_mode)(const SSL_CTX *);
static int (*p_SSL_verify_client_post_handshake)(SSL *);
static X509 *(*p_SSL_get_peer_certificate)(const SSL *);
static void (*p_X509_free)(X509 *);
static void (*p_SSL_CTX_set_post_handshake_auth)(SSL_CTX *, int);
static long (*p_SSL_CTX_set_options)(SSL_CTX *, unsigned long);
static int (*p_SSL_CTX_set_cipher_list)(SSL_CTX *, const char *);
static int (*p_SSL_CTX_set_ciphersuites)(SSL_CTX *, const char *);
static void (*p_SSL_CTX_set_alpn_select_cb)(SSL_CTX *, int (*)(SSL *, const unsigned char **, unsigned char *, const unsigned char *, unsigned int, void *), void *);
static void (*p_SSL_get0_alpn_selected)(const SSL *, const unsigned char **, unsigned int *);
static int (*p_SSL_select_next_proto)(unsigned char **, unsigned char *, const unsigned char *, unsigned int, const unsigned char *, unsigned int);

/* SNI: optional, so a host whose OpenSSL predates the extension still serves
 * one certificate for every name. */
static long (*p_SSL_CTX_callback_ctrl)(SSL_CTX *, int, void (*)(void));
static const char *(*p_SSL_get_servername)(const SSL *, int);
static SSL_CTX *(*p_SSL_set_SSL_CTX)(SSL *, SSL_CTX *);
static X509_STORE *(*p_SSL_CTX_get_cert_store)(const SSL_CTX *);
static void (*p_SSL_CTX_set1_cert_store)(SSL_CTX *, X509_STORE *);

static BIO_METHOD *(*p_BIO_s_mem)(void);
static BIO *(*p_BIO_new)(const BIO_METHOD *);
static int (*p_BIO_write)(BIO *, const void *, int);
static int (*p_BIO_read)(BIO *, void *, int);
static long (*p_BIO_ctrl)(BIO *, int, long, void *);
static int (*p_BIO_free)(BIO *);
static unsigned long (*p_ERR_get_error)(void);
static char *(*p_ERR_error_string)(unsigned long, char *);

static void set_error(const char *where) {
  unsigned long e = p_ERR_get_error ? p_ERR_get_error() : 0;
  if (e && p_ERR_error_string) {
    p_ERR_error_string(e, last_error);
  } else {
    size_t n = strlen(where);
    if (n > sizeof(last_error) - 1) n = sizeof(last_error) - 1;
    memcpy(last_error, where, n);
    last_error[n] = 0;
  }
}

#define LOAD(fn)                                         \
  do {                                                   \
    p_##fn = dlsym(libssl, #fn);                         \
    if (!p_##fn) { loaded = SH_ABI_FAIL; return loaded; } \
  } while (0)

int shanhai_tls_load(void) {
  if (loaded >= 0) return loaded;
  /* Linux candidates first, unchanged; then macOS. macOS ships LibreSSL at
     /usr/lib/libssl.dylib, which is not OpenSSL 3, so the Homebrew keg paths
     come before the bare name. openssl@3 is keg-only. */
  static const char *const candidates[] = {
    "libssl.so.3",
    "libssl.so.1.1",
    "libssl.so",
    "/opt/homebrew/opt/openssl@3/lib/libssl.dylib",
    "/usr/local/opt/openssl@3/lib/libssl.dylib",
    "/opt/homebrew/lib/libssl.dylib",
    "/usr/local/lib/libssl.dylib",
    "libssl.dylib",
    "libssl-3-x64.dll",
    "libssl-1_1-x64.dll",
  };
  for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
    libssl = dlopen(candidates[i], RTLD_LAZY | RTLD_GLOBAL);
    if (libssl) break;
  }
  if (!libssl) { loaded = SH_LOAD_FAIL; return loaded; }
  LOAD(TLS_server_method);
  LOAD(SSL_CTX_new);
  LOAD(SSL_CTX_free);
  LOAD(SSL_CTX_use_certificate_chain_file);
  LOAD(SSL_CTX_use_PrivateKey_file);
  LOAD(SSL_CTX_check_private_key);
  LOAD(SSL_new);
  LOAD(SSL_free);
  LOAD(SSL_set_bio);
  LOAD(SSL_set_accept_state);
  LOAD(SSL_do_handshake);
  LOAD(SSL_read);
  LOAD(SSL_write);
  LOAD(SSL_get_error);
  LOAD(SSL_shutdown);
  LOAD(SSL_get_rbio);
  LOAD(SSL_get_wbio);
  LOAD(BIO_s_mem);
  LOAD(BIO_new);
  LOAD(BIO_write);
  LOAD(BIO_read);
  LOAD(BIO_ctrl);
  LOAD(BIO_free);
  LOAD(ERR_get_error);
  LOAD(ERR_error_string);
  p_SSL_get_version = dlsym(libssl, "SSL_get_version");
  /* Optional: mTLS is refused when the library cannot verify a client chain. */
  p_SSL_CTX_set_verify = dlsym(libssl, "SSL_CTX_set_verify");
  p_SSL_CTX_get_verify_mode = dlsym(libssl, "SSL_CTX_get_verify_mode");
  p_SSL_verify_client_post_handshake =
    dlsym(libssl, "SSL_verify_client_post_handshake");
  p_SSL_get_peer_certificate = dlsym(libssl, "SSL_get_peer_certificate");
  if (!p_SSL_get_peer_certificate) {
    p_SSL_get_peer_certificate = dlsym(libssl, "SSL_get1_peer_certificate");
  }
  p_X509_free = dlsym(libssl, "X509_free");
  p_SSL_CTX_set_post_handshake_auth =
    dlsym(libssl, "SSL_CTX_set_post_handshake_auth");
  p_SSL_CTX_load_verify_locations =
    dlsym(libssl, "SSL_CTX_load_verify_locations");
  p_SSL_CTX_set_options = dlsym(libssl, "SSL_CTX_set_options");
  p_SSL_CTX_set_cipher_list = dlsym(libssl, "SSL_CTX_set_cipher_list");
  p_SSL_CTX_set_ciphersuites = dlsym(libssl, "SSL_CTX_set_ciphersuites");
  /* ALPN is optional: a build without it still serves HTTP/1.x. */
  p_SSL_CTX_set_alpn_select_cb = dlsym(libssl, "SSL_CTX_set_alpn_select_cb");
  p_SSL_get0_alpn_selected = dlsym(libssl, "SSL_get0_alpn_selected");
  p_SSL_select_next_proto = dlsym(libssl, "SSL_select_next_proto");
  /* SNI is optional in the same way: without these symbols the context
   * serves its default certificate for every name, and `add_host` refuses the
   * registration instead of failing the handshake. */
  p_SSL_CTX_callback_ctrl = dlsym(libssl, "SSL_CTX_callback_ctrl");
  p_SSL_CTX_ctrl = dlsym(libssl, "SSL_CTX_ctrl");
  p_SSL_get_servername = dlsym(libssl, "SSL_get_servername");
  p_SSL_set_SSL_CTX = dlsym(libssl, "SSL_set_SSL_CTX");
  p_SSL_CTX_get_cert_store = dlsym(libssl, "SSL_CTX_get_cert_store");
  p_SSL_CTX_set1_cert_store = dlsym(libssl, "SSL_CTX_set1_cert_store");
  loaded = SH_OK;
  return loaded;
}

int shanhai_tls_available(void) { return shanhai_tls_load() == SH_OK ? 1 : 0; }

/* The loaded provider release, not the negotiated TLS protocol. */
int shanhai_tls_library_version(uint8_t *buf, int len) {
  if (len <= 0 || shanhai_tls_load() != SH_OK) return 0;
  const char *(*version)(int) = dlsym(libssl, "OpenSSL_version");
  if (!version) return 0;
  const char *value = version(0); /* OPENSSL_VERSION */
  if (!value) return 0;
  size_t n = strlen(value);
  if (n >= (size_t)len) return 0;
  memcpy(buf, value, n);
  return (int)n;
}

/* Copy the last error into the caller's buffer; returns the byte count. */
int shanhai_tls_last_error(uint8_t *buf, int len) {
  size_t n = strlen(last_error);
  if ((int)n > len - 1) n = (size_t)(len - 1);
  if (len > 0) {
    memcpy(buf, last_error, n);
    buf[n] = 0;
  }
  return (int)n;
}

/* Server policy -------------------------------------------------------------
 *
 * A bare SSL_CTX accepts whatever the library's defaults allow. For a server
 * that means, depending on the distro: TLS 1.0/1.1, RC4/3DES/export ciphers
 * where a legacy provider is loaded, TLS compression (CRIME), and client
 * renegotiation. Shanhai applies a conservative policy at context creation so
 * every connection inherits it:
 *
 *   - minimum protocol version TLS 1.2 (RFC 8446 §4.2: a server MUST NOT
 *     negotiate below what it is willing to speak);
 *   - TLS 1.2 cipher list: ECDHE for forward secrecy, AEAD (GCM/CHACHA20) and
 *     CBC-SHA256+ only, no RC4/3DES/export/NULL/anon suites;
 *   - TLS 1.3 ciphersuites: the three AEAD suites of RFC 8446 §9.1;
 *   - SSL_OP_NO_COMPRESSION and SSL_OP_NO_RENEGOTIATION.
 *
 * A failure here is reported through `last_error` and leaves the context
 * unusable: silently serving with the defaults would defeat the point.
 */

/* TLS 1.2 ECDHE + AEAD, with the CBC suites kept only where they are the
 * interoperable floor (TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256 etc. cover
 * everything a modern client needs; the CBC entries are for old load
 * balancers and are SHA-256 MAC, not the vulnerable SHA-1/MD5 ones). */
static const char tls12_ciphers[] =
  "ECDHE-ECDSA-AES256-GCM-SHA384:"
  "ECDHE-RSA-AES256-GCM-SHA384:"
  "ECDHE-ECDSA-CHACHA20-POLY1305:"
  "ECDHE-RSA-CHACHA20-POLY1305:"
  "ECDHE-ECDSA-AES128-GCM-SHA256:"
  "ECDHE-RSA-AES128-GCM-SHA256:"
  "ECDHE-ECDSA-AES256-SHA384:"
  "ECDHE-RSA-AES256-SHA384:"
  "ECDHE-ECDSA-AES128-SHA256:"
  "ECDHE-RSA-AES128-SHA256";

/* RFC 8446 §9.1: the mandatory AEAD suites. */
static const char tls13_ciphers[] =
  "TLS_AES_256_GCM_SHA384:"
  "TLS_CHACHA20_POLY1305_SHA256:"
  "TLS_AES_128_GCM_SHA256";

/* Apply the default policy to a context. Returns SH_OK or SH_CTX_FAIL. */
static int apply_policy(SSL_CTX *ctx) {
  if (p_SSL_CTX_ctrl) {
    /* SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION) is
     * SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MIN_PROTO_VERSION, version, NULL). */
    if (p_SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MIN_PROTO_VERSION, TLS1_2_VERSION, 0) != 1) {
      set_error("set_min_proto_version");
      return SH_CTX_FAIL;
    }
  } else {
    set_error("SSL_CTX_ctrl unavailable");
    return SH_CTX_FAIL;
  }
  if (p_SSL_CTX_set_options) {
    p_SSL_CTX_set_options(ctx, SSL_OP_NO_COMPRESSION | SSL_OP_NO_RENEGOTIATION);
  }
  if (p_SSL_CTX_set_cipher_list &&
      p_SSL_CTX_set_cipher_list(ctx, tls12_ciphers) != 1) {
    set_error("set_cipher_list");
    return SH_CTX_FAIL;
  }
  /* TLS 1.3 suites are set through a separate API; older libraries without
   * it still speak TLS 1.2 and are covered by the list above. */
  if (p_SSL_CTX_set_ciphersuites &&
      p_SSL_CTX_set_ciphersuites(ctx, tls13_ciphers) != 1) {
    set_error("set_ciphersuites");
    return SH_CTX_FAIL;
  }
  return SH_OK;
}

/* Exercise the default server policy without credentials or a connection. */
int shanhai_tls_check_provider_policy(void) {
  if (shanhai_tls_load() != SH_OK) return SH_LOAD_FAIL;
  SSL_CTX *ctx = p_SSL_CTX_new(p_TLS_server_method());
  if (!ctx) { set_error("SSL_CTX_new"); return SH_CTX_FAIL; }
  int status = apply_policy(ctx);
  p_SSL_CTX_free(ctx);
  return status;
}

/* The minimum protocol version the context will negotiate (0x0303 = TLS 1.2),
 * or 0 when the library cannot report it. */
int shanhai_tls_ctx_min_version(int64_t ctx) {
  if (!ctx || !p_SSL_CTX_ctrl) return 0;
  long v = p_SSL_CTX_ctrl((SSL_CTX *)(intptr_t)ctx,
                          SSL_CTRL_GET_MIN_PROTO_VERSION, 0, 0);
  return (int)v;
}

/* Declared later, next to the other byte-range helpers. */
static int copy_range(char *dst, size_t cap, uint8_t *bytes, int32_t offset, int32_t len);

/* Mutual TLS ---------------------------------------------------------------
 *
 * A server that requires a client certificate must (a) tell OpenSSL to verify
 * it and fail the handshake when it is absent or untrusted, and (b) know which
 * CA to trust. Both live on the context, so every connection inherits them.
 * Returns SH_OK, or SH_ABI_FAIL when the loaded libssl lacks the entry points.
 */
int shanhai_tls_ctx_require_client_cert(
  int64_t ctx, uint8_t *ca, int32_t ca_off, int32_t ca_len
) {
  if (!ctx) { set_error("null ctx"); return SH_ARG_FAIL; }
  char ca_file[4096];
  ca_file[0] = 0;
  if (ca && ca_len > 0 && !copy_range(ca_file, sizeof(ca_file), ca, ca_off, ca_len)) {
    set_error("ca path too long");
    return SH_ARG_FAIL;
  }
  if (!p_SSL_get_peer_certificate || !p_X509_free || !p_SSL_CTX_get_verify_mode) {
    set_error("missing peer certificate API");
    return SH_ABI_FAIL;
  }
  if (!p_SSL_CTX_set_verify || !p_SSL_CTX_load_verify_locations) {
    char msg[96];
    /* Name which one is missing: "unavailable" alone sent me hunting. */
    const char *which = !p_SSL_CTX_set_verify
      ? "SSL_CTX_set_verify" : "SSL_CTX_load_verify_locations";
    strcpy(msg, "missing ");
    strcat(msg, which);
    set_error(msg);
    return SH_ABI_FAIL;
  }
  if (ca_file[0] &&
      p_SSL_CTX_load_verify_locations((SSL_CTX *)(intptr_t)ctx, ca_file, 0) != 1) {
    set_error("load_verify_locations");
    return SH_CTX_FAIL;
  }
  /* SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT == 0x01 | 0x02 */
  SSL_CTX *ssl_ctx = (SSL_CTX *)(intptr_t)ctx;
  p_SSL_CTX_set_verify(ssl_ctx, 0x03, 0);
  /* The setter returns void. Verify the startup contract before reporting
   * success; the server later reads these bits to enforce peer presence. */
  int mode = p_SSL_CTX_get_verify_mode(ssl_ctx);
  if (mode < 0 || (mode & 0x03) != 0x03) {
    set_error("client certificate verification mode was not applied");
    return SH_CTX_FAIL;
  }
  return SH_OK;
}

/* The verify mode the context carries: 1 = PEER, 3 = PEER|FAIL_IF_NO_CERT.
 * Exposed so a deployment can assert that mutual TLS actually took effect
 * before it accepts a request; a silently-ignored mode is the failure mode
 * that matters. */
int shanhai_tls_ctx_verify_mode(int64_t ctx) {
  if (!ctx || !p_SSL_CTX_get_verify_mode) return -1;
  return p_SSL_CTX_get_verify_mode((const SSL_CTX *)(intptr_t)ctx);
}

/* 1 when the handshake carried a client certificate, 0 when it did not.
 *
 * TLS 1.3 sends CertificateRequest but does not reliably abort an anonymous
 * client the way TLS 1.2 did, so a server that requires mutual TLS checks here
 * after the handshake and drops the connection itself. */
int shanhai_tls_conn_has_peer_cert(int64_t ssl) {
  if (!ssl) return 0;
  if (!p_SSL_get_peer_certificate) return 0;
  X509 *cert = p_SSL_get_peer_certificate((const SSL *)(intptr_t)ssl);
  if (!cert) return 0;
  if (p_X509_free) p_X509_free(cert);
  return 1;
}

/* Context ------------------------------------------------------------------ */

static int64_t shanhai_tls_ctx_new_path(const char *cert, const char *key);

/* SNI registry -------------------------------------------------------------- */

static void sni_parent_attach(SSL_CTX *ctx);
static void sni_parent_detach(SSL_CTX *ctx);
static void sni_set_alpn(SSL_CTX *ctx);

/* Forward declarations of the callbacks the sections below install. */
static int sni_servername_cb(SSL *ssl, int *ad, void *arg);
static int alpn_select(SSL *ssl, const unsigned char **out, unsigned char *outlen,
                       const unsigned char *in, unsigned int inlen, void *arg);

/* Copy a MoonBit byte range into a NUL-terminated stack buffer.
 * Bytes are passed as a plain pointer plus offset/length scalars: that ABI is
 * stable across MoonBit versions, unlike passing a view struct by value. */
static int copy_range(char *dst, size_t cap, uint8_t *bytes, int32_t offset, int32_t len) {
  if (len < 0 || (size_t)len >= cap) return 0;
  memcpy(dst, bytes + offset, (size_t)len);
  dst[len] = 0;
  return 1;
}

int64_t shanhai_tls_ctx_new(
  uint8_t *cert, int32_t cert_off, int32_t cert_len,
  uint8_t *key, int32_t key_off, int32_t key_len
) {
  char cert_buf[4096];
  char key_buf[4096];
  if (!copy_range(cert_buf, sizeof(cert_buf), cert, cert_off, cert_len)) {
    set_error("cert path too long");
    return 0;
  }
  if (!copy_range(key_buf, sizeof(key_buf), key, key_off, key_len)) {
    set_error("key path too long");
    return 0;
  }
  return shanhai_tls_ctx_new_path(cert_buf, key_buf);
}

/* Both SNI and default contexts load a leaf followed by its intermediates
 * (RFC 8446 §4.4.2). SSL_CTX_use_certificate_file reads only the first PEM. */
static SSL_CTX *server_context(const char *cert, const char *key) {
  SSL_CTX *ctx = p_SSL_CTX_new(p_TLS_server_method());
  if (!ctx) { set_error("SSL_CTX_new"); return 0; }
  /* Policy first: it is cheaper to fail before touching the key material, and
   * a context that cannot meet the policy must not be handed out. */
  if (apply_policy(ctx) != SH_OK) {
    p_SSL_CTX_free(ctx);
    return 0;
  }
  if (p_SSL_CTX_use_certificate_chain_file(ctx, cert) != 1) {
    set_error("use_certificate_chain_file");
    p_SSL_CTX_free(ctx);
    return 0;
  }
  if (p_SSL_CTX_use_PrivateKey_file(ctx, key, SSL_FILETYPE_PEM) != 1) {
    set_error("use_PrivateKey_file");
    p_SSL_CTX_free(ctx);
    return 0;
  }
  if (p_SSL_CTX_check_private_key(ctx) != 1) {
    set_error("check_private_key");
    p_SSL_CTX_free(ctx);
    return 0;
  }
  return ctx;
}

static int64_t shanhai_tls_ctx_new_path(const char *cert, const char *key) {
  if (!shanhai_tls_available()) { set_error("openssl unavailable"); return 0; }
  SSL_CTX *ctx = server_context(cert, key);
  if (!ctx) return 0;
  /* The parent context owns the SNI registry: the callback needs the table to
   * pick a child context, and the children are freed with the parent. */
  sni_parent_attach(ctx);
  return (int64_t)(intptr_t)ctx;
}

void shanhai_tls_ctx_free(int64_t ctx) {
  if (!ctx) return;
  SSL_CTX *c = (SSL_CTX *)(intptr_t)ctx;
  /* The children first: they are separate contexts with their own
   * certificates. */
  sni_parent_detach(c);
  p_SSL_CTX_free(c);
}

/* Connection ---------------------------------------------------------------- */

static SSL *new_bio_connection(SSL_CTX *ctx) {
  SSL *ssl = p_SSL_new(ctx);
  if (!ssl) { set_error("SSL_new"); return 0; }
  BIO *rbio = p_BIO_new(p_BIO_s_mem());
  BIO *wbio = p_BIO_new(p_BIO_s_mem());
  if (!rbio || !wbio) {
    if (rbio) p_BIO_free(rbio);
    if (wbio) p_BIO_free(wbio);
    p_SSL_free(ssl);
    set_error("BIO_new");
    return 0;
  }
  p_SSL_set_bio(ssl, rbio, wbio); /* SSL owns the BIOs */
  return ssl;
}

int64_t shanhai_tls_conn_new(int64_t ctx) {
  if (!ctx) { set_error("null ctx"); return 0; }
  SSL *ssl = new_bio_connection((SSL_CTX *)(intptr_t)ctx);
  if (!ssl) return 0;
  p_SSL_set_accept_state(ssl);
  return (int64_t)(intptr_t)ssl;
}

/* Private bridge for the verified HTTP/2 client path. Resolve client-only
 * symbols here so missing client support never changes server availability. */
/* Probe only local runtime capabilities, before any socket is opened. */
int shanhai_tls_verified_client_available(int32_t custom_root, int32_t dual_alpn) {
  if (shanhai_tls_load() != SH_OK) return 0;
  if ((!dual_alpn && !p_SSL_CTX_ctrl) || !p_SSL_CTX_set_verify || !p_SSL_get0_alpn_selected ||
      !dlsym(libssl, "TLS_client_method") || !dlsym(libssl, "SSL_set_connect_state") ||
      !dlsym(libssl, "SSL_set1_host") || !dlsym(libssl, "SSL_ctrl") ||
      !dlsym(libssl, "SSL_set_alpn_protos") || !dlsym(libssl, "SSL_get_verify_result"))
    return 0;
  if (custom_root ? !p_SSL_CTX_load_verify_locations :
      !dlsym(libssl, "SSL_CTX_set_default_verify_paths")) return 0;
  if (!dual_alpn) return dlsym(libssl, "SSL_set_hostflags") != 0;
  return p_SSL_get_peer_certificate && p_X509_free &&
      dlsym(libssl, "X509_check_host") && dlsym(libssl, "SSL_version") &&
      dlsym(libssl, "SSL_get_current_cipher") && dlsym(libssl, "SSL_CIPHER_get_name") &&
      dlsym(libssl, "SSL_get_current_compression") && dlsym(libssl, "SSL_set_options");
}

int64_t shanhai_tls_verified_client_new(
  uint8_t *host, int32_t host_len, uint8_t *ca, int32_t ca_len,
  int32_t allow_h1
) {
  if (!shanhai_tls_verified_client_available(ca_len > 0, allow_h1)) return 0;
  const SSL_METHOD *(*client_method)(void) = dlsym(libssl, "TLS_client_method");
  int (*default_roots)(SSL_CTX *) = dlsym(libssl, "SSL_CTX_set_default_verify_paths");
  void (*connect_state)(SSL *) = dlsym(libssl, "SSL_set_connect_state");
  int (*set_host)(SSL *, const char *) = dlsym(libssl, "SSL_set1_host");
  void (*host_flags)(SSL *, unsigned int) = dlsym(libssl, "SSL_set_hostflags");
  long (*ssl_ctrl)(SSL *, int, long, void *) = dlsym(libssl, "SSL_ctrl");
  int (*set_alpn)(SSL *, const unsigned char *, unsigned int) =
    dlsym(libssl, "SSL_set_alpn_protos");
  if (!client_method || !connect_state || !set_host || (!allow_h1 && !host_flags) ||
      !ssl_ctrl || !set_alpn || !p_SSL_CTX_set_verify ||
      !p_SSL_get0_alpn_selected || !dlsym(libssl, "SSL_get_verify_result"))
    return 0;
  char hostname[256], ca_file[4096];
  if (host_len <= 0 || !copy_range(hostname, sizeof(hostname), host, 0, host_len) ||
      memchr(hostname, 0, (size_t)host_len) || ca_len < 0)
    return 0;
  if (ca_len && (!copy_range(ca_file, sizeof(ca_file), ca, 0, ca_len) ||
      memchr(ca_file, 0, (size_t)ca_len))) return 0;
  SSL_CTX *ctx = p_SSL_CTX_new(client_method());
  if (!ctx) return 0;
  SSL *ssl = 0;
  /* Use the stock client context defaults on a dual offer. Apply the
   * explicit H2 policy only to the existing H2-only entry. */
  if (!allow_h1 && apply_policy(ctx) != SH_OK) goto done;
  p_SSL_CTX_set_verify(ctx, 1, 0); /* SSL_VERIFY_PEER; default verifier. */
  if (ca_len) {
    if (!p_SSL_CTX_load_verify_locations ||
        p_SSL_CTX_load_verify_locations(ctx, ca_file, 0) != 1) goto done;
  } else if (!default_roots || default_roots(ctx) != 1) goto done;
  ssl = new_bio_connection(ctx);
  if (ssl) {
    static const unsigned char protocols[] = {
      2, 'h', '2', 8, 'h', 't', 't', 'p', '/', '1', '.', '1'
    };
    if (!allow_h1) host_flags(ssl, 0x20); /* X509_CHECK_FLAG_NEVER_CHECK_SUBJECT */
    if (set_host(ssl, hostname) != 1 ||
        ssl_ctrl(ssl, 55, TLSEXT_NAMETYPE_host_name, hostname) != 1 ||
        set_alpn(ssl, protocols, allow_h1 ? sizeof(protocols) : 3) != 0) {
      p_SSL_free(ssl);
      ssl = 0;
    } else {
      connect_state(ssl);
    }
  }
done:
  p_SSL_CTX_free(ctx); /* SSL_new retains its own context reference. */
  return (int64_t)(intptr_t)ssl;
}

/* The dual offer keeps ordinary HTTP/1 TLS defaults. An H2 selection
 * must meet the stricter protocol policy before any application write. */
static int verified_client_h2_suite(const SSL *ssl) {
  int (*version)(const SSL *) = dlsym(libssl, "SSL_version");
  const SSL_CIPHER *(*current_cipher)(const SSL *) = dlsym(libssl, "SSL_get_current_cipher");
  const char *(*cipher_name)(const SSL_CIPHER *) = dlsym(libssl, "SSL_CIPHER_get_name");
  if (!version || !current_cipher || !cipher_name) return 0;
  int negotiated = version(ssl);
  const SSL_CIPHER *cipher = current_cipher(ssl);
  if (!cipher || negotiated < TLS1_2_VERSION) return 0;
  const char *name = cipher_name(cipher);
  if (!name) return 0;
  if (negotiated == 0x0304)
    return strcmp(name, "TLS_AES_128_GCM_SHA256") == 0 ||
        strcmp(name, "TLS_AES_256_GCM_SHA384") == 0 ||
        strcmp(name, "TLS_CHACHA20_POLY1305_SHA256") == 0;
  if (negotiated != TLS1_2_VERSION) return 0;
  return strcmp(name, "ECDHE-RSA-AES128-GCM-SHA256") == 0 ||
      strcmp(name, "ECDHE-RSA-AES256-GCM-SHA384") == 0 ||
      strcmp(name, "ECDHE-RSA-CHACHA20-POLY1305") == 0 ||
      strcmp(name, "ECDHE-ECDSA-AES128-GCM-SHA256") == 0 ||
      strcmp(name, "ECDHE-ECDSA-AES256-GCM-SHA384") == 0 ||
      strcmp(name, "ECDHE-ECDSA-CHACHA20-POLY1305") == 0;
}

/* The stock dual-offer context is left untouched for HTTP/1.1. On H2,
 * compression must not have been negotiated, and future TLS renegotiation
 * must be disabled on this exact SSL object before handing it to HTTP. */
static int verified_client_h2_options(SSL *ssl) {
  const COMP_METHOD *(*compression)(const SSL *) =
    dlsym(libssl, "SSL_get_current_compression");
  unsigned long (*set_options)(SSL *, unsigned long) =
    dlsym(libssl, "SSL_set_options");
  if (!compression || !set_options || compression(ssl) != NULL) return 0;
  const unsigned long required = SSL_OP_NO_RENEGOTIATION | SSL_OP_NO_COMPRESSION;
  return (set_options(ssl, required) & required) == required;
}

int shanhai_tls_verified_client_protocol(
  int64_t handle, uint8_t *host, int32_t host_len, int32_t dual_alpn
) {
  SSL *ssl = (SSL *)(intptr_t)handle;
  long (*verify_result)(const SSL *) = dlsym(libssl, "SSL_get_verify_result");
  if (!ssl || !verify_result || verify_result(ssl) != 0) return 0;
  const unsigned char *selected = 0;
  unsigned int n = 0;
  p_SSL_get0_alpn_selected(ssl, &selected, &n);
  if (n == 2 && selected && memcmp(selected, "h2", 2) == 0) {
    if (!dual_alpn) return 2; /* The explicit handshake policy is unchanged. */
    if (!verified_client_h2_suite(ssl) || !verified_client_h2_options(ssl)) return 0;
    /* The dual handshake preserves legacy hostname checks for HTTP/1.1.
     * HTTP/2 also requires the existing SAN-only policy before dispatch. */
    int (*check_host)(X509 *, const char *, size_t, unsigned int, char **) =
      dlsym(libssl, "X509_check_host");
    if (!check_host || !p_SSL_get_peer_certificate || !p_X509_free || host_len <= 0)
      return 0;
    X509 *cert = p_SSL_get_peer_certificate(ssl);
    if (!cert) return 0;
    int san_ok = check_host(cert, (const char *)host, (size_t)host_len, 0x20, 0);
    p_X509_free(cert);
    return san_ok == 1 ? 2 : 0;
  }
  if (n == 0 || (n == 8 && selected && memcmp(selected, "http/1.1", 8) == 0)) return 1;
  return 0;
}

void shanhai_tls_conn_free(int64_t ssl) {
  if (ssl) p_SSL_free((SSL *)(intptr_t)ssl);
}

int shanhai_tls_feed(int64_t ssl, uint8_t *data, int32_t offset, int32_t len) {
  BIO *rbio = p_SSL_get_rbio((SSL *)(intptr_t)ssl);
  if (!rbio) return -1;
  return p_BIO_write(rbio, data + offset, len);
}

int shanhai_tls_drain(int64_t ssl, uint8_t *buf, int len) {
  BIO *wbio = p_SSL_get_wbio((SSL *)(intptr_t)ssl);
  if (!wbio) return -1;
  return p_BIO_read(wbio, buf, len);
}

int shanhai_tls_pending(int64_t ssl) {
  BIO *wbio = p_SSL_get_wbio((SSL *)(intptr_t)ssl);
  if (!wbio) return 0;
  return (int)p_BIO_ctrl(wbio, SSL_CTRL_PENDING, 0, 0);
}

/* For an owned idle socket only: observe queued ciphertext or EOF without
 * removing bytes. A quiet result cannot predict a future peer close. */
#if defined(_WIN32)
int shanhai_h1_socket_quiet(void *fd) {
#else
int shanhai_h1_socket_quiet(int fd) {
#endif
#if defined(__linux__)
  unsigned char one;
  ssize_t n = recv(fd, &one, 1, MSG_PEEK | MSG_DONTWAIT);
  if (n >= 0) return 0;
  if (errno == EAGAIN || errno == EWOULDBLOCK) return 1;
  return -1;
#else
  (void)fd;
  return -1;
#endif
}

/* A conservative snapshot of buffered input, not an active liveness probe.
 * If this provider cannot answer, the caller must not reuse the lease. */
int shanhai_tls_read_quiescent(int64_t ssl) {
  if (!ssl || !libssl) return 0;
  int (*has_pending)(const SSL *) = dlsym(libssl, "SSL_has_pending");
  if (!has_pending) return 0;
  SSL *conn = (SSL *)(intptr_t)ssl;
  BIO *rbio = p_SSL_get_rbio(conn);
  return rbio && p_BIO_ctrl(rbio, SSL_CTRL_PENDING, 0, 0) == 0 &&
         has_pending(conn) == 0;
}

/* Handshake: returns SH_OK (done), SH_WANT_READ/WRITE, or SH_ERROR. */
int shanhai_tls_handshake(int64_t ssl) {
  int ret = p_SSL_do_handshake((SSL *)(intptr_t)ssl);
  if (ret == 1) return SH_OK;
  int err = p_SSL_get_error((SSL *)(intptr_t)ssl, ret);
  if (err == 2) return SH_WANT_READ;
  if (err == 3) return SH_WANT_WRITE;
  set_error("handshake");
  return SH_ERROR;
}

/* Read: returns bytes read (>=0), or a negative status.
 *   -1 = want read, -2 = want write, -3 = closed, -4 = error
 * `out_len` receives the byte count when returning >= 0.
 */
int shanhai_tls_read(int64_t ssl, uint8_t *buf, int len) {
  int ret = p_SSL_read((SSL *)(intptr_t)ssl, buf, len);
  if (ret > 0) return ret;
  int err = p_SSL_get_error((SSL *)(intptr_t)ssl, ret);
  if (err == 2) return -1;
  if (err == 3) return -2;
  if (err == 6) return -3;
  set_error("read");
  return -4;
}

/* Write: returns bytes written (>0), or a negative status like read. */
int shanhai_tls_write(int64_t ssl, uint8_t *buf, int32_t offset, int32_t len) {
  int ret = p_SSL_write((SSL *)(intptr_t)ssl, buf + offset, len);
  if (ret > 0) return ret;
  int err = p_SSL_get_error((SSL *)(intptr_t)ssl, ret);
  if (err == 2) return -1;
  if (err == 3) return -2;
  if (err == 6) return -3;
  set_error("write");
  return -4;
}

int shanhai_tls_shutdown(int64_t ssl) {
  return p_SSL_shutdown ? p_SSL_shutdown((SSL *)(intptr_t)ssl) : 0;
}

int shanhai_tls_version(int64_t ssl, uint8_t *buf, int len) {
  const char *v = NULL;
  if (p_SSL_get_version) v = p_SSL_get_version((SSL *)(intptr_t)ssl);
  if (!v) v = "unknown";
  size_t n = strlen(v);
  if ((int)n > len - 1) n = (size_t)(len - 1);
  if (len > 0) {
    memcpy(buf, v, n);
    buf[n] = 0;
  }
  return (int)n;
}

/* RFC 7301 §3.2: prefer h2, then http/1.1. If ALPN is absent OpenSSL
 * skips the callback entirely. A *present* offer with no common protocol
 * must instead receive a fatal no_application_protocol alert. */
static const char alpn_offer[] = "\x02h2\x08http/1.1";
static const unsigned int alpn_offer_len = sizeof(alpn_offer) - 1;

static int alpn_select(SSL *ssl, const unsigned char **out, unsigned char *outlen,
                       const unsigned char *in, unsigned int inlen, void *arg) {
  (void)ssl;
  (void)arg;
  unsigned char *selected = 0;
  unsigned char selected_len = 0;
  int r = p_SSL_select_next_proto(&selected, &selected_len,
                                  (const unsigned char *)alpn_offer,
                                  alpn_offer_len, in, inlen);
  if (r != 1 /* OPENSSL_NPN_NEGOTIATED */) return SSL_TLSEXT_ERR_ALERT_FATAL;
  *out = selected;
  *outlen = selected_len;
  return SSL_TLSEXT_ERR_OK;
}

/* Offer "h2" then "http/1.1" on a context. Returns 0 on success. */
int shanhai_tls_ctx_set_alpn_h2(int64_t ctx) {
  if (!ctx) { set_error("null ctx"); return SH_ARG_FAIL; }
  if (!p_SSL_CTX_set_alpn_select_cb || !p_SSL_select_next_proto || !p_SSL_get0_alpn_selected) {
    set_error("no ALPN support"); return SH_ABI_FAIL;
  }
  p_SSL_CTX_set_alpn_select_cb((SSL_CTX *)(intptr_t)ctx, alpn_select, 0);
  /* A child context replaces the parent's for the connections it serves, so
   * it needs the same offer: otherwise a virtual host would lose HTTP/2. */
  sni_set_alpn((SSL_CTX *)(intptr_t)ctx);
  return SH_OK;
}

/* Copy the negotiated protocol name into the caller's buffer.
 * Returns the byte count, 0 when the client offered no protocol. */
int shanhai_tls_alpn_selected(int64_t ssl, uint8_t *buf, int len) {
  if (!p_SSL_get0_alpn_selected || !ssl) return 0;
  const unsigned char *data = 0;
  unsigned int n = 0;
  p_SSL_get0_alpn_selected((const SSL *)(intptr_t)ssl, &data, &n);
  if (!data || n == 0) return 0;
  if ((int)n > len) n = (unsigned int)len;
  memcpy(buf, data, n);
  return (int)n;
}

/* SNI: startup-only per-context registry. Each host has its own certificate
 * chain. Host matching is exact after case folding and removing a final dot. */

typedef struct shanhai_sni_entry {
  char host[256];
  SSL_CTX *child;
  struct shanhai_sni_entry *next;
} shanhai_sni_entry;

typedef struct shanhai_sni_registry {
  SSL_CTX *ctx;
  int alpn_enabled;
  shanhai_sni_entry *entries;
  struct shanhai_sni_registry *next;
} shanhai_sni_registry;

static shanhai_sni_registry *sni_registries = 0;

static shanhai_sni_registry *sni_find(SSL_CTX *ctx) {
  for (shanhai_sni_registry *r = sni_registries; r; r = r->next) {
    if (r->ctx == ctx) return r;
  }
  return 0;
}

/* Compare two host names the way the framework does: ASCII case folded, one
 * trailing dot ignored. */
static int sni_host_equal(const char *a, const char *b) {
  size_t la = strlen(a);
  size_t lb = strlen(b);
  if (la > 0 && a[la - 1] == '.') la--;
  if (lb > 0 && b[lb - 1] == '.') lb--;
  if (la != lb) return 0;
  for (size_t i = 0; i < la; i++) {
    char ca = a[i];
    char cb = b[i];
    if (ca >= 'A' && ca <= 'Z') ca = (char)(ca - 'A' + 'a');
    if (cb >= 'A' && cb <= 'Z') cb = (char)(cb - 'A' + 'a');
    if (ca != cb) return 0;
  }
  return 1;
}

/* The servername callback: pick the child context for the name the client
 * sent. A name that is not registered keeps the default certificate, and so
 * does a client that sends no name at all. */
static int sni_servername_cb(SSL *ssl, int *ad, void *arg) {
  shanhai_sni_registry *reg = (shanhai_sni_registry *)arg;
  if (!reg || !p_SSL_get_servername || !p_SSL_set_SSL_CTX) return SSL_TLSEXT_ERR_OK;
  const char *name = p_SSL_get_servername(ssl, TLSEXT_NAMETYPE_host_name);
  if (!name || !*name) return SSL_TLSEXT_ERR_OK;
  for (shanhai_sni_entry *e = reg->entries; e; e = e->next) {
    if (!sni_host_equal(e->host, name)) continue;
    if (!p_SSL_set_SSL_CTX(ssl, e->child)) {
      set_error("SSL_set_SSL_CTX");
      *ad = SSL_AD_INTERNAL_ERROR;
      return SSL_TLSEXT_ERR_ALERT_FATAL;
    }
    return SSL_TLSEXT_ERR_OK;
  }
  return SSL_TLSEXT_ERR_OK;
}

/* Register a parent context and install the servername callback on it. */
static void sni_parent_attach(SSL_CTX *ctx) {
  if (!p_SSL_CTX_callback_ctrl || !p_SSL_CTX_ctrl) return;
  shanhai_sni_registry *reg =
      (shanhai_sni_registry *)calloc(1, sizeof(shanhai_sni_registry));
  if (!reg) return;
  reg->ctx = ctx;
  reg->entries = 0;
  reg->alpn_enabled = 0;
  reg->next = sni_registries;
  sni_registries = reg;
  p_SSL_CTX_callback_ctrl(ctx, SSL_CTRL_SET_TLSEXT_SERVERNAME_CB,
                         (void (*)(void))sni_servername_cb);
  p_SSL_CTX_ctrl(ctx, SSL_CTRL_SET_TLSEXT_SERVERNAME_ARG, 0, reg);
}

/* Free the children of a parent context and forget it. */
static void sni_parent_detach(SSL_CTX *ctx) {
  shanhai_sni_registry **link = &sni_registries;
  while (*link) {
    shanhai_sni_registry *reg = *link;
    if (reg->ctx != ctx) {
      link = &reg->next;
      continue;
    }
    *link = reg->next;
    shanhai_sni_entry *e = reg->entries;
    while (e) {
      shanhai_sni_entry *next = e->next;
      if (e->child) p_SSL_CTX_free(e->child);
      free(e);
      e = next;
    }
    free(reg);
    return;
  }
}

/* Mark the parent as ALPN-enabled and give the same offer to its children:
 * a child replaces the parent for the connections it serves. */
static void sni_set_alpn(SSL_CTX *ctx) {
  shanhai_sni_registry *reg = sni_find(ctx);
  if (!reg) return;
  reg->alpn_enabled = 1;
  for (shanhai_sni_entry *e = reg->entries; e; e = e->next) {
    if (e->child && p_SSL_CTX_set_alpn_select_cb) {
      p_SSL_CTX_set_alpn_select_cb(e->child, alpn_select, 0);
    }
  }
}

/* Build the child context that holds one host's certificate. */
static SSL_CTX *sni_child_ctx(const char *cert, const char *key, int alpn_enabled) {
  SSL_CTX *ctx = server_context(cert, key);
  if (!ctx) return 0;
  if (alpn_enabled && p_SSL_CTX_set_alpn_select_cb) {
    p_SSL_CTX_set_alpn_select_cb(ctx, alpn_select, 0);
  }
  return ctx;
}

/* Register a host and its certificate on a parent context.
 *
 * Returns SH_OK, SH_ARG_FAIL for a name that cannot be a host or that is
 * already registered, SH_CTX_FAIL when the certificate cannot be loaded, and
 * SH_ABI_FAIL when the loaded OpenSSL has no SNI support.
 */
int shanhai_tls_ctx_add_host(
  int64_t parent,
  uint8_t *host, int32_t host_off, int32_t host_len,
  uint8_t *cert, int32_t cert_off, int32_t cert_len,
  uint8_t *key, int32_t key_off, int32_t key_len
) {
  if (!parent) { set_error("null ctx"); return SH_ARG_FAIL; }
  if (!p_SSL_CTX_callback_ctrl || !p_SSL_get_servername || !p_SSL_set_SSL_CTX ||
      !p_SSL_CTX_get_cert_store || !p_SSL_CTX_set1_cert_store) {
    set_error("no SNI support");
    return SH_ABI_FAIL;
  }
  char host_buf[256];
  if (!copy_range(host_buf, sizeof(host_buf), host, host_off, host_len)) {
    set_error("bad host name");
    return SH_ARG_FAIL;
  }
  char cert_buf[4096];
  char key_buf[4096];
  if (!copy_range(cert_buf, sizeof(cert_buf), cert, cert_off, cert_len)) {
    set_error("cert path too long");
    return SH_CTX_FAIL;
  }
  if (!copy_range(key_buf, sizeof(key_buf), key, key_off, key_len)) {
    set_error("key path too long");
    return SH_CTX_FAIL;
  }
  shanhai_sni_registry *reg = sni_find((SSL_CTX *)(intptr_t)parent);
  if (!reg) { set_error("no SNI registry"); return SH_ARG_FAIL; }
  for (shanhai_sni_entry *e = reg->entries; e; e = e->next) {
    if (sni_host_equal(e->host, host_buf)) {
      set_error("duplicate host");
      return SH_ARG_FAIL;
    }
  }
  SSL_CTX *child = sni_child_ctx(cert_buf, key_buf, reg->alpn_enabled);
  if (!child) return SH_CTX_FAIL;
  /* The parent owns the mTLS policy, even if its CA is configured *after*
   * add_host. The child holds its own reference to the same trust store. */
  p_SSL_CTX_set1_cert_store(child, p_SSL_CTX_get_cert_store(reg->ctx));
  shanhai_sni_entry *entry =
      (shanhai_sni_entry *)calloc(1, sizeof(shanhai_sni_entry));
  if (!entry) {
    p_SSL_CTX_free(child);
    set_error("out of memory");
    return SH_CTX_FAIL;
  }
  memcpy(entry->host, host_buf, strlen(host_buf));
  entry->child = child;
  entry->next = reg->entries;
  reg->entries = entry;
  return SH_OK;
}
