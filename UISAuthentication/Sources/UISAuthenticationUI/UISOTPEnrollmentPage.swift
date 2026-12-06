#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import CoreImage
import WebKit
import UISAuthentication

struct UISOTPEnrollmentPage: View {
    let account: String
    let didSave: () -> Void
    @StateObject private var page = EnrollmentBrowser()
    @State private var notice: String?

    var body: some View {
        VStack(spacing: 0) {
            if page.progress < 1 && page.loadError == nil {
                ProgressView(value: page.progress).progressViewStyle(.linear)
            }
            if let failure = page.loadError {
                Text(failure).foregroundStyle(.secondary).padding()
                Button("重新载入") { page.start() }
            }
            EnrollmentWebView(browser: page)
            if page.isAccountSecurity {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if let key = page.key {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            LabeledContent("确认口令", value: key.code(at: tick.date)).monospacedDigit()
                        }
                        HStack {
                            Button("回填口令") { Task { await page.fill(useFocusedField: true) } }
                            Spacer()
                            Button("学校已确认，保存") {
                                do {
                                    try UISAuthenticatorStore.save(key, for: account)
                                    didSave()
                                } catch { notice = error.localizedDescription }
                            }
                        }
                    } else {
                        Text("在网页中选择「动态口令 → 管理」。将绑定二维码或选中的设置密钥拖到这里，也可以复制后粘贴。")
                            .font(.footnote)
                        PasteButton(supportedContentTypes: [.image, .plainText]) { providers in
                            guard let provider = providers.first else { return }
                            page.importSelection(provider)
                        }
                    }
                    if let message = notice ?? page.message { Text(message).font(.footnote) }
                }
                .padding().privacySensitive()
                .onDrop(of: [.image, .plainText], isTargeted: nil) { providers in
                    guard page.key == nil, let provider = providers.first else { return false }
                    page.importSelection(provider)
                    return true
                }
            }
        }
        .navigationTitle(account)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack {
                    Text("复旦动态口令").font(.headline)
                    Text(page.host ?? "id.fudan.edu.cn").font(.caption)
                }
            }
        }
    }
}

private struct EnrollmentWebView: UIViewRepresentable {
    let browser: EnrollmentBrowser
    func makeUIView(context: Context) -> WKWebView { browser.start(); return browser.web }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: ()) { view.stopLoading() }
}

@MainActor
final class EnrollmentBrowser: NSObject, ObservableObject, WKNavigationDelegate {
    static let startURL = URL(string: "https://id.fudan.edu.cn/uc/#/pc/userCenter/accountSecurity")!
    let web: WKWebView
    @Published private(set) var progress = 0.0
    @Published private(set) var loadError: String?
    @Published private(set) var key: UISAuthenticatorKey?
    @Published private(set) var host: String?
    @Published private(set) var isAccountSecurity = false
    @Published private(set) var message: String?
    private var observations: [NSKeyValueObservation] = []
    private var importID = UUID()

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        observations = [
            web.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.progress = self.web.estimatedProgress
                }
            },
            web.observe(\.url, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.updateLocation() }
            }
        ]
    }

    func start() { loadError = nil; web.load(URLRequest(url: Self.startURL)) }

    static func isSchoolURL(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return ["id.fudan.edu.cn", "uis.fudan.edu.cn"].contains(url.host?.lowercased())
    }

    static func isBindingURL(_ url: URL?) -> Bool {
        isSchoolURL(url) && url?.host?.lowercased() == startURL.host && url?.path == startURL.path &&
            url?.fragment?.components(separatedBy: "?").first == startURL.fragment
    }

    private func updateLocation() {
        host = web.url?.host
        isAccountSecurity = Self.isBindingURL(web.url)
        if !isAccountSecurity { clearPending() }
    }

    private func clearPending() {
        importID = UUID()
        key = nil
        message = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        if url?.scheme == "otpauth" {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated, action.sourceFrame.isMainFrame,
               action.sourceFrame.securityOrigin.protocol == "https",
               action.sourceFrame.securityOrigin.host == Self.startURL.host, Self.isBindingURL(webView.url),
               let value = url?.absoluteString { accept(value) }
            return
        }
        guard Self.isSchoolURL(url) else { decisionHandler(.cancel); return }
        if action.targetFrame == nil {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated { webView.load(action.request) }
        } else { decisionHandler(.allow) }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isAccountSecurity = false
        loadError = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { updateLocation() }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
        // WebKit also reports deliberate navigation-policy cancellations as error 102.
        if failure.domain == "WebKitErrorDomain" && failure.code == 102 { return }
        loadError = "学校页面加载失败，请重试。"
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        clearPending()
        isAccountSecurity = false
        loadError = "学校页面已关闭，请重新载入。"
    }

    func importSelection(_ provider: NSItemProvider) {
        let id = UUID()
        importID = id
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
                let value = data.flatMap(Self.provisioningCode(in:))
                Task { @MainActor in self?.acceptSelection(value, id: id) }
            }
        } else {
            provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
                let value = object as? String
                Task { @MainActor in self?.acceptSelection(value, id: id) }
            }
        }
    }

    nonisolated static func provisioningCode(in data: Data) -> String? {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return nil }
        let values = Set(detector.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }.filter {
            $0.lowercased().hasPrefix("otpauth://totp/")
        })
        return values.count == 1 ? values.first : nil
    }

    private func acceptSelection(_ value: String?, id: UUID) {
        guard importID == id, Self.isBindingURL(web.url) else { return }
        guard let value else { message = "未识别到绑定二维码，请复制学校显示的设置密钥。"; return }
        accept(value)
    }

    private func accept(_ value: String) {
        do {
            key = try UISAuthenticatorKey(value)
            importID = UUID()
            Task { await fill(useFocusedField: false) }
        } catch { message = error.localizedDescription }
    }

    func fill(useFocusedField: Bool) async {
        guard Self.isBindingURL(web.url), let key else { return }
        let id = importID
        let filled = try? await web.callAsyncJavaScript("""
            if (location.origin !== origin || location.pathname.replace(/\\/$/, '') !== path.replace(/\\/$/, '') ||
                location.hash.split('?')[0] !== fragment) return false;
            const usable = e => e instanceof HTMLInputElement && ['text','tel','number'].includes(e.type) &&
                !e.readOnly && !e.disabled && e.getClientRects().length > 0;
            const fields = Array.from(document.querySelectorAll('input[autocomplete="one-time-code"]')).filter(usable);
            const active = document.activeElement;
            const field = useFocusedField && usable(active) ? active : fields.length === 1 ? fields[0] : null;
            if (!field) return false;
            Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(field, code);
            field.dispatchEvent(new Event('input', {bubbles:true}));
            field.dispatchEvent(new Event('change', {bubbles:true}));
            return true;
            """, arguments: ["origin": "https://id.fudan.edu.cn", "path": Self.startURL.path,
                             "fragment": "#" + (Self.startURL.fragment ?? ""), "code": key.code(),
                             "useFocusedField": useFocusedField],
            in: nil, contentWorld: .defaultClient)
        guard id == importID, Self.isBindingURL(web.url) else { return }
        message = (filled as? Bool) == true ? "已填入口令，请在学校页面确认绑定。" :
            "请先点网页中的动态口令输入框，再点「回填口令」。"
    }
}
#endif
