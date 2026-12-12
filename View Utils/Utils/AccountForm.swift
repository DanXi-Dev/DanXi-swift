#if os(iOS)
import SwiftUI

/// Shared layout for account setup and the individual login sheets in Settings.
public struct AccountForm<Fields: View, Secondary: View>: View {
    private let title: String
    private let subtitle: String
    private let submitLabel: String
    private let canSubmit: Bool
    private let action: @MainActor () async throws -> Void
    private let fields: (@escaping () -> Void) -> Fields
    private let secondary: Secondary

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var submitting = false
    @State private var errorMessage: String?

    public init(_ title: String, subtitle: String, submitLabel: String, canSubmit: Bool,
                action: @escaping @MainActor () async throws -> Void,
                @ViewBuilder fields: @escaping (@escaping () -> Void) -> Fields,
                @ViewBuilder secondary: () -> Secondary = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.submitLabel = submitLabel
        self.canSubmit = canSubmit
        self.action = action
        self.fields = fields
        self.secondary = secondary()
    }

    public var body: some View {
        GeometryReader { geometry in
            // Keep the controls reachable when the keyboard or large text leaves little space.
            let compact = geometry.size.height < 500
            let inline = compact || typeSize.isAccessibilitySize
            Form {
                heading(compact: compact)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                fields(submit)
                    .listRowBackground(Color(uiColor: .secondarySystemBackground))
                if inline {
                    Section {
                        controls
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !inline {
                    controls
                        .padding(.horizontal, 24)
                        .padding(.vertical, 8)
                        .background(.background)
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .navigationBarTitleDisplayMode(.inline)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .disabled(submitting)
        .navigationBarBackButtonHidden(submitting)
        .alert(String(localized: "Couldn’t complete this step", bundle: .module),
               isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button(String(localized: "OK", bundle: .module)) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func heading(compact: Bool) -> some View {
        VStack(spacing: 8) {
            if !compact {
                Image("Icon", bundle: .main)
                    .resizable()
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.bottom, 10)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(compact ? .title2.bold() : .title.bold())
                .accessibilityAddTraits(.isHeader)
            if !compact {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .padding(.top, 14)
    }

    private var controls: some View {
        VStack(spacing: 2) {
            Button(action: submit) {
                Text(submitLabel)
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .opacity(submitting ? 0 : 1)
                    .overlay { if submitting { ProgressView().tint(.white) } }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(!canSubmit)

            secondary
                .font(.subheadline)
                .buttonStyle(.borderless)
        }
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
    }

    private func submit() {
        guard canSubmit, !submitting else { return }
        submitting = true
        Task { @MainActor in
            defer { submitting = false }
            do {
                try await action()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
#endif
