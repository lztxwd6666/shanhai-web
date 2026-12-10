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
#include <stdlib.h>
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

/* SNI: optional, so a host whose OpenSSL predates the extension still serves
 * one certificate for every name. */
static long (*p_SSL_CTX_callback_ctrl)(SSL_CTX *, int, void (*)(void), void *);
static long (*p_SSL_CTX_ctrl)(SSL_CTX *, int, long, void *);
static const char *(*p_SSL_get_servername)(const SSL *, int);
static int (*p_SSL_set_SSL_CTX)(SSL *, SSL_CTX *);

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
  };
  for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
    libssl = dlopen(candidates[i], RTLD_LAZY | RTLD_GLOBAL);
    if (libssl) break;
  }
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
  /* SNI is optional in the same way: without these symbols the context
   * serves its default certificate for every name, and `add_host` refuses the
   * registration instead of failing the handshake. */
  p_SSL_CTX_callback_ctrl = dlsym(libssl, "SSL_CTX_callback_ctrl");
  p_SSL_CTX_ctrl = dlsym(libssl, "SSL_CTX_ctrl");
  p_SSL_get_servername = dlsym(libssl, "SSL_get_servername");
  p_SSL_set_SSL_CTX = dlsym(libssl, "SSL_set_SSL_CTX");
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

/* SNI -----------------------------------------------------------------------
 *
 * One listening socket can serve several names, each with its own
 * certificate. OpenSSL asks the servername callback which context a handshake
 * belongs to, and the callback switches the connection to a child context that
 * holds the certificate for that name.
 *
 * The match is exact: the client name and the registered name are compared
 * with ASCII case folded and one trailing dot ignored. A wildcard would need a
 * second name-matching implementation next to the framework's, and the
 * framework's host guard would not agree with it; a wildcard certificate
 * served as the default is the simpler answer.
 *
 * The registry is per context and lives in this process: the table is built
 * during startup and read-only afterwards, which is what makes it safe to
 * share the listener between processes with SO_REUSEPORT.
 */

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
  (void)ad;
  shanhai_sni_registry *reg = (shanhai_sni_registry *)arg;
  if (!reg || !p_SSL_get_servername || !p_SSL_set_SSL_CTX) return SSL_TLSEXT_ERR_OK;
  const char *name = p_SSL_get_servername(ssl, TLSEXT_NAMETYPE_host_name);
  if (!name || !*name) return SSL_TLSEXT_ERR_OK;
  for (shanhai_sni_entry *e = reg->entries; e; e = e->next) {
    if (!sni_host_equal(e->host, name)) continue;
    if (p_SSL_set_SSL_CTX(ssl, e->child) != 1) {
      set_error("SSL_set_SSL_CTX");
      return SSL_TLSEXT_ERR_OK;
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
                         (void (*)(void))sni_servername_cb, reg);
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
  if (!p_SSL_CTX_callback_ctrl || !p_SSL_get_servername || !p_SSL_set_SSL_CTX) {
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
