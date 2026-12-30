package main

import (
	"fmt"
	"time"

	ib "github.com/scmhub/ibapi"
)

// Reuse the exact contract of the live practice subscription. The chart's
// interval and Forex midpoint are unsuitable for testing protective exits.
func (f *feed) exitHistory(p *chart) {
	fx := p.contract.SecType == "CASH"
	valid := (!fx && p.Replay == "TRADES") || (fx && (p.Replay == "BID" || p.Replay == "ASK" || p.Replay == "MIDPOINT"))
	if !valid || p.Expiry != "" || p.Before <= 0 {
		f.send(event{ID: p.ID, Kind: "olderError", Detail: "Invalid exit history request"})
		return
	}
	f.charts[p.ID] = p
	stamp := time.Unix(p.Before, 0).UTC().Format("20060102-15:04:05")
	if p.Ticks {
		kind := "TRADES"
		if fx {
			kind = "BID_ASK"
		}
		f.client.ReqHistoricalTicks(p.ID*10+snapshot, p.contract, stamp, "", 1000, kind, false, true, nil)
		return
	}
	duration := fmt.Sprintf("%d D", min(7, max(1, p.Days)))
	f.client.ReqHistoricalData(p.ID*10+snapshot, p.contract, stamp, duration, "1 min", p.Replay, false, 2, false, nil)
}

// Preserve exchange order, including multiple prints within one second.
func (f *feed) historicalPrices(id int64, done bool, appendPrices func(*chart)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	p := f.charts[id/10]
	if p == nil || !p.Ticks || id%10 != snapshot {
		return
	}
	appendPrices(p)
	if done {
		f.send(event{ID: p.ID, Kind: "older", Bars: p.bars})
		delete(f.charts, p.ID)
	}
}

func (p *chart) appendPrice(stamp int64, price float64) {
	if stamp >= p.Before && price > 0 && number(price) != nil {
		p.bars = append(p.bars, candle{stamp, price, price, price, price, 0})
	}
}

func (f *feed) HistoricalTicksLast(id int64, ticks []ib.HistoricalTickLast, done bool) {
	f.historicalPrices(id, done, func(p *chart) {
		if p.Replay != "TRADES" {
			return
		}
		for _, v := range ticks {
			if !v.TickAttribLast.Unreported {
				p.appendPrice(v.Time, v.Price)
			}
		}
	})
}

func (f *feed) HistoricalTicksBidAsk(id int64, ticks []ib.HistoricalTickBidAsk, done bool) {
	f.historicalPrices(id, done, func(p *chart) {
		for _, v := range ticks {
			if v.PriceBid <= 0 || v.PriceAsk < v.PriceBid || number(v.PriceBid) == nil || number(v.PriceAsk) == nil {
				continue
			}
			// A historical FX tick is one book snapshot. Keep both sides in
			// the price range so an entry and its exit can share a second.
			var price float64
			switch p.Replay {
			case "BID":
				price = v.PriceBid
			case "ASK":
				price = v.PriceAsk
			case "MIDPOINT":
				p.appendPrice(v.Time, (v.PriceBid+v.PriceAsk)/2)
				continue
			default:
				continue
			}
			if v.Time >= p.Before {
				p.bars = append(p.bars, candle{v.Time, price, v.PriceAsk, v.PriceBid, price, 0})
			}
		}
	})
}
