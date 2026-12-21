# Serve a private report

See the [security defaults and negative-regression matrix](SECURITY-MATRIX.md) for the authentication defaults, negative vectors, and pinned tests.

Keep the verifier, role membership, and report data in your application.
Shanhai can compose them without passing credentials into the report renderer.
For real bearer credentials, serve the client over HTTPS. This example is a
read-only endpoint for a client that sends a bearer credential, not a login
flow, token issuer, or cookie session.

## Scope authentication and policy to the report routes

Import `shanhai/shanhai/web`, `shanhai/shanhai/middleware` as `@mw`, and
`shanhai/shanhai/template`. Supply a verifier which returns a stable account ID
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
the HS256 signature and then `exp`, `nbf`, `iat`, issuer, audience, and the
subject claim before writing the subject into the identity extension. Only
`alg="HS256"` is accepted, `crit` headers are rejected, and leeway is opt-in
and nonnegative. Missing or invalid credentials return `401` with a Bearer
challenge; configuration validation rejects empty secret/key/claim or
configured issuer/audience. JWKS/RS256, OIDC discovery, and OAuth2 flows are
out of scope for 1.x built-ins and remain outside this helper; use an
application-owned verifier such as `bearer_async` or an external identity
gateway instead.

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
