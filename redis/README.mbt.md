# shanhai/redis

A Redis client in pure MoonBit: no `hiredis`, no C dependency, no `dlopen`.

```moonbit nocheck
let conn = Conn::connect(host="127.0.0.1", port=6379)
set(conn, "greeting", "hello", ex=60L)
println(get(conn, "greeting"))   // Some("hello")
conn.close()
```

## Why own the protocol

RESP is a small text protocol: a command is an array of bulk strings, a reply is
one of `+ - : $ *`. Owning it means the client builds on the async socket
directly, works on any target the socket supports, and does not need a C library
present at run time.

## Surface

| Area | Functions |
|---|---|
| strings | `get`, `set` (with `ex=`), `incr` |
| keys | `del`, `exists`, `expire`, `ttl` |
| hashes | `hset`, `hget`, `hgetall` |
| lock primitive | `set_nx_px` |
| health | `ping` |

`del(conn, keys)` returns the number of keys removed. Pass an empty list to
return zero without sending a Redis command.

Anything else is `conn.call(Command::new(["..."])).`
For byte values, use `Command::from_bytes`. It snapshots the argument
array, so you can refill the array for a different command.

## Errors

`RedisError` distinguishes `Connect`, `Io`, `Server` (a `-ERR` reply), and
`Protocol`. A pool or handler maps those the same way it maps any other
infrastructure error.

## Deadlines and pooling

Both `Conn::connect` and `Pool::new` accept `timeout_ms=` (default 30,000 ms).
The deadline covers dialing and the complete handshake. Each command gets a
fresh deadline for writing the request and reading its entire reply. A
nonpositive timeout fails at connection time, including a pool's first dial.
Set a longer deadline for intentionally blocking commands.

A connection handles one command at a time. A timeout, incomplete operation
or protocol failure closes it; commands are never automatically retried.
A Redis server error is a complete reply and does not close a directly used
connection. Never share one connection among concurrent tasks.

A pool reserves a slot **before** opening a connection. At capacity, `acquire`
raises `PoolError::Exhausted`. Return a borrowed connection to the same pool,
exactly once, and stop using that handle after release. `close` is terminal:
idle sockets close immediately, and a late return is closed rather than
recycled. An already closed pool raises `PoolError::Open(RedisError::Io(...))`.

`pool.run` owns the borrow for the whole callback and returns the callback's
value. For example, `pool.run(conn => ttl(conn, "greeting"))` returns the
TTL without a manual borrow and release. Callbacks that return `Unit` still
work. Do not return the borrowed connection or retain it in the result: the
pool releases it when the callback returns, and it must not be used afterward.
Callback errors and cancellation discard the connection; a callback's Redis
error reaches the caller wrapped in the existing `PoolError::Open` variant.

## Reply budget and migration

A connection now buffers at most **64 MiB of RESP wire data per reply** by
default, including framing, nested values and handshake replies. If an
existing service reads larger Redis values, set a larger positive
`max_reply_bytes=` on `Conn::connect` or `Pool::new` before upgrading.
Allow room for RESP framing, not only the payload. This is not an estimate
of total heap use: decoded values and the socket's own buffers also use memory.

An over-budget reply raises `RedisError::Protocol` and closes the connection.
A pool drops the closed connection on release and does not retry the command.
