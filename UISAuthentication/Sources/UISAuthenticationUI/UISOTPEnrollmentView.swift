#if os(iOS)
import SwiftUI
import UISAuthentication
#if !targetEnvironment(macCatalyst)
import AVFoundation
import VisionKit
#endif

public struct UISOTPEnrollmentButton: View {
    private let account: String
    private let onChange: () -> Void
    @State private var isPresented = false

    public init(account: String, onChange: @escaping () -> Void = {}) {
        self.account = account
        self.onChange = onChange
    }

    public var body: some View {
        Button { isPresented = true } label: {
            Label("校园动态口令", systemImage: "key.horizontal")
        }
        .accessibilityIdentifier("open-otp-enrollment")
        .sheet(isPresented: $isPresented, onDismiss: onChange) {
            UISOTPEnrollmentView(account: account).id(account)
        }
    }
}

public struct UISOTPEnrollmentView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var input = ""
    @State private var pending: UISAuthenticatorKey?
    @State private var savedKey: UISAuthenticatorKey?
    #if !targetEnvironment(macCatalyst)
    @State private var scanning = false
    #endif
    @State private var showRemove = false
    @State private var error: String?
    private let account: String

    public init(account: String) { self.account = account }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("校园账号", value: account).privacySensitive()
                    if let savedKey, pending == nil {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            LabeledContent("当前动态口令", value: savedKey.code(at: tick.date))
                                .monospacedDigit().privacySensitive()
                                .accessibilityIdentifier("saved-otp-code")
                        }
                        Button("移除本机口令", role: .destructive) { showRemove = true }
                            .accessibilityIdentifier("remove-local-otp")
                    }
                }
                if let pending {
                    Section {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            Text(pending.code(at: tick.date))
                                .font(.title.monospacedDigit()).privacySensitive()
                        }
                        Button("学校已确认，在本机保存") {
                            do {
                                try UISAuthenticatorStore.save(pending, for: account)
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                        Button("重新输入", role: .cancel) { self.pending = nil; error = nil }
                    } header: { Text("确认绑定") } footer: {
                        Text("将上方口令输入电脑上的复旦账号安全页。看到学校提示绑定成功后，再保存到此账号。")
                    }
                } else {
                    Section {
                        NavigationLink {
                            UISOTPEnrollmentPage(account: account, didSave: { dismiss() })
                        } label: {
                            Label("在此手机绑定", systemImage: "iphone")
                        }
                        ShareLink(item: URL(string: "https://id.fudan.edu.cn/uc/#/pc/userCenter/accountSecurity")!) {
                            Label("分享电脑版账号安全页", systemImage: "square.and.arrow.up")
                        }
                        #if !targetEnvironment(macCatalyst)
                        if DataScannerViewController.isSupported {
                            Button { scanning = true } label: {
                                Label("扫描电脑上的绑定二维码", systemImage: "qrcode.viewfinder")
                            }
                        }
                        #endif
                        SecureField("或输入学校显示的设置密钥", text: $input)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                        Button("生成确认口令") { importKey(input) }
                            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } header: { Text(savedKey != nil ? "更换本机口令" : "绑定动态口令") } footer: {
                        Text("也可用电脑打开账号安全页，再在这里扫码或输入设置密钥。")
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("校园动态口令")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.accessibilityIdentifier("close-enrollment")
                }
            }
            .task {
                do { savedKey = try UISAuthenticatorStore.load(for: account) }
                catch { self.error = error.localizedDescription }
            }
            .confirmationDialog("移除此设备保存的动态口令？", isPresented: $showRemove) {
                Button("确认移除", role: .destructive) {
                    do { try UISAuthenticatorStore.remove(for: account); savedKey = nil; error = nil }
                    catch { self.error = error.localizedDescription }
                }
            } message: { Text("学校账号的绑定将保留。") }
            #if !targetEnvironment(macCatalyst)
            .sheet(isPresented: $scanning) {
                ScannerSheet { value in
                    scanning = false
                    if let value { importKey(value) }
                }
            }
            #endif
        }
        .overlay {
            if scenePhase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() }
        }
    }

    private func importKey(_ value: String) {
        do {
            pending = try UISAuthenticatorKey(value)
            input = ""
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

#if !targetEnvironment(macCatalyst)
private struct ScannerSheet: View {
    let finish: (String?) -> Void
    @State private var authorized = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if failed {
                    Text("相机暂不可用。可以关闭扫码，手动输入设置密钥。").padding()
                } else if authorized {
                    QRScanner(scanned: finish, failed: { failed = true })
                } else {
                    ProgressView("正在打开相机")
                }
            }
            .navigationTitle("扫描动态口令二维码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { finish(nil) } }
            .task {
                let allowed = await AVCaptureDevice.requestAccess(for: .video)
                authorized = allowed && DataScannerViewController.isAvailable
                failed = !authorized
            }
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let scanned: (String?) -> Void
    let failed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(scanned: scanned, failed: failed) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                  isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        guard !controller.isScanning, !context.coordinator.finished else { return }
        do { try controller.startScanning() }
        catch { context.coordinator.finished = true; DispatchQueue.main.async { failed() } }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        coordinator.finished = true
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let scanned: (String?) -> Void
        let failed: () -> Void
        var finished = false

        init(scanned: @escaping (String?) -> Void, failed: @escaping () -> Void) {
            self.scanned = scanned
            self.failed = failed
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !finished else { return }
            for item in addedItems {
                if case .barcode(let barcode) = item, let value = barcode.payloadStringValue {
                    finished = true
                    scanner.stopScanning()
                    scanned(value)
                    return
                }
            }
        }

        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            guard !finished else { return }
            finished = true
            failed()
        }
    }
}
#endif
#endif
