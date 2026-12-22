#!/bin/bash
# Run from Bridge. List the dependencies that actually went into either helper.
set -euo pipefail

notice() {
    local name="$1" dir="$2" file="$2/LICENSE"
    if [[ ! -f "$file" ]]; then file="$dir/license.txt"; fi
    if [[ ! -s "$file" ]]; then echo "Missing license for $name" >&2; exit 1; fi
    printf '\n---- %s ----\n\n' "$name"
    cat "$file"
    if [[ -f "$dir/PATENTS" ]]; then cat "$dir/PATENTS"; fi
}

echo "Iris for Mac · © 2026 itinn s.r.o."
echo "Iris is distributed under GPL version 3. See LICENSE.txt for the license and warranty disclaimer.
Source: https://github.com/itinn-labs/Iris"
echo
echo "Third-party notices"
echo "Iris uses the unofficial scmhub/ibapi Go client (MIT). Iris is independent of Interactive Brokers.
The protocol bindings are regenerated from Interactive Brokers TWS API 10.54.01 schemas.
Protobuf TWS API © 2013–2026 Interactive Brokers LLC. GPL version 3 or later.
The original schemas, their license headers and generation script are in Bridge/."

root="$(go env GOROOT)"
license="$root/LICENSE"
# Homebrew places the license one level above GOROOT.
if [[ ! -f "$license" ]]; then license="$root/../LICENSE"; fi
printf '\n---- Go runtime and standard library %s ----\n\n' "$(go env GOVERSION)"
cat "$license" "$root/PATENTS"
notice "golang.org/x/net (Go toolchain)" "$root/src/vendor/golang.org/x/net"

go version -m "$@" | awk '$1 == "dep" {print $2, $3}' | LC_ALL=C sort -u |
while read -r module version; do
    dir="$(go list -mod=mod -m -f '{{.Dir}}' "$module")"
    notice "$module $version" "$dir"
done
