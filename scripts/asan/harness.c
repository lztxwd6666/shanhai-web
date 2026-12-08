/*
 * AddressSanitizer harness for the hand-written C adapters.
 *
 * The MoonBit runtime cannot easily be built with -fsanitize, but the adapters
 * are ordinary C with a flat extern "C" ABI (sh_* symbols). Linking them into a
 * small C driver under ASAN exercises the memory-unsafe boundary (dlopen'd
 * SQLite) the way the framework does, without the runtime.
 *
 * Build (see scripts/asan/run.sh):
 *   gcc -fsanitize=address -fno-omit-frame-pointer -g harness.c \
 *       <libdb.a> -ldl -lpthread -o /tmp/asan_harness
 *   /tmp/asan_harness
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

extern int64_t sh_db_available(void);
extern const char *sh_db_last_error(void);
extern int64_t sh_db_open(uint8_t *path, int32_t off, int32_t len, int32_t busy_ms);
extern void sh_db_close(int64_t db);
extern int32_t sh_db_exec(int64_t db, uint8_t *sql, int32_t off, int32_t len);
extern int64_t sh_db_prepare(int64_t db, uint8_t *sql, int32_t off, int32_t len);
extern void sh_db_finalize(int64_t stmt);
extern int32_t sh_db_step(int64_t stmt);
extern int32_t sh_db_column_count(int64_t stmt);
extern int64_t sh_db_column_int64(int64_t stmt, int32_t i);
extern void sh_db_reset(int64_t stmt);

#define OK(cond, msg)                                                          \
  do {                                                                         \
    if (!(cond)) {                                                             \
      fprintf(stderr, "FAIL: %s (line %d)\n", msg, __LINE__);                  \
      return 1;                                                                \
    }                                                                          \
  } while (0)

int main(void) {
  OK(sh_db_available() == 1, "sqlite should be available");

  int64_t db = sh_db_open((uint8_t *)":memory:", 0, 8, 1000);
  OK(db != 0, "open :memory:");

  const char *ddl =
      "CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT);"
      "INSERT INTO t(v) VALUES ('a'),('b');";
  OK(sh_db_exec(db, (uint8_t *)ddl, 0, (int32_t)strlen(ddl)) == 0, "create+insert");

  /* A long SQL statement exercises the adapter's buffer growth paths. */
  char big[8192];
  size_t p = (size_t)snprintf(big, sizeof big, "SELECT ");
  for (int i = 0; i < 500; i++) {
    p += (size_t)snprintf(big + p, sizeof big - p, "%s%d", i ? "+" : "", i);
  }
  snprintf(big + p, sizeof big - p, ";");
  int64_t stmt = sh_db_prepare(db, (uint8_t *)big, 0, (int32_t)strlen(big));
  OK(stmt != 0, "prepare long select");
  OK(sh_db_step(stmt) >= 0, "step long select");
  OK(sh_db_column_count(stmt) == 1, "one column");
  sh_db_finalize(stmt);

  /* Reset-then-reuse is a path that used to trip SQLITE_MISUSE. */
  int64_t s2 = sh_db_prepare(db, (uint8_t *)"SELECT v FROM t;", 0, 15);
  OK(s2 != 0, "prepare select");
  OK(sh_db_step(s2) == 100, "first row");
  sh_db_reset(s2);
  OK(sh_db_step(s2) == 100, "row after reset");
  sh_db_finalize(s2);

  /* Malformed SQL must report an error, not crash. */
  const char *bad = "SELECT * FROM no_such_table;";
  int64_t s3 = sh_db_prepare(db, (uint8_t *)bad, 0, (int32_t)strlen(bad));
  if (s3 != 0) {
    (void)sh_db_step(s3);
    sh_db_finalize(s3);
  }

  sh_db_close(db);
  printf("ASAN harness: OK\n");
  return 0;
}
