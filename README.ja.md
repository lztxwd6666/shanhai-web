# 山海 Shanhai

![山海：MoonBit 向け Web フレームワーク。HTTP/1.0 から HTTP/3、WebSocket、SSE、TLS、SQL、Redis、S3 互換ストレージ、HTTP クライアントを 1 リポジトリに収録](docs/assets/readme-hero.svg)

**[MoonBit](https://www.moonbitlang.com/) のための Web フレームワーク。HTTP/1.0 から HTTP/3、WebSocket、SSE、TLS、SQL、Redis、S3 互換ストレージ、HTTP クライアントまでを 1 つのリポジトリに収め、MoonBit の依存は `moonbitlang/core` だけです。**

[![モジュールバージョン](https://img.shields.io/badge/version-0.5.0-blue)](CHANGELOG.md)
[![ライセンス：Apache 2.0](https://img.shields.io/badge/license-Apache--2.0-green)](LICENSE)
[![ターゲット互換性](https://img.shields.io/badge/native%20%7C%20selected%20wasm-packages-lightgrey)](docs/COMPATIBILITY.md)
[![CI](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml/badge.svg)](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml)

[English](README.md) · [简体中文](README.zh.md) · **日本語**

山海（Shanhai、「山と海」）は MoonBit で書かれた native-first の Web フレームワークです。ルーター、ミドルウェア、プロトコルドライバー、型付きデータアクセス、オブジェクトストレージ、可観測性が 1 つのモジュールに揃い、サービスはサードパーティパッケージを積み重ねるのではなく 1 つの依存から始められます。

## クイックスタート

Linux 上で、MoonBit ツールチェーンと C コンパイラーを使い、チェックアウトから hello サービスを実行します。

```sh
git clone https://github.com/lztxwd6666/shanhai-web.git
cd shanhai-web
SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 moon run examples/hello --target native --frozen
```

別のターミナルで:

```console
$ curl http://127.0.0.1:8080/
hello, 山海
$ curl http://127.0.0.1:8080/users/42
{"id":"42","greeting":"welcome"}
```

これらの応答は 1 つの `App` 上の 2 つのルートから返ります:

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

### 既存プロジェクトで使う

```sh
moon add lztxwd6666/shanhai-web
```

同じ依存を `moon.mod` に直接追加することもできます:

```text
import {
  "lztxwd6666/shanhai-web@0.5.0",
}
```

パッケージは `lztxwd6666/shanhai-web/...` の下からインポートします（例: `lztxwd6666/shanhai-web/web`）。`moon add` は現在のリリースを選びます。上に明示したバージョンはこのチェックアウトに対応しています。

ローカルのソース checkout に対して開発する場合は、`moon.work` にアプリと Shanhai の checkout の両方をリストし、上の `moon.mod` 依存は残してください。ワークスペースのメンバー指定はローカルソースを選びますが、アプリの依存を宣言するものではありません。兄弟ディレクトリの配置では、最小サービスの生成器が次のように書きます:

```text
members = [".", "../shanhai-web"]
```

相対メンバーはワークスペースファイルの位置から解決されます。兄弟ディレクトリは一緒に移動するか、checkout メンバーを更新してください。統合 Python CLI は相対パスのメンバーを書き込みます。従来のシェル生成器は兄弟でない配置やエスケープが必要な checkout 名では Moon の絶対メンバーを使うことがあります。インポートと native 実行ファイルの宣言は [hello のパッケージマニフェスト](examples/hello/moon.pkg) を参照してください。

### 生成されたバックエンドから始める

各例はフレームワークのチェックアウトから実行します。ご自分で起動した 8080 ポートのサービスを停止するか、`SHANHAI_PORT` に空いているポートを設定してください。

**最小サービス**（生成・開発に Python を使用し、SQLite は不要）:

```sh
python3 scripts/shanhai.py new --starter minimal ../my-service
cd ../my-service
moon test . --target native --frozen
moon run . --target native --frozen -- --check-config
moon run . --target native --frozen
```

`http://127.0.0.1:8080` の `/` と `/users/7` を試してください。設定チェックはポートをバインドしません。フォアグラウンドでの再ビルド・再起動とミドルウェアの例は、`new` が出力する `dev` コマンドと[開発ガイド](docs/DEVELOPMENT-LOOP.md#minimal-http-starter)を参照してください。Python を使わない場合は、従来の `sh scripts/new-project.sh ../my-service my/service` で直接 Moon コマンドを使うシンプルなサービスを生成できます。統合 CLI の TestKit テスト、設定チェック、フォアグラウンドランナーは含まれません。

**Tasks API**（SQLite マイグレーション、バリデーション、ページング、JSON ログ、ヘルスチェック）:

```sh
python3 scripts/shanhai.py new ../my-api
cd ../my-api
TASKS_TOKEN="$(cat .local-token)" SHANHAI_HOST=127.0.0.1 SHANHAI_PORT=8080 \
  moon run cmd/main --target native --frozen
```

レディネスは `http://127.0.0.1:8080/readyz` で確認できます。`.local-token` は秘密に保ち、デプロイ時は別のシークレットを使ってください。[Tasks ガイド](examples/tasks/README.md) に作成・読み取りの流れと本番向けの注意があります。

## リクエストの流れ

![リクエストパス：GET /users/42 がサーバーのプロトコルドライバーに入り、ルーターで /users/{id} に一致し、任意のミドルウェアを通ってハンドラーが実行され、JSON 付きの 200 OK が返る](docs/assets/readme-request-flow.svg)

図では、`curl` が `GET /users/42` を送り、サーバーがヘッダーを解析してボディを読み、レスポンスを書き込みます。アプリは `/users/{id}` にルーティングし、ハンドラーの周りで任意のミドルウェアを実行し、エラーをレスポンスに変換します。

ハンドラーは `Request` を受け取って `Response` を返し、エラーを送出できます。ハンドラーが `HttpError` を送出すると、`Service::call_or_error` が対応する HTTP レスポンスに変換します。型付きエクストラクターはパス、クエリ、フォーム、multipart、JSON のデータを読み取ります。ミドルウェアはハンドラーの周りにレイヤーとして登録され、最初の `wrap` が最も外側になります。

コードを貫く 2 つの考え方があります:

- **ワイヤコーデックとルートマッチングは I/O から分離しています。** 純粋なパーサーはソケットを開かずにバイト列を処理し、ドライバー（実験的な接続所有型 WebSocket セッションも含む）はサーバーのトランスポートを使います。テストはあらゆる境界で分割したバイト列を渡し、パーサーが誤った値ではなく「まだ不完全」と答えることを確認します。`server.ScriptedTransport` はメモリ上のキューで実際の HTTP/1.1 接続ループを動かし、TestKit はポートを開かずにアプリを試せます。
- **プロトコルの振る舞いは独立したピアと突き合わせて検証します。** HTTP/2 は curl/nghttp2 と hyper-h2、WebSocket は Python の `websockets`、HTTP/3 は `libquiche` を使った `aioquic`、TLS は curl・Node.js・OpenSSL、デフォルトクライアントは Node.js の HTTP/2 サーバーとプロキシ fixture で検証します。CI ワークフローはバイト単位の切り詰めテスト、決定的なパーサーファズテスト、DoS スモークテスト、カバレッジとパフォーマンスのゲートも定義しています。

## 機能一覧

| 領域 | 提供する機能 | 参照先 |
|---|---|---|
| プロトコル | HTTP/1.0、HTTP/1.1、HTTP/2（ALPN と h2c）、QUIC 上の HTTP/3（オプトインの単一ポート HTTPS/HTTP/3 オリジンを含む）、`permessage-deflate` 付き WebSocket、SSE——すべてこのリポジトリで実装しています。 | [プロトコル詳細](docs/PROTOCOL.md) · [Server](server/README.mbt.md) |
| ルーティングとリクエスト | 静的、型付き `{param}`、`{path:*}`、制約付きセグメント。静的優先の優先順位、`Allow` 付き 405、自動 OPTIONS、名前付きルートと逆引き URL、単一ラベルワイルドカード付き仮想ホスト、型付きパス/クエリ/フォーム/multipart/JSON エクストラクター、有界ストリーミングフォーム抽出と共有検証、バージョン付き 422 エンベロープの共有 JSON・フォーム検証、明示的な名前付きルートの OpenAPI 3.0.3 メタデータ。 | [Router](router/README.mbt.md) · [エクストラクター](docs/EXTRACTORS.md) · [検証](validation/README.mbt.md) · [OpenAPI](openapi/README.mbt.md) |
| ミドルウェアと認証 | オプトインのセキュリティヘッダー、CORS、gzip、署名付きセッションとサーバーサイドセッション、CSRF、Basic・Bearer・HS256 JWT 認証、ポリシー合成、トークンバケットと Redis 固定ウィンドウのレート制限、リクエスト ID、メトリクス、トレーシング、ETag 再検証。 | [ミドルウェア](middleware/README.mbt.md) · [認証](docs/AUTHENTICATION.md) |
| データとストレージ | SQLite、PostgreSQL、MySQL/MariaDB の型付きテーブル、共有フィルター、条件付き集計、フィルター付きエイリアス join、`UNION ALL` の合成、トランザクション、スキーマコード生成とマイグレーションツール（実行 runner は SQLite/PostgreSQL、3 バックエンドとも読み取り専用プレビュー）；Redis RESP；LRU/Redis キャッシュ；SigV4・ページネーション一覧・マルチパート・署名付き URL に対応したローカルおよび S3 互換オブジェクトストレージ。 | [データベースガイド](docs/DATABASE.md) · [ストレージ](storage/README.mbt.md) |
| ファイル、テンプレート、i18n | ETag、条件リクエスト、レンジリクエストに対応し、1 MiB 超はストリーミング、ディレクトリトラバーサル防御付きの静的ファイル；バイナリに埋め込むコンパイル済みリソースパック；ストリーミング出力対応のエスケープ安全なテンプレート；BCP 47 言語ネゴシエーション。 | [Files](files/README.mbt.md) · [リソース](resource/README.mbt.md) · [テンプレート](template/README.mbt.md) · [i18n](i18n/README.mbt.md) |
| 可観測性 | Prometheus メトリクス、レイテンシヒストグラム、構造化ログ、W3C `traceparent` span、メトリクス・トレース・有界アクセスログの OTLP/HTTP エクスポート。 | [可観測性](observe/README.mbt.md) · [パフォーマンス](docs/PERFORMANCE.md) |
| HTTP クライアント | プール付き HTTP/1.1；条件を満たす `Client::send` リクエストの多重化された検証済み HTTPS/2；条件付き・レンジ・バッファ付き・ストリーミングのリクエスト、および条件を満たす HTTPS リクエストでの認証付き CONNECT；既知長（`send_upload`）と未知長（`send_stream`）のアップロード；オプトインのホスト限定 Cookie jar；単一応答・再接続・有限バッチ・同一 URL への有界 SSE（`subscribe_sse`）；実験的な WebSocket `ClientSession`。 | [HTTP クライアント](client/README.mbt.md) |
| 運用 | ヘッダー・ボディ・アイドルのデッドライン；ルートごとのボディ上限；ヘッダーとメッセージのサイズ上限；グレースフルシャットダウンとドレイン；`SO_REUSEPORT` ワーカー；環境変数設定と明示的なリスナープロファイル；TLS のライブリロード；オプトインの単一ポート HTTPS/HTTP/3（協調したドレインと証明書ローテーション）。 | [Server](server/README.mbt.md) · [本番向けチェックリスト](docs/PRODUCTION-READINESS.md) |

## プラットフォームと 1.x の範囲

サポート対象の native サービス環境は Linux のみで、機能ごとに必要なシステムライブラリを実行時に `dlopen` で読み込みます：OpenSSL 3.x、SQLite、`libmariadb`、`libquiche`、zlib。一部のライブラリパッケージは Wasm でもコンパイルできます——`cache`（プロセス内 LRU のみ）、`http`、`http2`、`router`、`util`、`db/schema_codegen`、`files`、`sse`、`template`、`validation`、`web`、`testkit`、`i18n`、`resource`、`openapi`；`http`、`http2`、`router`、`validation` は Wasm-GC でも動きます。Wasm にソケットサーバーはありません。[ホストがネットワークを担当する SSE の例](scripts/wasm_http_host/sse/README.md) はネットワークを無効にした線形 Wasm ゲストで有限の HTTP 応答とカーソル処理を検証しています。Shanhai は mooncakes.io で `lztxwd6666/shanhai-web` として、またはソース tag や checkout から、Apache-2.0 で配布しています。

境界は意図的に決めてあり、[COMPATIBILITY.md](docs/COMPATIBILITY.md) に記録しています:

- Linux OpenSSL 3.x は検証済みの Ubuntu 22.04/24.04 の範囲でサポートし、HTTP/3 はホスト環境で libquiche 0.30.1/aioquic 1.9.3 の検証があります。[native プロバイダーの要件](docs/COMPATIBILITY.md#native-tls-and-quic-providers)を参照してください。実際のデプロイイメージとワークロードの検証が必要です。Linux サービス・コンテナーの Tasks 例は、容量やプロバイダーの一般的な認証ではありません。
- MoonBit にはユーザー定義属性マクロがないため、ルートと OpenAPI メタデータは明示的で、ドキュメントはハンドラーのリフレクションから作られません。
- 組み込み認証は Basic、Bearer、HS256 `jwt_hs256` までです。JWKS/RS256、OIDC discovery、OAuth2 のフローはアプリケーションの verifier か外部ゲートウェイの担当です。
- SQLite と MySQL は同期ドライバーで、呼び出し元のスレッドをブロックします。同時実行の多いネットワーク DB I/O には非同期 PostgreSQL を推奨します。MySQL の型付きパラメーターエンコードと生バイトデコードはテキストプロトコルを使い、サーバー側のプリペアドステートメントやバイナリ結果プロトコルはありません。
- 1.x の MySQL は `update_get`、`delete_get`、`insert_get_atomic`、マイグレーション実行 runner を提供しません。in-place CLI apply、一般的な down migration、ゼロダウンタイムの dev runner は非目標です。SQLite はプレビュー、freshness チェック、レビュー付きの new-copy リハーサルに対応します。
- 凍結された WebSocket ヘルパーは呼び出し側が所有する低レベルの機能のままです。`ws.ClientSession` は実験的で、1.x の安定性、自動再接続、プロキシ、同時操作は保証しません。単一応答 SSE は自動再接続しません。別の有界購読は単一応答 API の安定性保証を拡張するものではありません。
- actor システム、バックグラウンドジョブキュー、gRPC/WebTransport、HTTP/3 クライアント、SQL Server/Oracle ドライバーはありません。

## サンプル

[examples](examples) ディレクトリには実行可能なサービスと fixture があり、それぞれにチェックが付いています。主なもの:

| サンプル | 内容 |
|---|---|
| [Hello](examples/hello) | 最初のテキストと JSON ルート、パスパラメーター |
| [Tasks](examples/tasks/README.md) | SQLite、バリデーション、ページング、JSON ログ、ヘルスチェック付きの生成 JSON CRUD バックエンド |
| [Demo notes](examples/demo-notes/README.md) | セッションログイン、HTML 一覧、JSON 詳細、ルートグループ |
| [Catalog view](examples/catalog_view) | サーバー描画のカタログ検索、比較フォーム、末尾スラッシュリダイレクト、条件付き HTML/テキストプレビュー |
| [Middleware](examples/middleware) | ログ、CORS、圧縮、セッション、メトリクス、ETag 再検証 |
| [WebSocket](examples/websocket) · [WS client probe](examples/ws_client_probe) | `permessage-deflate` 付きエコーサーバー；WS/WSS 上で呼び出し側が所有するクライアントヘルパーと実験的な `ClientSession` |
| [SSE client](examples/sse_client) | HTTP と検証済み HTTPS 上の単一応答 SSE、および呼び出し側が確認する有限バッチと有界購読 |
| [HTTPS](examples/https) · [Virtual hosts](examples/vhost) | PEM ファイルによる TLS；ホストごとの証明書とルートグループ |
| [HTTP/2](examples/h2) · [HTTP/3](examples/h3) · [ALPN client](examples/alpn_client) | 平文 HTTP/2、QUIC 上の HTTP/3、デフォルトクライアントによる HTTPS GET/POST |
| [MySQL table](examples/mysql_table) · [MySQL bytes](examples/mysql_bytes) · [MySQL transactions](examples/mysql_transaction) | MySQL/MariaDB 向けの型付き CRUD、テキストプロトコルでの生バイト・空 BLOB・NULL の区別、リクエストトランザクション |
| [SQLite reports](examples/sqlite_job_counts) · [SQLite migrations](examples/sqlite_migrations) · [SQLite model](examples/sqlite_model) | 条件付き集計と join、`UNION ALL` レポート、マイグレーションのプレビュー/リハーサル、生成モデル |
| [Storage](examples/storage) · [Resource demo](examples/resource_demo) | `Storage` trait 越しのオブジェクトストレージ；バイナリに埋め込まれるアセット |
| [OTLP access logs](examples/otlp_access_logs) · [OpenAPI fixture](examples/openapi_fixture) | 対応する span とともに出力する有界 OTLP アクセスログ；名前付きルートの OpenAPI、ライブ検証、multipart アップロード |

## ドキュメントとコントリビュート

まず[ドキュメント索引](docs/README.md)から始めてください。

- 構築とテスト：[テスト](docs/TESTING.md) · [エクストラクター](docs/EXTRACTORS.md) · [データベース](docs/DATABASE.md) · [OpenAPI](openapi/README.mbt.md) · [認証](docs/AUTHENTICATION.md) · [セキュリティ行列](docs/SECURITY-MATRIX.md)
- 開発とデプロイ：[開発ループ](docs/DEVELOPMENT-LOOP.md) · [本番向けチェックリスト](docs/PRODUCTION-READINESS.md) · [Linux サービス](docs/DEPLOY-LINUX.md) · [コンテナー](docs/DEPLOY-CONTAINER.md) · [リリース](docs/RELEASING.md)
- リファレンス：[アーキテクチャ](docs/ARCHITECTURE.md) · [プロトコル詳細](docs/PROTOCOL.md) · [互換性](docs/COMPATIBILITY.md) · [パフォーマンス](docs/PERFORMANCE.md) · [ロードマップ](docs/ROADMAP.md) · [変更履歴](CHANGELOG.md) · [セキュリティポリシー](SECURITY.md) · [エディターとエージェント向けスキル](skills)

### コミットごとのテスト結果

[CI ワークフロー](https://github.com/lztxwd6666/shanhai-web/actions/workflows/ci.yml) は設定されたブランチへの push と pull request に対して native・Wasm テスト、実データベーステスト、独立クライアントのチェックを定義します。特定のコミットの結果は実際の CI 実行を開いて確認します：`Tests (debug)` と `Tests (wasm)` が native と Wasm の合計を、`database drivers (live)` が実データベースの通過数を報告します。未実行・スキップ・キャンセルのジョブは合格ではありません。

変更を送る前に [CONTRIBUTING.md](CONTRIBUTING.md) と [CONVENTIONS.md](CONVENTIONS.md) を読んでください。アプリケーションのテストには [TestKit](docs/TESTING.md) を、ワイヤプロトコルやバックエンドサービスには別の統合テストを使ってください。MoonBit の依存は標準ライブラリに留めます。

## ライセンス

[Apache-2.0](LICENSE)。
