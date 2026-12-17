///|
fn slash_request(verb : @http.Method, target : String) -> Request {
  Request::new(
    @http.Request::new(
      verb~,
      target~,
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
}

///|
async test "trailing slash redirects adapt a static alternative and preserve query" {
  let base = App::new()
    .try_get("/notes/", _ => Response::text("notes"))
    .try_get("/about", _ => Response::text("about"))
    .try_post("/publish", _ => Response::text("published"))
  assert_eq(
    base.handle(slash_request(@http.Get, "/notes")).inner().status().code,
    404,
  )
  let opted = base.with_trailing_slash_redirect()
  for
    (verb, from, to) in [
      (
        @http.Get,
        "/notes?view=short%20form&tag=a",
        "/notes/?view=short%20form&tag=a",
      ),
      (@http.Head, "/about/?", "/about?"),
    ] {
    let response = opted.handle(slash_request(verb, from)).inner()
    assert_eq(response.status().code, 308)
    assert_eq(response.headers().get("location"), Some(to))
    assert_true(response.body().bytes_of().is_empty())
  }
  assert_eq(
    opted.handle(slash_request(@http.Get, "/notes/")).inner().status().code,
    200,
  )
  assert_eq(
    opted.handle(slash_request(@http.Get, "/publish")).inner().status().code,
    405,
  )
  assert_eq(
    opted.handle(slash_request(@http.Get, "/")).inner().status().code,
    404,
  )
}

///|
struct SlashTestDeny {
  calls : @ref.Ref[Int32]
}

///|
pub impl Guard for SlashTestDeny with fn check(self, _req) {
  self.calls.val += 1
  false
}

///|
async test "trailing slash redirects preserve guard and fallback decisions" {
  let calls = @ref.Ref(0)
  let deny : &Guard = SlashTestDeny::{ calls, }
  let app = App::new()
    .with_trailing_slash_redirect()
    .try_get("/staff", _ => Response::text("old"), guards=[deny])
    .try_get("/staff/", _ => Response::text("canonical"))
    .try_get("/review/", _ => Response::text("review"), guards=[deny])
    .try_get("/books/{id}/", _ => Response::text("book"))
  assert_eq(
    app.handle(slash_request(@http.Get, "/staff")).inner().status().code,
    404,
  )
  assert_eq(calls.val, 1)
  assert_eq(
    app.handle(slash_request(@http.Get, "/review")).inner().status().code,
    404,
  )
  assert_eq(calls.val, 1)
  assert_eq(
    app.handle(slash_request(@http.Get, "/books/7")).inner().status().code,
    404,
  )

  let fallback = App::new()
    .with_trailing_slash_redirect()
    .try_get("/notes/", _ => Response::text("notes"))
    .fallback(
      Service::new("custom", _ => Response::text("fallback").status(202)),
    )
  assert_eq(
    fallback.handle(slash_request(@http.Get, "/notes")).inner().status().code,
    202,
  )
}
