#if os(iOS)
import SwiftUI
import ViewUtils
import ImageIO
import FudanKit

/// Native presentation of the methods the university offered for this session.
public struct SecondaryAuthenticationView: View {
    @StateObject private var model: VerificationModel
    private let otpAccount: String?
    private let onCancel: () -> Void
    @FocusState private var codeFocused: Bool

    public init(flow: SecondaryAuthentication, challenge: SecondaryAuthentication.Challenge, otpAccount: String? = nil, preferredMethod: SecondaryAuthentication.Method = .sms,
                onComplete: @escaping @MainActor () async -> Void,
                onCancel: @escaping () -> Void) {
        _model = StateObject(wrappedValue: VerificationModel(flow: flow, challenge: challenge, otpAccount: otpAccount, preferredMethod: preferredMethod, completion: onComplete))
        self.onCancel = onCancel
        self.otpAccount = otpAccount
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(String(localized: "Verification Method", bundle: .module), selection: $model.method) {
                        ForEach(model.challenge.methods) { method in Text(method.title).tag(method) }
                    }
                    .keepMenuLabelInRow()
                    .disabled(model.busy && model.method != .qr)
                } footer: {
                    Text("Once verified, you won’t need to verify again until your session expires.", bundle: .module)
                }
                Section {
                    if model.method == .qr {
                        if let qr = model.qr {
                            Image(decorative: qr, scale: 1).interpolation(.none).resizable().scaledToFit().frame(maxHeight: 230)
                            Text("Scan the QR code with the university’s authentication app and confirm sign-in.", bundle: .module)
                        }
                        Button(String(localized: "Refresh QR Code", bundle: .module)) { model.prepareTask() }.disabled(model.busy && model.qr == nil)
                    } else if model.preparationFailed {
                        Button(String(localized: "Retry", bundle: .module)) { model.prepareTask() }
                    } else {
                        if model.method == .sms {
                            LabeledContent(
                                String(localized: "Phone Number", bundle: .module),
                                value: model.challenge.mobile ?? String(localized: "No phone number provided", bundle: .module)
                            )
                                .privacySensitive()
                        } else if model.method == .email {
                            LabeledContent(
                                String(localized: "Email Address", bundle: .module),
                                value: model.challenge.email ?? String(localized: "No email address provided", bundle: .module)
                            )
                                .privacySensitive()
                        }
                        if model.method == .otp, let key = model.deviceKey, model.useDeviceCode {
                            TimelineView(.periodic(from: .now, by: 1)) { tick in
                                LabeledContent(String(localized: "Code on This Device", bundle: .module), value: key.code(at: tick.date))
                                    .monospacedDigit().privacySensitive()
                            }
                            Button(String(localized: "Enter Manually", bundle: .module)) { model.useDeviceCode = false }
                                .disabled(model.busy)
                        } else {
                            let prompt = model.method == .otp
                                ? String(localized: "One-Time Password", bundle: .module)
                                : String(localized: "Verification code", bundle: .module)
                            TextField(prompt, text: $model.code)
                                .textContentType(.oneTimeCode)
                                .focused($codeFocused)
                                .disabled(model.busy)
                                #if os(iOS)
                                .keyboardType(.asciiCapableNumberPad)
                                #endif
                            if model.method == .otp, model.deviceKey != nil {
                                Button(String(localized: "Use Code on This Device", bundle: .module)) { model.useDeviceCode = true }
                                    .disabled(model.busy)
                            }
                        }
                        if let image = model.verificationImage {
                            Button { model.refreshImage() } label: {
                                NativeImage(data: image).frame(maxHeight: 70)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "Reload Image Code", bundle: .module))
                            .disabled(model.busy)
                            TextField(String(localized: "Image Code", bundle: .module), text: $model.imageCode)
                                .autocorrectionDisabled()
                                .disabled(model.busy)
                        }
                        if model.method == .sms || model.method == .email {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                let remaining = max(0, Int(ceil(model.retryAt.timeIntervalSince(context.date))))
                                let title = remaining > 0
                                    ? String(localized: "Send again in \(remaining)s", bundle: .module)
                                    : String(localized: "Get Code", bundle: .module)
                                Button(title) { codeFocused = false; model.requestCode() }
                                    .disabled(model.busy || remaining > 0)
                            }
                        }
                    }
                    if model.busy { ProgressView(model.progress) }
                    if let status = model.status { Text(status).foregroundStyle(.secondary) }
                    if let error = model.error, model.puzzle == nil { Text(error).foregroundStyle(.red).accessibilityLabel(error) }
                }
                #if os(iOS)
                if let otpAccount {
                    Section {
                        OTPEnrollmentButton(account: otpAccount) { model.reloadDeviceKey(preservingSelection: true) }
                            .disabled(model.busy || model.puzzle != nil)
                    }
                }
                #endif
            }
            .navigationTitle(String(localized: "Campus Verification", bundle: .module))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module)) { model.cancel(); onCancel() }
                }
                if model.method != .qr {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Verify", bundle: .module)) { model.submit() }.bold()
                            .disabled(model.busy || model.preparationFailed || !model.hasCode
                                || (model.verificationImage != nil && model.imageCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    }
                }
            }
            .task(id: "\(model.challenge.id)-\(model.method.rawValue)-\(model.preparationID)") { await model.prepare() }
            .onDisappear { model.stopTasks() }
            .sheet(item: $model.puzzle, onDismiss: {
                if model.puzzle == nil { model.error = nil }
            }) { puzzle in
                PuzzleSheet(puzzle: puzzle, busy: model.busy, needsRefresh: model.puzzleNeedsRefresh, error: model.error,
                            refresh: { model.refreshPuzzle() }) { x in model.solve(puzzle, x: x) }
            }
        }
        .interactiveDismissDisabled()
    }
}

struct NativeImage: View {
    let data: Data
    var body: some View {
        if let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            Image(decorative: image, scale: 1).resizable().scaledToFit()
        }
    }
}

struct PuzzleSheet: View {
    @Environment(\.dismiss) private var dismiss
    let puzzle: SecondaryAuthentication.Puzzle
    let busy: Bool
    let needsRefresh: Bool
    let error: String?
    let refresh: () -> Void
    let completed: (Double) -> Void
    @State private var x: Double = 0
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 16) {
                        GeometryReader { geometry in
                            let scale = geometry.size.width / puzzle.width
                            ZStack(alignment: .topLeading) {
                                NativeImage(data: puzzle.background)
                                NativeImage(data: puzzle.piece)
                                    .frame(width: puzzle.pieceWidth * scale, height: puzzle.height * scale)
                                    .offset(x: x * scale)
                            }
                        }.aspectRatio(puzzle.width / puzzle.height, contentMode: .fit)
                        Slider(value: $x, in: 0...(puzzle.width - puzzle.pieceWidth))
                            .disabled(busy || needsRefresh)
                            .accessibilityLabel(String(localized: "Puzzle Piece Position", bundle: .module))
                        Button(String(localized: "New Puzzle", bundle: .module), action: refresh).buttonStyle(.borderless).disabled(busy)
                    }.padding(.vertical, 6)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(String(localized: "Puzzle Verification", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Back", bundle: .module)) { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() }
                    else { Button(String(localized: "Send", bundle: .module)) { completed(floor(x)) }.bold().disabled(needsRefresh || floor(x) <= 0) }
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onChange(of: puzzle.id) { _ in x = 0 }
    }
}

@MainActor final class VerificationModel: ObservableObject {
    let flow: SecondaryAuthentication
    private let preferredMethod: SecondaryAuthentication.Method
    private let completion: @MainActor () async -> Void
    @Published var challenge: SecondaryAuthentication.Challenge
    @Published var method: SecondaryAuthentication.Method
    @Published var code = ""
    @Published var imageCode = ""
    @Published var verificationImage: Data?
    @Published var puzzle: SecondaryAuthentication.Puzzle?
    @Published var qr: CGImage?
    @Published var retryAt = Date.distantPast
    @Published var status: String?
    @Published var error: String?
    @Published var busy = false
    @Published var progress = String(localized: "Preparing verification…", bundle: .module)
    @Published var puzzleNeedsRefresh = false
    @Published var preparationID = UUID()
    @Published private(set) var preparationFailed = false
    private var operationID = UUID()
    private var task: Task<Void, Never>?

    private let otpAccount: String?
    @Published private(set) var deviceKey: OTPKey?
    @Published var useDeviceCode = true

    var hasCode: Bool {
        !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (method == .otp && useDeviceCode && deviceKey != nil)
    }

    init(flow: SecondaryAuthentication, challenge: SecondaryAuthentication.Challenge, otpAccount: String? = nil, preferredMethod: SecondaryAuthentication.Method = .sms, completion: @escaping @MainActor () async -> Void) {
        self.flow = flow
        self.challenge = challenge
        self.otpAccount = otpAccount
        self.preferredMethod = preferredMethod
        self.completion = completion
        method = challenge.methods.contains(preferredMethod) ? preferredMethod : challenge.methods.first ?? .sms
        reloadDeviceKey()
    }

    func reloadDeviceKey(preservingSelection: Bool = false) {
        let hadKey = deviceKey != nil
        deviceKey = otpAccount.flatMap { try? OTPKeyStore.load(for: $0) }
        if preservingSelection, hadKey == (deviceKey != nil) { return }
        if deviceKey != nil, challenge.methods.contains(.otp) {
            useDeviceCode = true
            method = .otp
        }
    }

    func prepareTask() { preparationID = UUID() }
    func prepare() async {
        let id = UUID(); operationID = id
        let previous = task
        previous?.cancel()
        busy = true; progress = String(localized: "Preparing verification…", bundle: .module)
        preparationFailed = false
        error = nil; status = nil; code = ""; imageCode = ""; puzzle = nil; qr = nil; verificationImage = nil
        // Wait for the cancelled request to release the actor before starting
        // another method; otherwise the new method can see a spurious busy error.
        await previous?.value
        guard operationID == id, !Task.isCancelled else { finish(id); return }
        let selected = method, challengeID = challenge.id
        let current = Task { await self.prepareContent(method: selected, challengeID: challengeID, operation: id) }
        task = current
        await withTaskCancellationHandler { await current.value } onCancel: { current.cancel() }
        finish(id)
    }
    private func prepareContent(method: SecondaryAuthentication.Method, challengeID: UUID, operation: UUID) async {
        do {
            retryAt = await flow.codeRetryDate(method: method)
            try Task.checkCancellation()
            if method == .qr {
                let result = try await flow.qrCode(challenge: challengeID)
                try Task.checkCancellation()
                guard operationID == operation else { return }
                guard let source = CGImageSourceCreateWithData(result.image as CFData, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int,
                      let height = properties[kCGImagePropertyPixelHeight] as? Int,
                      (1...2048).contains(width), (1...2048).contains(height),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw SecondaryAuthentication.Failure.invalidQRImage }
                qr = image; progress = String(localized: "Waiting for scan confirmation…", bundle: .module)
                let verification = try await flow.submit(challenge: challengeID, method: .qr, code: result.token)
                try Task.checkCancellation()
                guard operationID == operation else { return }
                await accept(verification)
            } else {
                let image = try await flow.verificationImage(challenge: challengeID, method: method)
                try Task.checkCancellation()
                guard operationID == operation else { return }
                verificationImage = image
            }
        } catch {
            guard operationID == operation, !Task.isCancelled else { return }
            preparationFailed = method != .qr
            report(error)
        }
    }

    private func finish(_ id: UUID) {
        if operationID == id { busy = false; task = nil }
    }

    func refreshImage() {
        run(progress: String(localized: "Preparing verification…", bundle: .module)) {
            self.imageCode = ""
            self.verificationImage = try await self.flow.verificationImage(challenge: self.challenge.id, method: self.method)
        }
    }

    func requestCode() {
        run(progress: String(localized: "Preparing to send…", bundle: .module)) {
            self.delivery(try await self.flow.requestCode(challenge: self.challenge.id, method: self.method))
        }
    }
    func refreshPuzzle() {
        run(progress: String(localized: "Loading a new puzzle…", bundle: .module)) {
            self.puzzleNeedsRefresh = true
            self.puzzle = try await self.flow.refreshPuzzle(challenge: self.challenge.id, method: self.method)
            self.puzzleNeedsRefresh = false
        }
    }
    func solve(_ puzzle: SecondaryAuthentication.Puzzle, x: Double) {
        guard !puzzleNeedsRefresh else { return }
        run(progress: String(localized: "Sending code…", bundle: .module)) {
            // A server response may be lost. Never retry this delivery silently
            // or allow reuse of its one-time puzzle token.
            self.puzzleNeedsRefresh = true
            self.delivery(try await self.flow.solvePuzzle(challenge: self.challenge.id, puzzleID: puzzle.id, x: x))
        }
    }
    func submit() {
        run(progress: String(localized: "Verifying…", bundle: .module)) {
            // Generate at submission time, including when a code rolls over while visible.
            let current = self.method == .otp && self.useDeviceCode ? self.deviceKey?.code() : nil
            let step = try await self.flow.submit(challenge: self.challenge.id, method: self.method,
                                                  code: current ?? self.code.trimmingCharacters(in: .whitespacesAndNewlines),
                                                  imageCode: self.imageCode.trimmingCharacters(in: .whitespacesAndNewlines))
            await self.accept(step)
        }
    }
    private func accept(_ result: SecondaryAuthentication.Step) async {
        switch result {
        case .authorized: await completion()
        case .verification(let next): challenge = next; method = next.methods.contains(preferredMethod) ? preferredMethod : next.methods[0]; code = ""; imageCode = ""; reloadDeviceKey()
        }
    }
    private func delivery(_ value: SecondaryAuthentication.CodeDelivery) {
        switch value {
        case .puzzle(let value):
            puzzle = value; puzzleNeedsRefresh = false
        case .sent(let date):
            puzzle = nil; retryAt = date
            status = String(localized: "Check your phone or email for the code.", bundle: .module)
        case .cooldown(let date):
            puzzle = nil; retryAt = date; status = String(localized: "Please wait before requesting another code.", bundle: .module)
        }
    }
    private func run(progress: String, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy, task == nil else { return }
        let id = UUID(); operationID = id
        busy = true; self.progress = progress; error = nil; status = nil
        task = Task {
            defer { self.finish(id) }
            do { try await operation() } catch { if self.operationID == id { report(error) } }
        }
    }
    private func report(_ error: Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        self.error = verificationErrorMessage(error)
    }
    func stopTasks() { operationID = UUID(); task?.cancel(); task = nil; busy = false }
    func cancel() { stopTasks(); Task { await flow.cancel() } }
}

extension View {
    func secondaryAuthenticationSheets(
        enrollmentAccount: Binding<String?>,
        verification: Binding<MyStore.HistoryChallenge?>,
        onVerified: @escaping @MainActor () async -> Void
    ) -> some View {
        modifier(SecondaryAuthenticationSheetsModifier(
            enrollmentAccount: enrollmentAccount,
            verification: verification,
            onVerified: onVerified
        ))
    }
}

private struct SecondaryAuthenticationSheetsModifier: ViewModifier {
    @Binding var enrollmentAccount: String?
    @Binding var verification: MyStore.HistoryChallenge?
    let onVerified: @MainActor () async -> Void
    @State private var resumeAfterDismiss = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { enrollmentAccount != nil }, set: { if !$0 { enrollmentAccount = nil } }),
                   onDismiss: handleDismiss) {
                if let account = enrollmentAccount {
                    OTPEnrollmentView(account: account) {
                        resumeAfterDismiss = true
                        enrollmentAccount = nil
                    }
                }
            }
            .sheet(item: $verification, onDismiss: handleDismiss) { request in
                SecondaryAuthenticationView(flow: request.flow, challenge: request.challenge,
                                            otpAccount: request.flow.username, preferredMethod: .otp) {
                    resumeAfterDismiss = true
                    verification = nil
                } onCancel: {
                    verification = nil
                }
            }
    }

    private func handleDismiss() {
        if resumeAfterDismiss {
            resumeAfterDismiss = false
            Task { await onVerified() }
        }
    }
}
#endif
