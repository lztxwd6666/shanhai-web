# hello

The smallest useful Shanhai service: a text route and a JSON route with a path
parameter. An unmatched path gets the framework's automatic `404`.

```
moon run examples/hello --target native
curl localhost:8080/
curl localhost:8080/users/7
```

For a socket-free Wasm handler behind a Node-owned HTTP listener, see the
[Wasm host example](../../scripts/wasm_http_host/README.md).

To deploy a listener from an explicitly named, validated JSON settings file,
see the [configured Hello application](configured/README.md).
