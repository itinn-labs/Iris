//go:build paper

package main

import (
	"fmt"
	ib "github.com/scmhub/ibapi"
	pb "github.com/scmhub/ibapi/protobuf"
	"google.golang.org/protobuf/proto"
	"io"
	"testing"
	"time"
)

func TestPaperRejectsWrongAccounts(t *testing.T) {
	for _, names := range [][]string{{}, {"U123456"}, {"DU"}, {"DU1234", "U5678"}, {"DU1234", "DU5678"}, {"DU1234X"}} {
		d := paperFactory(&feed{out: io.Discard}, 123).(*paperDesk)
		d.ManagedAccounts(names)
		if !d.failed || d.account != "" {
			t.Fatal(names)
		}
	}
	d := paperFactory(&feed{out: io.Discard}, 123).(*paperDesk)
	d.ManagedAccounts([]string{"DU123456", ""})
	d.armed = true
	d.review = &review{}
	d.ManagedAccounts([]string{"DU999999"})
	if !d.failed || d.armed || d.review != nil {
		t.Fatal("account changed without invalidating the review")
	}
}

func TestPaperValidation(t *testing.T) {
	if (ticket{Symbol: "EURUSD"}).request() != nil || (ticket{Symbol: "USDJPY", Exchange: "IDEALPRO"}).request() != nil {
		t.Fatal("Chart-only currency pair accepted as a paper contract")
	}
	d := paperFactory(&feed{out: io.Discard}, 123).(*paperDesk)
	r := review{ticket: ticket{Symbol: "MES", Expiry: "209903", Side: "SELL", Type: "LMT", Price: 6200, Stop: 6210, Target: 6180, Quantity: 1}, tick: 0.25}
	if !d.valid(&r) || r.request().Exchange != "CME" {
		t.Fatal("valid bracket")
	}
	for _, bad := range []float64{0, 6199, 6210.1, -1, ib.UNSET_FLOAT} {
		r.Stop = bad
		if d.valid(&r) {
			t.Fatal("bad stop", bad)
		}
	}
	r.Target, r.Stop, r.CloseID, r.contract.ConID = 0, 0, 45, 45
	d.accounts.view.Holdings = map[int64]holding{45: {Quantity: 2}}
	d.accounts.view.WorkingAt = time.Now().Unix()
	if !d.valid(&r) {
		t.Fatal("partial close")
	}
	r.Quantity = 3
	if d.valid(&r) {
		t.Fatal("would reverse")
	}
	r.Quantity = 2
	d.accounts.view.Working = []accountOrder{{Contract: listing{ContractID: 45}, Status: "Submitted"}}
	if d.valid(&r) {
		t.Fatal("working exit conflict")
	}
	d.armed = true
	d.started = time.Now().Add(-30 * time.Second)
	d.ping = time.Now()
	d.pulse()
	if !d.failed || d.armed {
		t.Fatal("stale session remained unlocked")
	}
}

func TestPaperCloseWaitsForOutstandingOrders(t *testing.T) {
	d := paperFactory(&feed{out: io.Discard}, 100).(*paperDesk)
	d.account, d.next = "DU123456", 1
	d.accounts.view.Holdings = map[int64]holding{9: {Quantity: 2}}
	d.accounts.view.WorkingAt = time.Now().Unix()
	r := review{ticket: ticket{CloseID: 9, Type: "MKT", Side: "SELL", Quantity: 2},
		contract: ib.Contract{ConID: 9}, tick: 0.01}
	if !d.valid(&r) {
		t.Fatal("expected a valid close")
	}
	d.submit(&r) // No socket callback yet, so the portfolio still shows the original quantity.
	if d.valid(&r) {
		t.Fatal("duplicate close before acknowledgement")
	}
	d.sent[1].done = true
	if !d.valid(&r) {
		t.Fatal("cancelled order still reserved the contract")
	}
	d.accounts.view.WorkingAt -= 60
	if d.valid(&r) {
		t.Fatal("accepted a close with a stale working order snapshot")
	}
}

func TestPaperCloseWaitsForPositionAfterFill(t *testing.T) {
	for _, status := range []string{"Filled", "Cancelled"} {
		for _, positionFirst := range []bool{false, true} {
			d := paperFactory(&feed{out: io.Discard}, 100).(*paperDesk)
			d.account, d.accounts.account, d.next = "DU123456", "DU123456", 1
			d.accounts.view.Holdings = map[int64]holding{9: {Quantity: 3}}
			d.accounts.view.WorkingAt = time.Now().Unix()
			r := review{ticket: ticket{CloseID: 9, Type: "MKT", Side: "SELL", Quantity: 2},
				contract: ib.Contract{ConID: 9}, tick: 0.01}
			d.submit(&r)
			filled, left := ib.StringToDecimal("2"), ib.ONE
			if status == "Cancelled" { // One unit filled before cancellation.
				filled, left = left, filled
			}
			update := func(q ib.Decimal) { d.UpdatePortfolio(&r.contract, q, 100, 0, 0, 0, 0, d.account) }
			if positionFirst {
				update(left)
			}
			d.OrderStatus(1, status, filled, ib.ZERO, 100, 101, 0, 100, 100, "", 0)
			if !positionFirst {
				update(ib.StringToDecimal("3")) // Same quantity, only the mark changed.
				if d.valid(&r) {
					t.Fatal("stale quantity allowed a second close", status)
				}
				update(left)
			}
			r.Quantity = int(left.Float())
			if !d.valid(&r) {
				t.Fatal("remaining holding should be closable", status, positionFirst)
			}
		}
	}
}

func TestLatePaperCallbacksCannotReopenFilledOrder(t *testing.T) {
	d := paperFactory(&feed{out: io.Discard}, 100).(*paperDesk)
	d.account, d.accounts.account, d.next = "DU123456", "DU123456", 1
	r := review{ticket: ticket{Symbol: "EXM", Type: "LMT", Side: "BUY", Quantity: 2, Price: 100},
		contract: ib.Contract{ConID: 9, Symbol: "EXM"}, tick: 0.01}
	d.submit(&r)
	order := d.sent[1].order
	order.ClientID, order.PermID = 100, 101
	ack := func() { d.OpenOrder(1, &r.contract, &order, &ib.OrderState{Status: "Submitted"}) }
	ack()
	r.OrderID = 1
	if !d.valid(&r) {
		t.Fatal("acknowledged order should be editable")
	}
	d.OrderStatus(1, "Filled", ib.StringToDecimal("2"), ib.ZERO, 100, 101, 0, 100, 100, "", 0)
	ack()
	d.OrderStatus(1, "Submitted", ib.ZERO, ib.StringToDecimal("2"), 0, 101, 0, 0, 100, "", 0)
	if d.valid(&r) || !d.sent[1].filled || d.accounts.view.Working[0].Status != "Filled" {
		t.Fatal("stale callback reactivated a filled order")
	}
}

func TestPaperSocket(t *testing.T) {
	iris, request, send, expect, _, client := testSocket(t, paperFactory)
	const account = "DU123456"
	fmt.Fprintln(iris, `{"id":1,"portfolio":"list"}`)
	request(ib.REQ_MANAGED_ACCTS, nil)
	send(ib.MANAGED_ACCTS, &pb.ManagedAccounts{AccountsList: proto.String(account + ",")})
	if expect("accounts").Accounts[0] != "1 · ••••3456" {
		t.Fatal("unmasked")
	}
	fmt.Fprintln(iris, `{"id":2,"portfolio":"select","slot":1}`)
	for _, id := range []int64{ib.REQ_ACCT_DATA, ib.REQ_PNL, ib.REQ_ALL_OPEN_ORDERS, ib.REQ_COMPLETED_ORDERS, ib.REQ_EXECUTIONS} {
		request(id, nil)
	}
	send(ib.ACCT_DOWNLOAD_END, &pb.AccountDataEnd{AccountName: proto.String(account)})
	send(ib.OPEN_ORDER_END, &pb.OpenOrdersEnd{})
	expect("portfolio")
	request(ib.REQ_CURRENT_TIME, nil)
	send(ib.CURRENT_TIME, &pb.CurrentTime{CurrentTime: proto.Int64(time.Now().Unix())})
	expect("heartbeat")
	const preview = `{"id":5,"paper":"preview","ticket":{"symbol":"EXM","side":"BUY","type":"LMT","quantity":2,"price":100,"target":110,"stop":92}}`
	fmt.Fprintln(iris, preview)
	expect("locked")
	fmt.Fprintln(iris, `{"id":3,"paper":"unlock","account":"DU999999"}`)
	expect("locked")
	fmt.Fprintln(iris, `{"id":4,"paper":"unlock","account":"DU123456"}`)
	expect("armed")
	lookup := &pb.ContractDataRequest{}
	qualify := func() {
		request(ib.REQ_CONTRACT_DATA, lookup)
		c := lookup.Contract
		c.ConId = proto.Int32(123)
		send(ib.CONTRACT_DATA, &pb.ContractData{ReqId: lookup.ReqId, Contract: c, ContractDetails: &pb.ContractDetails{MinTick: proto.String("0.01")}})
		send(ib.CONTRACT_DATA_END, &pb.ContractDataEnd{ReqId: lookup.ReqId})
	}
	fmt.Fprintln(iris, preview)
	qualify()
	expect("review")
	fmt.Fprintln(iris, `{"id":5,"paper":"confirm","token":"wrong"}`)
	expect("rejected")
	fmt.Fprintln(iris, preview)
	qualify()
	token := expect("review").Token
	if token == "" {
		t.Fatal("missing review")
	}
	confirm := fmt.Sprintf(`{"id":5,"paper":"confirm","token":"%s","ticket":{"quantity":999}}`, token)
	fmt.Fprintln(iris, confirm)
	for i := 1; i <= 3; i++ {
		msg := &pb.PlaceOrderRequest{}
		request(ib.PLACE_ORDER, msg)
		o := msg.Order
		if msg.GetOrderId() != int32(i) || msg.Contract.GetConId() != 123 || o.GetAccount() != account || o.GetTotalQuantity() != "2" || o.GetTransmit() != (i == 3) ||
			o.GetTif() != "DAY" || o.GetOutsideRth() || (i > 1 && (o.GetParentId() != 1 || o.GetAction() != "SELL")) ||
			(i == 1 && (o.GetAction() != "BUY" || o.GetLmtPrice() != 100)) || (i == 2 && o.GetLmtPrice() != 110) || (i == 3 && o.GetAuxPrice() != 92) {
			t.Fatal(msg)
		}
	}
	fmt.Fprintln(iris, confirm)
	expect("rejected")
	fmt.Fprintln(iris, `{"id":8,"paper":"preview","ticket":{"orderID":8888,"cancel":true}}`)
	expect("rejected")
	fmt.Fprintln(iris, `{"id":9,"paper":"preview","ticket":{"symbol":"EXM","side":"SELL","type":"STP","quantity":1,"price":99}}`)
	qualify()
	fmt.Fprintf(iris, `{"id":9,"paper":"confirm","token":"%s"}`+"\n", expect("review").Token)
	msg := &pb.PlaceOrderRequest{}
	request(ib.PLACE_ORDER, msg)
	if msg.GetOrderId() != 4 || msg.Order.GetAuxPrice() != 99 || !msg.Order.GetTransmit() {
		t.Fatal(msg)
	}
	echo := func() {
		msg.Order.ClientId = &client
		msg.Order.OrderId = msg.OrderId
		msg.Order.PermId = proto.Int64(170)
		send(ib.OPEN_ORDER, &pb.OpenOrder{Contract: msg.Contract, Order: msg.Order, OrderId: msg.OrderId, OrderState: &pb.OrderState{Status: proto.String("Submitted")}})
		if got := expect("portfolio").Portfolio.Working; len(got) != 1 || got[0].PaperID != 4 || !got[0].Editable {
			t.Fatal(got)
		}
	}
	echo()
	fmt.Fprintln(iris, `{"id":10,"paper":"preview","ticket":{"symbol":"EXM","side":"SELL","type":"STP","quantity":1,"price":98,"orderID":4}}`)
	fmt.Fprintf(iris, `{"id":10,"paper":"confirm","token":"%s"}`+"\n", expect("review").Token)
	request(ib.PLACE_ORDER, msg)
	if msg.GetOrderId() != 4 || msg.Order.GetAuxPrice() != 98 || msg.Order.GetAccount() != account {
		t.Fatal(msg)
	}
	echo()
	fmt.Fprintln(iris, `{"id":11,"paper":"preview","ticket":{"symbol":"EXM","side":"SELL","type":"STP","quantity":1,"orderID":4,"cancel":true}}`)
	fmt.Fprintf(iris, `{"id":11,"paper":"confirm","token":"%s"}`+"\n", expect("review").Token)
	cancel := &pb.CancelOrderRequest{}
	request(ib.CANCEL_ORDER, cancel)
	if cancel.GetOrderId() != 4 {
		t.Fatal(cancel)
	}
	fmt.Fprintln(iris, `{"id":12,"paper":"preview","ticket":{"symbol":"MES","side":"BUY","type":"MKT","quantity":1,"expiry":"209903"}}`)
	request(ib.REQ_CONTRACT_DATA, lookup)
	c := lookup.Contract
	if c.GetLastTradeDateOrContractMonth() != "209903" || c.GetExchange() != "CME" {
		t.Fatal(c)
	}
	c.ConId = proto.Int32(456)
	c.Multiplier = proto.Float64(5)
	c.LastTradeDateOrContractMonth = proto.String("20990320")
	c.LocalSymbol = proto.String("MESH9")
	send(ib.CONTRACT_DATA, &pb.ContractData{ReqId: lookup.ReqId, Contract: c, ContractDetails: &pb.ContractDetails{MinTick: proto.String("0.25")}})
	send(ib.CONTRACT_DATA_END, &pb.ContractDataEnd{ReqId: lookup.ReqId})
	mes := expect("review")
	if mes.Listing.Expiry != "209903" || mes.Listing.ContractID != 456 {
		t.Fatal(mes.Listing)
	}
	fmt.Fprintf(iris, `{"id":12,"paper":"confirm","token":"%s"}`+"\n", mes.Token)
	request(ib.PLACE_ORDER, msg)
	if msg.GetOrderId() != 5 || msg.Order.GetOrderType() != "MKT" || msg.Contract.GetConId() != 456 || msg.Order.GetAccount() != account {
		t.Fatal(msg)
	}
	fmt.Fprintln(iris, preview)
	qualify()
	token = expect("review").Token
	send(ib.MANAGED_ACCTS, &pb.ManagedAccounts{AccountsList: proto.String("U123456")})
	expect("disconnect")
	fmt.Fprintf(iris, `{"id":5,"paper":"confirm","token":"%s"}`+"\n", token)
	expect("locked")
}

func TestPositionExitChecks(t *testing.T) {
	d := paperFactory(&feed{out: io.Discard}, 100).(*paperDesk)
	v := &d.accounts.view
	v.WorkingAt = time.Now().Unix()
	v.Holdings = map[int64]holding{9: {Quantity: -2}}
	r := review{ticket: ticket{CloseID: 9, Type: "EXIT", Side: "BUY", Quantity: 2, Price: 100, Stop: 105, Target: 90},
		contract: ib.Contract{ConID: 9}, tick: 0.25}
	if !d.valid(&r) {
		t.Fatal("valid short exits")
	}
	for _, mutate := range []func(*review){
		func(x *review) { x.Stop = 99 }, func(x *review) { x.Target = 100 }, func(x *review) { x.Stop = 100.1 },
		func(x *review) { x.CloseID = 0 }, func(x *review) { x.Quantity = 1 }, func(x *review) { x.Side = "SELL" },
		func(x *review) { x.contract.ConID = 10 }, func(x *review) { x.Stop = 0; x.Target = 0 },
	} {
		changed := r
		mutate(&changed)
		if d.valid(&changed) {
			t.Fatal(changed.ticket)
		}
	}
	for _, single := range []string{"LMT", "STP"} {
		x := r
		if single == "LMT" {
			x.Stop = 0
		} else {
			x.Target = 0
		}
		if !d.valid(&x) {
			t.Fatal(single)
		}
		d.submit(&x) // Inspect the prepared orders without invoking the socket closure.
		o := d.sent[d.next-1].order
		if o.Action != "BUY" || !o.Transmit || o.OCAGroup == "" || o.OCAType != 2 || o.OrderType != single || o.TotalQuantity.Float() != 2 {
			t.Fatal(o)
		}
		if d.valid(&r) {
			t.Fatal("unacknowledged protection was duplicated")
		}
		d.sent[d.next-1].done = true
	}
	v.WorkingAt -= 60
	if d.valid(&r) {
		t.Fatal("stale working order snapshot")
	}
	v.WorkingAt = time.Now().Unix()
	d.accounts.open = []accountOrder{{Contract: listing{ContractID: 9}, Status: "Submitted"}}
	if d.valid(&r) {
		t.Fatal("ignored pending order snapshot")
	}
}

func TestPaperExistingPositionSocket(t *testing.T) {
	t.Run("pair", func(t *testing.T) { testExitSocket(t, true) })
	t.Run("add target", func(t *testing.T) { testExitSocket(t, false) })
}

func testExitSocket(t *testing.T, pair bool) {
	iris, request, send, expect, _, client := testSocket(t, paperFactory)
	const account = "DU123456"
	fmt.Fprintln(iris, `{"id":1,"portfolio":"list"}`)
	request(ib.REQ_MANAGED_ACCTS, nil)
	send(ib.MANAGED_ACCTS, &pb.ManagedAccounts{AccountsList: proto.String(account + ",")})
	expect("accounts")
	fmt.Fprintln(iris, `{"id":2,"portfolio":"select","slot":1}`)
	for _, id := range []int64{ib.REQ_ACCT_DATA, ib.REQ_PNL, ib.REQ_ALL_OPEN_ORDERS, ib.REQ_COMPLETED_ORDERS, ib.REQ_EXECUTIONS} {
		request(id, nil)
	}
	send(ib.ACCT_DOWNLOAD_END, &pb.AccountDataEnd{AccountName: proto.String(account)})
	send(ib.OPEN_ORDER_END, &pb.OpenOrdersEnd{})
	expect("portfolio")
	request(ib.REQ_CURRENT_TIME, nil)
	send(ib.CURRENT_TIME, &pb.CurrentTime{CurrentTime: proto.Int64(time.Now().Unix())})
	expect("heartbeat")
	fmt.Fprintln(iris, `{"id":3,"paper":"unlock","account":"DU123456"}`)
	expect("armed")
	c := &pb.Contract{ConId: proto.Int32(123), SecType: proto.String("STK"), Symbol: proto.String("EXM"), Currency: proto.String("USD")}
	update := func(size string) {
		send(ib.PORTFOLIO_VALUE, &pb.PortfolioValue{Contract: c, Position: proto.String(size), AccountName: proto.String(account)})
		expect("portfolio")
	}
	update("2")
	request(ib.REQ_PNL_SINGLE, nil)
	preview := func(fields string) {
		fmt.Fprintf(iris, `{"id":5,"paper":"preview","ticket":{"symbol":"EXM","side":"SELL","type":"EXIT","quantity":2,"closeID":123,"price":100,%s}}`+"\n", fields)
		lookup := &pb.ContractDataRequest{}
		request(ib.REQ_CONTRACT_DATA, lookup)
		send(ib.CONTRACT_DATA, &pb.ContractData{ReqId: lookup.ReqId, Contract: c, ContractDetails: &pb.ContractDetails{MinTick: proto.String("0.01")}})
		send(ib.CONTRACT_DATA_END, &pb.ContractDataEnd{ReqId: lookup.ReqId})
	}
	confirm := func(token string) {
		fmt.Fprintf(iris, `{"id":5,"paper":"confirm","token":"%s"}`+"\n", token)
	}
	initial := `"stop":92`
	if pair {
		initial += `,"target":110`
	}
	echo := func(msg *pb.PlaceOrderRequest) {
		msg.Order.ClientId = &client
		msg.Order.OrderId = msg.OrderId
		msg.Order.PermId = proto.Int64(170 + int64(msg.GetOrderId()))
		send(ib.OPEN_ORDER, &pb.OpenOrder{Contract: msg.Contract, Order: msg.Order, OrderId: msg.OrderId, OrderState: &pb.OrderState{Status: proto.String("Submitted")}})
		got := expect("portfolio").Portfolio.Working
		if len(got) == 0 || got[len(got)-1].ExitLink != "oca" || got[len(got)-1].Editable {
			t.Fatal(got)
		}
	}
	preview(initial)
	token := expect("review").Token
	update("1")
	confirm(token)
	expect("rejected")
	update("2")
	preview(initial)
	token = expect("review").Token
	confirm(token)
	var group string
	for i := 1; i <= 2; i++ {
		msg := &pb.PlaceOrderRequest{}
		request(ib.PLACE_ORDER, msg)
		o := msg.Order
		if i == 1 {
			group = o.GetOcaGroup()
		}
		if group == "" || o.GetOcaGroup() != group || o.GetOcaType() != 2 || o.GetAccount() != account ||
			o.GetParentId() != 0 || msg.Contract.GetConId() != 123 || o.GetTotalQuantity() != "2" || o.GetAction() != "SELL" ||
			o.GetTransmit() != (i == 2 || !pair) || o.GetOutsideRth() || o.GetTif() != "DAY" ||
			(i == 1 && (o.GetOrderType() != "STP" || o.GetAuxPrice() != 92)) ||
			(i == 2 && (o.GetOrderType() != "LMT" || o.GetLmtPrice() != 110)) {
			t.Fatal(msg)
		}
		echo(msg)
		if !pair {
			break
		}
	}
	confirm(token)
	expect("rejected")
	preview(initial)
	expect("rejected")

	if !pair {
		preview(`"stop":92,"oldStop":92,"stopID":1,"target":110`)
		confirm(expect("review").Token)
		msg := &pb.PlaceOrderRequest{}
		request(ib.PLACE_ORDER, msg)
		if msg.GetOrderId() != 2 || msg.Order.GetLmtPrice() != 110 || msg.Order.GetOcaGroup() != group || msg.Order.GetOcaType() != 2 || !msg.Order.GetTransmit() {
			t.Fatal(msg)
		}
		echo(msg)
	}
	const edit = `"stopID":1,"targetID":2,"oldStop":92,"oldTarget":110,"stop":95,"target":110`
	preview(edit)
	token = expect("review").Token
	update("1")
	confirm(token)
	expect("rejected")
	update("2")
	preview(edit)
	token = expect("review").Token
	confirm(token)
	msg := &pb.PlaceOrderRequest{}
	request(ib.PLACE_ORDER, msg)
	if msg.GetOrderId() != 1 || msg.Order.GetAuxPrice() != 95 || msg.Order.GetAction() != "SELL" || !msg.Order.GetTransmit() || msg.Order.GetOcaGroup() != group || msg.Order.GetOcaType() != 2 || msg.Order.GetAccount() != account {
		t.Fatal(msg)
	}
	confirm(token)
	expect("rejected")
	preview(edit)
	expect("rejected") // No acknowledgement of new price yet.
	echo(msg)
	preview(edit)
	expect("rejected") // Stale price.
	preview(`"stopID":1,"targetID":2,"oldStop":95,"oldTarget":110,"stop":95,"target":115`)
	confirm(expect("review").Token)
	request(ib.PLACE_ORDER, msg)
	if msg.GetOrderId() != 2 || msg.Order.GetLmtPrice() != 115 || msg.Order.GetOcaGroup() != group || !msg.Order.GetTransmit() {
		t.Fatal(msg)
	}
}

func TestChartBracketExitOwnership(t *testing.T) {
	d := paperFactory(&feed{out: io.Discard}, 100).(*paperDesk)
	d.account, d.accounts.account, d.next = "DU123456", "DU123456", 1
	v := &d.accounts.view
	v.WorkingAt = time.Now().Unix()
	v.Holdings = map[int64]holding{9: {Quantity: -2}}
	entry := review{ticket: ticket{Symbol: "EXM", Type: "LMT", Side: "SELL", Quantity: 2, Price: 100, Stop: 105, Target: 90},
		contract: ib.Contract{ConID: 9, Symbol: "EXM"}, tick: 0.01}
	d.submit(&entry)
	ack := func(id int64, client int64) {
		order := d.sent[id].order
		order.ClientID, order.PermID = client, 1000+id
		d.OpenOrder(id, &entry.contract, &order, &ib.OrderState{Status: "Submitted"})
	}
	ack(2, 100)
	ack(3, 100)
	if v.Working[0].ExitLink != "" || v.Working[1].ExitLink != "" {
		t.Fatal("unfilled parent")
	}
	d.OrderStatus(1, "Filled", ib.StringToDecimal("2"), ib.StringToDecimal("0"), 100, 1001, 0, 100, 100, "", 0)
	ack(2, 100)
	ack(3, 100)
	change := review{ticket: ticket{CloseID: 9, Symbol: "EXM", Type: "EXIT", Side: "BUY", Quantity: 2, Price: 100, Stop: 104, Target: 90,
		StopID: 3, TargetID: 2, OldStop: 105, OldTarget: 90}, contract: entry.contract, tick: 0.01}
	if !d.valid(&change) {
		t.Fatalf("expected full bracket %v", v.Working)
	}
	for _, mutate := range []func(*review){
		func(r *review) { r.Target = 91 }, func(r *review) { r.StopID = 0 }, func(r *review) { r.OldStop = 104 },
		func(r *review) { r.TargetID = 4 }, func(r *review) { r.Quantity = 1 }, func(r *review) { r.Stop = 0 },
	} {
		bad := change
		mutate(&bad)
		if d.valid(&bad) {
			t.Fatal("accepted invalid update", bad.ticket)
		}
	}
	d.submit(&change)
	moved := d.sent[3].order
	if moved.ParentID != 1 || moved.OrderID != 3 || !moved.Transmit || moved.AuxPrice != 104 || d.sent[2].order.LmtPrice != 90 {
		t.Fatal(moved)
	}
	ack(3, 100)
	change.OldStop, change.Stop = 104, 103
	if !d.valid(&change) {
		t.Fatal("cannot readjust")
	}
	d.OrderStatus(2, "Submitted", ib.StringToDecimal("1"), ib.StringToDecimal("1"), 90, 1002, 1, 90, 100, "", 0)
	if d.valid(&change) {
		t.Fatal("partial fill during review")
	}
}
