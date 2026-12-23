import Foundation

extension SecondaryAuthentication {
    public enum Method: String, CaseIterable, Identifiable, Sendable {
        case sms = "userAndSms", email = "userAndMail", otp = "userAndOtp", qr = "qr"
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .sms: return String(localized: "SMS Code", bundle: .module)
            case .email: return String(localized: "Email Code", bundle: .module)
            case .otp: return String(localized: "One-Time Password", bundle: .module)
            case .qr: return String(localized: "QR Code", bundle: .module)
            }
        }
    }

    public struct Challenge: Identifiable, Sendable {
        public let id: UUID
        public let methods: [Method]
        /// Display exactly what the university returns, including any masking.
        /// These values are UI-only and must never enter diagnostics.
        public let mobile: String?
        public let email: String?
    }

    public enum Step: Sendable {
        case authorized
        case verification(Challenge)
    }

    public struct Puzzle: Identifiable, Sendable {
        public let id: UUID
        public let background: Data
        public let piece: Data
        // Official UIS coordinate space; UI scales it to its displayed width.
        public let width: Double = 310
        public let height: Double = 155
        public let pieceWidth: Double = 47
    }

    public enum CodeDelivery: Sendable {
        case puzzle(Puzzle)
        case sent(retryAt: Date)
        case cooldown(retryAt: Date)
    }

    public enum Failure: LocalizedError, Sendable {
        case incompatible(String), rejected(Int), deliveryRejected(Int, String), deliveryUncertain(Int), invalidQRImage, expired, busy, cancelled, missingMethod
        public var errorDescription: String? {
            switch self {
            case .incompatible(let phase):
                return String(localized: "Could not read the authentication response. Try again (\(phase)).", bundle: .module)
            case .rejected(let code):
                return String(localized: "Verification failed. Try again (\(String(code))).", bundle: .module)
            case .deliveryRejected(let code, let message):
                return String(localized: "Code not sent: \(message) (\(String(code))).", bundle: .module)
            case .deliveryUncertain(let code):
                return String(localized: "Delivery could not be confirmed. Check your messages or email before trying again (\(String(code))).", bundle: .module)
            case .invalidQRImage:
                return String(localized: "Could not display the QR code. Refresh it and try again.", bundle: .module)
            case .expired:
                return String(localized: "Verification has expired. Please reconnect.", bundle: .module)
            case .busy:
                return String(localized: "Verification is in progress. Please wait.", bundle: .module)
            case .cancelled:
                return String(localized: "Campus verification was canceled.", bundle: .module)
            case .missingMethod:
                return String(localized: "This verification method is unavailable for this sign-in.", bundle: .module)
            }
        }
    }

    struct PendingChallenge {
        var id = UUID()
        var lck: String
        var entityID: String
        var chain: String
        var username: String
        var requestNumber: String?
        var methods: [Method] = []
        var requestType = "chain_type"
        var methodChains: [String: String] = [:]

        static func scalar(_ value: Any?) -> String? {
            if let number = value as? NSNumber { return number.stringValue }
            return value as? String
        }

        /// With a restored SSO session, queryAuthMethods can start at additional
        /// verification rather than offer another username/password login.
        mutating func applyPolicy(_ value: [String: Any]) throws -> Challenge {
            guard let type = value["requestType"] as? String,
                  ["policy_type", "supplement_type"].contains(type),
                  let user = value["userName"] as? String, user == username,
                  let number = Self.scalar(value["requestNumber"]), !number.isEmpty,
                  let items = value["data"] as? [[String: Any]], !items.isEmpty,
                  value["lck"] == nil || value["lck"] as? String == lck,
                  value["entityId"] == nil || value["entityId"] as? String == entityID else {
                throw Failure.incompatible(String(localized: "verification policy", bundle: .module))
            }
            var offered: [Method] = []
            var chains: [String: String] = [:]
            // Match the official client: policies offer the first step of each
            // alternative chain; supplementation offers modules of the first chain.
            for item in type == "policy_type" ? items : Array(items.prefix(1)) {
                guard let codes = item["moduleCodes"] as? [String],
                      let code = item["authChainCode"] as? String, !code.isEmpty else {
                    throw Failure.incompatible(String(localized: "verification policy chain", bundle: .module))
                }
                for raw in type == "policy_type" ? Array(codes.prefix(1)) : codes {
                    guard let method = Method(rawValue: raw), !offered.contains(method) else { continue }
                    offered.append(method); chains[raw] = code
                }
            }
            guard let first = offered.first, let firstChain = chains[first.rawValue] else { throw Failure.missingMethod }
            requestType = type; requestNumber = number; methods = offered
            methodChains = chains; chain = firstChain; id = UUID()
            return challenge(value)
        }

        mutating func applySecond(_ value: [String: Any]) throws -> Challenge {
            guard let codes = value["moduleCodes"] as? [String],
                  let chain = value["authChainCode"] as? String, !chain.isEmpty,
                  let user = value["userName"] as? String, user == username,
                  let number = Self.scalar(value["requestNumber"]), !number.isEmpty else {
                throw Failure.incompatible(String(localized: "second factor", bundle: .module))
            }
            let methods = codes.compactMap(Method.init(rawValue:))
            guard !methods.isEmpty else {
                throw Failure.incompatible(String(localized: "verification method", bundle: .module))
            }
            self.chain = chain; requestNumber = number; self.methods = methods; methodChains = [:]; id = UUID()
            return challenge(value)
        }

        private func challenge(_ value: [String: Any]) -> Challenge {
            func contact(_ field: String) -> String? {
                guard let text = value[field] as? String else { return nil }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : String(trimmed.prefix(254))
            }
            return Challenge(id: id, methods: methods, mobile: contact("mobile"), email: contact("mail"))
        }

        func payload(module: String, fields: [String: Any]) -> [String: Any] {
            var value: [String: Any] = ["authModuleCode": module, "authChainCode": chain(for: module),
                "entityId": entityID, "requestType": requestType, "lck": lck, "authPara": fields]
            if let requestNumber { value["requestNumber"] = requestNumber }
            return value
        }

        func chain(for module: String) -> String { methodChains[module] ?? chain }
    }
}
