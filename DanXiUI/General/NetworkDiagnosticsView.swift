import SwiftUI
import Utils

struct NetworkDiagnosticsView: View {
    @State private var report: NetworkDiagnostics.Report?
    @State private var exportText = ""
    @State private var refreshing = false
    @State private var showShare = false
    @AppStorage(CampusAccess.systemOnlyKey) private var systemOnly = false

    private struct Export: Encodable {
        let connection: String
        let provider: String
        let usesEmbeddedTransport: Bool
        let diagnostics: NetworkDiagnostics.Report
    }

    private var latestRoute: NetworkDiagnostics.Event? {
        report?.events.last {
            $0.phase == .transport || $0.phase == .renewal
                || ($0.phase == .http && [.forum, .account, .danke, .image, .campus].contains($0.service))
        }
    }

    var body: some View {
        List {
            Section {
                Toggle("仅使用校园网或系统 VPN", isOn: $systemOnly)
                LabeledContent {
                    Text(systemOnly ? "系统网络" : CampusAccess.shared.providerName)
                } label: { Text("Campus Connection", bundle: .module) }
                if let latestRoute {
                    LabeledContent {
                        Text(routeName(latestRoute.route))
                    } label: { Text("Last Request Route", bundle: .module) }
                    eventRow(latestRoute)
                } else {
                    Text("No campus request recorded yet.", bundle: .module)
                }
            } footer: {
                Text("默认使用内置校园连接。学校调整接入方式时，可开启上方选项，改用校园网或官方 VPN。切换只影响之后的请求，不会重新发送已提交的内容。")
            }

            Section {
                Button {
                    Task { await refresh() }
                } label: { Label(String(localized: "Refresh Diagnostics", bundle: .module), systemImage: "arrow.clockwise") }
                .disabled(refreshing)
                Button {
                    Task {
                        await refresh()
                        showShare = true
                    }
                } label: {
                    Label(String(localized: "Share Diagnostic Report", bundle: .module), systemImage: "square.and.arrow.up")
                }
                .disabled(refreshing)
                Button(role: .destructive) {
                    Task {
                        await NetworkDiagnostics.shared.clear()
                        await refresh()
                    }
                } label: { Text("Clear Diagnostics", bundle: .module) }
                .disabled(refreshing)
            } footer: {
                Text("Keeps the latest 200 metadata events in memory. After errors, saves a bounded report in the background (up to 128 KiB). No URLs, headers, bodies, credentials or automatic uploads.", bundle: .module)
            }

            Section {
                ForEach(Array((report?.events ?? []).suffix(60).reversed())) { event in eventRow(event) }
            } header: { Text("Recent Requests", bundle: .module) }
            if let previous = report?.previousFailureContext, !previous.isEmpty {
                Section {
                    ForEach(Array(previous.suffix(30).reversed())) { event in eventRow(event) }
                } header: { Text("Previous Failure Context", bundle: .module) }
            }
        }
        .navigationTitle(String(localized: "Network Diagnostics", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .sheet(isPresented: $showShare) { DiagnosticsShareSheet(text: exportText) }
    }

    private func routeName(_ route: NetworkDiagnostics.Route) -> String {
        switch route {
        case .direct: String(localized: "Direct / System VPN", bundle: .module)
        case .campusTunnel: String(localized: "App Campus Connection", bundle: .module)
        case .unknown: String(localized: "Previous Connection", bundle: .module)
        }
    }

    private func eventRow(_ event: NetworkDiagnostics.Event) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(event.service.rawValue) · \(routeName(event.route))")
                    .font(.subheadline)
                Spacer()
                Text(event.date, style: .time).font(.caption).foregroundStyle(.secondary)
            }
            Text("\(event.method.rawValue) · \(event.phase.rawValue) · \(event.outcome.rawValue)")
                .font(.caption.monospaced())
                .foregroundStyle(event.outcome == .failed ? Color.red : .secondary)
            Text(details(event))
                .font(.caption.monospaced()).foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private func details(_ event: NetworkDiagnostics.Event) -> String {
        var fields = [String(event.requestID.uuidString.prefix(8))]
        if let elapsed = event.elapsedMilliseconds { fields.append("\(elapsed) ms") }
        if let status = event.status { fields.append("HTTP \(status)") }
        if let bytes = event.bytes { fields.append("\(bytes) B") }
        if let kind = event.responseKind { fields.append(kind.rawValue) }
        if let failure = event.failure {
            fields.append("\(failure.family.rawValue) \(failure.code)")
            if let code = failure.underlyingCode { fields.append("underlying \(code)") }
        }
        return fields.joined(separator: " · ")
    }

    @MainActor
    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let report = await NetworkDiagnostics.shared.report()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        self.report = report
        let embedded = CampusAccess.shared.usesEmbeddedTransport
        let export = Export(connection: embedded ? "embedded" : "system",
                            provider: embedded ? CampusAccess.shared.providerName : "系统网络",
                            usesEmbeddedTransport: embedded, diagnostics: report)
        self.exportText = (try? encoder.encode(export)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

private struct DiagnosticsShareSheet: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}
