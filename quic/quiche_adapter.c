/*
 * Shanhai QUIC + HTTP/3: a self-contained libquiche binding.
 *
 * Why a binding rather than a from-scratch stack: QUIC requires a TLS 1.3
 * handshake carried inside QUIC's own encryption levels (not over TCP), plus
 * loss recovery, congestion control, and connection migration. quiche provides
 * those and an HTTP/3 layer that owns QPACK. The parts that are Shanhai's are
 * the HTTP/3 driver, the request/response mapping, and the server integration;
 * the transport is a dependency in exactly the way OpenSSL is for TLS.
 *
 * Design:
 *  - libquiche is resolved with dlopen at first use, so nothing links against it
 *    at build time and a host without it still serves HTTP/1.x and HTTP/2.
 *  - A `quic_conn` owns a quiche_conn plus its h3_conn. The h3 layer is created
 *    once the QUIC handshake completes, because quiche requires an established
 *    transport.
 *  - Socket addresses are built in C from a host string and port, so MoonBit
 *    never models `sockaddr_storage`.
 *  - Headers cross the boundary as a flat NUL-separated buffer
 *    (`name\0value\0name\0value\0...`), which avoids a struct array whose
 *    layout would depend on the compiler.
 *
 * Copyright 2026 Shanhai contributors. Apache-2.0.
 */

#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <dlfcn.h>
#include <netdb.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <arpa/inet.h>
#include <stdbool.h>
#include <time.h>

typedef struct quiche_config quiche_config;
typedef struct quiche_conn quiche_conn;
typedef struct quiche_h3_config quiche_h3_config;
typedef struct quiche_h3_conn quiche_h3_conn;
typedef struct quiche_h3_event quiche_h3_event;
typedef struct quiche_stream_iter quiche_stream_iter;

typedef struct {
  const uint8_t *name;
  size_t name_len;
  const uint8_t *value;
  size_t value_len;
} quiche_h3_header;

typedef struct {
  struct sockaddr_storage from;
  socklen_t from_len;
  struct sockaddr_storage to;
  socklen_t to_len;
  struct timespec at;
} quiche_send_info;

/* Matches quiche.h exactly: the addresses are *pointers* to sockaddr, not
 * embedded storage. Declaring them embedded made quiche read the first bytes of
 * the storage as a pointer, drop every packet, and never reply. */
typedef struct {
  struct sockaddr *from;
  socklen_t from_len;
  struct sockaddr *to;
  socklen_t to_len;
} quiche_recv_info;

#define SH_OK 0
#define SH_LOAD_FAIL 1
#define SH_ABI_FAIL 2
#define SH_ARG_FAIL 3

#define H3_EVENT_HEADERS 0
#define H3_EVENT_DATA 1
#define H3_EVENT_FINISHED 2
#define H3_EVENT_GOAWAY 3
#define H3_EVENT_RESET 4

static void *lib = 0;
static char last_error[256] = {0};

/* Core QUIC */
static quiche_config *(*p_config_new)(uint32_t);
static void (*p_config_free)(quiche_config *);
static int (*p_config_load_cert_chain_from_pem_file)(quiche_config *, const char *);
static int (*p_config_load_priv_key_from_pem_file)(quiche_config *, const char *);
static int (*p_config_set_application_protos)(quiche_config *, const uint8_t *, size_t);
static void (*p_config_verify_peer)(quiche_config *, bool);
static void (*p_config_set_max_idle_timeout)(quiche_config *, uint64_t);
static void (*p_config_set_initial_max_data)(quiche_config *, uint64_t);
static void (*p_config_set_initial_max_stream_data_bidi_local)(quiche_config *, uint64_t);
static void (*p_config_set_initial_max_stream_data_bidi_remote)(quiche_config *, uint64_t);
static void (*p_config_set_initial_max_stream_data_uni)(quiche_config *, uint64_t);
static void (*p_config_set_initial_max_streams_bidi)(quiche_config *, uint64_t);
static void (*p_config_set_initial_max_streams_uni)(quiche_config *, uint64_t);
static void (*p_config_set_max_recv_udp_payload_size)(quiche_config *, size_t);
static void (*p_config_set_max_send_udp_payload_size)(quiche_config *, size_t);
static quiche_conn *(*p_accept)(const uint8_t *, size_t, const uint8_t *, size_t,
                                const struct sockaddr *, socklen_t,
                                const struct sockaddr *, socklen_t, quiche_config *);
static void (*p_conn_free)(quiche_conn *);
static ssize_t (*p_conn_recv)(quiche_conn *, uint8_t *, size_t, const quiche_recv_info *);
static ssize_t (*p_conn_send)(quiche_conn *, uint8_t *, size_t, quiche_send_info *);
static uint64_t (*p_conn_timeout_as_nanos)(const quiche_conn *);
static void (*p_conn_on_timeout)(quiche_conn *);
static bool (*p_conn_is_established)(const quiche_conn *);
static bool (*p_conn_is_closed)(const quiche_conn *);
static bool (*p_conn_is_timed_out)(const quiche_conn *);
static int (*p_conn_close)(quiche_conn *, bool, uint64_t, const uint8_t *, size_t);
enum quiche_shutdown { SHUTDOWN_READ = 0, SHUTDOWN_WRITE = 1 };
static int (*p_conn_stream_shutdown)(quiche_conn *, uint64_t, enum quiche_shutdown, uint64_t);
static ssize_t (*p_conn_stream_recv)(quiche_conn *, uint64_t, uint8_t *, size_t, bool *, uint64_t *);
static ssize_t (*p_conn_stream_send)(quiche_conn *, uint64_t, const uint8_t *, size_t, bool, uint64_t *);
static quiche_stream_iter *(*p_conn_readable)(const quiche_conn *);
static quiche_stream_iter *(*p_conn_writable)(const quiche_conn *);
static bool (*p_stream_iter_next)(quiche_stream_iter *, uint64_t *);
static void (*p_stream_iter_free)(quiche_stream_iter *);
static const char *(*p_version)(void);
static int (*p_enable_debug_logging)(void (*)(const char *, void *), void *);

/* HTTP/3 */
static quiche_h3_config *(*p_h3_config_new)(void);
static void (*p_h3_config_free)(quiche_h3_config *);
static quiche_h3_conn *(*p_h3_conn_new_with_transport)(quiche_conn *, quiche_h3_config *);
static void (*p_h3_conn_free)(quiche_h3_conn *);
static int64_t (*p_h3_conn_poll)(quiche_h3_conn *, quiche_conn *, quiche_h3_event **);
static int (*p_h3_event_type)(quiche_h3_event *);
static int (*p_h3_event_for_each_header)(quiche_h3_event *,
                                         int (*)(uint8_t *, size_t, uint8_t *, size_t, void *),
                                         void *);
static void (*p_h3_event_free)(quiche_h3_event *);
static int (*p_h3_send_response)(quiche_h3_conn *, quiche_conn *, uint64_t,
                                 const quiche_h3_header *, size_t, bool);
static ssize_t (*p_h3_send_body)(quiche_h3_conn *, quiche_conn *, uint64_t,
                             const uint8_t *, size_t, bool);
static ssize_t (*p_h3_recv_body)(quiche_h3_conn *, quiche_conn *, uint64_t, uint8_t *, size_t);

static void set_msg(const char *m) {
  size_t n = strlen(m);
  if (n > sizeof(last_error) - 1) n = sizeof(last_error) - 1;
  memcpy(last_error, m, n);
  last_error[n] = 0;
}

#define LOAD(field, name) do { p_##field = dlsym(lib, name); \
  if (!p_##field) { set_msg("missing " name); return SH_ABI_FAIL; } } while (0)


static int load_lib(void) {
  /* Never cache across translation units: the same adapter can be linked into
   * more than one binary (the package's tests and an example), and a cached
   * `loaded` in one copy must not mask an uninitialised pointer table in the
   * other. Resolving on entry is cheap beside a QUIC handshake. */
  /* Resolve on every call, with no cached `loaded` flag: a cached flag was
   * observed to differ between the adapter's translation-unit copies under this
   * toolchain's native linking, which made one call path see a resolved symbol
   * table and another an empty one. `dlsym` is a hash lookup. */
  if (!lib) {
    /* Preload the C++ runtime libquiche is linked against. The soname differs
     * per platform and dyld handles macOS itself, so a failed dlopen here is
     * harmless on either. */
    dlopen("libstdc++.so.6", RTLD_LAZY | RTLD_GLOBAL);
    const char *explicit_path = getenv("SHANHAI_QUICHE_LIB");
    if (explicit_path && explicit_path[0]) {
      lib = dlopen(explicit_path, RTLD_LAZY | RTLD_GLOBAL);
    }
    if (!lib) lib = dlopen("libquiche.so", RTLD_LAZY | RTLD_GLOBAL);
    if (!lib) lib = dlopen("libquiche.so.0", RTLD_LAZY | RTLD_GLOBAL);
    if (!lib) lib = dlopen("libquiche.dylib", RTLD_LAZY | RTLD_GLOBAL);
    if (!lib) lib = dlopen("quiche.dll", RTLD_LAZY | RTLD_GLOBAL);

  }
  if (!lib) { set_msg("libquiche unavailable"); return SH_LOAD_FAIL; }
  LOAD(config_new, "quiche_config_new");
  LOAD(config_free, "quiche_config_free");
  LOAD(config_load_cert_chain_from_pem_file, "quiche_config_load_cert_chain_from_pem_file");
  LOAD(config_load_priv_key_from_pem_file, "quiche_config_load_priv_key_from_pem_file");
  LOAD(config_set_application_protos, "quiche_config_set_application_protos");
  LOAD(config_verify_peer, "quiche_config_verify_peer");
  LOAD(config_set_max_idle_timeout, "quiche_config_set_max_idle_timeout");
  LOAD(config_set_initial_max_data, "quiche_config_set_initial_max_data");
  LOAD(config_set_initial_max_stream_data_bidi_local, "quiche_config_set_initial_max_stream_data_bidi_local");
  LOAD(config_set_initial_max_stream_data_bidi_remote, "quiche_config_set_initial_max_stream_data_bidi_remote");
  LOAD(config_set_initial_max_stream_data_uni, "quiche_config_set_initial_max_stream_data_uni");
  LOAD(config_set_initial_max_streams_bidi, "quiche_config_set_initial_max_streams_bidi");
  LOAD(config_set_initial_max_streams_uni, "quiche_config_set_initial_max_streams_uni");
  LOAD(config_set_max_recv_udp_payload_size, "quiche_config_set_max_recv_udp_payload_size");
  LOAD(config_set_max_send_udp_payload_size, "quiche_config_set_max_send_udp_payload_size");
  LOAD(accept, "quiche_accept");
  LOAD(conn_free, "quiche_conn_free");
  LOAD(conn_recv, "quiche_conn_recv");
  LOAD(conn_send, "quiche_conn_send");
  LOAD(conn_timeout_as_nanos, "quiche_conn_timeout_as_nanos");
  LOAD(conn_on_timeout, "quiche_conn_on_timeout");
  LOAD(conn_is_established, "quiche_conn_is_established");
  LOAD(conn_is_closed, "quiche_conn_is_closed");
  LOAD(conn_is_timed_out, "quiche_conn_is_timed_out");
  LOAD(conn_close, "quiche_conn_close");
  LOAD(conn_stream_shutdown, "quiche_conn_stream_shutdown");
  LOAD(conn_stream_recv, "quiche_conn_stream_recv");
  LOAD(conn_stream_send, "quiche_conn_stream_send");
  LOAD(conn_readable, "quiche_conn_readable");
  LOAD(conn_writable, "quiche_conn_writable");
  LOAD(stream_iter_next, "quiche_stream_iter_next");
  LOAD(stream_iter_free, "quiche_stream_iter_free");
  p_version = dlsym(lib, "quiche_version");
  p_enable_debug_logging = dlsym(lib, "quiche_enable_debug_logging");
  LOAD(h3_config_new, "quiche_h3_config_new");
  LOAD(h3_config_free, "quiche_h3_config_free");
  LOAD(h3_conn_new_with_transport, "quiche_h3_conn_new_with_transport");
  LOAD(h3_conn_free, "quiche_h3_conn_free");
  LOAD(h3_conn_poll, "quiche_h3_conn_poll");
  LOAD(h3_event_type, "quiche_h3_event_type");
  LOAD(h3_event_for_each_header, "quiche_h3_event_for_each_header");
  LOAD(h3_event_free, "quiche_h3_event_free");
  LOAD(h3_send_response, "quiche_h3_send_response");
  LOAD(h3_send_body, "quiche_h3_send_body");
  LOAD(h3_recv_body, "quiche_h3_recv_body");
  return SH_OK;
}

int sh_quic_available(void) {
  return load_lib() == SH_OK ? 1 : 0;
}

/* Turn on quiche's internal logging. Diagnostics only; a deployment never
 * calls it. */
static void quic_debug_line(const char *line, void *argp) {
  (void)argp;
  fprintf(stderr, "[quiche] %s\n", line);
  fflush(stderr);
}

void sh_quic_enable_debug(void) {
  if (load_lib() != SH_OK) return;
  if (p_enable_debug_logging) p_enable_debug_logging(quic_debug_line, 0);
}

/* Random bytes for connection ids. Uses the kernel CSPRNG; a QUIC connection id
 * must not be predictable, because it is how a peer is identified. */
int32_t sh_quic_random(uint8_t *out, int32_t n) {
  FILE *f = fopen("/dev/urandom", "rb");
  if (!f) { set_msg("no /dev/urandom"); return -1; }
  size_t got = fread(out, 1, (size_t)n, f);
  fclose(f);
  return got == (size_t)n ? n : -1;
}

int sh_quic_last_error(uint8_t *buf, int len) {
  size_t n = strlen(last_error);
  if ((int)n > len - 1) n = (size_t)(len - 1);
  if (len > 0) { memcpy(buf, last_error, n); buf[n] = 0; }
  return (int)n;
}

int sh_quic_version(uint8_t *buf, int len) {
  if (!p_version) return 0;
  const char *v = p_version();
  size_t n = strlen(v);
  if ((int)n > len - 1) n = (size_t)(len - 1);
  if (len > 0) { memcpy(buf, v, n); buf[n] = 0; }
  return (int)n;
}

/* Build a sockaddr from a host string and port. Returns 0 on failure. */
static int resolve(const char *host, uint16_t port, int socktype,
                   struct sockaddr_storage *out, socklen_t *out_len) {
  struct addrinfo hints;
  memset(&hints, 0, sizeof(hints));
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = socktype;
  struct addrinfo *res = 0;
  char port_text[8];
  snprintf(port_text, sizeof(port_text), "%u", (unsigned)port);
  if (getaddrinfo(host, port_text, &hints, &res) != 0 || !res) return 0;
  memcpy(out, res->ai_addr, res->ai_addrlen);
  *out_len = (socklen_t)res->ai_addrlen;
  freeaddrinfo(res);
  return 1;
}

/* Config ------------------------------------------------------------------ */

int64_t sh_quic_config_new(
  uint8_t *cert, int32_t cert_len,
  uint8_t *key, int32_t key_len,
  int32_t idle_ms, int64_t max_data, int32_t max_streams
) {
  { int lr = load_lib(); if (lr != SH_OK) return 0; }
  char cert_buf[4096];
  char key_buf[4096];
  if (cert_len < 0 || cert_len >= (int32_t)sizeof(cert_buf)) { set_msg("cert path too long"); return 0; }
  if (key_len < 0 || key_len >= (int32_t)sizeof(key_buf)) { set_msg("key path too long"); return 0; }
  memcpy(cert_buf, cert, (size_t)cert_len); cert_buf[cert_len] = 0;
  memcpy(key_buf, key, (size_t)key_len); key_buf[key_len] = 0;
  /* QUIC v1 is 0x00000001. */
  quiche_config *config = p_config_new(0x00000001);
  if (!config) { fprintf(stderr, "[quic] config_new(1) returned null\n"); set_msg("quiche_config_new failed"); return 0; }
  if (p_config_load_cert_chain_from_pem_file(config, cert_buf) != 0) {
    set_msg("load cert failed"); p_config_free(config); return 0;
  }
  if (p_config_load_priv_key_from_pem_file(config, key_buf) != 0) {
    set_msg("load key failed"); p_config_free(config); return 0;
  }
  /* ALPN is mandatory for HTTP/3: without it the server answers the client's
   * `h3` offer with a no_application_protocol alert and the handshake dies. The
   * wire form is a length byte followed by the protocol bytes, repeated. */
  {
    /* RFC 9114 §3.2: this UDP endpoint implements only h3. */
    static const uint8_t protos[] = "\x02h3";
    if (p_config_set_application_protos(config, protos, sizeof(protos) - 1) != 0) {
      set_msg("set_application_protos failed");
      p_config_free(config);
      return 0;
    }
  }
  p_config_verify_peer(config, 0);
  p_config_set_max_idle_timeout(config, (uint64_t)idle_ms);
  p_config_set_initial_max_data(config, (uint64_t)max_data);
  p_config_set_initial_max_stream_data_bidi_local(config, (uint64_t)max_data);
  p_config_set_initial_max_stream_data_bidi_remote(config, (uint64_t)max_data);
  p_config_set_initial_max_stream_data_uni(config, (uint64_t)max_data);
  p_config_set_initial_max_streams_bidi(config, (uint64_t)max_streams);
  p_config_set_initial_max_streams_uni(config, (uint64_t)max_streams);
  p_config_set_max_recv_udp_payload_size(config, 1350);
  p_config_set_max_send_udp_payload_size(config, 1350);
  return (int64_t)(intptr_t)config;
}

void sh_quic_config_free(int64_t config) {
  if (config) p_config_free((quiche_config *)(intptr_t)config);
}

/* Connection -------------------------------------------------------------- */

/* Create a server connection for a first packet.
 * `scid` is the connection id the server chooses; `odcid` is the one the client
 * used (the original destination connection id). `local`/`peer` are `host:port`
 * strings resolved here. */
int64_t sh_quic_accept(
  int64_t config, uint8_t *scid, int32_t scid_len,
  uint8_t *odcid, int32_t odcid_len,
  uint8_t *local_host, int32_t local_host_len, int32_t local_port,
  uint8_t *peer_host, int32_t peer_host_len, int32_t peer_port
) {
  { int lr = load_lib(); if (lr != SH_OK) return 0; }
  char lh[256], ph[256];
  if (local_host_len >= (int32_t)sizeof(lh) || peer_host_len >= (int32_t)sizeof(ph)) { fprintf(stderr, "[quic] accept size bail\n"); return 0; }
  memcpy(lh, local_host, (size_t)local_host_len); lh[local_host_len] = 0;
  memcpy(ph, peer_host, (size_t)peer_host_len); ph[peer_host_len] = 0;
  struct sockaddr_storage local, peer;
  socklen_t local_len, peer_len;
  if (!resolve(lh, (uint16_t)local_port, SOCK_DGRAM, &local, &local_len)) {
    fprintf(stderr, "[quic] resolve local failed: %s:%d\n", lh, local_port);
    set_msg("cannot resolve local address"); return 0;
  }
  if (!resolve(ph, (uint16_t)peer_port, SOCK_DGRAM, &peer, &peer_len)) {
    fprintf(stderr, "[quic] resolve peer failed: %s:%d\n", ph, peer_port);
    set_msg("cannot resolve peer address"); return 0;
  }
  quiche_conn *conn = p_accept(scid, (size_t)scid_len, odcid, (size_t)odcid_len,
                               (struct sockaddr *)&local, local_len,
                               (struct sockaddr *)&peer, peer_len,
                               (quiche_config *)(intptr_t)config);
  if (!conn) { set_msg("quiche_accept failed"); return 0; }
  return (int64_t)(intptr_t)conn;
}

void sh_quic_conn_free(int64_t conn) {
  if (conn) p_conn_free((quiche_conn *)(intptr_t)conn);
}

int sh_quic_conn_is_established(int64_t conn) {
  return p_conn_is_established((quiche_conn *)(intptr_t)conn) ? 1 : 0;
}

int sh_quic_conn_is_draining(int64_t conn) {
  if (load_lib() != SH_OK || !conn) return 0;
  bool (*is_draining)(const quiche_conn *) = dlsym(lib, "quiche_conn_is_draining");
  return is_draining && is_draining((const quiche_conn *)(intptr_t)conn);
}

int sh_h3_send_goaway(int64_t h3, int64_t conn, uint64_t cutoff) {
  if (load_lib() != SH_OK) return INT32_MIN;
  int (*send_goaway)(quiche_h3_conn *, quiche_conn *, uint64_t) =
    dlsym(lib, "quiche_h3_send_goaway");
  if (!send_goaway) return INT32_MIN;
  return send_goaway((quiche_h3_conn *)(intptr_t)h3,
                     (quiche_conn *)(intptr_t)conn, cutoff);
}

int sh_quic_conn_is_closed(int64_t conn) {
  return p_conn_is_closed((quiche_conn *)(intptr_t)conn) ? 1 : 0;
}

int sh_quic_conn_is_timed_out(int64_t conn) {
  return p_conn_is_timed_out((quiche_conn *)(intptr_t)conn) ? 1 : 0;
}

int sh_quic_conn_close(int64_t conn, int32_t app, int64_t err) {
  return p_conn_close((quiche_conn *)(intptr_t)conn, app ? 1 : 0, (uint64_t)err, 0, 0);
}

/* Feed one received UDP datagram. `local`/`peer` are the datagram's addresses.
 * Returns the number of bytes processed, or a negative quiche error. */
int sh_quic_conn_recv(
  int64_t conn, uint8_t *data, int32_t len,
  uint8_t *local_host, int32_t local_host_len, int32_t local_port,
  uint8_t *peer_host, int32_t peer_host_len, int32_t peer_port
) {
  if (load_lib() != SH_OK) return -1;
  char lh[256], ph[256];
  if (local_host_len >= (int32_t)sizeof(lh) || peer_host_len >= (int32_t)sizeof(ph)) return -1;
  memcpy(lh, local_host, (size_t)local_host_len); lh[local_host_len] = 0;
  memcpy(ph, peer_host, (size_t)peer_host_len); ph[peer_host_len] = 0;
  struct sockaddr_storage local_addr, peer_addr;
  socklen_t local_len, peer_len;
  if (!resolve(lh, (uint16_t)local_port, SOCK_DGRAM, &local_addr, &local_len)) return -1;
  if (!resolve(ph, (uint16_t)peer_port, SOCK_DGRAM, &peer_addr, &peer_len)) return -1;
  quiche_recv_info info;
  memset(&info, 0, sizeof(info));
  info.to = (struct sockaddr *)&local_addr;
  info.to_len = local_len;
  info.from = (struct sockaddr *)&peer_addr;
  info.from_len = peer_len;
  return (int)p_conn_recv((quiche_conn *)(intptr_t)conn, data, (size_t)len, &info);
}

/* Write one QUIC packet into `out`. Returns its length, 0 when there is no more
 * to send, or a negative quiche error. */
int sh_quic_conn_send(int64_t conn, uint8_t *out, int32_t out_len) {
  if (load_lib() != SH_OK) return -1;
  quiche_send_info info;
  memset(&info, 0, sizeof(info));
  return (int)p_conn_send((quiche_conn *)(intptr_t)conn, out, (size_t)out_len, &info);
}

/* Nanoseconds until the next timer, or UINT64_MAX for "no timer". */
int64_t sh_quic_conn_timeout(int64_t conn) {
  if (load_lib() != SH_OK) return -1;
  uint64_t ns = p_conn_timeout_as_nanos((const quiche_conn *)(intptr_t)conn);
  return ns == UINT64_MAX ? -1 : (ns > INT64_MAX ? INT64_MAX : (int64_t)ns);
}

void sh_quic_conn_on_timeout(int64_t conn) {
  p_conn_on_timeout((quiche_conn *)(intptr_t)conn);
}

/* Readable stream ids, written into `out` (capacity `cap`). Returns the count. */
int sh_quic_conn_readable(int64_t conn, uint64_t *out, int32_t cap) {
  if (load_lib() != SH_OK) return -1;
  quiche_stream_iter *it = p_conn_readable((quiche_conn *)(intptr_t)conn);
  if (!it) return 0;
  int n = 0;
  uint64_t stream_id = 0;
  while (n < cap && p_stream_iter_next(it, &stream_id)) {
    out[n++] = stream_id;
  }
  p_stream_iter_free(it);
  return n;
}

/* Read stream data. Returns bytes read, 0 when none is ready, -1 on fin, or a
 * negative quiche error. */
int sh_quic_conn_stream_recv(int64_t conn, uint64_t stream_id, uint8_t *out, int32_t out_len) {
  if (load_lib() != SH_OK) return -1;
  bool fin = false;
  uint64_t err = 0;
  ssize_t n = p_conn_stream_recv((quiche_conn *)(intptr_t)conn, stream_id, out, (size_t)out_len, &fin, &err);
  if (n < 0) return (int)n;
  if (n == 0 && fin) return -1;
  return (int)n;
}

int sh_quic_conn_stream_send(int64_t conn, uint64_t stream_id, uint8_t *data, int32_t len, int fin) {
  if (load_lib() != SH_OK) return -1;
  uint64_t err = 0;
  ssize_t n = p_conn_stream_send((quiche_conn *)(intptr_t)conn, stream_id, data, (size_t)len, fin ? 1 : 0, &err);
  return (int)n;
}

/* HTTP/3 ------------------------------------------------------------------ */

int64_t sh_h3_new(int64_t quic_conn) {
  if (load_lib() != SH_OK) return 0;
  quiche_h3_config *config = p_h3_config_new();
  if (!config) { set_msg("quiche_h3_config_new failed"); return 0; }
  quiche_h3_conn *h3 = p_h3_conn_new_with_transport((quiche_conn *)(intptr_t)quic_conn, config);
  p_h3_config_free(config);
  if (!h3) { set_msg("quiche_h3_conn_new_with_transport failed"); return 0; }
  return (int64_t)(intptr_t)h3;
}

void sh_h3_free(int64_t h3) {
  if (h3) p_h3_conn_free((quiche_h3_conn *)(intptr_t)h3);
}

/* Collect headers from an event. The callback copies into a caller buffer as a
 * flat `name\0value\0...` sequence, so no struct crosses the boundary. */
typedef struct {
  uint8_t *out;
  int32_t cap;
  int32_t used;
  int overflow;
} header_sink;

static int collect_header(uint8_t *name, size_t name_len, uint8_t *value, size_t value_len, void *argp) {
  header_sink *sink = (header_sink *)argp;
  int32_t need = (int32_t)(name_len + 1 + value_len + 1);
  if (sink->used + need > sink->cap) {
    sink->overflow = 1;
    return 1;
  }
  memcpy(sink->out + sink->used, name, name_len); sink->used += (int32_t)name_len;
  sink->out[sink->used++] = 0;
  memcpy(sink->out + sink->used, value, value_len); sink->used += (int32_t)value_len;
  sink->out[sink->used++] = 0;
  return 0;
}

/* Poll one HTTP/3 event.
 * Returns the event type (>= 0), -1 when there is no event, or a negative
 * quiche error. For a HEADERS event, the headers are written to `out` as a flat
 * `name\0value\0...` buffer and state[0] receives its length. state[1] is the optional more-frames
 * hint: -1 unavailable, 0 no more frames, 1 more frames. */
int sh_h3_poll(int64_t h3, int64_t quic_conn, uint64_t *stream_id,
               uint8_t *out, int32_t cap, int32_t *state, int32_t want_hint) {
  if (load_lib() != SH_OK) return -1;
  quiche_h3_event *ev = 0;
  int64_t id = p_h3_conn_poll((quiche_h3_conn *)(intptr_t)h3, (quiche_conn *)(intptr_t)quic_conn, &ev);
  if (id < 0) return (int)id;
  *stream_id = (uint64_t)id;
  int kind = p_h3_event_type(ev);
  state[0] = 0;
  state[1] = -1;
  if (kind == H3_EVENT_HEADERS) {
    header_sink sink = { out, cap, 0, 0 };
    p_h3_event_for_each_header(ev, collect_header, &sink);
    if (sink.overflow) { p_h3_event_free(ev); return -2; }
    state[0] = sink.used;
    if (want_hint) {
      bool (*has_more_frames)(quiche_h3_event *) =
        dlsym(lib, "quiche_h3_event_headers_has_more_frames");
      if (has_more_frames) state[1] = has_more_frames(ev) ? 1 : 0;
    }
  }
  p_h3_event_free(ev);
  return kind;
}

/* Optional ABI: do not make it a prerequisite for existing H3 listeners. */
int sh_h3_supports_additional_headers(void) {
  return load_lib() == SH_OK && dlsym(lib, "quiche_h3_send_additional_headers") != NULL;
}

/* Send a response. Headers are the same flat `name\0value\0...` form. */
int sh_h3_send_response(int64_t h3, int64_t quic_conn, uint64_t stream_id,
                        uint8_t *headers, int32_t headers_len, int fin, int additional) {
  if (load_lib() != SH_OK) return -1;
  /* Count headers first, then build a stack array of pointers into the buffer.
   * A response has a small fixed maximum (the H3 driver caps it). */
  quiche_h3_header items[64];
  int count = 0;
  int32_t pos = 0;
  while (pos < headers_len && count < 64) {
    int32_t name_start = pos;
    while (pos < headers_len && headers[pos] != 0) pos++;
    int32_t name_len = pos - name_start;
    pos++;
    int32_t value_start = pos;
    while (pos < headers_len && headers[pos] != 0) pos++;
    int32_t value_len = pos - value_start;
    pos++;
    items[count].name = headers + name_start;
    items[count].name_len = (size_t)name_len;
    items[count].value = headers + value_start;
    items[count].value_len = (size_t)value_len;
    count++;
  }
  if (additional) {
    int (*send_additional)(quiche_h3_conn *, quiche_conn *, uint64_t,
                           quiche_h3_header *, size_t, bool, bool) =
      dlsym(lib, "quiche_h3_send_additional_headers");
    if (!send_additional) return INT32_MIN;
    return send_additional((quiche_h3_conn *)(intptr_t)h3,
                           (quiche_conn *)(intptr_t)quic_conn,
                           stream_id, items, (size_t)count, additional == 2, fin != 0);
  }
  return p_h3_send_response((quiche_h3_conn *)(intptr_t)h3, (quiche_conn *)(intptr_t)quic_conn,
                            stream_id, items, (size_t)count, fin ? 1 : 0);
}

/* H3_INTERNAL_ERROR (RFC 9114 §8.1), never a successful FIN. */
void sh_quic_cancel_response(int64_t conn, uint64_t stream_id) {
  if (load_lib() == SH_OK && conn)
    p_conn_stream_shutdown((quiche_conn *)(intptr_t)conn, stream_id, SHUTDOWN_WRITE, 0x102);
}

/* H3_REQUEST_CANCELLED: stop receiving, leaving the response direction open. */
int32_t sh_quic_stop_request_body(int64_t conn, uint64_t stream_id) {
  if (load_lib() != SH_OK || !conn) return INT32_MIN;
  return p_conn_stream_shutdown((quiche_conn *)(intptr_t)conn, stream_id,
                                SHUTDOWN_READ, 0x10c);
}

int sh_h3_send_body(int64_t h3, int64_t quic_conn, uint64_t stream_id,
                    uint8_t *body, int32_t len, int fin) {
  if (load_lib() != SH_OK) return -1;
  return (int)p_h3_send_body((quiche_h3_conn *)(intptr_t)h3, (quiche_conn *)(intptr_t)quic_conn,
                             stream_id, body, (size_t)len, fin ? 1 : 0);
}

int sh_h3_recv_body(int64_t h3, int64_t quic_conn, uint64_t stream_id, uint8_t *out, int32_t cap) {
  /* Reserve -1 for the provider's H3 Done status. */
  if (load_lib() != SH_OK) return INT32_MIN;
  return (int)p_h3_recv_body((quiche_h3_conn *)(intptr_t)h3, (quiche_conn *)(intptr_t)quic_conn,
                             stream_id, out, (size_t)cap);
}

/* Send one UDP datagram on an already-bound socket fd. The server owns the
 * socket (it is registered with its event loop); this is only sendto(2), which
 * the stdlib UDP server does not expose. */
int32_t sh_quic_send_to(int64_t fd, uint8_t *data, int32_t len,
                        uint8_t *host, int32_t host_len, int32_t port) {
  char h[256];
  if (host_len >= (int32_t)sizeof(h)) return -1;
  memcpy(h, host, (size_t)host_len); h[host_len] = 0;
  struct sockaddr_storage addr;
  socklen_t addr_len;
  if (!resolve(h, (uint16_t)port, SOCK_DGRAM, &addr, &addr_len)) return -1;
  ssize_t n = sendto((int)fd, data, (size_t)len, 0, (struct sockaddr *)&addr, addr_len);
  return n == (ssize_t)len ? (int32_t)n : -1;
}

/* A UDP server socket owned by the QUIC layer.
 *
 * The stdlib's UdpServer exposes receive but not sendto, and an HTTP/3 server
 * must do both on one socket. This small wrapper keeps the whole datagram path
 * in one place: bind, receive with the peer address, and send back. */
typedef struct {
  int fd;
  char host[256];
  int port;
  /* The exact bound sockaddr. quiche matches the receive path against the
   * accept path by address, so both must use these same bytes. */
  struct sockaddr_storage addr;
  socklen_t addr_len;
} sh_udp_server;

int64_t sh_quic_udp_bind(uint8_t *host, int32_t host_len, int32_t port) {
  char h[256];
  if (host_len >= (int32_t)sizeof(h)) return 0;
  memcpy(h, host, (size_t)host_len); h[host_len] = 0;
  struct sockaddr_storage addr;
  socklen_t addr_len;
  if (!resolve(h, (uint16_t)port, SOCK_DGRAM, &addr, &addr_len)) {
    set_msg("cannot resolve bind address");
    return 0;
  }
  int fd = socket(addr.ss_family, SOCK_DGRAM, 0);
  if (fd < 0) { set_msg("socket() failed"); return 0; }
  /* One listener owns the connection-ID table. SO_REUSEADDR would let a
   * competing UDP bind redirect packets away from that table on Linux. */
  /* Non-blocking: the server loop must stay able to run QUIC timers and send
   * packets even when no datagram is waiting. A blocking recvfrom would stall
   * the single-threaded async runtime. */
  int flags = fcntl(fd, F_GETFL, 0);
  if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
    close(fd); set_msg("cannot set nonblocking UDP"); return 0;
  }
  if (bind(fd, (struct sockaddr *)&addr, addr_len) != 0) {
    close(fd); set_msg("bind() failed"); return 0;
  }
  sh_udp_server *srv = (sh_udp_server *)malloc(sizeof(sh_udp_server));
  if (!srv) { close(fd); set_msg("out of memory"); return 0; }
  srv->fd = fd;
  memcpy(srv->host, h, strlen(h) + 1);
  struct sockaddr_storage bound;
  socklen_t bound_len = sizeof(bound);
  if (getsockname(fd, (struct sockaddr *)&bound, &bound_len) != 0) {
    close(fd); free(srv); set_msg("getsockname failed"); return 0;
  }
  if (bound.ss_family == AF_INET) {
    srv->port = ntohs(((struct sockaddr_in *)&bound)->sin_port);
  } else {
    srv->port = ntohs(((struct sockaddr_in6 *)&bound)->sin6_port);
  }
  memcpy(&srv->addr, &bound, (size_t)bound_len);
  srv->addr_len = bound_len;
  return (int64_t)(intptr_t)srv;
}

int32_t sh_quic_udp_port(int64_t srv_handle) {
  return (int32_t)((sh_udp_server *)(intptr_t)srv_handle)->port;
}


/* Receive one datagram. Returns the byte count, or a negative errno. The peer
 * host is written as a numeric string to `host_out`, and `*peer_port` receives
 * its port. */
int32_t sh_quic_udp_recv(int64_t srv_handle, uint8_t *buf, int32_t len,
                         uint8_t *host_out, int32_t host_cap, int32_t *peer_port) {
  sh_udp_server *srv = (sh_udp_server *)(intptr_t)srv_handle;
  struct sockaddr_storage peer;
  socklen_t peer_len = sizeof(peer);
  ssize_t n = recvfrom(srv->fd, buf, (size_t)len, 0, (struct sockaddr *)&peer,
                       &peer_len);
  if (n < 0) {
    if (errno == EAGAIN || errno == EWOULDBLOCK) return 0; /* nothing ready */
    return -errno;
  }
  char text[INET6_ADDRSTRLEN];
  if (peer.ss_family == AF_INET) {
    inet_ntop(AF_INET, &((struct sockaddr_in *)&peer)->sin_addr, text, sizeof(text));
    *peer_port = ntohs(((struct sockaddr_in *)&peer)->sin_port);
  } else {
    inet_ntop(AF_INET6, &((struct sockaddr_in6 *)&peer)->sin6_addr, text, sizeof(text));
    *peer_port = ntohs(((struct sockaddr_in6 *)&peer)->sin6_port);
  }
  int32_t need = (int32_t)strlen(text);
  if (need >= host_cap) need = host_cap - 1;
  memcpy(host_out, text, (size_t)need);
  host_out[need] = 0;
  return (int32_t)n;
}

/* Send one datagram from the server socket to `host:port`. */
int32_t sh_quic_udp_send(int64_t srv_handle, uint8_t *data, int32_t len,
                         uint8_t *host, int32_t host_len, int32_t port) {
  sh_udp_server *srv = (sh_udp_server *)(intptr_t)srv_handle;
  char h[256];
  if (host_len >= (int32_t)sizeof(h)) return -1;
  memcpy(h, host, (size_t)host_len); h[host_len] = 0;
  struct sockaddr_storage addr;
  socklen_t addr_len;
  if (!resolve(h, (uint16_t)port, SOCK_DGRAM, &addr, &addr_len)) return -1;
  ssize_t n = sendto(srv->fd, data, (size_t)len, 0, (struct sockaddr *)&addr,
                     addr_len);
  return n == (ssize_t)len ? (int32_t)n : -1;
}

void sh_quic_udp_close(int64_t srv_handle) {
  sh_udp_server *srv = (sh_udp_server *)(intptr_t)srv_handle;
  if (srv) { close(srv->fd); free(srv); }
}

/* Raw-sockaddr variants ------------------------------------------------------
 *
 * quiche matches the receive path against the accept path by exact address, and
 * the stdlib UDP server keeps the datagram's source address only as text. These
 * variants take the server handle (whose bound sockaddr is exact) plus the
 * peer's sockaddr bytes copied from recvfrom, so accept and recv agree.
 */

/* Copy the server's bound sockaddr into `out`. Returns its length. */
int32_t sh_quic_udp_local_addr(int64_t srv_handle, uint8_t *out, int32_t cap) {
  sh_udp_server *srv = (sh_udp_server *)(intptr_t)srv_handle;
  if ((int32_t)srv->addr_len > cap) return -1;
  memcpy(out, &srv->addr, srv->addr_len);
  return (int32_t)srv->addr_len;
}

/* Receive one datagram and also copy the peer's sockaddr into `peer_out`.
 * Returns the byte count (0 when nothing is ready), or a negative errno. */
int32_t sh_quic_udp_recv_raw(int64_t srv_handle, uint8_t *buf, int32_t len,
                             uint8_t *peer_out, int32_t peer_cap, int32_t *peer_len_out) {
  sh_udp_server *srv = (sh_udp_server *)(intptr_t)srv_handle;
  struct sockaddr_storage peer;
  socklen_t peer_len = sizeof(peer);
  ssize_t n = recvfrom(srv->fd, buf, (size_t)len, 0, (struct sockaddr *)&peer, &peer_len);
  if (n < 0) {
    if (errno == EAGAIN || errno == EWOULDBLOCK) return 0;
    return -errno;
  }
  if ((int32_t)peer_len > peer_cap) return -1;
  memcpy(peer_out, &peer, peer_len);
  *peer_len_out = (int32_t)peer_len;
  return (int32_t)n;
}

/* Send to a raw peer sockaddr. */
int32_t sh_quic_udp_send_raw(int64_t srv_handle, uint8_t *data, int32_t len,
                             uint8_t *peer, int32_t peer_len) {
  sh_udp_server *srv = (sh_udp_server *)(intptr_t)srv_handle;
  ssize_t n = sendto(srv->fd, data, (size_t)len, 0, (struct sockaddr *)peer, (socklen_t)peer_len);
  return n == (ssize_t)len ? (int32_t)n : -1;
}

/* Accept a connection using the server's exact bound address and a raw peer. */
int64_t sh_quic_accept_raw(int64_t config, uint8_t *scid, int32_t scid_len,
                           uint8_t *odcid, int32_t odcid_len,
                           int64_t srv_handle, uint8_t *peer, int32_t peer_len) {
  if (load_lib() != SH_OK) return 0;
  sh_udp_server *srv = (sh_udp_server *)(intptr_t)srv_handle;
  quiche_conn *conn = p_accept(scid, (size_t)scid_len, odcid, (size_t)odcid_len,
                               (struct sockaddr *)&srv->addr, srv->addr_len,
                               (struct sockaddr *)peer, (socklen_t)peer_len,
                               (quiche_config *)(intptr_t)config);
  if (!conn) { set_msg("quiche_accept failed"); return 0; }
  return (int64_t)(intptr_t)conn;
}

/* Feed a datagram using the server's exact bound address and a raw peer. */
int sh_quic_conn_recv_raw(int64_t conn, uint8_t *data, int32_t len,
                          int64_t srv_handle, uint8_t *peer, int32_t peer_len) {
  if (load_lib() != SH_OK) return -1;
  sh_udp_server *srv = (sh_udp_server *)(intptr_t)srv_handle;
  quiche_recv_info info;
  memset(&info, 0, sizeof(info));
  info.to = (struct sockaddr *)&srv->addr;
  info.to_len = srv->addr_len;
  info.from = (struct sockaddr *)peer;
  info.from_len = (socklen_t)peer_len;
  return (int)p_conn_recv((quiche_conn *)(intptr_t)conn, data, (size_t)len, &info);
}
