package main

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net"
	"testing"
	"time"

	ib "github.com/scmhub/ibapi"
	pb "github.com/scmhub/ibapi/protobuf"
	"google.golang.org/protobuf/proto"
)

func TestBidAskActivity(t *testing.T) {
	var out bytes.Buffer
	p := &chart{query: query{ID: 7}, active: true, feedType: 1}
	f := feed{out: &out, charts: map[int64]*chart{7: p}}
	const id = 70 + quote
	for _, k := range []int64{ib.BID, ib.ASK} {
		f.TickPrice(id, k, 100, ib.TickAttrib{})
		f.TickPrice(id, k, 100, ib.TickAttrib{})
		f.TickPrice(id, k, -1, ib.TickAttrib{})
	}
	f.TickSize(id, ib.BID_SIZE, ib.ONE)
	f.TickSize(id, ib.ASK_SIZE, ib.ONE)
	f.TickSize(id, ib.ASK_SIZE, ib.ZERO)
	f.TickPrice(id, ib.DELAYED_BID, 99, ib.TickAttrib{})
	f.TickPrice(80+quote, ib.BID, 99, ib.TickAttrib{})
	if out.Len() != 0 {
		t.Fatal("snapshot or invalid tick counted as a change", out.String())
	}
	f.TickSize(id, ib.ASK_SIZE, ib.StringToDecimal("3"))
	f.TickPrice(id, ib.BID, 99, ib.TickAttrib{})
	var e event
	if err := json.Unmarshal(out.Bytes(), &e); err != nil || e.ID != 7 || e.Kind != "bidAsk" || e.Value != 0 {
		t.Fatal("expected one coalesced update", e, err)
	}
	out.Reset()
	p.bookSent = time.Now().Add(-3 * time.Second)
	f.TickPrice(id, ib.ASK, 101, ib.TickAttrib{})
	if err := json.Unmarshal(out.Bytes(), &e); err != nil || e.Kind != "bidAsk" {
		t.Fatal("missing ask change", err)
	}
	f.MarketDataType(id, 2)
	out.Reset()
	f.TickPrice(id, ib.ASK, 102, ib.TickAttrib{})
	f.TickPrice(id, ib.ASK, 103, ib.TickAttrib{})
	f.MarketDataType(id, 1)
	if bytes.Count(out.Bytes(), []byte("\n")) != 1 {
		t.Fatal("frozen book was counted as active", out.String())
	}
	out.Reset()
	f.TickPrice(id, ib.ASK, 104, ib.TickAttrib{})
	f.CurrentTime(123)
	if err := json.Unmarshal(out.Bytes(), &e); err != nil || e.Kind != "heartbeat" {
		t.Fatal("expected only the connection heartbeat", err)
	}
}

func TestHistoryPermissionRequiresSubscriptionError(t *testing.T) {
	for message, kind := range map[string]string{
		"Required market data packages are not subscribed": "historyPermission",
		"No market data permissions for IBIS":              "historyPermission",
		"Historical data request pacing violation":         "historyError",
	} {
		var output bytes.Buffer
		f := feed{out: &output}
		f.Error(70+history, 0, 162, message, "")
		var got event
		if err := json.Unmarshal(output.Bytes(), &got); err != nil || got.ID != 7 || got.Kind != kind || got.Detail != "IBKR 162" {
			t.Fatal(got, err)
		}
	}
}

func TestOlderHistoryErrors(t *testing.T) {
	for message, kind := range map[string]string{
		"HMDS query returned no data": "older",
		"No market data permissions":  "olderError",
		"Pacing violation":            "olderError",
	} {
		var output bytes.Buffer
		f := feed{out: &output, charts: map[int64]*chart{7: {query: query{ID: 7, OlderFor: 1}}}}
		f.Error(70+snapshot, 0, 162, message, "")
		var got event
		if err := json.Unmarshal(output.Bytes(), &got); err != nil || got.Kind != kind || len(f.charts) != 0 {
			t.Fatal(got, err)
		}
	}
	for interval := range sizes {
		if pageDuration[interval] == "" {
			t.Fatal("no backfill for", interval)
		}
	}
}

func TestMissingOldQuarterStopsButRecentErrorsCanRetry(t *testing.T) {
	for expiry, kind := range map[string]string{"201912": "older", "209912": "olderError"} {
		var output bytes.Buffer
		f := feed{out: &output, charts: map[int64]*chart{2: {query: query{ID: 2, OlderFor: 1, Expiry: expiry}}}}
		f.Error(20+snapshot, 0, 200, "No security definition", "")
		var got event
		if err := json.Unmarshal(output.Bytes(), &got); err != nil || got.Kind != kind {
			t.Fatal(got, err)
		}
	}
}

func TestMissingMarketValues(t *testing.T) {
	var out bytes.Buffer
	p := &chart{query: query{ID: 7}, active: true, feedType: 1}
	f := feed{out: &out, charts: map[int64]*chart{7: p}}
	const id = 70 + quote
	f.TickPrice(id, ib.BID, 99, ib.TickAttrib{})
	f.TickSize(id, ib.ASK_SIZE, ib.ONE)
	f.TickSize(id, ib.ASK_SIZE, ib.UNSET_DECIMAL)
	b := &ib.Bar{Date: "20261215", Open: 100, High: 102, Low: 99, Close: 101, Volume: ib.UNSET_DECIMAL}
	if bar, ok := barOf(b, time.UTC); !ok || bar.Volume != 0 {
		t.Error("missing volume should preserve prices with zero volume", bar)
	}
	for _, invalid := range []float64{ib.UNSET_FLOAT, math.Inf(1), math.NaN()} {
		f.TickPrice(id, ib.LAST, invalid, ib.TickAttrib{})
		f.TickPrice(id, ib.BID, invalid, ib.TickAttrib{})
		b.Close = invalid
		if _, ok := barOf(b, time.UTC); ok {
			t.Error("invalid OHLC value accepted", invalid)
		}
	}
	if out.Len() != 0 || p.book[ib.BID] != 99 || p.book[ib.ASK_SIZE] != 1 {
		t.Error("invalid tick caused quote activity", out.String(), p.book)
	}
}

func TestDailyBarUsesExchangeDate(t *testing.T) {
	zone, _ := time.LoadLocation("America/Chicago")
	bar, ok := barOf(&ib.Bar{Date: "20261215"}, zone)
	if !ok || bar.Time != time.Date(2026, 12, 15, 0, 0, 0, 0, zone).Unix() {
		t.Fatal(bar)
	}
	if _, ok = barOf(&ib.Bar{Date: "bad"}, zone); ok {
		t.Fatal("invalid bar accepted")
	}
}

// Exercise the pinned client's actual framed protobuf codec on a local socket.
func testSocket(t *testing.T, mode factory) (net.Conn, func(int64, proto.Message), func(int64, proto.Message), func(string) event, chan struct{}, int32) {
	t.Helper()
	check := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	server, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	check(err)
	t.Cleanup(func() { server.Close() })
	timeout := time.Now().Add(12 * time.Second)
	check(server.SetDeadline(timeout))
	iris, bridge := net.Pipe()
	t.Cleanup(func() { iris.Close() })
	t.Cleanup(func() { bridge.Close() })
	check(iris.SetDeadline(timeout))
	done := make(chan struct{})
	go func() {
		defer close(done)
		serve(server.Addr().(*net.TCPAddr).Port, bridge, bridge, mode)
	}()
	socket, err := server.Accept()
	check(err)
	t.Cleanup(func() { socket.Close() })
	check(socket.SetDeadline(timeout))
	read := func(n int) []byte {
		t.Helper()
		b := make([]byte, n)
		_, err := io.ReadFull(socket, b)
		check(err)
		return b
	}
	order := binary.BigEndian
	frame := func() []byte { t.Helper(); return read(int(order.Uint32(read(4)))) }
	write := func(b []byte) {
		t.Helper()
		_, err := socket.Write(append(order.AppendUint32(nil, uint32(len(b))), b...))
		check(err)
	}
	request := func(expected int64, m proto.Message) {
		t.Helper()
		b := frame()
		// During longer paper reviews a periodic time request can precede
		// the next order message. Keep checking every non-heartbeat frame.
		for mode != nil && expected != ib.REQ_CURRENT_TIME && int64(order.Uint32(b))-ib.PROTOBUF_MSG_ID == ib.REQ_CURRENT_TIME {
			b = frame()
		}
		if got := int64(order.Uint32(b)) - ib.PROTOBUF_MSG_ID; got != expected {
			t.Fatalf("request %d, want %d", got, expected)
		}
		if m != nil {
			check(proto.Unmarshal(b[4:], m))
		}
	}
	send := func(id int64, m proto.Message) {
		t.Helper()
		b, err := proto.Marshal(m)
		check(err)
		write(append(order.AppendUint32(nil, uint32(id+ib.PROTOBUF_MSG_ID)), b...))
	}
	events := json.NewDecoder(iris)
	expect := func(kind string) event {
		t.Helper()
		var e event
		check(events.Decode(&e))
		if e.Kind != kind {
			t.Fatalf("got %+v, want %s", e, kind)
		}
		return e
	}

	if string(read(4)) != "API\x00" || frame()[0] != 'v' {
		t.Fatal("bad handshake")
	}
	write([]byte("225\x0020261215 00:00:00 UTC\x00"))
	start := &pb.StartApiRequest{}
	request(ib.START_API, start)
	send(ib.NEXT_VALID_ID, &pb.NextValidId{OrderId: proto.Int32(1)})
	expect("ready")
	return iris, request, send, expect, done, start.GetClientId()
}

func TestForexChart(t *testing.T) {
	iris, request, _, expect, _, _ := testSocket(t, nil)
	fmt.Fprintln(iris, `{"id":1,"symbol":"EURUSD","interval":"5m"}`)
	expect("contractError")
	fmt.Fprintln(iris, `{"id":2,"symbol":"AAPL","exchange":"IDEALPRO","interval":"5m"}`)
	expect("contractError")
	fmt.Fprintln(iris, `{"id":3,"symbol":"EURUSD","exchange":"IDEALPRO","interval":"5m"}`)
	expect("contract")
	request(ib.REQ_CONTRACT_DATA, nil)
	hist := &pb.HistoricalDataRequest{}
	request(ib.REQ_HISTORICAL_DATA, hist)
	verify := func(c *pb.Contract) {
		t.Helper()
		if c.GetSecType() != "CASH" || c.GetSymbol() != "EUR" || c.GetCurrency() != "USD" || c.GetExchange() != "IDEALPRO" {
			t.Fatal(c)
		}
	}
	verify(hist.Contract)
	if hist.GetWhatToShow() != "MIDPOINT" || !hist.GetKeepUpToDate() || hist.GetUseRTH() {
		t.Fatal(hist)
	}
	request(ib.REQ_MARKET_DATA_TYPE, nil)
	stream := &pb.MarketDataRequest{}
	request(ib.REQ_MKT_DATA, stream)
	verify(stream.Contract)
	fmt.Fprintln(iris, `{"id":4,"olderFor":3,"before":1798000000}`)
	request(ib.REQ_HISTORICAL_DATA, hist)
	verify(hist.Contract)
	if hist.GetWhatToShow() != "MIDPOINT" || hist.GetKeepUpToDate() {
		t.Fatal(hist)
	}
}

func TestForexBook(t *testing.T) {
	var out bytes.Buffer
	p := &chart{query: query{ID: 7, Exchange: "IDEALPRO"}, active: true}
	f := feed{out: &out, charts: map[int64]*chart{7: p}}
	for _, tt := range []struct {
		tick         int64
		price        float64
		kind, detail string
	}{
		{ib.BID, 1.12343, "fxBid", ""},
		{ib.ASK, 1.12345, "fxAsk", ""},
		{ib.BID, -1, "fxBid", ""},
		{ib.DELAYED_ASK, 1.12346, "fxAsk", "delayed"},
	} {
		out.Reset()
		f.TickPrice(70+quote, tt.tick, tt.price, ib.TickAttrib{})
		var got event
		if err := json.Unmarshal(out.Bytes(), &got); err != nil || got.Kind != tt.kind || got.Detail != tt.detail || got.Value != max(0, tt.price) {
			t.Fatal(got, err)
		}
	}
}

func TestAlertRequestsOnlyStreamingQuotes(t *testing.T) {
	iris, request, _, expect, _, _ := testSocket(t, nil)
	fmt.Fprintln(iris, `{"id":7,"symbol":"SPY","interval":"15m","quotesOnly":true}`)
	expect("contract")
	request(ib.REQ_MARKET_DATA_TYPE, nil)
	stream := &pb.MarketDataRequest{}
	request(ib.REQ_MKT_DATA, stream)
	if stream.GetSnapshot() || stream.GetContract().GetSymbol() != "SPY" {
		t.Fatal(stream)
	}
	fmt.Fprintln(iris, `{"id":7,"cancel":true}`)
	request(ib.CANCEL_MKT_DATA, nil)
}

func TestPreloadUsesOnlyHistoryAndCanFillAGap(t *testing.T) {
	iris, request, send, expect, _, _ := testSocket(t, nil)
	fmt.Fprintln(iris, `{"id":1,"symbol":"SPY","interval":"1m","days":2,"preload":true}`)
	expect("contract")
	hist := &pb.HistoricalDataRequest{}
	request(ib.REQ_HISTORICAL_DATA, hist)
	if hist.GetKeepUpToDate() || hist.GetDuration() != "2 D" || hist.GetBarSizeSetting() != "1 min" {
		t.Fatal(hist)
	}
	send(ib.HISTORICAL_DATA_END, &pb.HistoricalDataEnd{ReqId: hist.ReqId})
	expect("snapshot")
	// No request for market data or streaming quotes may precede this page.
	fmt.Fprintln(iris, `{"id":2,"olderFor":1,"before":1798000000,"days":3}`)
	page := &pb.HistoricalDataRequest{}
	request(ib.REQ_HISTORICAL_DATA, page)
	if page.GetKeepUpToDate() || page.GetDuration() != "3 D" || page.GetContract().GetSymbol() != "SPY" {
		t.Fatal(page)
	}
	send(ib.HISTORICAL_DATA_END, &pb.HistoricalDataEnd{ReqId: page.ReqId})
	expect("older")
	fmt.Fprintln(iris, `{"id":1,"cancel":true}`)
	fmt.Fprintln(iris, `{"id":3,"olderFor":1,"before":1798000000}`)
	expect("olderError")
}

func TestChartSocket(t *testing.T) {
	iris, request, send, expect, done, _ := testSocket(t, nil)
	fmt.Fprintln(iris, `{"id":12,"search":"EXAMPLE MOTORS"}`)
	search := &pb.MatchingSymbolsRequest{}
	request(ib.REQ_MATCHING_SYMBOLS, search)
	if search.GetPattern() != "EXAMPLE MOTORS" {
		t.Fatal(search)
	}
	sample := func(symbol, currency, exchange, kind string) *pb.ContractDescription {
		return &pb.ContractDescription{Contract: &pb.Contract{
			Symbol: proto.String(symbol), Description: proto.String("EXAMPLE MOTORS"),
			Currency: proto.String(currency), PrimaryExch: proto.String(exchange), SecType: proto.String(kind),
		}}
	}
	send(ib.SYMBOL_SAMPLES, &pb.SymbolSamples{ReqId: search.ReqId, ContractDescriptions: []*pb.ContractDescription{
		sample("EXM", "EUR", "IBIS", "STK"), sample("EX", "USD", "LSEETF", "STK"),
		sample("BAD", "USD", "IBIS", "STK"), sample("BAD", "EUR", "NYSE", "STK"),
		sample("OLD", "USD", "VALUE", "STK"), sample("X", "USD", "NASDAQ", "IND"),
		sample("EXM", "USD", "NASDAQ", "STK"), sample("EXMY", "USD", "PINK", "STK"),
	}})
	if got := expect("symbols"); got.ID != 12 || len(got.Symbols) != 3 || got.Symbols[0].Exchange != "IBIS" ||
		got.Symbols[1].Symbol != "EXM" || got.Symbols[1].Exchange != "NASDAQ" || got.Symbols[2].Exchange != "PINK" {
		t.Fatal(got)
	}
	fmt.Fprintln(iris, `{"id":1,"symbol":"MES","interval":"5m","expiry":"209909"}`)
	lookup := &pb.ContractDataRequest{}
	request(ib.REQ_CONTRACT_DATA, lookup)
	if lookup.Contract.GetSymbol() != "MES" || lookup.Contract.GetExchange() != "CME" ||
		lookup.Contract.GetIncludeExpired() || lookup.Contract.GetLastTradeDateOrContractMonth() != "209909" {
		t.Fatal(lookup)
	}
	for _, expiry := range []string{"20990615", "20991215", "20000101", "20990915"} {
		c := proto.Clone(lookup.Contract).(*pb.Contract)
		c.LastTradeDateOrContractMonth = proto.String(expiry)
		c.LocalSymbol = proto.String("MES-" + expiry)
		send(ib.CONTRACT_DATA, &pb.ContractData{ReqId: lookup.ReqId, Contract: c, ContractDetails: &pb.ContractDetails{
			TradingHours: proto.String(expiry + ":CLOSED"), TimeZoneId: proto.String("US/Central"),
		}})
	}
	send(ib.CONTRACT_DATA_END, &pb.ContractDataEnd{ReqId: lookup.ReqId})
	if expect("contract").Detail != "MES-20990915" {
		t.Fatal("wrong expiry")
	}
	if e := expect("marketHours"); e.ID != 1 || e.Zone != "US/Central" || e.Detail != "20990915:CLOSED" {
		t.Fatal("wrong calendar", e)
	}
	hist := &pb.HistoricalDataRequest{}
	request(ib.REQ_HISTORICAL_DATA, hist)
	if hist.GetBarSizeSetting() != "5 mins" || !hist.GetKeepUpToDate() || hist.GetFormatDate() != 2 || hist.GetWhatToShow() != "TRADES" {
		t.Fatal(hist)
	}
	request(ib.REQ_MARKET_DATA_TYPE, nil)
	quote := &pb.MarketDataRequest{}
	request(ib.REQ_MKT_DATA, quote)
	if quote.GetSnapshot() || quote.GetReqId() == hist.GetReqId() || quote.GetContract().GetLocalSymbol() != "MES-20990915" {
		t.Fatal(quote)
	}
	bar := &pb.HistoricalDataBar{Date: proto.String("1798000000"), Open: proto.Float64(100), High: proto.Float64(101), Low: proto.Float64(99), Close: proto.Float64(100), Volume: proto.String("43")}
	send(ib.HISTORICAL_DATA, &pb.HistoricalData{ReqId: hist.ReqId, HistoricalDataBars: []*pb.HistoricalDataBar{bar}})
	send(ib.HISTORICAL_DATA_END, &pb.HistoricalDataEnd{ReqId: hist.ReqId})
	if got := expect("history"); got.ID != 1 || len(got.Bars) != 1 || got.Bars[0].Volume != 43 {
		t.Fatal(got)
	}
	fmt.Fprintln(iris, `{"id":21,"olderFor":1,"before":1798000000}`)
	backfill := &pb.HistoricalDataRequest{}
	request(ib.REQ_HISTORICAL_DATA, backfill)
	if backfill.GetKeepUpToDate() || backfill.GetUseRTH() || backfill.GetBarSizeSetting() != "5 mins" ||
		backfill.GetContract().GetLocalSymbol() != "MES-20990915" || backfill.GetDuration() != "2 W" ||
		backfill.GetEndDateTime() != time.Unix(1798000000, 0).UTC().Format("20060102-15:04:05") {
		t.Fatal(backfill)
	}
	send(ib.HISTORICAL_DATA, &pb.HistoricalData{ReqId: backfill.ReqId, HistoricalDataBars: []*pb.HistoricalDataBar{bar}})
	send(ib.HISTORICAL_DATA_END, &pb.HistoricalDataEnd{ReqId: backfill.ReqId})
	if got := expect("older"); got.ID != 21 || len(got.Bars) != 1 {
		t.Fatal(got)
	}
	fmt.Fprintln(iris, `{"id":24,"olderFor":1,"expiry":"202612","before":1798000000}`)
	request(ib.REQ_HISTORICAL_DATA, backfill)
	if !backfill.GetContract().GetIncludeExpired() || backfill.GetContract().GetLastTradeDateOrContractMonth() != "202612" ||
		backfill.GetContract().GetSymbol() != "MES" || backfill.GetContract().GetExchange() != "CME" ||
		backfill.GetKeepUpToDate() || backfill.GetBarSizeSetting() != "5 mins" {
		t.Fatal(backfill)
	}
	send(ib.HISTORICAL_DATA_END, &pb.HistoricalDataEnd{ReqId: backfill.ReqId})
	expect("older")
	fmt.Fprintln(iris, `{"id":25,"olderFor":1,"expiry":"202610","before":1798000000}`)
	expect("olderError")
	fmt.Fprintln(iris, `{"id":4,"symbol":"MES","interval":"1m","compareTo":1,"before":1798000000}`)
	page := &pb.HistoricalDataRequest{}
	request(ib.REQ_HISTORICAL_DATA, page)
	if page.GetKeepUpToDate() || page.GetBarSizeSetting() != "1 min" || page.GetDuration() != "1 W" ||
		page.GetContract().GetLocalSymbol() != "MES-20990915" || page.GetReqId() == hist.GetReqId() ||
		page.GetEndDateTime() != time.Unix(1798000000, 0).UTC().Format("20060102-15:04:05") {
		t.Fatal(page)
	}
	send(ib.HISTORICAL_DATA, &pb.HistoricalData{ReqId: page.ReqId, HistoricalDataBars: []*pb.HistoricalDataBar{bar}})
	send(ib.HISTORICAL_DATA_END, &pb.HistoricalDataEnd{ReqId: page.ReqId})
	if got := expect("snapshot"); got.ID != 4 || len(got.Bars) != 1 {
		t.Fatal(got)
	}
	// Research requests resolve the exact expiry without starting another quote stream.
	fmt.Fprintln(iris, `{"id":6,"symbol":"MES","interval":"15m","compareTo":1,"expiry":"202503","before":1742155200}`)
	request(ib.REQ_CONTRACT_DATA, lookup)
	if !lookup.Contract.GetIncludeExpired() || lookup.Contract.GetLastTradeDateOrContractMonth() != "202503" {
		t.Fatal(lookup)
	}
	for _, expiry := range []string{"20241220", "20250321", "20991215"} {
		c := proto.Clone(lookup.Contract).(*pb.Contract)
		c.LastTradeDateOrContractMonth = proto.String(expiry)
		c.IncludeExpired = proto.Bool(false)
		send(ib.CONTRACT_DATA, &pb.ContractData{ReqId: lookup.ReqId, Contract: c, ContractDetails: &pb.ContractDetails{}})
	}
	send(ib.CONTRACT_DATA_END, &pb.ContractDataEnd{ReqId: lookup.ReqId})
	request(ib.REQ_HISTORICAL_DATA, page)
	if page.GetKeepUpToDate() || page.GetBarSizeSetting() != "15 mins" || page.GetDuration() != "15 W" ||
		page.GetContract().GetLastTradeDateOrContractMonth() != "20250321" || !page.GetContract().GetIncludeExpired() ||
		page.GetEndDateTime() != "20250316-20:00:00" || page.GetWhatToShow() != "TRADES" {
		t.Fatal(page)
	}
	send(ib.HISTORICAL_DATA, &pb.HistoricalData{ReqId: page.ReqId, HistoricalDataBars: []*pb.HistoricalDataBar{bar}})
	send(ib.HISTORICAL_DATA_END, &pb.HistoricalDataEnd{ReqId: page.ReqId})
	if got := expect("snapshot"); got.ID != 6 || len(got.Bars) != 1 {
		t.Fatal(got)
	}
	fmt.Fprintln(iris, `{"id":7,"symbol":"MES","interval":"15m","expiry":"202503","before":1742155200}`)
	expect("historyError")
	fmt.Fprintln(iris, `{"id":8,"symbol":"MES","interval":"15m","compareTo":1,"expiry":"202503","before":1742155200}`)
	request(ib.REQ_CONTRACT_DATA, lookup)
	fmt.Fprintln(iris, `{"id":8,"cancel":true}`)
	// Wait for the next command before sending late contract callbacks.
	fmt.Fprintln(iris, `{"id":9,"symbol":"MES","interval":"15m","compareTo":1,"expiry":"bad"}`)
	expect("historyError")
	send(ib.CONTRACT_DATA_END, &pb.ContractDataEnd{ReqId: lookup.ReqId})
	fmt.Fprintln(iris, `{"id":5,"symbol":"MES","interval":"1m","compareTo":1}`)
	request(ib.REQ_HISTORICAL_DATA, page)
	fmt.Fprintln(iris, `{"id":5,"cancel":true}`)
	request(ib.CANCEL_HISTORICAL_DATA, nil)
	send(ib.HISTORICAL_DATA_END, &pb.HistoricalDataEnd{ReqId: page.ReqId})
	bar.Volume = proto.String("52")
	send(ib.HISTORICAL_DATA_UPDATE, &pb.HistoricalDataUpdate{ReqId: hist.ReqId, HistoricalDataBar: bar})
	if expect("bar").Bars[0].Volume != 52 {
		t.Fatal("volume")
	}
	send(ib.MARKET_DATA_TYPE, &pb.MarketDataType{ReqId: quote.ReqId, MarketDataType: proto.Int32(1)})
	send(ib.TICK_PRICE, &pb.TickPrice{ReqId: quote.ReqId, TickType: proto.Int32(4), Price: proto.Float64(101)})
	send(ib.TICK_STRING, &pb.TickString{ReqId: quote.ReqId, TickType: proto.Int32(45), Value: proto.String("1798000004")})
	if expect("type").Value != 1 || expect("last").Value != 101 || expect("tradeTime").Value != 1798000004 {
		t.Fatal("quote")
	}
	first := hist.GetReqId()
	fmt.Fprintln(iris, `{"id":2,"symbol":"QQQ","interval":"4h"}`)
	if got := expect("contract"); got.Detail != "QQQ" {
		t.Fatal(got)
	}
	request(ib.REQ_CONTRACT_DATA, lookup)
	request(ib.REQ_HISTORICAL_DATA, hist)
	send(ib.CONTRACT_DATA, &pb.ContractData{ReqId: lookup.ReqId, Contract: lookup.Contract, ContractDetails: &pb.ContractDetails{
		TimeZoneId: proto.String("US/Eastern"), TradingHours: proto.String("20270101:CLOSED"),
	}})
	send(ib.CONTRACT_DATA_END, &pb.ContractDataEnd{ReqId: lookup.ReqId})
	if e := expect("marketHours"); e.ID != 2 || e.Zone != "US/Eastern" || e.Detail != "20270101:CLOSED" {
		t.Fatal("stock hours", e)
	}
	if hist.GetContract().GetSymbol() != "QQQ" || hist.GetContract().GetExchange() != "SMART" {
		t.Fatal(hist)
	}
	if hist.GetBarSizeSetting() != "4 hours" || hist.GetDuration() != "4 M" || !hist.GetKeepUpToDate() {
		t.Fatal(hist)
	}
	request(ib.REQ_MARKET_DATA_TYPE, nil)
	request(ib.REQ_MKT_DATA, quote)
	fmt.Fprintln(iris, `{"id":10,"symbol":"QQQ","interval":"15m","compareTo":2,"before":1742155200}`)
	request(ib.REQ_HISTORICAL_DATA, page)
	if !page.GetUseRTH() || page.GetContract().GetSymbol() != "QQQ" || page.GetContract().GetSecType() != "STK" ||
		page.GetContract().GetExchange() != "SMART" || page.GetContract().GetIncludeExpired() ||
		page.GetBarSizeSetting() != "15 mins" || page.GetDuration() != "15 W" || page.GetKeepUpToDate() {
		t.Fatal(page)
	}
	send(ib.HISTORICAL_DATA, &pb.HistoricalData{ReqId: page.ReqId, HistoricalDataBars: []*pb.HistoricalDataBar{bar}})
	send(ib.HISTORICAL_DATA_END, &pb.HistoricalDataEnd{ReqId: page.ReqId})
	if got := expect("snapshot"); got.ID != 10 || len(got.Bars) != 1 {
		t.Fatal(got)
	}
	fmt.Fprintln(iris, `{"id":11,"symbol":"AAPL","interval":"1m","compareTo":2}`)
	expect("historyError")
	fmt.Fprintln(iris, `{"id":12,"symbol":"QQQ","interval":"1m","compareTo":2,"expiry":"202503","before":1742155200}`)
	expect("historyError")
	fmt.Fprintln(iris, `{"id":13,"symbol":"QQQ","interval":"1m","compareTo":2}`)
	request(ib.REQ_HISTORICAL_DATA, page)
	if !page.GetUseRTH() || page.GetBarSizeSetting() != "1 min" || page.GetDuration() != "1 W" {
		t.Fatal(page)
	}
	fmt.Fprintln(iris, `{"id":13,"cancel":true}`)
	request(ib.CANCEL_HISTORICAL_DATA, nil)
	fmt.Fprintln(iris, `{"id":14,"symbol":"QQQ","interval":"15m","compareTo":2,"extended":true}`)
	request(ib.REQ_HISTORICAL_DATA, page)
	if page.GetUseRTH() || page.GetContract().GetSymbol() != "QQQ" || page.GetKeepUpToDate() {
		t.Fatal(page)
	}
	fmt.Fprintln(iris, `{"id":14,"cancel":true}`)
	request(ib.CANCEL_HISTORICAL_DATA, nil)
	send(ib.TICK_PRICE, &pb.TickPrice{ReqId: quote.ReqId, TickType: proto.Int32(68), Price: proto.Float64(55)})
	if expect("delayed").ID != 2 {
		t.Fatal("incorrect subscription")
	}
	send(ib.HISTORICAL_DATA_UPDATE, &pb.HistoricalDataUpdate{ReqId: &first, HistoricalDataBar: bar})
	if expect("bar").ID != 1 {
		t.Fatal("opening the second chart dropped the first one")
	}
	fmt.Fprintln(iris, `{"id":1,"cancel":true}`)
	request(ib.CANCEL_HISTORICAL_DATA, nil)
	request(ib.CANCEL_MKT_DATA, nil)
	send(ib.HISTORICAL_DATA_UPDATE, &pb.HistoricalDataUpdate{ReqId: &first, HistoricalDataBar: bar})
	send(ib.HISTORICAL_DATA_UPDATE, &pb.HistoricalDataUpdate{ReqId: hist.ReqId, HistoricalDataBar: bar})
	if expect("bar").ID != 2 {
		t.Fatal("canceled chart leaked an update")
	}
	fmt.Fprintln(iris, `{"id":3,"symbol":"QQQ","interval":"30m","days":120}`)
	expect("contract")
	request(ib.REQ_CONTRACT_DATA, lookup)
	request(ib.REQ_HISTORICAL_DATA, hist)
	if hist.GetBarSizeSetting() != "30 mins" || hist.GetDuration() != "120 D" || !hist.GetKeepUpToDate() {
		t.Fatal(hist)
	}
	request(ib.REQ_MARKET_DATA_TYPE, nil)
	request(ib.REQ_MKT_DATA, quote)
	fmt.Fprintln(iris, `{"id":15,"symbol":"EXM","exchange":"IBIS","interval":"1D"}`)
	expect("contract")
	request(ib.REQ_CONTRACT_DATA, lookup)
	request(ib.REQ_HISTORICAL_DATA, hist)
	request(ib.REQ_MARKET_DATA_TYPE, nil)
	request(ib.REQ_MKT_DATA, quote)
	for _, c := range []*pb.Contract{hist.Contract, quote.Contract} {
		if c.GetExchange() != "IBIS" || c.GetSymbol() != "EXM" || c.GetCurrency() != "EUR" {
			t.Fatal(c)
		}
	}
	daily := proto.Clone(bar).(*pb.HistoricalDataBar)
	daily.Date = proto.String("20260610")
	send(ib.HISTORICAL_DATA, &pb.HistoricalData{ReqId: hist.ReqId, HistoricalDataBars: []*pb.HistoricalDataBar{daily}})
	send(ib.HISTORICAL_DATA_END, &pb.HistoricalDataEnd{ReqId: hist.ReqId})
	if got := expect("history"); len(got.Bars) != 1 || got.Bars[0].Time != time.Date(2026, 6, 9, 22, 0, 0, 0, time.UTC).Unix() {
		t.Fatal(got)
	}
	fmt.Fprintln(iris, `{"id":16,"symbol":"EXM","exchange":"IBIS","smart":true,"interval":"15m"}`)
	expect("contract")
	request(ib.REQ_CONTRACT_DATA, lookup)
	request(ib.REQ_HISTORICAL_DATA, hist)
	request(ib.REQ_MARKET_DATA_TYPE, nil)
	request(ib.REQ_MKT_DATA, quote)
	for _, c := range []*pb.Contract{hist.Contract, quote.Contract} {
		if c.GetExchange() != "SMART" || c.GetPrimaryExch() != "IBIS" || c.GetCurrency() != "EUR" || c.GetSymbol() != "EXM" {
			t.Fatal(c)
		}
	}
	fmt.Fprintln(iris, `{"id":17,"symbol":"EXM","exchange":"UNKNOWN","interval":"15m"}`)
	expect("contractError")
	fmt.Fprintln(iris, `{"id":26,"olderFor":16,"expiry":"202612","before":1798000000}`)
	expect("olderError")
	fmt.Fprintln(iris, `{"id":22,"olderFor":16,"before":1798000000}`)
	request(ib.REQ_HISTORICAL_DATA, backfill)
	if backfill.GetContract().GetPrimaryExch() != "IBIS" || backfill.GetContract().GetCurrency() != "EUR" ||
		backfill.GetContract().GetExchange() != "SMART" || backfill.GetBarSizeSetting() != "15 mins" {
		t.Fatal(backfill)
	}
	fmt.Fprintln(iris, `{"id":22,"cancel":true}`)
	request(ib.CANCEL_HISTORICAL_DATA, nil)
	fmt.Fprintln(iris, `{"id":23,"olderFor":1,"before":1798000000}`)
	expect("olderError")
	// Only the explicit portfolio request can subscribe. Exercise every
	// outbound request against the read-only list, including unsubscribe.
	for _, verb := range []string{"unlock", "preview", "confirm", "cancel"} {
		fmt.Fprintf(iris, `{"id":29,"paper":"%s","account":"DU123456","token":"fake"}`+"\n", verb)
	}
	fmt.Fprintln(iris, `{"id":30,"portfolio":"list"}`)
	request(ib.REQ_MANAGED_ACCTS, nil)
	send(ib.MANAGED_ACCTS, &pb.ManagedAccounts{AccountsList: proto.String("TEST1234,OTHER5678,")})
	accounts := expect("accounts").Accounts
	if len(accounts) != 2 || accounts[0] != "1 · ••••1234" {
		t.Fatal(accounts)
	}
	fmt.Fprintln(iris, `{"id":31,"portfolio":"select","slot":3}`)
	fmt.Fprintln(iris, `{"id":32,"portfolio":"select","slot":1}`)
	request(ib.REQ_ACCT_DATA, nil)
	request(ib.REQ_PNL, nil)
	request(ib.REQ_ALL_OPEN_ORDERS, nil)
	request(ib.REQ_COMPLETED_ORDERS, nil)
	executions := &pb.ExecutionRequest{}
	request(ib.REQ_EXECUTIONS, executions)
	if executions.GetReqId() != portfolioBase+65 {
		t.Fatal(executions.GetReqId())
	}
	for _, acct := range []string{"TEST1234", "OTHER5678"} {
		send(ib.ACCT_VALUE, &pb.AccountValue{AccountName: &acct, Key: proto.String("NetLiquidation"), Value: proto.String("100.01"), Currency: proto.String("USD")})
	}
	send(ib.ACCT_DOWNLOAD_END, &pb.AccountDataEnd{AccountName: proto.String("TEST1234")})
	send(ib.EXECUTION_DATA_END, &pb.ExecutionDetailsEnd{ReqId: executions.ReqId})
	send(ib.OPEN_ORDER_END, &pb.OpenOrdersEnd{})
	send(ib.COMPLETED_ORDERS_END, &pb.CompletedOrdersEnd{})
	for {
		ev := expect("portfolio")
		v := ev.Portfolio
		if ev.ID != 32 || v.Values["NetLiquidation"] != 100.01 {
			t.Fatal(ev.ID)
		}
		if v.TradesAt*v.WorkingAt != 0 && v.CompletedAt > 0 && v.BalancesAt > 0 {
			break
		}
	}
	c := &pb.Contract{ConId: proto.Int32(123), SecType: proto.String("STK"), Symbol: proto.String("EXM"), Currency: proto.String("USD")}
	update := &pb.PortfolioValue{Contract: c, Position: proto.String("2"), AccountName: proto.String("TEST1234"), UnrealizedPNL: proto.Float64(10)}
	send(ib.PORTFOLIO_VALUE, update)
	single := &pb.PnLSingleRequest{}
	request(ib.REQ_PNL_SINGLE, single)
	if single.GetAccount() != "TEST1234" || single.GetConId() != 123 {
		t.Fatal(single)
	}
	expect("portfolio")
	send(ib.PNL_SINGLE, &pb.PnLSingle{ReqId: single.ReqId, Position: proto.String("2"), DailyPnL: proto.Float64(5), UnrealizedPnL: proto.Float64(23)})
	h := expect("portfolio").Portfolio.Holdings[123]
	if h.Stream == nil || *h.Stream.Unrealized != 23 || *h.Stream.Daily != 5 || *h.Unrealized != 10 {
		t.Fatal(h)
	}
	update.Position = proto.String("0")
	send(ib.PORTFOLIO_VALUE, update)
	ended := &pb.CancelPnLSingle{}
	request(ib.CANCEL_PNL_SINGLE, ended)
	if ended.GetReqId() != single.GetReqId() || len(expect("portfolio").Portfolio.Holdings) != 0 {
		t.Fatal(ended)
	}
	fmt.Fprintln(iris, `{"id":33,"portfolio":"stop"}`)
	request(ib.REQ_ACCT_DATA, nil)
	request(ib.CANCEL_PNL, nil)
	iris.Close()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("helper stayed open after Iris exited")
	}
}

func TestOptionalCalendarFailureAndCancellation(t *testing.T) {
	var output bytes.Buffer
	f := feed{out: &output, charts: make(map[int64]*chart)}
	f.Error(70+calendar, 0, 200, "No calendar", "")
	f.ContractDetails(70+calendar, &ib.ContractDetails{TradingHours: "20270101:CLOSED", TimeZoneID: "US/Eastern"})
	f.ContractDetailsEnd(70 + calendar)
	if output.Len() != 0 {
		t.Fatal("optional hours affected data", output.String())
	}
}
