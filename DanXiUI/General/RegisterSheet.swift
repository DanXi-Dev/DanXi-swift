import DanXiKit
import SwiftUI
import ViewUtils

struct RegisterSheet: View {
    enum SheetType { case register, forgetPassword, resetPassword }
    private enum Field { case email, domain, code, password, repeatPassword }

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?
    @State private var email: String
    @State private var domain = "m.fudan.edu.cn"
    @State private var editingDomain = false
    @State private var code = ""
    @State private var recipient: String?
    @State private var sending = false
    @State private var sendError: String?
    @State private var password = ""
    @State private var confirmation = ""

    let type: SheetType
    let campusID: String?
    let onSuccess: (() async -> Void)?
    let onSwitchToLogin: (() -> Void)?
    let skip: (() -> Void)?

    init(type: SheetType, email: String = "", campusID: String? = nil, onSuccess: (() async -> Void)? = nil,
         onSwitchToLogin: (() -> Void)? = nil, skip: (() -> Void)? = nil) {
        self.type = type
        self.campusID = campusID
        self.onSuccess = onSuccess
        self.onSwitchToLogin = onSwitchToLogin
        self.skip = skip
        _email = State(initialValue: email)
        if let campusID, email.hasPrefix("\(campusID)@") {
            _domain = State(initialValue: String(email.dropFirst(campusID.count + 1)))
        }
    }

    private var address: String {
        if let campusID {
            return "\(campusID)@\(domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        }
        return email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var validAddress: Bool {
        address.range(of: #"^[^\s@]+@[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+$"#, options: .regularExpression) != nil
    }

    private var hasCode: Bool {
        recipient == address && !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canAdvance: Bool { focus == .code && hasCode }

    private var canSubmit: Bool {
        !sending && hasCode && password.count >= 8 && password == confirmation
    }

    var body: some View {
        AccountForm(type == .register ? String(localized: "Create a Danta account", bundle: .module)
                                      : String(localized: "Reset Password", bundle: .module),
                    subtitle: type == .register ? String(localized: "Verify your Fudan email and choose a separate password.", bundle: .module)
                                                : String(localized: "Verify the email you registered with to set a new password.", bundle: .module),
                    submitLabel: type == .register ? String(localized: "Create and sign in", bundle: .module)
                                                   : String(localized: "Reset password and sign in", bundle: .module),
                    canSubmit: canSubmit, action: submit) { submit in
            emailSection
            Section {
                LabeledContent(String(localized: "Password", bundle: .module)) {
                    SecureField(String(localized: "At least 8 characters", bundle: .module), text: $password)
                        .textContentType(.newPassword)
                        .focused($focus, equals: .password)
                        .submitLabel(.next)
                        .onSubmit { focus = .repeatPassword }
                }
                LabeledContent(String(localized: "Repeat", bundle: .module)) {
                    SecureField(String(localized: "Enter password again", bundle: .module), text: $confirmation)
                        .textContentType(.newPassword)
                        .focused($focus, equals: .repeatPassword)
                        .submitLabel(.go)
                        .onSubmit(submit)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if !password.isEmpty && password.count < 8 && focus != .password {
                        Text("Use at least 8 characters.", bundle: .module).foregroundStyle(.red)
                    } else if !confirmation.isEmpty && confirmation != password {
                        Text("The passwords don’t match. Enter the same password twice.", bundle: .module).foregroundStyle(.red)
                    }
                    if type == .register {
                        Text("Register Prompt", bundle: .module).useSafariController()
                    }
                }
            }
            .multilineTextAlignment(.trailing)
        } secondary: {
            if let onSwitchToLogin {
                Button {
                    focus = nil
                    onSwitchToLogin()
                } label: {
                    Text("Already have an account? Sign in", bundle: .module).frame(minHeight: 44)
                }
                .disabled(sending)
            }
            if let skip {
                Button(action: skip) {
                    Text("Continue with Fudan only", bundle: .module)
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                        .frame(minHeight: 44)
                }
                .disabled(sending)
            }
        }
        .onChange(of: address) { _ in
            recipient = nil
            code = ""
            sendError = nil
        }
    }

    private var emailSection: some View {
        Section {
            Group {
                if campusID != nil {
                    LabeledContent(String(localized: "Email", bundle: .module), value: address)
                    if editingDomain {
                        LabeledContent(String(localized: "Domain", bundle: .module)) {
                            TextField("m.fudan.edu.cn", text: $domain)
                                .keyboardType(.URL)
                                .focused($focus, equals: .domain)
                                .onSubmit { focus = nil }
                        }
                    }
                } else {
                    LabeledContent(String(localized: "Email", bundle: .module)) {
                        TextField(String(localized: "Fudan Campus Email", bundle: .module), text: $email)
                            .keyboardType(.emailAddress)
                            .textContentType(.emailAddress)
                            .focused($focus, equals: .email)
                            .onSubmit { focus = nil }
                    }
                }
            }
            .disabled(sending)
            LabeledContent(String(localized: "Verify", bundle: .module)) {
                HStack {
                    TextField(String(localized: "Email code", bundle: .module), text: $code)
                        .multilineTextAlignment(.leading)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($focus, equals: .code)
                    Divider().frame(height: 18)
                    // Number pads have no return key. Keep the next action beside
                    // the code so a floating keyboard toolbar never covers the footer.
                    Button {
                        if canAdvance { focus = .password } else { sendCode() }
                    } label: {
                        if sending {
                            ProgressView()
                        } else if canAdvance {
                            Text("Next", bundle: .module)
                        } else {
                            Text(recipient == address ? "Resend code" : "Get Code", bundle: .module)
                        }
                    }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                    .fixedSize()
                    .disabled(!validAddress || sending)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if !address.isEmpty && !validAddress && focus != .email && focus != .domain {
                    Text("Check the email address and domain.", bundle: .module).foregroundStyle(.red)
                } else if let sendError {
                    Text(sendError).foregroundStyle(.red)
                } else if recipient == address {
                    Text("Code sent. If it hasn’t arrived, check your junk mail.", bundle: .module)
                }
                if type == .register {
                    Text("You’ll need this email to recover your password. It can’t be changed later.", bundle: .module)
                }
                if campusID != nil {
                    Button {
                        editingDomain.toggle()
                        focus = editingDomain ? .domain : nil
                    } label: {
                        Text(editingDomain ? "Done editing" : "Edit email domain", bundle: .module)
                            .frame(minHeight: 44)
                    }
                    .disabled(sending)
                }
            }
            .multilineTextAlignment(.leading)
        }
        .multilineTextAlignment(.trailing)
    }

    private func sendCode() {
        guard !sending, validAddress else { return }
        sending = true
        sendError = nil
        let requestedAddress = address
        Task { @MainActor in
            defer { sending = false }
            do {
                try await GeneralAPI.sendVerificationEmail(email: requestedAddress)
                guard requestedAddress == address else { return }
                code = ""
                recipient = requestedAddress
                focus = .code
            } catch {
                sendError = error.localizedDescription
            }
        }
    }

    private func submit() async throws {
        focus = nil
        let verification = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = if type == .register {
            try await GeneralAPI.register(email: address, password: password, verification: verification)
        } else {
            try await GeneralAPI.resetPassword(email: address, password: password, verification: verification)
        }
        await CommunityModel.shared.setToken(token: token)
        if let onSuccess { await onSuccess() } else { dismiss() }
    }
}

#Preview {
    Color.clear.sheet(isPresented: .constant(true)) {
        NavigationStack { RegisterSheet(type: .register, campusID: "2460002") }
    }
}
