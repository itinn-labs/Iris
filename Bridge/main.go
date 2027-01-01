// The default binary exposes read-only charts, symbol searches and portfolio requests.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math/rand/v2"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/rs/zerolog"
	ib "github.com/scmhub/ibapi"
)

type query struct {
	Paper      string
	Portfolio  string
	Slot       int
	ID         int64
	Search     string
	Symbol     string
	Exchange   string
	Smart      bool
	Interval   string
	Days       int
	CompareTo  int64
	OlderFor   int64
	Before     int64
	Replay     string
	Ticks      bool
	Expiry     string
	Extended   bool
	Preload    bool
	QuotesOnly bool
	Cancel     bool
}

// European chart requests are directed to the selected venue. Never retry a
// failed lookup as a US stock with the same ticker.
var europeanVenues = map[string]struct{ currency, zone string }{
	"IBIS": {"EUR", "Europe/Berlin"}, "IBIS2": {"EUR", "Europe/Berlin"},
	"AEB": {"EUR", "Europe/Amsterdam"}, "SBF": {"EUR", "Europe/Paris"},
	"ENEXT.BE": {"EUR", "Europe/Brussels"}, "BVME": {"EUR", "Europe/Rome"},
	"BM": {"EUR", "Europe/Madrid"}, "BVL": {"EUR", "Europe/Lisbon"},
	"HEX": {"EUR", "Europe/Helsinki"}, "VSE": {"EUR", "Europe/Vienna"},
	"EBS": {"CHF", "Europe/Zurich"},
}

// The compact symbol is also the persistent chart ID. Never send these as stocks.
func majorPair(symbol string) bool {
	switch symbol {
	case "EURUSD", "GBPUSD", "USDJPY", "USDCHF", "USDCAD", "AUDUSD", "NZDUSD":
		return true
	}
	return false
}

func (p *chart) historyType() string {
	if p.contract.SecType == "CASH" {
		return "MIDPOINT"
	}
	return "TRADES"
}

var sizes = map[string][2]string{
	"2m": {"2 D", "2 mins"}, "3m": {"2 D", "3 mins"}, "10m": {"5 D", "10 mins"}, "30m": {"2 W", "30 mins"},
	"1m": {"1 D", "1 min"}, "5m": {"3 D", "5 mins"}, "15m": {"1 W", "15 mins"},
	"1h": {"1 M", "1 hour"}, "4h": {"4 M", "4 hours"}, "1D": {"1 Y", "1 day"},
}

// Request a few thousand source bars at a time, independently of the live feed.
var pageDuration = map[string]string{
	"1m": "1 W", "2m": "1 W", "3m": "2 W", "5m": "2 W", "10m": "1 M", "15m": "1 M",
	"30m": "2 M", "1h": "3 M", "4h": "1 Y", "1D": "3 Y",
}

type event struct {
	Token     string        `json:"token,omitempty"`
	Listing   *listing      `json:"listing,omitempty"`
	Accounts  []string      `json:"accounts,omitempty"`
	Portfolio *accountView  `json:"portfolio,omitempty"`
	ID        int64         `json:"id"`
	Kind      string        `json:"kind"`
	Detail    string        `json:"detail,omitempty"`
	Zone      string        `json:"zone,omitempty"`
	Value     float64       `json:"value,omitempty"`
	Bars      []candle      `json:"bars,omitempty"`
	Symbols   []symbolMatch `json:"symbols,omitempty"`
}
type symbolMatch struct {
	Symbol   string `json:"symbol"`
	Name     string `json:"name"`
	Exchange string `json:"exchange"`
}
type candle struct {
	Time   int64   `json:"time"`
	Open   float64 `json:"open"`
	High   float64 `json:"high"`
	Low    float64 `json:"low"`
	Close  float64 `json:"close"`
	Volume float64 `json:"volume"`
}

// Low digit identifies independent requests.
const (
	lookup int64 = iota
	history
	quote
	snapshot
	symbols
	calendar
)

type feed struct {
	ib.Wrapper
	accounts portfolioReader
	writeMu  sync.Mutex
	client   *ib.EClient
	ready    chan struct{}
	out      io.Writer
	mu       sync.Mutex
	charts   map[int64]*chart
}

type chart struct {
	query
	contract         *ib.Contract
	active           bool
	completed        bool
	bars             []candle
	zone             *time.Location
	hours, hoursZone string
	nextCalendar     time.Time
	book             [4]float64 // IB tick types 0 through 3 are bid/ask sizes and prices.
	bookSent         time.Time
	feedType         int64
}

func (f *feed) send(e event) {
	f.writeMu.Lock()
	defer f.writeMu.Unlock()
	_ = json.NewEncoder(f.out).Encode(e)
}
func (f *feed) NextValidID(_ int64) {
	select {
	case f.ready <- struct{}{}:
	default:
	}
}

func (f *feed) SymbolSamples(id int64, samples []ib.ContractDescription) {
	result := event{ID: id / 10, Kind: "symbols"}
	for _, sample := range samples {
		c := sample.Contract
		if c.SecType != "STK" || c.Symbol == "" {
			continue
		}
		if venue, ok := europeanVenues[c.PrimaryExchange]; ok {
			if c.Currency != venue.currency {
				continue
			}
		} else {
			if c.Currency != "USD" || c.Symbol == "MES" {
				continue
			}
			switch c.PrimaryExchange {
			case "NYSE", "NASDAQ", "AMEX", "ARCA", "BATS", "IEX", "ISLAND", "NYSEARCA", "PINK", "OTCBB", "OTCQX", "OTCQB":
			default:
				continue
			}
		}
		result.Symbols = append(result.Symbols, symbolMatch{c.Symbol, c.Description, c.PrimaryExchange})
	}
	f.send(result)
}

func (f *feed) subscribe(q query) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if q.Cancel {
		if old := f.charts[q.ID]; old != nil && old.active {
			if old.Preload {
				if !old.completed {
					f.client.CancelHistoricalData(q.ID*10 + snapshot)
				}
			} else if old.Ticks {
				// Historical ticks are one-shot. Removing the page discards late callbacks.
			} else if old.CompareTo != 0 || old.OlderFor != 0 {
				f.client.CancelHistoricalData(q.ID*10 + snapshot)
			} else {
				if !old.QuotesOnly {
					f.client.CancelHistoricalData(q.ID*10 + history)
				}
				f.client.CancelMktData(q.ID*10 + quote)
			}
		}
		delete(f.charts, q.ID)
		return
	}
	p := &chart{query: q}
	if q.OlderFor != 0 {
		parent := f.charts[q.OlderFor]
		if parent == nil || !parent.active || parent.CompareTo != 0 || parent.OlderFor != 0 || q.ID == q.OlderFor || q.Before == 0 {
			f.send(event{ID: q.ID, Kind: "olderError", Detail: "Chart is no longer active"})
			return
		}
		// Keep the chart's route and interval. Only MES can page a different expiry.
		p.contract, p.zone, p.active = parent.contract, parent.zone, true
		if q.Replay != "" {
			f.exitHistory(p)
			return
		}
		duration := pageDuration[parent.Interval]
		if q.Expiry != "" {
			expiry, err := time.Parse("200601", q.Expiry)
			if parent.Symbol != "MES" || parent.Exchange != "" || err != nil || expiry.Month()%3 != 0 ||
				q.Expiry > parent.contract.LastTradeDateOrContractMonth[:6] {
				f.send(event{ID: q.ID, Kind: "olderError", Detail: "Invalid MES quarter"})
				return
			}
			if q.Expiry != parent.contract.LastTradeDateOrContractMonth[:6] {
				c := ib.NewContract()
				c.Symbol, c.SecType, c.Exchange, c.TradingClass, c.Currency = "MES", "FUT", "CME", "MES", "USD"
				c.IncludeExpired, c.LastTradeDateOrContractMonth = true, q.Expiry
				p.contract = c
			}
			if parent.Interval == "1h" || parent.Interval == "4h" || parent.Interval == "1D" {
				duration = "15 W"
			}
		}
		if q.Days > 0 && q.Days <= 20 {
			duration = fmt.Sprintf("%d D", q.Days)
		}
		f.charts[q.ID] = p
		end := time.Unix(q.Before, 0).UTC().Format("20060102-15:04:05")
		f.client.ReqHistoricalData(q.ID*10+snapshot, p.contract, end, duration,
			sizes[parent.Interval][1], p.historyType(), false, 2, false, nil)
		return
	}
	venue, european := europeanVenues[q.Exchange]
	fx := q.Exchange == "IDEALPRO" && majorPair(q.Symbol) && !q.Smart
	if (q.Exchange == "" && majorPair(q.Symbol)) || (q.Exchange != "" && ((!european && !fx) || q.Expiry != "" || q.CompareTo != 0)) {
		f.send(event{ID: q.ID, Kind: "contractError", Detail: "Unsupported listing or comparison"})
		return
	}
	if q.Expiry != "" {
		expiry, err := time.Parse("200601", q.Expiry)
		live := q.CompareTo == 0 && q.Before == 0
		study := q.CompareTo != 0 && q.Before > 0 && (q.Interval == "15m" || q.Interval == "5m" || q.Interval == "1m")
		if err != nil || expiry.Month()%3 != 0 || q.Symbol != "MES" || (!live && !study) {
			f.send(event{ID: q.ID, Kind: "historyError", Detail: "Invalid MES history request"})
			return
		}
	}
	if q.CompareTo != 0 {
		parent := f.charts[q.CompareTo]
		if parent == nil || !parent.active || parent.CompareTo != 0 || parent.OlderFor != 0 || q.Symbol != parent.Symbol || q.Exchange != parent.Exchange ||
			(q.Expiry != "" && parent.Symbol != "MES") {
			f.send(event{ID: q.ID, Kind: "historyError", Detail: "Select the matching active chart"})
			return
		}
		if q.Expiry == "" {
			// Stocks and recent futures comparisons stay on the chart's contract.
			p.contract, p.zone = parent.contract, parent.zone
			f.charts[q.ID] = p
			f.start(p)
			return
		}
	}
	f.charts[q.ID] = p
	c := ib.NewContract()
	c.Symbol, c.Currency = q.Symbol, "USD"
	if q.Symbol == "MES" && !european {
		c.SecType, c.Exchange, c.TradingClass = "FUT", "CME", "MES"
		c.IncludeExpired = q.Expiry != "" && q.CompareTo != 0
		c.LastTradeDateOrContractMonth = q.Expiry
		p.zone, _ = time.LoadLocation("America/Chicago")
		f.client.ReqContractDetails(q.ID*10+lookup, c)
	} else {
		zone := "America/New_York"
		c.SecType, c.Exchange = "STK", "SMART"
		if fx {
			c.Symbol, c.Currency = q.Symbol[:3], q.Symbol[3:]
			c.SecType, c.Exchange = "CASH", "IDEALPRO"
		}
		if european {
			c.Exchange, c.Currency, zone = q.Exchange, venue.currency, venue.zone
			if q.Smart {
				c.Exchange, c.PrimaryExchange = "SMART", q.Exchange
			}
		}
		p.zone, _ = time.LoadLocation(zone)
		p.contract = c
		if !q.Preload && (fx || !q.QuotesOnly) {
			// Optional session calendar. Quotes and history never wait for it.
			f.client.ReqContractDetails(q.ID*10+calendar, c)
		}
		f.start(p)
	}
}

func (f *feed) ContractDetails(id int64, details *ib.ContractDetails) {
	f.mu.Lock()
	defer f.mu.Unlock()
	p := f.charts[id/10]
	if p == nil {
		return
	}
	c := details.Contract
	if id%10 == calendar {
		want := p.contract
		if want == nil || want.SecType != c.SecType || want.Symbol != c.Symbol || want.Currency != c.Currency ||
			(want.ConID != 0 && want.ConID != c.ConID) || (p.Smart && p.Exchange != c.PrimaryExchange) {
			return
		}
		p.hours, p.hoursZone = details.TradingHours, details.TimeZoneID
		f.sendHours(p)
		return
	}
	if id%10 != lookup {
		return
	}
	expiry := c.LastTradeDateOrContractMonth
	if c.SecType != "FUT" || c.TradingClass != "MES" || len(expiry) != 8 {
		return
	}
	if p.Expiry != "" {
		if expiry[:6] != p.Expiry {
			return
		}
		c.IncludeExpired = p.CompareTo != 0
	}
	if p.CompareTo == 0 && expiry <= time.Now().In(p.zone).Format("20060102") {
		return
	}
	if p.contract == nil || expiry < p.contract.LastTradeDateOrContractMonth {
		c.Exchange = "CME"
		p.contract = &c
		p.hours, p.hoursZone = details.TradingHours, details.TimeZoneID
	}
}

func (f *feed) sendHours(p *chart) {
	if p.hours != "" && p.hoursZone != "" {
		f.send(event{ID: p.ID, Kind: "marketHours", Detail: p.hours, Zone: p.hoursZone})
	}
}

// A schedule covers only a few days. Refresh one contract at a time on long-running feeds.
func (f *feed) refreshHours(now time.Time) {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, p := range f.charts {
		if !p.nextCalendar.IsZero() && !now.Before(p.nextCalendar) {
			p.nextCalendar = now.Add(24 * time.Hour)
			f.client.ReqContractDetails(p.ID*10+calendar, p.contract)
			return
		}
	}
}

func (f *feed) ContractDetailsEnd(id int64) {
	f.mu.Lock()
	defer f.mu.Unlock()
	p := f.charts[id/10]
	if p == nil || id%10 != lookup || p.active {
		return
	}
	if p.contract == nil {
		if p.CompareTo != 0 {
			f.send(event{ID: p.ID, Kind: "historyError", Detail: "No matching MES contract"})
			delete(f.charts, p.ID)
			return
		}
		f.send(event{ID: p.ID, Kind: "contractError", Detail: "No upcoming MES contract"})
		return
	}
	f.start(p)
}

func (f *feed) start(p *chart) {
	p.active = true
	if p.CompareTo != 0 {
		end, duration, size := "", "1 W", "1 min"
		if p.Before > 0 {
			end = time.Unix(p.Before, 0).UTC().Format("20060102-15:04:05")
		}
		equity := p.contract.SecType == "STK"
		if (equity || p.Expiry != "") && (p.Interval == "5m" || p.Interval == "15m") {
			duration, size = "15 W", sizes[p.Interval][1]
		}
		f.client.ReqHistoricalData(p.ID*10+snapshot, p.contract, end, duration, size, "TRADES", equity && !p.Extended, 2, false, nil)
		return
	}
	symbol := p.contract.LocalSymbol
	if symbol == "" {
		symbol = p.Symbol
	}
	f.send(event{ID: p.ID, Kind: "contract", Detail: symbol})
	if p.Preload {
		f.requestBars(p, snapshot)
		return
	}
	if !p.QuotesOnly || p.contract.SecType != "STK" {
		p.nextCalendar = time.Now().Add(24 * time.Hour)
		f.sendHours(p)
	}
	if !p.QuotesOnly {
		f.requestBars(p, history)
	}
	f.client.ReqMarketDataType(3) // IBKR prefers live if entitled, otherwise allow explicitly marked delayed quotes.
	f.client.ReqMktData(p.ID*10+quote, p.contract, "", false, false, nil)
}
func (f *feed) requestBars(p *chart, kind int64) {
	size := sizes[p.Interval]
	if p.Days > 0 && p.Days <= 120 {
		size[0] = fmt.Sprintf("%d D", p.Days)
	}
	f.client.ReqHistoricalData(p.ID*10+kind, p.contract, "", size[0], size[1], p.historyType(), false, 2, kind == history, nil)
}

func barOf(bar *ib.Bar, zone *time.Location) (candle, bool) {
	if number(bar.Open) == nil || number(bar.High) == nil || number(bar.Low) == nil || number(bar.Close) == nil {
		return candle{}, false
	}
	// A missing decimal converts to NaN, which would prevent encoding the entire page.
	var volume float64
	if v := decimal(bar.Volume); v != nil {
		volume = max(0, *v)
	}
	var stamp int64
	var err error
	if len(bar.Date) == 8 {
		var day time.Time
		day, err = time.ParseInLocation("20060102", bar.Date, zone)
		stamp = day.Unix()
	} else {
		stamp, err = strconv.ParseInt(bar.Date, 10, 64)
	}
	return candle{stamp, bar.Open, bar.High, bar.Low, bar.Close, volume}, err == nil && stamp > 0
}

func (f *feed) HistoricalData(id int64, b *ib.Bar) {
	f.mu.Lock()
	defer f.mu.Unlock()
	p := f.charts[id/10]
	if p == nil {
		return
	}
	if c, ok := barOf(b, p.zone); ok {
		p.bars = append(p.bars, c)
	}
}
func (f *feed) HistoricalDataEnd(id int64, _, _ string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	p := f.charts[id/10]
	if p == nil {
		return
	}
	kind := "history"
	if id%10 == snapshot {
		kind = "snapshot"
	}
	if p.OlderFor != 0 {
		kind = "older"
	}
	f.send(event{ID: p.ID, Kind: kind, Bars: p.bars})
	p.completed = true
	p.bars = nil
	if p.CompareTo != 0 || p.OlderFor != 0 {
		delete(f.charts, p.ID)
	}
}
func (f *feed) HistoricalDataUpdate(id int64, b *ib.Bar) {
	f.mu.Lock()
	defer f.mu.Unlock()
	p := f.charts[id/10]
	if p == nil || id%10 != history {
		return
	}
	if c, ok := barOf(b, p.zone); ok {
		f.send(event{ID: p.ID, Kind: "bar", Bars: []candle{c}})
	}
}

func (f *feed) MarketDataType(id, kind int64) {
	f.mu.Lock()
	if p := f.charts[id/10]; p != nil && p.feedType != kind {
		p.feedType = kind
		p.book, p.bookSent = [4]float64{}, time.Time{}
	}
	f.mu.Unlock()
	f.send(event{ID: id / 10, Kind: "type", Value: float64(kind)})
}

// An initial bid/ask snapshot can be old. Only a subsequent change on this
// subscription is evidence of activity. Keep fast books off the UI thread.
func (f *feed) bookChange(id, kind int64, value float64) {
	f.mu.Lock()
	defer f.mu.Unlock()
	p := f.charts[id/10]
	if p == nil || id%10 != quote || !p.active || p.feedType != 1 {
		return
	}
	old := p.book[kind]
	p.book[kind] = value
	if old > 0 && value != old && time.Since(p.bookSent) >= 2*time.Second {
		p.bookSent = time.Now()
		f.send(event{ID: p.ID, Kind: "bidAsk"})
	}
}

func (f *feed) TickSize(id, kind int64, size ib.Decimal) {
	if value := decimal(size); (kind == ib.BID_SIZE || kind == ib.ASK_SIZE) && value != nil && *value > 0 {
		f.bookChange(id, kind, *value)
	}
}

func (f *feed) TickPrice(id, kind int64, price float64, _ ib.TickAttrib) {
	if kind == ib.BID || kind == ib.ASK || kind == ib.DELAYED_BID || kind == ib.DELAYED_ASK {
		f.mu.Lock()
		p := f.charts[id/10]
		fx := id%10 == quote && p != nil && p.active && p.Exchange == "IDEALPRO"
		f.mu.Unlock()
		if fx {
			side := "fxBid"
			if kind == ib.ASK || kind == ib.DELAYED_ASK {
				side = "fxAsk"
			}
			// A withdrawn side invalidates the midpoint until a new quote arrives.
			if price <= 0 || number(price) == nil {
				price = 0
			}
			e := event{ID: id / 10, Kind: side, Value: price}
			if kind == ib.DELAYED_BID || kind == ib.DELAYED_ASK {
				e.Detail = "delayed"
			}
			f.send(e)
			return
		}
	}
	if price <= 0 || number(price) == nil {
		return
	}
	var name string
	switch kind {
	case ib.BID, ib.ASK:
		f.bookChange(id, kind, price)
		return
	case ib.LAST:
		name = "last"
	case ib.DELAYED_LAST:
		name = "delayed"
	case ib.CLOSE, ib.DELAYED_CLOSE:
		name = "previous"
	default:
		return
	}
	f.send(event{ID: id / 10, Kind: name, Value: price})
}
func (f *feed) TickString(id, kind int64, value string) {
	if kind != ib.LAST_TIMESTAMP && kind != ib.DELAYED_LAST_TIMESTAMP {
		return
	}
	if stamp, err := strconv.ParseInt(value, 10, 64); err == nil && stamp > 0 {
		f.send(event{ID: id / 10, Kind: "tradeTime", Value: float64(stamp)})
	}
}
func (f *feed) Error(id, _ int64, code int64, message, _ string) {
	// Never forward unfiltered broker messages, account identifiers or session data.
	if code == 1100 || code == 1101 || code == 1300 || code == 326 {
		f.send(event{Kind: "disconnect", Detail: fmt.Sprintf("IBKR %d", code)})
		return
	}
	// The per-position stream has a snapshot fallback.
	if id >= positionBase {
		return
	}
	if id >= portfolioBase || code == 2100 || code == 2101 {
		f.accountError(id, code)
		return
	}
	if id < 0 || id%10 == calendar || code == 2176 || code == 2109 {
		return
	}
	preload := false
	if id%10 == snapshot {
		f.mu.Lock()
		p := f.charts[id/10]
		preload = p != nil && p.Preload
		if p != nil && p.OlderFor != 0 {
			delete(f.charts, p.ID)
			f.mu.Unlock()
			expired := p.Expiry != "" && p.Expiry <= time.Now().AddDate(-2, 0, 0).Format("200601")
			if (code == 162 || code == 165) && strings.Contains(strings.ToLower(message), "returned no data") ||
				expired && (code == 200 || code == 166) {
				f.send(event{ID: p.ID, Kind: "older"})
			} else {
				f.send(event{ID: p.ID, Kind: "olderError", Detail: fmt.Sprintf("IBKR %d", code)})
			}
			return
		}
		f.mu.Unlock()
	}
	if (id%10 == history || preload) && code == 162 {
		reason := strings.ToLower(message)
		if strings.Contains(reason, "not subscribed") || strings.Contains(reason, "no market data permissions") {
			f.send(event{ID: id / 10, Kind: "historyPermission", Detail: "IBKR 162"})
			return
		}
	}
	if id%10 == history && (code == 10167 || code == 10089 || code == 354 || code == 10186 || code == 10168) {
		// A streaming permission failure does not rule out a historical snapshot.
		f.mu.Lock()
		defer f.mu.Unlock()
		if p := f.charts[id/10]; p != nil && p.active {
			p.bars = nil
			f.requestBars(p, snapshot)
		}
		return
	}
	kind := "historyError"
	if id%10 == quote {
		kind = "quoteError"
	} else if id%10 == symbols {
		kind = "symbolError"
	} else if id%10 == lookup {
		kind = "contractError"
	}
	f.send(event{ID: id / 10, Kind: kind, Detail: fmt.Sprintf("IBKR %d", code)})
}

func (f *feed) CurrentTime(_ int64) { f.send(event{Kind: "heartbeat"}) }

func main() {
	// Fail closed if either executable is renamed or packaged in the wrong slot.
	if paperFactory != nil {
		if len(os.Args) != 3 || os.Args[2] != "--paper" {
			return
		}
	} else if len(os.Args) != 2 {
		return
	}
	port, err := strconv.Atoi(os.Args[1])
	if err != nil || port < 1 || port > 65535 {
		return
	}
	serve(port, os.Stdin, os.Stdout, paperFactory)
}

func init() {
	ib.SetLogger(zerolog.Nop())
}

// Only the separately built paper executable registers a factory.
type paperHandler interface {
	ib.EWrapper
	command(query, []byte)
	pulse()
}
type factory func(*feed, int64) paperHandler

var paperFactory factory

func serve(port int, in io.Reader, out io.Writer, makePaper factory) {
	f := &feed{out: out, ready: make(chan struct{}, 1), charts: make(map[int64]*chart)}
	clientID := 10000 + rand.Int64N(990000)
	var paper paperHandler
	var wrapper ib.EWrapper = f
	if makePaper != nil {
		if port == 7496 || port == 4001 {
			return
		}
		paper = makePaper(f, clientID)
		wrapper = paper
	}
	f.client = ib.NewEClient(wrapper)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if f.client.ConnectContext(ctx, "127.0.0.1", port, clientID) != nil {
		return
	}
	defer f.client.Disconnect()
	select {
	case <-f.ready:
	case <-ctx.Done():
		return
	case <-f.client.Ctx().Done():
		return
	}
	f.send(event{Kind: "ready"})
	done := make(chan struct{})
	go func() {
		defer close(done)
		lines := bufio.NewScanner(in)
		for lines.Scan() {
			var q query
			if json.Unmarshal(lines.Bytes(), &q) != nil || q.ID <= 0 {
				continue
			}
			if paper != nil {
				paper.command(q, lines.Bytes())
			} else if q.Paper != "" {
				continue
			} else if q.Portfolio != "" {
				f.portfolioRequest(q)
			} else if q.Search != "" {
				f.client.ReqMatchingSymbols(q.ID*10+symbols, q.Search)
			} else if q.Cancel || q.OlderFor != 0 || q.Symbol != "" && sizes[q.Interval][0] != "" {
				f.subscribe(q)
			}
		}
	}()
	// One read-only round trip per connection, even if every ticker is quiet.
	ticker := time.NewTicker(30 * time.Second)
	defer ticker.Stop()
	updates := time.NewTicker(time.Second)
	defer updates.Stop()
	for {
		select {
		case <-done:
			return
		case <-f.client.Ctx().Done():
			return
		case <-updates.C:
			f.syncPositions()
			f.publishPortfolio()
			if paper != nil {
				paper.pulse()
			}
		case now := <-ticker.C:
			f.client.ReqCurrentTime()
			f.refreshHours(now)
			f.refreshActivity()
		}
	}
}
