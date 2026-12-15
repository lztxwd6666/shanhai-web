# demo-notes

A small notes service built only from the public Shanhai API: a session-backed
login, an HTML page rendered with `template`, and a JSON API under a route group
whose key check answers `401`.

It exists as a dogfood. Everything here is what a user would write; if
something needed a workaround, the workaround is the finding.

```bash
moon run examples/demo-notes --target native
```

The server listens on `127.0.0.1:8099` by default (`SHANHAI_PORT` overrides it).

## Walk through it

```console
$ curl -s -i localhost:8099/ | head -1
HTTP/1.1 200 OK

$ curl -s -c /tmp/notes.jar "localhost:8099/login?user=ada" -o /dev/null -w '%{http_code}\n'
302

$ curl -s -b /tmp/notes.jar localhost:8099/ | grep -o 'signed in as [a-z]*'
signed in as ada

$ curl -s -X POST -H 'X-Api-Key: demo-key' \
    'localhost:8099/api/notes?title=first&body=hello'
{"id":1,"title":"first"}

$ curl -s -b /tmp/notes.jar localhost:8099/ | grep -o '<li>first</li>'
<li>first</li>

$ curl -s -H 'X-Api-Key: demo-key' localhost:8099/api/notes
{"notes":[{"id":1,"title":"first","body":"hello"}]}

$ curl -s -H 'X-Api-Key: demo-key' localhost:8099/api/notes/1
{"id":1,"title":"first","body":"hello"}

$ curl -s -o /dev/null -w '%{http_code}\n' -X DELETE -H 'X-Api-Key: demo-key' \
    localhost:8099/api/notes/1
204

$ curl -s -o /dev/null -w '%{http_code}\n' localhost:8099/api/notes
401

$ curl -s -H 'X-Api-Key: demo-key' localhost:8099/api/nope
{"error":"not found"}
```

The HTML index lists titles without links because the demo has no HTML detail
page. To read a note body, fetch its entry under
`/api/notes/{id}` with the demo API key.

## What it demonstrates

- **Route groups.** `app.group("/api", layers=[api_key_layer()])` scopes the key
  check to the API; the HTML routes never see it.
- **A layer, not a guard, for `401`.** A guard that rejects makes a route
  invisible (404), which is the right default for hiding whether a resource
  exists but the wrong answer for a client that forgot a key. A layer can name
  the status.
- **Typed path parameters.** `req.param_typed("id")` returns `Int32` or raises
  a `400`; a bad id never reaches the handler.
- **`try_route` + `check()`.** Patterns are validated once at startup instead
  of a `catch` on every registration; `app.check()` reports a bad pattern before
  the port opens.
- **Context-aware escaping.** The list page escapes each title with
  `template.escape_html`, and the assembled `<li>` fragment goes through
  `Piece::Trusted` because it was built from escaped parts.
- **One fallback, two formats.** `/api/*` misses answer JSON; every other miss
  answers HTML.

## Findings from building it

Three things this example changed in the framework, not around it:

1. `App::try_get`/`try_post`/... and their `RouteGroup` counterparts did not
   exist. `try_route` did, so a route registration was either a full
   `try_route(@http.Method::Get, ...)` or a `catch` per route.
2. `App::group` did not exist; scoping middleware to `/api` meant a global layer
   that string-matched `req.path()`.
3. A miss under a group prefix is answered by the app-wide stack, without the
   group's layers. That is documented on `App::group`; use the app fallback when
   the 404 body matters.
