/*
 * Shanhai raw-DEFLATE for WebSocket permessage-deflate (RFC 7692).
 *
 * Why raw: RFC 7692 carries a *raw* DEFLATE stream with no zlib or gzip
 * wrapper. `deflateInit2_` with `windowBits = -15` produces exactly that.
 *
 * Design: one-shot calls that fill a caller-owned buffer. MoonBit owns the
 * output `Bytes`, so no address crosses back across FFI; the C side only
 * reports how many bytes it wrote. Each call owns and frees its zlib stream.
 *
 * zlib is resolved with dlopen on *every* call rather than cached: a per-message
 * compression pays a few dlsym lookups, which is negligible beside it, and the
 * binding keeps no mutable global state that could differ between translation
 * units.
 *
 * Copyright 2026 Shanhai contributors. Apache-2.0.
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <dlfcn.h>

typedef struct z_stream_s {
  uint8_t *next_in;
  unsigned int avail_in;
  unsigned long total_in;
  uint8_t *next_out;
  unsigned int avail_out;
  unsigned long total_out;
  char *msg;
  void *state;
  void *(*zalloc)(void *, unsigned int, unsigned int);
  void (*zfree)(void *, void *);
  void *opaque;
  int data_type;
  unsigned long adler;
  unsigned long reserved;
} z_stream;

#define Z_OK 0
#define Z_STREAM_END 1
#define Z_BUF_ERROR (-5)
#define Z_FINISH 4
#define Z_SYNC_FLUSH 2

typedef struct z_api {
  void *handle;
  int (*deflateInit2_)(z_stream *, int, int, int, int, int, const char *, int);
  int (*deflate)(z_stream *, int);
  int (*deflateEnd)(z_stream *);
  int (*inflateInit2_)(z_stream *, int, const char *, int);
  int (*inflate)(z_stream *, int);
  int (*inflateEnd)(z_stream *);
  const char *(*zlibVersion)(void);
} z_api;

/* Load zlib and resolve every symbol. Returns 1 on success. */
static int load_api(z_api *api) {
  memset(api, 0, sizeof(*api));
  api->handle = dlopen("libz.so.1", RTLD_LAZY | RTLD_GLOBAL);
  if (!api->handle) api->handle = dlopen("libz.so", RTLD_LAZY | RTLD_GLOBAL);
  if (!api->handle) api->handle = dlopen("libz.dylib", RTLD_LAZY | RTLD_GLOBAL);
  if (!api->handle) return 0;
  api->deflateInit2_ = dlsym(api->handle, "deflateInit2_");
  api->deflate = dlsym(api->handle, "deflate");
  api->deflateEnd = dlsym(api->handle, "deflateEnd");
  api->inflateInit2_ = dlsym(api->handle, "inflateInit2_");
  api->inflate = dlsym(api->handle, "inflate");
  api->inflateEnd = dlsym(api->handle, "inflateEnd");
  api->zlibVersion = dlsym(api->handle, "zlibVersion");
  if (!api->deflateInit2_ || !api->deflate || !api->deflateEnd ||
      !api->inflateInit2_ || !api->inflate || !api->inflateEnd ||
      !api->zlibVersion) {
    dlclose(api->handle);
    memset(api, 0, sizeof(*api));
    return 0;
  }
  return 1;
}

int shanhai_deflate_available(void) {
  z_api api;
  int ok = load_api(&api);
  if (ok) dlclose(api.handle);
  return ok;
}

int shanhai_deflate_last_error(uint8_t *buf, int len) {
  if (len > 0) buf[0] = 0;
  return 0;
}

/* Compress `input` into the caller's buffer, ending with a sync flush.
 *
 * A WebSocket permessage-deflate sender (RFC 7692) must end each message with
 * `Z_SYNC_FLUSH`, not `Z_FINISH`: the stream is a prefix of one long DEFLATE
 * stream and the receiver appends `00 00 ff ff`. Returns the byte count,
 * -2 compress failure, or -3 the output did not fit. */
int shanhai_deflate(
  uint8_t *in, int32_t in_off, int32_t in_len,
  uint8_t *out, int32_t out_cap,
  int32_t level, int32_t window_bits, int32_t mem_level, int32_t strategy
) {
  z_api api;
  if (!load_api(&api)) return -2;
  z_stream zs;
  memset(&zs, 0, sizeof(zs));
  if (api.deflateInit2_(&zs, level, 8, window_bits, mem_level, strategy,
                        api.zlibVersion(), (int)sizeof(z_stream)) != Z_OK) {
    dlclose(api.handle);
    return -2;
  }
  zs.next_in = in + in_off;
  zs.avail_in = (unsigned int)in_len;
  zs.next_out = out;
  zs.avail_out = (unsigned int)out_cap;
  int ret = api.deflate(&zs, Z_SYNC_FLUSH);
  int32_t written = (int32_t)zs.total_out;
  // Z_SYNC_FLUSH returns Z_OK; Z_STREAM_END also means the output is complete.
  int status = (ret == Z_OK || ret == Z_STREAM_END) ? 0 : (zs.avail_out == 0 ? -3 : -2);
  api.deflateEnd(&zs);
  dlclose(api.handle);
  return status == 0 ? written : status;
}

/* Inflate `input` into the caller's buffer, capped at `out_cap`.
 * Returns the byte count, -2 inflate failure, or -3 the output did not fit. */
int shanhai_inflate(
  uint8_t *in, int32_t in_off, int32_t in_len,
  uint8_t *out, int32_t out_cap, int32_t window_bits
) {
  z_api api;
  if (!load_api(&api)) return -2;
  z_stream zs;
  memset(&zs, 0, sizeof(zs));
  if (api.inflateInit2_(&zs, window_bits, api.zlibVersion(),
                        (int)sizeof(z_stream)) != Z_OK) {
    dlclose(api.handle);
    return -2;
  }
  zs.next_in = in + in_off;
  zs.avail_in = (unsigned int)in_len;
  zs.next_out = out;
  zs.avail_out = (unsigned int)out_cap;
  int ret = api.inflate(&zs, 0);
  int result;
  if (ret != Z_STREAM_END && ret != Z_OK && ret != Z_BUF_ERROR) {
    result = -2;
  } else if (zs.avail_out == 0 && zs.avail_in > 0) {
    result = -3;
  } else {
    result = (int)zs.total_out;
  }
  api.inflateEnd(&zs);
  dlclose(api.handle);
  return result;
}

/* Inflate a WebSocket permessage-deflate message: append `00 00 ff ff` and
 * inflate as raw DEFLATE. Same return convention as `shanhai_inflate`. */
int shanhai_inflate_ws(
  uint8_t *in, int32_t in_off, int32_t in_len,
  uint8_t *out, int32_t out_cap
) {
  uint8_t *joined = (uint8_t *)malloc((size_t)in_len + 4);
  if (!joined) return -2;
  if (in_len > 0) memcpy(joined, in + in_off, (size_t)in_len);
  joined[in_len + 0] = 0x00;
  joined[in_len + 1] = 0x00;
  joined[in_len + 2] = 0xff;
  joined[in_len + 3] = 0xff;
  int result = shanhai_inflate(joined, 0, in_len + 4, out, out_cap, -15);
  free(joined);
  return result;
}
