#if os(iOS)
import SwiftUI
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
                    Picker("验证方式", selection: $model.method) {
                        ForEach(model.challenge.methods) { method in Text(method.title).tag(method) }
                    }
                    .disabled(model.busy && model.method != .qr)
                } footer: {
                    Text("学校要求完成本次身份验证。会话有效期间会自动复用，无需每次验证。")
                }
                Section {
                    if model.method == .qr {
                        if let qr = model.qr {
                            Image(decorative: qr, scale: 1).interpolation(.none).resizable().scaledToFit().frame(maxHeight: 230)
                            Text("使用学校身份认证 App 扫描二维码，并确认登录。")
                        }
                        Button("刷新二维码") { model.prepareTask() }.disabled(model.busy && model.qr == nil)
                    } else {
                        if model.method == .sms {
                            LabeledContent("接收手机号", value: model.challenge.mobile ?? "学校未提供绑定手机号")
                                .privacySensitive()
                        } else if model.method == .email {
                            LabeledContent("接收邮箱", value: model.challenge.email ?? "学校未提供绑定邮箱")
                                .privacySensitive()
                        }
                        if model.method == .otp, let key = model.deviceKey, model.useDeviceCode {
                            TimelineView(.periodic(from: .now, by: 1)) { tick in
                                LabeledContent("本机动态口令", value: key.code(at: tick.date))
                                    .monospacedDigit().privacySensitive()
                            }
                            Button("手动输入") { model.useDeviceCode = false }
                        } else {
                            TextField(model.method == .otp ? "动态口令" : "验证码", text: $model.code)
                                .textContentType(.oneTimeCode)
                                .focused($codeFocused)
                                #if os(iOS)
                                .keyboardType(.asciiCapableNumberPad)
                                #endif
                            if model.method == .otp, model.deviceKey != nil {
                                Button("使用本机口令") { model.useDeviceCode = true }
                            }
                        }
                        if let image = model.verificationImage {
                            NativeImage(data: image).frame(maxHeight: 70)
                            TextField("图形验证码", text: $model.imageCode)
                        }
                        if model.method == .sms || model.method == .email {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                let remaining = max(0, Int(ceil(model.retryAt.timeIntervalSince(context.date))))
                                Button(remaining > 0 ? "\(remaining) 秒后可重新发送" : "获取验证码") { codeFocused = false; model.requestCode() }
                                    .disabled(model.busy || remaining > 0)
                            }
                        }
                    }
                    if model.busy { ProgressView(model.progress) }
                    if let status = model.status { Text(status).foregroundStyle(.secondary) }
                    if let error = model.error { Text(error).foregroundStyle(.red).accessibilityLabel(error) }
                }
                #if os(iOS)
                if let otpAccount {
                    Section {
                        OTPEnrollmentButton(account: otpAccount) { model.reloadDeviceKey() }
                            .disabled(model.busy || model.puzzle != nil)
                    }
                }
                #endif
            }
            .navigationTitle("校园身份验证")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { model.cancel(); onCancel() }
                }
                if model.method != .qr {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("验证") { model.submit() }.bold()
                            .disabled(model.busy || !model.hasCode || (model.verificationImage != nil && model.imageCode.isEmpty))
                    }
                }
            }
            .task(id: "\(model.challenge.id)-\(model.method.rawValue)-\(model.preparationID)") { await model.prepare() }
            .onDisappear { model.stopTasks() }
            .sheet(item: $model.puzzle) { puzzle in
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
                            .disabled(busy)
                            .accessibilityLabel("拼图位置")
                        Button("换一张拼图", action: refresh).buttonStyle(.borderless).disabled(busy)
                    }.padding(.vertical, 6)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("拼图验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() }
                    else { Button("发送") { completed(floor(x)) }.bold().disabled(needsRefresh || x <= 0) }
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
    @Published var progress = "正在准备验证"
    @Published var puzzleNeedsRefresh = false
    @Published var preparationID = UUID()
    private var operationID = UUID()
    private var task: Task<Void, Never>?

    private let otpAccount: String?
    @Published private(set) var deviceKey: OTPKey?
    @Published var useDeviceCode = true

    var hasCode: Bool { !code.isEmpty || (method == .otp && useDeviceCode && deviceKey != nil) }

    init(flow: SecondaryAuthentication, challenge: SecondaryAuthentication.Challenge, otpAccount: String? = nil, preferredMethod: SecondaryAuthentication.Method = .sms, completion: @escaping @MainActor () async -> Void) {
        self.flow = flow
        self.challenge = challenge
        self.otpAccount = otpAccount
        self.preferredMethod = preferredMethod
        self.completion = completion
        method = challenge.methods.contains(preferredMethod) ? preferredMethod : challenge.methods.first ?? .sms
        reloadDeviceKey()
    }

    func reloadDeviceKey() {
        deviceKey = otpAccount.flatMap { try? OTPKeyStore.load(for: $0) }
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
        busy = true; progress = "正在准备验证"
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
                qr = image; progress = "等待扫码确认"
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
        } catch { if operationID == operation { report(error) } }
    }

    private func finish(_ id: UUID) {
        if operationID == id { busy = false; task = nil }
    }

    func requestCode() {
        run(progress: "正在准备发送") {
            self.delivery(try await self.flow.requestCode(challenge: self.challenge.id, method: self.method))
        }
    }
    func refreshPuzzle() {
        run(progress: "正在刷新拼图") {
            self.puzzle = try await self.flow.refreshPuzzle(challenge: self.challenge.id, method: self.method)
            self.puzzleNeedsRefresh = false
        }
    }
    func solve(_ puzzle: SecondaryAuthentication.Puzzle, x: Double) {
        guard !puzzleNeedsRefresh else { return }
        run(progress: "正在发送验证码") {
            // A server response may be lost. Never retry this delivery silently
            // or allow reuse of its one-time puzzle token.
            self.puzzleNeedsRefresh = true
            self.delivery(try await self.flow.solvePuzzle(challenge: self.challenge.id, puzzleID: puzzle.id, x: x))
        }
    }
    func submit() {
        run(progress: "正在验证") {
            // Generate at submission time, including when a code rolls over while visible.
            let current = self.method == .otp && self.useDeviceCode ? self.deviceKey?.code() : nil
            let step = try await self.flow.submit(challenge: self.challenge.id, method: self.method,
                                                  code: current ?? self.code, imageCode: self.imageCode)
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
            puzzle = value; puzzleNeedsRefresh = false; status = "请先完成拼图，验证码尚未发送。"
        case .sent(let date):
            puzzle = nil; retryAt = date
            status = "学校已接受发送请求，请查看上方绑定的手机或邮箱。"
        case .cooldown(let date):
            puzzle = nil; retryAt = date; status = "请等待倒计时结束后再获取验证码。"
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
        self.error = (error as? SecondaryAuthentication.Failure)?.errorDescription ?? "认证连接失败，请重试（\((error as NSError).code)）。"
    }
    func stopTasks() { operationID = UUID(); task?.cancel(); task = nil; busy = false }
    func cancel() { stopTasks(); Task { await flow.cancel() } }
}
#endif
