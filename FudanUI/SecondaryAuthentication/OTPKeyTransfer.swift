#if os(iOS)
import SwiftUI
import FudanKit
import ViewUtils
import CoreImage.CIFilterBuiltins
import LocalAuthentication
#if !targetEnvironment(macCatalyst)
import AVFoundation
import VisionKit
#endif

struct OTPImportView: View {
    let account: String
    let onBound: () -> Void
    @State private var challenge: (flow: OTPEnrollment, image: Data)?
    @State private var input = ""
    @State private var scanned = false
    @State private var scanning = false
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool

    // Match the diameter and spacing of SecureField’s body-size password dots.
    @ScaledMetric(relativeTo: .body) private var dotSize: CGFloat = 7.33

    var body: some View {
        Form {
            keySection
        }
        .disabled(busy || challenge != nil)
        .accessibilityHidden(challenge != nil)
        .navigationTitle(String(localized: "Import Existing Key", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if let challenge {
                OTPImageCodePrompt(image: challenge.image) { answer in
                    self.challenge = nil
                    if let answer { save(flow: challenge.flow, answer: answer) }
                }
            }
        }
        .alert(String(localized: "Error", bundle: .module), isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button(String(localized: "OK", bundle: .module), role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        #if !targetEnvironment(macCatalyst)
        // Present from the form. Presenting from its section can dismiss the enclosing OTP sheet.
        .fullScreenCover(isPresented: $scanning) {
            OTPScanView { value in
                guard scanning else { return }
                setInput(value, scanned: true)
            }
        }
        #endif
        .navigationBarBackButtonHidden(busy || challenge != nil)
        .interactiveDismissDisabled(busy || challenge != nil)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy {
                    ProgressView()
                } else {
                    Button(String(localized: "Save", bundle: .module)) { save() }
                        .bold()
                        .disabled(challenge != nil || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func save(flow: OTPEnrollment? = nil, answer: String = "") {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let enrollment = try flow ?? OTPEnrollment(account: account)
                if let image = try await enrollment.importKey(input, imageCode: answer) {
                    challenge = (enrollment, image)
                } else {
                    onBound()
                }
            } catch {
                self.error = verificationErrorMessage(error)
            }
        }
    }

    private var keySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 0) {
                keyEntry
                    .disabled(scanning)
                #if !targetEnvironment(macCatalyst)
                if DataScannerViewController.isSupported {
                    Divider().padding(.trailing, 8)
                    Button {
                        Task {
                            guard await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable else {
                                error = String(localized: "Camera unavailable. Check camera access or enter the key manually.", bundle: .module)
                                return
                            }
                            scanning = true
                        }
                    } label: {
                        let title = scanned
                            ? String(localized: "Scan Again", bundle: .module)
                            : String(localized: "Scan QR Code", bundle: .module)
                        Label(title, systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                            .contentShape(Rectangle())
                    }.buttonStyle(.borderless)
                }
                #endif
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
        } footer: {
            if scanned {
                Label(String(localized: "QR code recognized", bundle: .module), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Text("Enter the setup key or scan the QR code used to set up one-time passwords for your Fudan account.", bundle: .module)
            }
        }
    }

    private var keyEntry: some View {
        let compact = !focused && !input.isEmpty
        return HStack(spacing: 16) {
            Image(systemName: "key.horizontal")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            SecureField(String(localized: "Paste or enter your key", bundle: .module), text: Binding(get: { input }, set: { setInput($0) }))
                .focused($focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .foregroundStyle(compact ? Color.clear : .primary)
                .overlay {
                    if compact {
                        GeometryReader { field in
                            let step = dotSize * 1.4
                            let count = min(input.count, Int(field.size.width / step))
                            HStack(spacing: 0) {
                                ForEach(0..<count, id: \.self) { _ in
                                    Circle().frame(width: step, height: dotSize)
                                }
                            }
                            .frame(maxHeight: .infinity)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .privacySensitive()
            PasteButton(payloadType: String.self) { values in
                guard let value = values.first else { return }
                setInput(value)
                focused = false
            }
            .labelStyle(.titleOnly)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .fixedSize()
        }
        .padding(.vertical, 8)
        .frame(minHeight: 52)
    }

    private func setInput(_ value: String, scanned: Bool = false) {
        self.scanned = scanned
        error = nil
        input = value
    }
}

private struct OTPImageCodePrompt: View {
    let image: Data
    let finish: (String?) -> Void
    @State private var code = ""
    @FocusState private var focused: Bool

    private var answer: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
            VStack(spacing: 16) {
                Text("Image Code", bundle: .module).font(.headline)
                NativeImage(data: image).frame(height: 54)
                TextField(String(localized: "Image Code", bundle: .module), text: $code)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit { if !answer.isEmpty { finish(answer) } }
                HStack {
                    Button(role: .cancel) { finish(nil) } label: {
                        Text("Cancel", bundle: .module).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button { finish(answer) } label: {
                        Text("Verify", bundle: .module).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(answer.isEmpty)
                }
            }
            .padding(20)
            .frame(maxWidth: 320)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
            .padding(.horizontal)
            .accessibilityAddTraits(.isModal)
            .onAppear { focused = true }
        }
    }
}

#if !targetEnvironment(macCatalyst)
private struct OTPScanView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var scanError: String?
    @State private var scanID = UUID()
    let onRecognized: (String) -> Void

    var body: some View {
        NavigationStack {
            OTPScanner(completion: handleScan)
                .id(scanID)
                .navigationTitle(String(localized: "Scan QR Code", bundle: .module))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            dismiss()
                        } label: {
                            Label(String(localized: "Close", bundle: .module), systemImage: "xmark")
                        }
                        .labelStyle(.iconOnly)
                    }
                }
        }
        .alert(String(localized: "Error", bundle: .module), isPresented: Binding(
            get: { scanError != nil }, set: { if !$0 { scanError = nil } }
        )) {
            Button(String(localized: "Close", bundle: .module), role: .cancel) { dismiss() }
            Button(String(localized: "Scan Again", bundle: .module)) { scanID = UUID() }
        } message: {
            Text(scanError ?? "")
        }
    }

    private func handleScan(_ value: String?) {
        guard let value else {
            scanError = String(localized: "Could not scan the QR code. Enter the key manually.", bundle: .module)
            return
        }
        do {
            _ = try OTPKey(value)
            onRecognized(value)
            dismiss()
        } catch {
            scanError = error.localizedDescription
        }
    }
}

private struct OTPScanner: UIViewControllerRepresentable {
    let completion: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        let coordinator = context.coordinator
        scanner.delegate = coordinator
        Task { @MainActor in
            guard coordinator.completion != nil else { return }
            do { try scanner.startScanning() }
            catch { coordinator.finish(scanner, value: nil) }
        }
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        coordinator.completion = nil
        controller.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var completion: ((String?) -> Void)?
        init(_ completion: @escaping (String?) -> Void) { self.completion = completion }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let item) in items {
                finish(scanner, value: item.payloadStringValue)
                return
            }
        }

        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(scanner, value: nil)
        }

        func finish(_ scanner: DataScannerViewController, value: String?) {
            let callback = completion
            completion = nil
            scanner.stopScanning()
            callback?(value)
        }
    }
}
#endif

struct OTPExportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var authentication: LAContext?
    @State private var revealed = false
    let account: String

    var body: some View {
        AsyncContentView(animation: .default) {
            try await load()
        } content: { key in
            if let key {
                Form {
                    if scenePhase == .active {
                        OTPExportSection(secret: key.secret, qr: key.qr)
                            .onAppear { revealed = true }
                    }
                }
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .navigationTitle(String(localized: "Export Key", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { authentication?.invalidate() }
        .onChange(of: scenePhase) { phase in
            // Face ID can temporarily make the scene inactive before the key is shown.
            if phase == .background || (phase == .inactive && revealed) {
                dismiss()
            }
        }
    }

    @MainActor private func load() async throws -> ExportedKey? {
        let context = LAContext()
        authentication = context
        defer { authentication = nil }
        let reason = String(localized: "Verify your identity to export the key.", bundle: .module)
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { return nil }
        } catch let error as LAError where [.userCancel, .systemCancel, .appCancel].contains(error.code) {
            return nil
        }
        guard CredentialStore.shared.credential?.username == account else { throw CampusError.credentialNotFound }
        let result = try await ExportedKey.load(account: account)
        guard CredentialStore.shared.credential?.username == account else { throw CampusError.credentialNotFound }
        return result
    }

    private struct ExportedKey: Sendable {
        let secret: String
        let qr: CGImage?

        nonisolated static func load(account: String) async throws -> Self {
            guard let key = try OTPKeyStore.load(for: account) else { throw CampusError.credentialNotFound }
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(key.provisioningURL(account: account).utf8)
            let qr = filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
            return Self(secret: key.base32Secret, qr: qr)
        }
    }
}

private struct OTPExportSection: View {
    let secret: String
    let qr: CGImage?
    @State private var copied = false

    private var formattedSecret: String {
        var result = ""
        for (index, character) in secret.enumerated() {
            if index > 0, index.isMultiple(of: 4) {
                result += index.isMultiple(of: 16) ? "\n" : " "
            }
            result.append(character)
        }
        return result
    }

    var body: some View {
        Section {
            VStack(spacing: 0) {
                if let qr {
                    Image(decorative: qr, scale: 1)
                        .interpolation(.none).resizable().scaledToFit()
                        .frame(maxWidth: 196)
                        .padding(16)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16))
                        .padding(.vertical, 20)
                    Divider()
                }
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Key", bundle: .module)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(formattedSecret)
                            .font(.system(.body, design: .monospaced))
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(secret)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": secret]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
                        copied = true
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .foregroundStyle(.secondary).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        copied = false
                    }
                    .accessibilityLabel(copied
                        ? String(localized: "Copied", bundle: .module)
                        : String(localized: "Copy Key", bundle: .module))
                }
                .padding(.vertical, 16)
            }
            .privacySensitive()
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        } footer: { Text("Keep this QR code and key private.", bundle: .module) }
    }
}
#endif
