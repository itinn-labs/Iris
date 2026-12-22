package main

import (
	"fmt"
	"math"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	ib "github.com/scmhub/ibapi"
)

// The helper only returns masked accounts. Iris selects a one-based slot
// from this session's masked list. Market data never starts account downloads.
const portfolioBase = 1_000_000_000

type portfolioReader struct {
	mu              sync.Mutex
	names           []string
	listed          bool
	account         string
	id              int64
	dirty           bool
	view            accountView
	open, completed []accountOrder
	refreshing      time.Time
	revisions       map[string]string
	fees            map[string]cost
	streams         map[int64]int64 // contract -> unique PnLSingle request
	nextStream      int64
	pendingCancel   []int64
}

type accountView struct {
	Currency    string                `json:"currency"`
	Values      map[string]float64    `json:"values"`
	Cash        map[string]float64    `json:"cash"`
	Holdings    map[int64]holding     `json:"holdings"`
	Working     []accountOrder        `json:"working"`
	Completed   []accountOrder        `json:"completed"`
	Trades      map[string]*execution `json:"trades"`
	BalancesAt  int64                 `json:"balancesAt"`
	WorkingAt   int64                 `json:"workingAt"`
	CompletedAt int64                 `json:"completedAt"`
	TradesAt    int64                 `json:"tradesAt"`
	Warning     string                `json:"warning"`
}

type listing struct {
	ContractID int64  `json:"contractID"`
	Symbol     string `json:"symbol"`
	Local      string `json:"local"`
	Kind       string `json:"kind"`
	Currency   string `json:"currency"`
	Venue      string `json:"venue"`
	Expiry     string `json:"expiry"`
}

type holding struct {
	Contract   listing      `json:"contract"`
	Quantity   float64      `json:"quantity"`
	Stream     *positionPnL `json:"stream,omitempty"`
	Average    *float64     `json:"average"`
	Price      *float64     `json:"price"`
	Value      *float64     `json:"value"`
	Unrealized *float64     `json:"unrealized"`
	Realized   *float64     `json:"realized"`
}

type accountOrder struct {
	Contract listing  `json:"contract"`
	Side     string   `json:"side"`
	Type     string   `json:"type"`
	Status   string   `json:"status"`
	TIF      string   `json:"tif"`
	Quantity *float64 `json:"quantity"`
	Filled   *float64 `json:"filled"`
	Limit    *float64 `json:"limit"`
	Stop     *float64 `json:"stop"`
	Editable bool     `json:"editable,omitempty"`
	ExitLink string   `json:"exitLink,omitempty"`
	PaperID  int64    `json:"paperID,omitempty"`
	permID   int64
}

type cost struct {
	Fee         *float64 `json:"fee"`
	FeeCurrency string   `json:"feeCurrency"`
	Realized    *float64 `json:"realized,omitempty"`
}

type execution struct {
	Contract listing `json:"contract"`
	Time     int64   `json:"time"`
	Reported string  `json:"reported"`
	Side     string  `json:"side"`
	Exchange string  `json:"exchange"`
	Quantity float64 `json:"quantity"`
	Price    float64 `json:"price"`
	cost
}

func number(v float64) *float64 {
	if math.IsNaN(v) || math.IsInf(v, 0) || math.Abs(v) >= ib.UNSET_FLOAT {
		return nil
	}
	return &v
}

func decimal(v ib.Decimal) *float64 {
	if v == ib.UNSET_DECIMAL {
		return nil
	}
	return number(v.Float())
}

func identity(c *ib.Contract) listing {
	venue := c.PrimaryExchange
	if venue == "" {
		venue = c.Exchange
	}
	expiry := c.LastTradeDateOrContractMonth
	if len(expiry) > 6 {
		expiry = expiry[:6]
	}
	return listing{c.ConID, c.Symbol, c.LocalSymbol, c.SecType, c.Currency, venue, expiry}
}

func (f *feed) ManagedAccounts(names []string) {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	names = slices.DeleteFunc(slices.Clone(names), func(n string) bool { return n == "" })
	if !p.listed {
		return
	}
	// Never reinterpret a selected slot if the list changes during a session.
	if p.names != nil && !slices.Equal(names, p.names) {
		f.send(event{Kind: "disconnect", Detail: "Account list changed. Reconnect to IBKR."})
		return
	}
	p.names = names
	e := event{Kind: "accounts"}
	for i, name := range names {
		suffix := ""
		if len(name) > 4 {
			suffix = name[len(name)-4:]
		}
		e.Accounts = append(e.Accounts, fmt.Sprintf("%d · ••••%s", i+1, suffix))
	}
	f.send(e)
}

func (f *feed) portfolioRequest(q query) {
	p := &f.accounts
	p.mu.Lock()
	switch q.Portfolio {
	case "list":
		p.listed = true
		p.mu.Unlock()
		f.client.ReqManagedAccts()
		return
	case "select", "stop":
	default:
		p.mu.Unlock()
		return
	}
	var name string
	if q.Portfolio == "select" {
		if q.Slot < 1 || q.Slot > len(p.names) {
			p.mu.Unlock()
			return
		}
		name = p.names[q.Slot-1]
	} else {
		p.listed = false
		p.names = nil
	}
	old, oldID := p.account, p.id
	for _, id := range p.streams {
		p.pendingCancel = append(p.pendingCancel, id)
	}
	p.streams = make(map[int64]int64)
	p.account, p.id, p.dirty = name, q.ID, false
	p.view = accountView{Values: map[string]float64{}, Cash: map[string]float64{}, Holdings: map[int64]holding{}, Trades: map[string]*execution{}}
	p.revisions, p.fees = map[string]string{}, map[string]cost{}
	p.open, p.completed, p.refreshing = nil, nil, time.Time{}
	p.mu.Unlock()
	if old != "" {
		f.client.ReqAccountUpdates(false, old)
		f.client.CancelPnL(portfolioBase + 2*oldID)
	}
	if name != "" {
		f.client.ReqAccountUpdates(true, name)
		f.client.ReqPnL(portfolioBase+2*q.ID, name, "")
		f.refreshActivity()
	}
}

// These are snapshots. Do not bind manual TWS orders or use client ID zero.
func (f *feed) refreshActivity() {
	p := &f.accounts
	p.mu.Lock()
	if p.account == "" || time.Since(p.refreshing) < 15*time.Second {
		p.mu.Unlock()
		return
	}
	p.refreshing = time.Now()
	p.open, p.completed = nil, nil
	filter := ib.NewExecutionFilter()
	filter.AcctCode = p.account
	id := portfolioBase + 2*p.id + 1
	p.mu.Unlock()
	f.client.ReqAllOpenOrders()
	f.client.ReqCompletedOrders(false)
	f.client.ReqExecutions(id, filter)
}

func (f *feed) publishPortfolio() {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	for id, h := range p.view.Holdings {
		if h.Stream != nil && time.Now().Unix()-h.Stream.At > 10 {
			h.Stream = nil
			p.view.Holdings[id] = h
			p.dirty = true
		}
	}
	if p.dirty && p.account != "" {
		f.send(event{ID: p.id, Kind: "portfolio", Portfolio: &p.view})
		p.dirty = false
	}
}

func (f *feed) accountError(id, code int64) {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.account != "" && (id < portfolioBase || (id-portfolioBase)/2 == p.id) {
		p.view.Warning = fmt.Sprintf("Some account data may be unavailable · IBKR %d", code)
		p.dirty = true
	}
}

func (f *feed) UpdateAccountValue(key, text, currency, account string) {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	if account == "" || account != p.account {
		return
	}
	value, err := strconv.ParseFloat(text, 64)
	if err != nil || number(value) == nil {
		return
	}
	switch key {
	case "NetLiquidation", "TotalCashValue", "AvailableFunds", "BuyingPower", "InitMarginReq", "MaintMarginReq", "ExcessLiquidity":
		p.view.Values[key] = value
		if key == "NetLiquidation" {
			p.view.Currency = currency
		}
	case "CashBalance":
		if currency != "BASE" && currency != "" {
			p.view.Cash[currency] = value
		}
	default:
		return
	}
	if p.view.BalancesAt != 0 {
		p.view.BalancesAt = time.Now().Unix()
	}
	p.dirty = true
}

func (f *feed) AccountDownloadEnd(account string) {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	if account != "" && account == p.account {
		p.view.BalancesAt = time.Now().Unix()
		p.dirty = true
	}
}

func (f *feed) Pnl(id int64, daily, unrealized, realized float64) {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.account == "" || id != portfolioBase+2*p.id {
		return
	}
	for k, v := range map[string]float64{"Daily": daily, "Unrealized": unrealized, "Realized": realized} {
		if number(v) != nil {
			p.view.Values[k] = v
		} else {
			delete(p.view.Values, k)
		}
	}
	p.dirty = true
}

func (f *feed) UpdatePortfolio(c *ib.Contract, qty ib.Decimal, price, value, avg, unrealized, realized float64, account string) {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	if account == "" || account != p.account || qty == ib.UNSET_DECIMAL {
		return
	}
	if qty == ib.ZERO {
		if id := p.streams[c.ConID]; id != 0 {
			p.pendingCancel = append(p.pendingCancel, id)
			delete(p.streams, c.ConID)
		}
		delete(p.view.Holdings, c.ConID)
	} else {
		// IBKR average cost includes the contract multiplier. The chart uses price units.
		average := number(avg)
		if c.SecType == "FUT" || c.SecType == "OPT" || c.SecType == "FOP" {
			m, _ := strconv.ParseFloat(c.Multiplier, 64)
			if m == 0 && c.SecType == "FUT" && c.Symbol == "MES" {
				m = 5
			}
			if average != nil && m > 0 {
				average = number(avg / m)
			} else {
				average = nil
			}
		}
		h := holding{Contract: identity(c), Quantity: qty.Float(), Average: average, Price: number(price), Value: number(value), Unrealized: number(unrealized), Realized: number(realized)}
		if old := p.view.Holdings[c.ConID]; old.Quantity == h.Quantity {
			h.Stream = old.Stream
		}
		p.view.Holdings[c.ConID] = h
	}
	p.dirty = true
}

func orderRow(c *ib.Contract, o *ib.Order, s *ib.OrderState) accountOrder {
	row := accountOrder{Contract: identity(c), Side: o.Action, Type: o.OrderType, Status: s.Status, TIF: o.TIF, Quantity: decimal(o.TotalQuantity), Filled: decimal(o.FilledQuantity), permID: o.PermID}
	if row.Quantity == nil {
		row.Quantity = decimal(s.SubmittedQuantity)
	}
	if o.OrderType == "LMT" || o.OrderType == "STP LMT" {
		row.Limit = number(o.LmtPrice)
	}
	if o.OrderType == "STP" || o.OrderType == "STP LMT" {
		row.Stop = number(o.AuxPrice)
	}
	return row
}

func (f *feed) OpenOrder(_ int64, c *ib.Contract, o *ib.Order, s *ib.OrderState) {
	f.recordOpen(c, o, s, 0, false, "")
}

func (f *feed) recordOpen(c *ib.Contract, o *ib.Order, s *ib.OrderState, paperID int64, editable bool, exitLink string) {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	if o.Account != "" && o.Account == p.account {
		row := orderRow(c, o, s)
		row.PaperID, row.Editable, row.ExitLink = paperID, editable, exitLink
		if paperID != 0 {
			p.open = slices.DeleteFunc(p.open, func(r accountOrder) bool { return r.PaperID == paperID })
		}
		p.open = append(p.open, row)
		if paperID != 0 {
			// Order callbacks also arrive outside the periodic snapshot.
			p.view.Working = slices.DeleteFunc(p.view.Working, func(r accountOrder) bool { return r.PaperID == paperID })
			p.view.Working = append(p.view.Working, row)
			p.dirty = true
		}
	}
}

func (f *feed) OrderStatus(_ int64, status string, filled, _ ib.Decimal, _ float64, permID, _ int64, _ float64, _ int64, _ string, _ float64) {
	if permID == 0 {
		return
	}
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	for _, rows := range [][]accountOrder{p.open, p.view.Working} {
		for i := range rows {
			if rows[i].permID == permID {
				rows[i].Filled, rows[i].Status = decimal(filled), status
				p.dirty = true
			}
		}
	}
}

func (f *feed) OpenOrderEnd() {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	p.view.Working, p.view.WorkingAt, p.dirty = p.open, time.Now().Unix(), true
	p.open = nil
}

func (f *feed) CompletedOrder(c *ib.Contract, o *ib.Order, s *ib.OrderState) {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	if o.Account != "" && o.Account == p.account {
		row := orderRow(c, o, s)
		if s.CompletedStatus != "" {
			row.Status = s.CompletedStatus
		}
		p.completed = append(p.completed, row)
	}
}

func (f *feed) CompletedOrdersEnd() {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	p.view.Completed, p.view.CompletedAt, p.dirty = p.completed, time.Now().Unix(), true
	p.completed = nil
}

func executionTime(raw, connection string) int64 {
	fields := strings.Fields(raw)
	if len(fields) == 1 {
		if t, err := time.Parse("20060102-15:04:05", raw); err == nil {
			return t.Unix()
		}
	}
	if len(fields) < 2 {
		return 0
	}
	zones := fields
	if len(fields) == 2 {
		zones = strings.Fields(connection)
	}
	if len(zones) < 3 {
		return 0
	}
	zone, err := time.LoadLocation(zones[2])
	if err != nil {
		return 0
	}
	t, err := time.ParseInLocation("20060102 15:04:05", fields[0]+" "+fields[1], zone)
	if err != nil {
		return 0
	}
	return t.Unix()
}

// A correction changes the last component of the four-part execution ID.
func executionKey(id string) string {
	if strings.Count(id, ".") == 3 {
		return id[:strings.LastIndexByte(id, '.')]
	}
	return id
}

func (f *feed) ExecDetails(id int64, c *ib.Contract, e *ib.Execution) {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	if e.AcctNumber == "" || e.AcctNumber != p.account || (id >= 0 && id != portfolioBase+2*p.id+1) || e.ExecID == "" || e.Shares == ib.UNSET_DECIMAL || number(e.Price) == nil {
		return
	}
	key := executionKey(e.ExecID)
	if old := p.revisions[key]; old != "" && old > e.ExecID {
		return
	}
	p.revisions[key] = e.ExecID
	var zone string
	if f.client != nil {
		zone = f.client.TWSConnectionTime()
	}
	p.view.Trades[key] = &execution{identity(c), executionTime(e.Time, zone), e.Time, e.Side, e.Exchange, e.Shares.Float(), e.Price, p.fees[e.ExecID]}
	p.dirty = true
}

func (f *feed) ExecDetailsEnd(id int64) {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	if id == portfolioBase+2*p.id+1 {
		p.view.TradesAt, p.dirty = time.Now().Unix(), true
	}
}

func (f *feed) CommissionAndFeesReport(r ib.CommissionAndFeesReport) {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.account == "" {
		return
	}
	v := cost{number(r.CommissionAndFees), r.Currency, number(r.RealizedPNL)}
	p.fees[r.ExecID] = v
	key := executionKey(r.ExecID)
	if p.revisions[key] == r.ExecID && p.view.Trades[key] != nil {
		p.view.Trades[key].cost = v
		p.dirty = true
	}
}

// Keep the slower account snapshot intact as a fallback if the stream goes quiet.
type positionPnL struct {
	At         int64    `json:"at"`
	Daily      *float64 `json:"daily"`
	Unrealized *float64 `json:"unrealized"`
	Realized   *float64 `json:"realized"`
}

const positionBase = 1_500_000_000

// Drain a bounded number per second, including when a large account is switched.
func (f *feed) syncPositions() {
	p := &f.accounts
	p.mu.Lock()
	name := p.account
	n := min(len(p.pendingCancel), 10)
	cancel := p.pendingCancel[:n]
	p.pendingCancel = p.pendingCancel[n:]
	start := map[int64]int64{}
	for con := range p.view.Holdings {
		if len(start)+n >= 10 || name == "" {
			break
		}
		if con <= 0 || p.streams[con] != 0 {
			continue
		}
		p.nextStream++
		id := positionBase + p.nextStream
		p.streams[con] = id
		start[con] = id
	}
	p.mu.Unlock()
	for _, id := range cancel {
		f.client.CancelPnLSingle(id)
	}
	for con, id := range start {
		f.client.ReqPnLSingle(id, name, "", con)
	}
}

func (f *feed) PnlSingle(id int64, qty ib.Decimal, daily, unrealized, realized, _ float64) {
	p := &f.accounts
	p.mu.Lock()
	defer p.mu.Unlock()
	for con, stream := range p.streams {
		if id != stream {
			continue
		}
		h, ok := p.view.Holdings[con]
		if !ok || qty == ib.UNSET_DECIMAL || h.Quantity != qty.Float() {
			return
		}
		h.Stream = &positionPnL{time.Now().Unix(), number(daily), number(unrealized), number(realized)}
		p.view.Holdings[con] = h
		p.dirty = true
		return
	}
}
