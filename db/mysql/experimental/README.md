# Isolated dual-session adapter check

This branch-only Linux amd64 check is not a new public MySQL API. It tests
the held MoonBit/Connector-C adapter against signed Noble MariaDB
`1:10.11.14-0ubuntu0.24.04.1` development, runtime, and server packages.
The header-gated functions are absent in a normal package build. The C
loader checks the resolved provider and its version; this does not establish
compatibility with other providers, releases, or Oracle MySQL.

The sole push-triggered job builds a container; its run has networking
disabled. The account that generates the private test file also discovers,
compiles and runs it. It first checks the exact provider, both test names,
and the no-connect control. Only then does the job create a disposable
Unix-socket-only server, a plain InnoDB table and a fixture user with
INSERT and SELECT on that table. Never point the fixture at a running
database outside the job.

One new adapter session binds and inserts the signed BIGINT extremes,
NULL, empty and UTF-8 text and distinct binary payloads, commits and
closes. A different server session ID reads both rows through bound
prepared-statement results in a read-only transaction. An independent CLI
reads the exact committed values again. The prepared-statement counters
must each advance by four for prepare, execute, and close. This proves
only the selected held ABI path; it does not implement typed Table CRUD,
an asynchronous driver, or general binary type decoding. No rerun is
authorized by this fixture.
