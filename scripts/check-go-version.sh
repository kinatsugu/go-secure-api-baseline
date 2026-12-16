#!/usr/bin/env bash
# Go のバージョンは mise.toml（手元とCI）と Dockerfile（イメージ）の2か所に書いてある。
# Dependabot は Dockerfile は更新できるが mise.toml は読めないので、ずれたら CI で止める。
set -euo pipefail

mise_go=$(sed -nE 's/^go *= *"([0-9.]+)".*/\1/p' mise.toml)
docker_go=$(sed -nE 's/^FROM golang:([0-9.]+)-.* AS build$/\1/p' Dockerfile)

if [[ "$mise_go" != "$docker_go" ]]; then
  echo "Go のバージョンがずれています: mise.toml=${mise_go} Dockerfile=${docker_go}" >&2
  echo "mise.toml の go を ${docker_go} に合わせてください（Dependabot の PR ならそのブランチで直す）。" >&2
  exit 1
fi
echo "Go ${mise_go}（mise.toml と Dockerfile で一致）"
