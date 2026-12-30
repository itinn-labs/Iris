package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"testing"

	ib "github.com/scmhub/ibapi"
	pb "github.com/scmhub/ibapi/protobuf"
)

func TestExitHistoryUsesMatchingSide(t *testing.T) {
	iris, request, _, expect, _, _ := testSocket(t, nil)
	fmt.Fprintln(iris, `{"id":1,"symbol":"EURUSD","exchange":"IDEALPRO","interval":"5m","quotesOnly":true}`)
	expect("contract")
	request(ib.REQ_CONTRACT_DATA, nil)
	request(ib.REQ_MARKET_DATA_TYPE, nil)
	request(ib.REQ_MKT_DATA, nil)
	fmt.Fprintln(iris, `{"id":2,"olderFor":1,"before":1798000000,"replay":"BID"}`)
	bars := &pb.HistoricalDataRequest{}
	request(ib.REQ_HISTORICAL_DATA, bars)
	if bars.GetWhatToShow() != "BID" || bars.GetBarSizeSetting() != "1 min" || bars.GetUseRTH() {
		t.Fatal(bars)
	}
	fmt.Fprintln(iris, `{"id":3,"olderFor":1,"before":1798000000,"replay":"ASK","ticks":true}`)
	ticks := &pb.HistoricalTicksRequest{}
	request(ib.REQ_HISTORICAL_TICKS, ticks)
	if ticks.GetWhatToShow() != "BID_ASK" || ticks.GetStartDateTime() == "" || ticks.GetEndDateTime() != "" || ticks.GetContract().GetExchange() != "IDEALPRO" {
		t.Fatal(ticks)
	}
	fmt.Fprintln(iris, `{"id":4,"olderFor":1,"before":1798000000,"replay":"TRADES"}`)
	expect("olderError")
}

func TestRecoveryKeepsTickOrderAndDropsCrossedBooks(t *testing.T) {
	var out bytes.Buffer
	p := &chart{query: query{ID: 5, Ticks: true, OlderFor: 1, Before: 100, Replay: "ASK"}}
	f := feed{out: &out, charts: map[int64]*chart{5: p}}
	f.HistoricalTicksBidAsk(53, []ib.HistoricalTickBidAsk{
		{Time: 99, PriceBid: 1, PriceAsk: 2}, {Time: 100, PriceBid: 3, PriceAsk: 2},
		{Time: 101, PriceBid: 1, PriceAsk: 1.10},
	}, false)
	if out.Len() != 0 {
		t.Fatal("premature completion")
	}
	f.HistoricalTicksBidAsk(53, []ib.HistoricalTickBidAsk{{Time: 101, PriceBid: 1, PriceAsk: 1.11}}, true)
	f.HistoricalTicksBidAsk(53, nil, true)
	var e event
	if err := json.Unmarshal(out.Bytes(), &e); err != nil || len(e.Bars) != 2 || e.Bars[0].Open != 1.1 || e.Bars[1].Open != 1.11 || f.charts[5] != nil {
		t.Fatal(e, err)
	}
	if e.Bars[0].Low != 1 || e.Bars[0].High != 1.10 || e.Bars[1].Low != 1 || e.Bars[1].High != 1.11 {
		t.Fatal("lost the spread within the entry second", e)
	}
}

func TestRecoveryUsesReportedTrades(t *testing.T) {
	var out bytes.Buffer
	p := &chart{query: query{ID: 6, Ticks: true, OlderFor: 1, Before: 100, Replay: "TRADES"}}
	f := feed{out: &out, charts: map[int64]*chart{6: p}}
	f.HistoricalTicksLast(63, []ib.HistoricalTickLast{
		{Time: 99, Price: 100}, {Time: 100, Price: ib.UNSET_FLOAT},
		{Time: 100, Price: 105, TickAttribLast: ib.TickAttribLast{Unreported: true}}, {Time: 101, Price: 99.25},
	}, true)
	var e event
	if err := json.Unmarshal(out.Bytes(), &e); err != nil || len(e.Bars) != 1 || e.Bars[0].Open != 99.25 {
		t.Fatal(e, err)
	}
}
