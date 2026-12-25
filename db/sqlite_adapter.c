/*
 * Shanhai's SQLite driver.
 *
 * libsqlite3 is resolved with dlopen at first use: no headers at build time and
 * no -lsqlite3 at link time. All handles cross the ABI as int64_t because
 * MoonBit's `Int` is 32-bit and truncating a pointer corrupts it.
 *
 * The cursor is exposed step-by-step (`step` -> `column_*`) instead of as a
 * materialized result, so large results can be streamed and so the caller owns
 * the lifetime of every string and blob it copies.
 *
 * Copyright 2026 Shanhai contributors. Apache-2.0.
 */

#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <dlfcn.h>
#include <stdlib.h>

typedef struct sqlite3 sqlite3;
typedef struct sqlite3_stmt sqlite3_stmt;

#define SQLITE_OK 0
#define SQLITE_ROW 100
#define SQLITE_DONE 101

#define SQLITE_OPEN_READONLY 0x00000001
#define SQLITE_OPEN_READWRITE 0x00000002
#define SQLITE_OPEN_CREATE 0x00000004

#define SQLITE_INTEGER 1
#define SQLITE_FLOAT 2
#define SQLITE_TEXT 3
#define SQLITE_BLOB 4
#define SQLITE_NULL 5

/* Destructor marker: let SQLite copy the bytes instead of keeping our pointer. */
#define SH_TRANSIENT ((void (*)(void *)) - 1)

static void *lib = 0;
static int load_state = -1;
static char last_error[512];

static int (*p_open_v2)(const char *, sqlite3 **, int, const char *);
static int (*p_close)(sqlite3 *);
static const char *(*p_errmsg)(sqlite3 *);
static const char *(*p_db_filename)(sqlite3 *, const char *);
static int (*p_db_readonly)(sqlite3 *, const char *);
static int (*p_get_autocommit)(sqlite3 *);
static int (*p_busy_timeout)(sqlite3 *, int);
static int (*p_prepare_v2)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **);
static int (*p_step)(sqlite3_stmt *);
static int (*p_finalize)(sqlite3_stmt *);
static int (*p_reset)(sqlite3_stmt *);
static int (*p_clear_bindings)(sqlite3_stmt *);
static int (*p_bind_parameter_count)(sqlite3_stmt *);
static int (*p_bind_null)(sqlite3_stmt *, int);
static int (*p_bind_int64)(sqlite3_stmt *, int, int64_t);
static int (*p_bind_double)(sqlite3_stmt *, int, double);
static int (*p_bind_text)(sqlite3_stmt *, int, const char *, int, void (*)(void *));
static int (*p_bind_blob)(sqlite3_stmt *, int, const void *, int, void (*)(void *));
static int (*p_column_count)(sqlite3_stmt *);
static const char *(*p_column_name)(sqlite3_stmt *, int);
static int (*p_column_type)(sqlite3_stmt *, int);
static int64_t (*p_column_int64)(sqlite3_stmt *, int);
static double (*p_column_double)(sqlite3_stmt *, int);
static const unsigned char *(*p_column_text)(sqlite3_stmt *, int);
static int (*p_column_bytes)(sqlite3_stmt *, int);
static const void *(*p_column_blob)(sqlite3_stmt *, int);
static int (*p_changes)(sqlite3 *);
static int64_t (*p_last_insert_rowid)(sqlite3 *);
typedef int (*exec_callback)(void *, int, char **, char **);
static int (*p_exec)(sqlite3 *, const char *, exec_callback, void *, char **);
static sqlite3 *(*p_db_handle)(sqlite3_stmt *);
static int (*p_close_v2)(sqlite3 *);
static int (*p_extended_result_codes)(sqlite3 *, int);

static void set_error(const char *fallback) {
  size_t n = strlen(fallback);
  if (n > sizeof(last_error) - 1) n = sizeof(last_error) - 1;
  memcpy(last_error, fallback, n);
  last_error[n] = 0;
}

/* `field` is the `p_*` suffix; `sym` is the real C symbol name. */
#define LOAD(field, sym)                                                  \
  do {                                                                    \
    p_##field = dlsym(lib, sym);                                          \
    if (!p_##field) {                                                     \
      load_state = 2;                                                     \
      set_error("missing " sym);                                          \
      return 2;                                                           \
    }                                                                     \
  } while (0)

int sh_db_load(void) {
  if (load_state >= 0) return load_state;
  /* Linux candidates first, unchanged; then macOS. The system SQLite lives in
     the dyld shared cache, so both the bare name and the absolute path
     resolve there. */
  static const char *const candidates[] = {
    "libsqlite3.so.0",
    "libsqlite3.so",
    "libsqlite3.dylib",
    "/usr/lib/libsqlite3.dylib",
  };
  for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
    lib = dlopen(candidates[i], RTLD_LAZY | RTLD_GLOBAL);
    if (lib) break;
  }
  if (!lib) { load_state = 1; return 1; }
  LOAD(open_v2, "sqlite3_open_v2");
  LOAD(close, "sqlite3_close");
  LOAD(errmsg, "sqlite3_errmsg");
  LOAD(db_filename, "sqlite3_db_filename");
  LOAD(db_readonly, "sqlite3_db_readonly");
  LOAD(get_autocommit, "sqlite3_get_autocommit");
  LOAD(busy_timeout, "sqlite3_busy_timeout");
  LOAD(prepare_v2, "sqlite3_prepare_v2");
  LOAD(step, "sqlite3_step");
  LOAD(finalize, "sqlite3_finalize");
  LOAD(reset, "sqlite3_reset");
  LOAD(clear_bindings, "sqlite3_clear_bindings");
  LOAD(bind_parameter_count, "sqlite3_bind_parameter_count");
  LOAD(bind_null, "sqlite3_bind_null");
  LOAD(bind_int64, "sqlite3_bind_int64");
  LOAD(bind_double, "sqlite3_bind_double");
  LOAD(bind_text, "sqlite3_bind_text");
  LOAD(bind_blob, "sqlite3_bind_blob");
  LOAD(column_count, "sqlite3_column_count");
  LOAD(column_name, "sqlite3_column_name");
  LOAD(column_type, "sqlite3_column_type");
  LOAD(column_int64, "sqlite3_column_int64");
  LOAD(column_double, "sqlite3_column_double");
  LOAD(column_text, "sqlite3_column_text");
  LOAD(column_bytes, "sqlite3_column_bytes");
  LOAD(column_blob, "sqlite3_column_blob");
  LOAD(changes, "sqlite3_changes");
  LOAD(last_insert_rowid, "sqlite3_last_insert_rowid");
  LOAD(exec, "sqlite3_exec");
  LOAD(db_handle, "sqlite3_db_handle");
  LOAD(close_v2, "sqlite3_close_v2");
  LOAD(extended_result_codes, "sqlite3_extended_result_codes");
  load_state = 0;
  return 0;
}

int sh_db_available(void) { return sh_db_load() == 0; }

int sh_db_last_error(uint8_t *buf, int32_t len) {
  size_t n = strlen(last_error);
  if ((int32_t)n > len - 1) n = (size_t)(len - 1);
  if (len > 0) { memcpy(buf, last_error, n); buf[n] = 0; }
  return (int32_t)n;
}

/* Copy a byte range into a NUL-terminated buffer (paths, SQL text). */
static int copy_range(char *dst, size_t cap, uint8_t *src, int32_t off, int32_t len) {
  if (len < 0 || (size_t)len >= cap) return 0;
  memcpy(dst, src + off, (size_t)len);
  dst[len] = 0;
  return 1;
}

/* ---- Connection ---------------------------------------------------------- */

static void init_error(const char *setting, const char *detail) {
  snprintf(last_error, sizeof(last_error), "%s: %s", setting, detail);
}

struct pragma_expectation {
  const char *wanted;
  int matched;
};

static int match_pragma(void *arg, int columns, char **values, char **names) {
  struct pragma_expectation *expected = arg;
  (void)names;
  expected->matched = columns == 1 && values[0] &&
                      strcmp(values[0], expected->wanted) == 0;
  return 0;
}

/* Some PRAGMAs can return SQLITE_OK without changing a setting. For those
   with a scalar result, check the requested value as well as the return code. */
static int init_pragma(sqlite3 *db, const char *sql, const char *setting,
                       const char *wanted) {
  struct pragma_expectation expected = { wanted, 0 };
  int rc = p_exec(db, sql, wanted ? match_pragma : 0, &expected, 0);
  if (rc != SQLITE_OK) {
    init_error(setting, p_errmsg(db));
    return 0;
  }
  if (wanted && !expected.matched) {
    init_error(setting, "requested setting not applied");
    return 0;
  }
  return 1;
}

static int init_writable(sqlite3 *db) {
  /* Ask SQLite whether main has a persistent filename. In-memory (including
     URI memory) and temporary databases cannot use WAL; their native modes
     remain valid. A named database must actually enter WAL before lending it. */
  const char *filename = p_db_filename(db, "main");
  if (!filename) {
    set_error("SQLite initialization could not identify the main database");
    return 0;
  }
  const char *wal = filename[0] ? "wal" : 0;
  return init_pragma(db, "PRAGMA foreign_keys=ON", "SQLite foreign key initialization", 0) &&
         init_pragma(db, "PRAGMA foreign_keys", "SQLite foreign key initialization", "1") &&
         init_pragma(db, "PRAGMA main.journal_mode=WAL", "SQLite WAL initialization", wal) &&
         init_pragma(db, "PRAGMA synchronous=NORMAL", "SQLite synchronous initialization", 0) &&
         init_pragma(db, "PRAGMA synchronous", "SQLite synchronous initialization", "1");
}

int64_t sh_db_open_mode(uint8_t *path, int32_t off, int32_t len, int32_t busy_ms, int32_t read_only) {
  if (sh_db_load() != 0) return 0;
  char buf[4096];
  if (!copy_range(buf, sizeof(buf), path, off, len)) {
    set_error("database path too long");
    return 0;
  }
  sqlite3 *db = 0;
  int flags = read_only ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE);
  int rc = p_open_v2(buf, &db, flags, 0);
  if (rc != SQLITE_OK) {
    if (db) { set_error(p_errmsg(db)); p_close(db); }
    else set_error("sqlite3_open_v2 failed");
    return 0;
  }
  /* sqlite3_open_v2 can succeed in read-only fallback mode even with
     READWRITE|CREATE requested. Never lend that as a writable connection. */
  if (!read_only) {
    int actual = p_db_readonly(db, "main");
    if (actual != 0) {
      set_error(actual == 1 ? "SQLite main database is read-only"
                            : "SQLite could not verify writable main database");
      p_close(db);
      return 0;
    }
  }
  if (busy_ms > 0 && p_busy_timeout(db, busy_ms) != SQLITE_OK) {
    init_error("SQLite busy timeout initialization", p_errmsg(db));
    p_close(db);
    return 0;
  }
  if (p_extended_result_codes) p_extended_result_codes(db, 1);
  if (!read_only && !init_writable(db)) {
    p_close(db);
    return 0;
  }
  return (int64_t)(intptr_t)db;
}

int64_t sh_db_open(uint8_t *path, int32_t off, int32_t len, int32_t busy_ms) {
  return sh_db_open_mode(path, off, len, busy_ms, 0);
}

void sh_db_close(int64_t db) {
  if (!db) return;
  if (p_close_v2) {
    p_close_v2((sqlite3 *)(intptr_t)db);
  } else {
    p_close((sqlite3 *)(intptr_t)db);
  }
}

const char *sh_db_errmsg(int64_t db) {
  if (!db) return last_error;
  return p_errmsg((sqlite3 *)(intptr_t)db);
}

int sh_db_autocommit(int64_t db) {
  return db && p_get_autocommit((sqlite3 *)(intptr_t)db);
}

int sh_db_busy_timeout(int64_t db, int32_t ms) {
  if (!db) return 1;
  return p_busy_timeout((sqlite3 *)(intptr_t)db, ms) == SQLITE_OK ? 0 : 1;
}

#define SH_EXEC_MAX (16 * 1024 * 1024)

int sh_db_exec(int64_t db, uint8_t *sql, int32_t off, int32_t len) {
  if (!db) return 1;
  if (len < 0 || len >= SH_EXEC_MAX) {
    set_error("sql too long for exec");
    return 1;
  }
  /* sqlite3_exec accepts NUL-terminated SQL. Refuse the whole input
     rather than executing and recording only an unnoticed prefix. */
  if (memchr(sql + off, 0, (size_t)len)) {
    set_error("SQL contains a NUL byte");
    return 1;
  }
  /* Heap-allocate: a migration's SQL is not bounded by any stack-friendly
     size, and the old 8 KiB buffer silently rejected larger scripts. */
  char *buf = (char *)malloc((size_t)len + 1);
  if (!buf) { set_error("out of memory"); return 1; }
  memcpy(buf, sql + off, (size_t)len);
  buf[len] = 0;
  /* Use the connection's message. Requesting a separate copy from exec
     would require releasing it with sqlite3_free on every failure. */
  int rc = p_exec((sqlite3 *)(intptr_t)db, buf, 0, 0, 0);
  free(buf);
  if (rc != SQLITE_OK) {
    set_error(p_errmsg((sqlite3 *)(intptr_t)db));
    return 1;
  }
  return 0;
}

int64_t sh_db_changes(int64_t db) {
  if (!db) return 0;
  return (int64_t)p_changes((sqlite3 *)(intptr_t)db);
}

int64_t sh_db_last_insert_rowid(int64_t db) {
  if (!db) return 0;
  return p_last_insert_rowid((sqlite3 *)(intptr_t)db);
}

/* ---- Statements ---------------------------------------------------------- */

/* Classify only SQLite's uncompiled tail. There is no SQL token parsing
 * and no second prepare call: some PRAGMAs execute during preparation. */
static int prepare_tail_is_trivia(const char *p, const char *end) {
  while (p < end) {
    if (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r' ||
        *p == '\f' || *p == ';') {
      ++p;
    } else if (end - p >= 2 && p[0] == '-' && p[1] == '-') {
      p += 2;
      while (p < end && *p != '\n') ++p;
    } else if (end - p >= 2 && p[0] == '/' && p[1] == '*') {
      p += 2;
      while (end - p >= 2 && !(p[0] == '*' && p[1] == '/')) ++p;
      if (end - p < 2) return 0;
      p += 2;
    } else {
      return 0;
    }
  }
  return 1;
}

static int64_t prepare_stmt(int64_t db, uint8_t *sql, int32_t off,
                            int32_t len, int check_tail) {
  if (!db) return 0;
  /* SQL text may be long; heap-allocate a NUL-terminated copy. */
  char *buf = (char *)malloc((size_t)len + 1);
  if (!buf) { set_error("out of memory"); return 0; }
  memcpy(buf, sql + off, (size_t)len);
  buf[len] = 0;
  if (memchr(buf, 0, (size_t)len)) {
    free(buf);
    set_error("SQL contains a NUL byte");
    return 0;
  }
  sqlite3_stmt *stmt = 0;
  const char *tail = 0;
  int rc = p_prepare_v2((sqlite3 *)(intptr_t)db, buf, -1, &stmt,
                        check_tail ? &tail : 0);
  int invalid_tail = check_tail && rc == SQLITE_OK && stmt &&
                     (!tail || !prepare_tail_is_trivia(tail, buf + len));
  free(buf);
  if (rc != SQLITE_OK) {
    set_error(p_errmsg((sqlite3 *)(intptr_t)db));
    if (stmt) p_finalize(stmt);
    return 0;
  }
  /* SQLite succeeds with no statement for input containing only trivia. */
  if (!stmt) {
    set_error("SQL contains no statement");
    return 0;
  }
  if (invalid_tail) {
    p_finalize(stmt);
    set_error("SQL contains an additional statement or nontrivial tail");
    return 0;
  }
  return (int64_t)(intptr_t)stmt;
}

int64_t sh_db_prepare(int64_t db, uint8_t *sql, int32_t off, int32_t len) {
  return prepare_stmt(db, sql, off, len, 0);
}

int64_t sh_db_prepare_one(int64_t db, uint8_t *sql, int32_t off, int32_t len) {
  return prepare_stmt(db, sql, off, len, 1);
}

void sh_db_finalize(int64_t stmt) {
  if (stmt) p_finalize((sqlite3_stmt *)(intptr_t)stmt);
}

int sh_db_reset(int64_t stmt) {
  if (!stmt) return 1;
  sqlite3_stmt *s = (sqlite3_stmt *)(intptr_t)stmt;
  p_clear_bindings(s);
  if (p_reset(s) == SQLITE_OK) return 0;
  /* An implicit commit can fail at reset even when stepping returned a
     RETURNING row. Capture the diagnostic from this statement's database. */
  sqlite3 *db = p_db_handle(s);
  set_error(db ? p_errmsg(db) : "statement reset failed");
  return 1;
}

int sh_db_bind_count(int64_t stmt) {
  if (!stmt) return 0;
  return p_bind_parameter_count((sqlite3_stmt *)(intptr_t)stmt);
}

/* Read a failed bind's diagnostic before another statement replaces it. */
static int bind_result(int64_t stmt, int rc) {
  if (rc == SQLITE_OK) return 0;
  sqlite3 *db = p_db_handle((sqlite3_stmt *)(intptr_t)stmt);
  set_error(db ? p_errmsg(db) : "statement bind failed");
  return 1;
}

int sh_db_bind_null(int64_t stmt, int32_t idx) {
  if (!stmt) return 1;
  return bind_result(stmt, p_bind_null((sqlite3_stmt *)(intptr_t)stmt, idx));
}

int sh_db_bind_int(int64_t stmt, int32_t idx, int64_t v) {
  if (!stmt) return 1;
  return bind_result(stmt, p_bind_int64((sqlite3_stmt *)(intptr_t)stmt, idx, v));
}

int sh_db_bind_double(int64_t stmt, int32_t idx, double v) {
  if (!stmt) return 1;
  return bind_result(stmt, p_bind_double((sqlite3_stmt *)(intptr_t)stmt, idx, v));
}

int sh_db_bind_text(int64_t stmt, int32_t idx, uint8_t *text, int32_t off, int32_t len) {
  if (!stmt) return 1;
  return bind_result(stmt, p_bind_text((sqlite3_stmt *)(intptr_t)stmt, idx,
                     (const char *)(text + off), len, SH_TRANSIENT));
}

int sh_db_bind_blob(int64_t stmt, int32_t idx, uint8_t *data, int32_t off, int32_t len) {
  if (!stmt) return 1;
  return bind_result(stmt, p_bind_blob((sqlite3_stmt *)(intptr_t)stmt, idx,
                     (const void *)(data + off), len, SH_TRANSIENT));
}

/* Returns SQLITE_ROW (100), SQLITE_DONE (101), or another code (error). */
int sh_db_step(int64_t stmt) {
  if (!stmt) return -1;
  sqlite3_stmt *s = (sqlite3_stmt *)(intptr_t)stmt;
  int rc = p_step(s);
  /* A step error is the one place SQLite reports constraint and lock
     failures; record it against the statement's own connection instead of
     leaving a stale global message for the caller to read. */
  if (rc != SQLITE_ROW && rc != SQLITE_DONE) {
    sqlite3 *db = p_db_handle ? p_db_handle(s) : 0;
    if (db) set_error(p_errmsg(db));
  }
  return rc;
}

int sh_db_column_count(int64_t stmt) {
  if (!stmt) return 0;
  return p_column_count((sqlite3_stmt *)(intptr_t)stmt);
}

/* Return the full name length so the caller can size its buffer, and copy at
 * most `len` bytes. Clamping the return value to `len` would make the
 * size-probe pass see zero and truncate every name. */
int sh_db_column_name(int64_t stmt, int32_t i, uint8_t *buf, int32_t len) {
  if (!stmt) return 0;
  const char *name = p_column_name((sqlite3_stmt *)(intptr_t)stmt, i);
  if (!name) name = "";
  size_t n = strlen(name);
  size_t copy = (int32_t)n > len ? (size_t)len : n;
  if (len > 0 && copy > 0) memcpy(buf, name, copy);
  return (int32_t)n;
}

int sh_db_column_type(int64_t stmt, int32_t i) {
  if (!stmt) return SQLITE_NULL;
  return p_column_type((sqlite3_stmt *)(intptr_t)stmt, i);
}

int64_t sh_db_column_int(int64_t stmt, int32_t i) {
  if (!stmt) return 0;
  return p_column_int64((sqlite3_stmt *)(intptr_t)stmt, i);
}

double sh_db_column_double(int64_t stmt, int32_t i) {
  if (!stmt) return 0.0;
  return p_column_double((sqlite3_stmt *)(intptr_t)stmt, i);
}

/* Length in bytes of the i-th column's text or blob. */
int sh_db_column_bytes(int64_t stmt, int32_t i) {
  if (!stmt) return 0;
  return p_column_bytes((sqlite3_stmt *)(intptr_t)stmt, i);
}

/* Copy the i-th column's text into `buf`; returns bytes copied. */
int sh_db_column_text(int64_t stmt, int32_t i, uint8_t *buf, int32_t len) {
  if (!stmt || len <= 0) return 0;
  const unsigned char *text = p_column_text((sqlite3_stmt *)(intptr_t)stmt, i);
  int n = p_column_bytes((sqlite3_stmt *)(intptr_t)stmt, i);
  if (!text) return 0;
  if (n > len) n = len;
  memcpy(buf, text, (size_t)n);
  return n;
}

/* Copy the i-th column's blob into `buf`; returns bytes copied. */
int sh_db_column_blob(int64_t stmt, int32_t i, uint8_t *buf, int32_t len) {
  if (!stmt || len <= 0) return 0;
  const void *blob = p_column_blob((sqlite3_stmt *)(intptr_t)stmt, i);
  int n = p_column_bytes((sqlite3_stmt *)(intptr_t)stmt, i);
  if (!blob) return 0;
  if (n > len) n = len;
  memcpy(buf, blob, (size_t)n);
  return n;
}
