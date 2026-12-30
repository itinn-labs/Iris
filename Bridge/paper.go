//go:build paper

package main

import (
	"crypto/rand"
	"encoding/json"
	"fmt"
	"math"
	"regexp"
	"strconv"
	"strings"
	"time"

	ib "github.com/scmhub/ibapi"
)

// Compiled only into iris-ib-paper. This client never reconnects or selects a
// different account. All state below is protected by accounts.mu.
type paperDesk struct {
	*feed
	clientID, next, lookupID int64
	account                  string
	armed, failed            bool
	heartbeat, ping, started time.Time
	review                   *review
	sent                     map[int64]*submitted
}

func init() {
	paperFactory = func(f *feed, id int64) paperHandler {
		return &paperDesk{feed: f, clientID: id, lookupID: 1_300_000_000, sent: map[int64]*submitted{}, started: time.Now()}
	}
}

type ticket struct {
	Symbol, Exchange, Expiry, Side, Type string
	Quantity                             int
	Price, Target, Stop                  float64
	CloseID, OrderID                     int64
	StopID, TargetID                     int64
	OldStop, OldTarget                   float64
	Cancel                               bool
}

type review struct {
	ticket
	id, lookup int64
	expires    time.Time
	token      string
	matches    int
	contract   ib.Contract
	tick       float64
}

type submitted struct {
	contract            ib.Contract
	order               ib.Order
	tick                float64
	active, bracket     bool
	done, protective    bool
	filled              bool
	closeFrom, executed float64
	exitLink            string
}

// OrderStatus and UpdatePortfolio can arrive in either order. A fill does not
// free a closing ticket's quantity until the holding reflects that reduction.
func (o *submitted) reconcile(held float64) {
	if o.done && o.executed > 0 && (held*o.closeFrom <= 0 || math.Abs(held) <= math.Abs(o.closeFrom)-o.executed) {
		o.closeFrom = 0
	}
}

func (d *paperDesk) UpdatePortfolio(c *ib.Contract, qty ib.Decimal, price, value, avg, unrealized, realized float64, account string) {
	d.feed.UpdatePortfolio(c, qty, price, value, avg, unrealized, realized, account)
	d.accounts.mu.Lock()
	defer d.accounts.mu.Unlock()
	for _, o := range d.sent {
		if o.contract.ConID == c.ConID && o.closeFrom != 0 {
			o.reconcile(d.accounts.view.Holdings[c.ConID].Quantity)
		}
	}
}

var paperNumber = regexp.MustCompile(`^DU[0-9]+$`)
var paperSymbol = regexp.MustCompile(`^[A-Z0-9][A-Z0-9. -]{0,19}$`)

func (d *paperDesk) lock(reason string) {
	d.armed = false
	d.review = nil
	d.send(event{Kind: "locked", Detail: reason})
}
func (d *paperDesk) fail(reason string) {
	d.armed, d.failed, d.review = false, true, nil
	d.send(event{Kind: "disconnect", Detail: reason})
}
func (d *paperDesk) ManagedAccounts(names []string) {
	d.accounts.mu.Lock()
	if len(names) > 0 && names[len(names)-1] == "" {
		names = names[:len(names)-1]
	}
	if len(names) != 1 || !paperNumber.MatchString(names[0]) || (d.account != "" && d.account != names[0]) {
		d.fail("Expected one individual DU paper account. Check the paper login and socket port.")
		d.accounts.mu.Unlock()
		return
	}
	d.account = names[0]
	d.accounts.mu.Unlock()
	d.feed.ManagedAccounts(names)
}

func (d *paperDesk) NextValidID(id int64) {
	d.accounts.mu.Lock()
	if id < 0 {
		d.fail("IBKR did not supply a valid paper order ID.")
	} else {
		d.next = max(1, d.next, id)
	}
	d.accounts.mu.Unlock()
	d.feed.NextValidID(id)
}
func (d *paperDesk) CurrentTime(t int64) {
	d.accounts.mu.Lock()
	d.heartbeat = time.Now()
	d.accounts.mu.Unlock()
	d.feed.CurrentTime(t)
}
func (d *paperDesk) pulse() {
	d.accounts.mu.Lock()
	if time.Since(d.started) > 20*time.Second && time.Since(d.heartbeat) > 20*time.Second {
		d.fail("Paper socket stopped responding. Check orders in IBKR before reconnecting.")
	}
	ping := time.Since(d.ping) >= 5*time.Second
	if ping {
		d.ping = time.Now()
	}
	d.accounts.mu.Unlock()
	if ping {
		d.client.ReqCurrentTime()
	}
}

func (d *paperDesk) ready() bool {
	p := &d.accounts
	return !d.failed && d.next > 0 && d.next < portfolioBase-3 && time.Since(d.heartbeat) <= 20*time.Second &&
		paperNumber.MatchString(d.account) && d.account == p.account &&
		len(p.names) == 1 && p.names[0] == d.account && p.view.BalancesAt > 0 && p.view.WorkingAt > 0 && d.client.IsConnected()
}

func (d *paperDesk) reject(id int64, reason string) {
	d.review = nil
	d.send(event{Kind: "rejected", ID: id, Detail: reason})
}

func (d *paperDesk) command(q query, b []byte) {
	if q.Portfolio != "" {
		d.accounts.mu.Lock()
		if d.armed {
			d.lock("Account reloaded. Unlock again to trade.")
		}
		d.accounts.mu.Unlock()
		d.portfolioRequest(q)
		return
	}
	var body struct {
		Account, Token string
		Ticket         ticket
	}
	if json.Unmarshal(b, &body) != nil {
		return
	}
	p := &d.accounts
	p.mu.Lock()
	// Send to the socket outside the mutex. The client can report errors synchronously.
	var action func()
	defer func() {
		p.mu.Unlock()
		if action != nil {
			action()
		}
	}()
	if q.Paper == "lock" {
		d.lock("Paper orders locked.")
		return
	}
	if q.Paper == "discard" {
		d.review = nil
		return
	}
	if !d.ready() {
		d.lock("Paper account is not ready. Check the paper session.")
		return
	}
	if q.Paper == "unlock" {
		if body.Account != d.account {
			d.lock("Paper account number did not match.")
			return
		}
		d.armed = true
		d.review = nil
		d.send(event{Kind: "armed"})
		return
	}
	if !d.armed {
		d.lock("Unlock this paper session first.")
		return
	}
	switch q.Paper {
	case "preview":
		t := body.Ticket
		r := &review{ticket: t, id: q.ID, expires: time.Now().Add(30 * time.Second)}
		d.review = r
		if t.OrderID != 0 {
			o := d.sent[t.OrderID]
			if o == nil || !o.active || o.order.Account != d.account || o.contract.Symbol != t.Symbol ||
				o.order.Action != t.Side || o.order.OrderType != t.Type || o.order.TotalQuantity.Float() != float64(t.Quantity) ||
				(!t.Cancel && (o.bracket || o.protective || t.Type == "MKT")) || t.CloseID != 0 || t.Stop != 0 || t.Target != 0 {
				d.reject(q.ID, "Only this session’s active paper orders can be managed here.")
				return
			}
			r.contract, r.tick, r.matches = o.contract, o.tick, 1
			d.finishReview(r)
			return
		}
		c := t.request()
		if c == nil || t.Cancel {
			d.reject(q.ID, "Unsupported paper contract.")
			return
		}
		d.lookupID++
		r.lookup = d.lookupID
		action = func() { d.client.ReqContractDetails(r.lookup, c) }
	case "confirm":
		r := d.review
		d.review = nil // Consume before any write, even on a failed confirmation.
		if r == nil || r.id != q.ID || r.token == "" || r.token != body.Token || time.Now().After(r.expires) || !d.valid(r) {
			d.reject(q.ID, "Review expired or account state changed. Review again.")
			return
		}
		action = d.submit(r)
	}
}

func (t ticket) request() *ib.Contract {
	if !paperSymbol.MatchString(t.Symbol) || majorPair(t.Symbol) {
		return nil
	}
	c := ib.NewContract()
	c.Symbol, c.Currency, c.SecType, c.Exchange = t.Symbol, "USD", "STK", "SMART"
	if t.Exchange != "" {
		venue, ok := europeanVenues[t.Exchange]
		if !ok {
			return nil
		}
		c.PrimaryExchange, c.Currency = t.Exchange, venue.currency
	} else if t.Symbol == "MES" {
		month, err := time.Parse("200601", t.Expiry)
		if err != nil || month.Month()%3 != 0 {
			return nil
		}
		c.SecType, c.Exchange, c.TradingClass, c.LastTradeDateOrContractMonth = "FUT", "CME", "MES", t.Expiry
		return c
	}
	if t.Expiry != "" {
		return nil
	}
	return c
}
func (d *paperDesk) ContractDetails(id int64, details *ib.ContractDetails) {
	d.accounts.mu.Lock()
	defer d.accounts.mu.Unlock()
	r := d.review
	if r == nil || r.lookup != id || id == 0 {
		return
	}
	r.matches++
	c := details.Contract
	want := r.request()
	if c.ConID <= 0 || c.Symbol != want.Symbol || c.Currency != want.Currency || c.SecType != want.SecType ||
		(want.PrimaryExchange != "" && c.PrimaryExchange != want.PrimaryExchange) {
		return
	}
	if c.SecType == "FUT" && (c.TradingClass != "MES" || c.Multiplier != "5" || c.Exchange != "CME" ||
		len(c.LastTradeDateOrContractMonth) != 8 || !strings.HasPrefix(c.LastTradeDateOrContractMonth, r.Expiry) ||
		c.LastTradeDateOrContractMonth <= time.Now().UTC().Format("20060102")) {
		return
	}
	// Send by verified contract ID and route, never a continuous future.
	c.Exchange = want.Exchange
	r.contract, r.tick = c, details.MinTick
}
func (d *paperDesk) ContractDetailsEnd(id int64) {
	d.accounts.mu.Lock()
	defer d.accounts.mu.Unlock()
	if r := d.review; r != nil && id != 0 && r.lookup == id {
		r.lookup = 0
		d.finishReview(r)
	}
}
func (d *paperDesk) finishReview(r *review) {
	if !d.armed || !d.ready() || r.matches != 1 || r.contract.ConID <= 0 || time.Now().After(r.expires) {
		d.reject(r.id, "Could not verify a unique active contract on this paper session.")
		return
	}
	if !d.valid(r) {
		d.reject(r.id, "Check order size, price increments, bracket direction and any working orders.")
		return
	}
	r.token = rand.Text()
	item := identity(&r.contract)
	d.send(event{Kind: "review", ID: r.id, Token: r.token, Listing: &item})
}

func (d *paperDesk) valid(r *review) bool {
	if r.Type != "EXIT" && (r.StopID != 0 || r.TargetID != 0 || r.OldStop != 0 || r.OldTarget != 0) {
		return false
	}
	if r.OrderID != 0 {
		o := d.sent[r.OrderID]
		if o == nil || !o.active || o.done || o.contract.ConID != r.contract.ConID || o.order.Account != d.account {
			return false
		}
		if r.Cancel {
			return true
		}
	}
	if r.Quantity < 1 || r.Quantity > 1000000 || (r.Side != "BUY" && r.Side != "SELL") || r.tick <= 0 || number(r.tick) == nil {
		return false
	}
	price := func(v float64) bool { return v > 0 && v < 1e9 && math.Abs(v/r.tick-math.Round(v/r.tick)) < 1e-6 }
	switch r.Type {
	case "EXIT":
		// The reviewed chart price is a reference only. There is no entry order.
		if r.CloseID <= 0 || r.OrderID != 0 || r.Price <= 0 || number(r.Price) == nil || (r.Stop == 0 && r.Target == 0) {
			return false
		}
		long := r.Side == "SELL"
		if r.Stop != 0 && (!price(r.Stop) || (long && r.Stop >= r.Price) || (!long && r.Stop <= r.Price)) {
			return false
		}
		if r.Target != 0 && (!price(r.Target) || (long && r.Target <= r.Price) || (!long && r.Target >= r.Price)) {
			return false
		}
		if !d.validExitChange(r) {
			return false
		}
	case "MKT":
		if r.Price != 0 {
			return false
		}
	case "LMT", "STP":
		if !price(r.Price) {
			return false
		}
	default:
		return false
	}
	// Reserve the contract between submission and the first broker callback.
	// An unrelated close or second exit could otherwise reverse the holding.
	for id, o := range d.sent {
		if r.ownsExit(id) {
			continue
		}
		reserved := !o.done || (o.closeFrom != 0 && o.executed > 0)
		if o.contract.ConID == r.contract.ConID && reserved && (o.protective || r.CloseID != 0) {
			return false
		}
	}
	if r.Type != "EXIT" && (r.Target != 0 || r.Stop != 0) {
		if r.Type != "LMT" || !price(r.Stop) || !price(r.Target) || r.CloseID != 0 {
			return false
		}
		if r.Side == "BUY" {
			return r.Stop < r.Price && r.Price < r.Target
		}
		return r.Target < r.Price && r.Price < r.Stop
	}
	if r.CloseID != 0 {
		h, ok := d.accounts.view.Holdings[r.CloseID]
		if !ok || r.CloseID != r.contract.ConID || float64(r.Quantity) > math.Abs(h.Quantity) || (r.Side == "SELL") != (h.Quantity > 0) {
			return false
		}
		if time.Now().Unix()-d.accounts.view.WorkingAt > 45 || (r.Type == "EXIT" && float64(r.Quantity) != math.Abs(h.Quantity)) {
			return false
		}
		for _, rows := range [][]accountOrder{d.accounts.view.Working, d.accounts.open} {
			for _, o := range rows {
				if o.Contract.ContractID == r.CloseID && !terminal(o.Status) && !r.ownsExit(o.PaperID) {
					return false
				}
			}
		}
	}
	return true
}

func (t ticket) ownsExit(id int64) bool {
	return t.Type == "EXIT" && id > 0 && (t.StopID == id || t.TargetID == id)
}

// Match both reviewed legs to acknowledged, unfilled exits from this client.
// Never adopt a similar looking limit or stop from another ticket.
func (d *paperDesk) validExitChange(r *review) bool {
	if r.StopID == 0 && r.TargetID == 0 {
		return r.OldStop == 0 && r.OldTarget == 0
	}
	if (r.Stop == r.OldStop) == (r.Target == r.OldTarget) {
		return false // Exactly one price can change per review.
	}
	v := d.accounts.view
	leg := func(id int64, kind string, old, next float64) bool {
		if id == 0 {
			return old == 0
		}
		s := d.sent[id]
		if id < 0 || old <= 0 || next <= 0 || s == nil || !s.active || s.done || s.executed > 0 || s.exitLink == "" ||
			s.contract.ConID != r.CloseID || s.order.Account != d.account || s.order.Action != r.Side ||
			s.order.OrderType != kind || s.order.TotalQuantity.Float() != float64(r.Quantity) {
			return false
		}
		for _, row := range v.Working {
			if row.PaperID != id || row.Contract.ContractID != r.CloseID || row.ExitLink != s.exitLink ||
				(row.Status != "Submitted" && row.Status != "PreSubmitted") || (row.Filled != nil && *row.Filled != 0) {
				continue
			}
			if kind == "LMT" {
				return row.Limit != nil && *row.Limit == old && s.order.LmtPrice == old
			}
			return row.Stop != nil && *row.Stop == old && s.order.AuxPrice == old
		}
		return false
	}
	if !leg(r.StopID, "STP", r.OldStop, r.Stop) || !leg(r.TargetID, "LMT", r.OldTarget, r.Target) {
		return false
	}
	a, b := d.sent[r.StopID], d.sent[r.TargetID]
	if a == nil || b == nil {
		// Adding the other leg requires a broker-confirmed OCA group.
		return d.sent[max(r.StopID, r.TargetID)].exitLink == "oca"
	}
	return a.exitLink == b.exitLink && a.order.ParentID == b.order.ParentID && a.order.OCAGroup == b.order.OCAGroup
}

func (d *paperDesk) submit(r *review) func() {
	if r.Cancel {
		o := d.sent[r.OrderID]
		o.active = false
		return func() {
			if d.canSend(o.order.Account) {
				d.client.CancelOrder(r.OrderID, ib.NewOrderCancel())
			}
		}
	}
	id := d.next
	qty := ib.StringToDecimal(strconv.Itoa(r.Quantity))
	var orders []*ib.Order
	if r.Type == "EXIT" && (r.StopID != 0 || r.TargetID != 0) {
		// Preserve the original ID, bracket parent and OCA settings. Only
		// the changed leg is sent. Never cancel and replace a working exit.
		change, other := r.StopID, r.TargetID
		if r.Target != r.OldTarget {
			change, other = other, change
		}
		var o *ib.Order
		if change != 0 {
			original := d.sent[change]
			copy := original.order
			o = &copy
			r.contract = original.contract
		} else {
			o = ib.NewOrder()
			o.OrderID, o.Action, o.TotalQuantity = id, r.Side, qty
			o.OCAGroup, o.OCAType = d.sent[other].order.OCAGroup, 2
		}
		o.Transmit = true
		if r.Target != r.OldTarget {
			o.OrderType, o.LmtPrice = "LMT", r.Target
		} else {
			o.OrderType, o.AuxPrice = "STP", r.Stop
		}
		orders = []*ib.Order{o}
	} else if r.Type == "EXIT" {
		// Standalone closing orders for the exact existing holding, never a bracket parent.
		if r.Stop > 0 {
			stop := ib.NewOrder()
			stop.OrderType, stop.AuxPrice = "STP", r.Stop
			orders = append(orders, stop)
		}
		if r.Target > 0 {
			target := ib.NewOrder()
			target.OrderType, target.LmtPrice = "LMT", r.Target
			orders = append(orders, target)
		}
		group := "Iris-" + rand.Text()
		for i, o := range orders {
			o.OrderID, o.Action, o.TotalQuantity = id+int64(i), r.Side, qty
			// Give even a single exit a unique group so its counterpart
			// can be added later without touching the working order.
			o.OCAGroup, o.OCAType = group, 2
			if len(orders) == 2 {
				o.Transmit = i == 1
			}
		}
	} else if r.Target != 0 {
		a, b, c := ib.BracketOrder(id, r.Side, qty, r.Price, r.Target, r.Stop)
		orders = []*ib.Order{a, b, c}
	} else {
		o := ib.NewOrder()
		if r.OrderID != 0 {
			id = r.OrderID
			copy := d.sent[id].order
			o = &copy
		}
		o.OrderID, o.Action, o.OrderType, o.TotalQuantity = id, r.Side, r.Type, qty
		if r.Type == "LMT" {
			o.LmtPrice = r.Price
		}
		if r.Type == "STP" {
			o.AuxPrice = r.Price
		}
		orders = []*ib.Order{o}
	}
	for _, o := range orders {
		o.Account, o.TIF, o.OrderRef = d.account, "DAY", "IrisPaper"
		item := &submitted{contract: r.contract, order: *o, tick: r.tick,
			bracket: len(orders) > 1 || o.ParentID > 0, protective: r.Type == "EXIT"}
		if prior := d.sent[o.OrderID]; prior != nil {
			item.closeFrom, item.executed = prior.closeFrom, prior.executed
		} else if r.CloseID != 0 {
			item.closeFrom = d.accounts.view.Holdings[r.CloseID].Quantity
		}
		d.sent[o.OrderID] = item
		d.next = max(d.next, o.OrderID+1)
	}
	return func() {
		for _, o := range orders {
			if !d.canSend(o.Account) {
				return
			}
			d.client.PlaceOrder(o.OrderID, &r.contract, o)
		}
	}
}

func (d *paperDesk) canSend(account string) bool {
	d.accounts.mu.Lock()
	defer d.accounts.mu.Unlock()
	return d.armed && d.ready() && d.account == account
}

func terminal(status string) bool {
	switch status {
	case "Cancelled", "ApiCancelled", "Filled", "Inactive":
		return true
	}
	return false
}
func (d *paperDesk) OpenOrder(id int64, c *ib.Contract, o *ib.Order, s *ib.OrderState) {
	d.accounts.mu.Lock()
	d.next = max(d.next, id+1)
	var owned int64
	var editable bool
	var exitLink string
	if item := d.sent[id]; item != nil && o.ClientID == d.clientID {
		// A snapshot requested before the terminal status can arrive after it.
		if item.done {
			d.accounts.mu.Unlock()
			return
		}
		item.active, item.exitLink = false, ""
	}
	if item := d.sent[id]; item != nil && o.ClientID == d.clientID && c.ConID == item.contract.ConID && o.Account == d.account &&
		o.OrderRef == item.order.OrderRef && o.Action == item.order.Action && o.OrderType == item.order.OrderType {
		item.active = s.Status == "Submitted" || s.Status == "PreSubmitted"
		if item.active {
			owned = id
			editable = !item.bracket && !item.protective
			sent := item.order
			filled := decimal(o.FilledQuantity)
			if !item.done && item.executed == 0 && (filled == nil || *filled == 0) && !o.OutsideRTH && o.TIF == "DAY" &&
				o.TotalQuantity == sent.TotalQuantity && o.ParentID == sent.ParentID &&
				((o.OrderType == "STP" && o.AuxPrice == sent.AuxPrice) || (o.OrderType == "LMT" && o.LmtPrice == sent.LmtPrice)) {
				if parent := d.sent[o.ParentID]; o.ParentID > 0 && item.bracket && parent != nil && parent.filled {
					exitLink = "bracket"
					item.order.OCAGroup, item.order.OCAType = o.OCAGroup, o.OCAType
				} else if item.protective && o.ParentID == 0 && o.OCAGroup != "" && o.OCAGroup == sent.OCAGroup && o.OCAType == 2 {
					exitLink = "oca"
				}
			}
			item.exitLink = exitLink
		}
	}
	d.accounts.mu.Unlock()
	d.recordOpen(c, o, s, owned, editable, exitLink)
}

func (d *paperDesk) OrderStatus(id int64, status string, filled, remaining ib.Decimal, avg float64, perm, parent int64, last float64, client int64, held string, cap float64) {
	d.accounts.mu.Lock()
	d.next = max(d.next, id+1)
	if o := d.sent[id]; o != nil && client == d.clientID {
		if o.filled || (o.done && !terminal(status)) {
			d.accounts.mu.Unlock()
			return
		}
		o.done = terminal(status)
		o.filled = status == "Filled" && filled.Float() == o.order.TotalQuantity.Float()
		if n := decimal(filled); n != nil && *n > o.executed {
			o.executed = *n
		}
		o.reconcile(d.accounts.view.Holdings[o.contract.ConID].Quantity)
		if terminal(status) || status == "PendingCancel" {
			o.active = false
		}
		d.send(event{Kind: "paperStatus", Detail: fmt.Sprintf("Paper #%d · %s", id, status)})
	}
	d.accounts.mu.Unlock()
	d.feed.OrderStatus(id, status, filled, remaining, avg, perm, parent, last, client, held, cap)
}

func (d *paperDesk) Error(id, stamp, code int64, message, extra string) {
	d.accounts.mu.Lock()
	defer d.accounts.mu.Unlock()
	switch code {
	case 1100, 1101, 1102, 1300, 326, 504, 2100, 2101:
		d.fail(fmt.Sprintf("Paper session interrupted · IBKR %d. Verify orders in IBKR.", code))
		return
	}
	if r := d.review; r != nil && r.lookup == id && id != 0 {
		d.reject(r.id, fmt.Sprintf("Paper contract unavailable · IBKR %d", code))
	} else if code == 321 && strings.Contains(strings.ToLower(message), "read-only") {
		d.lock("Paper API is read only. Check the paper session in IBKR.")
	} else if d.sent[id] != nil || code == 321 || code == 201 {
		d.send(event{Kind: "paperStatus", Detail: fmt.Sprintf("Paper #%d · IBKR %d · Check order status in IBKR.", id, code)})
	} else if id >= portfolioBase && id < positionBase {
		d.accounts.view.Warning = fmt.Sprintf("Some paper account data unavailable · IBKR %d", code)
		d.accounts.dirty = true
	}
}
