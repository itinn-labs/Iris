# Write a personal Iris indicator

Start in **Indicators → New script**. Replace the example with this file, then choose **Validate & preview** (⌘Return). The last 10-bar simple average should read **124.50**. Click **Save**, open **My Indicators** and choose **Add**. Use **… → Export** to save a UTF-8 `.iris` file. Import opens a draft for review. Nothing leaves the Mac automatically.

```
iris 1 example 1 My average
integer length 10 1 500
line average = sma(close, length)
event above = crossUp(close, average)
```

The first line gives the language version (1), stable identifier, positive package version (1–999999) and display name. Keep the identifier and input/output names stable on an update. Increase the package version for each edit. **Make editable copy** chooses a new identifier. Names start with a letter, use ASCII letters, numbers and underscores, and are case sensitive. Use one declaration per line. A `#` starts a comment.

### Inputs and results

- `input speed 0.4 0.01 1` defines a decimal with default, minimum and maximum. `integer` requires whole numbers. `toggle show 1` is a switch, 0 or 1.
- `open high low close volume time index tr newSession` refer to Iris candles. Time is the opening timestamp in Unix seconds. Index starts at zero. True range includes the previous close. A session begins at the first loaded bar and on exchange trading-day changes. Choose the input session in the instance settings. Missing volume on Forex is unavailable.
- A named series is a time-ordered array. `close[0]` is the current close. `close[1]` is the previous observed close. Negative indexes are invalid. `prev` is the prior result of this declaration. It starts unavailable and resets on replay. `series` stores an intermediate array. Use a named series for the first argument of window functions.
- Choose `pane` or `overlay` (default). Use `line`, `level` or `histogram` for named values. Put histograms in a pane. Use `fill upper lower` after two plots. A `flag` is a condition. An alert fires on the change from false to true. A `marker` or `event` fires on every confirmed true candle. Events and markers draw dots. Each public output can be selected in the scanner. Booleans are 1 and 0.
- Arithmetic includes `+ - * / %`, comparisons, `&& || !`, parentheses, `abs sqrt log min max pow`, `if(condition, yes, no)` and `nz(value, fallback)`. A missing input, invalid division or nonfinite result produces an unavailable value. Only use a fallback if it makes sense for the calculation.
- Rolling functions include `sma ema rma rsi highest lowest mean stdev`. Each takes a series and length. Use a constant or parameter for smoothing lengths. EMA starts at the first observed value. RMA uses Wilder smoothing after the initial mean. RSI requires a full set of changes. Standard deviation uses the population denominator. `crossUp(a,b)` means a moved from at or below b to above it. `crossDown` does the reverse.
- Functions take numeric arguments and may call earlier functions. `fold(n, initial, expression)` evaluates the expression n times. `i` runs from 0 through n−1. `acc` starts at initial and takes the result each time.

### Examples

These examples are also in **Discover**. Duplicate the channel and set one copy to 20 bars and the other to 55. Each instance has its own identity and style.

```
iris 1 donchian 1 Donchian Channels
integer length 20 1 1000
line upper = highest(high, length)
line lower = lowest(low, length)
line middle = (upper + lower) / 2
fill upper lower
marker breakout = close > upper[1]
```

This smoother moves faster when price travels in one direction. The first bar of a session resets the result to the close.

```
iris 1 adaptive 1 Session smoother
input speed 0.4 0.01 1
fn smooth old x weight = old + (x - old) * weight
series travel = nz(fold(5, 0, acc + abs(close[i] - close[i + 1])), 0)
series weight = speed * nz(abs(close - close[5]) / travel, 1)
line adaptive = if(newSession, close, smooth(prev, close, weight))
```

On a five-minute chart, require a confirmed hourly uptrend before marking an RSI cross. `higher` declares minutes and computes an expression on aggregated OHLCV bars. The chart interval must divide the requested interval. Iris aligns by exchange time and carries forward the most recent closed result while the next hour forms. An incomplete bucket cannot supply a confirmation. This example needs at least 55 hours of data. If unavailable, the setup waits. It does not fire retroactively.

```
iris 1 confirmation 1 Hourly RSI setup
warmup 3600
integer length 14 1 500
input threshold 50 1 99
higher 60 trend = if(index >= 54, close > ema(close, 55), 0/0)
series strength = rsi(close, length)
marker setup = trend && crossUp(strength, threshold)
```

Bollinger Bands, average true range and relative volume each use a separate file.

```
iris 1 bollinger 1 Bollinger Bands
integer length 20 2 500
input deviations 2 0.1 10
line basis = sma(close, length)
series width = deviations * stdev(close, length)
line upper = basis + width
line lower = basis - width
fill upper lower
```

```
iris 1 atr 1 Average True Range
pane
integer length 14 1 1000
line atr = rma(tr, length)
```

```
iris 1 relative 1 Relative Volume
pane
integer length 20 1 500
series average = sma(volume, length)
histogram relative = volume / average[1]
level normal = 1
flag elevated = relative > 1.5
```

### Validation and execution

The preview uses 1,200 synthetic five-minute candles, switching to one minute if needed for a higher interval. For zero-based index n, close is 100 + n modulo 30, high is close + 1, open and low are close − 1 and volume is 1000 + n. The last default channel is 109–130 with a midpoint of 119.5. Relative volume ends at 2199 / 2188.5. Preview shows coverage and initial warm-up. Chart lines can change before close. Match symbol, session, interval and available history before comparing values, especially recursive averages. Iris evaluates on the loaded series. A revised bar replaces its previous version.

Version 1 uses a bounded expression interpreter with read-only candle arrays. There is no network, filesystem, native plugin, trading, credential or account interface. Scripts cannot request new data subscriptions. An optional `warmup 3600` declaration asks Iris for 3,600 minutes of candles from the existing feed. Iris uses its cache first. The hint is limited to 6,000 bars and at most three IBKR history pages or ten synthetic pages per feed. It never refreshes a paid MarketData.app page. If the requested session is still short, load more history on the chart. The script must check its own coverage. For outside AI assistance, share only the language guide and invented data. Authoring requires no AI service.

A file is limited to 32 KB, 32 inputs, 32 functions and 48 series. Expressions are limited to 1,024 bytes and 128 tokens. Indexes and windows are bounded by 10,000. Each run has an operation and memory budget, including a 100,000-bar ceiling and 6 million units of work. Expensive scripts may need shorter history or smaller windows. A failure is local to the study. Use **Cancel** to interrupt preview. The three programmable examples above fit this model without loading executable modules.

### Managed versions

Personal work needs no publisher approval. A managed version requires explicit review and permission to distribute, an author, origin, license, compatibility range, declared data requirements, release notes, a SHA-256 digest and synthetic test results. No capability qualifies for automatic approval. Unknown capabilities or inconclusive tests block admission. Approval is specific to the exact package bytes.

For local staging, **Load catalog** reads a signed JSON envelope with base64 payload and signature. Iris uses the Ed25519 public key configured in the app, never a key supplied by a package. Only a newer valid catalog can replace the cached one. A build without a publisher key uses the example collection. The catalog is separate from application updates.

An installed revision stays selected until explicitly changed. Retirement hides a version from new installs. A safety withdrawal disables its managed copies, including saved alert and scan references. Settings remain available. Select a working version for the chart and replace affected scan or alert outputs explicitly. A personal fork has a separate identity. See [the guide](../GUIDE.md#indicator-library) for details.
