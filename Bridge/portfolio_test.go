package main

import (
	"bytes"
	"testing"
	"time"

	ib "github.com/scmhub/ibapi"
)

func TestPortfolioSnapshots(t *testing.T) {
	var out bytes.Buffer
	f := &feed{out: &out}
	p := &f.accounts
	const name = "FIXTURE-1234"
	p.account = name
	p.id = 9
	p.view = accountView{Values: map[string]float64{}, Cash: map[string]float64{}, Holdings: map[int64]holding{}, Trades: map[string]*execution{}}
	p.revisions = map[string]string{}
	p.fees = map[string]cost{}
	c := &ib.Contract{Symbol: "MES", ConID: 123, SecType: "FUT", Currency: "USD", LastTradeDateOrContractMonth: "20270319", Multiplier: "5"}
	f.UpdateAccountValue("NetLiquidation", "123", "EUR", name)
	f.UpdateAccountValue("NetLiquidation", "999", "USD", "OTHER")
	f.UpdateAccountValue("CashBalance", "99", "USD", name)
	f.Pnl(portfolioBase+18, 5, ib.UNSET_FLOAT, 1)
	f.Pnl(portfolioBase+16, 20, 20, 20)
	f.UpdatePortfolio(c, ib.ONE, 7010, 35050, 35000, 50, 0, name)
	f.UpdatePortfolio(c, ib.ZERO, 0, 0, 0, 0, 0, "OTHER")
	v := &p.view
	h := v.Holdings[123]
	if h.Average == nil || *h.Average != 7000 || h.Contract.Expiry != "202703" || v.Values["NetLiquidation"] != 123 || v.Cash["USD"] != 99 || v.Values["Daily"] != 5 || len(v.Values) != 3 {
		t.Fatal(v)
	}
	o := ib.NewOrder()
	o.Account, o.Action, o.TotalQuantity, o.PermID, o.OrderType, o.AuxPrice = name, "SELL", ib.StringToDecimal("3"), 45, "STP", 6990
	state := &ib.OrderState{Status: "Submitted"}
	f.OpenOrder(0, c, o, state)
	f.OrderStatus(0, "Submitted", ib.ONE, ib.ONE, 0, 45, 0, 0, 0, "", 0)
	f.OpenOrderEnd()
	if len(v.Working) != 1 || *v.Working[0].Filled != 1 || *v.Working[0].Stop != 6990 || v.Working[0].Limit != nil {
		t.Fatal(v.Working)
	}
	f.OpenOrderEnd()
	f.CompletedOrder(c, o, &ib.OrderState{CompletedStatus: "Cancelled"})
	f.CompletedOrdersEnd()
	if len(v.Working) != 0 || len(v.Completed) != 1 || v.Completed[0].Status != "Cancelled" {
		t.Fatal(v)
	}
	e := &ib.Execution{ExecID: "AAA.BBB.01.01", AcctNumber: name, Time: "20261221 09:30:01 America/New_York", Shares: ib.ONE, Price: 7000, Side: "BOT"}
	f.ExecDetails(portfolioBase+19, c, e)
	f.ExecDetails(portfolioBase+19, c, e)
	f.CommissionAndFeesReport(ib.CommissionAndFeesReport{ExecID: "AAA.BBB.01.02", CommissionAndFees: 1, Currency: "USD", RealizedPNL: -12.5})
	e.ExecID, e.Price = "AAA.BBB.01.02", 7001
	f.ExecDetails(portfolioBase+19, c, e)
	e.ExecID, e.Price = "AAA.BBB.02.01", 7002
	f.ExecDetails(portfolioBase+19, c, e)
	e.ExecID, e.AcctNumber = "AAA.BBB.03.01", "OTHER"
	f.ExecDetails(portfolioBase+19, c, e)
	tr := v.Trades["AAA.BBB.01"]
	if tr.Realized == nil || *tr.Realized != -12.5 {
		t.Fatal("Missing reported P&L on corrected fill")
	}
	f.CommissionAndFeesReport(ib.CommissionAndFeesReport{ExecID: "AAA.BBB.02.01", RealizedPNL: ib.UNSET_FLOAT})
	if v.Trades["AAA.BBB.02"].Realized != nil {
		t.Fatal("Unset broker P&L must remain unknown")
	}
	if len(v.Trades) != 2 || tr.Price != 7001 || tr.Time != time.Date(2026, 12, 21, 14, 30, 1, 0, time.UTC).Unix() || tr.Fee == nil || *tr.Fee != 1 {
		t.Fatal(v.Trades)
	}
	f.publishPortfolio()
	if bytes.Contains(out.Bytes(), []byte(name)) || !bytes.Contains(out.Bytes(), []byte(`"feeCurrency":"USD"`)) {
		t.Fatal(out.String())
	}
	f.UpdatePortfolio(c, ib.ZERO, 0, 0, 0, 0, 0, name)
	if len(v.Holdings) != 0 {
		t.Fatal(v.Holdings)
	}
	if executionTime("20261221  09:30:01", "20261221 09:01:02 US/Eastern") != tr.Time || executionTime("20261221-14:30:01", "") != tr.Time || executionTime("20261221 09:30:01 Bad/Zone", "") != 0 {
		t.Fatal("incorrect zone")
	}
}

func TestPositionStreamIsolationAndFallback(t *testing.T) {
	var out bytes.Buffer
	f := &feed{out: &out}
	p := &f.accounts
	p.account = "FIXTURE"
	p.view.Holdings = make(map[int64]holding)
	p.streams = map[int64]int64{9: positionBase + 2}
	c := &ib.Contract{ConID: 9, Symbol: "EXM", SecType: "STK"}
	mark := func(quantity ib.Decimal) { f.UpdatePortfolio(c, quantity, 101, 101, 100, 1, 0, "FIXTURE") }
	mark(ib.ONE)
	f.PnlSingle(positionBase+1, ib.ONE, 99, 99, 99, 0)
	f.PnlSingle(positionBase+2, ib.StringToDecimal("2"), 99, 99, 99, 0)
	if p.view.Holdings[9].Stream != nil {
		t.Fatal("old subscription or wrong size")
	}
	f.PnlSingle(positionBase+2, ib.ONE, 2, 2, ib.UNSET_FLOAT, 102)
	mark(ib.ONE)
	h := p.view.Holdings[9]
	if h.Stream == nil || *h.Stream.Unrealized != 2 || h.Stream.Realized != nil {
		t.Fatal(h)
	}
	h.Stream.At -= 11
	f.publishPortfolio()
	if h = p.view.Holdings[9]; h.Stream != nil || *h.Unrealized != 1 {
		t.Fatal("stale P&L")
	}
	mark(ib.ZERO)
	f.PnlSingle(positionBase+2, ib.ONE, 21, 21, 0, 0)
	if len(p.view.Holdings) != 0 || len(p.pendingCancel) != 1 || p.streams[9] != 0 {
		t.Fatal("closed position")
	}
}
