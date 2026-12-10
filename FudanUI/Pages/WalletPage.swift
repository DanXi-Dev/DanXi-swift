import Charts
import FudanKit
import SwiftUI
import ViewUtils
#if os(iOS)
import UIKit
#endif

struct WalletPage: View {
    @State private var refreshID = UUID()
#if os(iOS)
    @State private var previousBrightness: CGFloat?
#endif

    var body: some View {
        AsyncContentView {
            return try await WalletStore.shared.getCachedContent()
        } refreshAction: {
            let content = try await WalletStore.shared.getRefreshedContent()
            refreshID = UUID()
            return content
        } content: { content in
            WalletPageContent(content: content, refreshID: refreshID)
        }
        .navigationTitle(String(localized: "ECard", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.colorScheme, .light)
#if os(iOS)
        .onAppear {
            guard UIDevice.current.userInterfaceIdiom == .phone, previousBrightness == nil else { return }
            previousBrightness = UIScreen.main.brightness
            UIScreen.main.brightness = 1
        }
        .onDisappear {
            guard UIDevice.current.userInterfaceIdiom == .phone, let previousBrightness else { return }
            UIScreen.main.brightness = previousBrightness
            self.previousBrightness = nil
        }
#endif
    }
}

private enum WalletPeriod: CaseIterable {
    case month, day, all
}

private struct HistoryFilter: Hashable {
    let dates: ClosedRange<Date>?
    let direction: WalletDirection
    let refreshID: UUID
}

private struct WalletPageContent: View {
    let content: WalletContent
    let refreshID: UUID
    private let calendar = WalletAPI.calendar

    @State private var period = WalletPeriod.all
    @State private var direction = WalletDirection.all
    @State private var date = Date.now
    @State private var month = Date.now
    @State private var restrictDates = false
    @State private var start = WalletAPI.calendar.dateInterval(of: .month, for: .now)!.start
    @State private var end = Date.now
    @State private var selected: FudanKit.Transaction?

    private var dates: ClosedRange<Date>? {
        switch period {
        case .all:
            return restrictDates ? calendar.startOfDay(for: start)...calendar.startOfDay(for: end) : nil
        case .day:
            let day = calendar.startOfDay(for: date)
            return day...day
        case .month:
            let interval = calendar.dateInterval(of: .month, for: month)!
            return interval.start...calendar.date(byAdding: .day, value: -1, to: interval.end)!
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker(String(localized: "Transaction period", bundle: .module), selection: $period) {
                Text("Monthly", bundle: .module).tag(WalletPeriod.month)
                Text("Daily", bundle: .module).tag(WalletPeriod.day)
                Text("All", bundle: .module).tag(WalletPeriod.all)
            }
            #if !os(watchOS)
            .pickerStyle(.segmented)
            #endif
            .padding(.horizontal)
            .padding(.vertical, 8)

            List {
                Section {
                    LabeledContent {
                        Text(verbatim: "¥ \(content.balance)")
                    } label: {
                        Text("ECard Balance", bundle: .module)
                    }
                }
                filters
                if period == .month {
                    MonthlySummary(month: month, direction: direction)
                        .id(HistoryFilter(dates: dates, direction: direction, refreshID: refreshID))
                }
                if period == .day, direction != .income, #available(iOS 17, *) {
                    let values = content.logs.map { DateValueChartData(date: $0.date, value: $0.amount) }
                    let recent = Array(DateValueChartData.formattedData(values).prefix(7))
                    if !recent.isEmpty { WalletPageChart(data: recent) }
                }
                let filter = HistoryFilter(dates: dates, direction: direction, refreshID: refreshID)
                WalletHistory(filter: filter,
                              initial: dates == nil && direction == .all ? content.transactions : [],
                              selected: $selected)
                    .id(filter)
            }
        }
        .environment(\.timeZone, calendar.timeZone)
        .sheet(item: $selected) { transaction in
            WalletDetailSheet(transaction: transaction)
                .environment(\.timeZone, calendar.timeZone)
        }
    }

    private var filters: some View {
        Section {
            switch period {
            case .month:
                LabeledContent {
                    HStack(spacing: 8) {
                        monthButton(-1)
                        Text(month, format: .dateTime.year().month(.wide))
                            .monospacedDigit()
                        monthButton(1)
                            .disabled(calendar.isDate(month, equalTo: .now, toGranularity: .month))
                    }
                } label: {
                    Text("Month", bundle: .module)
                }
            case .day:
                DatePicker(selection: $date, in: ...Date.now, displayedComponents: .date) {
                    Text("Date", bundle: .module)
                }
            case .all:
                Toggle(isOn: $restrictDates) { Text("Date range", bundle: .module) }
                if restrictDates {
                    DatePicker(selection: $start, in: ...end, displayedComponents: .date) {
                        Text("Start date", bundle: .module)
                    }
                    DatePicker(selection: $end, in: start...max(start, .now), displayedComponents: .date) {
                        Text("End date", bundle: .module)
                    }
                }
            }

            Picker(selection: $direction) {
                Text("All", bundle: .module).tag(WalletDirection.all)
                Text("Income", bundle: .module).tag(WalletDirection.income)
                Text("Expenses", bundle: .module).tag(WalletDirection.expense)
            } label: {
                Text("Cash flow", bundle: .module)
            }
        } header: {
            Text("Filters", bundle: .module)
        }
    }

    private func monthButton(_ offset: Int) -> some View {
        Button {
            let first = calendar.dateInterval(of: .month, for: month)!.start
            month = calendar.date(byAdding: .month, value: offset, to: first)!
        } label: {
            Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                .frame(minWidth: 28, minHeight: 36)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(offset < 0 ? String(localized: "Previous month", bundle: .module)
                                       : String(localized: "Next month", bundle: .module))
    }
}

private struct MonthlySummary: View {
    let month: Date
    let direction: WalletDirection

    var body: some View {
        Section {
            AsyncContentView(style: .widget) {
                try await WalletAPI.getMonthlySpending(for: month, direction: direction)
            } content: { summary in
                HStack(alignment: .firstTextBaseline) {
                    Text(summary.total, format: .currency(code: "CNY").precision(.fractionLength(2)))
                        .font(.title2.weight(.semibold))
                    Spacer()
                    if direction == .income {
                        Text("\(summary.count) receipts", bundle: .module).foregroundStyle(.secondary)
                    } else {
                        Text("\(summary.count) payments", bundle: .module).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            if direction == .income {
                Text("Monthly income", bundle: .module)
            } else {
                Text("Monthly Spending", bundle: .module)
            }
        }
    }
}

private struct WalletHistory: View {
    let filter: HistoryFilter
    let initial: [FudanKit.Transaction]
    @Binding var selected: FudanKit.Transaction?
    @State private var history: [FudanKit.Transaction]?
    @State private var nextPage: Int? = 1
    @State private var loading = false
    @State private var errorMessage: String?

    var body: some View {
        Section {
            ForEach(history ?? initial, id: \.listID) { record in
                Button {
                    selected = record
                } label: {
                    TransactionView(transaction: record)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if let page = nextPage {
                if let errorMessage {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(errorMessage).font(.footnote).foregroundStyle(.secondary)
                        Button { Task { await load(page) } } label: { Text("Retry", bundle: .module) }
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .id(page)
                        .onAppear { Task { await load(page) } }
                }
            } else if history?.isEmpty == true {
                Text("No transactions", bundle: .module).foregroundStyle(.secondary)
            }
        } header: {
            Text("Transaction History", bundle: .module)
        }
    }

    @MainActor
    private func load(_ page: Int) async {
        guard !loading, page == nextPage else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await WalletAPI.getTransactionPage(page: page, dates: filter.dates, direction: filter.direction)
            var records = history ?? []
            var seen = Set(records.compactMap(\.billNumber))
            records.append(contentsOf: result.transactions.filter { record in
                guard let bill = record.billNumber else { return true }
                return seen.insert(bill).inserted
            })
            history = records
            nextPage = result.hasMore ? page + 1 : nil
            errorMessage = nil
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }
}

private struct WalletDetailSheet: View {
    let transaction: FudanKit.Transaction
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(transaction.location)
                        Text(verbatim: "\(transaction.sign)¥\(String(format: "%.2f", transaction.amount))")
                            .font(.title.bold()).monospacedDigit()
                    }
                    if let status = transaction.status, !status.isEmpty {
                        LabeledContent(String(localized: "Status", bundle: .module), value: status)
                    }
                    LabeledContent(String(localized: "Transaction time", bundle: .module)) {
                        Text(transaction.date, format: .dateTime.year().month().day().hour().minute())
                    }
                    LabeledContent(String(localized: "Balance after transaction", bundle: .module)) {
                        Text(transaction.remaining, format: .currency(code: "CNY"))
                    }
                    if let bill = transaction.billNumber {
                        LabeledContent(String(localized: "Bill number", bundle: .module), value: bill)
                            #if !os(watchOS)
                            .textSelection(.enabled)
                            #endif
                    }
                }
                if let bill = transaction.billNumber {
                    Section {
                        AsyncContentView(style: .widget) {
                            try await WalletAPI.getTransactionDetail(billNumber: bill)
                        } content: { fields in
                            ForEach(fields) { field in
                                LabeledContent(field.name, value: field.value)
                            }
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "Transaction details", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text("Done", bundle: .module) }
                }
            }
        }
    }
}

private extension FudanKit.Transaction {
    var listID: String { billNumber ?? id.uuidString }
}

private struct TransactionView: View {
    let transaction: FudanKit.Transaction
    
    var body: some View {
        
        LabeledContent {
            Text(verbatim: "\(transaction.sign)¥\(String(format: "%.2f", transaction.amount))")
                .font(.title3)
                .fontWeight(.bold)
                .foregroundColor(.primary)
        } label: {
            VStack(alignment: .leading) {
                Text(transaction.location)
                Text(transaction.date, format: .dateTime.day().month().year().hour().minute())
                    .foregroundColor(.secondary)
                    .font(.callout)
            }
        }
    }
}

@available(iOS 17.0, *)
private struct WalletPageChart: View {
    let data: [DateValueChartData]
    @State private var chartSelection: Date?
    
    private var areaBackground: Gradient {
        return Gradient(colors: [.orange.opacity(0.5), .clear])
    }
    
    var body: some View {
        Section {
            Chart {
                ForEach(data) { d in
                    LineMark(
                        x: .value(String(localized: "Date", bundle: .module), d.date, unit: .day),
                        y: .value(String("¥"), d.value)
                    )
                    
                    AreaMark(
                        x: .value(String(localized: "Date", bundle: .module), d.date, unit: .day),
                        y: .value(String(""), d.value)
                    )
                    .foregroundStyle(areaBackground)
                }
                
                if let selectedDate = chartSelection,
                   let selectedData = data.first(where: { Calendar.current.isDate($0.date, inSameDayAs: selectedDate) })
                {
                    RuleMark(x: .value(String(localized: "Date", bundle: .module), selectedDate, unit: .day))
                        .lineStyle(StrokeStyle(lineWidth: 3))
                        .foregroundStyle(.secondary)
                        .annotation(
                            position: .top, spacing: 0,
                            overflowResolution: .init(
                                x: .fit(to: .chart),
                                y: .disabled
                            )
                        ) {
                            VStack {
                                Text("\(selectedData.date, format: .dateTime.day().month())")
                                    .foregroundStyle(.secondary)
                                Text(verbatim: "¥ \(String(format: "%.2f", selectedData.value))")
                                    .font(.headline)
                            }
                            .fixedSize()
                            .font(.system(.caption, design: .rounded))
                            .padding(.bottom, 1)
                        }
                    PointMark(
                        x: .value(String(localized: "Date", bundle: .module), selectedData.date, unit: .day),
                        y: .value("kWh", selectedData.value)
                    )
                    .symbolSize(70)
                    #if !os(watchOS)
                    .foregroundStyle(Color(uiColor: .secondarySystemGroupedBackground))
                    #endif
                    PointMark(
                        x: .value(String(localized: "Date", bundle: .module), selectedData.date, unit: .day),
                        y: .value(String(localized: "Yuan", bundle: .module), selectedData.value)
                    )
                    .symbolSize(40)
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 2)) { _ in
                    AxisValueLabel(format: .dateTime.day(), centered: true)
                }
            }
            .chartYAxisLabel(String(localized: "Yuan", bundle: .module))
            .frame(height: 200)
            .chartXSelection(value: $chartSelection)
            .foregroundColor(.orange)
        } header: {
            Text("Recent daily spending", bundle: .module)
        }
        .padding(.top, 8) // Leave space for annotation
    }
}

#Preview {
    WalletPage()
        .previewPrepared()
}
