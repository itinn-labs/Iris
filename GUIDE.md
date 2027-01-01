# Iris user guide

## First launch

- **Explore Iris** creates a Stocks Overview with simulated AAPL, MSFT, NVDA and QQQ charts at 15m. Switch to Main for MES. These are normal editable workspaces, so connecting a provider later can replace the sample prices.
- **MarketData.app** saves your personal token in Keychain and opens QQQ at 1D. Only QQQ uses this source until you choose more listings. The first request uses API credits.
- **Interactive Brokers** opens the read-only connection controls. Choose IB Gateway or TWS, check the socket port and sign in directly with IBKR. See [Connect to IBKR](#connect-to-ibkr).
- **Import a CSV** opens your first local chart after a successful [import](#import-a-csv). Choose the ticker and the file’s timeframe first.
- **Open Studio** goes straight to the Main chart. Close the welcome window to use the menu bar.

Existing profiles skip setup. Revisit **Iris → Welcome to Iris…** in Studio or use the quick chart’s ellipsis menu. On subsequent visits, token and CSV setup open their Settings tabs. When Stocks already exists or a sample could use external data, the first button returns to Studio. The badge in the Studio and quick-chart footers shows the installed version and build. Click it for **About Iris**. **Iris → Check for Updates…** and the quick chart’s ellipsis menu check for an update on demand. Builds without a configured feed open the release page.

### Updates

In **Settings → Updates**, choose **Stable** for regular releases or **Experimental** to include previews. Iris uses the newest eligible build. Returning to Stable waits for a newer stable build. A **Local feed** label means that checks use a preview server on this Mac.

Official builds check the signed feed at iris.itinn.eu daily by default. Checks send a standard update request with the app version. They work independently of optional usage statistics. Iris disables Sparkle system profiling. A pending update replaces the version badge in Studio and the quick chart. Click it to review release notes and install. Turn on **Download and install automatically** to let Sparkle prepare updates for installation on quit. Turning off scheduled checks also turns off automatic installation. Iris asks before an update restarts the app with active simulated positions, pending Iris Paper orders or forward tests. While closed, Iris cannot monitor local exits or simulate fills. A running forward test stops on quit.

## Data and third-party notices

**Share optional usage statistics** is off by default. Turn it on at first launch or under **Settings → General → Privacy**. Iris sends ITINN Labs a random installation ID, the app version and a signal when you opt in, launch Iris, use Studio or open the quick chart. Repeated chart activity is limited to one signal per view per hour while Iris runs. Reports exclude instruments, prices, account data and trades. The ID is independent of the website's cookie. Reports go to iris.itinn.eu and are kept in Amazon CloudWatch in the US for 30 days. Turning sharing off stops reporting and deletes the local ID. Opting back in creates a fresh ID.

Iris keeps preferences, drawings, imports and Iris Paper history on this Mac. The IBKR chart cache keeps historical pages for up to 30 days. Broker portfolio snapshots stay in memory. An active broker connection sends chart and search requests to your local IB Gateway or TWS session. Live accounts are read-only. Sign in directly with IBKR.

For MarketData.app, the installed app contacts the provider directly with your personal token, the requested symbols and intervals, and the Iris version. Use one key per person. Keep data and derived results inside Iris. The [provider's licensing guide](https://www.marketdata.app/education/licensing/bring-your-own-key/) explains the restrictions on sharing, export and redistribution. Import CSV files you have permission to use. Demo prices are synthetic. Simulations and practice results are hypothetical.

Choose **Iris → About Iris → Third-party notices** for the bundled notices. See the [build guide](README.md) and [broker source notes](Bridge/README.md).

## Controls

Click the menu bar icon to check the latest chart. Click outside to dismiss. Open **Studio** for the larger view. Closing Studio keeps the subscription and chart position. Quit from the quick chart’s ellipsis menu or press ⌘Q in Studio.

| Action | Control |
|---|---|
| Find an instrument | Click the ticker or press ⌘F. Type a company name, fund name or symbol. Use ↑ and ↓ to choose a result, then Return. |
| Favorite a ticker | Click the star beside a search result. Starred tickers appear first in Studio and the quick chart, with separate favorites for each listing. Click again to remove a favorite. |
| Manage [alerts](#alerts) | Click the bell in Studio or a watchlist, press ⌘2, or choose **… → Alerts** in the quick chart. |
| New workspace | Click **+** beside the tabs or press ⌘T. |
| Duplicate a tab | Right-click the tab and choose **Duplicate Tab**. |
| Reorder tabs | Drag a tab onto another tab, or right-click and choose **Move Tab Left** or **Move Tab Right**. |
| Switch workspace | Click a tab, or use ⇧⌘[ and ⇧⌘]. |
| New chart window | Click the window button beside **Layout** or press ⌘N. |
| Draw or measure | Select a Studio chart, then click [**Draw**](#drawings-and-measurements) beside Indicators. |
| Local practice | Open [**Portfolio → Iris Paper**](#iris-paper) to create a virtual account or start a local forward test. |
| Manual IBKR paper trading | Open [**Portfolio → IBKR Paper**](#manual-paper-trading) to connect a separate IBKR paper login. |
| Read-only portfolio | Click [**Portfolio**](#read-only-portfolio) beside the Studio workspace tabs to monitor an IBKR account. |
| Plan a position | Press ⌥L for long or ⌥S for short, drag from entry to stop, then double-click the plan to size it. |
| Quick measurement | Hold Shift and drag in the price plot. Press Esc or click again to clear. |
| Change interval | Click a favorite, or open the down arrow beside the intervals and select a timeframe. |
| Time to candle close | The timer beside the quote and below the price on the right axis counts down to the latest candle’s scheduled end. Choose its location in **Settings → General → Candle countdown**. It stays on that candle while you inspect history. It hides when the candle expires, the chart goes stale, or the feed is offline, delayed or frozen. Demo follows its simulated candles. |
| Inspect time, OHLC and volume | Hover over a candle. The crosshair stays inside the plot. The axes show resize arrows, and leaving the chart restores the normal pointer. The large price continues to show the latest quote. |
| Pan time | Drag the chart or scroll sideways over the candles. Moving toward the oldest candles [loads more history](#older-candles). |
| Leave space on the right | Drag left past the latest candle. The gap stays as new bars arrive. Drag right to close it or double-click the plot to reset. |
| Pan time and price | Zoom on the right-hand price axis, then drag in the candle area in any direction. The price scale stays where you move it until you fit or reset it. You can drag over the volume bars too. |
| Resize RSI or WaveTrend | Drag the horizontal divider above the pane. With both indicators visible, the upper divider changes their combined height and the lower divider moves space between them. Double-click a divider to restore the default heights. |
| Pan or zoom an indicator | Drag vertically inside a pane to move its values. Drag, scroll or pinch its right axis to scale it. Double-click the axis to fit that pane again. Horizontal drags and scrolling or pinching over the plot move or zoom time for the whole chart. |
| Zoom time (X) | Drag the bottom time labels right to zoom in or left to zoom out. You can also scroll or pinch on the axis, or scroll vertically or pinch over the chart. The toolbar magnifiers zoom at the latest visible end. |
| Zoom price (Y) | Drag the right-hand price labels up to zoom in or down to zoom out. You can also scroll or pinch over the price labels. The time range, volume, RSI and WaveTrend stay in place. |
| Fit price | Double-click the price labels to restore automatic price scaling while keeping the time range. |
| Reset both axes | Double-click the chart or use the circular arrow. |
| Show or hide indicators | Open **Indicators** in Studio or **ƒ(x)** in the quick chart. Use the eye beside an indicator in **On This Chart**. |
| Reorder indicator panes | Under **Panes**, click the up or down arrow on a row. Save or update your preset to keep the order. |
| Quick chart / Studio | ⌘1 / ⌘O when Iris is active |
| Settings | Press ⌘, in Studio, click the gear in the footer, or choose **Settings…** from the quick chart’s ellipsis menu. |

## Chart sources

Open **Settings → Market Data** (⌘,) or click the data source on the chart and choose **Providers…**. The first picker sets the default for US stocks and ETFs. The next picker overrides it for the selected listing in all workspaces, Overview tiles and the menu bar. Choose **Default** there to clear an override. Your saved workspaces and favorites stay in place.

- **IBKR / Demo** keeps the existing behavior. Charts start simulated until the broker connects. A disconnected broker stays marked offline. This remains the default for MES and European listings even if you choose MarketData.app for US equities.
- **Demo** on a ticker keeps that chart simulated alongside connected charts. The separate **Offline demo** action disconnects the primary broker and temporarily shows simulated data on every chart. Choose **Resume saved providers** to restore your sources. Use **Connect** to restore IBKR.
- **MarketData.app** and **CSV** support historical charts, indicators and compatible strategy comparisons. MarketData.app can also display a separate midpoint price. Neither provider supplies broker overlays, paper fills or forward-test bars. Existing live Iris Paper positions continue to use separate IBKR feeds. Iris shows an error when the selected source is unavailable.

### MarketData.app

Get a [personal API token](https://dashboard.marketdata.app/), paste it into **API token** and choose **Save**. Choose **MarketData.app** for one stock such as QQQ, or for US stocks and ETFs. Each user supplies a [personal key](https://www.marketdata.app/education/licensing/bring-your-own-key/). Iris stores it in macOS Keychain and requests candles directly from the Mac. **Forget** removes the saved token.

The [stock candle endpoint](https://www.marketdata.app/docs/api/stocks/candles/) supplies snapshots delayed by 15 minutes or one day depending on entitlement. Iris requests split-adjusted prices without dividend adjustments, including premarket and postmarket where available. The footer shows the last source candle’s start or the midpoint timestamp when a separate price is available. If a midpoint predates the latest source candle, Iris keeps the candle price. Open the chart data menu and click **Refresh** to fetch a new snapshot. A failed refresh leaves the previous snapshot marked on screen.

Each page requests up to 1,000 candles. Multiple panes share requests and a bounded memory cache lasting five minutes for recent pages and one hour for older pages. If a refresh returns an older snapshot, Iris keeps the newer chart and cached page. Scrolling back, loading WaveTrend history, opening many tickers or comparing strategies over long periods consumes API credits. The IBKR preload and disk cache do not fetch or store this data. Iris builds 4h candles from hourly or smaller bars and weekly and monthly candles from daily bars.

#### Auto-refresh and hybrid pricing

For example, to monitor a 16-ticker Stocks board, select **Settings → Market Data → US stocks and ETFs → MarketData.app**. Open **Settings → Refresh**. Pick a candle interval and optionally turn on **Hybrid mode** with a separate price interval. The chart timeframe controls the width of each candle. The refresh interval controls how often Iris asks for data.

- **Refresh All** appears in the Overview footer when any tile uses MarketData.app. It refreshes the MarketData.app tiles, including hidden tiles in an enlarged grid. It leaves IBKR streams, Demo and imported files alone. Click the credit count to see the estimated cost, reserve and last update. For a single chart, use the data menu’s **Refresh** button.
- **Candles** defaults to **Daily after close**, once the regular session has ended for 16 minutes. For more frequent updates choose 1, 5, 15, 30, 60 or 120 minutes. **Manual only** stops scheduled requests for that type of data. Chart opens, switches and scrolling can still load data.
- **Hybrid mode** is off by default. When enabled, prices default to every minute. The [stock prices endpoint](https://www.marketdata.app/docs/api/stocks/prices/) supplies an estimated midpoint, which can differ from the last trade. Iris uses that price and its reference close in the header, menu bar and price label. OHLC, volume, indicators and strategies continue to use delayed candles. Hover over **MID** for the separate price and candle times. A midpoint can be marked live only during the regular session and within 90 seconds of its timestamp. Older snapshots are marked stale or delayed. Missing prices fall back to candles. [Access and delays](https://www.marketdata.app/docs/account/data-freshness/) depend on the plan and session.
- **Trading hours** for intraday polling are 09:30–16:00 New York time by default. **Include premarket and after hours** expands this to 04:00–20:00. Iris accounts for weekends, [scheduled US closures through 2028](https://www.nyse.com/markets/hours-calendars/) and early closes. Unscheduled halts may differ. The app checks due times roughly every ten seconds while awake. It targets open charts in the active workspace, the visible watchlist and active midpoint alerts. A minimized or closed Studio still allows updates for an open chart window, the popover or a displayed menu-bar price. Manual requests work outside the schedule.
- **Credit protection** keeps 10 credits in reserve by default. Set the reserve to zero to allow the full balance. The displayed count comes from the last [provider response](https://www.marketdata.app/docs/api/rate-limiting/). **Check balance** requests a new reading. Iris checks the whole refresh cost up front and tracks requests in flight, including older history and strategy downloads. An unknown balance pauses data requests until confirmed. The provider's reset time controls the next window. Other apps sharing your token can spend credits between checks.

Hover over a chart’s status to see when the latest source candle began in your chosen time zone. Hybrid mode shows the midpoint timestamp separately. A successful refresh can still return delayed data.

While **Check balance** is running, new data requests wait. If the check times out or returns missing or expired credit information, Iris pauses spending until it can confirm the balance again. If a data request loses its connection, Iris budgets for the whole unconfirmed request. A [temporary concurrency limit](https://www.marketdata.app/docs/api/troubleshooting/too-many-concurrent-requests/) pauses requests for a minute. A [multiple-IP block](https://www.marketdata.app/docs/api/troubleshooting/multiple-ip-addresses/) pauses them for five minutes. Stop using the key on other devices. For an invalid key, save a valid token in Settings.

For 16 distinct symbols, budget up to 16 credits per candle refresh and 16 for a batched price update. Daily candles and hybrid off are a good starting point on Free Forever. With 5-minute candles and 1-minute prices, a full 390-minute session costs approximately 7,488 credits, plus initial chart loads, manual requests and backfills. Check [plan limits](https://www.marketdata.app/docs/account/plan-limits/) before enabling frequent updates. Refreshing faster cannot shorten an exchange delay.

### Import a CSV

In **Settings → CSV Import**, enter a ticker or leave it blank for the current listing. Choose the **file’s original interval**, then **Choose CSV…**. Use a UTF-8 comma-separated file with one candle per row and a header. For example, these are synthetic 5m bars.

```csv
time,open,high,low,close,volume
2026-03-09 09:30,101,102,100,101,120
2026-03-09 09:35,101,104,100,103,180
```

Use the candle start in exchange time, ISO 8601 with an offset, or Unix seconds or milliseconds. Use `YYYY-MM-DD` for daily trading dates. Header names are case-insensitive. Time can also be named `date`, `datetime`, `timestamp`, or separate `date` and `time` columns. Volume is optional and defaults to zero. Use ungrouped decimal numbers. Iris sorts rows and rejects duplicates, overlapping timestamps and invalid prices or volumes before replacing an import.

The imported copy stays in `~/Library/Application Support/Iris/Imports` until replaced or removed. Import selects CSV for that listing. **Open** selects the ticker and source interval. The trash button removes the copy and restores the default if CSV was selected. Your original file is untouched.

Use the same interval or a compatible larger one. A 5m file works at 15m but cannot supply 1m. For intraday comparisons, the source must divide 30 minutes and all selected timeframes. Include enough sessions for indicator warm-up. An imported MES series uses the file’s own roll convention. Return MES to **Default** for IBKR continuous history.

## Timeframes

The toolbar starts with 1m, 5m, 15m, 1h, 4h, 1D, 1W and 1M. Existing favorites are preserved. Click the down arrow for the full list and click a star to add or remove a shortcut. The menu-bar chart uses smaller shortcuts to keep Indicators and Studio visible. Scroll horizontally if your favorites exceed the available width. The picker shows the current interval beside the arrow when it is unpinned. In a grid, click the interval in any chart header to open the same picker.

Enter 1–1,439 whole minutes or 1–23 hours and click **Add & use**. Equivalent durations share one entry, so 60m selects 1h. Click the × on a custom interval to remove it from the list and favorites. A chart already using it keeps its interval until you change it. Custom intervals and stars are saved on this Mac and shared by all windows and workspaces.

Iris combines smaller [IBKR historical and streaming bars](https://www.interactivebrokers.com/docs/tws-api/doc/md/historical-bars) for intervals without a direct feed. Custom buckets start from the MES trading day at 17:00 Chicago time or midnight in the stock exchange’s time zone. European intraday charts also split longer candles at the local open and close. The number of candles available depends on the interval and broker history. Live revisions replace the newest component, including its volume.

**1W** combines the exchange’s daily bars by Monday trading date. On MES, Sunday evening belongs to Monday. Repeated updates replace the latest day’s volume and prices. Scrolling back can complete the first partially loaded week. Week labels use the exchange date across time zones. Dividers, high/low levels and VWAP group weekly candles by the month of their Monday.

**1M** combines daily bars by calendar month at the exchange. Uppercase **M** means month and lowercase **m** means minute. The month includes the latest day's revisions. Scrolling back can complete the first partially loaded month. Dividers, high/low levels and VWAP reset in January.

The weekly and monthly countdowns estimate the last session close of the week or month. It includes selected 2026–27 exceptions from [NYSE](https://www.nyse.com/trade/hours-calendars), [Xetra](https://live.deutsche-boerse.com/en/know-how/handeln/trading-hours-and-trading-calendar), the [2027 Xetra calendar](https://www.cashmarket.deutsche-boerse.com/resource/blob/5674438/db983db1c0f7a3819ff84f8460793062/data/deutsche-boerse-trading-calendar-2027.pdf) and [CME Globex](https://www.cmegroup.com/trading-hours), including the [2026 Christmas Eve equity index close](https://lpfutures.com/christmas-new-year-2026-futures-trading-hours/). Other holiday schedules and unscheduled closures can differ. Demo simulates through the weekend.

## Older candles

The cache and automatic preloading below apply to IBKR. See [Chart sources](#chart-sources) for MarketData.app and CSV.

Drag the candles to the right, scroll back or zoom out. Near the oldest visible data, Iris loads an earlier page on any timeframe, including custom ones. The chart keeps its position and the latest candle keeps updating. Double-click the chart to return to the latest price. Demo generates earlier synthetic bars.

Open **IBKR** to see **Earliest candle** for the selected chart. **Reload history** bypasses the cache and requests the loaded range again. The chart keeps its current data until the entire refresh succeeds. You can cancel in the panel or click **Retry** on the chart after an error. When the provider has no earlier bars, Iris shows **Start of available history**.

Iris requests fresh data on every subscription. While connecting or changing intervals, it can show a **Cached** preview of recent completed candles. The preview cannot supply live quotes or paper fills. Fresh candles replace it as soon as the broker responds. If a request takes over 20 seconds, **Still loading bars…** means the request is pending.

On short intervals with WaveTrend, the chart opens with recent bars first. Iris loads the remaining sessions in the background, using cached pages only where their coverage meets the next candle. You can pan, zoom and watch live updates throughout. **Setups pending history** means the oscillator is visible while confirmation markers and chart simulation wait for the full input. Use **Retry** after a failure or **Resume WaveTrend history** after cancelling. Strategy comparisons and Iris Paper forward tests keep their own history requirements.

Iris keeps completed source candles on this Mac for up to **30 days**. Windows and workspaces share them by provider, listing, route, contract history and source interval. The current candle stays out of the cache until the next candle starts. Iris replaces overlapping bars with fresh prices and volume, removes duplicate coverage and preserves the age of older data. The cache in `~/Library/Caches/Iris/ChartHistory-v1` is trimmed to 128 MiB on writes, so older pages can be evicted sooner. **Reload history** remains available for corrections outside the overlap.

On **1m and 5m** WaveTrend charts, Iris refreshes the current session and reaches back to the last cached session when it is within three trading sessions. Longer gaps are filled in the background. For example, a Monday refresh can include Friday to cover anything that happened after you closed Iris. Previews and indicators may change as the chart fills in.

When connected to IBKR, Iris automatically preloads 16 sessions of **1m and 5m** history for open Iris Paper positions using **Live prices**, followed by favorite tickers. It waits for the visible charts, requests one snapshot series at a time and revisits successful loads about every six hours while connected. The first download can take longer. These requests use the primary read-only connection and have no quote or order stream. They cannot trigger paper exits or forward tests. Demo accounts stay synthetic. Switching to Demo or disconnecting stops preloading.

### Continuous MES

Select **MES** while connected. The header shows the current live contract. Scroll back across expirations on any interval. A blue dashed line and ↻ mark a contract change between candles. On 1M, hover over a roll month to see both contract codes. Hover over a candle to see the year and contract code. For example, **MESZ26** is December 2026 and **MESH27** is March 2027.

Iris follows [CME’s customary quarterly roll calendar](https://www.cmegroup.com/trading/equity-index/rolldates.html). The switch happens at 17:00 Chicago on the Sunday before the third Friday in March, June, September and December. Daily candles switch on Monday’s trading date. The monthly candle combines the original daily prices and volume of each lead contract in sequence. A position drawing stops its evaluation at a candle spanning two contracts. A gap at a marker can reflect the price difference between contracts. Indicators on the chart include these gaps. WaveTrend ends open simulations at the outgoing contract’s last close and won’t enter from an outstanding signal on the next contract. The separate [comparison periods](#comparison-period) retain their existing rules.

[IBKR limits expired futures history](https://www.interactivebrokers.com/docs/tws-api/doc/md/market-data-limitations) to two years after each expiration. The earliest available lead session moves forward as older expiries drop out. Initial history spanning a roll arrives in stages. The current contract appears first while Iris requests the previous one.

## Workspaces and charts

Start with **Main**, which keeps your existing chart. Use the ellipsis beside **+** to rename it **Indices**. Choose **Side by side**, **Stacked**, or **Four charts** under **Layout**. New charts start on the selected ticker at different intervals. Click a chart to select it, then use the toolbar or the chart's ticker and interval controls. The purple border marks the chart that drives the toolbar, quick chart and menu-bar price. Switching to a smaller layout keeps the other charts for later.

Click **Sync** next to Layout to share the crosshair across visible charts. Hovering over an intraday candle selects the candle containing that timestamp on other timeframes. Calendar candles match by trading date. The horizontal line tracks the same price on matching tickers and the same relative height on different tickers. An arrow beside the price means it falls outside the visible range. Each pane keeps its own zoom, pan, indicators and candle spacing. The switch is saved per workspace and starts off.

Click **+** or press ⌘T. Choose **Analysis** to start with a copy of the selected chart, or **Overview** for a [grid of tickers](#overview). Each workspace saves its charts and selection as you go. Use the ellipsis to rename or delete the current workspace. Iris always keeps at least one.

To copy a whole workspace, right-click its tab and choose **Duplicate Tab**. The copy opens next to it with the same layout, selected chart, ticker groups, timeframes, sessions, indicator and strategy settings, and extra windows. You can edit the copy independently. Named presets remain shared. Drag a tab onto another to place it at that position. Reordering keeps the selected chart active and saves the new order for the next launch. The ellipsis also offers duplicate and move commands for the active tab.

In Analysis, click a chart’s **chain icon** to choose a ticker group. Each workspace has four independent colors. For example, in a four-chart grid, choose **Blue** on two MES charts and **Orange** on two QQQ charts. Changing either blue chart to SPY updates its blue partner. Both orange charts stay on QQQ. Each chart keeps its own timeframe and indicators.

The first chart in a color sets its ticker. The picker shows each color’s current ticker, which a chart adopts as soon as it joins. Choose **Unlinked** to leave a group and keep the chart’s current ticker. The quick chart controls the selected tile’s group. Separate windows use the same groups as their workspace. Iris saves the colors automatically. Existing links open as Purple and new charts start unlinked.

For another display, press ⌘N and move the new chart window there. Each extra window has its own symbol, interval and indicators. Switching tabs restores the workspace's extra windows and positions. Closing an extra window removes it from that workspace. The main Studio selection continues to drive the menu bar.

### Drawings and measurements

**Hold Shift and drag between two prices** to see the move in points, percent and ticks, plus the candle count and elapsed time. You can also Shift-click the first point and click the second. Hold ⌘ to snap an endpoint to the nearest open, high, low or close. The ruler stays visible until you click the chart again or press Esc. Measurements are never saved.

On **MES**, a move up 10 points shows **+40 ticks** and **+$50.00 / contract**. The dollar amount is the signed move for one contract before fees, using [CME’s MES contract specifications](https://www.cmegroup.com/markets/equities/sp/micro-e-mini-sandp-500/specs). On stocks and ETFs, Iris uses its current chart increment of 0.01 for the tick count. Candle count measures the distance between displayed candles. Two points on the same candle give zero, adjacent candles give one, and blank space adds no candles. Elapsed time includes market breaks.

The **Draw** menu and drawing panel show the shortcuts. They select a tool on the active Studio chart or separate chart window. Click once to place a line, ray or text label. For a trend line, rectangle or measurement, drag or click two points.

| Tool | Shortcut |
| --- | --- |
| Horizontal line across the chart | ⌥H |
| Horizontal ray to the right | ⌥R |
| Trend line | ⌥T |
| Rectangle | ⌥⇧R |
| Vertical line | ⌥V |
| Text | ⌥N |
| Measure | ⌥M |
| Long Position | ⌥L |
| Short Position | ⌥S |

For example, mark a high on a 1h MES chart, then switch to 5m. The level stays at the same price. Select a chart in Studio or a separate chart window, click **Draw** (pencil), then choose where new drawings appear.

- **This workspace** is the default. Every chart of the same listing in this tab and its extra windows shares the drawing across timeframes. Ticker link colors have no effect. Duplicating the tab copies its local drawings independently. Deleting the tab removes them.
- **All MES charts** shares one drawing across workspaces. The button follows your ticker. Edits, hiding and deletion affect that drawing everywhere. Use the globe beside an existing drawing to switch its scope. A US listing and its European counterpart have separate drawings.
- The menu-bar chart shows drawings read-only. In **Overview**, click the pencil to show them on the tiles. This starts off for each grid.

Drag a line, label or rectangle edge to move it. Drag a selected handle to adjust an endpoint. Drag inside a rectangle to pan the chart. Double-click a drawing or click its name under **Draw** to edit the label, color, stroke, level price, fill or rightward extension where applicable. Right-click for actions including duplicate. The list also lets you hide, lock or delete individual objects. **Hide all drawings** temporarily clears the view across charts. Esc cancels a tool, Delete removes an unlocked selection, and ⌘Z / ⇧⌘Z undo or redo drawing changes.

Iris saves completed drawings locally using time and price. Times in blank space beyond loaded candles are estimates based on the interval. A market break can change their horizontal spacing when more history arrives. MES retains the original price through contract rolls.

### Watchlists

Click the sidebar button to the left of the Studio tabs or press **⌃⌘S**. To start with the tickers you already follow, click **Import Favorites**. This copies the listings once. You can then change either collection independently.

- Use the list name to switch lists or create another. Use **+** to search and add several tickers at once. The **…** menu adds the current ticker, imports favorites or the current Overview, and lets you rename or delete the list.
- Click a ticker to change the selected chart. Linked charts keep their individual timeframes. In an Overview, a click selects the matching tile or adds a new one. In the menu bar, open the quick chart and click the **list** icon in the footer. Pick a ticker to return to its chart or choose **Manage in Studio**.
- Drag rows to reorder them. Right-click a row to move or remove it. Click **Price**, **Day %** or **Volume** to cycle through descending, ascending and manual order. Click **Symbol** to return to manual order before dragging. Iris remembers each list’s order and the last list you viewed.
- **Create Overview** copies the tickers in manual order into an independent workspace. Later edits leave that grid alone. To choose only some tickers, use **Add from watchlist** when creating an Overview or adding tiles, then adjust the selection.

Day % compares the displayed price with the previous close. Volume and the small line chart use the latest trading day’s loaded candles, which may cover only part of the day. A daily candle supplies volume alone. A dash means the value is unavailable. Check the status under each ticker before relying on its price.

Iris reuses active charts where possible. Opening or switching a list can load more tickers and spend MarketData.app credits, even with manual refresh. Visible lists follow your refresh schedule and reserve. Use **… → Refresh MarketData.app** for a manual update. Closing both watchlist views releases subscriptions that no chart or alert needs.

### Market Scanner and Smart Watchlists

In Studio, press **⌃⌘S**, open a watchlist and choose **Scan list**. Or choose **+ → Scanner**, name the tab, then follow a watchlist or select individual listings. Following a list tracks additions and removals. A custom selection stays independent. The source menu above the table lets you change either choice. A deleted source leaves the scanner empty until you select another one.

Each scanner tab is a Smart Watchlist. For example, choose **Filters → Strong movers → Apply** to see tickers with a move of at least 2% in either direction and relative volume of at least 1.5×. The match count updates while you work. Turn on **Show all** to inspect excluded tickers and hover a cell for its status and conditions. A dash means the value is unavailable.

- **Table** · Click a header to cycle through descending, ascending and original order. Missing values sort last. Drag a header divider to resize. In **Columns**, add or remove a metric, use the arrows to reorder it or reset the widths. Click any row to open its chart in a separate window. A trend cell opens its own interval.
- **Trends** · Choose intervals from 5m, 15m, 30m, 1h, 4h and 1D. Compare the close with an EMA, the Hull slope with its prior value, or both. Choose the lengths. A horizontal arrow means flat or conflicting readings. The rising and falling counts require every selected interval to have enough history.
- **Filters** · Add conditions with separate intervals and choose **All** or **Any**. The example buttons replace the draft, which takes effect on **Apply**. Every referenced input must be available, including in Any mode. Presets save the columns, widths, sort order, filters, indicator interval and trend settings. Loading a preset keeps the tab’s source and monitoring controls.
- **Overview** · Use the grid button to follow matching tickers at the selected indicator interval. Double-click a tile or click its heading to open a chart. Switch back to the table at any time. Existing manually arranged workspaces stay independent. The sidebar and menu-bar watchlist picker also include Smart Watchlists.
- **Alerts** · Choose new entries, changes in trend alignment, or both. A new monitor establishes a baseline. No notification fires simply because Iris refreshed, woke up or reconnected. Each scan groups simultaneous events by list and data source. **⌘2 → History** retains individual events and their chart links. Use the scanner to disable its monitoring or the global alert controls to silence delivery. The optional menu bar count combines pinned lists and counts overlapping listings once.
- **Broker candle updates** · IBKR can revise the last price of a candle just after it closes. The scanner waits for the next bar or eight seconds, whichever comes first, before using that close in indicators and trend alerts. Live quote filters and price alerts continue immediately.
- **Alert templates** · When creating a percentage, indicator or strategy alert, use the list button next to **Create Alert**. Review the compatible listings and confirm. These are independent rules for the current members of the watchlist. Existing active duplicates and listings on other sources are skipped.

#### Reading the numbers

Change and 1D % compare the latest quote with the previous close in price units and percent. The 1h change uses the nearest completed source close at or just before the start of the hour-long lookback. The 1W and 1M columns compare with five and 21 sessions back. Volume covers the available bars in the latest trading day. Relative volume compares the last completed candle with the mean of the preceding 20 candles at the chosen interval.

Studies use completed extended-hours candles. The timeframe menu sets the interval for RSI 14, EMA distance, session VWAP distance, ATR 14, Hull and WaveTrend. Both distances are percentages of the indicator value. WaveTrend shows a confirmed setup on the latest completed candle. WT cross also includes crossovers outside the setup zone. The Reversals example looks for a 15m crossover in either direction with RSI outside 30–70 and a close at least 1% away from the EMA. Last setup shows the start of the most recent qualifying bar in the loaded calculation window. Forex midpoint candles have no traded volume, relative volume or VWAP. Higher intervals are derived locally and can differ from provider-native candles. A grid can show a forming candle before it qualifies for an indicator.

For US stocks, the scanner closes the extended session at 20:00 New York time, or 17:00 on scheduled early closes. Overnight trades start a separate 4h candle and count toward the next trading day. A 4h candle already in progress at 04:00 continues through the premarket open. For European stocks, trades after the local exchange close remain visible intraday and leave the daily candle unchanged. If a 4h candle has missing data, Iris withholds its trend and dependent alerts until it has a complete candle.

Iris samples about every two seconds while awake. It shares compatible feeds and warms longer intervals with historical data. Fresh IBKR and clearly labeled Demo readings can qualify. Quiet, stale, disconnected and delayed quotes, CSV and MarketData.app snapshots are for inspection. Live hybrid prices do not make delayed candles current. MarketData.app requests can use credits and follow the existing reserve. Monitoring cannot recover transient matches during gaps. Scanner rules never place orders.

### Alerts

To follow a 2% drop in QQQ, right-click QQQ in a watchlist and choose **Add Alert**. Select **Day % → Down at least**, enter **2**, check the source and click **Create Alert**. The editor shows the corresponding price when the previous close is available. You can also use an Overview tile’s **…** menu.

- **Price** triggers at or above, or at or below, a price in the listing’s currency. Right-click a candle chart or its price axis to start at that level, rounded to the instrument’s tick size.
- **Day %** uses the percentage move from the previous close. Enter a positive magnitude for either direction. A missing previous close pauses this check.
- **Once** stops after the first match. A fresh quote that already meets the condition can trigger immediately. **Every crossing** waits for the condition to clear before firing again. A new trading day also resets recurring percentage alerts. MES uses 5 pm Chicago time.
- A bell marks watchlist rows with enabled alerts. On charts, an amber bell marks an active price or **Day %** alert. A gray crossed-out bell marks a paused, triggered or expired rule. Hover to see its status and level. The current price and crosshair take priority over nearby labels.
- Drag a dashed line or its bell to change the level. Release inside the price pane to save, or press **Esc** to cancel. A price snaps to the nearest tick. **Day %** stays on the same side of the previous close and rounds to 0.01%. Moving a disabled rule leaves it disabled. Moving an active rule can trigger it immediately.
- Right-click a line or bell to edit, pause, enable or delete that alert. Deletion asks for confirmation and keeps the alert history. Double-click to open the editor. When a drawing or order shares the level, use the bell. Hovering over drawings and trades also highlights the target for a right-click.

#### Managing notifications

Press **⌘2** or click the bell. The **All** menu filters rules by **Active**, **Paused**, **Triggered** or **Expired**. Each active rule shows what it is monitoring or why it is waiting. The pencil opens the editor. Choose **No expiry**, tomorrow, 7 days or 30 days. Rearming an expired rule removes its deadline. Edit it to choose another.

| Control | What happens |
| --- | --- |
| Pause | Stops monitoring the rule until you rearm it. |
| Bell on a rule | Snooze notifications for 15 minutes, 1 hour or 4 hours, or mute until resumed. |
| **All alerts** at the bottom | Apply the same notification controls across Iris. Resuming all leaves any individual mutes in place. |
| **History** | Review the latest 100 events on this Mac and mark them read. **Clear** removes these events and their delivered notifications while keeping the rules. |

**Snooze and mute keep monitoring.** Matches appear as Silent in History. They produce no new banner or unread badge, and Iris does not resend them later. A one-time alert still finishes on its first match. Repeating alerts keep their normal reset rules. The schedule and notification settings survive a restart.

The menu bar shows a bell badge for unread events, including when you display the price. Hover for the count. In the quick chart, use the bell or **… → Alerts**. Iris asks for notification permission when you create an alert. Recurring banners offer **Snooze 15 minutes** and **Mute this alert**.

macOS can hide banners during screen sharing even when Iris says **Banners allowed**. Open **⌘2 → History** to review matches. **Silent** marks events that Iris snoozed or muted. You can check app permissions under **System Settings → Notifications → Iris**.

#### Reviewing the triggering candle

Click a macOS notification or an event in **History**. A separate chart centers the candle under an amber **Alert** marker. Pan, zoom or use the crosshair, then click **Center candle** to return. Your workspace, linked symbols and timeframes stay in place. A signal confirmed at 10:00 on a 5-minute chart points to the 9:55 candle. A price tick at 10:00 belongs to the new candle.

The review is a snapshot. Iris reuses available candles or requests the event’s history from the same provider. A missing candle is reported as unavailable. Reconnect IBKR if necessary. For MarketData.app, the trigger was a live midpoint and the candles may be delayed. Loading a missing paid page requires a click and respects your credit reserve. Demo events save up to 80 simulated candles locally so they can be reviewed after a restart. Older price events without a recorded timeframe use 5 minutes.

#### Running alerts in the background

You can set several rules on the same ticker. For example, a 16-chart Overview with two percentage rules, a price threshold and a matching EMA alert per chart can monitor 64 rules on the same 16 feeds. A different timeframe or an indicator that needs more history can require an extra feed. Opening **⌘2** shows which rules are waiting for data.

Alerts follow the exact listing and source across workspaces. Removing a ticker from a watchlist leaves its alerts intact. Monitoring continues with Studio closed while Iris runs on an awake Mac. Iris checks the next fresh observation after a gap. It cannot catch moves that reverse between updates, during sleep or while disconnected. Alerts never place orders.

After an update, check **⌘2 → Active** and **History**. Iris keeps rules, snoozes, mutes and the latest 100 events on this Mac. If a price was already above a repeating threshold, reopening Iris at the same price won’t send another notification. The price must first move back below the threshold.

**IBKR** uses fresh last trades. A background price or percentage rule shares an existing stream or requests quotes alone. Quiet, stale, delayed, frozen and unverified quotes cannot trigger alerts. **Demo** triggers only on simulated prices. **MarketData.app** requires hybrid pricing and live regular-session midpoints. Background checks follow the price refresh setting and credit reserve. Each additional alert-only listing can use one credit per price refresh, shared across its rules. Manual-only pricing requires a manual refresh of the listing. Historical candles and CSV files cannot trigger alerts.

#### Indicator and strategy alerts

For a bullish WaveTrend setup on MES, configure WaveTrend on the chart, right-click the chart and choose **Add Alert**. Select **Indicator → WaveTrend setup**, choose **15m** and **Bullish**, then set the minimum number of optional confirmations. Choose **Once** or **Every event**, check the data source and click **Create Alert**.

Iris saves a copy of the inputs, timeframe, session and listing. Changing the chart or overwriting a preset later leaves the alert alone. A watchlist alert starts with a matching chart’s inputs when available, otherwise it uses the selected chart. Use the pencil to review the saved rule.

| Event | When it fires |
| --- | --- |
| RSI | Enter or leave the configured overbought or oversold zone. The boundary counts as inside. |
| Price crosses EMA | The close moves above or below the selected EMA. |
| EMA crosses EMA | The first EMA crosses the second. Type lengths or use the arrows to pick chart averages. |
| Price crosses VWAP | The close crosses the chart’s volume-weighted average within a single reset period. |
| Hull reversal | The Hull average changes from falling to rising, or vice versa. |
| WaveTrend cross | The fast and signal lines cross, including crosses outside the setup zones. |
| WaveTrend setup | A cross passes the threshold and all required filters. Strength counts the optional checks that pass out of those available. A minimum of zero accepts any qualifying setup. |

**Strategy** follows the selected Hull or WaveTrend simulation for MES and US listings. Select a chart configuration or saved preset, then choose the timeframe and indicator session. The preset still controls trading hours. **Entry signal** means the simulation is ready to enter on the next open. **Invalidation** means an opposite Hull turn or qualifying WaveTrend exit signal while a simulated position is open. An opposite Hull turn can invalidate a setup even when Hull exits are off. **Simulated exit** reports the exit reason and fill price after the candle closes. Long and Short refer to the position side. These alerts never submit orders or change a Paper account.

Both types check new candle closes while Iris is running and the Mac is awake. Historical bars warm up the calculations. Starting, waking or reconnecting skips earlier signals. Iris shares compatible feeds and keeps a separate subscription when a saved timeframe or its history needs differ. **IBKR** requires fresh streaming bars and trades. **Demo** uses simulated candles. MarketData.app snapshots and CSV imports cannot trigger candle alerts. History shows the close price, time and source.

### Overview

Choose **+ → Overview**, enter a name, check tickers or click **Select all favorites**, then **Create**. Search and check additional listings without losing earlier picks. Stars edit your favorites. Checkboxes choose tiles. **Add tickers** (⌘F) adds another batch. Each listing appears once, so a US and European listing of the same company can coexist.

- Click a symbol to replace it, drag the tile’s header onto another tile to reorder, or open its **…** menu to remove it. Keep one tile or delete the workspace. Click the header to select the menu-bar ticker. The header countdown appears when enabled and space allows.
- Click the plot to enlarge it. Click again or press Escape to return. Double-click the plot for an independent chart window. Scroll over a header or hold Option while scrolling to move through a tall grid.
- Drag a plot to pan in time, scroll or pinch to zoom, or drag either axis. Zoom the price axis first to pan vertically. A colored badge shows the latest chart price. A triangle points to it when it falls outside the visible range. The crosshair shows the time and value under the pointer.
- Click **Sync** beside the pencil to link zoom, pan and crosshairs for this Overview. Iris remembers the switch per workspace. It starts off. When enabled, the selected tile sets the initial view. Each ticker keeps its own price scale and follows vertical changes proportionally. Zoom shares the number of visible candles and horizontal pan follows the right-edge time. Candles stay evenly spaced within each tile, and continuous indicators connect across trading breaks.
- Hover over a synced chart to inspect the same timestamp on each ticker. The vertical line follows the corresponding candle even when its horizontal position differs. The horizontal line follows the pointer at the same relative height on different tickers. Each chart reads its own price at that height. A dot marks the candle’s close. **No bar** means there is no candle covering that timestamp in the loaded data. Daily, weekly and monthly bars align by trading date. The crosshair price takes priority if it overlaps the latest price badge.
- Choose **… → Reset Chart** to reset one independent tile or **… → Reset All Charts** when synced. Toolbar zoom and reset always return the grid to the latest candles.
- Pause over a toolbar icon to see its action. The pencil shows or hides saved drawings on matching tiles. Open a chart window to edit them.
- The default is 15m extended hours with a 20-period EMA. The toolbar sets the timeframe, session, line or candle view, zoom and indicators for the grid. **Indicators** offers EMA/SMA, Hull, VWAP and volume. Changes to interval, hours and indicators in the quick chart also apply to the grid. Strategies stay in detailed charts.
- Zoom changes the number of recent bars per tile. Prices scale independently. Trading breaks, exchange hours and sparse data can give different start times. Daily percentage change uses the prior close. Hover the status icon for feed details or click it to inspect the connection. Inactive workspaces pause their subscriptions.

## Settings

Use **General** for appearance and startup, **Market Data** for providers and tokens, **Refresh** for schedules and credit limits, and **CSV Import** for local history. Preferences are saved on this Mac.

- **Appearance** follows System by default. Choose Light or Dark to override it for Iris.
- **Display time zone** defaults to each instrument’s exchange. Click the Studio footer clock or open Settings to use your Mac’s time zone, UTC, Chicago, New York or a city from the searchable list. This updates intraday axes, crosshairs, quote timestamps, simulated trade times and comparisons across all windows. Daily, weekly and monthly candles keep their exchange date. Session boundaries and indicator calculations stay on their original market calendars.
- **Candle countdown** defaults to **Both**. Choose **Price axis**, **Header**, **Both** or **Off** for all charts, including the menu-bar chart and Overview. The crosshair takes priority if labels collide. With a day or more left, the timer shows days, hours and minutes.
- **Open Iris Studio at launch** shows the full window when Iris starts. Leave it off for menu-bar-only startup. The `--studio` launch argument still opens the window.
- **Connect to IBKR at launch** reuses your last IBKR app and port. With Gateway selected, Iris opens the installed app if needed and waits for sign-in. With TWS selected, Iris tries the existing session once.
- **Show price** replaces the menu-bar icon with the last trade. Click the text to open the quick chart. The display checks the existing feed once a second. Only confirmed live quotes appear without a status label. Demo, delayed, unverified, streaming, stale and frozen prices are marked. A dash means no trade has arrived yet.
- **Show ticker symbol** is on by default. Switch it off for a shorter price display. Hover over the price to check the selected symbol.
- **Show daily change (%)** adds the percentage change from the previous close beside the price. Gains appear in green with a plus sign, losses in red with a minus sign, and an unchanged price shows a neutral 0.00%. A contrasting background keeps the signed percentage legible over the desktop. Iris hides it until both the price and previous close are available.

## Trading sessions

Use the **Regular hours** or **Extended hours** menu beside the instrument name. The quick chart and smaller tiles abbreviate them as **RTH** and **EXT**. Each chart saves its own choice. Extended is the default and shows all available bars. Regular uses 09:30 to 16:00 New York for US charts or the local stock exchange’s standard hours for European charts. Longer intervals include the shortened last candle. The quote in the header still follows the live feed. The price line uses the last visible close outside the selected session. The selector applies to intraday charts. Daily, weekly and monthly candles are already aggregated.

- In **Indicators → On This Chart**, expand **Hull**, **MA Ribbon**, **VWAP**, **RSI**, **WaveTrend** or **High & Low** and use **Session**. Each starts on **Follow chart**. Use **Regular hours** to ignore extended trading or **Extended hours** to include it even on a regular-hours chart. The ribbon shares one choice across its averages. The indicator preset saves these choices. Session shading always follows the displayed candles.
- In **Strategies → Indicator session**, choose the input for Hull, EMA, VWAP and ATR together. Adaptive, Adaptive · 60 min and Adaptive · Rest of day default to regular inputs for stocks and ETFs and extended inputs for MES. **Adaptive · Near EMA** uses extended inputs on all instruments. **Follow chart** updates with the current chart. Hull signals, entries and exits stay inside regular hours in every mode. A pre-market reversal cannot queue a trade at the open.
- To match the two Hull lines, use the same session, length and source. **SIM** identifies the strategy. A line with a different session from the chart shows **RTH** or **EXT** in the price legend. When regular hours are selected for a calculation, its line has gaps outside those hours on an extended chart.
- To compare sessions, save a strategy preset with regular inputs and another with extended inputs. Select both under **Exits & presets**. The comparison requests extended history when needed, filters each row independently and scores only full sessions in common. Switching the chart session invalidates results that follow the chart.

On larger or custom intervals, changing hours can reload smaller bars to split candles at the open and close. A session choice never changes the display time zone or the broker connection settings.

## Indicators and presets

Open **Indicators** in Studio or **ƒ(x)** in the quick chart to go straight to the Indicator Library. **On This Chart** groups your current indicators into **Price chart** and **Panes**. The quick chart follows the selected Studio chart. An Overview shares settings across its tiles.

- Click **Add** to browse the built-ins. Select **Add** beside an indicator or **Configure** to edit one already on the chart. Expand a row to change its settings. The star in the library adds it to **Favorites**.
- Use the **eye** to hide an indicator without losing its place. **… → Remove from chart** removes the row. **Clear indicators** removes all rows, including volume. An active strategy has its own settings.
- Under **Panes**, the first row is closest to the candles. Click **↑** or **↓** to move a pane, including WaveTrend and RSI. For example, move WaveTrend up once to exchange places with the RSI directly above it. The divider on the chart resizes the panes.
- Under **Presets**, enter a name and click **Save** or **Update**. Presets retain your settings, visibility and pane order across workspaces. Older charts and presets start in the same order as before.

- **Sessions** marks the MES trading day with a purple line at 17:00 Chicago time. Stocks use midnight at their exchange. On European listings, **Sessions** shades the local regular session and any available pre-market and post-market bars. In exchange time, the date at a divider is the trading date. Other display zones mark local date changes along the time axis. Hover for the candle's date and time. On US charts the colored strip uses standard weekday US equity hours in New York time. Orange starts at 04:00, green at 09:30, blue at 16:00 and gray at 20:00. An hourly candle can span the cash open. Shading follows local daylight saving time and accounts for scheduled equity early closes. The 4h and 1D charts show weekly dividers. The 1W chart shows monthly dividers and 1M shows yearly dividers. On MES, Sunday at 17:00 Chicago starts Monday’s trading week.
- **High & Low** draws horizontal levels from the highest high and lowest low of each trading day through 1h, each Monday-based trading week on 4h and 1D, each month on 1W, or each year on 1M. Levels use all loaded candles from the selected input session in the period, including those outside the viewport. The earliest period can be partial. The current period updates as data arrives.
- **Volume** draws bars behind the candles. Click the **Volume** label in **Indicators** or **ƒ(x)** to adjust **Height** (1–100% of the price plot for the tallest visible bar) and **Opacity** (0–100%). Changes appear immediately. Scroll to **Presets** and use **Save** or **Update** to keep both values in a named preset. The eye hides the bars without losing your settings. **Restore defaults** brings back automatic height (16% in Studio, 14% on compact charts) and opacity (32% in dark mode, 25% in light mode). Hover over a candle to see its volume in the header even when the bars are hidden.
- **Hull** starts at 56 bars on Close, green when rising and red when falling or flat. Change its length, source and both colors in Hull settings. The [Hull moving average](https://www.tradingview.com/support/solutions/43000589149-hull-moving-average/) smooths the difference between twice the half-length weighted average and the full-length weighted average. Iris rounds the half length down and rounds the square root to the nearest integer for the last smoothing step. At 56 the first value appears on bar 62.
- **MA Ribbon** starts with SMA 10 (black), EMA 55 (purple), EMA 113 (blue) and SMA 144 (green), all calculated on Close. Click the label to add an EMA or SMA. Choose each line's source and positive length, then click its color for a swatch or a six-digit hex value. Uncheck a line to hide it or click its trash icon to remove it. The eye hides the entire ribbon while retaining these choices. **Restore defaults** replaces the current ribbon. The chart adjusts black, white, purple and blue for contrast where needed.
- **VWAP** shows a solid orange line. Click its swatch to change the color. Iris uses the [HLC3 calculation](https://www.tradingview.com/support/solutions/43000502018-volume-weighted-average-price-vwap/) on loaded bars. Each candle contributes the average of its high, low and close weighted by its volume. The line resets each trading day through 1h, each trading week on 4h and 1D, each month on 1W, and each year on 1M. It starts when the first positive volume arrives in a period. A partial period or a different candle interval can produce a different value.
- **RSI** uses Wilder's 14-period calculation on closes with a 14-period EMA of the RSI. The lower pane shows dashed 70, 50 and 30 levels, a purple background and green and red gradients beyond the outer levels. The first reading requires 15 candles. Hover to inspect both lines. Click the **RSI** label to edit the input, lengths, levels or fills. **Restore defaults** resets RSI settings.

- **WaveTrend** starts off. Choose **Indicators → Add → WaveTrend** and click **Add**. Expand its row to edit settings. The solid WT1 line uses HLC3, channel length 10 and average length 21. Dashed WT2 is its four-bar simple average. The shaded zones span ±50 to ±60. The dashed thresholds start at ±50. Hover any cross to inspect the two lines and see why it qualified or was skipped. Small dots indicate ordinary crosses. Green and red diamonds mark qualifying upward and downward crosses on closed candles. Turn on **Mark confirmed setups on price chart** for triangles at the matching candles. These are indicator events only.

  **Long 2/3** means WT1 crossed up with WT2 below −50 and two of three available **Confirm** checks agreed. A short needs a downward cross above +50. The score counts agreements, so it says nothing about win probability. Change either length, signal length, threshold or colors in **Indicators → WaveTrend**.

  | Mode | Effect on setups |
  | --- | --- |
  | Off | Ignore this check. |
  | Confirm | Count agreement without hiding a setup. Omit checks still waiting for data from the score. |
  | Require | Hide the setup unless the check passes. Required checks stay separate from the score. |

  A hollow marker means zero agreements, half-filled means some and solid means all. With no scored checks Iris keeps the plain solid marker and omits the fraction. Studio shows scores next to the diamonds where space allows. Hover the candle in either chart for the score and details. A check mark means pass, × means fail, a dash means missing data and an asterisk marks a requirement.

  New indicator settings and **Restore defaults** put the four technical checks on **Confirm** and news on **Off**. Existing indicator presets keep checked rules as **Require** and unchecked rules as **Off**. The checks use the indicator's session. Longs look for a close above the prior 1h EMA 48, a rising 4h EMA 21, a positive previous trading week and RSI 14 at or below 30 within the last three candles. Shorts use the reverse and RSI at or above 70. At 4h each completed chart candle counts once, including a short candle at the session open. Below 1h the indicator loads at least 16 trading sessions, including the current one.

  Iris temporarily switches off EMA checks when the chart interval doesn't divide the EMA interval evenly, and news on daily charts. Switching back restores the saved selection. Strategy rules remain separate and incompatible strategy intervals are skipped.

  The news check uses the signal candle's closing time. It covers 08:00–09:30 New York on CPI and jobs release days and 13:30–15:30 on scheduled Fed decision days. The offline snapshot covers [2025](https://www.bls.gov/schedule/2025/home.htm), [2026](https://www.bls.gov/schedule/2026/home.htm) and [2027](https://www.bls.gov/schedule/2027/home.htm) plus the [Fed decision calendar](https://www.federalreserve.gov/monetarypolicy/fomccalendars.htm). The [revised 2027 schedule](https://www.federalreserve.gov/newsevents/pressreleases/monetary20261112a.htm) excludes the October strategy meeting. Outside coverage, **Require** blocks and **Confirm** shows missing data.

  To check a published annual schedule, run `swift Packaging/WaveCalendar.swift 2027` from the repository root. This downloads the [OMB release schedule](https://www.whitehouse.gov/omb/information-resources/guidance/us-principal-federal-economic-indicators/) and Fed meeting calendar, then prints the dates for review. Check BLS revisions before updating the snapshot in `WaveTrend.swift`. The app uses that snapshot offline. It cannot anticipate unscheduled events or automatically apply revisions.

Hover to see line values at a candle. The legend shortens when space is tight. Each SMA waits for a full window. Each EMA starts from the first loaded source value. Both use the selected session’s loaded history as you pan and zoom.

See the [CME MES contract hours](https://www.cmegroup.com/markets/equities/sp/micro-e-mini-sandp-500/specs), [Nasdaq session hours](https://www.nasdaq.com/market-activity) and [RSI calculation](https://www.tradingview.com/support/solutions/43000502338-relative-strength-index-rsi/) for the timing and calculation conventions.

### Indicator Library

To compare a fast and slow RSI, open **Indicators → Add**, select **Add** beside RSI, then open **… → Duplicate**. Set one length to 7 and the other to 28. Each pane has separate controls. Use the eye to hide a study or **…** to move or remove it. Under **On This Chart**, save the preset.

New built-ins start with the original indicator settings on the current chart. RSI takes the source, lengths, levels, session and fills from the chart’s original RSI settings. EMA and SMA use the first enabled ribbon line of the same type, then the first saved line of that type, then the factory setting. **Duplicate** copies all the settings of the selected library instance.

For RSI, expand the study under **On This Chart**. Set **Overbought level** (51–99, default 70) and **Oversold level** (1–49, default 30). The midpoint stays at 50. Changing either level on a version 1 RSI upgrades just that chart instance to version 2 and keeps its colors, lengths and other settings. Save the preset to keep the new levels. Existing scanner rules and alerts keep their saved thresholds.

In **Pane** view, choose a color beside **Upper band**, **Middle band · 50** or **Lower band** to change that dashed line. **Background between bands** tints the middle region. The two gradients follow the new levels. The crossing dots appear on confirmed candles and can be hidden independently of alerts.

- Use the collection menu to search **On This Chart**, **Built-in**, **Installed**, **My Indicators**, **Favorites** or **Discover**. The star saves a favorite. **Install** keeps an example locally. **Add** puts an instance on the chart.
- Choose **New script**, **Import** or **… → Make editable copy**. Edit the formula, choose **Validate & preview**, then **Save**. **My Indicators** stores private versions on this Mac. See [the language and example files](docs/INDICATORS.md).
- On a five-minute chart try **Discover → Hourly RSI setup**. Install it, add it and select **setup** under **Indicator column** or **Indicator condition** in a Scanner. Use **≥ 1** for a true condition. To monitor the same event, use **Add Alert → Indicator → Indicator output** and select **setup**. Match both interval and session. Selecting an output from **On charts** saves that chart’s effective session in the new scanner or alert rule. The scanner uses extended hours for unbound **Follow chart** selections. Missing inputs display as unavailable. Alert controls, snooze, mute and opening the triggering candle work as for other indicator alerts.
- Use **… → Edit as new version** for a personal update. Select a saved version from **…** to switch back. Existing charts, saved presets, filters and alerts keep their settings and source. To upgrade one chart choose its version under **On This Chart**. To change a scan or an alert, choose the new output again. Library removal deletes the library history. Export personal work first. Pinned instances stay usable unless the publisher has withdrawn that managed version.
- Studies work with loaded candles, including offline history. Only eligible fresh sources can trigger monitoring. Custom indicators have no access to accounts or orders and do not change strategies or Iris Paper.

## Strategies

In Studio open **Strategies → Strategy preset**. Choose a preset such as **Hull · Adaptive** or **WaveTrend · Intraday 15m**. Turn on **Simulate trades** to inspect fills on the chart. Switching presets keeps the current interval and simulation state. If you choose **WaveTrend · Swing 1h** on a 15m chart, click **Use 1h preset interval** to switch to hourly bars. A comparison runs even with the simulation switch off. Chart replay cannot send orders. Use [Iris Paper](#iris-paper) separately to forward test new signals locally.

### WaveTrend strategy

Choose **Edit rules** for three groups of settings. **Signals** controls the trading schedule, oscillator lengths, entry level and appearance. **Filters** controls trend, RSI and event checks. **Exits** controls long and short stops in ticks, the optional full target, the opposite-cross level and RSI exits. Under **Presets & compare** save a named copy to compare it alongside the built-ins. The chart and saved indicator presets stay independent. If the standalone WaveTrend indicator is on, its pane takes priority. Hide it to see the strategy’s **SIM WT1** pane.

| WaveTrend preset | Entry hours in New York | Required confirmations | Exit policy |
|---|---|---|---|
| Pullback 5m | All available hours | 1h EMA 48, 4h EMA 21 slope, prior week, recent RSI, event filter | 1R target, overnight allowed |
| Intraday 15m | 09:30–16:00 | 1h EMA 48, 4h EMA 21 slope, event filter | 1R target, flat by 16:00 |
| Swing 1h | 09:30–16:00 | Recent RSI | No profit target, overnight allowed |

All three start with extended inputs and the [WaveTrend indicator](#indicators-and-presets) at 10/21/4. An upward cross below −50 can enter long, a downward cross above +50 can enter short. A qualifying signal fills at the next bar’s open if entry hours permit. The higher-timeframe filters use completed candles. Recent RSI means at least one of the last three RSI 14 values, including the signal, was at most 30 for a long or at least 70 for a short. The event filter closes positions and blocks entries during the listed CPI, jobs and Fed windows. With that filter enabled, dates outside 2025–27 block new entries.

Stops start 250 ticks away for longs and 150 for shorts. One unit of risk (1R) is the stop distance from the fill. MES uses 0.25-point ticks, so the two distances are 62.50 and 37.50 points. Equities use one-cent ticks. Longs also exit at the next open after a downward cross above +50, or above zero with RSI over 70. Shorts use the reverse rule below −50, or below zero with RSI under 30. A qualifying opposite entry can reverse the position. A stop takes priority if a source candle touches both levels after the open.

Use an **Extended hours** chart to see every fill, including overnight exits. The indicator session can still be regular. With extended inputs, hourly MES candles run continuously from the 17:00 Chicago session boundary. The 1h and 4h filters require chart intervals that divide their periods evenly. Incompatible combinations are skipped.

For the MES research comparison, select all seven built-ins in **Presets & compare** (or **Exits & presets** from Hull). Choose **Preset intervals → Research · 484 sessions → Compare presets**. Each WaveTrend preset uses its own interval and Hull uses 15m. Use one point per round trip. **Current** tests all on one interval, and **All favorites** tests each compatible combination. Selecting a row applies its interval and configuration.

Comparisons start flat on the first shared trading date and close open positions at the end of each MES contract or selected sample. All-hours trading includes shortened dates between those bounds. US entry schedules require full cash sessions. Trades count on the exit date, with exits outside the shared dates grouped into the next shared session. Drawdown uses closed trades only and can understate losses during overnight positions. The chart uses its own history and can still show an open position at the right edge.

### Hull strategies

To try **QQQ**, select **QQQ → 15m → Strategies**. Turn on the switch to see simulated trades on the chart. Set **Shares** and **Round trip**, then open **Exits & presets** to compare presets on the current interval or across favorites. This works for US stocks and ETFs available through the existing USD SMART lookup. Each run compares strategies on one ticker.

- Stock and ETF results use USD. The default is one simulated share and an assumed $0.02 per share per round trip. A $0.50 gain on 100 shares would show $48 after this cost. The two settings are shared across stocks, persist locally and update results without changing the signals. They are separate from MES costs and strategy presets.
- Hull stock strategy inputs default to [regular trading hours](https://www.nyse.com/trade/hours-calendars). With regular inputs, strategy VWAP resets at 09:30 New York. With extended inputs it starts at the first available trade bar of the New York day. Shortened sessions contribute to indicator history but are excluded from trading and scoring.
- All four Hull built-ins use ATR to scale stop and target distances with volatility. New charts start with **Adaptive**. VWAP remains available as a chart indicator and a custom entry filter. Active replays and saved presets keep their settings. Iris does not model stock borrow availability, borrowing fees or dividends.

To compare the four Hull presets on MES, select **MES → 15m** in Studio. Open **Strategies → Exits & presets**, check only the four Adaptive presets, choose **Current** and set **Period → Research · 484 sessions**. Click **Compare presets**. Use IBKR history and a one-point round-trip cost to match the study assumptions. Demo uses synthetic prices. Choose a result to apply it, or use **Strategies → Strategy preset** directly. Turn on **Simulate trades** to see simulated trades on the chart.

| Built-in preset | Entry filter | Stop / target | Opposite Hull exit | Wait after a Hull exit |
|---|---|---|---|---|
| Adaptive | EMA 55 | 1.5 / 2.25 × ATR 14 | Off | — |
| Adaptive · 60 min | EMA 55 | 1.5 / 2.25 × ATR 14 | Next open | 60 minutes |
| Adaptive · Rest of day | EMA 55 | 1.5 / 2.25 × ATR 14 | Next open | Until next US session |
| Adaptive · Near EMA | EMA 55, distance under 1 × ATR, extended inputs | 1.5 / 2.25 × ATR 14 | Next open | Until next US session |

All four use Hull 56 and Close by default. Presets leave the chart interval alone. Use **Timeframe** to change it. All supported symbols allow intraday intervals shorter than 390 minutes, including custom ones. A full-session candle would leave no room for a next-bar entry. The switch is saved per chart. Longer intervals pause the simulation. The strategy engine evaluates candles in memory. It never submits orders or reads positions.

Use the checkboxes under **Show** to hide the strategy’s Hull and EMA or VWAP lines. The legend marks them **SIM**. The signals, trade markers and results stay active when you hide the lines. Your regular indicators keep their own colors and draw on top where lines overlap. If two Hull curves coincide, hide the regular Hull in **Indicators** to see the strategy’s colors.

In **Strategies → Edit indicators**, change the Hull length, price source and colors. Choose **EMA** to edit the exponential moving average length, source and color, or **VWAP** to choose Close or HLC3 and a line color. These settings save per chart, independently of named indicator presets. Length and source edits update the simulation even when its lines are hidden. Colors and visibility only affect the chart.

**Strategies → Edit indicators → EMA → Limit EMA distance** lets you set the maximum gap in ATR multiples. If ATR is $2 and the limit is 1, a signal closing $1.90 from the EMA qualifies and one closing $2 away fails. Iris checks the signal close before entering at the next open. The filter uses the ATR length in **Exits & presets**, or ATR 14 for fixed exits. Switching to VWAP or restoring EMA defaults clears the limit. Save a named preset to compare different limits.

To isolate the filter on QQQ 15m, apply **Adaptive · Near EMA**, turn off **Limit EMA distance**, and save the result under a new name in **Exits & presets**. Compare these two presets to keep the indicator hours, exits and cooldown identical. **EXT** and **RTH** identify each preset’s input hours in the list and results. The other three presets use regular inputs on QQQ by default.

The simulation uses the chart’s loaded bars, including bars outside the visible area. Initial MES requests normally cover one day at 1m, three days at 5m and one week at 15m. Equity replay requests 5, 10 and 30 days respectively. For replays built from 30m bars, including 30m, 1h, 2h and 4h, Iris requests 120 D of history. Moving between those intervals reuses the loaded half-hour bars for the current contract and keeps the subscription active. Contract history and the number of complete sessions can differ. Results can change when a fresh history request moves that window. Demo bars are synthetic. A small sample is useful for inspecting individual signals and cannot establish profitability.

Replay restarts candles at 09:30 and 16:00 New York time. The 4h cash session has one 09:30–13:30 bar and one 13:30–16:00 bar. Only the first can produce a new entry signal. Enabling or disabling replay can reload and regroup the chart. The usual weekly high and low levels remain weekly above 1h.

1. A strict Hull turn up with the close below the selected filter signals long. A strict turn down with the close above the filter signals short. Hull and EMA continue across sessions. On MES with extended inputs they include overnight prices and strategy VWAP starts at 17:00 Chicago time on every timeframe. Regular input uses the 09:30 New York open. HLC3 averages the candle’s high, low and close.
2. Both the signal and the next open must be inside 09:30–16:00 New York time. A blue triangle marks the simulated entry at the next open, pointing up for a long and down for a short. Only one position can be active. A forming candle can establish an open price. Signals and exit decisions wait for closed candles.
3. While a position is open, the red zone extends to the stop and the green zone to the target. Distances use the simulated fill, correcting the original script’s use of the signal close. A gap through the stop exits at the open. Favorable gaps use the target. A bar that touches both levels counts as a stop and is marked `Stop*` when the order is unknown. A position still open at the end of the session exits on the 16:00 closing price (EOD). These assumptions differ from a literal [Pine strategy replay](https://www.tradingview.com/pine-script-docs/v5/concepts/strategies/).
4. Open **Strategies** or click the status in the footer. Select a recent trade to center the chart and show its details. **Latest bar** returns to the current view. The curve, win rate and maximum peak-to-trough drawdown use closed trades after an adjustable round-trip cost. The initial 1.00 point ($5 per MES contract) is an example for combined fees and slippage.

**Inspect a completed trade.** A dashed line joins the entry to the exit diamond. Green indicates a gain, red a loss and gray a flat result, before costs. Click either marker, the connecting line or the short label to highlight the candles involved. Studio shows two anchored labels. The quick chart, workspace tiles and smaller windows show the same details in a strip below the time axis. Click again or click empty chart space to collapse. Dragging still pans.

Times follow the chart’s display time zone. Stops and targets reached within a candle show the candle’s full time range. For example, 10:05–10:10 means the simulator cannot tell which second the stop was reached. A fill at the open or session close shows the known time. Closely spaced symbols use short lines to mark the original prices on their candles. Chart labels show gross points for MES or gross USD per share for equities. The strategy panel deducts the round-trip cost.

Iris skips sessions with insufficient warm-up, a missing overnight anchor for extended MES inputs, missing candles or an incomplete past cash session. A continuous session still in progress can contribute closed trades. Iris recognizes the usual equity early closes before Independence Day and Christmas and after Thanksgiving. It has no comprehensive holiday calendar or tick-level fill model. Use the displayed data status to check for stale or delayed bars.

### Exits and strategy presets

Open **Strategies → Exits & presets**. Valid changes apply to the current chart immediately.

- **Fixed points** uses 0.25-point steps on MES. **Fixed $ per share** uses $0.01 steps for equities. Applying a stock preset to MES rounds fixed distances to the nearest quarter point with a one-tick minimum. The saved preset stays intact.
- **ATR multiples** scales both distances with volatility. Set the average true range (ATR) length and each multiplier. Iris uses the strategy’s selected input session, seeds Wilder’s average with the first full window and locks ATR at signal close. It rounds each distance to the nearest instrument tick with a one-tick minimum. For example, an ATR of 8 with the Adaptive preset gives a 12-point stop and an 18-point target from the entry fill. The levels stay fixed throughout the trade.
- **Exit on opposite Hull turn** closes at the next open after a confirmed opposite turn, even if the entry filter would block a reversal. The trade is labeled **Hull**. Stops, targets and the session close on the signal bar take priority.
- **Cooldown** applies only after a Hull exit. Choose **No wait**, **Minutes** (1–390) or **Rest of day**. Minutes run from the exit fill to the earliest permitted new entry fill. A 10:15 exit with a 60-minute wait allows an 11:15 fill. No position reverses on its exit open. A new US session clears the wait.

1. Give the current settings a name and click **Save**. Each preset includes exits, cooldown, the indicator session, Hull and filter inputs, colors and line visibility. Built-ins are read-only. Save an edited copy under a new name. Presets are shared across workspaces. Your active settings are saved separately on each chart.
2. Change the distances or use **Edit indicators**, then save a second name. Select an existing name to apply it, or use **Update** to replace it with your edits. Deleting a preset leaves the chart settings in place.
3. Check the saved configurations to include. Choose **Current** to compare presets on the chart interval, **Preset intervals** for the WaveTrend defaults and Hull at 15m, or **All favorites** to test each one on every starred interval shorter than 6½ hours. Custom favorites count too. For example, two presets and five eligible intervals produce ten rows.
4. Choose the [comparison period](#comparison-period) and click **Compare presets**. All rows use one history snapshot, the same completed sessions and one round-trip cost. Unsaved edits are excluded. The strategy switch can stay off.

The table ranks all combinations together by net results after costs, in points for MES and USD for equities. Check the trade count, recent performance and drawdown before comparing the leaders. Click a row to apply the saved configuration and its interval to the chart. The chart keeps its own history window and strategy switch. See **Compare favorites** below for the scoring rules and how to compare just the current settings across intervals.

### Comparison period

Use **Period** in **Strategies** or **Exits & presets** before starting a comparison. The choice is shared by the current chart’s comparisons until you change it or restart Iris. It leaves the visible chart history and the saved strategy settings alone.

| Period | Sessions included |
|---|---|
| Latest 5 sessions | Up to five recent complete sessions on the selected ticker or MES contract |
| Latest 20 sessions | The default, up to 20 recent complete sessions on the selected ticker or MES contract |
| Research · 484 sessions | January 2, 2025 through December 11, 2026 on the selected ticker or eight quarterly MES contracts |
| Custom research dates | An inclusive range of US session dates within the study, for example March 17 through June 13, 2025 for the June contract |

The research period is fixed. It uses the original [roll dates and exclusions](Sources/Iris/ComparisonPeriod.swift). Stocks and ETFs use one continuous series of the selected ticker’s trades over those dates, with extra history for indicator warm-up. For MES, each expiry gets its own history and indicator warm-up. Only its designated lead sessions are scored. A new contract starts with fresh indicators. Cumulative net points and drawdown continue across rolls. A custom MES range uses the same warm-up as the full study. Closed and shortened days are excluded from the shared cash-session count.

Every row uses the same complete sessions after warm-up, including sessions with no signals. The results show the actual count and first and last session opens in the display time zone. Missing bars or longer indicator lengths can reduce the shared sample. Iris flags any research shortfall. If a contract request fails, Iris reports the error and stops the comparison. Older contracts depend on [IBKR historical data availability](https://www.interactivebrokers.com/docs/tws-api/doc/md/market-data-limitations).

Recent MES runs load seven weekly batches of 1m trades, or fourteen for longer intervals with regular inputs. Research requests for MES cover 15 weeks per relevant contract. For stock runs and MES research, Iris uses 15m source bars for Hull-only runs when all intervals are multiples of 15 minutes, 5m when all are multiples of five, and weekly batches of 1m bars otherwise. A full study that includes 1m can take considerably longer. Close the popover and reopen the same comparison to check progress, or click **Cancel** to stop. Narrowing dates within the study reuses loaded history at the same resolution. **Refresh** requests fresh data. Iris keeps the bars in memory on the current chart.

### Compare favorites

Star at least two intervals shorter than 6½ hours in the timeframe picker. Open **Strategies**, choose the **Period** and click **Compare favorites**. You can compare even with the chart overlay switched off. Demo uses synthetic history for every period.

Rows are sorted by net results after the shared round-trip cost. **Last 5** is the net result over the five latest included sessions, or fewer when history is short. These sessions also count in the total. **Max DD** measures the largest drop from a previous peak in cumulative closed-trade results. A dash indicates no trades for that statistic. Intervals without trades appear last. The highlighted row is your current chart. Check trade count, recent results and drawdown alongside net results. A leading result in one sample can change in another period.

Change the cost or share count to recalculate immediately. Select a row to change your chart interval. After changing a strategy length or source, reopen **Compare favorites** to replay the same history with the new inputs. Switching between preset and timeframe comparisons reuses the snapshot when the period, session and source resolution match. Canceling, switching instruments or data providers, or stopping the chart clears the snapshot. Live ticks never launch a new comparison.

## Plan a position

Choose **Draw → Long Position** (⌥L) or **Short Position** (⌥S). Drag from the entry to the stop or click those two points. The tool uses the vertical distance for risk and places the stop on the loss side. A new plan starts with one unit and a target of 2R, twice the stop distance. Drag the three handles to adjust the entry, stop and target. Drag inside the shaded area to move the plan. Double-click to enter exact prices, change sizing or change visibility. Plans use the existing drawing history, lock and workspace controls.

- **Fixed size** uses a whole number of shares or contracts. **Risk budget** uses the amount in the instrument's currency divided by risk per unit, rounded down. If one unit would exceed the budget the size is zero.
- For example, on MES an entry of 7,400 and stop of 7,390 gives 10 points of risk at $5 per point. A $125 risk budget fits two contracts with $100 total planned risk. A target of 7,414 gives $140 potential reward, or 1.4R.
- The calculation uses chart ticks, with 0.25 for MES and 0.01 for equities. Prices must be on that grid. Results are hypothetical, before fees and slippage. Actual losses could exceed the plan. The tool does not check buying power, exchange-specific equity tick schedules or margin. It cannot submit orders.

Click a position drawing to see its results above the candles. The strip defaults to the most recently added visible plan. **Open** shows the gain or loss at the latest candle close in chart currency and R, where 1R is the original planned risk. The progress bar starts in the middle and moves toward the stop on the left or target on the right. When there is room, **Box end** shows the result at the closing price of the right-hand candle once the next candle arrives. Dotted lines continue past the box until an exit. A diamond marks the exit candle. Its time is the candle’s timestamp in the chart time zone.

Iris waits for a candle to trade at the entry price from the first anchor onward. On the entry candle it ignores a wick that could have happened before entry. Subsequent candles use their high and low. The first exit fixes the result. A gap through the stop uses the opening price and a gap past the target uses the target. If both levels were reached and their order cannot be determined, Iris shows **Both hit · order unknown**. Evaluation uses the loaded candles, timeframe and session, so switching to finer candles can resolve an ambiguous result. It stops at a contract roll. Load earlier candles if the entry is missing.

## Read-only portfolio

Connect to TWS or IB Gateway, then click **Portfolio** beside the Studio workspace tabs. Select an account by its masked suffix. The panel follows the signed-in session. Confirm paper or live in IBKR itself. Loading the portfolio is optional. The chart-only connection works with the panel unopened.

- **Balances** shows the broker's account values, cash by currency, margin and P&L. **Positions** shows each holding with signed size, average price, broker mark and P&L. A dash means no value was supplied. [IBKR account updates](https://www.interactivebrokers.com/docs/tws-api/doc/accounts/updates) can be several minutes apart. Account and individual position P&L use [IBKR’s P&L feed](https://www.interactivebrokers.com/docs/tws-api/doc/accounts/pnl) and reset schedule. A dot beside daily P&L indicates a position stream, typically updated about once a second. If it stops for over ten seconds, daily P&L clears and realized and unrealized values fall back to the account snapshot. Mark and value still follow the slower account updates. Quote CCY identifies the instrument currency. Iris displays IBKR’s P&L values without conversion.
- **Orders** shows working orders and the [completed orders IBKR reports for the day](https://www.interactivebrokers.com/docs/tws-api/doc/order-management/completed-orders). **Trades** shows individual executions and fees when provided. Iris refreshes these snapshots about every 30 seconds. Use the circular arrow to reload the selected account. [Execution coverage](https://www.interactivebrokers.com/docs/tws-api/doc/order-management/execution-details) defaults to the current trading day. The available history and visibility of orders or trades from other clients depend on [IBKR settings](https://www.interactivebrokers.com/docs/tws-api/doc/order-management/master-client-id). Iris uses a nonzero client ID and never takes ownership of manual orders.
- Click a supported row in a regular workspace to open the corresponding chart. The usual ticker links apply. A trade centers its candle when available. Choose extended hours or load older candles if necessary. MES executions appear only on candles from the matching expiry. The continuous chart shows open positions and orders for the lead contract. Other expiries and unsupported listings remain in the panel.
- **On chart** controls positions and unrealized P&L, working orders and trade markers in Studio and extra windows. Overview and the menu-bar chart omit account overlays.
- Studio and extra windows show only the selected Portfolio source and account. Collapsing Portfolio keeps the selection active. Changing the tab hides the previous source’s positions, orders and trades while monitoring continues.
- With **Trade markers** enabled, Iris uses the same entry triangle, exit diamond and connecting line as Iris Paper. Hover a trade to see its prices, size, times and reported P&L. Each partial exit has its own result. The first fill anchors a scaled trade, and **avg** gives the quantity-weighted entry. A reversal can close one trade and start the next. Open positions keep their live P&L visible. For a closed trade without recorded stops and targets, shading shows the realized outcome between the entry and exit.
- **Trades** retains the individual executions. Missing history, opposite fills in the same second or an incomplete account snapshot can leave individual markers. Hover a marker to see its details. When the available history reconciles from flat, Iris can connect fills even with an unavailable P&L. A zero report can mean missing data, so it displays a dash. Iris uses the broker’s realized value without deducting fees again. Use broker records for tax lots and historical TP and SL orders.
- Drag the top handle to resize. Collapsing keeps monitoring across workspaces. Choose **On chart → Stop monitoring and clear data** to remove the overlays and clear the account view. Broker snapshots stay in memory and clear on disconnect. Reopening the connection with the panel expanded requests a fresh view. The primary connection has no commands to submit, modify or cancel orders.

## Iris Paper

Use **Portfolio → Iris Paper** to practise without a second broker login. Everything in this tab is simulated locally. The primary IBKR connection stays read only. The separate **IBKR Paper** tab is for orders sent manually to an IBKR paper login.

1. Click **New virtual account**. Pick a name, starting balance, currency, price source and fee per share or MES contract on each side. The defaults are 100,000 starting cash, 0.01 per share and 2.50 per MES contract per side. These are assumptions you can change during setup. Use **+** beside the account picker to create another account with different assumptions.
2. **Live prices** uses fresh last trades for stocks and futures and live bid and ask quotes for Forex. **Demo prices** follows the selected offline demo chart. Each account keeps one source and one currency. Choose USD for MES or US shares and EUR or CHF for matching European listings. You can practise [Forex](#forex-practice) in any of these accounts.
3. Choose a chart and click **Trade**. Choose **Market** or **Limit** and a whole quantity. You can include a stop and target on a new position. An opposite trade reduces the position. To reverse, close the existing position first. **Positions → Close** lets you reduce part or all of it. The eye button controls the selected account’s chart markers. Trades stay visible when you collapse Portfolio. Switching to another Portfolio tab hides Iris Paper trades and controls. The price source must match the account.
4. With the eye on and no drawing tool active, drag **+ TP** or **+ SL** from the **Iris** position label. Drag an existing dashed line or its **↕** label to move it. The preview snaps to the nearest tick and estimates the result after fees for the remaining size. Release inside the price chart to save. Press **Esc** or release outside to cancel. The saved exit remains active during a drag. A fresh matching price is required. Stop a forward test before editing its position.
   For exact prices or to remove an exit, open **Positions → TP / SL…**. Clear a field to remove that exit. For example, if you bought at 100 and the last trade is 104, you can set the stop at 102. Saving updates the local journal without a new fill.
5. **History** lists fills, local timestamps, quantities, prices, fees and realized results. **Performance** shows realized net, return on starting balance, win rate, profit factor, maximum closed-equity drawdown, fees paid and a cumulative realized P&L curve. Each partial exit counts separately. **Tests** opens the history and performance for an individual run. Use the filter to return to all trades.

Balance includes paid fees. Each exit recognizes its proportional entry fee and exit fee. Open P&L uses the average entry and the latest exit price. Equity is balance plus open P&L and is unavailable if any mark or conversion is missing. Both long and short stock positions reserve entry notional. MES uses 5 USD per point per contract with no margin model. Only Forex includes a spread. This simulator omits queueing, market impact, partial broker fills, borrowing, dividends and forced liquidation.

### Missed limits, stops and targets

Suppose a buy limit at 100 fills at 99.50 while your Mac sleeps. The price later reaches your target of 105, then drops to 101. When Iris reconnects, it can record both the earlier entry and the exit. A price of 105 **before** the entry cannot trigger that target.

Iris checks pending limits and protected positions in **Live prices** accounts when it reopens or reconnects. In **Positions**, **Checking history…** means Iris is replaying the gap. It keeps incoming quotes in order while it checks.

- Recovery starts after the most recent saved observation, fill, placement or edit for that order. Iris excludes the starting second to avoid using prices from before the change. It skips cancelled or rejected orders and never uses a new MES contract to fill an old order.
- **Replay** in **History** means Iris found the first qualifying historical trade or Forex quote. It looks up individual prices in the relevant minutes to establish the sequence, even within a single second. A buy can fill below the limit and a sell above it. Iris rechecks funds and protective levels at the fill price. If the order fills, attached exits become active for subsequent prices. A partial reduction leaves the remaining size protected.
- **1m estimate** means individual prices were unavailable. For a full eligible minute with a clear outcome, Iris uses the opening price if it was already through the level, otherwise the level reached. Forex entries require both bid and ask. Currency conversions use historical rates when needed.
- **History incomplete** means Iris lacks enough evidence to decide what happened. It keeps confirmed fills. For example, an entry can remain open while Iris checks for a missing exit. If the same minute includes a possible entry and target with no clear sequence, Iris leaves the limit pending. Live monitoring resumes and Iris retries after 30 seconds and again two minutes later if the order or position is unchanged.

Historical data can include prices missed by the live feed. Keep Iris running for continuous monitoring. Recovery is local to Iris Paper and leaves completed trades, missed strategy entries, Demo and both broker accounts alone.

### Forex practice

Open **EUR/USD → Portfolio → Iris Paper → Trade**. Choose **Market** or **Limit**. Enter whole units of the first currency, for example 1,000 EUR for EUR/USD. Add take profit (TP) and stop loss (SL) now or drag them onto the chart before or after a limit fills. The quick bar also accepts Forex units. All seven [currency pairs](#forex) support manual Iris Paper orders. The broker and automated strategy controls stay disabled for Forex.

The chart plots the midpoint. [Buys use the ask and sells use the bid](https://help.oanda.com/us/en/faqs/trade-nonexecution-reasons.htm). A buy limit needs the ask at or below your price. A sell limit needs the bid at or above it. For long positions the bid triggers exits and determines open P&L. For shorts the ask does both. A candle touching a level can leave the order pending. Demo uses a fixed spread of one pip centered on the demo price.

For example, buying 1,000 EUR at 1.10020 and selling at 1.10120 earns **10.0 pips** and **1.00 USD**, about **0.91 EUR** in a euro account. [Pips measure the price move](https://www.interactivebrokers.com/support/faq/content/calculate-pip-value-currency-trade-34473353). The money result scales with units. **Positions** and the chart show both, and **History** records each realized result in the account currency. Iris uses average entry when adding size and releases the proportional reserve when reducing it.

Iris reserves full entry value for longs and shorts, without leverage, share fees, commissions or overnight financing. It converts P&L from the second currency at the exit price when needed. If a third currency is involved, Iris uses the additional EUR/USD or USD/CHF midpoint, or a fixed reference for Demo. Live fills and protective exits need a fresh two-sided quote for each required pair. They pause if either side is missing, older than 90 seconds, delayed or frozen. On reconnect, [missed limits and exits](#missed-limits-stops-and-targets) use historical prices on the correct side of the spread. Keep the pair selected for Demo.

### Orders and chart markers

Click **Iris Paper** beside **Portfolio** on a regular Studio workspace to show the trading bar. The selected virtual account and Portfolio mode are remembered. Click **Unlock** to allow one-click simulated orders. The first time, confirm to enable **Settings → General → One-click trading in Iris Paper**. Verify the account, symbol, size and Market or Limit selection. **Buy** and **Sell** immediately submit a local simulation. **Lock** disables the quick buttons. Restarting, changing accounts or leaving Iris Paper mode also locks them. Use **Trade** to attach exits at entry. Neither broker connection is unlocked by this control.

With **Iris Paper** selected in the main Studio window, right-click a price chart or its vertical axis, including on an Overview tile. Choose **Iris Paper · Buy Limit** or **Sell Limit**. Review the price, side and quantity beside the chart, then click **Place buy limit** or **Place sell limit**. This works with the quick bar locked. A pending limit or a forward test on that ticker prevents another limit for the same account.

To pick a price in the quick bar or the ticket beside the chart, select **Limit**, click the **Limit price** field, then click the matching chart or price axis. The price snaps to the nearest tick. Picking a price only fills the field. You can still type a price or drag the chart to pan.

To adjust a pending Iris Paper order, drag its amber dashed line or label in Studio or Overview. The price axis previews the new price. Release to save, or press **Esc** or release outside the plot to abandon the move. The original order remains active until you release. A move requires a fresh price and must keep the order pending. Buy limits stay below the current buy price and sell limits above the current sell price. Quantity, take profit and stop loss stay unchanged.

To set exits before an entry fills, drag **+ TP** (take profit) or **+ SL** (stop loss) from the amber label to a price. For a buy limit, place TP above the limit and SL below it. Reverse those sides for a sell limit. The preview estimates net profit or loss after fees assuming a fill at the limit. Drag the green or red line or its label to adjust it. Right-click it to remove just that exit. Changes require a fresh quote. Saved levels activate when the entry fills. If you already hold a position in that ticker, use its exit controls instead.

Each **TP** and **SL** label shows the price and estimated gain or loss in your Iris Paper account currency, including fees for both sides. Pending orders assume entry at the limit. Open positions use the average entry and remaining quantity. A stop moved past break-even can show a gain. Forex labels also show pips when space allows. If a separate conversion quote is missing, Iris shows **Awaiting FX rate**. The actual result depends on the fill and conversion prices.

To cancel the pending limit and its attached exits, click **×** on its label or right-click the amber line and choose **Cancel Iris Paper…**. This works even without a fresh quote and leaves any open position and its protective exits in place.

Click **Hide trades** to temporarily hide chart executions, position and order levels, and strategy trade markers without interrupting monitoring, pending orders or simulations. **Show trades** restores the previous layer choices. To see broker trades after a restart, open **Portfolio** to start monitoring. Broker execution history is held in memory and limited to the data IBKR provides.

A buy limit fills at the first eligible price at or below your limit. A sell fills at or above. A marketable limit can fill immediately. Iris keeps one pending limit per account and ticker across restarts. See **Positions → Cancel limit**. Funds are checked again on execution. If the fill would invalidate a protective level or exceed available funds the order is rejected. Reducing or closing the position clears its pending limit. A rolled MES limit cannot fill on the next contract. Clear it manually. On reconnect, [Iris checks missed limits and exits](#missed-limits-stops-and-targets) for Live prices accounts. Demo orders need an observed quote, so keep that chart selected. A forward test and a manual limit cannot run on the same account and ticker.

On the chart a blue triangle marks entry and a diamond marks exit. Shading spans the trade and reflects the last recorded target and stop. A gap can put the exit beyond the stop. Hover the trade for times, exit reason, TP, SL and the planned risk/reward ratio when both levels bracket the entry. Added size uses average basis. Open P&L is gross at the last fresh price. Each closed portion shows net P&L after fees. Old journals retain their recorded prices and results but may lack historical TP and SL. Strategy replay uses gross points for MES and gross per-share moves for stocks.

### Forward testing

Select a flat MES or US stock/ETF chart, choose **Forward test**, pick the current strategy or a built-in or saved Hull or WaveTrend preset, set the interval and quantity, and click **Start local test**. For example, start Adaptive on one account and WaveTrend on a second account using the same price source and fees. Each account can run one test at a time. Manual trading on the managed symbol is disabled until you stop the test. Changing an indicator, chart or saved preset leaves the running configuration intact.

- The first observed candle establishes a starting point. Prior candles only warm up indicators. A test evaluates the completed candle when its successor appears. The fill uses the first qualifying observed price in the new candle. Iris skips gaps and transitions more than 30 seconds late, including missed history after a reconnect. Live fills require a fresh timestamp within the same 90-second limit as chart quotes. Delayed, frozen and quiet quotes cannot fill.
- Live tests, pending limits and open positions use background read-only subscriptions while Iris runs, including with Studio closed. Demo tests follow the selected ticker and timeframe. Keep that demo chart selected to receive continuous updates. On return, Iris checks attached stops and targets on existing Live prices positions. Forward tests skip missed entry signals.
- Price exits trigger on observed prices and can gap through a level. After you edit a stop or target, earlier trades cannot trigger the new levels, even after restart. Scheduled exits use the next eligible observation. If a protective or scheduled exit coincides with a new signal, the exit takes priority.
- If a stock trades between cents, Iris keeps the observed fill price for P&L and rounds the strategy’s stop and target to the nearest tick. An MES roll pauses the old test. Stop it and choose **Settle** on the old position to record an explicit simulated exit price for that expiry.
- **Stop test** or quitting Iris turns off automated strategy decisions. Existing positions remain open. Attached price exits continue on fresh observations while Iris is running, including after relaunch. Tests never restart automatically.
- The journal lives in `~/Library/Application Support/Iris Charts/Iris Paper/accounts.json`. Iris saves after each account change and fill. It holds local practice accounts, plans, positions and fills. No IBKR account numbers, credentials or broker trades are copied into it.

## Manual paper trading

For example, keep live TWS on 7496 for prices and positions and run IB Gateway on 4002 for paper trading. You can also use live Gateway on 4001 and paper TWS on 7497. Use separate logins and ports. Check the trading mode inside each IBKR application. Port presets alone cannot identify the account. The two connections share no order routing. The chart and menu-bar price always use the primary feed. See [IBKR’s paper market data guidance](https://www.interactivebrokers.com/support/faq/content/market-data-considerations-paper-trading-1136176599) for subscription sharing.

1. Connect the primary session through **IBKR**. Keep **Read-Only API** enabled on live. Open **Portfolio → Read only** to start monitoring.
2. Sign into **Paper Trading** in the other IBKR app. In **Portfolio → IBKR Paper**, choose the app and its socket port and select **Connect paper**. The second account starts locked. Its balances, positions, orders, recent fills and **On chart** switches are independent. Paper chart badges say **Paper**. Switching views keeps both subscriptions running.
3. For manual orders, verify the Paper Trading banner and socket permissions in the separate paper app. Only that login needs write access. Click **Unlock paper…** and enter its full paper account number locally. Iris supports one individual [DU paper account](https://www.tradestation-international.com/global/simulated-trading/) followed by digits. It requires the exact account reported by IBKR and rejects mixed, multiple or unfamiliar accounts. It never saves the number or the unlocked state.
4. Select a connected Studio chart outside Overview. Click **Order** on the paper bar. Choose Buy or Sell, enter whole shares or contracts and select Market, Limit or Stop. Market orders require a fresh live or streaming quote for that chart. Use a decimal point without separators for prices. A new limit order can include a [stop loss and take profit](https://www.interactivebrokers.com/docs/tws-api/order-types/bracket-orders). Orders and both exits are DAY, with outside-regular-hours trading disabled. Protection expires at the end of the trading day. Risk and reward exclude commissions, slippage and gaps.
5. Click **Review**. Check the account, symbol, exact contract and any MES expiry, side, quantity and prices. **Send paper order** requires a separate click within 30 seconds. This is a local review against IBKR contract details. IBKR can still reject the order. Inspect the result in **Orders** and **Trades**. Paper fills can differ from live trading.

**Positions → Close…** prepares an opposite order. Reduce the size for a partial close. Iris checks the reported position and rejects conflicting working orders. This is a snapshot check, so changes in IBKR can still affect the result. In **Orders → …**, review a [price change](https://www.interactivebrokers.com/docs/tws-api/doc/orders/modify-order) for a standalone limit or stop, or [cancel](https://www.interactivebrokers.com/docs/tws-api/doc/orders/cancel-order) an active order submitted by this Iris paper connection. Check linked exits after a cancellation. Manage prior-session or external orders in IBKR.

**Positions → TP / SL…** prepares exits for the full existing paper position. Open the matching chart for a fresh price first. Enter a take-profit limit, a stop-market trigger or both. Use **Review** and check the exact contract, direction and quantity before **Send paper exits**. Iris assigns a unique [IBKR OCA group with proportional reduction and overfill protection](https://www.interactivebrokers.com/docs/tws-api/ref/order) even to a single exit so you can add its counterpart later if IBKR confirms the group. With both exits, a partial fill reduces the other order and a full fill cancels it. These are DAY orders during regular hours. Check each order’s acceptance in IBKR. Iris blocks duplicate protection and conflicting working orders.

### Drag IBKR Paper exits

1. Select **Portfolio → IBKR Paper**, unlock the separate paper session and enable both **Position and P&L** and **Working orders** under **On chart**. Use a matching Studio chart with a fresh live price and no drawing tool active.
2. Drag **+ TP** or **+ SL** from the **IB Paper** position label. Drag an existing dashed line or its **↕** label to change the price. The preview shows the estimated gross result before fees and slippage. Press **Esc** during a drag or release outside the price plot to cancel.
3. Releasing in the plot opens a paper review. Check the masked account, contract, closing side, full quantity, price change and any linked exit. Choose **Cancel** to leave orders untouched. Only **Submit paper TP/SL** or **Modify paper TP/SL** sends the reviewed change. Reviews expire after 30 seconds. Verify acceptance in IBKR.

Chart edits use the [original order ID](https://www.interactivebrokers.com/docs/tws-api/doc/orders/modify-order) for a single price change. Only unfilled, full-size exits verified by this Iris paper connection qualify. These include linked position exits and both children of a fully filled entry bracket. External orders, earlier connections, partial fills, unconfirmed links and conflicting working orders can prevent chart editing. Manage those in IBKR. The primary connection always stays read only.

**Lock** blocks further submissions, edits and cancellations. Reloading the paper account locks it too. Disconnecting or quitting leaves broker orders in place. After a connection failure, check IBKR for existing orders and fills before trying again. Iris never retries a submission, switches an order to the primary account or connects strategies and position drawings to the ticket.

## Connect to IBKR

Charts in the active workspace share one read-only connection. Each chart has its own history and quote status. Switching workspaces stops the old subscriptions and starts the new ones. Selecting a different tile leaves all chart subscriptions in place.

1. For a lightweight setup, install [IB Gateway](https://www.interactivebrokers.com/en/trading/ibgateway-latest.php). Open **Demo** or **IBKR** in Iris, choose **IB Gateway**, then **Live** (4001) or **Paper** (4002). Choose **Open & connect**. Sign out of TWS before using the [same username](https://www.interactivebrokers.com/docs/web-api/authentication/multiple-sessions). Select **IB API** in Gateway and [sign in directly](https://www.interactivebrokers.com/support/faq/content/access-tws-ib-gateway-via-29091362). Keep Gateway running. Iris never handles credentials or changes broker settings.
2. For an existing Trader Workstation session, choose **TWS** and **Connect**. Defaults are 7496 for live and 7497 for paper. In either app, keep **Read-Only API** on and check that the socket port matches Iris. Enable socket clients in TWS. You can type a custom port for each app. The Live and Paper shortcuts only select a port. Confirm the account in IBKR itself. Iris connects only to loopback with a random nonzero client ID. This primary helper accepts read-only chart, symbol and portfolio requests. Use the separate **Portfolio → IBKR Paper** connection for manual paper orders.
3. Check **History** in the IBKR panel. A bar count confirms a nonempty history response. Check that the dated CME contract and the bar times match the intended market. Bars include extended sessions when available.
4. For [Forex](#forex), check **Midpoint** separately. For stocks and futures, check **Last trade** during active trading. **Live** requires a live data type, last price and recent broker trade timestamp. **Streaming** means that recent standard last trades have advancing timestamps but TWS omitted the feed type. Confirm subsequent price or trade-time changes and updates to the latest candle. A historical response alone does not establish a live entitlement.
5. A disconnected chart stays visible for the same selection. Gateway and previously connected TWS sessions retry after 3 seconds, increasing to 30 seconds between failed attempts. A first TWS connection still tries once. Iris also checks the shared connection for silence longer than 90 seconds, independently of any one ticker. Use **Stop retrying** to stay offline with the last chart, **Connect** to try again, or **Offline demo** to replace broker data with synthetic bars. Changing the symbol or interval clears the old series.

When macOS announces sleep, Iris suspends the active broker session and locks and disconnects IBKR Paper. Wake resumes only the primary connection that was active or retrying. Reconnect IBKR Paper manually. Iris cannot monitor local practice positions while the Mac sleeps. After wake, MarketData.app checks the balance before spending again. If the Mac missed a daily refresh, Iris fetches the latest snapshot once on the next trading day that the chart is open.

MES uses the [continuous quarterly chart](#continuous-mes) with a live subscription to its lead contract. US stocks and ETFs use SMART in USD. Unknown symbols get synthetic prices in Demo.

### Forex

Press **⌘F** in Studio or click the ticker in the quick chart. Type **EUR/USD**, **EURUSD** or **EUR.USD** to open the same pair. Search **Forex** for all seven pairs. Iris supports EUR/USD, GBP/USD, USD/JPY, USD/CHF, USD/CAD, AUD/USD and NZD/USD. Saved compact tickers open directly. Use IBKR for broker data or Demo for synthetic candles.

The large price is the midpoint between **Bid** and **Ask**. Iris requests [spot currency pairs](https://www.interactivebrokers.com/docs/tws-api/contracts/fx-pairs) on IDEALPRO and uses [MIDPOINT candles](https://www.interactivebrokers.com/docs/tws-api/doc/md/historical-bars) for both recent and older history. Check **IBKR → History** and **Midpoint** separately. A live price requires a confirmed live feed and both sides of a valid quote. A candle close can still appear when quotes are missing. Only fresh live midpoints can trigger IBKR price alerts.

Forex uses the full session. Iris uses the schedule received from Gateway or TWS to identify closures. Outside that calendar it estimates Sunday evening through Friday in New York, with a daily break from 17:00 to 17:15, or 13:00 to 13:15 for NZD/USD. Holiday hours can vary. **Shift-drag** measures moves in [pips](https://www.interactivebrokers.com/campus/glossary-terms/pip/). One pip is 0.0001 for these pairs except USD/JPY, where it is 0.01.

Use Forex in Studio, Overview, watchlists, the menu bar and [Iris Paper](#forex-practice). Forex charts hide volume and VWAP because midpoint candles have no traded volume. Your presets stay intact. Strategies, the position sizing drawing and IBKR Paper orders remain unavailable on currency pairs.

### Quote freshness

For example, a stock may last have traded ten minutes ago while its bid is still changing. Iris displays the last trade price with **Quiet** and a clock in Overview. Hover over the status or open **IBKR** for the ages of the last trade, observed bid/ask change and latest candle update.

| Status | Meaning |
|---|---|
| Market closed | IBKR is responding and the contract is outside trading hours. Iris keeps the last price and timestamp. Hover over the status for the next scheduled opening when available. |
| Quiet | The last trade is over 90 seconds old. The confirmed live quote stream for this ticker showed a change in bid or ask price or size within 90 seconds. The initial snapshot does not count. |
| Stale | The last price is unconfirmed. If IBKR sends a recent trade time but the price update is over 90 seconds old, hover to see both ages. Without a current exchange schedule, Iris cannot distinguish a market closure from an interrupted subscription by price inactivity alone. |
| No response | Iris has received no broker messages for more than 90 seconds, including replies to a [read-only time request](https://www.interactivebrokers.com/docs/tws-api/sync-doc/current-time) every 30 seconds. |
| Disconnected | The connection closed or the broker reported a connection loss. |

Iris checks the full trading schedule for the selected IBKR contract, including extended sessions, holiday closures and breaks. The regular-hours chart filter only changes which candles you see. Forex uses its standard weekly hours outside the supplied schedule.

The connection check is shared by all charts. A reply confirms the broker app responds. Each ticker needs its own fresh data. For stocks and futures, Iris samples bid/ask changes at most once every two seconds and never substitutes those prices for trades. **No new bars** can accompany a quiet ticker. **Stale chart** flags a separate problem with candle freshness. Delayed, frozen and unavailable feeds keep their own labels.

### Find a company

Press **⌘F** in Studio or click the ticker in the quick chart. Type **VW** or **Volkswagen** and check the venue and currency before selecting a row. The [Volkswagen share codes](https://annualreport2025.volkswagen-group.com/group-management-report/shares-and-bonds/share-key-figures.html) distinguish ordinary from preferred shares.

| Search result | Listing |
|---|---|
| **VOW** | Volkswagen ordinary shares on Xetra in EUR |
| **VOW3** | Volkswagen preferred shares on Xetra in EUR |
| **VWAGY**, **VWAPY** | US depositary receipts in USD |

Use **VOW3.DE** or **Xetra:VOW** to narrow results to Xetra. Try **SAP** to see how Iris separates listings that share a ticker. Saved charts, favorites and linked charts keep the exchange with the symbol. The local list includes common names and aliases such as **Google**. Iris remembers company names locally when you select or star a search result.

When connected, Iris sends your query to [IBKR symbol search](https://www.interactivebrokers.com/docs/tws-api/doc/contracts/stock-symbol-search) after a short typing pause. Search leaves the chart unchanged until you choose a result. For European stocks, Iris accepts EUR listings on Xetra and in Amsterdam, Brussels, Helsinki, Lisbon, Madrid, Milan, Paris and Vienna, plus CHF listings on SIX. Availability varies by instrument and data permissions.

Iris requests the selected European exchange first. If IBKR denies direct historical data for subscription reasons, Iris retries once through [SMART with the same primary exchange](https://www.interactivebrokers.com/docs/tws-api/doc/contracts/object) and currency. **Xetra · EUR · SMART** identifies the German listing with data that may include trades from other venues. Open **IBKR** to check history and last-trade status separately.

European charts and indicators use standard local weekday hours, including daylight saving changes. [Xetra’s main session](https://www.cashmarket.deutsche-boerse.com/cash-en/trading/trading-calendar-and-trading-hours) runs from 09:00 to 17:30 Berlin time. Special European holiday schedules are not modeled. Strategy simulations remain available for US instruments and MES because their schedules and costs assume US hours and USD.

The footer follows the selected display time zone. The exchange default uses Chicago for MES, New York for US stocks and the local exchange clock for European stocks. It shows the last trade timestamp when available, otherwise receipt time or the most recent bar time. See [quote freshness](#quote-freshness) for the status labels. Demo prices move every two seconds on a simplified calendar. They are never broker prices.
