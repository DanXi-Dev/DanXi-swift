#if os(iOS)
import CommonCrypto
import Foundation

/// The account center provisions the key after verifying the account's registered phone.
public actor OTPEnrollment {
    public enum Preparation {
        case loginCaptcha(Data)
        case mobile(String)
    }

    private let credential: Credential
    private let session = URLSession(configuration: .ephemeral)
    private var loginParameters: AuthenticationAPI.Parameters?
    private var mobile = ""
    private var puzzleToken: String?
    private var confirmedKey: OTPKey?
    private var importChallenge: (SecondaryAuthentication, UUID)?

    public init(account: String) throws {
        guard let current = CredentialStore.shared.credential, current.username == account else {
            throw CampusError.credentialNotFound
        }
        credential = current
    }

    deinit { session.invalidateAndCancel() }

    /// Return an image only if UIS needs another factor with this OTP.
    /// Only the generated code leaves the device, never the imported secret.
    public func importKey(_ input: String, imageCode: String = "") async throws -> Data? {
        let key = try OTPKey(input)
        let flow: SecondaryAuthentication
        let id: UUID
        if let pending = importChallenge, !imageCode.isEmpty {
            (flow, id) = pending
            importChallenge = nil
        } else {
            importChallenge = nil
            flow = SecondaryAuthentication(service: MyAPI.loginURL, credential: credential, configuration: .ephemeral)
            id = try await flow.beginKeyVerification().id
            if let image = try await flow.verificationImage(challenge: id, method: .otp) {
                importChallenge = (flow, id)
                return image
            }
        }
        guard case .authorized = try await flow.submit(challenge: id, method: .otp, code: key.code(), imageCode: imageCode),
              CredentialStore.shared.credential == credential else { throw SecondaryAuthentication.Failure.expired }
        try Task.checkCancellation()
        try OTPKeyStore.save(key, for: credential.username)
        return nil
    }

    public func prepare() async throws -> Preparation {
        let (parameters, image) = try await AuthenticationAPI.prepareCredentialCheck(username: credential.username, session: session)
        loginParameters = parameters
        if let image { return .loginCaptcha(image) }
        return try await signIn(imageCode: "")
    }

    public func signIn(imageCode: String) async throws -> Preparation {
        guard let loginParameters else { throw CampusError.loginFailed }
        guard try await AuthenticationAPI.finishCredentialCheck(username: credential.username, password: credential.password,
            parameters: loginParameters, verifyCode: imageCode, session: session) else { throw CampusError.invalidCredentials }
        let config = try await request("accountSecurity/getConfigurationByUser", ["code": "ucChangeOTP"])
        guard (config["value"] as? [String])?.contains("mobile") == true else {
            throw CampusError.authenticationMessage(
                String(localized: "This account can’t set up a one-time password by text message.", bundle: .module)
            )
        }
        let user = try await request("user/get")
        guard let values = user["valueMap"] as? [String: Any], let phone = values["mobile"] as? String, !phone.isEmpty else {
            throw CampusError.authenticationMessage(
                String(localized: "Add a phone number to your university account security settings first.", bundle: .module)
            )
        }
        mobile = phone.hasPrefix("{MSK}") ? String(phone.dropFirst(5)) : phone
        return .mobile(mobile)
    }

    public func requestSMS() async throws -> SecondaryAuthentication.CodeDelivery {
        let config = try await request("accountSecurity/getCaptchaConf", ["authType": "mobile"])
        guard let required = config["result"] as? Bool else { throw CampusError.loginFailed }
        if required { return .puzzle(try await refreshPuzzle()) }
        return try await sendSMS(captcha: nil)
    }

    public func refreshPuzzle() async throws -> SecondaryAuthentication.Puzzle {
        puzzleToken = nil
        let image = try await request("anonymous/getCaptcha")
        guard let token = image["token"] as? String,
              let background = image["originalImageBase64"] as? String, let backgroundData = Data(base64Encoded: background),
              let piece = image["jigsawImageBase64"] as? String, let pieceData = Data(base64Encoded: piece) else {
            throw CampusError.authenticationMessage(
                String(localized: "Could not load the verification puzzle.", bundle: .module)
            )
        }
        puzzleToken = token
        return .init(id: UUID(), background: backgroundData, piece: pieceData)
    }

    public func submitPuzzle(x: Int) async throws -> SecondaryAuthentication.CodeDelivery {
        guard let token = puzzleToken else { throw SecondaryAuthentication.Failure.expired }
        puzzleToken = nil
        let point = "{\"x\":\(x),\"y\":5}"
        let check = try await request("anonymous/checkCaptcha", ["pointJson": point, "token": token])
        guard check["result"] as? Bool == true else {
            throw CampusError.authenticationMessage(
                String(localized: "The puzzle piece is in the wrong position. Try a new puzzle.", bundle: .module)
            )
        }
        return try await sendSMS(captcha: token + "---" + point)
    }

    private func sendSMS(captcha: String?) async throws -> SecondaryAuthentication.CodeDelivery {
        let reply = try await request("accountSecurity/sendSecurityCode", ["authType": "mobile", "source": "resetOTP",
            "receiver": mobile, "captchaVerifycation": captcha as Any? ?? NSNull()])
        guard reply["result"] as? Bool == true else {
            throw CampusError.authenticationMessage(
                String(localized: "The university could not send the text message. Try again later.", bundle: .module)
            )
        }
        let interval = reply["intervalTime"] as? Int ?? 60
        return .sent(retryAt: Date().addingTimeInterval(Double(interval)))
    }

    public func bind(smsCode: String) async throws {
        // If only the local save failed, keep the server-confirmed key available for retry.
        if confirmedKey == nil {
            let encrypted = try Self.crypt(Data(smsCode.utf8), operation: CCOperation(kCCEncrypt))
            let verification = try await request("accountSecurity/verifySecurityCode",
                ["authType": "mobile", "securityCode": "{ENC}" + encrypted.base64EncodedString()])
            guard verification["result"] as? Bool != false, let token = verification["token"] as? String, !token.isEmpty else {
                throw CampusError.authenticationMessage(
                    String(localized: "The SMS code is invalid or has expired.", bundle: .module)
                )
            }
            let info = try await request("accountSecurity/getOTPInfo", ["token": token])
            guard let encoded = info["otpKey"] as? String, let ciphertext = Data(base64Encoded: encoded),
                  let secret = String(data: try Self.crypt(ciphertext, operation: CCOperation(kCCDecrypt)), encoding: .utf8) else {
                throw OTPKey.Failure.invalidKey
            }
            let key = try OTPKey(secret)
            let confirmation = try await request("accountSecurity/bindOtp", ["otpCode": key.code(), "token": token])
            guard confirmation["result"] as? Bool == true else {
                throw CampusError.authenticationMessage(
                    String(localized: "The one-time password couldn’t be verified. Check your device’s clock and try again.", bundle: .module)
                )
            }
            confirmedKey = key
        }
        guard let confirmedKey, CredentialStore.shared.credential == credential else { throw SecondaryAuthentication.Failure.expired }
        try OTPKeyStore.save(confirmedKey, for: credential.username)
        self.confirmedKey = nil
    }

    private func request(_ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        guard CredentialStore.shared.credential == credential else { throw SecondaryAuthentication.Failure.expired }
        let url = AuthenticationAPI.idURL.appendingPathComponent("api-uc/" + path)
        let request = try body.map { try constructJSONRequest(url, payload: $0) } ?? constructRequest(url)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CampusError.authenticationMessage(
                String(localized: "Your session has expired. Reopen the setup screen.", bundle: .module)
            )
        }
        return result
    }

    // AES-CBC/PKCS7 is the account center's wire format for securityCode and otpKey.
    private static func crypt(_ input: Data, operation: CCOperation) throws -> Data {
        let key = Array("EUhqeQx0aIOlqBudKGkI0mwfvG8i8iNS".utf8)
        let iv = Array("IqEaoB19Qz7HjD4H".utf8)
        let capacity = input.count + kCCBlockSizeAES128
        var output = [UInt8](repeating: 0, count: capacity)
        var count = 0
        let status = input.withUnsafeBytes { bytes in
            CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                    key, key.count, iv, bytes.baseAddress, input.count, &output, capacity, &count)
        }
        guard status == kCCSuccess else { throw OTPKey.Failure.invalidKey }
        return Data(output.prefix(count))
    }
}
#endif
