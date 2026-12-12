#if os(iOS)
import SwiftUI
import FudanKit
import CoreImage.CIFilterBuiltins
import LocalAuthentication
#if !targetEnvironment(macCatalyst)
import AVFoundation
import VisionKit
#endif

struct OTPImportSection: View {
    @Binding var input: String
    @Binding var error: String?
    @State private var scanned = false
    @State private var scanning = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    SecureField("粘贴或输入密钥", text: Binding(get: { input }, set: { setInput($0) }))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .privacySensitive()
                    PasteButton(payloadType: String.self) { values in
                        if let value = values.first { setInput(value) }
                    }
                    .labelStyle(.titleOnly)
                    .controlSize(.small)
                }.frame(minHeight: 52)
                #if !targetEnvironment(macCatalyst)
                if DataScannerViewController.isSupported {
                    Divider()
                    Button {
                        Task {
                            guard await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable else {
                                error = "无法使用相机，请检查相机权限或手动输入密钥。"
                                return
                            }
                            scanning = true
                        }
                    } label: {
                        Label(scanned ? "重新扫描" : "扫描绑定二维码", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                            .contentShape(Rectangle())
                    }.buttonStyle(.borderless)
                }
                #endif
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        } header: { Text("TOTP 密钥") } footer: {
            if scanned {
                Label("已识别绑定二维码", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Text("请勿输入六位动态口令。")
            }
        }
        #if !targetEnvironment(macCatalyst)
        .sheet(isPresented: $scanning) {
            NavigationStack {
                OTPScanner { value in
                    scanning = false
                    guard let value else { error = "无法扫描二维码，请手动输入密钥。"; return }
                    do {
                        _ = try OTPKey(value)
                        setInput(value)
                        scanned = true
                    } catch { self.error = error.localizedDescription }
                }
                .navigationTitle("扫描绑定二维码")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { scanning = false } } }
            }
        }
        #endif
    }

    private func setInput(_ value: String) {
        scanned = false
        error = nil
        input = value
    }
}

#if !targetEnvironment(macCatalyst)
private struct OTPScanner: UIViewControllerRepresentable {
    let completion: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        let coordinator = context.coordinator
        scanner.delegate = coordinator
        Task { @MainActor in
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
                if let value = item.payloadStringValue {
                    finish(scanner, value: value)
                    return
                }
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

struct OTPExportSection: View {
    let key: OTPKey
    let account: String
    @State private var copied = false

    static func authorize(account: String) async throws -> OTPKey {
        let context = LAContext()
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "导出校园动态口令密钥"),
              CredentialStore.shared.credential?.username == account,
              let key = try OTPKeyStore.load(for: account) else { throw CampusError.credentialNotFound }
        return key
    }

    private var qr: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(key.provisioningURL(account: account).utf8)
        guard let image = filter.outputImage else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }

    var body: some View {
        Section {
            VStack(spacing: 0) {
                if let qr {
                    Image(decorative: qr, scale: 1)
                        .interpolation(.none).resizable().scaledToFit()
                        .frame(width: 172, height: 172).padding(12).background(.white)
                        .padding(.vertical, 8)
                    Divider()
                }
                HStack {
                    Text("设置密钥").fixedSize()
                    Spacer(minLength: 0)
                    Text(key.base32Secret).font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    Button {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": key.base32Secret]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
                        copied = true
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .foregroundStyle(.secondary).frame(width: 44, height: 44)
                    }.buttonStyle(.plain).accessibilityLabel(copied ? "已复制" : "复制密钥")
                }.frame(minHeight: 52)
            }
            .privacySensitive()
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        } footer: { Text("请勿向他人展示二维码或密钥。") }
    }
}
#endif
