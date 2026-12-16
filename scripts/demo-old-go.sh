#!/usr/bin/env bash
# distroless でも「中のGo」が古ければ脆弱性は残る、を確かめる実験。
# 古い Go (既定 1.27.0) でビルドしたバイナリを distroless に載せて Trivy で調べる。
# 使い方: mise run demo:old-go   (別のバージョンを試すなら OLD_GO=1.26.0 mise run demo:old-go)
set -euo pipefail

old_go=${OLD_GO:-1.27.0}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

GOTOOLCHAIN="go${old_go}" CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "$work/api" ./cmd/api
distroless=$(grep -m1 -o 'gcr.io/distroless/[^ ]*' Dockerfile)
printf 'FROM %s\nCOPY api /app/api\nUSER nonroot:nonroot\nENTRYPOINT ["/app/api"]\n' "$distroless" >"$work/Dockerfile"
docker build -q -t "go-secure-api-baseline:old-go-${old_go}" "$work" >/dev/null

trivy image --quiet --skip-version-check --scanners vuln --pkg-types library \
  --format table "go-secure-api-baseline:old-go-${old_go}"
