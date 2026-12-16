# syntax=docker/dockerfile:1

# ---- ビルド用ステージ ----
# タグ（1.27.5-trixie）に加えて digest（sha256:...）で固定する。
# タグは後から別の中身に付け替えられるが、digest は中身そのものの指紋なので変わらない。
# 更新は Dependabot が digest ごと PR にしてくれる。
FROM golang:1.27.5-trixie@sha256:0927a69e8e51ee2a7c8a9eebd81faf0dc9b363f3192a7e84f8c9b41635565f3c AS build
WORKDIR /src
# イメージに入っている Go をそのまま使う（勝手に別バージョンをダウンロードさせない）
ENV GOTOOLCHAIN=local CGO_ENABLED=0
COPY go.mod ./
COPY cmd ./cmd
COPY internal ./internal
# -trimpath: ビルドしたPCのパスをバイナリに残さない / -s -w: デバッグ情報を省いて小さくする
RUN go build -trimpath -ldflags="-s -w" -o /out/api ./cmd/api

# ---- 比較用ステージ（docker build --target <名前> で選ぶ） ----

# 比較1: ビルド用イメージをそのまま本番でも使う（いちばん手軽だが中身が多い）
FROM golang:1.27.5-trixie@sha256:0927a69e8e51ee2a7c8a9eebd81faf0dc9b363f3192a7e84f8c9b41635565f3c AS golang
COPY --from=build /out/api /app/api
ENTRYPOINT ["/app/api"]

# 比較2: Debian の最小構成
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS debian-slim
COPY --from=build /out/api /app/api
ENTRYPOINT ["/app/api"]

# 比較3: Alpine（小さいことで有名）
FROM alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e AS alpine
COPY --from=build /out/api /app/api
ENTRYPOINT ["/app/api"]

# 比較4: scratch（完全に空っぽ）
FROM scratch AS scratch
COPY --from=build /out/api /app/api
USER 65532:65532
ENTRYPOINT ["/app/api"]

# ---- 本番用（最後に書いたステージが --target なしのときに使われる） ----
# distroless: アプリを動かすのに要る最低限（CA証明書・タイムゾーン・ユーザー定義）だけが入っている。
# シェルもパッケージマネージャもないので、侵入されても使える道具がほとんどない。
FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5 AS distroless
COPY --from=build /out/api /app/api
# :nonroot タグは UID 65532 で動く。root では動かさない。
USER nonroot:nonroot
EXPOSE 8080
# シェルがないので curl は使えない。アプリ自身に確認役をさせる。
HEALTHCHECK --interval=30s --timeout=3s CMD ["/app/api", "-healthcheck"]
ENTRYPOINT ["/app/api"]
