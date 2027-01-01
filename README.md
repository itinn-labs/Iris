# Iris for Mac

Check a ticker in the macOS menu bar, then open Iris Studio for a closer look. Iris is a native SwiftUI and AppKit app from ITINN Labs.

[Get started](#build-and-run) · [User guide](GUIDE.md) · [Connect IBKR](GUIDE.md#connect-to-ibkr) · [Contribute](CONTRIBUTING.md) · [GPLv3](LICENSE.txt)

![Iris Studio showing simulated MES candlesticks, trading sessions, volume and RSI](docs/studio.png)

## What you can do

- Check price, daily change, candle countdown and market data freshness from the menu bar.
- Organize tickers into [watchlists](GUIDE.md#watchlists), switch charts from the Studio sidebar or menu bar, and open a whole list in Overview.
- [Scan a watchlist](GUIDE.md#market-scanner-and-smart-watchlists) for movers and trend changes. Save filters, follow matching charts in Overview and pin a match count in the menu bar.
- Set [price, daily change, indicator and simulated strategy alerts](GUIDE.md#alerts) from a chart or watchlist. [Manage notifications](GUIDE.md#managing-notifications), snooze alerts or open the triggering candle.
- Compare up to 16 tickers in [Overview](GUIDE.md#overview). Sync zoom, time and crosshairs, or link individual charts by symbol.
- Inspect candlesticks and volume. [Create indicators offline](GUIDE.md#indicator-library) and use their outputs on charts, Smart Watchlists and alerts. Save presets and [draw on a chart](GUIDE.md#drawings-and-measurements).
- Chart seven [Forex pairs](GUIDE.md#forex), including EUR/USD. Practice with bid and ask prices and track results in pips and your account currency.
- Place and adjust simulated limit orders, stops and targets on the chart. Iris Paper checks for [missed fills and exits](GUIDE.md#missed-limits-stops-and-targets) after reconnecting.
- Test Hull and WaveTrend [strategies](GUIDE.md#strategies) on historical candles, or run local forward tests in [Iris Paper](GUIDE.md#iris-paper).

Start with Demo to explore synthetic prices without signing in. Import your own CSV history, use a personal MarketData.app token or connect Interactive Brokers through Trader Workstation or IB Gateway.

**Live IBKR accounts are read-only.** Iris Paper simulates orders locally. The separate IBKR Paper feature requires a paper login and manual authorization. Strategies cannot place broker orders. Simulations are hypothetical.

## Updating Iris

For 0.1.0, download the new ZIP from the [Iris product page](https://iris.itinn.eu/), quit Iris and replace the old app. Keep your existing Application Support folder. Starting in 0.1.1, official builds check a signed Sparkle feed daily. In **Settings → Updates**, choose Stable or Experimental, turn daily checks on or off or opt into automatic installation. [Update details](GUIDE.md#updates)

## Build and run

Use macOS 14 or newer, full Xcode with Swift 6, Go 1.26.5 or newer, and the Protocol Buffers compiler. With Homebrew, install the last two using `brew install go protobuf`. The build fetches the pinned Sparkle framework and Go modules and [regenerates broker message code](Bridge/README.md).

```sh
git clone https://github.com/itinn-labs/Iris.git
cd Iris
./build.sh
```

Open the **Iris.app** at the path printed on the last line. The first launch offers a guided setup. Choose **Explore Iris** for simulated charts or **Interactive Brokers** for a local connection. Reopen setup from **Iris → Welcome to Iris…**. The build uses a local ad hoc signature. See [packaging](Packaging/README.md) for universal builds.

## Project and license

This repository publishes reviewed snapshots. Fork a release, make a focused change and open a pull request against `main`. See [testing and contribution guidelines](CONTRIBUTING.md).

Copyright © 2026 itinn s.r.o. Iris is free software under the [GNU General Public License, version 3 only](LICENSE.txt), provided without warranty. Third-party components retain their applicable notices and licenses. No subscription, account access or market data redistribution rights come with the source. Iris is independent of Interactive Brokers.
