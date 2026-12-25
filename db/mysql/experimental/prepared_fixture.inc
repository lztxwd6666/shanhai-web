/* Build-gated fixture only; definitions come from the matched Connector/C headers. */
#include <limits.h>
#include <sys/stat.h>

#define FIXTURE_SYMBOLS(X) \
  X(mysql_stmt_affected_rows) \
  X(mysql_stmt_bind_param) \
  X(mysql_stmt_bind_result) \
  X(mysql_stmt_close) \
  X(mysql_stmt_execute) \
  X(mysql_stmt_fetch) \
  X(mysql_stmt_field_count) \
  X(mysql_thread_id) \
  X(mysql_stmt_init) \
  X(mysql_stmt_next_result) \
  X(mysql_stmt_param_count) \
  X(mysql_stmt_prepare) \
  X(mysql_get_client_version)

struct fixture_api {
#define MEMBER(sym) __typeof__(&sym) sym;
  FIXTURE_SYMBOLS(MEMBER)
#undef MEMBER
};

static int fixture_same_image(const void *address, const struct stat *expected) {
  Dl_info info;
  struct stat actual;
  return address && dladdr(address, &info) &&
         stat(info.dli_fname, &actual) == 0 &&
         actual.st_dev == expected->st_dev && actual.st_ino == expected->st_ino;
}

static int fixture_load(struct fixture_api *api, const char *expected_path) {
  struct stat expected;
  if (!expected_path || expected_path[0] != '/' ||
      stat(expected_path, &expected) != 0 || sh_mysql_load() != 0 ||
      !fixture_same_image(p_mysql_init, &expected) ||
      !fixture_same_image(p_mysql_real_connect, &expected) ||
      !fixture_same_image(p_mysql_close, &expected) ||
      !fixture_same_image(p_mysql_options, &expected) ||
      !fixture_same_image(p_mysql_real_query, &expected) ||
      !fixture_same_image(p_mysql_set_character_set, &expected)) return 0;
#define RESOLVE(sym) do { \
    void *entry = dlsym(lib, #sym); \
    if (!fixture_same_image(entry, &expected)) return 0; \
    api->sym = (__typeof__(api->sym))entry; \
  } while (0);
  FIXTURE_SYMBOLS(RESOLVE)
#undef RESOLVE
  return api->mysql_get_client_version() == MARIADB_PACKAGE_VERSION_ID;
}

int sh_mysql_prepared_fixture_provider(const char *expected_path) {
  struct fixture_api api;
  return fixture_load(&api, expected_path);
}

static int write_one(MYSQL *conn, const struct fixture_api *api,
    long long key, uint8_t *text, unsigned long text_len,
    uint8_t *blob, unsigned long blob_len) {
    static const char sql[] = "INSERT INTO shanhai_bind_fixture VALUES (?, ?, ?, ?)";
    MYSQL_STMT *stmt = api->mysql_stmt_init(conn);
    if (!stmt) return 0;
    MYSQL_BIND p[4] = {0};
    p[0].buffer_type = MYSQL_TYPE_LONGLONG;
    p[0].buffer = &key;
    p[1].buffer_type = MYSQL_TYPE_NULL;
    p[2].buffer_type = MYSQL_TYPE_STRING;
    p[2].buffer = text;
    p[2].length = &text_len;
    p[3].buffer_type = MYSQL_TYPE_BLOB;
    p[3].buffer = blob;
    p[2].buffer_length = text_len;
    p[3].buffer_length = blob_len;
    p[3].length = &blob_len;
    int ok = api->mysql_stmt_prepare(stmt, sql, sizeof sql - 1) == 0 &&
             api->mysql_stmt_param_count(stmt) == 4 &&
             api->mysql_stmt_bind_param(stmt, p) == 0 &&
             api->mysql_stmt_execute(stmt) == 0 &&
             api->mysql_stmt_field_count(stmt) == 0 &&
             api->mysql_stmt_affected_rows(stmt) == 1 &&
             api->mysql_stmt_next_result(stmt) == -1;
    if (api->mysql_stmt_close(stmt) != 0) ok = 0;
    return ok;
}

static int read_one(MYSQL *conn, const struct fixture_api *api,
    long long key, const uint8_t *text, unsigned long text_len,
    const uint8_t *expected, unsigned long blob_len) {
    static const char sql[] =
        "SELECT id, absent, empty_text, payload FROM shanhai_bind_fixture WHERE id = ?";
    MYSQL_STMT *stmt = api->mysql_stmt_init(conn);
    if (!stmt) return 0;
    long long id = 0;
    unsigned char absent[8], returned_text[32], blob[32];
    my_bool nulls[4] = {0}, errors[4] = {0};
    unsigned long widths[4] = {0};
    MYSQL_BIND p[1] = {0}, r[4] = {0};
    p[0].buffer_type = MYSQL_TYPE_LONGLONG;
    p[0].buffer = &key;
    r[0].buffer_type = MYSQL_TYPE_LONGLONG;
    r[0].buffer = &id;
    r[1].buffer_type = r[2].buffer_type = MYSQL_TYPE_STRING;
    r[1].buffer = absent;
    r[2].buffer = returned_text;
    r[1].buffer_length = sizeof absent;
    r[2].buffer_length = sizeof returned_text;
    r[3].buffer_type = MYSQL_TYPE_BLOB;
    r[3].buffer = blob;
    r[3].buffer_length = sizeof blob;
    for (unsigned i = 0; i < 4; i++) {
        r[i].is_null = &nulls[i];
        r[i].error = &errors[i];
        r[i].length = &widths[i];
    }
    int ok = api->mysql_stmt_prepare(stmt, sql, sizeof sql - 1) == 0 &&
             api->mysql_stmt_param_count(stmt) == 1 &&
             api->mysql_stmt_bind_param(stmt, p) == 0 &&
             api->mysql_stmt_execute(stmt) == 0 &&
             api->mysql_stmt_field_count(stmt) == 4 &&
             api->mysql_stmt_bind_result(stmt, r) == 0 &&
             api->mysql_stmt_fetch(stmt) == 0 &&
             id == key && !nulls[0] && nulls[1] && !nulls[2] && !nulls[3] &&
             !errors[0] && !errors[1] && !errors[2] && !errors[3] &&
             widths[2] == text_len && widths[3] == blob_len &&
             memcmp(returned_text, text, text_len) == 0 &&
             memcmp(blob, expected, blob_len) == 0 &&
             api->mysql_stmt_fetch(stmt) == MYSQL_NO_DATA &&
             api->mysql_stmt_next_result(stmt) == -1;
    if (api->mysql_stmt_close(stmt) != 0) ok = 0;
    return ok;
}

/* Socket-only, one independently owned session per invocation. Root creates
 * the durable table in the disposable instance before invoking the test. */
int64_t sh_mysql_prepared_fixture_session(int32_t writing,
    uint8_t *socket_bytes, int32_t socket_len,
    uint8_t *provider_bytes, int32_t provider_len,
    int64_t low_key, int64_t high_key, uint8_t *text, int32_t text_len,
    uint8_t *first, int32_t first_len, uint8_t *second, int32_t second_len) {
  char socket_path[108], provider_path[4096];
  struct stat socket_stat;
  struct fixture_api api;
  if ((writing != 0 && writing != 1) ||
      !copy_range(socket_path, sizeof socket_path, socket_bytes, 0, socket_len) ||
      !copy_range(provider_path, sizeof provider_path, provider_bytes, 0, provider_len) ||
      (size_t)socket_len != strlen(socket_path) ||
      (size_t)provider_len != strlen(provider_path) ||
      socket_path[0] != '/' || lstat(socket_path, &socket_stat) != 0 ||
      !S_ISSOCK(socket_stat.st_mode) || text_len < 0 || text_len > 32 ||
      first_len < 0 || first_len > 32 || second_len < 0 || second_len > 32 ||
      !fixture_load(&api, provider_path)) return 0;
  MYSQL *conn = p_mysql_init(NULL);
  if (!conn) return 0;
  unsigned int protocol = MYSQL_PROTOCOL_SOCKET, timeout = 5;
  int ok = !p_mysql_options(conn, MYSQL_OPT_PROTOCOL, &protocol) &&
      !p_mysql_options(conn, MYSQL_OPT_CONNECT_TIMEOUT, &timeout) &&
      !p_mysql_options(conn, MYSQL_OPT_READ_TIMEOUT, &timeout) &&
      !p_mysql_options(conn, MYSQL_OPT_WRITE_TIMEOUT, &timeout) &&
      p_mysql_real_connect(conn, "localhost", "shanhai_fixture", "",
                           "shanhai_fixture", 0, socket_path, 0) &&
      !p_mysql_set_character_set(conn, "utf8mb4");
  unsigned long id = ok ? api.mysql_thread_id(conn) : 0;
  static const char write_tx[] = "START TRANSACTION";
  static const char read_tx[] = "START TRANSACTION READ ONLY";
  if (ok && writing) {
    ok = !p_mysql_real_query(conn, write_tx, sizeof write_tx - 1) &&
        write_one(conn, &api, low_key, text, 0, first, (unsigned long)first_len) &&
        write_one(conn, &api, high_key, text, (unsigned long)text_len, second, (unsigned long)second_len);
  } else if (ok) {
    ok = !p_mysql_real_query(conn, read_tx, sizeof read_tx - 1) &&
        read_one(conn, &api, low_key, text, 0, first, (unsigned long)first_len) &&
        read_one(conn, &api, high_key, text, (unsigned long)text_len, second, (unsigned long)second_len);
  }
  if (ok) ok = !p_mysql_real_query(conn, "COMMIT", 6);
  /* Closing an uncommitted fixture transaction rolls it back. Never retry. */
  p_mysql_close(conn);
  return ok && id <= INT64_MAX ? (int64_t)id : 0;
}
