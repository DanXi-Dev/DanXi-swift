import Foundation

public enum UISMethod: String, CaseIterable, Identifiable, Sendable {
    case sms = "userAndSms", email = "userAndMail", otp = "userAndOtp", qr = "qr"
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .sms: return "短信验证码"
        case .email: return "邮箱验证码"
        case .otp: return "动态口令"
        case .qr: return "扫码认证"
        }
    }
}

public struct UISChallenge: Identifiable, Sendable {
    public let id: UUID
    public let methods: [UISMethod]
    /// Display exactly what the university returns, including any masking.
    /// These values are UI-only and must never enter diagnostics.
    public let mobile: String?
    public let email: String?
}

public enum UISStep: Sendable {
    case authorized(URL)
    case verification(UISChallenge)
}

public struct UISPuzzle: Identifiable, Sendable {
    public let id: UUID
    public let background: Data
    public let piece: Data
    // Official UIS coordinate space; UI scales it to its displayed width.
    public let width: Double = 310
    public let height: Double = 155
    public let pieceWidth: Double = 47
}

public enum UISCodeDelivery: Sendable {
    case puzzle(UISPuzzle)
    case sent(retryAt: Date)
    case cooldown(retryAt: Date)
}

public struct UISDiagnostic: Sendable {
    public enum Stage: String, Sendable { case methods, policy, puzzle, smsDelivery, emailDelivery, qrImage, verification }
    public let stage: Stage
    public let httpStatus: Int?
    public let resultCode: Int?
    public let errorCode: Int?
    public let elapsedMilliseconds: Int
}

public enum UISFailure: LocalizedError, Sendable {
    case incompatible(String), rejected(Int), deliveryRejected(Int, String), deliveryUncertain(Int), invalidQRImage, expired, busy, cancelled, missingMethod
    public var errorDescription: String? {
        switch self {
        case .incompatible(let phase): return "无法读取学校的认证响应，请重试（\(phase)）。"
        case .rejected(let code): return "学校未接受这次认证，请重新尝试（\(code)）。"
        case .deliveryRejected(let code, let message): return "验证码未发送：\(message)（\(code)）。"
        case .deliveryUncertain(let code): return "暂时无法确认验证码是否发出，请先查看短信或邮箱，稍后再试（\(code)）。"
        case .invalidQRImage: return "二维码图片无法显示，请刷新二维码后重试。"
        case .expired: return "本次认证已过期，请重新连接。"
        case .busy: return "认证正在处理中，请稍候。"
        case .cancelled: return "校园认证已取消。"
        case .missingMethod: return "学校没有为本次登录提供这种验证方式。"
        }
    }
}

struct UISPending {
    var id = UUID()
    var lck: String
    var entityID: String
    var chain: String
    var username: String
    var requestNumber: String?
    var methods: [UISMethod] = []
    var requestType = "chain_type"
    var methodChains: [String: String] = [:]

    /// With a restored SSO session, queryAuthMethods can start at additional
    /// verification rather than offer another username/password login.
    mutating func applyPolicy(_ value: [String: Any]) throws -> UISChallenge {
        guard let type = value["requestType"] as? String,
              ["policy_type", "supplement_type"].contains(type),
              let user = value["userName"] as? String, user == username,
              let number = UISProtocol.scalar(value["requestNumber"]), !number.isEmpty,
              let items = value["data"] as? [[String: Any]], !items.isEmpty,
              value["lck"] == nil || value["lck"] as? String == lck,
              value["entityId"] == nil || value["entityId"] as? String == entityID else {
            throw UISFailure.incompatible("verification policy")
        }
        var offered: [UISMethod] = []
        var chains: [String: String] = [:]
        // Match the official client: policies offer the first step of each
        // alternative chain; supplementation offers modules of the first chain.
        for item in type == "policy_type" ? items : Array(items.prefix(1)) {
            guard let codes = item["moduleCodes"] as? [String],
                  let code = item["authChainCode"] as? String, !code.isEmpty else {
                throw UISFailure.incompatible("verification policy chain")
            }
            for raw in type == "policy_type" ? Array(codes.prefix(1)) : codes {
                guard let method = UISMethod(rawValue: raw), !offered.contains(method) else { continue }
                offered.append(method); chains[raw] = code
            }
        }
        guard let first = offered.first, let firstChain = chains[first.rawValue] else { throw UISFailure.missingMethod }
        requestType = type; requestNumber = number; methods = offered
        methodChains = chains; chain = firstChain; id = UUID()
        return challenge(value)
    }

    mutating func applySecond(_ value: [String: Any]) throws -> UISChallenge {
        guard let codes = value["moduleCodes"] as? [String],
              let chain = value["authChainCode"] as? String, !chain.isEmpty,
              let user = value["userName"] as? String, user == username,
              let number = UISProtocol.scalar(value["requestNumber"]), !number.isEmpty else {
            throw UISFailure.incompatible("second factor")
        }
        let methods = codes.compactMap(UISMethod.init(rawValue:))
        guard !methods.isEmpty else { throw UISFailure.incompatible("verification method") }
        self.chain = chain; requestNumber = number; self.methods = methods; methodChains = [:]; id = UUID()
        return challenge(value)
    }

    private func challenge(_ value: [String: Any]) -> UISChallenge {
        func contact(_ field: String) -> String? {
            guard let text = value[field] as? String else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : String(trimmed.prefix(254))
        }
        return UISChallenge(id: id, methods: methods, mobile: contact("mobile"), email: contact("mail"))
    }

    func payload(module: String, fields: [String: Any]) -> [String: Any] {
        var value: [String: Any] = ["authModuleCode": module, "authChainCode": chain(for: module),
            "entityId": entityID, "requestType": requestType, "lck": lck, "authPara": fields]
        if let requestNumber { value["requestNumber"] = requestNumber }
        return value
    }

    func chain(for module: String) -> String { methodChains[module] ?? chain }
}
