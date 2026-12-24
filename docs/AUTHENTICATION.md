# Serve a private report

See the [security defaults and negative-regression matrix](SECURITY-MATRIX.md) for the authentication defaults, negative vectors, and pinned tests.

Keep the verifier, role membership, and report data in your application.
Shanhai can compose them without passing credentials into the report renderer.
For real bearer credentials, serve the client over HTTPS. This example is a
read-only endpoint for a client that sends a bearer credential, not a login
flow, token issuer, or cookie session.

## Scope authentication and policy to the report routes

Import `lztxwd6666/shanhai-web/web`, `lztxwd6666/shanhai-web/middleware` as `@mw`, and
`lztxwd6666/shanhai-web/template`. Supply a verifier which returns a stable account ID
only for accepted credentials. Give it a timeout; when the verifier cannot
make a decision, have it return `Unavailable` rather than accepting the
request or mislabeling an outage as bad credentials. `has_role` checks
application-owned membership for that account ID. It does not read a role
from a request header.

```moonbit
///|
const REPORT_IDENTITY : String = "report-identity"

///|
fn private_report_app(
  verify~ : async (String) -> @mw.BearerVerification,
  has_role~ : (String, String) -> Bool,
  display_name~ : (String) -> String,
) -> @web.App raise @template.LayoutError {
  let no_store = @web.Layer::new("private-report-no-store", (req, next) => {
    next.call_or_error(req).header("Cache-Control", "no-store")
  })
  let auth = @mw.bearer_async(verify~, key=REPORT_IDENTITY)
  let policy = @mw.authorize_any_role(
    roles=["report-reader"],
    has_role~,
    key=REPORT_IDENTITY,
  )
  let layout = @template.TemplateLayout::new([
    @template.LayoutPart::Fragment(
      @template.Template::new([@template.Piece::Text("<main>")]),
    ),
    @template.LayoutPart::Slot("report", @template.Template::new([])),
    @template.LayoutPart::Fragment(
      @template.Template::new([@template.Piece::Text("</main>")]),
    ),
  ])
  @web.App::new()
  .try_get("/health", _ => @web.Response::text("ok"))
  .group("/reports", layers=[no_store, auth, policy])
  .try_get("/today", req => {
    guard @mw.identity(req, key=REPORT_IDENTITY) is Some(id) else {
      return @web.Response::text("forbidden").status(403)
    }
    let report = @template.Template::new([
      @template.Piece::Text("<h1>Report for "),
      @template.Piece::Value(display_name(id)),
      @template.Piece::Text("</h1>"),
    ])
    let page = layout.compose(slots=Map([("report", report)]))
    @web.Response::html(page.render())
  })
  .done()
}
```

The group applies its layers in order. The outer layer adds
`Cache-Control: no-store` to both the report and early error responses.
Authentication runs before role authorization; only an approved request
looks up the display name. The layout keeps fixed markup separate from the
report slot. `Piece::Value` escapes the display name for HTML text; never
replace it with `Trusted` for account data. Do not put this rendered report
into a shared application cache.

| Request to `/reports/today` | Result |
|---|---|
| Missing or rejected bearer credential | `401` with `WWW-Authenticate: Bearer` |
| Verified account without the `report-reader` role | `403` without rendering the report |
| Verifier unavailable | Generic `503` without rendering the report |
| Verified account with the role | `200` with escaped HTML |

This sample uses a synchronous membership lookup. If the policy needs an
asynchronous backend, use `authorize_identity_async` instead and return its
explicit `Unavailable` outcome when the policy cannot decide. The verifier
and policy own credential and role semantics respectively. Unrelated routes,
including `/health` above, are outside the protected group.

## Stateless HS256 bearer tokens

For tokens minted by another service with a shared secret, `jwt_hs256` checks
the HS256 signature and reads a nonempty string from `claim` (default `sub`).
It stores that string in the request extension named by `key` (default
`identity`). Issuer and audience are checked only when configured. The time
claims are optional: when present, `exp`, `nbf`, and `iat` must
be finite JSON numbers in Unix seconds, which may be fractional. With leeway
`L` (zero by default), expiration is exclusive (`now < exp + L`); the
`nbf` and `iat` boundaries are inclusive (`nbf <= now + L` and
`iat <= now + L`).

Only `alg="HS256"` is accepted and `crit` headers are rejected. Missing or
invalid credentials return `401` with a Bearer challenge. At configuration
time, negative leeway or an empty secret, key, claim, issuer or audience
returns `None`. JWKS/RS256, OIDC discovery, and OAuth2 flows are outside this
1.x helper; use an application-owned verifier such as `bearer_async` or an
external identity gateway instead.

### Verify HS256 and a role policy together over HTTPS

Run the independent loopback fixture with Python 3 and OpenSSL available:

```sh
moon build server/private_report_interop --target native --frozen --deny-warn
python3 -B scripts/load/private_report_jwt.py \
  _build/native/debug/build/server/private_report_interop/private_report_interop.exe
```

The runner generates a temporary `localhost` certificate and CA, and uses
Python's standard library to sign an HS256 JWT with a one-run synthetic
secret. Its clock is fixed at `100` seconds: `nbf` and `iat` equal `100`,
while `exp=100.25` is still in the future. A client verifies the CA and
hostname over HTTPS/1.1 and gets the exact escaped report and
`Cache-Control: no-store`. The app uses the verified
`sub` as its account ID and resolves the report role locally, without taking a
role from the token. The fixed claim clock, test identity and signing secret
are fixture configuration, not a production issuer, OIDC client, or login
flow.

## Require more than one policy

If report access requires both a membership check and an asynchronous
workspace decision, pass the two callbacks in order to
`all_identity_policies` as the `decide` callback for
`authorize_identity_async`. Both must return `Allow`. The first `Deny`
or `Unavailable` stops evaluation. A role match cannot turn a policy
outage into permission to render the report.

[This in-process example](../examples/doc_snippets/report_policy_test.mbt)
uses two accepted fixture identities. A reader whose workspace policy is
unavailable gets `503` without rendering; a reader who passes both policies
gets the report.

## Verify the example without a server

The [checked example](../examples/doc_snippets/private_report_test.mbt) uses
fixture identities and `TestKit` in process. It checks the exact response
status, challenge, cache directive, and HTML without supplying real
credentials or opening a port:

```sh
moon test examples/doc_snippets/private_report_test.mbt --target native --frozen --deny-warn
```

## Share a reader quota across report views

When both today's report and the archive share a quota, create one bounded
`TokenBucketStore` for the group. Place the limiter after the verifier and
role policy so admission uses the verified account ID, not a credential,
display name or forwarded address. Use the same identity extension key in
all three layers:

```moonbit
let quota = @mw.rate_limit_identity(
  store~,
  now~,
  key=REPORT_IDENTITY,
  cost=req => if req.matched_route_pattern() == Some("/reports/archive") {
    2UL
  } else {
    1UL
  },
)
let reports = app.group("/reports", layers=[no_store, auth, policy, quota])
```

The optional, application-owned cost defaults to one token. Set it from a
trusted route policy rather than accepting a token count from the request.
A valid cost is charged in full or not at all after refill. Insufficient
quota returns `429`; an invalid zero or above-capacity cost returns `503`
without allocating or spending a bucket. This weighting applies to the
in-process identity limiter only; Redis policies are unchanged.

The application supplies a consistent monotonic tick source and owns
synchronization and periodic `store.reclaim_full(now=...)` maintenance.
For a deployment with multiple processes, an in-memory store is local to
each process; choose a shared backend if the quota must span instances.

Run the [private report interop example](../server/private_report_interop/main.mbt)
with Python 3 installed:

```sh
moon run server/private_report_interop --target native --frozen --deny-warn
```

It starts a disposable HTTP/1.1 listener on loopback with synthetic bearer
credentials. An independent Python client reads today's report and the
archive as one reader, then today's report as another, in three separate
connections. All three responses have exact escaped HTML and `no-store`.
After the server task stops, deterministic refill checks confirm that the
first reader spent three tokens (one for today and two for the archive)
while the second reader spent one from an independent bucket. The fixed fixture clock and fixture identities are
not production configuration. This checks successful admission and accounting,
not cross-process limits or credential transport over TLS.
