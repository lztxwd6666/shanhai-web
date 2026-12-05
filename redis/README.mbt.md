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

Anything else is `conn.call(Command::new(["..."])).`

## Errors

`RedisError` distinguishes `Connect`, `Io`, `Server` (a `-ERR` reply), and
`Protocol`. A pool or handler maps those the same way it maps any other
infrastructure error.
