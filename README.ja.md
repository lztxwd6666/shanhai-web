# 山海 Shanhai

![Shanhai：MoonBit 向け Web フレームワーク](docs/assets/readme-hero.svg)

**[MoonBit](https://www.moonbitlang.com/) 向けの、[actix-web](https://actix.rs/) を参考にした電池付き（batteries-included）Web フレームワーク。**

[![version](https://img.shields.io/badge/version-1.1.0-blue)](CHANGELOG.md)
[![license](https://img.shields.io/badge/license-Apache--2.0-green)](LICENSE)
[![targets](https://img.shields.io/badge/targets-native%20%7C%20wasm-lightgrey)](docs/COMPATIBILITY.md)
[![CI](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml/badge.svg)](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml)

[English](README.md) · [简体中文](README.zh.md) · **日本語**

Shanhai は MoonBit でゼロから書かれた完全な HTTP スタックです。ワイヤー編コーデック、ルーター、ミドルウェアパイプライン、静的ファイル配信、WebSocket、Server-Sent Events、セッション、TLS、HTTP/2、HTTP/3、SQL ドライバ、Redis、S3 ストレージ、メトリクスまで、すべてこのリポジトリにあり、`moonbitlang/core` だけに依存します。**サードパーティの MoonBit パッケージは使いません。**

```moonbit
async fn main {
  let app = @web.App::new()
    .try_get("/", _ => @web.Response::text("hello, 山海"))
    .try_get("/users/{id}", req => {
      @web.Response::json({
        "id": req.param("id").unwrap_or(""),
        "greeting": "welcome",
      })
    })
  try {
    let config = @server.Config::from_env(base=@server.Config::new())
    @server.run_with(app, config~)
  } catch {
    err => {
      eprintln("server error: " + err.to_string())
      @env.exit(1)
    }
  }
}
```

```console
$ curl localhost:8080/users/42
{"id":"42","greeting":"welcome"}
```

---

## 目次

- [なぜ Shanhai か](#なぜ-shanhai-か)
- [機能ハイライト](#機能ハイライト)
- [クイックスタート](#クイックスタート)
- [機能ツアー](#機能ツアー)
- [設定とデプロイ](#設定とデプロイ)
- [制限と既定値](#制限と既定値)
- [プロトコル対応](#プロトコル対応)
- [アーキテクチャ](#アーキテクチャ)
- [パッケージ](#パッケージ)
- [サンプル](#サンプル)
- [テストと品質ゲート](#テストと品質ゲート)
- [actix-web からの移行](#actix-web-からの移行)
- [コントリビュート](#コントリビュート)
- [ロードマップ](#ロードマップ)
- [ライセンス](#ライセンス)

---

## なぜ Shanhai か

MoonBit には非同期ランタイムと HTTP クライアントがありますが、Web フレームワークはありません。Shanhai は actix-web の構造を MoonBit に持ち込み、MoonBit にも actix にも一箇所で揃っていない、実際のサービスが必要とする機能を補います。SSE、CORS、署名付きセッション、セキュリティヘッダ、CSRF、メトリクス、オブジェクトストレージ、静的ファイル配信です。

4 つの原則がすべての設計判断を形づくります。

- **スタックを自分で持つ。** フレームワークの核心的な価値はプロトコルの振る舞いにあります。そのため Shanhai は HTTP/1.1 コーデック、ルーター、WebSocket フレーミング、HTTP/2（HPACK）、TLS バインディング、圧縮ネゴシエーションを自前で実装します。正しさは他者のインターフェース変更に依存しません。
- **純粋なコーデック、IO とは分離。** `http`、`router`、`ws`、`sse`、`http2` はソケットを開きません。同じパーサが TCP、TLS、テストのために働き、どのパーサもバイト配列に対して検証できます。
- **既定で安全。** すべてのリクエストに期限があり、すべてのボディにサイズ上限があり、すべてのヘッダに個数上限があり、セキュリティヘッダは `wrap(@middleware.security_headers())` を 1 回足すだけで有効になります（自動ではインストールされません）。
- **正直な一つのサーフェス。** 文書化された機能は、実在しテストされた機能です。CI が README のすべてのコードブロックをコンパイルするので、ドキュメントと API は乖離しません。

---

## 機能ハイライト

| 領域 | 提供するもの |
|---|---|
| **ルーティング** | 静的、`{param}`、`{path:*}` パターン。actix-web の優先順位に従い、`405` と `Allow`、`404`、`OPTIONS` を自動処理 |
| **ハンドラ** | 単一の形 `async (Request) -> Response`。抽出はメソッド（`param`、`param_typed`、`query`、`json`、`form`、`multipart`）。送出された `HttpError` は対応するステータスへ写像 |
| **レスポンス** | `text`、`html`、`json`、`bytes`、`stream`、リダイレクト、`204`、Cookie。単一の `HttpError` が正しいステータスへ写像 |
| **ミドルウェア** | アクセスログ（テキストまたは JSON）、CORS、gzip、署名付き・サーバー側セッション、セキュリティヘッダ、CSRF、Bearer 認証、メトリクス |
| **プロトコル** | HTTP/1.0、HTTP/1.1、HTTP/2（ALPN と h2c）、QUIC 上の HTTP/3、WebSocket（`permessage-deflate` 付き）、SSE |
| **静的ファイル** | レンジ、ETag、条件付きリクエスト、ディレクトリ一覧、MIME テーブル、ディレクトリトラバーサル対策（**Range なしの GET は全体をメモリに読む**。大きなファイルは `Response::stream` を使う） |
| **TLS** | メモリ BIO で駆動する自己完結の OpenSSL バインディング。`dlopen` で解決しビルド時依存なし |
| **データ** | SQLite、PostgreSQL（SCRAM-SHA-256）、MySQL/MariaDB、Redis、キャッシュ trait（LRU と Redis）、SQL マイグレーション、型付き行 |
| **ストレージ** | ローカルバックエンドと S3 互換クライアント（SigV4、マルチパート、署名付き URL）を備えた `Storage` trait |
| **可観測性** | Prometheus メトリクスと OTLP/HTTP エクスポート、レイテンシヒストグラム、W3C traceparent 伝播と OTLP/HTTP トレース |
| **セキュリティ** | 既定の CSP/HSTS、CSRF ダブルサブミットトークン、Bearer 認証、scrypt パスワードハッシュ、定数時間比較 |
| **クライアント** | プーリング、リダイレクト、Cookie ジャーを備えた HTTP クライアント |
| **運用** | グレースフルシャットダウン、ルート単位のボディ上限、タイムアウト、`SO_REUSEPORT` ワーカー、環境変数による設定 |

---

## クイックスタート

### 前提条件

- MoonBit ツールチェーン（安定版）。`moon version` で確認します。
- native ターゲットでは C ツールチェーンが必要です。TLS、SQLite、MySQL、QUIC のバインディングが小さな C スタブをコンパイルするためです。

### ソースからサンプルを実行

```bash
git clone https://github.com/lztxwd6666/shanhai-web.git
cd shanhai-web
moon run examples/hello --target native
```

```console
$ curl localhost:8080/
hello, 山海
$ curl localhost:8080/users/7
{"id":"7","greeting":"welcome"}
```

### 自分のバックエンドを作る

先に `hello` を停止するか、別の `SHANHAI_PORT` を設定します。Python 3 と SQLite の共有ライブラリを用意し、リポジトリのルートから実行します。

```sh
python3 scripts/new.py ../my-api
cd ../my-api
moon test cmd/main --target native
TASKS_TOKEN="$(cat .local-token)" moon run cmd/main --target native
```

別のターミナルで生成したディレクトリに移動し、タスクを作成します。

```sh
curl -i http://127.0.0.1:8080/readyz
curl -i -H "Authorization: Bearer $(cat .local-token)" \
  -H 'Content-Type: application/json' \
  -d '{"title":"Ship the API","done":false}' http://127.0.0.1:8080/api/tasks
```

[タスク API](examples/tasks/README.md) は Bearer 認証、CRUD、型付き入力、検証、ページング、SQLite マイグレーション、JSON ログ、ヘルスチェックを備えています。既存のディレクトリは上書きしません。`.local-token` は所有者専用で Git の対象外です。デプロイ時には別のトークンを用意し、TLS を有効にしてください。

認証のない最小限のサービスなら、リポジトリのルートで `sh scripts/new-project.sh ../my-service my/service` を実行し、`cd ../my-service`、`moon run . --target native` の順に起動します。Python と SQLite は不要です。

### 依存として使う

生成された `moon.work` はアプリとフレームワークを同じワークスペースに登録します。
最小構成のジェネレーターで `shanhai-web/` と同じ親ディレクトリに `my-service/`
を作成すると、`my-service/moon.work` に相対パスが書き込まれます。両方をまとめて
移動する場合、ファイルの編集は不要です。

```text
members = [".", "../shanhai-web"]
```

親ディレクトリが異なる場合やチェックアウト名にエスケープが必要な場合は、
最小構成のジェネレーターは Moon が生成した絶対パスを使います。相対パスの起点は
`moon.work` があるディレクトリです。チェックアウトのパスが変わったら、その項目だけを
更新してください。移動後はアプリのディレクトリで確認します。

```sh
moon check . --target native --frozen
```

既存のアプリではこの[ローカルワークスペースの構成](https://docs.moonbitlang.com/ja/stable/toolchain/moon/module.html)と、生成された `moon.mod` の `shanhai/shanhai` 依存宣言を使います。冒頭のサンプルの `moon.pkg` は次のとおりです。

```text
supported_targets = "-all+native"

import {
  "moonbitlang/core/env",
  "shanhai/shanhai/server",
  "shanhai/shanhai/web",
}

pkgtype(kind: "executable")
```

---

## 機能ツアー

### ルーティング

| パターン | マッチ | 捕捉 |
|---|---|---|
| `/` | `/` のみ | — |
| `/users` | `/users` のみ | — |
| `/users/` | `/users/` のみ（末尾スラッシュは意味を持つ） | — |
| `/users/{id}` | 空でない 1 セグメント | `id` |
| `/files/{path:*}` | `/files/` 以降すべて | `path` |

優先順位は actix-web と同じです。**静的パターンが先**、次に先頭の静的セグメント数で動的パターンを並べ、同じセグメント数では登録順で決まります。ガードのないキャッチオールを先に登録すると、同プレフィックスの動的ルートは不可達になります（`App::check` が起動時に拒否します）。後に登録した場合は、先のルートが扱わないパスだけを扱います。ガード付きのルートはリクエストを拒否し得るため、後から登録されたルートを確実に覆うことはなく、`App::check` はその登録を受け入れます。静的ルートは、登録順にかかわらず、キャッチオールに覆われることはありません。

```moonbit
let app = @web.App::new()
let app = app.get("/users/me", _ => @web.Response::text("me")) catch { _ => return }
let app = app.get("/users/{id}", req => @web.Response::text(req.param("id").unwrap_or(""))) catch { _ => return }
// GET /users/me -> "me"：動的ルートが後から登録されても静的ルートが勝つ。
```

パスがルートにマッチしてもメソッドが合わない場合は、`Allow` ヘッダ付きの `405` を返します。登録は新しい `App` を返す（既定で不変）ので、サンプルは `let app = app.get(...)` のチェーンを使います。

### ハンドラとエクストラクタ

ハンドラは `async (Request) -> Response` です。エラーを送出するエクストラクタは `catch`/`try` で呼び、送出された `HttpError` はフレームワーク唯一の変換点を通じて対応するステータスになります。

```moonbit
let id = req.param("id")                        // String?
let id : Int64 = req.param_typed("id")          // 解析済み。不正値は 400
let page = req.query_int("page")                // Int64?
let q = req.query()                             // @http.Query、パーセントデコード済み
let payload : Map[String, @json.Json] = req.json()
let bytes = req.body()                          // Bytes
let auth = req.require_header("Authorization")  // 欠落なら 400 を送出
```

ボディデコーダは内容を仮定せずコンテンツタイプを検証します。

```moonbit
let form = req.form()        // application/x-www-form-urlencoded
let parts = req.multipart()  // multipart/form-data。上限超過は 413、型違いは 415
```

### レスポンスとエラー

```moonbit
@web.Response::text("hi")
@web.Response::html("<h1>hi</h1>")
@web.Response::json({"ok": true})
@web.Response::bytes(png)
@web.Response::text("no").status(404).header("X-Reason", "missing")

@web.Response::created("/users/7")       // 201 + Location
@web.Response::no_content()              // 204
@web.Response::redirect("/login")        // 302 + Location
```

エラーを送出する方がレスポンスを組み立てるより短いことがよくあります。

```moonbit
let app = app.get("/users/{id}", req => {
  let id = match req.param("id") {
    Some(v) => v
    None => raise @web.HttpError::BadRequest("missing id")
  }
  @web.Response::json({"id": id})
}) catch { _ => return }
```

`HttpError` の固定バリアントは 400/401/403/404/405/413/500 に写像されます。`HttpError::Status(code, message)` は任意のステータス（例えば 415 や 422）を運ぶため、固定リストがすべてではありません。`Internal` は詳細をログに記録し “internal server error” だけを送ります。`Status` の message はそのままクライアントに送られるので、5xx の `Status` に内部情報を入れないでください。

### ストリーミング

HTTP/1.x と HTTP/2 では、アップロードを受信しながらバイト数を集計できます。
HTTP/3 ドライバは `streaming=true` のルートに対して `501` を返します。

```moonbit
let app = app.try_post(
  "/upload",
  req => {
    guard req.body_stream() is Some(payload) else {
      raise @web.HttpError::Internal("missing upload stream")
    }
    let mut count = 0L
    while payload.read() is Some(chunk) {
      count = count + chunk.length().to_int64()
    }
    @web.Response::text("got " + count.to_string() + " bytes")
  },
  streaming=true,
  body_limit=8L * 1024L * 1024L,
)
```

ルートの `body_limit` で既定の上限を 2 MiB から 8 MiB に引き上げます。
`read_all(limit=…)` はボディ全体をメモリに読み込みます。ルートの上限は引き上げられません。
読み取りエラーの処理をフレームワークに任せると、HTTP/1.1 でボディが宣言された長さに達する前に
終了した場合は `400`、上限を超えた場合は `413` が返ります。

レスポンスボディは `Response::stream(producer, length=…)` でストリーミングします。省略可能な `length` を渡すとチャンクではなく `Content-Length` でフレーミングされ（`Response::stream_length` で読み戻せます）、SSE パッケージは producer が受け取る sink の上に構築されています。

### ミドルウェア

ミドルウェアは `Layer` です。名前と `async (Request, Service) -> Response` を持ちます。**最初の** `wrap` が最外側です（登録順に上から下）。actix-web とは逆で、actix では最後の `wrap` が最外側になります。

```moonbit
let app = app
  .wrap(@middleware.security_headers())
  .wrap(@middleware.logger())
  .wrap(@middleware.cors(config=@middleware.CorsConfig::permissive()))
  .wrap(@middleware.compress())
  .wrap(@observe.metrics(registry))
```

この順序では、リクエストは セキュリティ → ログ → CORS → 圧縮 → メトリクス → ハンドラ の順に通り、レスポンスは逆順に戻ります。

| ミドルウェア | 振る舞い |
|---|---|
| `security_headers` | CSP、HSTS、`nosniff`、`X-Frame-Options`、Referrer と Permissions ポリシー。`plaintext()` は HSTS を外す |
| `logger` | リクエストごとにアクセスログ 1 行。`LoggerConfig::json()` は JSON |
| `cors` | プリフライト応答、オリジンポリシー、認証情報、`Vary` |
| `compress` | `Accept-Encoding` ネゴシエーション（q 値を尊重）、閾値超過で gzip |
| `session` | 署名付きセッション Cookie（HMAC-SHA256、定数時間検証） |
| `session_store` | サーバー側セッション。Cookie には不透明な id のみ、データは任意の `cache.Cache` |
| `csrf` | ダブルサブミットトークン。安全なメソッドは除外 |
| `bearer` | Bearer トークン認証。身元はリクエスト拡張に入る |
| `metrics` | カウンタ、処理中ゲージ、レイテンシヒストグラム |

`Layer` を自分で構築して独自のものも書けます。

```moonbit
let layer = @web.Layer::new("request-id", (req, next) => {
  req.extensions().set("request-id", @util.random_token(16).unwrap_or(""))
  next.call_or_error(req)
})
```

### ローカライズ

`i18n` は `Accept-Language` をカタログとネゴシエートし、選ばれたロケールをリクエストに保持し、共有キャッシュが言語を混在させないようレスポンスにラベルを付けます。

```moonbit
let catalog = @i18n.Catalog::new(
  default="en",
  locales=[
    ("en", [("hello", "Hello")]),
    ("zh", [("hello", "你好")]),
  ],
) catch {
  _ => return
}
let app = app.wrap(@i18n.layer(catalog))
let app = app.get("/hello", req => {
  let locale = catalog.locale_of(req)
  @web.Response::text(catalog.message(locale, "hello").unwrap_or("Hello"))
})
```

このレイヤーは、処理するすべての応答（送出されたエラーやルーターが合成した 404/405/400 を含む）に `Vary: Accept-Language` を付け、本文を持つ応答には `Content-Language` も付けます（204 と 304 は本文がないため付きません）。外側のセッションや設定レイヤーが `@i18n.set_locale` で明示したロケールはヘッダーより優先されます。ネゴシエーションが 406 を返すことはありません。空・不正・すべて拒否されたヘッダーは既定のロケールになります。`Catalog::message` はどのテーブルにもキーがない場合、キーではなく `None` を返します。複数形はキーの選択（`item_one` / `item_other`）で表現し、CLDR の書式化や補間エンジンはありません。

### 静的ファイル

```moonbit
let app = app.get("/static/{path:*}", @files.files(
  @files.FilesConfig::new("/srv/www"),
  prefix="/static",
)) catch { _ => return }
```

レンジ、`ETag`/`Last-Modified` 条件付きリクエスト、ディレクトリインデックス、MIME テーブル、トラバーサル対策を含みます。`..` セグメントはパーセントデコード後に拒否され、バックスラッシュと NUL バイトも同様です。`FilesConfig.stream_threshold`（既定 1 MiB）を超えるファイルはバッファせず 64 KiB 単位でストリーミングされ、閾値より長いレンジもストリーミングされます。ストリーミング応答は圧縮されません。

### 埋め込みリソース

リソースをバイナリの隣に置くのではなく、バイナリにコンパイルします。`scripts/resource_pack` はソースディレクトリを、`Pack` を構築する `generated*.mbt` ソースへ変換します。そのバイトと識別子は成果物とともに運ばれます。

```moonbit
let app = app.get(
  "/assets/{path:*}",
  @resource.pack_handler(assets, prefix="/assets"),
) catch { _ => return }
println(assets.digest())            // このビルドのリソース識別子
let css = assets.get("app.css")     // Entry?（内容とコンテンツタイプ）
```

生成器はリポジトリ内のツールで、ソースディレクトリと出力先に対して実行します。

```sh
sh scripts/resource_pack.sh examples/resource_demo/assets examples/resource_demo
```

`Entry::new` は各エントリの内容ダイジェストを導出し、`Pack::new` はエントリを並べて 1 つのパックダイジェストを計算します。したがって `Pack::get` は O(log n) の検索、`Pack::digest` は O(1) です。CI はビルドのたびにサンプルのパックを再生成し、古い、または手で編集された `generated*.mbt` はフォーマットゲートを失敗させます。

パス sanitize、未ヒット、ETag、条件付きリクエスト、単一レンジでは `files()` と同じですが、次の違いを意図的に宣言します。

- `Last-Modified` なし：コンパイル済みバイトに更新時刻はないため、`If-Modified-Since` と `If-Unmodified-Since` は無視されます。
- マルチパート `Range` リクエストは完全な `200` ボディにフォールバックします（`multipart/byteranges` は生成しません）。`files` は `206` マルチパートを返します。
- ディレクトリインデックスや一覧はありません。どのエントリも指さないパスは `404` です。
- GET/HEAD 以外のメソッドは、ハンドラ層で `Allow: GET, HEAD` 付きの `405` です。

埋め込みパックは小さく保ってください（生成器は 1 リソース 2 MiB、パック 8 MiB、エントリ数 4000 を上限とし、合計約 1 MiB を目安にします）。それを超える場合は `files()` でディスクから配信してください。

### WebSocket

```moonbit
let app = app.get("/ws", req => {
  let key = @ws.validate(req) catch {
    _ => return @web.Response::text("not a websocket upgrade").status(400)
  }
  let deflate = @ws.negotiate(req)
  @ws.accept(req, key, deflate?, async fn(conn) {
    while conn.recv() is Some(message) {
      conn.send_text(@utf8.decode_lossy(message.payload))
    }
  })
}) catch { _ => return }
```

`accept` は `101` レスポンスを組み立て、クライアントが提示すれば `permessage-deflate` をネゴシエートし、アップグレード後の接続でループを実行します。

### Server-Sent Events

```moonbit
let event = @sse.Event::new(data="{\"tick\":1}", kind="tick", id="1")
event.encode()   // "id: 1\nevent: tick\ndata: {\"tick\":1}\n\n"
```

### セッション、セキュリティ、認証

```moonbit
let secret = @util.crypto_random(32).unwrap_or(@utf8.encode("dev-only"))
let config = @middleware.SessionConfig::new(secret=secret)
app.wrap(@middleware.session(config=config))
```

署名付き Cookie は**署名であって暗号化ではありません**。ペイロードはクライアントに見えるため、識別子か機密でない状態だけを保存してください。より大きく失効可能なセッションには、LRU や Redis キャッシュ上の `session_store` を使い、`security_headers`、`csrf`、`bearer` もスタックに加えます。

```moonbit
let store_config = @middleware.SessionStoreConfig::default().ttl(3600L).unwrap_or(
  @middleware.SessionStoreConfig::default(),
)
app.wrap(@middleware.session_store(cache, config=store_config))
```

`SessionStoreConfig::ttl` は正の寿命だけを受け付けます。`session_store` は、そのリクエストが読み込まれたセッションの `SESSION_ID_KEY` も設定します。これは**読み込み時の識別子であり、書き込み後は古くなります**（id はローテーションされます）。bearer 相当の資格情報なので**決してログに記録しないでください**。ログアウトはレコードの削除（`revoke_session`）と、`Max-Age=0` の `Set-Cookie` による Cookie の消去の両方を行わなければなりません。ミドルウェアは失効時に Cookie を消去せず、以下のスニペットも失効だけを行います。

```moonbit
match req.extensions().get(@middleware.SESSION_ID_KEY) {
  Some(sid) => @middleware.revoke_session(cache, sid)
  None => ()
}
```

失効は**ベストエフォート**で、背後にあるキャッシュの信頼性に依存します。プロセス内 LRU はそのプロセス内でしか失効しないため、すべてのプロセスに失効を伝えるには Redis などの共有バックエンドが必要です。アイドルタイムアウトとユーザーごとのセッション一覧はアプリケーション自身の状態で、ローテーションするセッション id ではなく、不透明なペイロード内のアプリケーションログイン id をキーにします。

パスワードハッシュは `util` にあります。

```moonbit
let stored = @util.hash_password("correct horse battery staple")
let ok = @util.verify_password("correct horse battery staple", stored)
```

### TLS、HTTP/2、HTTP/3

```moonbit
@server.run_tls(app, "cert.pem", "key.pem", config=@server.Config::new(port=8443))
```

- **ビルド時の OpenSSL なし。** `libssl` は初回使用時に `dlopen` で解決されます。
- **1 ポートで複数プロトコル。** `http2` が有効（既定）なら、TLS 上では ALPN で HTTP/2 を、平文リスナーは HTTP/2 プリアンブルを検出して h2c を提供します。
- **HTTP/3 はオプトイン。** `@server.run_h3` は実行時に `libquiche` をバインドします（`SHANHAI_QUICHE_LIB` またはシステムのロードパス）。それが無いホストでも HTTP/1.x と HTTP/2 は提供できます。

### データ: SQL、Redis、キャッシュ

```moonbit
let conn = @db.Conn::memory()
defer conn.close()
conn.exec("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT)")
let insert = conn.prepare("INSERT INTO users (name) VALUES (?)")
defer insert.finalize()
insert.execute([@db.Text("ada")])
```

SQLite と PostgreSQL は移植可能な `Value` モデルを共有し、パラメータをバインドします。MySQL/MariaDB は独自の `Conn` を持ち、パラメータは `Array[String]`、結果はテキスト行で、値はクライアント側でエスケープして SQL に埋め込みます。`Value` もクエリビルダも使いません。能力マトリクスは [docs/DATABASE.md](docs/DATABASE.md) を参照してください。Redis、キャッシュ trait（`Lru` と `RedisCache`）、型付き行デコード、バージョン付き SQL マイグレーションがデータ層を完成させます。

```moonbit
let conn = @redis.Conn::connect(host="127.0.0.1", port=6379) catch { _ => return }
@redis.set(conn, "greeting", "hello", ex=60L)
```

### オブジェクトストレージ

```moonbit
let store = @storage.Local::new(root="/var/lib/app/uploads")
@storage.Storage::put(store, "avatars/7.png", png)
```

MinIO、R2、B2、S3 には同じ `&Storage` インターフェースのまま `@storage.S3` を差し替えるだけで、ハンドラの変更は不要です。クライアントは SigV4、マルチパートアップロード、署名付き URL を実装しています。

### 可観測性

Prometheus テキストを公開するには、戻り値の app を実行します。
`wrap` も `try_get` も新しい app を返します。既存のルートにリクエストしてから
`/metrics` を取得すると、カウントを確認できます。[検証済みの例](observe/README.mbt.md)を参照してください。

```moonbit
let registry = @observe.Registry::new()
let app = app
  .wrap(@observe.metrics(registry))
  .try_get("/metrics", _ => @web.Response::text(registry.render_prometheus()))
```

```moonbit
// あるいは OTLP/HTTP JSON をコレクタへ送信
@observe.export_metrics(registry, config=@observe.ExporterConfig::new(
  endpoint="http://127.0.0.1:4318/v1/metrics",
))

// リクエストをトレース：W3C traceparent を引き継ぎ、サーバースパンをバッファ
let buffer = @observe.SpanBuffer::new()
let app = app.wrap(@observe.tracing(buffer)).wrap(@middleware.logger())
@observe.export_spans(buffer.drain(), config=@observe.ExporterConfig::new(
  endpoint="http://127.0.0.1:4318/v1/traces",
))
```

トレーシングはロガーの外側に wrap します。`Trace::of_request` は tracing 層が
書いた拡張だけを読むため、ロガーが外側だと `None` になり、誤った親スパンには
なりません。スパンが覆うのは dispatch 後のミドルウェア連鎖とハンドラだけで、
dispatch 前の処理（ヘッド解析、ルーティング、ボディ読み取り、400/408/413/417/431
の早期応答）は trace に含まれません。

アクセスログはリクエストごとに 1 行出力します。

```
GET /users/42 200 3ms 31B id=6f0a...
```

### HTTP クライアント

```moonbit
let client = @client.Client::new()
defer client.close()
let response = client.send(@client.Request::new(verb="GET", url="https://example.com/"))
println(response.status)
println(response.text())
```

コネクションプーリング、RFC 9110 のメソッド書き換えを伴うリダイレクト追従、ホスト単位の Cookie ジャーを内蔵します。

---

## 設定とデプロイ

[本番環境のチェックリストとリリース条件](docs/PRODUCTION-READINESS.md)

POSIX シェルで、クイックスタートで生成した `my-service/` に移動します。
`my/service` のネイティブリリースをビルドし、ループバックで実行します。
モジュール名やビルドの出力先が異なる場合は、`moon build` が表示する実行ファイルの
パスを使ってください。

```bash
moon build . --target native --release
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT="${SHANHAI_PORT:-8080}" \
SHANHAI_MAX_CONNECTIONS=2048 \
  ./_build/native/release/build/my/service/service.exe
```

| 変数 | 意味 | 許容範囲 |
|---|---|---|
| `SHANHAI_HOST` | バインドアドレス | 空でない任意の文字列 |
| `SHANHAI_PORT` | バインドポート | `1..65535` |
| `SHANHAI_MAX_CONNECTIONS` | 接続数上限 | `>= 1` |
| `SHANHAI_HEAD_TIMEOUT_MS` | ヘッド期限 | `>= 1` |
| `SHANHAI_BODY_TIMEOUT_MS` | ボディ期限 | `>= 1` |
| `SHANHAI_IDLE_TIMEOUT_MS` | keep-alive アイドル期限 | `>= 1` |
| `SHANHAI_REUSE_PORT` | プロセス間のポート共有 | `1` または `true`。それ以外は false |
| `SHANHAI_SHUTDOWN_TIMEOUT_MS` | グレースフルドレインのハード期限 | `>= 0`。`0` で期限なし（既定 `30000`） |

**ワーカー。** MoonBit の非同期ランタイムはシングルスレッドかつ協調的で、1 プロセスが 1 コアを使います。`SHANHAI_REUSE_PORT=1` で N 個のプロセスが同じポートにバインドし、カーネルが接続を分散します。共有状態もロックも不要です。コアごとに 1 プロセスを実行してください。

コードでは `Config::from_env(base~)` が同じ変数を読み、不正な値には明確な `StartError` を送出します。

---

## 制限と既定値

どのパーサも明示的な制限を受け取ります。既定値はパッケージごとに一箇所にあります。

| 項目 | 既定値 | 出典 |
|---|---|---|
| リクエストヘッド | 16 KiB | `http.default_limits.head` |
| ヘッダフィールド数 | 100 | `http.default_limits.fields` |
| ヘッダ 1 行 | 8 KiB | `http.default_limits.line` |
| リクエストボディ（バッファ・ストリーミング共通） | 2 MiB | `server.default_body_limit` |
| ヘッド / ボディ / アイドル タイムアウト | 10 秒 / 30 秒 / 15 秒 | `server.Config` |
| WebSocket ペイロード | 64 KiB | `ws.frame.default_limits` |
| 最大接続数 | 1024 | `server.Config` |
| gzip 閾値 | 512 バイト | `middleware.CompressConfig` |

HTTP/1.x では、`Content-Length` がボディの上限を超えていれば、ヘッダだけで判定し、
`100 Continue` より前に `413` を返します。チャンク分割されたアップロードでは、
読み取りながらデコード済みの累計サイズを確認します。読み取り時の上限超過エラーが
そのまま伝播すると `413` を返します。上限はバッファリングとストリーミングの両方に
適用され、ルート登録時に `body_limit=` で上書きできます。

サイズ上限を超えるヘッドは `431`、期限を過ぎても完了しないヘッドは `408` です（何もバッファされていなければ静かにクローズされます）。`Content-Length` と `Transfer-Encoding` の両方でフレーミングされたメッセージは拒否されます。この曖昧さがリクエストスマグリングです。

---

## プロトコル対応

| バージョン | 状態 |
|---|---|
| HTTP/1.0 | 対応：既定でキープアライブ無効、コネクションクローズでボディを定界、チャンク伝送は行わない |
| HTTP/1.1 | 対応：チャンク、キープアライブ、パイプライン、`Expect: 100-continue` |
| HTTP/2 | TLS（ALPN `h2`）と平文（h2c）に対応。HPACK、フロー制御、`SETTINGS`/`GOAWAY`/`RST_STREAM` |
| HTTP/3（QUIC） | `libquiche` 経由の QUIC に対応。`aioquic` でエンドツーエンド検証済み |
| WebSocket | RFC 6455。`permessage-deflate`（RFC 7692）を含む |

対応と表示するのは、実クライアントに対するテストがあるバージョンだけです。HTTP/2 は毎回のプッシュで `curl --http2` と Python の `hyper-h2`、HTTP/3 は `aioquic` で検証します（ローカルでは実行可能。CI では `libquiche` を用意したランナーのみが実際に実行し、用意のないランナーでは `h3` ジョブが緑のまま終わるため HTTP/3 の証明にはなりません）。HTTP/1.x はスクリプト化トランスポートのドライバテストと生ソケットの DoS ハーネスで検証しています。`curl` は HTTP/2（TLS + ALPN）のパスでのみ使います。

---

## アーキテクチャ

```
             ┌──────────────────────────────────────────────┐
             │                  server/                     │
             │  TCP/TLS 受け付けループ · HTTP/1.x、2、3 ドライバ │
             └───────────────┬──────────────────────────────┘
                             │  Connection（バイトバッファ）
             ┌───────────────▼──────────────────────────────┐
             │                   http/                      │
             │  メソッド · ステータス · ヘッダ · 解析 · ボディ · │
             │  日付 · エンコード · URI                     │
             └───────────────┬──────────────────────────────┘
                             │  Request / Response
             ┌───────────────▼──────────────────────────────┐
             │                    web/                      │
             │  App · Route · Service · Layer · Extract ·   │
             │  Guard · HttpError · Response                │
             └───────┬──────────────────────────────┬───────┘
                     │                              │
        ┌────────────▼───────────┐      ┌───────────▼───────────┐
        │ router · files · ws ·  │      │ middleware · observe ·│
        │ sse · http2 · quic     │      │ util · cache          │
        └────────────────────────┘      └───────────────────────┘
```

階層は一方向です。`http` は `web` を知らず、`web` は `server` を知らず、ソケットを開くのは `server` だけです。上方向へのインポートはレビューで遮られます。純粋なパッケージ（`http`、`router`、`util`、`files`、`sse`、`template`、`http2`、`validation`、`web`、`i18n`、`resource`）は `wasm` にコンパイルできます。`ws` は `util/deflate`（zlib）に依存するため native 専用で、サーバーも native 専用です。

---

## パッケージ

| パッケージ | 内容 | 依存 |
|---|---|---|
| `http/` | HTTP/1.x ワイヤー型と純粋なコーデック：メソッド、ステータス、ヘッダ、ヘッド解析、ボディフレーミング、チャンク、HTTP 日付、Cookie、フォーム、マルチパート、パーセントエンコード、クエリ文字列 | util |
| `http2/` | HTTP/2 ワイヤープロトコル：HPACK（静的 + 動的 + Huffman）、フレーミング、フロー制御、ストリーム状態 | util |
| `router/` | パターンコンパイル（`/users/{id}`、`/files/{path:*}`）と優先順位付きルートテーブル | 標準ライブラリのみ |
| `util/` | 時計、ランダムトークン、SHA-1/256、HMAC、PBKDF2、scrypt、パスワードハッシュ、deflate、リクエストスコープ拡張 | 標準ライブラリのみ |
| `web/` | フレームワーク層：`App`、`Route`、`Service`、`Layer`、エクストラクタ、ガード、`HttpError`、`Response` | http、router、util |
| `server/` | 非同期 TCP/TLS 受け付けループと HTTP ドライバ（1.x、2、3）。キープアライブ、パイプライン、制限 | http、http2、quic、web、server/tls、util |
| `server/tls` | サーバー側 TLS：メモリ BIO で駆動する自己完結の OpenSSL バインディング | http + C スタブ |
| `files/` | 静的ファイル配信：レンジ、ETag、条件付きリクエスト、一覧、トラバーサル対策 | http、web、util |
| `resource/` | 埋め込みリソースパック：エントリ表、ビルドダイジェスト、`files` の意味論を再利用するハンドラ | files、http、web、util |
| `ws/` | WebSocket：フレームコーデック、ハンドシェイク、メッセージ組み立て、ping/pong、クローズ、`permessage-deflate` | http、web、util |
| `sse/` | Server-Sent Events フレーミングとストリーミングライター | http、web |
| `middleware/` | ログ、CORS、gzip、セッション、セッションストア、セキュリティヘッダ、CSRF、Bearer 認証 | http、web、util、cache |
| `observe/` | メトリクスレジストリ（Prometheus テキスト、OTLP エクスポート、メトリクスミドルウェア）と、有界スパンバッファを備えた W3C/OTLP トレーシング | web、util |
| `i18n/` | `Accept-Language` ネゴシエーション、フォールバック付きメッセージカタログ、リクエストスコープのロケールレイヤー | http、web、util |
| `db/` | SQL：`dlopen` SQLite ドライバ、移植可能な `Value`、トランザクション、プール、型付き行、マイグレーション | util + C スタブ |
| `db/postgres/` | PostgreSQL ワイヤープロトコル：MD5 と SCRAM-SHA-256 認証、シンプルクエリと拡張クエリ、SQLSTATE エラー | db、util |
| `db/mysql/` | `dlopen` した `libmariadb` 経由の MySQL/MariaDB。テキストプロトコル、値は常にエスケープ | 標準ライブラリ + C スタブ |
| `redis/` | 純粋 MoonBit の Redis クライアント：RESP コーデック、型付きコマンド、プール | 標準ライブラリ |
| `cache/` | 容量上限付き LRU と Redis バックエンド、`get_or_load` を備えたキャッシュ trait | redis、util |
| `storage/` | オブジェクトストレージ：ローカルバックエンドと S3 クライアント（SigV4、マルチパート、署名付き URL） | http、util |
| `template/` | 既定でエスケープする HTML レンダリング | 標準ライブラリのみ |
| `validation/` | プレーンな関数としての値ルール：`Violation` レコードとバージョン付き `422` エンベロープ | 標準ライブラリのみ |
| `client/` | プーリング、リダイレクト、Cookie を備えた HTTP クライアント | util |
| `quic/` | QUIC 上の HTTP/3：`libquiche` バインディングと自己完結の UDP ソケット | 実行時に libquiche |
| `integrations/` | 互いにインポートできない層の間の継ぎ目。ドライバとプールのエラーを HTTP へ写像する | db、db/mysql、db/postgres、web |

各パッケージには `moon doc` がレンダリングする `README.mbt.md` があり、そのパッケージの公開サーフェスを知る最初の場所です。

---

## サンプル

| サンプル | 示す内容 |
|---|---|
| `examples/hello` | テキストルートと、パスパラメータを持つ JSON ルート |
| [`examples/tasks`](examples/tasks/README.md) | 認証付き JSON CRUD、型付き SQLite アクセス、マイグレーションとヘルスチェック |
| `examples/https` | PEM 証明書で TLS 上の同じサービスを提供 |
| `examples/middleware` | ログ、CORS、圧縮、セッション、メトリクス |
| `examples/websocket` | `permessage-deflate` 付きエコーサーバー |
| `examples/h2` | 平文 HTTP/2 と多重化 |
| `examples/h3` | QUIC 上の HTTP/3 |
| `examples/vhost` | 仮想ホスト：1 つの TLS リスナーで 2 つの名前を提供し、ホストごとの証明書（SNI）と `HostGuard` ルートグループを使う |
| `examples/storage` | `&Storage` 依存を注入したオブジェクトストレージ |
| `examples/demo-notes` | 公開 API だけで組んだセッションログイン、HTML ページ、ルートグループ配下の JSON API |
| `examples/resource_demo` | バイナリに埋め込んだアセットを `pack_handler` で配信し、`verify` モードを持つ |

`moon run examples/<name> --target native` で実行できます。

---

## テストと品質ゲート

```bash
moon test   --target native
moon test   --target native --release
moon check  --target native --deny-warn
moon check  --target wasm --deny-warn
moon fmt --check
python3 scripts/load/tasks_smoke.py   # 生成したバックエンドをビルドして検証
```

CI が強制するのはユニットテストだけではありません。

- **ドキュメントゲート。** README と `docs/` のコンパイル可能なすべてのコードブロックは `examples/doc_snippets` に鏡像化されているので、ドキュメントが API から外れるとビルドが失敗します。
- **バイト一致のコーデックテスト。** パーサはシリアライズ後のバイトに対して断言し、すべてのパーサは都合の悪い境界で分割した入力を与えられます（`Incomplete` を返し、誤った答えは決して返さない）。
- **スクリプト化トランスポート。** 実際の接続ループをメモリ上のバイトキューで駆動し、キープアライブ、パイプライン、チャンクボディ、`400` を網羅します。
- **相互運用ジョブ。** HTTP/2 は `curl` と `hyper-h2`、WebSocket は Python の `websockets` ライブラリ、HTTP/3 はランナーが `libquiche`（`SHANHAI_QUICHE_LIB`）を用意した場合に `aioquic`。ライブラリがない場合、HTTP/3 ジョブはパスではなくスキップを報告します。
- **DoS 耐性。** スモークハーネスがゆっくり滴るヘッド、停滞したボディ、アイドル接続を開き、正常なリクエストが依然 `200 OK` を受けることを断言します。

---

## actix-web からの移行

| actix-web | Shanhai |
|---|---|
| `#[get("/")]` | `app.get("/", handler)`（マクロなし。MoonBit にマクロはない） |
| `Handler<Args>` + `web::Path<T>` | 単一のハンドラ形。`req.param` / `param_typed` |
| `web::Json<T>` | `let v : T = req.json()` |
| `App::data::<T>()` | `&Deps` パラメータによるルートファクトリ |
| `wrap(mw)` | `wrap(layer)`、最外側が先 |
| `awc` | `shanhai/client` |

ハンドラモデルが異なる理由は [docs/EXTRACTORS.md](docs/EXTRACTORS.md)、階層グラフとリクエストライフサイクルは [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) を参照してください。

---

## コントリビュート

まず [CONVENTIONS.md](CONVENTIONS.md) を読んでください。短く、そして強制されます。最も驚かれるルールは **サードパーティ MoonBit パッケージの禁止** です。標準ライブラリに欠けているものがあれば、ここで実装し、別途アップストリームへの提案を行ってください。

Pull Request を出す前に:

```bash
moon fmt --check
moon check --target native --deny-warn
moon test  --target native
```

完全なワークフローは [CONTRIBUTING.md](CONTRIBUTING.md)、セキュリティポリシーは [SECURITY.md](SECURITY.md) を参照してください。

---

## ロードマップ

1.0 は HTTP/1.0 から HTTP/3、WebSocket 圧縮、HTTP クライアント、SQLite/PostgreSQL/MySQL、Redis、キャッシュ、マイグレーション、S3 ストレージ、OpenTelemetry、パスワードハッシュを搭載しています。段階的計画と意図的に延期した項目（プロシージャマクロのルーティング、汎用 `Handler<Args>`、actor 統合、OpenAPI 生成）は [docs/ROADMAP.md](docs/ROADMAP.md) を参照してください。

関連ドキュメント:

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — 階層グラフ、リクエストライフサイクル、主要な型。
- [docs/PROTOCOL.md](docs/PROTOCOL.md) — 正確な HTTP、WebSocket、TLS の振る舞い。
- [docs/EXTRACTORS.md](docs/EXTRACTORS.md) — `Handler<Args>` なしでの抽出。
- [docs/DATABASE.md](docs/DATABASE.md) — ドライバの形、プール、キャッシュ、マイグレーション。
- [docs/PERFORMANCE.md](docs/PERFORMANCE.md) — 実測スループットと予算。
- [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md) — バージョニングとプラットフォーム対応。

### エディタとエージェントのサポート

リポジトリは `skills/` に 3 つのスキルと Claude Code のプラグインマニフェストを同梱しています。

| スキル | 使う場面 |
|---|---|
| `shanhai-web-framework` | サービスの構築：ルート、ミドルウェア、TLS、静的ファイル |
| `shanhai-router` | ルートがマッチしない、または優先順位の疑問 |
| `shanhai-testing` | Shanhai のテストを書く、または修正する |

---

## ライセンス

Apache-2.0。[LICENSE](LICENSE) を参照してください。
