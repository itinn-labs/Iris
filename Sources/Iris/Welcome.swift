import SwiftUI

extension StudioModel {
    // Capture this before creating StudioModel. Even a new model persists its Main tab.
    static func needsWelcome(_ defaults: UserDefaults) -> Bool {
        ["workspaces", "symbol", "interval", "ibkrHost", "port", "chartIndicators", "chartPresets",
         "favoriteSymbols", "usDataProvider", "providerOverrides", "csvImports", "marketDataKeySaved"]
            .allSatisfy { defaults.object(forKey: $0) == nil }
    }

    func prepareFirstChart() {
        var indicators = Indicators()
        indicators.clear()
        indicators.volume = true
        indicators.sessions = true
        store.presets.current = indicators
    }

    private var sampleStocks: [Instrument] {
        ["AAPL", "MSFT", "NVDA", "QQQ"].compactMap { Instrument.find($0) }
    }

    var canExplore: Bool {
        store.connection == .demo && canName("Stocks", renaming: false) && sampleStocks.allSatisfy {
            let source = providers.provider(for: $0)
            return source == .automatic || source == .demo
        }
    }

    func explore() {
        guard canExplore else { return }
        createOverview("Stocks", instruments: sampleStocks)
    }

    func startMarketData() {
        guard providers.hasKey, let qqq = Instrument.find("QQQ") else { return }
        providers.set(.marketData, for: qqq)
        store.select(qqq, .day)
    }
}

struct WelcomeView: View {
    enum Page { case home, market, broker, csv }
    let model: StudioModel
    let firstLaunch: Bool
    let openStudio: () -> Void
    let openSettings: (AppSettings.Page) -> Void
    @State var page = Page.home
    @Environment(\.colorScheme) private var scheme
    private var accent: Color { Color(nsColor: Ink.accent(scheme == .dark)) }

    var body: some View {
        VStack(spacing: 0) {
            banner
            switch page {
            case .home:
                choices
                UsageChoice(usage: model.settings.usage)
                    .toggleStyle(.checkbox)
                    .padding(.horizontal, 28).padding(.bottom, 14)
            case .market:
                Form {
                    TokenSection(providers: model.providers) {
                        model.startMarketData()
                        openStudio()
                    }
                    Section("Your first chart") {
                        Text("Start with a daily QQQ chart. Only QQQ will use this source. Change the US default later in Settings.")
                        Text("Free accounts get historical data. Live midpoints require a verified, eligible plan.")
                            .foregroundStyle(.secondary)
                    }
                }.formStyle(.grouped)
            case .broker:
                Form {
                    Section {
                        BrokerSetup(model: model, store: model.store, onConnect: openStudio)
                    }
                    Section {
                        Link("Download IB Gateway", destination: IBGateway.download)
                        Text("Keep the selected app running. Your sign-in stays with IBKR. Iris never places orders on your live account.")
                            .foregroundStyle(.secondary)
                    }
                }.formStyle(.grouped)
            case .csv: CSVImportView(model: model, onImport: openStudio)
            }
            Divider()
            HStack(spacing: 8) {
                if page != .home {
                    Button { page = .home } label: { Label("Back", systemImage: "chevron.left") }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Image(systemName: model.settings.showPrice ? "menubar.rectangle" : "chart.bar.xaxis")
                        .accessibilityHidden(true)
                    Text(model.settings.showPrice ? "Click the menu-bar price for a quick chart." : "Click Iris in the menu bar for a quick chart.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if page != .home || model.canExplore {
                    Button("Open Studio", action: openStudio).buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 26).frame(height: 52)
        }
        .frame(width: 544, height: 594)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(accent)
        .ignoresSafeArea()
    }

    private var banner: some View {
        HStack(spacing: 13) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 76, height: 76)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(.title, design: .rounded, weight: .bold))
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.leading, 22).padding(.top, 16).frame(height: 135)
        .background(alignment: .trailing) {
            WelcomeChart().frame(width: 164).accessibilityHidden(true)
        }
        .background(LinearGradient(colors: [accent.opacity(0.04), accent.opacity(0.13)],
                                   startPoint: .bottomLeading, endPoint: .topTrailing))
    }

    private var title: String {
        switch page {
        case .home: "Welcome to Iris"
        case .market: "MarketData.app"
        case .broker: "Interactive Brokers"
        case .csv: "Import a CSV"
        }
    }

    private var subtitle: String {
        switch page {
        case .home: "Financial charts for your Mac"
        case .market: "Connect a personal API token"
        case .broker: "Connect a local session"
        case .csv: "Open historical candles from a file"
        }
    }

    private var choices: some View {
        VStack(spacing: 12) {
            let demo = model.canExplore
            WelcomeRow(title: demo ? "Explore Iris" : "Open Iris Studio",
                       detail: demo ? "Try a four-chart Overview with simulated prices." : "Continue in your current workspace.",
                       icon: "square.grid.2x2.fill", featured: true) {
                if demo { model.explore() }
                openStudio()
            }
            .keyboardShortcut(.defaultAction)
            VStack(spacing: 0) {
                WelcomeRow(title: "MarketData.app", detail: "Use a personal token for US stocks and ETFs.",
                           icon: "chart.line.uptrend.xyaxis") {
                    if firstLaunch { page = .market } else { openSettings(.market) }
                }
                Divider().padding(.leading, 60)
                WelcomeRow(title: "Interactive Brokers", detail: "Use IB Gateway or Trader Workstation.",
                           icon: "antenna.radiowaves.left.and.right") { page = .broker }
                Divider().padding(.leading, 60)
                WelcomeRow(title: "Import a CSV", detail: "Chart your own historical data on this Mac.",
                           icon: "doc.badge.plus") {
                    if firstLaunch { page = .csv } else { openSettings(.csv) }
                }
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.quaternary))
        }
        .padding(.horizontal, 26).frame(maxHeight: .infinity)
    }
}

private struct WelcomeRow: View {
    let title: String
    let detail: String
    let icon: String
    var featured = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: icon).font(.title2).foregroundStyle(.tint)
                    .frame(width: 34, height: 34)
                    .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: featured ? "arrow.right" : "chevron.right")
                    .font(.body.weight(.medium)).foregroundStyle(.tint)
            }
            .padding(.horizontal, 14).frame(height: featured ? 74 : 66)
            .background(.tint.opacity(hovered ? 0.13 : (featured ? 0.08 : 0)), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.tint.opacity(featured ? 0.42 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .onHover { hovered = $0 }
    }
}

private struct WelcomeChart: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let dark = scheme == .dark
            let points: [CGFloat] = [32, 45, 59, 52, 44, 60, 74, 65, 81, 92, 83, 74, 89, 107, 101, 114]
            var average = Path()
            var value = points[0]
            average.move(to: CGPoint(x: 0, y: size.height - value))
            for i in 1..<points.count {
                let x = CGFloat(i) * size.width / CGFloat(points.count)
                let from = points[i - 1], to = points[i]
                let color = Color(nsColor: to > from ? Ink.up(dark) : Ink.down(dark))
                let bar = CGRect(x: x - 3, y: size.height - max(from, to), width: 6, height: abs(to - from))
                context.fill(Path(CGRect(x: x - 0.6, y: bar.minY - 5, width: 1.2, height: bar.height + 11)), with: .color(color))
                context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(color))
                value += 0.24 * (to - value)
                average.addLine(to: CGPoint(x: x, y: size.height - value + 9))
            }
            context.stroke(average, with: .color(Color(nsColor: Ink.accent(dark))), lineWidth: 1.6)
        }
        .mask(LinearGradient(colors: [.clear, .white.opacity(0.85)], startPoint: .leading, endPoint: .trailing))
    }
}
