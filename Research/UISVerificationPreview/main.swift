import UIKit
import SwiftUI
import CoreImage.CIFilterBuiltins
@testable import UISAuthentication
import UISAuthenticationUI

// Simulator-only UI regression fixture. Never linked into or installed as Danta.
// No sockets, account credentials, SMS delivery or university authentication.
@MainActor final class PreviewApp: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Preview", sessionRole: session.role)
        configuration.delegateClass = PreviewScene.self
        return configuration
    }
}
@MainActor final class PreviewScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let qr = CommandLine.arguments.contains("--qr")
        var pending = UISPending(lck: "preview", entityID: "preview", chain: "preview", username: "preview")
        let challenge = try! pending.applySecond(["moduleCodes": qr ? ["qr"] : ["userAndSms"],
            "authChainCode": "preview", "userName": "preview", "requestNumber": 1, "mobile": "138****1234"])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PreviewProtocol.self]
        let flow = UISAuthorization(configuration: configuration, pending: pending)
        let view = UISVerificationView(flow: flow, challenge: challenge, onComplete: { _ in }, onCancel: { })
        window = UIWindow(windowScene: scene)
        window?.rootViewController = UIHostingController(rootView: view.preferredColorScheme(.dark))
        window?.makeKeyAndVisible()
    }
}
final class PreviewProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // Keep the QR waiting state visible without transmitting its token.
        if request.url!.path.hasSuffix("authExecute") { return }
        var object: [String: Any] = ["code": "200", "result": false]
        if request.url!.path.hasSuffix("getAuthQr") {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data("DanXi UI regression fixture - not a login code".utf8)
            let output = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 7, y: 7))
            let image = CIContext().createCGImage(output, from: output.extent)!
            let data = UIImage(cgImage: image).pngData()!
            object = ["code": "200", "data": ["qrMsg": "data:image/png;base64," + data.base64EncodedString(), "qrToken": "preview"]]
        }
        let data = try! JSONSerialization.data(withJSONObject: object)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}
UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(PreviewApp.self))
