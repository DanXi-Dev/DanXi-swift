#if os(iOS)
import UIKit
import XCTest
import CoreImage.CIFilterBuiltins
@testable import UISAuthenticationUI

@MainActor
final class EnrollmentBrowserTests: XCTestCase {
    private let fixture = "otpauth://totp/fixture?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"

    func testOnlyUniversitySecurityPageCanReceiveCodes() {
        XCTAssertTrue(EnrollmentBrowser.isBindingURL(EnrollmentBrowser.startURL))
        for value in ["https://id.fudan.edu.cn.evil.invalid/uc/#/pc/userCenter/accountSecurity",
                      "http://id.fudan.edu.cn/uc/#/pc/userCenter/accountSecurity",
                      "https://id.fudan.edu.cn:444/uc/#/pc/userCenter/accountSecurity",
                      "https://uis.fudan.edu.cn/uc/#/pc/userCenter/accountSecurity",
                      "https://id.fudan.edu.cn/uc/#/login"] {
            XCTAssertFalse(EnrollmentBrowser.isBindingURL(URL(string: value)))
        }
    }

    func testRecognizesExplicitlySelectedProvisioningQR() throws {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(fixture.utf8)
        let output = try XCTUnwrap(filter.outputImage).transformed(by: .init(scaleX: 9, y: 9))
        let rect = output.extent.insetBy(dx: -36, dy: -36)
        let padded = output.composited(over: CIImage(color: .white).cropped(to: rect))
        let image = try XCTUnwrap(CIContext().createCGImage(padded, from: rect))
        let data = try XCTUnwrap(UIImage(cgImage: image).pngData())
        XCTAssertEqual(EnrollmentBrowser.provisioningCode(in: data), fixture)
    }

    func testImportFillsOnlyTheOTPFieldAndDoesNotSubmit() async throws {
        let browser = EnrollmentBrowser()
        browser.web.navigationDelegate = nil
        browser.web.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        browser.web.loadHTMLString("""
            <form onsubmit="document.body.dataset.submitted='yes'; return false">
              <input id="phone" type="tel"><input id="otp" autocomplete="one-time-code">
            </form>
            """, baseURL: EnrollmentBrowser.startURL)
        for _ in 0..<150 {
            if browser.isAccountSecurity,
               (try? await browser.web.evaluateJavaScript("!!document.querySelector('#otp')") as? Bool) == true { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(browser.isAccountSecurity)
        _ = try await browser.web.evaluateJavaScript("document.querySelector('#phone').focus(); true")
        browser.importSelection(NSItemProvider(object: fixture as NSString))
        for _ in 0..<100 {
            if browser.message != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let ok = try await browser.web.evaluateJavaScript("""
            /^\\d{6}$/.test(document.querySelector('#otp').value) &&
            document.querySelector('#phone').value === '' && !document.body.dataset.submitted
            """)
        XCTAssertEqual(ok as? Bool, true)
    }
}
#endif
