#if os(iOS)
import SwiftUI
import FudanKit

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
                Label { Text("校园动态口令").foregroundStyle(.primary) }
                icon: { Image(systemName: "key.horizontal").foregroundStyle(Color.accentColor) }
            }
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .onAppear(perform: refreshStatus)
        .sheet(isPresented: $isPresented, onDismiss: {
            refreshStatus()
            onChange()
        }) {
            OTPEnrollmentView(account: account).id(account)
        }
    }

    private func refreshStatus() {
        do { bindingStatus = try OTPKeyStore.load(for: account) == nil ? "去绑定" : "已绑定" }
        catch { bindingStatus = "状态未知" }
    }
}

public struct OTPEnrollmentView: View {
    private enum Page: String {
        case choose = "绑定动态口令"
        case phone = "手机验证"
        case importing = "导入已有密钥"
        case manage = "校园动态口令"
        case export = "导出 TOTP 密钥"
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    private let account: String
    private let onBound: (() -> Void)?
    @State private var page: Page?
    @State private var enrollment: OTPEnrollment?
    @State private var preparation: OTPEnrollment.Preparation?
    @State private var sms = ""
    @State private var captcha = ""
    @State private var input = ""
    @State private var importImage: Data?
    @State private var puzzle: SecondaryAuthentication.Puzzle?
    @State private var refreshRequired = false
    @State private var retryAt = Date.distantPast
    @State private var busy = false
    @State private var error: String?
    @State private var exportedKey: OTPKey?
    @State private var confirmRemove = false

    public init(account: String, onBound: (() -> Void)? = nil) {
        self.account = account
        self.onBound = onBound
    }

    public var body: some View {
        NavigationStack {
            Form {
                Group {
                    switch page {
                    case .choose: choices
                    case .phone: phoneForm
                    case .importing:
                        OTPImportSection(input: $input, error: $error)
                        if let importImage {
                            Section {
                                NativeImage(data: importImage).frame(maxHeight: 70)
                                TextField("图形验证码", text: $captcha).autocorrectionDisabled()
                            }
                        }
                    case .manage: management
                    case .export:
                        if scenePhase == .active, let exportedKey {
                            OTPExportSection(key: exportedKey, account: account)
                        }
                    case nil:
                        if error != nil { Button("重试", action: loadStatus) }
                    }
                }.disabled(busy)
                if busy { ProgressView() }
                if let error, puzzle == nil { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(page?.rawValue ?? "校园动态口令")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(page == .phone || page == .importing || page == .export ? "返回" : "关闭", action: back)
                        .disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if page == .phone {
                        Button("绑定") {
                            run {
                                guard let enrollment else { throw SecondaryAuthentication.Failure.expired }
                                try await enrollment.bind(smsCode: sms)
                                complete()
                            }
                        }.bold().disabled(busy || !hasSent || sms.isEmpty)
                    } else if page == .importing {
                        Button("保存", action: saveImport).bold()
                            .disabled(busy || input.isEmpty || (importImage != nil && captcha.isEmpty))
                    }
                }
            }
            .interactiveDismissDisabled(busy)
            .onAppear { if page == nil { loadStatus() } }
            .onChange(of: scenePhase) { phase in
                if phase != .active, page == .export { back() }
            }
            .confirmationDialog("移除此设备保存的密钥？", isPresented: $confirmRemove) {
                Button("移除本机密钥", role: .destructive) {
                    do { try OTPKeyStore.remove(for: account); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
            } message: { Text("其他设备仍可使用此密钥。") }
            .sheet(item: $puzzle) { challenge in
                PuzzleSheet(puzzle: challenge, busy: busy, needsRefresh: refreshRequired, error: error) {
                    run {
                        guard let enrollment else { throw SecondaryAuthentication.Failure.expired }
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

    private var choices: some View {
        Section {
            Button {
                page = .phone
                preparePhone()
            } label: { Label("通过手机验证绑定", systemImage: "iphone") }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Button { page = .importing } label: { Label("导入已有密钥", systemImage: "key.horizontal") }
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
    }

    @ViewBuilder private var management: some View {
        Section {
            Label("已绑定动态口令", systemImage: "checkmark.circle")
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Button("导出 TOTP 密钥") {
                run {
                    let key = try await OTPExportSection.authorize(account: account)
                    guard scenePhase != .background else { return }
                    exportedKey = key
                    page = .export
                }
            }
        }
        Section {
            Button("移除本机密钥", role: .destructive) { confirmRemove = true }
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
                    TextField("图形验证码", text: $captcha)
                        .autocorrectionDisabled().textInputAutocapitalization(.characters)
                    Button(action: preparePhone) {
                        NativeImage(data: image).frame(width: 108, height: 38)
                    }.buttonStyle(.plain).accessibilityLabel("更换图形验证码")
                    Button("验证") {
                        run {
                            guard let enrollment else { throw SecondaryAuthentication.Failure.expired }
                            preparation = try await enrollment.signIn(imageCode: captcha)
                            captcha = ""
                        }
                    }.buttonStyle(.bordered).controlSize(.small).disabled(captcha.isEmpty)
                }
            } footer: { Text("轻点图片更换验证码。") }
        }
        if preparation == nil, !busy {
            Button("重新连接账号安全中心", action: preparePhone)
        } else {
            Section {
                VStack(spacing: 0) {
                    LabeledContent("接收手机号", value: mobile ?? "待验证").privacySensitive().frame(minHeight: 52)
                    Divider()
                    HStack(spacing: 12) {
                        TextField("短信验证码", text: $sms)
                            .keyboardType(.numberPad).textContentType(.oneTimeCode).disabled(!hasSent)
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            let seconds = max(0, Int(ceil(retryAt.timeIntervalSince(tick.date))))
                            Button(seconds > 0 ? "\(seconds) 秒后重发" : "获取验证码") {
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
            }
        }
    }

    private func loadStatus() {
        error = nil
        do { page = try OTPKeyStore.load(for: account) == nil ? .choose : .manage }
        catch { self.error = error.localizedDescription }
    }

    private func back() {
        if page == .export {
            exportedKey = nil
            page = .manage
        } else if page == .phone || page == .importing {
            clearInput()
            page = .choose
        } else {
            dismiss()
        }
        error = nil
    }

    private func clearInput() {
        enrollment = nil
        preparation = nil
        importImage = nil
        input = ""
        captcha = ""
        sms = ""
        retryAt = .distantPast
    }

    private func complete() {
        clearInput()
        page = .manage
        onBound?()
    }

    private func preparePhone() {
        run {
            clearInput()
            let flow = try OTPEnrollment(account: account)
            enrollment = flow
            preparation = try await flow.prepare()
        }
    }

    private func saveImport() {
        run {
            let flow = try enrollment ?? OTPEnrollment(account: account)
            enrollment = flow
            let answer = captcha
            captcha = ""
            importImage = nil
            if let image = try await flow.importKey(input, imageCode: answer) {
                importImage = image
            } else {
                complete()
            }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch { self.error = error.localizedDescription }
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
