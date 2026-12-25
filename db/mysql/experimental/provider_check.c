#include <stdio.h>

int sh_mysql_prepared_fixture_provider(const char *expected_path);

int main(int argc, char **argv) {
  if (argc != 2 || argv[1][0] != '/') return 2;
  if (!sh_mysql_prepared_fixture_provider(argv[1])) {
    fputs("selected provider is not the expected Connector/C image\n", stderr);
    return 1;
  }
  return 0;
}
