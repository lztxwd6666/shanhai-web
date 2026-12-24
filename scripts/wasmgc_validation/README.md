# Validate JSON from a Wasm-GC application

This standalone MoonBit module imports Shanhai’s pure `validation` package
through the local [workspace](moon.work). It accepts JSON arguments containing
a required string field, `display`, whose length must be two or three Unicode
code points. Each argument produces one line of JSON. Try it from this directory:

```sh
moon run . --target wasm-gc --frozen --deny-warn -- '{"display":"A🌿"}' '{"display":"🌿"}'
```

```jsonl
{"schema_version":1,"errors":[]}
{"schema_version":1,"errors":[{"path":"/display","code":"length","args":{"min":2,"max":3}}]}
```

`python3 -B verify.py` also checks missing fields, wrong JSON value types, and
malformed JSON (rejected by the consumer before it calls the validator). The
example uses the checkout rather than downloading a release. It runs on
MoonBit’s `moonrun` with CLI argument and console support; it is not a browser,
a WASI adapter, or a web server. The regular `wasm` backend is a separate target.
