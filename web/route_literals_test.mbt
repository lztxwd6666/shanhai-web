///|
/// The route compiler encodes non-unreserved literal bytes. A request must
/// take the same route whether its punctuation arrived raw or escaped.
async test "ordinary punctuation in a static route selects the registered spelling" {
  let app = App::new()
    .try_get("/jobs:run", req => Response::text(req.path()))
    .try_get("/releases/v1+beta", req => Response::text(req.path()))
    .try_get("/packages/@team", req => Response::text(req.path()))
    .try_get("/store/price;usd", req => Response::text(req.path()))
  app.check()
  for
    pair in [
      ("/jobs:run", "/jobs%3Arun"),
      ("/releases/v1+beta", "/releases/v1%2Bbeta"),
      ("/packages/@team", "/packages/%40team"),
      ("/store/price;usd", "/store/price%3Busd"),
    ] {
    let (raw, canonical) = pair
    assert_eq(canon_body(canon_get(app, raw)), canonical)
    assert_eq(canon_body(canon_get(app, canonical)), canonical)
  }
}

///|
async test "dynamic routes and groups canonicalize literal punctuation without changing captures" {
  let app = App::new()
    .group("/api:beta")
    .try_get("/users/{id}", req => Response::text(req.param("id").unwrap_or("")))
    .done()
  for path in ["/api:beta/users/a+b", "/api%3Abeta/users/a%2Bb"] {
    assert_eq(canon_body(canon_get(app, path)), "a+b")
  }
}

///|
/// A slash is structural. A literal encoded slash inside a segment must not
/// select its two-segment namesake, even when punctuation takes the slow path.
async test "punctuated literal paths keep encoded delimiters distinct" {
  let app = App::new()
    .try_get("/jobs:run/step", _ => Response::text("nested"))
    .try_get("/jobs:run%2Fstep", _ => Response::text("one"))
    .try_get("/jobs:run%3Fstep", _ => Response::text("question"))
    .try_get("/jobs:run%23step", _ => Response::text("hash"))
    .try_get("/jobs:run%252Fstep", _ => Response::text("escaped once"))
    .try_get("/jobs:run", _ => Response::text("ordinary"))
  app.check()
  for
    pair in [
      ("/jobs:run/step", "nested"),
      ("/jobs:run%2fstep", "one"),
      ("/jobs:run%3fstep", "question"),
      ("/jobs:run%23step", "hash"),
      ("/jobs:run%252Fstep", "escaped once"),
      ("/jobs:run?step", "ordinary"),
      ("/jobs:run#step", "ordinary"),
    ] {
    let (path, expected) = pair
    assert_eq(canon_body(canon_get(app, path)), expected)
  }
}
