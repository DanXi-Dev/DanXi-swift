import DanXiKit
import DanXiUI
import FudanKit
import FudanUI
import SwiftUI
import UserNotifications
import ViewUtils

enum OOBEAccountLookup {
    enum Result {
        case authenticated(Token)
        case unregistered
        case manual
    }

    static func resolve(verifiedCampusID: String) async -> Result {
        // TODO: Integrate App Attest and server-side UIS/account ownership verification.
        // Only a server-issued session may sign in an existing account. Never infer
        // ownership or registration status from the ID or the suggested email.
        .manual
    }
}

struct OOBESheet: View {
    private enum Step {
        case campus
        case resumeCommunity
        case community(campusID: String?, create: Bool)
        case notifications
    }

    private enum Choice: CaseIterable, Identifiable {
        case automatic, other, campusOnly
        var id: Self { self }

        var label: LocalizedStringKey {
            switch self {
            case .automatic: "Set up Danta with my Fudan ID"
            case .other: "Use a different Danta account"
            case .campusOnly: "Sign in to Fudan only"
            }
        }

        var confirmationLabel: LocalizedStringKey {
            switch self {
            case .automatic: "Use campus email"
            case .other: "Use another account"
            case .campusOnly: "Use Fudan only"
            }
        }

        var explanation: LocalizedStringKey {
            switch self {
            case .automatic: "After signing in to Fudan, use your campus email to sign in or create a Danta account."
            case .other: "Sign in to Fudan first, then use another email to sign in or register. This won’t change the account linked to your Fudan ID."
            case .campusOnly: "You can use campus services and your calendar. To open the forum or course reviews, sign in to Danta later in Settings."
            }
        }
    }

    private enum Confirmation: Identifiable, Hashable {
        case change(Choice), communityOnly
        var id: Self { self }
    }

    @State private var step: Step
    @State private var choice = Choice.automatic
    @State private var confirmation: Confirmation?
    @State private var communityOnly = false
    @State private var requestingNotifications = false

    let complete: (AppScreen) -> Void

    init(complete: @escaping (AppScreen) -> Void) {
        self.complete = complete
        // A saved campus login may not have been verified. Never auto-match on resume.
        if CommunityModel.shared.loggedIn {
            _step = State(initialValue: .resumeCommunity)
        } else if CampusModel.shared.loggedIn {
            _step = State(initialValue: .community(campusID: nil, create: false))
        } else {
            _step = State(initialValue: .campus)
        }
    }

    var body: some View {
        Group {
            switch step {
            case .campus:
                NavigationStack {
                    FudanUI.LoginSheet(
                        submitLabel: choice == .campusOnly ? String(localized: "Login") : String(localized: "Next"),
                        onLogin: campusSignedIn
                    ) {
                        options
                    }
                    .navigationDestination(isPresented: $communityOnly) {
                        AuthenticationSheet(style: .subpage, onSuccess: communitySignedIn)
                    }
                }
            case .community(let campusID, let create):
                NavigationStack {
                    AuthenticationSheet(style: .subpage, campusID: campusID, createAccount: create,
                                        onSuccess: communitySignedIn, skip: finish)
                }
            case .resumeCommunity:
                ProgressView().task { await communitySignedIn() }
            case .notifications:
                notifications
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
    }

    private var options: some View {
        VStack(spacing: 0) {
            Menu {
                ForEach(Choice.allCases) { option in
                    Button {
                        if option != choice { confirmation = .change(option) }
                    } label: {
                        if choice == option {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(choice.label)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                }
                .font(.footnote)
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .menuOrder(.fixed)
            .accessibilityHint(Text("Choose how to sign in to Danta"))
            Button {
                confirmation = .communityOnly
            } label: {
                Text("Sign in to Danta only")
                    .frame(minHeight: 44, alignment: .top)
                    .contentShape(Rectangle())
            }
            Text("By continuing, you agree to the [Terms of Use](https://danxi.fduhole.com/doc/app-terms-and-condition) and [Privacy Policy](https://danxi.fduhole.com/doc/app-privacy).")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .alert(item: $confirmation) { item in
            let cancel = Alert.Button.cancel(Text("Cancel"))
            switch item {
            case .change(let choice):
                return Alert(title: Text(choice.label), message: Text(choice.explanation),
                             primaryButton: .default(Text(choice.confirmationLabel)) { self.choice = choice },
                             secondaryButton: cancel)
            case .communityOnly:
                return Alert(title: Text("Sign in to Danta only?"),
                             message: Text("You can read the forum and course reviews. To view your timetable or campus card, sign in to Fudan later in Settings."),
                             primaryButton: .default(Text("Continue to Danta")) { communityOnly = true },
                             secondaryButton: cancel)
            }
        }
    }

    private func campusSignedIn(_ verifiedID: String?) async {
        guard choice != .campusOnly, !CommunityModel.shared.loggedIn else { return finish() }
        guard choice == .automatic, let verifiedID else {
            step = .community(campusID: nil, create: false)
            return
        }
        switch await OOBEAccountLookup.resolve(verifiedCampusID: verifiedID) {
        case .authenticated(let token):
            await CommunityModel.shared.setToken(token: token)
            await communitySignedIn()
        case .unregistered:
            step = .community(campusID: verifiedID, create: true)
        case .manual:
            step = .community(campusID: verifiedID, create: false)
        }
    }

    private func communitySignedIn() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            step = .notifications
        } else {
            finish()
        }
    }

    private var notifications: some View {
        ViewThatFits(in: .vertical) {
            notificationContent
            ScrollView { notificationContent }
        }
    }

    private var notificationContent: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 64))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.red, .blue)
                .accessibilityHidden(true)
                .padding(.bottom, 12)
            Text("Stay up to date in the forum")
                .font(.title.bold())
            Text("Get notified when someone mentions you or replies to a post you’ve saved. You can choose what to receive in Settings.")
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                requestingNotifications = true
                Task { @MainActor in
                    try? await NotificationManager.requestAuthorization()
                    finish()
                }
            } label: {
                Text("Enable Notifications").font(.headline).frame(maxWidth: .infinity, minHeight: 24)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            Button(action: finish) {
                Text("Not Now").frame(minHeight: 44)
            }
        }
        .disabled(requestingNotifications)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 480)
        .padding(24)
    }

    private func finish() {
        if CampusModel.shared.loggedIn {
            complete(.campus)
        } else if CommunityModel.shared.loggedIn {
            complete(.forum)
        }
    }
}

#Preview {
    Color.clear.sheet(isPresented: .constant(true)) { OOBESheet { _ in } }
}
