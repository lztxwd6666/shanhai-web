#ifdef SHANHAI_MARIADB_PREPARED_FIXTURE
#define _GNU_SOURCE
#include <mysql.h>
#endif
/*
 * Shanhai's MySQL/MariaDB driver.
 *
 * libmariadb is resolved with dlopen at first use: no headers at build time and
 * no -lmariadb at link time.
 *
 * It uses the TEXT protocol (`mysql_real_query` + result-set walking) rather
 * than prepared execution. Optional statement metadata uses only opaque
 * MariaDB handles. Binding needs a byte-exact
 * `MYSQL_BIND` struct whose layout differs between client library versions, and
 * guessing it corrupts the stack. Values are escaped with
 * `mysql_real_escape_string` before substitution into a text query. A
 * client-side encoding failure must not produce a query.
 *
 * Handles cross the ABI as int64_t: MoonBit's `Int` is 32-bit.
 *
 * Copyright 2026 Shanhai contributors. Apache-2.0.
 */

#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <stdlib.h>
#include <dlfcn.h>

#ifndef SHANHAI_MARIADB_PREPARED_FIXTURE
typedef struct MYSQL MYSQL;
typedef struct MYSQL_RES MYSQL_RES;
typedef struct MYSQL_STMT MYSQL_STMT;
typedef char **MYSQL_ROW;
#endif

static void *lib = 0;
static const char *loaded_candidate = 0;
static const char *(*p_mysql_get_client_info)(void);
static int load_state = -1;
static char last_error[512];

static MYSQL *(*p_mysql_init)(MYSQL *);
static MYSQL *(*p_mysql_real_connect)(MYSQL *, const char *, const char *,
                                      const char *, const char *, unsigned int,
                                      const char *, unsigned long);
static void (*p_mysql_close)(MYSQL *);
static const char *(*p_mysql_error)(MYSQL *);
static int (*p_mysql_set_character_set)(MYSQL *, const char *);
static int (*p_mysql_reset_connection)(MYSQL *);
static int (*p_mysql_select_db)(MYSQL *, const char *);
static int (*p_mysql_real_query)(MYSQL *, const char *, unsigned long);
static MYSQL_RES *(*p_mysql_store_result)(MYSQL *);
static MYSQL_RES *(*p_mysql_use_result)(MYSQL *);
static int (*p_mysql_next_result)(MYSQL *);
static unsigned int (*p_mysql_num_fields)(MYSQL_RES *);
static MYSQL_ROW (*p_mysql_fetch_row)(MYSQL_RES *);
static unsigned long *(*p_mysql_fetch_lengths)(MYSQL_RES *);
static void (*p_mysql_free_result)(MYSQL_RES *);
static unsigned long long (*p_mysql_affected_rows)(MYSQL *);
static unsigned long long (*p_mysql_insert_id)(MYSQL *);
static unsigned long (*p_mysql_real_escape_string)(MYSQL *, char *, const char *,
                                                   unsigned long);
static int (*p_mysql_options)(MYSQL *, int, const void *);
static unsigned int (*p_mysql_field_count)(MYSQL *);
static unsigned int (*p_mysql_errno)(MYSQL *);

static void set_error(const char *fallback) {
  size_t n = strlen(fallback);
  if (n > sizeof(last_error) - 1) n = sizeof(last_error) - 1;
  memcpy(last_error, fallback, n);
  last_error[n] = 0;
}

#define LOAD(field, sym)                                                 \
  do {                                                                   \
    p_##field = dlsym(lib, sym);                                         \
    if (!p_##field) { load_state = 2; set_error("missing " sym); return 2; } \
  } while (0)

int sh_mysql_load(void) {
  if (load_state >= 0) return load_state;
  /* Linux candidates first, unchanged; then macOS. Homebrew's
     mariadb-connector-c is keg-only, hence the /opt/homebrew/opt and
     /usr/local/opt paths; the plain prefix paths cover a linked `mariadb`
     install. */
  static const char *const candidates[] = {
    "libmariadb.so.3",
    "libmysqlclient.so.21",
    "libmysqlclient.so",
    "libmariadb.dylib",
    "libmysqlclient.dylib",
    "/opt/homebrew/opt/mariadb-connector-c/lib/libmariadb.dylib",
    "/usr/local/opt/mariadb-connector-c/lib/libmariadb.dylib",
    "/opt/homebrew/lib/libmariadb.dylib",
    "/usr/local/lib/libmariadb.dylib",
  };
  for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
    lib = dlopen(candidates[i], RTLD_LAZY | RTLD_GLOBAL);
    if (lib) { loaded_candidate = candidates[i]; break; }
  }
  if (!lib) { load_state = 1; return 1; }
  LOAD(mysql_init, "mysql_init");
  LOAD(mysql_real_connect, "mysql_real_connect");
  LOAD(mysql_close, "mysql_close");
  LOAD(mysql_error, "mysql_error");
  LOAD(mysql_set_character_set, "mysql_set_character_set");
  LOAD(mysql_real_query, "mysql_real_query");
  LOAD(mysql_store_result, "mysql_store_result");
  LOAD(mysql_use_result, "mysql_use_result");
  LOAD(mysql_next_result, "mysql_next_result");
  LOAD(mysql_num_fields, "mysql_num_fields");
  LOAD(mysql_fetch_row, "mysql_fetch_row");
  LOAD(mysql_fetch_lengths, "mysql_fetch_lengths");
  LOAD(mysql_free_result, "mysql_free_result");
  LOAD(mysql_affected_rows, "mysql_affected_rows");
  LOAD(mysql_insert_id, "mysql_insert_id");
  LOAD(mysql_real_escape_string, "mysql_real_escape_string");
  LOAD(mysql_options, "mysql_options");
  LOAD(mysql_field_count, "mysql_field_count");
  LOAD(mysql_errno, "mysql_errno");
  p_mysql_reset_connection = dlsym(lib, "mysql_reset_connection");
  p_mysql_select_db = dlsym(lib, "mysql_select_db");
  p_mysql_get_client_info = dlsym(lib, "mysql_get_client_info");
  load_state = 0;
  return 0;
}

int sh_mysql_available(void) { return sh_mysql_load() == 0; }

int sh_mysql_last_error(uint8_t *buf, int32_t len) {
  size_t n = strlen(last_error);
  if ((int32_t)n > len - 1) n = (size_t)(len - 1);
  if (len > 0) { memcpy(buf, last_error, n); buf[n] = 0; }
  return (int32_t)n;
}

/* Release information is optional and does not change client availability. */
int32_t sh_mysql_provider_info(int32_t release, uint8_t *buf, int32_t capacity) {
  if (sh_mysql_load() != 0 || !p_mysql_get_client_info || capacity <= 0)
    return 0;
  const char *value = release ? p_mysql_get_client_info() : loaded_candidate;
  if (!value) return 0;
  size_t size = strlen(value);
  if (size == 0 || size > (size_t)capacity) return 0;
  memcpy(buf, value, size);
  return (int32_t)size;
}

/* One-shot metadata, not prepared execution. Use MariaDB's documented
 * close signature only after finding a MariaDB-specific symbol on the
 * same dlopen handle that created the connection. */
int32_t sh_mysql_prepare_parameter_count(int64_t conn, uint8_t *sql, int32_t len) {
  if (!conn || len <= 0) return -1;
  if (!dlsym(lib, "mariadb_get_infov")) return -2;
  MYSQL_STMT *(*init_stmt)(MYSQL *) = dlsym(lib, "mysql_stmt_init");
  int (*prepare)(MYSQL_STMT *, const char *, unsigned long) =
      dlsym(lib, "mysql_stmt_prepare");
  unsigned long (*arity)(MYSQL_STMT *) = dlsym(lib, "mysql_stmt_param_count");
  char (*close_stmt)(MYSQL_STMT *) = dlsym(lib, "mysql_stmt_close");
  if (!init_stmt || !prepare || !arity || !close_stmt) return -2;
  MYSQL_STMT *stmt = init_stmt((MYSQL *)(intptr_t)conn);
  if (!stmt) return -3;
  int32_t count = -4;
  if (prepare(stmt, (const char *)sql, (unsigned long)len) == 0) {
    unsigned long parameters = arity(stmt);
    count = parameters <= INT32_MAX ? (int32_t)parameters : -5;
  }
  if (close_stmt(stmt)) return -6; /* handle consumed even on close error */
  return count;
}

static int copy_range(char *dst, size_t cap, uint8_t *src, int32_t off, int32_t len) {
  if (len < 0 || (size_t)len >= cap) return 0;
  memcpy(dst, src + off, (size_t)len);
  dst[len] = 0;
  return 1;
}


/* Reuse is optional; older connectors or an unconfigured default database
 * fall back to closing the loan rather than retaining session state. */
int sh_mysql_reset_session(int64_t conn, uint8_t *database, int32_t len) {
  if (!conn || len == 0 || !p_mysql_reset_connection || !p_mysql_select_db)
    return 1;
  char db[4096];
  if (!copy_range(db, sizeof(db), database, 0, len)) return 1;
  MYSQL *session = (MYSQL *)(intptr_t)conn;
  if (p_mysql_reset_connection(session) != 0) return 1;
  if (p_mysql_select_db(session, db) != 0) return 1;
  return p_mysql_set_character_set(session, "utf8mb4") != 0;
}

int64_t sh_mysql_connect(
  uint8_t *host, int32_t host_off, int32_t host_len,
  uint8_t *user, int32_t user_off, int32_t user_len,
  uint8_t *pass, int32_t pass_off, int32_t pass_len,
  uint8_t *db, int32_t db_off, int32_t db_len,
  int32_t port,
  int32_t connect_seconds,
  int32_t read_seconds,
  int32_t write_seconds
) {
  if (sh_mysql_load() != 0) return 0;
  char host_buf[256], user_buf[256], pass_buf[256], db_buf[256];
  if (!copy_range(host_buf, sizeof(host_buf), host, host_off, host_len) ||
      !copy_range(user_buf, sizeof(user_buf), user, user_off, user_len) ||
      !copy_range(pass_buf, sizeof(pass_buf), pass, pass_off, pass_len) ||
      !copy_range(db_buf, sizeof(db_buf), db, db_off, db_len)) {
    set_error("connection parameter too long");
    return 0;
  }
  MYSQL *conn = p_mysql_init(0);
  if (!conn) { set_error("mysql_init failed"); return 0; }
  /* Connector/C takes unsigned seconds, converted from milliseconds once
     at the MoonBit boundary. Do not proceed with an unbounded connection
     when a requested option is unavailable. */
  unsigned int connect_s = (unsigned int)connect_seconds;
  unsigned int read_s = (unsigned int)read_seconds;
  unsigned int write_s = (unsigned int)write_seconds;
  if (p_mysql_options(conn, 0 /* MYSQL_OPT_CONNECT_TIMEOUT */, &connect_s) ||
      p_mysql_options(conn, 11 /* MYSQL_OPT_READ_TIMEOUT */, &read_s) ||
      p_mysql_options(conn, 12 /* MYSQL_OPT_WRITE_TIMEOUT */, &write_s)) {
    set_error("cannot set MySQL network timeouts");
    p_mysql_close(conn);
    return 0;
  }
  if (!p_mysql_real_connect(conn, host_buf, user_buf, pass_buf, db_buf,
                            (unsigned int)port, 0, 0)) {
    set_error(p_mysql_error(conn));
    p_mysql_close(conn);
    return 0;
  }
  if (p_mysql_set_character_set(conn, "utf8mb4") != 0) {
    set_error(p_mysql_error(conn));
    p_mysql_close(conn);
    return 0;
  }
  return (int64_t)(intptr_t)conn;
}

void sh_mysql_close(int64_t conn) {
  if (conn) p_mysql_close((MYSQL *)(intptr_t)conn);
}

const char *sh_mysql_conn_error(int64_t conn) {
  if (!conn) return last_error;
  return p_mysql_error((MYSQL *)(intptr_t)conn);
}

/* A client error can be reported as (unsigned long)-1. Validate the
 * untrusted length before adding quotes, indexing or narrowing to Int32.
 * Zero means failure: even an empty string has two delimiters. */
int32_t sh_mysql_quoted_length(int32_t len, uint64_t escaped) {
  if (len < 0 || escaped > (uint64_t)len * 2 ||
      escaped > (uint64_t)(INT32_MAX - 2)) return 0;
  return (int32_t)escaped + 2;
}

/* Quote and escape a byte range into a heap buffer.
 * Returns the address through the int64 return (0 means failure); the length is
 * written to `len_out` (a plain int32 pointer MoonBit passes as a Ref). Using a
 * return value instead of two out-parameters avoids depending on how a MoonBit
 * Ref is laid out in memory. */
int64_t sh_mysql_quote(int64_t conn, uint8_t *data, int32_t off, int32_t len,
                       int32_t *len_out) {
  if (!conn || !len_out) return 0;
  *len_out = 0;
  if (len < 0 || len > INT32_MAX - 2) {
    set_error("invalid MySQL value length");
    return 0;
  }
  /* This also bounds the allocation on 32-bit hosts. */
  size_t cap = (size_t)len * 2 + 3;
  char *buf = (char *)malloc(cap);
  if (!buf) { set_error("out of memory"); return 0; }
  buf[0] = '\'';
  unsigned long n = p_mysql_real_escape_string(
    (MYSQL *)(intptr_t)conn, buf + 1, (const char *)(data + off), (unsigned long)len);
  int32_t quoted = sh_mysql_quoted_length(len, n);
  if (!quoted) {
    const char *error = p_mysql_error((MYSQL *)(intptr_t)conn);
    set_error(error && error[0] ? error : "cannot escape MySQL value");
    free(buf);
    return 0;
  }
  buf[quoted - 1] = '\'';
  buf[quoted] = 0;
  *len_out = quoted;
  return (int64_t)(intptr_t)buf;
}

/* Run a query. Returns 0 on success.
 * For a SELECT, *has_result is 1 and the caller walks it with the row functions.
 * For anything else, *affected and *insert_id are set. */
/* Run a query.
 * Returns the result-set handle for a SELECT (a non-zero pointer), or `affected`
 * negated and decremented for a non-SELECT (so 0 affected is -1 and the result
 * handle is never confused with it). A query error returns INT64_MIN.
 * `insert_id_out` receives the insert id for a non-SELECT. */
#define SH_MYSQL_ERROR INT64_MIN

int64_t sh_mysql_query(int64_t conn, uint8_t *sql, int32_t off, int32_t len,
                       int64_t *insert_id_out) {
  if (!conn) return SH_MYSQL_ERROR;
  if (p_mysql_real_query((MYSQL *)(intptr_t)conn, (const char *)(sql + off),
                         (unsigned long)len) != 0) {
    set_error(p_mysql_error((MYSQL *)(intptr_t)conn));
    return SH_MYSQL_ERROR;
  }
  MYSQL_RES *res = p_mysql_store_result((MYSQL *)(intptr_t)conn);
  if (res) {
    return (int64_t)(intptr_t)res;
  }
  /* A NULL result means "no result set" only when the statement has no
     columns. When field_count is non-zero, store_result failed (out of
     memory, lost connection) and the query must be reported as an error. */
  if (p_mysql_field_count((MYSQL *)(intptr_t)conn) > 0) {
    set_error(p_mysql_error((MYSQL *)(intptr_t)conn));
    return SH_MYSQL_ERROR;
  }
  /* The MoonBit ref is an int64 carrier; preserve every unsigned ID bit. */
  uint64_t insert_id = (uint64_t)p_mysql_insert_id((MYSQL *)(intptr_t)conn);
  memcpy(insert_id_out, &insert_id, sizeof(insert_id));
  /* -1 - affected: a non-SELECT result is always negative, a pointer positive. */
  return -1 - (int64_t)p_mysql_affected_rows((MYSQL *)(intptr_t)conn);
}

/* The first result has already been released. Consume any later row sets
 * without buffering them. Return 0 at end of results, a positive connector
 * error code for a failed advance, or -1 for an incomplete read. */
int sh_mysql_drain_results(int64_t conn) {
  MYSQL *db = (MYSQL *)(intptr_t)conn;
  int status;
  while ((status = p_mysql_next_result(db)) == 0) {
    MYSQL_RES *res = p_mysql_use_result(db);
    if (res) {
      while (p_mysql_fetch_row(res)) { /* discard one row */ }
      unsigned int error = p_mysql_errno(db);
      if (error) set_error(p_mysql_error(db));
      p_mysql_free_result(res);
      if (error) return -1;
    } else if (p_mysql_field_count(db) != 0) {
      set_error(p_mysql_error(db));
      return -1;
    }
  }
  unsigned int error = p_mysql_errno(db);
  /* MariaDB can also return -1 with a diagnostic when reading metadata fails. */
  if (status == -1 && error == 0) return 0;
  const char *message = p_mysql_error(db);
  set_error(message && message[0] ? message : "cannot read next MySQL result");
  return error > 0 && error <= INT32_MAX ? (int)error : -1;
}

int sh_mysql_result_columns(int64_t res) {
  if (!res) return 0;
  return (int)p_mysql_num_fields((MYSQL_RES *)(intptr_t)res);
}

/* Fetch the next row; returns 1 when a row is available, 0 at the end.
 * The column values are written into `out` as (offset, length) pairs packed in
 * `lens`: out[i] is the byte length of column i, and the pointer is returned
 * through `row_ptr` for the caller to read. To keep the ABI simple the caller
 * asks for one column at a time via `sh_mysql_row_value`. */
static MYSQL_ROW current_row = 0;
static unsigned long *current_lengths = 0;

/* Fetch the next row: 1 for a row, 0 at the end, -1 when the connection
 * reported an error. Treating an error as end-of-rows silently truncates a
 * result set. */
int sh_mysql_fetch(int64_t conn, int64_t res) {
  if (!res) return 0;
  current_row = p_mysql_fetch_row((MYSQL_RES *)(intptr_t)res);
  if (!current_row) {
    current_lengths = 0;
    if (conn && p_mysql_errno((MYSQL *)(intptr_t)conn) != 0) {
      set_error(p_mysql_error((MYSQL *)(intptr_t)conn));
      return -1;
    }
    return 0;
  }
  current_lengths = p_mysql_fetch_lengths((MYSQL_RES *)(intptr_t)res);
  return 1;
}

/* Return the column's byte length, or -1 for SQL NULL.
 *
 * `mysql_fetch_lengths` reports 0 for NULL, which is indistinguishable from an
 * empty string; only `current_row[col] == NULL` marks NULL, so the check has
 * to happen here. */
int sh_mysql_value_length(int32_t col) {
  if (!current_row || !current_lengths) return -1;
  if (!current_row[col]) return -1;
  return (int)current_lengths[col];
}

/* Copy column `col` of the current row into `dst`; returns bytes copied. */
int sh_mysql_value(int32_t col, uint8_t *dst, int32_t len) {
  if (!current_row || !current_lengths) return 0;
  char *value = current_row[col];
  if (!value) return 0;
  unsigned long n = current_lengths[col];
  if ((int32_t)n > len) n = (unsigned long)len;
  memcpy(dst, value, (size_t)n);
  return (int32_t)n;
}

void sh_mysql_result_free(int64_t res) {
  if (res) p_mysql_free_result((MYSQL_RES *)(intptr_t)res);
}

/* Copy `len` bytes from a raw address into a MoonBit Bytes buffer.
 * Used by the MoonBit side to take ownership of a heap string the C side
 * allocated (a quoted value). */
#ifdef MOONBIT_NATIVE_NO_SYS_HEADER
#else
#endif
void sh_mysql_copy(int64_t src, uint8_t *dst, int32_t len) {
  memcpy(dst, (const void *)(intptr_t)src, (size_t)len);
}

/* Release a buffer allocated by `sh_mysql_quote`. Named rather than mapped to
 * libc `free`: a MoonBit extern declaring `free` clashes with <stdlib.h>'s
 * prototype in the generated C. */
void sh_mysql_free(int64_t ptr) {
  free((void *)(intptr_t)ptr);
}

#ifdef SHANHAI_MARIADB_PREPARED_FIXTURE
#include "experimental/prepared_fixture.inc"
#endif
