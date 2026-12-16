#!/usr/bin/env bash
# govulncheck は「脆弱性のある関数を、自分のコードが本当に呼んでいるか」まで調べる。
# Trivy のようにバージョン番号だけで判定するツールとの違いを、2つの実験で確かめる。
# 使い方: mise run demo:govulncheck
set -euo pipefail

old_go=${OLD_GO:-1.27.0}
# 結果の要約行（「本当に呼んでいる」件数と「入っているが呼んでいない」件数）だけを取り出す
summary() { awk '/Your code is affected|No vulnerabilities found/ {print} /also found/ {print; getline; print}'; }

echo "## 実験1: このAPIを古い Go (${old_go}) でチェックする"
{ GOTOOLCHAIN="go${old_go}" govulncheck ./... 2>&1 || true; } | summary

echo
echo "## 実験2: 同じ古いライブラリ (golang.org/x/text v0.3.7) を、脆弱な関数を呼ぶ/呼ばない で比べる"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

make_module() { # $1=ディレクトリ名 $2=main.go の中身
  mkdir -p "$work/$1"
  (cd "$work/$1" && go mod init "example.com/$1" >/dev/null 2>&1 \
    && printf '%s\n' "$2" >main.go \
    && go get golang.org/x/text@v0.3.7 >/dev/null 2>&1)
}

# 呼ぶ: language.ParseAcceptLanguage は GO-2022-1059（細工した文字列で処理が止まらなくなる）の対象
make_module calls 'package main

import (
	"fmt"

	"golang.org/x/text/language"
)

func main() { fmt.Println(language.ParseAcceptLanguage("ja,en;q=0.8")) }'

# 呼ばない: 同じモジュールの別パッケージ（全角/半角の変換）だけを使う
make_module not-calls 'package main

import (
	"fmt"

	"golang.org/x/text/width"
)

func main() { fmt.Println(width.Narrow.String("ＡＢＣ")) }'

for m in calls not-calls; do
  echo "### ${m}"
  { (cd "$work/$m" && govulncheck ./... 2>&1) || true; } | summary
done
