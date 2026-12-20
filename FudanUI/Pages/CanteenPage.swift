import SwiftUI
import FudanKit
import ViewUtils

struct CanteenPage: View {
    #if os(iOS)
    @State private var verification: MyStore.HistoryChallenge?
    @State private var enrollmentAccount: String?
    @State private var reloadID = UUID()
    #endif

    init() { }
    
    var body: some View {
        pageContent
            .navigationTitle(String(localized: "Canteen Popularity", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var pageContent: some View {
        #if os(iOS)
        AsyncContentView {
            try await load(id: reloadID)
        } content: { canteens in
            if let canteens {
                CanteenPageContent(canteens: canteens)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "lock.fill")
                        .font(.title)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Additional verification required", bundle: .module)
                        .font(.headline)
                    Button {
                        verify()
                    } label: {
                        Text("Verify", bundle: .module)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .multilineTextAlignment(.center)
                .padding()
            }
        }
        .id(reloadID)
        .secondaryAuthenticationSheets(enrollmentAccount: $enrollmentAccount, verification: $verification) {
            reloadID = UUID()
        }
        #else
        AsyncContentView {
            try await CanteenAPI.getCanteenQueuing()
        } content: { canteens in
            CanteenPageContent(canteens: canteens)
        }
        #endif
    }

    #if os(iOS)
    private func verify() {
        do {
            if let account = CredentialStore.shared.credential?.username,
               try OTPKeyStore.load(for: account) == nil {
                enrollmentAccount = account
                return
            }
        } catch {}
        reloadID = UUID()
    }

    @MainActor private func load(id: UUID) async throws -> [Canteen]? {
        do {
            return try await CanteenAPI.getCanteenQueuing(allowLogin: false)
        } catch MyAPI.HistoryAccessError.verificationRequired {
            return nil
        } catch let request as MyStore.HistoryChallenge {
            guard id == reloadID else { throw CancellationError() }
            verification = request
            return nil
        }
    }
    #endif
}

private struct CanteenPageContent: View {
    let canteens: [Canteen]
    #if !os(watchOS)
    @AppStorage("canteen-campus") private var selectedCampus = "本部"

    private var selectedCanteen: Canteen? {
        canteens.first(where: { $0.campus == selectedCampus }) ?? canteens.first
    }

    private var campusSelection: Binding<String> {
        Binding(
            get: { selectedCanteen?.campus ?? selectedCampus },
            set: { selectedCampus = $0 }
        )
    }
    #endif

    var body: some View {
        #if os(watchOS)
        List(canteens) { canteen in
            Section(canteen.campus) {
                ForEach(canteen.diningRooms) { room in
                    CanteenRow(room: room)
                }
            }
            .headerProminence(.increased)
        }
        #else
        VStack(spacing: 0) {
            if !canteens.isEmpty {
                Picker(String(localized: "Campus", bundle: .module), selection: campusSelection) {
                    ForEach(canteens) { canteen in
                        Text(canteen.campus).tag(canteen.campus)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }

            canteenList
        }
        .background(Color(uiColor: .systemGroupedBackground))
        #endif
    }

    #if !os(watchOS)
    @ViewBuilder private var canteenList: some View {
        let list = List(selectedCanteen?.diningRooms ?? []) { room in
            CanteenRow(room: room)
        }
        if #available(iOS 17.0, *) {
            list.contentMargins(.top, 4, for: .scrollContent)
        } else {
            list
        }
    }
    #endif
}

fileprivate struct CanteenRow: View {
    let room: DiningRoom
    
    var body: some View {
        VStack {
            HStack() {
                Text(room.name)
                
                Spacer()
                
                VStack {
                    CircularProgressView(value: room.current, total: room.capacity)
                    Text(verbatim: "\(room.current) / \(room.capacity)")
                        .font(.footnote)
                }
                .frame(minWidth: 50) // for alignment
            }
        }
    }
}

#Preview {
    let canteens: [Canteen] = decodePreviewData(filename: "canteen")
    NavigationStack {
        CanteenPageContent(canteens: canteens)
            .navigationTitle(String(localized: "Canteen Popularity", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
    }
}
