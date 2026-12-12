import Charts
import ViewUtils
import FudanKit
import SwiftUI

struct ElectricityPage: View {
    #if os(iOS)
    @State private var verification: MyStore.HistoryChallenge?
    @State private var enrollmentAccount: String?
    @State private var resumeAfterBinding = false
    #endif
    @State private var history: History = .loading

    private enum History {
        case loading, locked, loaded([DateValueChartData]), failed(String)
    }

    var body: some View {
        AsyncContentView(animation: .default) {
            try await ElectricityStore.shared.getCachedElectricityUsage()
        } refreshAction: {
            let usage = try await ElectricityStore.shared.getRefreshedEletricityUsage()
            await loadHistory(refresh: true)
            return usage
        } content: { info in
            List {
                LabeledContent {
                    Text(info.campus)
                } label: {
                    Text("Campus", bundle: .module)
                }
                
                LabeledContent {
                    Text(info.building + info.room)
                } label: {
                    Text("Dorm", bundle: .module)
                }
                
                LabeledContent {
                    Text(ElectricityUsage.convertEnergyToMeasuredString(info.electricityAvailable))
                } label: {
                    Text("Electricity Available", bundle: .module)
                }
                
                LabeledContent {
                    Text(ElectricityUsage.convertEnergyToMeasuredString(info.electricityUsed))
                } label: {
                    Text("Electricity Used", bundle: .module)
                }
                
                historySection
            }
            .task { await loadHistory() }
        }
        #if os(iOS)
        .sheet(isPresented: Binding(get: { enrollmentAccount != nil }, set: { if !$0 { enrollmentAccount = nil } }),
               onDismiss: {
                   if resumeAfterBinding {
                       resumeAfterBinding = false
                       Task { await loadHistory(refresh: true) }
                   }
               }) {
            if let account = enrollmentAccount {
                OTPEnrollmentView(account: account) {
                    resumeAfterBinding = true
                    enrollmentAccount = nil
                }
            }
        }
        .sheet(item: $verification) { request in
            SecondaryAuthenticationView(flow: request.flow, challenge: request.challenge,
                                otpAccount: request.flow.username, preferredMethod: .otp) {
                verification = nil
                await loadHistory(refresh: true)
            } onCancel: {
                verification = nil
            }
        }
        #endif
        .navigationTitle(String(localized: "Dorm Electricity", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var historySection: some View {
        switch history {
        case .loaded(let data):
            if !data.isEmpty {
                if #available(iOS 17, *) {
                    ElectricityPageChart(data: data)
                } else {
                    Section {
                        DateValueChart(data: data, color: .green)
                            .frame(height: 200)
                    } header: {
                        Text("Electricity Usage History", bundle: .module)
                    }
                }
            }
        case .locked:
            Section {
                Button {
                    #if os(iOS)
                    do {
                        guard let account = CredentialStore.shared.credential?.username else { throw CampusError.credentialNotFound }
                        if try OTPKeyStore.load(for: account) == nil {
                            enrollmentAccount = account
                        } else {
                            history = .loading
                            Task { await loadHistory(refresh: true) }
                        }
                    } catch { history = .failed(error.localizedDescription) }
                    #endif
                } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                            .font(.title2)
                            .accessibilityHidden(true)
                        Text("Additional verification required", bundle: .module)
                            .font(.headline)
                        Text("Tap to verify and view usage", bundle: .module)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 200)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.secondary.opacity(0.08))
            } header: {
                Text("Electricity Usage History", bundle: .module)
            }
        case .failed(let message):
            Section {
                Button { Task { await loadHistory(refresh: true) } } label: {
                    Label(message, systemImage: "arrow.clockwise")
                }
            } header: {
                Text("Electricity Usage History", bundle: .module)
            }
        case .loading:
            Section { ProgressView().frame(maxWidth: .infinity) }
        }
    }

    @MainActor private func loadHistory(refresh: Bool = false) async {
        do {
            #if os(iOS)
            let allowLogin = false
            #else
            let allowLogin = true
            #endif
            let logs: [ElectricityLog]
            if refresh {
                logs = try await MyStore.shared.getRefreshedElectricityLogs(allowLogin: allowLogin)
            } else {
                logs = try await MyStore.shared.getCachedElectricityLogs(allowLogin: allowLogin)
            }
            let data = logs.map { DateValueChartData(date: $0.date, value: $0.usage) }
            history = .loaded(Array(DateValueChartData.formattedData(data).prefix(7)))
        } catch MyAPI.HistoryAccessError.verificationRequired {
            history = .locked
        } catch let request as MyStore.HistoryChallenge {
            #if os(iOS)
            history = .locked
            verification = request
            #else
            history = .failed(SecondaryAuthentication.Failure.missingMethod.localizedDescription)
            #endif
        } catch is CancellationError {
            return
        } catch {
            history = .failed(error.localizedDescription)
        }
    }
}

@available(iOS 17.0, *)
private struct ElectricityPageChart: View {
    let data: [DateValueChartData]
    @State private var chartSelection: Date?
    
    private var areaBackground: Gradient {
        return Gradient(colors: [.green.opacity(0.5), .clear])
    }
    
    var body: some View {
        Section {
            Chart {
                ForEach(data) { d in
                    LineMark(
                        x: .value(String(localized: "Date", bundle: .module), d.date, unit: .day),
                        y: .value("kWh", d.value)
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
                                Text(ElectricityUsage.convertEnergyToMeasuredString(selectedData.value))
                                    .font(.subheadline)
                                    .bold()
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
                        y: .value("kWh", selectedData.value)
                    )
                    .symbolSize(40)
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 2)) { _ in
                    AxisValueLabel(format: .dateTime.day(), centered: true)
                }
            }
            .chartYAxisLabel(String(localized: "kWh", bundle: .module))
            .frame(height: 200)
            .chartXSelection(value: $chartSelection)
            .foregroundColor(.green)
        } header: {
            Text("Electricity Usage History", bundle: .module)
        }
        .padding(.top, 8) // Leave space for annotation
    }
}

#Preview {
    ElectricityPage()
        .previewPrepared()
}
