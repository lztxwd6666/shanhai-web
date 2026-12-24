# 山海 Shanhai

![Shanhai：MoonBit 向け Web フレームワーク](docs/assets/readme-hero.svg)

**MoonBit のための Web フレームワーク。HTTP/1.0 から HTTP/3、WebSocket、SSE、TLS、SQL、Redis、S3 互換ストレージ、HTTP クライアントまでを 1 つのリポジトリに収め、MoonBit の依存は `moonbitlang/core` だけです。**

[![version](https://img.shields.io/badge/version-0.4.0-blue)](CHANGELOG.md)
[![license](https://img.shields.io/badge/license-Apache--2.0-green)](LICENSE)
[![targets](https://img.shields.io/badge/targets-native%20%7C%20wasm-lightgrey)](docs/COMPATIBILITY.md)
[![CI](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml/badge.svg)](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml)

[English](README.md) · [简体中文](README.zh.md) · **日本語**

Shanhai（山海）は MoonBit で書かれた native 優先の Web フレームワークです。ルーター、ミドルウェア、TLS、プロトコルドライバー、SQL と Redis のクライアント、オブジェクトストレージ、可観測性、HTTP クライアントは `lztxwd6666/shanhai-web` にあり、`moonbitlang/core` 以外の MoonBit パッケージは使っていません。

コードには一貫した方針が二つあります。ワイヤフォーマットのコーデックはバイト配列に対する通常の関数で、TCP・TLS・プロセス内テスト・スクリプト化トランスポートで同じパーサーを使います。そして、ドキュメントに書かれた機能は検証可能であること。コーデックのテストは具体的なバイトを検証し、プロトコルの振る舞いは独立した実装と突き合わせ、カバレッジ・性能・リリースのチェックは CI で実行します。

## 概要

| | |
|---|---|
| 言語 | MoonBit（安定版ツールチェーン） |
| MoonBit の依存 | `moonbitlang/core` のみ |
| プロトコル | HTTP/1.0、HTTP/1.1、HTTP/2（ALPN と h2c）、QUIC 上の HTTP/3、WebSocket、SSE |
| データとストレージ | SQLite、PostgreSQL、MySQL/MariaDB、Redis、LRU/Redis キャッシュ、ローカルおよび S3 互換オブジェクトストレージ |
| Native ターゲット | Linux。システムライブラリは `dlopen` で読み込み（OpenSSL、SQLite、`libmariadb`、`libquiche`、zlib） |
| Wasm パッケージ | `cache`（プロセス内 LRU のみ）、`http`、`http2`、`router`、`util`、`files`、`sse`、`template`、`validation`、`web`、`testkit`、`i18n`、`resource`、`openapi` |
| Wasm-GC | [`http`、`http2`、`router`、`validation`](docs/COMPATIBILITY.md#platform-support)。ソケットサーバーは非対応 |
| パッケージ | [パッケージごとの安定性](docs/COMPATIBILITY.md#stability-by-package) |
| テスト結果 | [コミットごとの native・Wasm・実サービスの検証結果](#コミットごとのテスト結果) |
| 配布 | mooncakes.io `lztxwd6666/shanhai-web` · ソース tag / checkout · Apache-2.0 |

## コア特性

### プロトコルスタックをリポジトリ内に持つ

HTTP/1.0、HTTP/1.1、HTTP/2（HPACK、フレーミング、フロー制御。ALPN と事前知識ベースの h2c に対応）、QUIC 上の HTTP/3、`permessage-deflate` 付き WebSocket、SSE。HTTP の下層にはチャンク符号化、HTTP-date パース、Cookie、multipart、URI 処理、ルーティング、JSON、OpenSSL のメモリ BIO を使った TLS があります。土台にある MoonBit パッケージは標準ライブラリだけです。

### コーデックと I/O を分ける

`http`、`router`、`http2`、`ws`、`sse` はソケットを開きません。ドライバーがバイト列を渡し、テストもバイト配列を渡します。あらゆる境界で分割した入力も含み、その場合パーサーは当てずっぽうではなく「まだ不完全」と答える必要があります。`server.ScriptedTransport` はメモリ上のキューで実際の HTTP/1.1 接続ループを動かし、TestKit はポートを開かずにアプリへリクエストを送れます。

### 独立した実装と突き合わせて検証する

HTTP/2 は curl/nghttp2 と hyper-h2、WebSocket は Python の `websockets`、HTTP/3 は `aioquic` と `libquiche`、TLS は curl・Node.js・OpenSSL、デフォルトクライアントは独立した Node.js の HTTP/2 サーバーとプロキシ fixture で検証します。DoS スモークテストは、実行中のサーバーに対して遅いリクエストヘッダー、停滞したボディ、アイドル接続を開き、通常のリクエストは 200、途中のリクエストは 408、アイドル接続は静かに閉じられることを確認します。

### 型付きデータ層と、はっきりした境界

SQLite、PostgreSQL、MySQL/MariaDB は型付きテーブル宣言、CRUD の意味論、トランザクションハンドラー、スキーマコード生成を共有します。共通の `@db.Filter` ビルダーで SELECT/UPDATE/DELETE の述語を組み立てられ、3 バックエンドの型付きテーブルはすべて `list_filter`/`count_filter`/`update_filter`/`delete_filter` を備えます。共通クエリビルダーは条件付き集計カウント、フィルター付きエイリアス `LEFT JOIN`、2 つの射影を組み合わせる `UNION ALL` にも対応します。SQLite は生成された 2 整数複合キーモデルと、セーブポイント内での明示的なコミット/ロールバック判断も提供します。MySQL はさらに型付きバインディング、バイナリ列デコード、共通レンダラーによる live codegen を提供します。PostgreSQL は v3 ワイヤプロトコル（SCRAM-SHA-256、拡張クエリ、TLS）を実装します。バックエンドが 1.x で対応できないこと——MySQL の `update_get`/`delete_get`/`insert_get_atomic`、マイグレーション実行 runner——は境界をドキュメントに書き、擬似的な API は用意しません。Redis、LRU/Redis キャッシュ、ローカル/S3 互換ストレージ（SigV4、マルチパート、署名付き URL）が SQL ドライバーと並びます。

### 運用とセキュリティを標準装備

サーバーはヘッダー・ボディ・アイドルの各デッドライン、ボディサイズとヘッダー数/バイト数の上限、HTTP/1.x・HTTP/2 `GOAWAY`・WebSocket close 1001 のグレースフルドレインを備え、HTTP/3 はシャットダウン時に UDP ソケットを解放します。可観測性は JSON アクセスログ、Prometheus メトリクス、レイテンシヒストグラム、W3C `traceparent` span、メトリクス・トレース・有界アクセスログの OTLP/HTTP エクスポートを含みます。ミドルウェアはセキュリティヘッダー（明示的な `security_headers()`）、CORS、gzip、署名付きセッションとサーバーサイドセッション、CSRF、Bearer と HS256 JWT 認証、トークンバケットと Redis 固定ウィンドウのレート制限、i18n を提供します。

### デフォルトクライアントは HTTP/2 を多重化し、ワンショット API は明示的なまま

`Client::send` 上の条件を満たす検証済み HTTPS リクエストは、origin と信頼設定ごとに 1 本の HTTP/2 接続を共有します。ストリームとウィンドウの上限、フロー制御クレジット、PING、GOAWAY ドレイン、RST_STREAM、trailer、キャンセル時のリセット、アイドルプローブ、プールの後始末に対応します。有界なデフォルト形状には条件付き GET/HEAD、レンジ（強い ETag の `If-Range` を含む）、バッファ付き `PATCH`/`PUT`、ボディなし `DELETE`、0 バイト `POST`、リクエストごとの jar Cookie が含まれます。`send_h2_upload` はフロー制御のバックプレッシャー付きでリクエストボディをストリーム送信し、一時停止した producer を待たずに最終レスポンスを早く返せます。`proxy_auth` はプロキシリクエストにだけ Basic 認証情報を付けます。`consume_sse` は凍結されたプレーン HTTP/1.1 の `consume_sse_once` 応答境界に検証済み HTTPS を追加し、`consume_sse_batches` は呼び出し側が確認する有限バッチを調整します。明示的な `send_https2_once`、`http2_get_once*`、フォワードプロキシの `exchange_once*` は呼び出し側が所有する境界のままです。

### WebSocket と SSE に所有型のクライアント経路を用意

凍結された低水準 `ws` ヘルパーは変わりません。追加の実験的 `ws.ClientSession` は、信頼されたプレーン接続または検証済み WSS 接続を所有し、受信フラグメントを組み立て、有界のフラグメント付きテキスト/バイナリを送信し、Ping/Pong 中も待機メッセージを保持し、順序付きサブプロトコルを提示し、ステートレス `permessage-deflate` を明示的に要求できます。

SSE を 1 応答だけ読むには `consume_sse_once` または `consume_sse`、呼び出し側でバッチごとに確認するには `consume_sse_batches` を使います。HTTP 200 の応答が正常に終了した後、同じ URL に自動で再接続するには [`Client::subscribe_sse`](examples/sse_client/README.md#bounded-automatic-reconnect) を使います。応答回数と全体の制限時間は設定値に従い、204 で終了します。通信エラー時は再試行しません。

## クイックスタート

安定版の MoonBit ツールチェーンと、native ターゲット用の C ツールチェーンが必要です。機能ごとの依存ライブラリは
[プラットフォームとシステムライブラリ要件](docs/COMPATIBILITY.md) を参照してください。

```sh
git clone https://github.com/lztxwd6666/shanhai-web.git
cd shanhai-web
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 moon run examples/hello --target native
```

別のターミナルで:

```console
$ curl http://127.0.0.1:8080/
hello, 山海
$ curl http://127.0.0.1:8080/users/42
{"id":"42","greeting":"welcome"}
```

### 自分のバックエンドを作る

**最小構成のサービス：** Python も SQLite も使わない単体アプリを生成します。同じポートで動かす前に hello サーバーを停止してください。

```sh
sh scripts/new-project.sh ../my-service my/service
cd ../my-service
moon check . --target native --frozen
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 moon run . --target native
```

**Tasks API：** SQLite マイグレーション、バリデーション、ページング、JSON ログ、ヘルスチェックを含む一通り揃ったスターターは
[Tasks ガイド](examples/tasks/README.md) を参照してください。完全なソース checkout で、Python 3 とシステムの SQLite ライブラリを使って生成・実行します。ここでも 8080 ポートを使っている既存のサービスを先に停止してください:

```sh
python3 scripts/new.py ../my-api
cd ../my-api
moon test cmd/main --target native
TASKS_TOKEN="$(cat .local-token)" SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 \
  moon run cmd/main --target native
```

`http://127.0.0.1:8080/readyz` で readiness を確認できます。ガイドには作成から読み取りまでの一連の流れがあります。`.local-token` は秘密に保ち、デプロイ時には別のシークレットを使ってください。

### 既存プロジェクトで使う

mooncakes.io から公開モジュールをインストールします:

```sh
moon add lztxwd6666/shanhai-web
```

`moon.mod` に同じ依存を直接追加することもできます:

```text
import {
  "lztxwd6666/shanhai-web@0.4.0",
}
```

パッケージは `lztxwd6666/shanhai-web/...` の下からインポートします（例: `lztxwd6666/shanhai-web/web`）。`moon add` はレジストリから現在のリリースを選びます。上の明示バージョンはこのチェックアウトに対応しています。

ローカルのソース checkout に対して開発する場合は、`moon.work` に自分のアプリと Shanhai のソース checkout の両方を列挙し、上記の `moon.mod` の依存宣言は残してください。ワークスペースのメンバー指定はローカルソースを選びますが、アプリの依存関係を宣言するものではありません。兄弟ディレクトリの構成では、最小サービスの生成器は次のように書きます:

```text
members = [".", "../shanhai-web"]
```

相対メンバーは workspace ファイルの位置から解決されます。移動するときは兄弟ディレクトリも一緒に移動するか、checkout のメンバーを更新してください。兄弟でない配置やエスケープが必要な checkout 名では、生成器は Moon の絶対パスを使います。インポートと native 実行ファイルの宣言は
[hello のパッケージマニフェスト](examples/hello/moon.pkg) を参照してください。

## サービスを書く

[hello の例](examples/hello/main.mbt) は同じ app にテキストのルートと JSON のルートを登録します。エントリーポイントの全体は次のとおりです:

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

ルート登録とミドルウェアのラップは app を返します。呼び出しをチェーンしても、返り値を変数に保持しても構いません。ハンドラーはリクエストを受け取り、エラーを送出できます。エクストラクターがパス、クエリ、ボディのデータを読み取ります。ハンドラーが `HttpError` を送出すると、`Service::call_or_error` が対応する HTTP レスポンスに変換します。

ミドルウェアはレイヤーの並びで、最初の `wrap` が最も外側になります:

```moonbit
app
.wrap(@mw.security_headers())
.wrap(@mw.logger())
.wrap(@mw.cors(config=@mw.CorsConfig::permissive()))
.wrap(@mw.compress())
.wrap(@observe.metrics(registry))
```

ここで `@mw` は `lztxwd6666/shanhai-web/middleware`、`registry` は `@observe.Registry` です。ミドルウェア一覧、エクストラクター、エラー変換は
[web/README.mbt.md](web/README.mbt.md)、[docs/EXTRACTORS.md](docs/EXTRACTORS.md)、
[docs/PROTOCOL.md](docs/PROTOCOL.md) に説明があります。

![リクエストの流れ：プロトコルドライバー、ルートマッチング、ミドルウェアとハンドラー、レスポンス](docs/assets/readme-request-flow.svg)

プロトコル処理は [server](server/README.mbt.md)、アプリケーションのディスパッチは
[`web`](web/README.mbt.md) にあります。レイヤーの境界とリクエストのライフサイクルは
[アーキテクチャガイド](docs/ARCHITECTURE.md) を参照してください。

## 機能一覧

| 領域 | 提供する機能 | 参照先 |
|---|---|---|
| ルーティング | 静的、`{param}`、`{path:*}`、閉じた `{id:\d+}` / `{name:\w+}` セグメント。静的優先の決定的な優先順位、`Allow` 付き 405、自動 OPTIONS、名前付きルートと逆引き URL、任意の末尾スラッシュリダイレクト、完全一致ホストの仮想ホスト | [Router](router/README.mbt.md) · [Web API](web/README.mbt.md) · [正規化パス](docs/ROUTING-CANONICALIZATION.md) |
| リクエストと検証 | ハンドラー `async (Request) -> Response`（エラー送出可）、型付きパス/クエリ/フォーム/multipart/JSON エクストラクター、バージョン付き 422 エンベロープの共有 JSON・URL エンコードフォーム検証契約（closed オブジェクトとルートルールを含む）、明示的な OpenAPI 3.0.3 名前付きルートメタデータ（スキーマコンポーネント、media、レスポンスヘッダー、レスポンスリンク、ルートカバレッジ監査に対応） | [Extractors](docs/EXTRACTORS.md) · [Validation](validation/README.mbt.md) · [OpenAPI](openapi/README.mbt.md) |
| ミドルウェア | セキュリティヘッダー、アクセスログ（テキスト/JSON/OTLP）、CORS、gzip、署名付きセッションとサーバーサイドセッション、CSRF、Bearer と HS256 JWT 認証、ポリシー合成、トークンバケットと Redis 固定ウィンドウのレート制限、i18n、リクエスト ID、メトリクス、トレーシング、ETag 再検証 | [Middleware](middleware/README.mbt.md) · [Authentication](docs/AUTHENTICATION.md) |
| ファイル・テンプレート・i18n | ETag、条件付きリクエスト、レンジリクエスト、1 MiB 超のストリーミング、ディレクトリトラバーサル防御付きの静的ファイル。バイナリに埋め込むリソースパック。エスケープ安全なプログラム的テンプレート。BCP 47 の言語ネゴシエーション | [Files](files/README.mbt.md) · [Resource](resource/README.mbt.md) · [Template](template/README.mbt.md) · [i18n](i18n/README.mbt.md) |
| データとストレージ | SQLite、PostgreSQL、MySQL/MariaDB の型付きテーブル、共通フィルター、条件付き集計、フィルター付きエイリアス join、`UNION ALL` の合成、SQLite 複合キーモデル、読み取り専用ビューデコーダー、セーブポイント判断、トランザクション、スキーマコード生成とマイグレーションツール（実行 runner は SQLite/PostgreSQL、3 バックエンドとも読み取り専用プレビュー）。Redis RESP、LRU/Redis キャッシュ、ローカルと S3 互換ストレージ | [データベースガイド](docs/DATABASE.md) · [Storage](storage/README.mbt.md) |
| 可観測性 | Prometheus テキストメトリクス、レイテンシヒストグラム、構造化ログ、W3C traceparent span、メトリクス・トレース・有界アクセスログの OTLP/HTTP エクスポート | [Observability](observe/README.mbt.md) · [パフォーマンス](docs/PERFORMANCE.md) |
| クライアント | プール付き HTTP/1.1、多重化された検証済み HTTPS/2、有界な条件付き・レンジ・各メソッドのリクエスト、ストリーミングアップロード、Basic プロキシ認証、単一応答と有限バッチの SSE、WebSocket 原語と実験的な所有型セッション | [HTTP クライアント](client/README.mbt.md) · [クライアント境界](docs/COMPATIBILITY.md#client-transport-boundaries) |
| 運用 | タイムアウト、ルートごとのボディ上限、ヘッダーとメッセージの上限、グレースフルシャットダウン、`SO_REUSEPORT` ワーカー、環境変数設定、TLS 証明書のライブリロード | [Server](server/README.mbt.md) · [本番向けチェックリスト](docs/PRODUCTION-READINESS.md) |

## テスト

ルート、ミドルウェア、レスポンスは [TestKit](docs/TESTING.md) でプロセス内からテストできます:

```moonbit
async test "a new widget returns JSON" {
  let app = @web.App::new().post("/widgets", req => {
    let count : Int32 = req.json()
    @web.Response::json(count + 1).status(201)
  })
  let response = @testkit.TestRequest::new(@http.Post, "/widgets")
    .with_json(@json.parse("4"))
    .send(app)
  assert_eq(response.status(), 201)
  assert_eq(response.header("content-type"), Some("application/json"))
  assert_eq(response.json(), @json.parse("5"))
}
```

[docs/TESTING.md](docs/TESTING.md) のとおりにテストパッケージを作り、
`moon test widget_tests --target native --deny-warn` を実行します。ワイヤ層では
`server.ScriptedTransport` がスクリプト化したバイト列から実際の接続ループを動かし、プロトコルと外部提供者のチェックは実在のピアに対して行います。

リポジトリのゲート:

```sh
moon fmt --check
moon check --target native --deny-warn
moon check --target wasm --deny-warn
moon test --target native
moon test --target native --release
moon test --target wasm
python3 scripts/load/tasks_smoke.py
```

単体テストのほかに、CI は独立実装との相互運用（curl、hyper-h2、Python `websockets`、aioquic、Node HTTP/2 とプロキシ fixture）、バイト単位のコーデックと切り詰めテスト、決定的なパーサー fuzz テスト、DoS スモークテスト、[カバレッジの絶対下限](scripts/ci/coverage-absolute.txt)と[パッケージ別回帰ベースライン](scripts/ci/coverage-baseline.txt)、比率ベースの性能ゲート、リリース dry-run、契約ゲートを実行します。

### コミットごとのテスト結果

`git rev-parse --short HEAD` でコミットを確認し、対応する [CI の実行記録](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml) を開きます。
`check (ubuntu-latest)` の `Tests (debug)` と `Tests (wasm)` のログで、native と Wasm のテスト件数をそれぞれ確認できます。
実際のデータベースを使った結果は同じ実行の `database drivers (live)` で確認してください。スキップやキャンセルは合格ではありません。

## サンプル

| サンプル | 内容 |
|---|---|
| [Hello](examples/hello) | テキスト、JSON、パスパラメーター |
| [Tasks](examples/tasks/README.md) | SQLite とヘルスチェックを備えた生成 JSON CRUD バックエンド |
| [Demo notes](examples/demo-notes/README.md) | セッションログイン、HTML 一覧、JSON 詳細、ルートグループ |
| [Catalog view](examples/catalog_view) | サーバー描画のカタログ検索、比較フォーム、末尾スラッシュリダイレクト、条件付き HTML/テキストプレビュー |
| [Middleware](examples/middleware) | ログ、CORS、圧縮、セッション、メトリクス、ETag 再検証 |
| [WebSocket](examples/websocket) · [WS client probe](examples/ws_client_probe) | `permessage-deflate` 付きエコーサーバー。WS/WSS 上の所有型クライアントヘルパーと `ClientSession`（サブプロトコル・圧縮を含む） |
| [SSE client](examples/sse_client) | プレーン HTTP と検証済み HTTPS での単一応答 SSE、および呼び出し側が確認する有限バッチ |
| [HTTPS](examples/https) · [Virtual hosts](examples/vhost) | PEM ファイルによる TLS、ホスト別証明書とルートグループ |
| [HTTP/2](examples/h2) · [HTTP/3](examples/h3) · [ALPN client](examples/alpn_client) | 平文 HTTP/2、QUIC 上の HTTP/3、デフォルトクライアントによる HTTPS GET/POST |
| [MySQL table](examples/mysql_table) · [MySQL bytes](examples/mysql_bytes) · [MySQL transactions](examples/mysql_transaction) | MySQL/MariaDB 向けの型付き CRUD、バイナリ列デコード、リクエストトランザクション |
| [SQLite reports](examples/sqlite_job_counts) | 条件付きカウント、フィルター付きエイリアス `LEFT JOIN`、`UNION ALL` レポート、トランザクション化された在庫更新 |
| [SQLite migrations](examples/sqlite_migrations) · [SQLite model](examples/sqlite_model) | マイグレーションのプレビュー/巻き戻しと生成された型付きモデル |
| [Storage](examples/storage) | `Storage` trait 越しのオブジェクトストレージ（有界な multipart プレビューを含む） |
| [Resource demo](examples/resource_demo) | バイナリに埋め込まれたアセット |
| [OTLP access logs](examples/otlp_access_logs) | 対応する server span とともにエクスポートする有界アクセスログバッチ |
| [OpenAPI fixture](examples/openapi_fixture) | 名前付きルートの OpenAPI ドキュメント、ライブ検証、multipart アップロード、コレクション操作 |

## 実行とデプロイ

サーバーは **native** ターゲットで動きます。`http`、`router`、`web`、`testkit` を含む一部のライブラリは
**Wasm** にも対応しますが、ソケットサーバーは含みません。プラットフォームを選ぶ前に
[互換性マトリクス](docs/COMPATIBILITY.md) を確認してください。

| トランスポート | 参照先 |
|---|---|
| HTTP/1.x | [Server と設定](server/README.mbt.md) |
| HTTP/2（TLS または平文 h2c） | [HTTP/2](http2/README.mbt.md) · [TLS](server/tls/README.mbt.md) |
| QUIC 上の HTTP/3 | [QUIC](quic/README.mbt.md)（`libquiche` が必要） |
| WebSocket と SSE | [WebSocket](ws/README.mbt.md) · [SSE](sse/README.mbt.md) |

生成したアプリでは `moon build . --target native --release` でビルドします。最小サービス `my/service` の native リリースは
`./_build/native/release/build/my/service/service.exe` です。パスはモジュール名とビルドディレクトリによって変わります。環境に合わせてホストとポートを指定してください。たとえばこのスターターをループバックで動かすには:

```sh
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 \
  ./_build/native/release/build/my/service/service.exe
```

TLS、SQLite、MariaDB、QUIC、zlib のネイティブライブラリはビルド時にリンクせず、実行時に `dlopen` で読み込みます。サポートする TLS プロバイダーは Linux OpenSSL 3.x で、Ubuntu 22.04 と 24.04 で検証しています。

デプロイ前に[タイムアウトとグレースフルシャットダウン](server/README.mbt.md)、
[ワイヤ動作と上限](docs/PROTOCOL.md)、[本番向けチェックリスト](docs/PRODUCTION-READINESS.md) を確認してください。HTTP/1.x のデフォルトのボディ上限は 2 MiB で、ルートごとに上書きできます。セキュリティヘッダーは自動では付きません。`security_headers()` をラップするか、独自のポリシーを書いてください。[パフォーマンス計測](docs/PERFORMANCE.md) が示すのはワークロードと環境であり、デプロイ容量の保証ではありません。

## 1.x の境界

境界は意図的に決めてあり、[COMPATIBILITY.md](docs/COMPATIBILITY.md) に記録しています:

- 配布は mooncakes.io の `lztxwd6666/shanhai-web`、およびソース tag または checkout で行います。
- native でサポートする OS は Linux だけです。一部のライブラリパッケージは Wasm でコンパイル・実行できますが、ソケットサーバーは含みません。
- ルートは明示的に登録します。MoonBit にはユーザー定義の属性マクロがないため、OpenAPI ドキュメントはハンドラーのリフレクションではなく、明示的な名前付きルートメタデータから作ります。
- 組み込み認証は Basic、Bearer、HS256 の `jwt_hs256` までです。JWKS/RS256、OIDC discovery、OAuth2 のフローはアプリケーションの verifier か外部ゲートウェイに任せます。
- MySQL の `update_get`、`delete_get`、`insert_get_atomic`、マイグレーション実行 runner は 1.x では未対応です。in-place CLI マイグレーション、汎用 down migration、ゼロダウンタイムの dev runner は 1.x の非目標です。SQLite は preview、freshness チェック、レビュー付きの new-copy リハーサルに対応し、1 回の構造化された逆リネームまたは逆インデックス削除も含みます。
- 凍結された WebSocket クライアントヘルパーは呼び出し側が所有する原語のままです。実験的な `ws.ClientSession` は所有型のプレーン/WSS セッション、有界フラグメント、Ping/Pong、サブプロトコル提示、ステートレス permessage-deflate を追加しますが、1.x の安定性保証には含まれません。`consume_sse` は凍結されたプレーン HTTP/1.1 の `consume_sse_once` 境界に検証済み HTTPS を追加し、`consume_sse_batches` は呼び出し側が確認する有限バッチを調整します。どちらも自動再接続やプロキシは行いません。actor システム、バックグラウンドジョブキュー、gRPC/WebTransport、HTTP/3 クライアント、SQL Server/Oracle ドライバーはありません。

## ドキュメントとコントリビュート

まず[ドキュメント索引](docs/README.md)から始め、目的に合わせて以下を参照してください:

- 構築とテスト: [テスト](docs/TESTING.md) · [Extractors](docs/EXTRACTORS.md) · [データベース](docs/DATABASE.md) · [OpenAPI](openapi/README.mbt.md) · [認証](docs/AUTHENTICATION.md) · [セキュリティ行列](docs/SECURITY-MATRIX.md)
- 開発とデプロイ: [開発ループ](docs/DEVELOPMENT-LOOP.md) · [本番向けチェックリスト](docs/PRODUCTION-READINESS.md) · [Linux サービス](docs/DEPLOY-LINUX.md) · [コンテナー](docs/DEPLOY-CONTAINER.md) · [リリース](docs/RELEASING.md)
- リファレンス: [アーキテクチャ](docs/ARCHITECTURE.md) · [プロトコル詳細](docs/PROTOCOL.md) · [互換性](docs/COMPATIBILITY.md) · [パフォーマンス](docs/PERFORMANCE.md) · [ロードマップ](docs/ROADMAP.md) · [変更履歴](CHANGELOG.md) · [セキュリティポリシー](SECURITY.md) · [エディターとエージェント向けスキル](skills)

変更を送る前に [CONTRIBUTING.md](CONTRIBUTING.md) と [CONVENTIONS.md](CONVENTIONS.md) を読んでください。MoonBit の依存は標準ライブラリに留めます。アプリケーションのテストには [TestKit](docs/TESTING.md) を使い、ワイヤプロトコルや実サービスは別の統合テストで確認します。

```sh
moon fmt --check
moon check --target native --deny-warn
moon test --target native
```

## ライセンス

[Apache-2.0](LICENSE)。
