# go-secure-api-baseline

Go で作った小さな API を題材に、**脆弱性（セキュリティの穴）が入りにくく、入っても早く気づける構成**を組み、本当に効いているかを数字で確かめたリポジトリです。

使った道具は4つです。

| 道具 | ひとことで言うと | この構成での役目 |
|---|---|---|
| **Go**（標準ライブラリのみ） | プログラムを1つの実行ファイルにまとめられる言語 | 外部ライブラリを使わず、穴の入口を減らす |
| **mise** | 開発ツールのバージョン係 | Go や検査ツールのバージョンを全員・CI でそろえる |
| **distroless** | アプリを動かすのに要る最低限だけが入ったコンテナの土台 | 攻撃者が使える道具（シェルなど）を置かない |
| **Dependabot** | 部品の更新を見張って PR を作ってくれる GitHub の機能 | 古い部品を放置しない |

検査には **Trivy**（イメージの中身をバージョン番号で調べる）、**govulncheck**（Go 公式。脆弱な関数を本当に呼んでいるかまで調べる）、**gosec**（危ない書き方を見つける）を使いました。

## 結論

1. **土台のイメージを distroless にするだけで、見つかる脆弱性は 1,829 件から 0 件になりました。** 同じ実行ファイルを載せても、土台に余計なものが多いほど穴も増えます。
2. **ただし distroless でも、中の Go が古ければ脆弱性は残ります。** 1.27 系の最初の版である Go 1.27.0 でビルドすると、distroless でも 21 件（HIGH 9 件）見つかりました。土台を小さくすることと、Go を新しく保つことは別の話です。
3. **見つかった脆弱性のうち、急いで直すべきものは govulncheck で絞りこめます。** 上の 21 件のうち、このアプリのコードが本当に呼んでいるのは 15 件でした。
4. **だから「小さい土台」と「自動で更新し続けるしくみ」はセットで使います。** Dependabot は Go のライブラリ・Dockerfile・GitHub Actions を見張れますが、mise の設定ファイルは読めません。このずれは CI で止めるようにしました。

## 実験1: 土台のイメージで、どれだけ差が出るか

まったく同じ実行ファイルを、5種類の土台に載せて Trivy で調べました（2026-12-16 に GitHub Actions の ubuntu-24.04 で測定。`mise run compare` で再現できます）。

| ベース | サイズ | OSパッケージ数 | 脆弱性 (CRITICAL / HIGH / MEDIUM / LOW) | 修正版がある脆弱性 | シェル | 実行ユーザー |
|---|---:|---:|---|---:|:---:|---|
| golang | 910.9 MB | 206 | 3 / 148 / 686 / 992 | 52 | あり | root（未指定） |
| debian-slim | 86.1 MB | 78 | 0 / 57 / 81 / 82 | 47 | あり | root（未指定） |
| alpine | 15.8 MB | 16 | 0 / 0 / 0 / 0 | 0 | あり | root（未指定） |
| scratch | 7.3 MB | 0 | 0 / 0 / 0 / 0 | 0 | なし | 65532:65532 |
| **distroless** | 9.7 MB | 6 | 0 / 0 / 0 / 0 | 0 | **なし** | **nonroot** |

表から読み取れることは3つです。

- **golang イメージをそのまま本番に使うのが一番危険です。** コンパイラや開発用のライブラリが全部入っているので、約 900 MB・脆弱性 1,829 件になりました。distroless の約 90 倍の大きさです。ビルドにだけ使い、本番には持ちこまないのが基本です（マルチステージビルド）。
- **debian-slim は最新タグでも、修正版が出ているのに古いまま入っている脆弱性が 47 件ありました。** 公開済みのイメージは、OS の修正が出てから作り直されるまで少し遅れます。パッケージが多いほど、この「待ち」の影響も大きくなります。
- **alpine と distroless はどちらも 0 件ですが、守りの厚さは違います。** alpine にはシェル（busybox）とパッケージマネージャ（apk）が入っていて、root で動きます。distroless の中身は CA 証明書やタイムゾーンなど6パッケージと、root 以外のユーザーの定義だけで、シェルがなく、root 以外のユーザーで動きます。万一アプリが乗っ取られても、攻撃者がその場で使える道具がほとんどありません。

scratch（完全に空）はさらに小さいですが、HTTPS 通信に要る CA 証明書やタイムゾーンのデータを自分で入れる必要があります。distroless はそれが最初から入った「ちょうどいい空っぽ」です。

### 本当にシェルがないかを確かめる

```console
$ docker exec <コンテナ> sh -c id
exec: "sh": executable file not found in $PATH
```

シェルがないので、ヘルスチェックに `curl` も使えません。代わりにアプリ自身に `-healthcheck` オプションを用意し、Dockerfile の `HEALTHCHECK` から呼んでいます。

## 実験2: distroless でも、古い Go では穴が残る

Go の実行ファイルには、標準ライブラリ（`net/http` や `crypto/tls` など）が丸ごと入っています。そこで、同じコードを古い Go 1.27.0（1.27 系の最初の版）でビルドし、distroless に載せて調べました（`mise run demo:old-go`）。

| ビルドした Go | 土台 | 脆弱性 |
|---|---|---|
| 1.27.5（最新） | distroless | 0 件 |
| 1.27.0 | distroless | **21 件**（HIGH 9 / MEDIUM 10 / LOW 1 / 不明 1） |

見つかったのは、`net/http` で細工したヘッダーを送られるとサーバーが止まるもの（DoS）や、`crypto/x509` で証明書の確認をすり抜けられるものなどです。OS 部分が 0 件でも、アプリの中身が古ければ意味がありません。Go のバージョンを上げ続けるしくみが必要な理由です。

## 実験3: govulncheck は「本当に呼んでいるか」で判定する

Trivy は「入っている部品のバージョン」だけで判定します。Go 公式の govulncheck はさらに一歩進んで、**脆弱な関数を自分のコードが実際に呼んでいるか**まで、呼び出しのつながりをたどって調べます（`mise run demo:govulncheck`、2026-12-16 に CI で実行）。

**1つ目は、実験2と同じ Go 1.27.0 のこの API です。**

| 分類 | 件数 |
|---|---:|
| コードが実際に呼んでいる（すぐ直すべき） | **15** |
| import しているパッケージにはあるが、呼んでいない | 4 |
| モジュールには含まれるが、import もしていない | 2 |
| 合計（Trivy の 21 件と一致） | 21 |

Trivy の 21 件のうち、このアプリに本当に関係するのは 15 件だと分かります。

**2つ目は、同じ古いライブラリ `golang.org/x/text v0.3.7` を使う小さなプログラム2つです。** このバージョンには、細工した文字列を渡すと処理が終わらなくなる脆弱性（GO-2022-1059）が `language.ParseAcceptLanguage` などにあります。

| プログラム | 使っている関数 | govulncheck の判定 |
|---|---|---|
| calls | `language.ParseAcceptLanguage`（脆弱） | **影響あり: 1件** |
| not-calls | `width.Narrow.String`（同じモジュールの別の機能） | 影響なし（呼んでいない脆弱性が 3 件あると報告） |

go.mod だけを見る道具なら、どちらも「脆弱なバージョンを使っている」と判定されます。govulncheck は呼んでいるかどうかで分けるので、急いで直すべきものを選べます。

使い分けとしては、**Trivy はイメージ全体（OS の部品も含む）を広く見る係、govulncheck は Go のコードを深く見る係**です。このリポジトリの CI では両方を動かしています。

## 実験4: gosec でタイムアウトの書き忘れを止める

`http.Server` にタイムアウトを書かないと、わざとゆっくりデータを送り続けて接続を占有する攻撃（Slowloris 攻撃）に弱くなります。試しに `ReadHeaderTimeout` と `ReadTimeout` を消して `mise run lint` を実行すると、次のように止まりました。

```text
cmd/api/main.go:36:10: G112: Potential Slowloris Attack because ReadHeaderTimeout is not configured in the http.Server (gosec)
```

## Dependabot を設定して分かったこと

- **Dependabot は mise の設定ファイル（`mise.toml`）を読めません**（2026-12 時点の[対応一覧](https://docs.github.com/en/code-security/reference/supply-chain-security/supported-ecosystems-and-repositories)にない）。Go のバージョンは `mise.toml`（手元と CI）と `Dockerfile`（イメージ）の2か所にあるので、Dependabot が Dockerfile だけを上げると食い違います。そこで `scripts/check-go-version.sh` で2つを比べ、ずれていたら CI を失敗させるようにしました。Dependabot の PR が赤くなったら、同じブランチで `mise.toml` を合わせれば通ります。
- **イメージは digest（`sha256:...`）、Actions はコミットの SHA で固定しました。** タグ（`1.27.5` や `v7`）は後から別の中身に付け替えられますが、digest や SHA は中身そのものの指紋なので変わりません。固定しても、Dependabot が新しい digest・SHA に書き換えた PR を作ってくれます。
- **`cooldown` で、出たばかりの版にはすぐ飛びつかないようにしました。** 乗っ取られたライブラリが公開され、数日で取り下げられる事件があるためです。ただし脆弱性を直すための更新（セキュリティアップデート）は cooldown を待たずに PR が来ます。

## 早見表

### mise のコマンド

| やりたいこと | コマンド |
|---|---|
| 道具をそろえる | `mise install` |
| テスト | `mise run test` |
| 静的解析（gosec 含む） | `mise run lint` |
| Go の脆弱性チェック | `mise run vuln` |
| イメージを作って Trivy で検査 | `mise run scan` |
| CI と同じチェックを全部 | `mise run ci` |
| 実験1〜3を再現 | `mise run compare` / `mise run demo:old-go` / `mise run demo:govulncheck` |

### 構成のポイント

| ファイル | 書き方 | 理由 |
|---|---|---|
| `mise.toml` | `go = "1.27.5"` のように完全なバージョンで書く | `latest` だと人によって違う版が入る |
| `mise.toml` | `GOTOOLCHAIN = "local"` | Go が勝手に別バージョンをダウンロードしないようにする |
| `Dockerfile` | `FROM golang:...@sha256:... AS build` → `FROM gcr.io/distroless/static-debian13:nonroot@sha256:...` | ビルド用と本番用を分け、本番には実行ファイルだけを持ちこむ |
| `Dockerfile` | `CGO_ENABLED=0 go build -trimpath -ldflags="-s -w"` | C のライブラリに頼らない単体の実行ファイルにする（distroless の `static` で動く） |
| `Dockerfile` | `USER nonroot:nonroot` | root で動かさない |
| `.github/dependabot.yml` | `gomod` / `docker` / `github-actions` の3つ | 依存・土台・CI 部品をすべて見張る |
| `.github/dependabot.yml` | `cooldown: default-days: 7` | 出たばかりの版を7日待つ |
| `.github/workflows/ci.yml` | `permissions: contents: read` | CI に余計な権限を渡さない |
| `.github/workflows/ci.yml` | `schedule`（週1回） | コードを変えなくても新しい脆弱性は見つかるので、定期的に調べ直す |

### API 側でやっている守り

| 守り | 書いた場所 | 防ぐもの |
|---|---|---|
| `ReadHeaderTimeout` などのタイムアウト | `cmd/api/main.go` | ゆっくり送って接続を占有する攻撃 |
| `http.MaxBytesReader` で 1 KiB まで | `internal/server/server.go` | 巨大なデータでメモリを使い切らせる攻撃 |
| `DisallowUnknownFields` | 同上 | 想定外の項目（`"admin": true` など）の受け入れ |
| `Content-Type` の確認 | 同上 | JSON 以外のデータの受け入れ |
| セキュリティヘッダー（`X-Content-Type-Options` など） | 同上 | ブラウザに中身を誤解させる攻撃 |
| panic からの復帰 | 同上 | 1件のエラーでサーバー全体が落ちること、エラー内容の漏えい |
| 終了の合図を受けたら処理中のリクエストを待つ | `cmd/api/main.go` | 更新のたびに処理が途中で切れること |

## 動かし方

```console
$ mise install
$ mise run image
$ docker run --rm -p 8080:8080 --read-only --cap-drop ALL go-secure-api-baseline:local

$ curl -X POST localhost:8080/notes -H 'Content-Type: application/json' -d '{"text":"hello"}'
{"id":1,"text":"hello","created_at":"2026-12-16T16:10:20.45951418Z"}
$ curl localhost:8080/notes
[{"id":1,"text":"hello","created_at":"2026-12-16T16:10:20.45951418Z"}]
```

| メソッド | パス | 内容 |
|---|---|---|
| GET | `/healthz` | 生きているか |
| GET | `/notes` | メモの一覧 |
| GET | `/notes/{id}` | メモを1件 |
| POST | `/notes` | メモを追加（`{"text": "1〜200文字"}`） |

## やっていないこと

- **mise のロックファイル（`mise.lock`）**: 道具のダウンロードファイルのチェックサムまで固定できますが、今回は入れていません。
- **イメージへの署名と SBOM（部品表）**: cosign での署名や、イメージに含まれる部品の一覧の公開は扱っていません。
- **Trivy の結果は「その日の DB」によるもの**: 脆弱性 DB は毎日更新されるので、同じイメージでも日によって件数が変わります。上の表は 2026-12-16 時点の値です。

## 検証した環境

Go 1.27.5 / mise 2026.12.10 / Trivy 0.77.0 / govulncheck 1.11.0 / golangci-lint 2.16.0 / Docker 29.9.3
