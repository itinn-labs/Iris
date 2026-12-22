# Contributing to Iris

We welcome reproducible bug reports, fixes and improvements. Fork the repository, branch from the latest public `main`, and keep each pull request focused. Describe the behavior you observed, the change and how you tested it. Report the Iris version and macOS version. Include a regression test when practical.

Use Demo or synthetic fixtures in issues, pull requests and screenshots. Keep credentials, account IDs, licensed prices, real trading records, signing files and local settings out of Git. For sensitive reports contact ITINN privately at itinn@itinn.eu. Never include a token or password.

## Verify a change

```sh
swift test --no-parallel
(cd Bridge && ./prepare.sh && go vet ./... && go vet -tags paper ./... &&
  go test -race ./... && go test -race -tags paper ./...)
```

Use a logged-in Mac for the full desktop suite. It opens temporary windows and renders simulated charts.

```sh
mkdir -p .build/check/ui
swift Packaging/Icon.swift .build/check/ui
cp .build/check/ui/icon_256x256.png .build/check/ui/icon.png
IRIS_UI_DIR="$PWD/.build/check/ui" swift test -c release --no-parallel
```

The broker tests use a local fixture. No brokerage login is needed. The optional public MarketData.app sample test runs only when explicitly enabled with `IRIS_MD_CHECK=1`.

Keep live connections read-only. Changes affecting order handling must preserve isolation between real accounts, IBKR Paper and Iris Paper.

By submitting a change, you confirm that you have the right to contribute it under the project's GPLv3 license. Preserve existing third-party license notices.
