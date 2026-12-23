#if os(iOS)
import SwiftUI
import FudanKit

func verificationErrorMessage(_ error: Error) -> String {
    if error is URLError {
        return String(localized: "Check your network connection and try again.", bundle: .module)
    }
    return error.localizedDescription
}

public struct OTPEnrollmentButton: View {
    private let account: String
    private let onChange: () -> Void
    @State private var isPresented = false
    @State private var bindingStatus: String?

    public init(account: String, onChange: @escaping () -> Void = {}) {
        self.account = account
        self.onChange = onChange
    }

    public var body: some View {
        Button { isPresented = true } label: {
            LabeledContent {
                Text(bindingStatus ?? "").foregroundStyle(.secondary)
            } label: {
                Label { Text("One-Time Password", bundle: .module).foregroundStyle(.primary) }
                icon: { Image(systemName: "key.horizontal").foregroundStyle(Color.accentColor) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear(perform: refreshStatus)
        .sheet(isPresented: $isPresented, onDismiss: {
            refreshStatus()
            onChange()
        }) {
            OTPEnrollmentView(account: account).id(account)
        }
    }

    private func refreshStatus() {
        do {
            bindingStatus = try OTPKeyStore.load(for: account) == nil
                ? String(localized: "Set Up", bundle: .module)
                : String(localized: "Enabled", bundle: .module)
        } catch {
            bindingStatus = String(localized: "Unknown", bundle: .module)
        }
    }
}

public struct OTPEnrollmentView: View {
    private enum Destination: Hashable {
        case importing, export
    }

    @Environment(\.dismiss) private var dismiss
    private let account: String
    private let onBound: (() -> Void)?
    @State private var path: [Destination] = []
    @State private var isBound: Bool?
    @State private var error: String?
    @State private var enrollment: OTPEnrollment?
    @State private var preparation: OTPEnrollment.Preparation?
    @State private var sms = ""
    @State private var captcha = ""
    @State private var puzzle: SecondaryAuthentication.Puzzle?
    @State private var refreshRequired = false
    @State private var retryAt = Date.distantPast
    @State private var busy = false
    @State private var reload = UUID()
    @State private var confirmRemove = false

    public init(account: String, onBound: (() -> Void)? = nil) {
        self.account = account
        self.onBound = onBound
    }

    public var body: some View {
        NavigationStack(path: $path) {
            Form {
                if isBound == false {
                    phoneForm
                } else if isBound == true {
                    management.disabled(busy)
                } else if error != nil {
                    Button(String(localized: "Retry", bundle: .module), action: loadStatus)
                }
                if let error, puzzle == nil { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(isBound == false
                ? String(localized: "Set Up One-Time Password", bundle: .module)
                : String(localized: "One-Time Password", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Close", bundle: .module)) { dismiss() }
                        .disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isBound == false {
                        Button(String(localized: "Set Up", bundle: .module)) {
                            run {
                                guard let enrollment else { throw SecondaryAuthentication.Failure.expired }
                                try await enrollment.bind(smsCode: sms.trimmingCharacters(in: .whitespacesAndNewlines))
                                complete()
                            }
                        }.bold().disabled(busy || !hasSent || sms.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .importing:
                    OTPImportView(account: account, onBound: complete)
                case .export:
                    OTPExportView(account: account)
                }
            }
            .interactiveDismissDisabled(busy)
            .onAppear { if isBound == nil { loadStatus() } }
            .alert(String(localized: "Remove the key from this device?", bundle: .module), isPresented: $confirmRemove) {
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
                Button(String(localized: "Remove", bundle: .module), role: .destructive) {
                    do { try OTPKeyStore.remove(for: account); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
            } message: { Text("This device will stop generating codes. Other devices won’t be affected.", bundle: .module) }
            .sheet(item: $puzzle, onDismiss: {
                if puzzle == nil { error = nil }
            }) { challenge in
                PuzzleSheet(puzzle: challenge, busy: busy, needsRefresh: refreshRequired, error: error) {
                    run {
                        guard let enrollment else { throw SecondaryAuthentication.Failure.expired }
                        refreshRequired = true
                        puzzle = try await enrollment.refreshPuzzle()
                        refreshRequired = false
                    }
                } completed: { x in
                    run {
                        guard let enrollment else { throw SecondaryAuthentication.Failure.expired }
                        refreshRequired = true
                        delivery(try await enrollment.submitPuzzle(x: Int(x)))
                    }
                }
            }
        }
    }

    @ViewBuilder private var management: some View {
        Section {
            VStack(spacing: 8) {
                Image(systemName: "key.horizontal.fill")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 60, height: 60)
                    .background(.tint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityHidden(true)
                    .padding(.bottom, 6)
                Text("One-time password enabled", bundle: .module)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("A one-time password is a code that changes regularly. It lets you access campus features that require two-step verification. You can also export the key for use in another password manager.", bundle: .module)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        Section {
            Button { path.append(.export) } label: {
                Text("Export Key", bundle: .module)
                    .frame(maxWidth: .infinity)
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Button(role: .destructive) { confirmRemove = true } label: {
                Text("Remove Key from This Device", bundle: .module)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var mobile: String? {
        if case .mobile(let phone) = preparation { return phone }
        return nil
    }
    private var hasSent: Bool { retryAt != .distantPast && mobile != nil }

    @ViewBuilder private var phoneForm: some View {
        if case .loginCaptcha(let image) = preparation {
            Section {
                HStack(spacing: 10) {
                    TextField(String(localized: "Image Code", bundle: .module), text: $captcha)
                        .autocorrectionDisabled().textInputAutocapitalization(.characters)
                    Button(action: reloadPhone) {
                        NativeImage(data: image).frame(width: 108, height: 38)
                    }.buttonStyle(.plain).accessibilityLabel(String(localized: "Reload Image Code", bundle: .module))
                    Button(String(localized: "Verify", bundle: .module)) {
                        run {
                            guard let enrollment else { throw SecondaryAuthentication.Failure.expired }
                            preparation = try await enrollment.signIn(imageCode: captcha.trimmingCharacters(in: .whitespacesAndNewlines))
                            captcha = ""
                        }
                    }.buttonStyle(.bordered).controlSize(.small).disabled(captcha.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.disabled(busy)
            } footer: { Text("Tap the image for a new code.", bundle: .module) }
        }
        Section {
            VStack(spacing: 0) {
                LabeledContent {
                    if preparation == nil, error == nil {
                        ProgressView()
                    } else {
                        Text(mobile ?? String(localized: "Pending verification", bundle: .module))
                    }
                } label: {
                    Text("Phone Number", bundle: .module)
                }
                .privacySensitive().frame(minHeight: 52)
                Divider()
                HStack(spacing: 12) {
                    TextField(String(localized: "SMS Code", bundle: .module), text: $sms)
                        .keyboardType(.numberPad).textContentType(.oneTimeCode).disabled(!hasSent)
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        let seconds = max(0, Int(ceil(retryAt.timeIntervalSince(tick.date))))
                        let title = seconds > 0
                            ? String(localized: "Resend in \(seconds)s", bundle: .module)
                            : String(localized: "Get Code", bundle: .module)
                        Button(title) {
                            run {
                                guard let enrollment else { throw SecondaryAuthentication.Failure.expired }
                                delivery(try await enrollment.requestSMS())
                            }
                        }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                        .monospacedDigit().fixedSize(horizontal: true, vertical: false)
                        .disabled(mobile == nil || seconds > 0)
                    }
                }.frame(minHeight: 52)
            }.listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .disabled(busy)
        }
        .task(id: reload) {
            guard preparation == nil else { return }
            await preparePhone()
        }
        if #available(iOS 17.0, *) {
            existingKeySection
                .navigationLinkIndicatorVisibility(.hidden)
                .listSectionSpacing(2)
        } else {
            existingKeySection
        }
        if preparation == nil, error != nil {
            Button(String(localized: "Reconnect to Account Security", bundle: .module)) { reload = UUID() }
        }
        if busy { ProgressView() }
    }

    private var existingKeySection: some View {
        Section {
            NavigationLink(value: Destination.importing) {
                Text("Use Existing Key", bundle: .module)
                    .font(.footnote)
                    .foregroundStyle(.tint)
                    .frame(minHeight: 44)
            }
            .disabled(busy)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(Color.clear)
        }
    }

    private func loadStatus() {
        error = nil
        do { isBound = try OTPKeyStore.load(for: account) != nil }
        catch { self.error = error.localizedDescription }
    }

    private func complete() {
        enrollment = nil
        preparation = nil
        sms = ""
        captcha = ""
        error = nil
        isBound = true
        path.removeAll()
        onBound?()
    }

    private func reloadPhone() {
        preparation = nil
        reload = UUID()
    }

    @MainActor private func preparePhone() async {
        error = nil
        enrollment = nil
        preparation = nil
        captcha = ""
        sms = ""
        retryAt = .distantPast
        do {
            let flow = try OTPEnrollment(account: account)
            let result = try await flow.prepare()
            try Task.checkCancellation()
            enrollment = flow
            preparation = result
        } catch {
            if !Task.isCancelled { self.error = verificationErrorMessage(error) }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch { self.error = verificationErrorMessage(error) }
        }
    }

    private func delivery(_ result: SecondaryAuthentication.CodeDelivery) {
        switch result {
        case .puzzle(let challenge): puzzle = challenge; refreshRequired = false
        case .sent(let date), .cooldown(let date): puzzle = nil; sms = ""; retryAt = date
        }
    }
}
#endif
