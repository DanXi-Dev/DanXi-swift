import SwiftUI
import DanXiKit
import ViewUtils

struct SearchFilterBar: View {
    @EnvironmentObject private var model: SearchModel
    @State private var showDates = false
    @State private var showSyntax = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                filters
                Spacer(minLength: 0)
                syntaxButton
            }
            HStack(spacing: 8) {
                filters
                Spacer(minLength: 0)
                syntaxButton.labelStyle(.iconOnly)
            }
            WrappingHStack(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                filters
                syntaxButton
            }
        }
        .font(.subheadline)
        .buttonStyle(.borderless)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        .listRowSeparator(.hidden)
        .sheet(isPresented: $showDates) {
            SearchDateSheet(dates: $model.dates, advanced: model.scope == .advanced)
        }
        .sheet(isPresented: $showSyntax) {
            SearchSyntaxSheet()
        }
    }

    @ViewBuilder
    private var filters: some View {
        Menu {
            Picker(selection: $model.floorScope) {
                Text("All floors", bundle: .module).tag(FloorSearchQuery.Scope.all)
                Text("Main posts only", bundle: .module).tag(FloorSearchQuery.Scope.main)
                Text("Replies only", bundle: .module).tag(FloorSearchQuery.Scope.reply)
            } label: {
                Text("Search in", bundle: .module)
            }
        } label: {
            filterLabel(active: model.floorScope != .all) {
                switch model.floorScope {
                case .all: Text("All floors", bundle: .module)
                case .main: Text("Main posts only", bundle: .module)
                case .reply: Text("Replies only", bundle: .module)
                }
                Image(systemName: "chevron.down").font(.caption2.bold())
            }
        }

        Button {
            showDates = true
        } label: {
            let updated = model.scope == .advanced && model.dates.field == .updated
            filterLabel(active: model.dates.period != .any || updated) {
                Image(systemName: "calendar")
                switch model.dates.period {
                case .any:
                    if updated {
                        Text("Updated", bundle: .module)
                    } else {
                        Text("Any date", bundle: .module)
                    }
                case .last7Days: Text("7 days", bundle: .module)
                case .last30Days: Text("30 days", bundle: .module)
                case .custom: Text(verbatim: formattedRange)
                }
            }
        }
    }

    private func filterLabel(active: Bool, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 5, content: content)
            .fontWeight(.medium)
            .foregroundStyle(active ? Color.accentColor : .primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(active ? Color.accentColor.opacity(0.12) : Color(uiColor: .tertiarySystemFill), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private var formattedRange: String {
        let range = model.dates.start...max(model.dates.start, model.dates.end)
        let calendar = SearchDates.calendar
        let style = Date.IntervalFormatStyle(calendar: calendar, timeZone: calendar.timeZone).month().day()
        let thisYear = calendar.isDate(range.lowerBound, equalTo: .now, toGranularity: .year)
            && calendar.isDate(range.upperBound, equalTo: .now, toGranularity: .year)
        return (thisYear ? style : style.year()).format(range.lowerBound..<range.upperBound)
    }

    @ViewBuilder
    private var syntaxButton: some View {
        if model.scope == .advanced {
            Button {
                showSyntax = true
            } label: {
                Label {
                    Text("Search syntax", bundle: .module)
                } icon: {
                    Image(systemName: "questionmark.circle")
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
        }
    }
}

private struct SearchSyntaxSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                example("Exact phrase", "\"北区食堂\"")
                example("Exclude a word", "食堂 -装修")
                example("Either term", "北区 OR 南区")
                example("Main posts only", "is:hole")
                example("Replies only", "is:reply")
                example("On or after", "after:2026-01-01")
                example("Before", "before:2026-02-01")
            }
            .navigationTitle(Text("Search syntax", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text("Done", bundle: .module) }
                }
            }
        }
        .presentationDetents([.height(490), .large])
    }

    private func example(_ title: LocalizedStringKey, _ syntax: String) -> some View {
        LabeledContent {
            Text(verbatim: syntax)
                .font(.callout.monospaced())
                .textSelection(.enabled)
        } label: {
            Text(title, bundle: .module)
        }
    }
}
