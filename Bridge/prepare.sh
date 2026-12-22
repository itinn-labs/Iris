#!/bin/bash
# Build the TWS wire types from IBKR's original GPL schemas.
set -euo pipefail
cd "$(dirname "$0")"
command -v protoc >/dev/null || { echo "Install protobuf (protoc) before building Iris." >&2; exit 1; }
go mod download
go mod verify
tools="$(mktemp -d)"
trap 'rm -rf "$tools"' EXIT
go build -mod=mod -trimpath -o "$tools/protoc-gen-go" google.golang.org/protobuf/cmd/protoc-gen-go
go mod vendor
out=vendor/github.com/scmhub/ibapi/protobuf
# Discard every generated file supplied by the upstream wrapper, including
# obsolete types that may have disappeared from newer official releases.
rm -f "$out"/*.pb.go
options=(--go_opt=paths=source_relative)
for file in proto/*.proto; do
    options+=("--go_opt=M${file##*/}=github.com/scmhub/ibapi/protobuf")
done
PATH="$tools:$PATH" protoc --proto_path=proto --go_out="$out" "${options[@]}" proto/*.proto
