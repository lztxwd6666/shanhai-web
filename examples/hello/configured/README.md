# Start a service from a listener profile

This is a native HTTP application, not the Python development supervisor.
From the framework checkout, save this ordinary UTF-8 file as `listener.json`:

```json
{"port": 8087, "max_connections": 128, "idle_timeout_ms": 6000}
```

```sh
moon run examples/hello/configured --target native --frozen -- --config ./listener.json
# In another terminal:
curl --noproxy '*' http://127.0.0.1:8087/
# hello, 山海
```

The application starts with `Config::new()`, applies the explicitly named
file, then calls `Config::from_env`. For example, setting
`SHANHAI_PORT=8091` changes the listener above to port 8091. No file is
discovered automatically. With no arguments only the defaults and environment
apply. Restart the application to apply changes.

The profile is a regular file of at most 8192 bytes, under the operator's
control. Keep credentials out. All fields are optional:

| Key | Accepted value |
| --- | --- |
| `port` | Integer 1–65535 |
| `max_connections` | Integer 1–2147483647 |
| `head_timeout_ms`, `body_timeout_ms`, `idle_timeout_ms` | Integer 1–2147483647 |
| `shutdown_timeout_ms` | Integer 0–2147483647; zero disables the hard drain deadline |
| `reuse_port` | Boolean; true deliberately allows processes to share the port |

Use plain decimal integers, not strings, decimal fractions or exponents. A
duplicate, unknown key, type mismatch or out-of-range value fails startup,
even if the environment would override the field. File errors do not print
file paths, values or unknown keys. Host, TLS, and application secrets do not
belong in this profile. Bind address remains under application/environment
control; this example defaults to loopback.

For an independent HTTP and exit-status check on Linux:

```sh
moon build examples/hello/configured --target native --frozen --deny-warn
python3 -B examples/hello/configured/verify_settings.py _build/native/debug/build/examples/hello/configured/configured.exe
```
