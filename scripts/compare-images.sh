#!/usr/bin/env bash
# 同じバイナリを5種類のベースイメージに載せ、大きさ・中身・脆弱性の数を比べて Markdown の表で出す。
# 使い方: mise run compare
set -euo pipefail

targets=(golang debian-slim alpine scratch distroless)
image=go-secure-api-baseline

printf '| ベース | サイズ | OSパッケージ数 | 脆弱性 (CRITICAL / HIGH / MEDIUM / LOW) | 修正版がある脆弱性 | シェル | 実行ユーザー |\n'
printf '|---|---:|---:|---|---:|:---:|---|\n'

for t in "${targets[@]}"; do
  docker build -q --target "$t" -t "$image:$t" . >/dev/null

  size=$(docker image inspect "$image:$t" --format '{{.Size}}' | awk '{printf "%.1f MB", $1/1000/1000}')

  json=$(trivy image --quiet --skip-version-check --format json --list-all-pkgs --scanners vuln "$image:$t")
  pkgs=$(jq '[.Results[]? | select(.Class=="os-pkgs") | .Packages[]?] | length' <<<"$json")
  count() { jq --arg s "$1" '[.Results[]?.Vulnerabilities[]? | select(.Severity==$s)] | length' <<<"$json"; }
  vulns="$(count CRITICAL) / $(count HIGH) / $(count MEDIUM) / $(count LOW)"
  fixable=$(jq '[.Results[]?.Vulnerabilities[]? | select(.FixedVersion != null and .FixedVersion != "")] | length' <<<"$json")

  if docker run --rm --entrypoint /bin/sh "$image:$t" -c true >/dev/null 2>&1; then shell="あり"; else shell="なし"; fi

  user=$(docker image inspect "$image:$t" --format '{{.Config.User}}')
  [[ -z "$user" ]] && user="root（未指定）"

  printf '| %s | %s | %s | %s | %s | %s | %s |\n' "$t" "$size" "$pkgs" "$vulns" "$fixable" "$shell" "$user"
done
