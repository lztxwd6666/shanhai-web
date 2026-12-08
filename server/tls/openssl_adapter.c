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

#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <dlfcn.h>
#include <stdint.h>

typedef struct ssl_ctx_st SSL_CTX;
typedef struct ssl_st SSL;
typedef struct ssl_method_st SSL_METHOD;
typedef struct bio_st BIO;
typedef struct bio_method_st BIO_METHOD;

#define SSL_FILETYPE_PEM 1
#define SSL_CTRL_PENDING 10
#define SSL_TLSEXT_ERR_OK 0
#define SSL_TLSEXT_ERR_NOACK 3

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
static int (*p_SSL_CTX_use_certificate_file)(SSL_CTX *, const char *, int);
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
static void (*p_SSL_CTX_set_alpn_select_cb)(SSL_CTX *, int (*)(SSL *, const unsigned char **, unsigned char *, const unsigned char *, unsigned int, void *), void *);
static void (*p_SSL_get0_alpn_selected)(const SSL *, const unsigned char **, unsigned int *);
static int (*p_SSL_select_next_proto)(unsigned char **, unsigned char *, const unsigned char *, unsigned int, const unsigned char *, unsigned int);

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
  /* OpenSSL 3, then 1.1, then the bare name; macOS (Homebrew, LibreSSL)
   * exposes libssl.dylib, and Windows ships libssl-3.dll. */
  libssl = dlopen("libssl.so.3", RTLD_LAZY | RTLD_GLOBAL);
  if (!libssl) libssl = dlopen("libssl.so.1.1", RTLD_LAZY | RTLD_GLOBAL);
  if (!libssl) libssl = dlopen("libssl.so", RTLD_LAZY | RTLD_GLOBAL);
  if (!libssl) libssl = dlopen("libssl.dylib", RTLD_LAZY | RTLD_GLOBAL);
  if (!libssl) libssl = dlopen("libssl-3-x64.dll", RTLD_LAZY | RTLD_GLOBAL);
  if (!libssl) libssl = dlopen("libssl-1_1-x64.dll", RTLD_LAZY | RTLD_GLOBAL);
  if (!libssl) { loaded = SH_LOAD_FAIL; return loaded; }
  LOAD(TLS_server_method);
  LOAD(SSL_CTX_new);
  LOAD(SSL_CTX_free);
  LOAD(SSL_CTX_use_certificate_file);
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
  /* ALPN is optional: a build without it still serves HTTP/1.x. */
  p_SSL_CTX_set_alpn_select_cb = dlsym(libssl, "SSL_CTX_set_alpn_select_cb");
  p_SSL_get0_alpn_selected = dlsym(libssl, "SSL_get0_alpn_selected");
  p_SSL_select_next_proto = dlsym(libssl, "SSL_select_next_proto");
  loaded = SH_OK;
  return loaded;
}

int shanhai_tls_available(void) { return shanhai_tls_load() == SH_OK ? 1 : 0; }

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

/* Context ------------------------------------------------------------------ */

static int64_t shanhai_tls_ctx_new_path(const char *cert, const char *key);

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

static int64_t shanhai_tls_ctx_new_path(const char *cert, const char *key) {
  if (!shanhai_tls_available()) { set_error("openssl unavailable"); return 0; }
  SSL_CTX *ctx = p_SSL_CTX_new(p_TLS_server_method());
  if (!ctx) { set_error("SSL_CTX_new"); return 0; }
  if (p_SSL_CTX_use_certificate_file(ctx, cert, SSL_FILETYPE_PEM) != 1) {
    set_error("use_certificate_file");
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
  return (int64_t)(intptr_t)ctx;
}

void shanhai_tls_ctx_free(int64_t ctx) {
  if (ctx) p_SSL_CTX_free((SSL_CTX *)(intptr_t)ctx);
}

/* Connection ---------------------------------------------------------------- */

int64_t shanhai_tls_conn_new(int64_t ctx) {
  if (!ctx) { set_error("null ctx"); return 0; }
  SSL *ssl = p_SSL_new((SSL_CTX *)(intptr_t)ctx);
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
  p_SSL_set_accept_state(ssl);
  return (int64_t)(intptr_t)ssl;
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
  const char *v = p_SSL_get_version ? p_SSL_get_version((SSL *)(intptr_t)ssl) : 0;
  if (!v) v = "unknown";
  size_t n = strlen(v);
  if ((int)n > len - 1) n = (size_t)(len - 1);
  if (len > 0) {
    memcpy(buf, v, n);
    buf[n] = 0;
  }
  return (int)n;
}

/* ALPN ----------------------------------------------------------------------
 *
 * A server that speaks HTTP/2 over TLS must agree with the client on the
 * protocol before the first application byte. OpenSSL does that during the
 * handshake: the client offers a protocol list, the callback picks one, and the
 * result is readable afterwards.
 *
 * The offered list is a wire-form ALPN protocol list: a length byte followed by
 * that many bytes, repeated. Shanhai offers "h2" then "http/1.1"; a client that
 * offers neither falls back to HTTP/1.1, which is what an old client expects
 * when ALPN is absent.
 */

/* The offer list is a compile-time constant, so its storage lives for the
 * process; OpenSSL only reads it during the select callback. Wire form: a
 * length byte followed by that many protocol bytes, repeated. Shanhai offers
 * "h2" then "http/1.1"; a client that offers neither receives no ALPN, which
 * means HTTP/1.1. */
static const char alpn_offer[] = "\x02h2\x08http/1.1";
static const unsigned int alpn_offer_len = sizeof(alpn_offer) - 1;

static int alpn_select(SSL *ssl, const unsigned char **out, unsigned char *outlen,
                       const unsigned char *in, unsigned int inlen, void *arg) {
  (void)ssl;
  (void)arg;
  if (!p_SSL_select_next_proto) return SSL_TLSEXT_ERR_NOACK;
  unsigned char *selected = 0;
  unsigned char selected_len = 0;
  int r = p_SSL_select_next_proto(&selected, &selected_len,
                                  (const unsigned char *)alpn_offer,
                                  alpn_offer_len, in, inlen);
  if (r != 1 /* OPENSSL_NPN_NEGOTIATED */) return SSL_TLSEXT_ERR_NOACK;
  *out = selected;
  *outlen = selected_len;
  return SSL_TLSEXT_ERR_OK;
}

/* Offer "h2" then "http/1.1" on a context. Returns 0 on success. */
int shanhai_tls_ctx_set_alpn_h2(int64_t ctx) {
  if (!ctx) { set_error("null ctx"); return SH_ARG_FAIL; }
  if (!p_SSL_CTX_set_alpn_select_cb) { set_error("no ALPN support"); return SH_ABI_FAIL; }
  p_SSL_CTX_set_alpn_select_cb((SSL_CTX *)(intptr_t)ctx, alpn_select, 0);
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
