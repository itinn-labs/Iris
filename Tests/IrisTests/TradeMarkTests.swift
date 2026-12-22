import Foundation
import Testing
@testable import Iris

@Test func quickTradeMarkersStayDistinctAndLabelsStayInsideChart() {
    let area = CGRect(x: 0, y: 44, width: 440, height: 160)
    let short = HullSimulation.Position(side: .short, entry: 0, price: 6940)
    for x: CGFloat in [1, 200, 425] {
        for dx: CGFloat in [0, 3, 10] {
            for dy: CGFloat in [-10, 0, 3, 40] {
                let trade = HullSimulation.Trade(short, dx == 0 ? 0 : 1, 6950, .stop)
                let mark = TradeMark(trade: trade, entry: CGPoint(x: x, y: 110), exit: CGPoint(x: x + dx, y: 110 + dy))
                #expect(mark.entryPin.x == x && mark.exitPin.x == x + dx)
                #expect(hypot(mark.entryPin.y - mark.exitPin.y, dx) >= 16)
                #expect(mark.distance(to: mark.entry) < 10 && mark.distance(to: mark.exit) < 10)
                let boxes = mark.labels(in: area)
                #expect(area.contains(boxes.entry) && area.contains(boxes.exit))
                #expect(!boxes.entry.intersects(boxes.exit))
                #expect(!boxes.entry.contains(mark.entryPin) && !boxes.exit.contains(mark.exitPin))
                #expect((boxes.entry.midY < boxes.exit.midY) == (dy > 0))
            }
        }
    }
    let stop = HullSimulation.Trade(short, 0, 6950, .stop)
    let mark = TradeMark(trade: stop, entry: CGPoint(x: 220, y: 120), exit: CGPoint(x: 220, y: 95))
    let boxes = mark.labels(in: area) { $0.minX > 220 }
    #expect(boxes.exit.maxX < mark.exit.x)
}

@Test func tradeTimesShowOnlyKnownPrecision() {
    let position = HullSimulation.Position(side: .short, entry: 0, price: 6940)
    let bar = Candle(time: 100, open: 6940, high: 6951, low: 6938, close: 6950, volume: 1)
    let stop = HullSimulation.Trade(position, 0, 6950, .stop)
    #expect(stop.exitTime(on: bar, interval: .five, format: String.init) == "100–400")
    var last = bar
    last.coveredUntil = 9100
    #expect(stop.exitTime(on: last, interval: .fourHours, format: String.init) == "100–9100")
    let close = HullSimulation.Trade(position, 0, 6942, .close)
    #expect(close.exitTime(on: last, interval: .fourHours, format: String.init) == "9100 close")
    let gap = Candle(time: 400, open: 6952, high: 6955, low: 6951, close: 6952, volume: 1)
    #expect(stop.exitTime(on: gap, interval: .five, format: String.init) == "400 open")
}
