import SwiftUI
import FudanKit
import ViewUtils
#if os(watchOS)
import WatchKit
#else
import UIKit
#endif

public struct LoginSheet<Options: View>: View {
    private let submitLabel: String
    private let options: Options
    private let onLogin: ((String?) async -> Void)?
    private let style: SheetStyle
    @ObservedObject private var model = CampusModel.shared
    @Environment(\.dismiss) private var dismiss
    
    @State private var username = ""
    @State private var password = ""
    @State private var failedAttempts = 0
    @State private var challenge: AuthenticationAPI.CaptchaChallenge?
    @State private var verifyCode = ""
    @State private var loadingCaptcha = true
    @State private var captchaError: String?
    @State private var captchaRefreshID = UUID()

    private var captchaImageData: Data? {
        challenge?.imageData
    }

    public init(style: SheetStyle = .independent) where Options == EmptyView {
        self.style = style
        submitLabel = String(localized: "Login", bundle: .module)
        options = EmptyView()
        onLogin = nil
    }

    /// Only a successful credential check provides an ID for the next step.
    public init(submitLabel: String, onLogin: @escaping (String?) async -> Void,
                @ViewBuilder options: () -> Options) {
        style = .subpage
        self.submitLabel = submitLabel
        self.onLogin = onLogin
        self.options = options()
    }

    private var campusID: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canSubmit: Bool {
        !campusID.isEmpty && !password.isEmpty && !loadingCaptcha && captchaError == nil
            && (challenge == nil || !verifyCode.isEmpty)
    }

    public var body: some View {
        Group {
            #if os(watchOS)
            Sheet(action: login) {
                studentType
                TextField(String(localized: "Fudan.ID", bundle: .module), text: $username)
                SecureField(String(localized: "Password", bundle: .module), text: $password)
                captchaEntry
                captchaFooter
                offlineOption
            }
            .completed(canSubmit)
            .submitText(submitLabel)
            .sheetStyle(style)
            #else
            if style == .independent {
                NavigationStack {
                    form.toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                        }
                    }
                }
            } else {
                form
            }
            #endif
        }
        .onChange(of: campusID) { _ in
            failedAttempts = 0
            resetCaptcha()
        }
        .task(id: captchaRefreshID) {
            guard loadingCaptcha, !campusID.isEmpty else { return }
            await loadCaptcha()
        }
    }

    private var studentType: some View {
        Picker(selection: $model.studentType) {
            Text("Undergraduate", bundle: .module).tag(StudentType.undergrad)
            Text("Graduate", bundle: .module).tag(StudentType.grad)
            Text("Staff", bundle: .module).tag(StudentType.staff)
        } label: {
            Text("Student Type", bundle: .module)
        }
    }

    #if os(iOS)
    @FocusState private var focus: Field?
    private enum Field { case id, password, code }

    private var form: some View {
        AccountForm(String(localized: "Sign in to Fudan", bundle: .module),
                    subtitle: String(localized: "Use your Fudan ID to view your timetable, campus card and more.", bundle: .module),
                    submitLabel: submitLabel, canSubmit: canSubmit, action: login) { submit in
            Section {
                studentType
                LabeledContent(String(localized: "Fudan.ID", bundle: .module)) {
                    TextField(String(localized: "Student or staff ID", bundle: .module), text: $username)
                        .textContentType(.username)
                        .keyboardType(.asciiCapable)
                        .focused($focus, equals: .id)
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                }
                LabeledContent(String(localized: "Password", bundle: .module)) {
                    SecureField(String(localized: "Fudan ID password", bundle: .module), text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .submitLabel(challenge == nil ? .go : .next)
                        .onSubmit {
                            if challenge == nil { submit() } else { focus = .code }
                        }
                }
                captchaEntry
            } footer: {
                captchaFooter
            }
            .multilineTextAlignment(.trailing)
            offlineOption
        } secondary: {
            options
        }
    }
    #endif

    @MainActor
    private func login() async throws {
        #if os(iOS)
        focus = nil
        #endif
        do {
            try await model.login(username: campusID, password: password, challenge: challenge, verifyCode: verifyCode)
        } catch {
            failedAttempts += 1
            resetCaptcha()
            throw error
        }
        #if os(iOS)
        if let onLogin { await onLogin(campusID) } else { dismiss() }
        #endif
    }

    @ViewBuilder
    private var offlineOption: some View {
        if failedAttempts >= 3 && !campusID.isEmpty && !password.isEmpty {
            Section {
                Button(String(localized: "Ignore check and login", bundle: .module)) {
                    model.forceLogin(username: campusID, password: password)
                    if let onLogin { Task { await onLogin(nil) } } else { dismiss() }
                }
            } footer: {
                Text("If credential validation is unavailable, you can continue without checking. Some campus services may remain unavailable.", bundle: .module)
            }
        }
    }

    @ViewBuilder
    private var captchaEntry: some View {
        if !campusID.isEmpty && loadingCaptcha {
            LabeledEntry(String(localized: "Verification code", bundle: .module)) {
                ProgressView()
            }
        } else if captchaError != nil {
            Button(String(localized: "Retry verification", bundle: .module)) { resetCaptcha() }
        } else if captchaImageData != nil {
            LabeledEntry(String(localized: "Verification code", bundle: .module)) {
                TextField(String(localized: "Verification code", bundle: .module), text: $verifyCode)
                    #if !os(watchOS)
                    .focused($focus, equals: .code)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
                Button(String(localized: "Reload verification code", bundle: .module)) {
                    resetCaptcha()
                }
                .buttonStyle(.borderless)
                .fixedSize()
            }
        }
    }

    @ViewBuilder
    private var captchaFooter: some View {
        if let captchaError {
            Text(captchaError).foregroundStyle(.secondary)
        } else if let captchaImageData, let image = UIImage(data: captchaImageData) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: 120, height: 44)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel(String(localized: "Verification code", bundle: .module))
        }
    }

    private func resetCaptcha() {
        challenge = nil
        verifyCode = ""
        captchaError = nil
        loadingCaptcha = true
        captchaRefreshID = UUID()
    }

    @MainActor
    private func loadCaptcha() async {
        let requestedUsername = campusID
        do {
            try await Task.sleep(for: .milliseconds(400))
            let result = try await AuthenticationAPI.requestCredentialCheckCaptcha(username: requestedUsername)
            try Task.checkCancellation()
            guard campusID == requestedUsername else { return }
            challenge = result
            loadingCaptcha = false
        } catch {
            guard !Task.isCancelled, campusID == requestedUsername else { return }
            captchaError = error.localizedDescription
            loadingCaptcha = false
        }
    }
}

#Preview {
    List {
        
    }
    .sheet(isPresented: .constant(true)) {
        LoginSheet()
    }
}
