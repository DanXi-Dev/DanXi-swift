import CryptoKit
import DanXiKit
import SwiftUI
import Utils
import ViewUtils

public struct AuthenticationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: LoginModel
    @FocusState private var passwordFocused: Bool
    @State private var showRegistration: Bool
    private let style: SheetStyle
    private let campusID: String?
    private let registerFirst: Bool
    private let onSuccess: (() async -> Void)?
    private let skip: (() -> Void)?

    public init(style: SheetStyle = .independent, campusID: String? = nil, createAccount: Bool = false,
                onSuccess: (() async -> Void)? = nil, skip: (() -> Void)? = nil) {
        self.style = style
        self.campusID = campusID
        self.registerFirst = createAccount
        self.onSuccess = onSuccess
        self.skip = skip
        _showRegistration = State(initialValue: createAccount)
        _model = StateObject(wrappedValue: LoginModel(email: campusID.map { "\($0)@m.fudan.edu.cn" } ?? ""))
    }

    public var body: some View {
        if style == .independent {
            NavigationStack {
                accountPage.toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                    }
                }
            }
        } else {
            accountPage
        }
    }

    @ViewBuilder private var accountPage: some View {
        if registerFirst && showRegistration {
            RegisterSheet(type: .register, email: model.email, campusID: campusID, onSuccess: finish,
                          onSwitchToLogin: { showRegistration = false }, skip: skip)
        } else if registerFirst {
            login
        } else {
            login.navigationDestination(isPresented: $showRegistration) {
                RegisterSheet(type: .register, email: model.email, campusID: campusID, onSuccess: finish)
            }
        }
    }

    private var login: some View {
        AccountForm(String(localized: "Sign in to Danta", bundle: .module),
                    subtitle: String(localized: "Join the forum and read course reviews with your Danta account.", bundle: .module),
                    submitLabel: String(localized: "Login", bundle: .module), canSubmit: model.completed) {
            passwordFocused = false
            try await model.login()
            await finish()
        } fields: { submit in
            Section {
                LabeledContent(String(localized: "Email", bundle: .module)) {
                    TextField(String(localized: "Account email", bundle: .module), text: $model.username)
                        .keyboardType(.emailAddress)
                        .textContentType(.username)
                        .submitLabel(.next)
                        .onSubmit { passwordFocused = true }
                }
                LabeledContent(String(localized: "Password", bundle: .module)) {
                    SecureField(String(localized: "Danta password", bundle: .module), text: $model.password)
                        .textContentType(.password)
                        .focused($passwordFocused)
                        .submitLabel(.go)
                        .onSubmit(submit)
                }
            } footer: {
                NavigationLink {
                    RegisterSheet(type: .forgetPassword, email: model.email, onSuccess: finish)
                } label: {
                    Text("Forgot password?", bundle: .module)
                        .frame(minHeight: 44)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .multilineTextAlignment(.trailing)
        } secondary: {
            Button {
                passwordFocused = false
                showRegistration = true
            } label: {
                Text("Create a Danta account", bundle: .module).frame(minHeight: 44)
            }
            if let skip {
                Button(action: skip) {
                    Text("Continue with Fudan only", bundle: .module)
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                        .frame(minHeight: 44)
                }
            }
        }
    }

    private func finish() async {
        if let onSuccess { await onSuccess() } else { dismiss() }
    }
}

@MainActor
private final class LoginModel: ObservableObject {
    @Published var username = ""
    @Published var password = ""

    init(email: String) {
        username = email
    }

    var email: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }
    var completed: Bool { !email.isEmpty && !password.isEmpty }

    func login() async throws {
        let demoHash = "8c42a34a033fcbfaf9af135ff41c415b55ef444c3f38fb385bbbcba3a07b07b1"
        let usernameHash = SHA256.hash(data: email.data(using: String.Encoding.utf8)!)
        let hashString = usernameHash.map { String(format: "%02hhx", $0) }.joined()
        if hashString == demoHash {
            if let (authTestURL, forumTestURL, curriculumTestURL) = Demo.getDemoURLs() {
                UserDefaults.standard.set(authTestURL.absoluteString, forKey: "fduhole_auth_url")
                UserDefaults.standard.set(forumTestURL.absoluteString, forKey: "fduhole_base_url")
                UserDefaults.standard.set(curriculumTestURL.absoluteString, forKey: "danke_base_url")

                authURL = authTestURL
                forumURL = forumTestURL
                curriculumURL = curriculumTestURL
            }
        }

        try await CommunityModel.shared.login(email: email, password: password)
    }
}

#Preview {
    Color.clear.sheet(isPresented: .constant(true)) { AuthenticationSheet() }
}
