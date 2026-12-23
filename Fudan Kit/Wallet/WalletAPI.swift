import Foundation
import Utils
import SwiftSoup

/// API collection for eCard functionality.
public enum WalletAPI {
    
    static let loginURL = URL(string: "https://ecard.fudan.edu.cn/epay/")!
    
    /// Get the QR code for eCard spending.
    /// FIXME: The authentication method for this API has been updated, it's not currently available.
    /// - Returns: A QR code string representation
    ///
    /// ## API Detail
    ///
    /// The QR code string is inside a element's `value` attribute with id `myText`.
    ///
    /// The user must first agree to terms and conditions to use this functionality. If not, the
    /// app should redirect user to proper webpage to agree.
    public static func getQRCode() async throws -> String {
        let url = URL(string: "https://ecard.fudan.edu.cn/epay/wxpage/fudan/zfm/qrcode")!
        let data = try await Authenticator.shared.authenticate(url)
        
        do {
            let element = try decodeHTMLElement(data, selector: "#myText")
            return try element.attr("value")
        } catch {
            // handle case of user didn't agree to terms
            let document = try decodeHTMLDocument(data)
            if try document.select("#btn-agree-ok").first() != nil {
                throw CampusError.termsNotAgreed
            }
            
            throw error
        }
    }
    
    public static func getContent() async throws -> WalletContent {
        let pageURL = URL(string: "https://ecard.fudan.edu.cn/epay/myepay/index")!
        let request = constructRequest(pageURL)
        let (data, _) = try await authenticateEpay(request: request)
        
        let document = try decodeHTMLDocument(data)

        let balance = try parseBalance(document)
        let transactions = try parseTransactions(in: document, section: "#all")
        let logs = try parseStatistics(document)
        
        return WalletContent(balance: balance, transactions: transactions, logs: logs)
    }
    
    private static func parseBalance(_ document: Document) throws -> String {
        let balanceElement = try document.select(".payway-box-bottom .payway-box-bottom-item:first-child p:first-child")
        return try balanceElement.text()
    }
    
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private static func dateFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }

    private static func transactionRows(in document: Document, section: String) throws -> Elements {
        guard let table = try document.select("\(section) table").first(),
              let body = try table.select("tbody").first() else { throw LocatableError() }
        return body.children()
    }

    private static func billNumber(in row: Element) throws -> String? {
        guard let link = try row.select("a[href*=billno]").first() else { return nil }
        let href = try link.attr("href")
        return URLComponents(string: href)?.queryItems?.first { $0.name == "billno" }?.value
    }

    private static func parseTransactions(in document: Document, section: String, direction: WalletDirection = .all) throws -> [Transaction] {
        let formatter = dateFormatter("yyyy.MM.dd HH:mm")
        return try transactionRows(in: document, section: section).compactMap { row in
            guard row.children().count >= 5 else { return nil }
            let timestamp = try row.child(0).select("div").map { try $0.text() }.joined(separator: " ")
            guard let date = formatter.date(from: timestamp),
                  let amount = Double(try row.child(3).text().trimmingCharacters(in: .whitespacesAndNewlines)),
                  let balance = Double(try row.child(4).text().trimmingCharacters(in: .whitespacesAndNewlines))
            else { return nil }

            let name = try row.child(1).text()
            let isExpense = direction == .expense || (direction == .all && name.hasSuffix("消费"))
            return try Transaction(id: UUID(), date: date, location: row.child(2).text(),
                                   amount: amount, remaining: balance,
                                   sign: isExpense ? "-" : "+",
                                   billNumber: billNumber(in: row),
                                   status: row.children().count > 5 ? row.child(5).text() : nil)
        }
    }

    private struct WalletStatisticsResponse: Decodable {
        let termdate: String
        let custid: Int
        let amount: Float
    }
    
    private static func parseStatistics(_ document: Document) throws -> [WalletLog] {
        guard let element = try document.getElementById("transLst") else {
            throw LocatableError()
        }
        
        guard let data = try element.attr("value").data(using: String.Encoding.utf8) else {
            throw LocatableError()
        }
        let decoded = try JSONDecoder().decode([WalletStatisticsResponse].self, from: data)
        let dateFormatter = dateFormatter("yyyyMMdd")
        
        return decoded.compactMap {
            guard let date = dateFormatter.date(from: $0.termdate) else {
                return nil
            }
            
            return WalletLog(id: UUID(), date: date, amount: $0.amount)
        }
    }

    /// Get user's eCard balance.
    ///
    /// This API is slower than ``MyAPI.getUserInfo()``, which should be preferred.
    public static func getBalance() async throws -> String {
        let url = URL(string: "https://ecard.fudan.edu.cn/epay/myepay/index")!
        let request = constructRequest(url)
        let responseData = try await authenticateEpay(request: request).0
        let cashElement = try decodeHTMLElement(responseData, selector: ".payway-box-bottom-item > p")
        return try cashElement.html()
    }
    
    public static func getTransactions(page: Int) async throws -> [Transaction] {
        try await getTransactionPage(page: page).transactions
    }

    public static func getTransactionPage(page: Int, dates: ClosedRange<Date>? = nil,
                                          direction: WalletDirection = .all) async throws -> (transactions: [Transaction], hasMore: Bool) {
        let csrf = try await transactionCSRF()
        let document = try await query(page: page, tab: 1, csrf: csrf, filters: filters(dates: dates, direction: direction))
        return try (parseTransactions(in: document, section: "#all", direction: direction),
                    hasNextPage(in: document, section: "#all", page: page))
    }

    private static func filters(dates: ClosedRange<Date>?, direction: WalletDirection) -> [String: String] {
        var fields: [String: String] = [:]
        if let dates {
            let formatter = dateFormatter("yyyy-MM-dd")
            fields["starttime"] = formatter.string(from: dates.lowerBound)
            fields["endtime"] = formatter.string(from: dates.upperBound)
            fields["timetype"] = "1"
        }
        if direction != .all { fields["tradedirect"] = direction.rawValue }
        return fields
    }

    /// A monthly spending summary counts successful expenses. The income filter counts successful receipts.
    public static func getMonthlySpending(for month: Date, direction: WalletDirection = .expense) async throws -> (total: Decimal, count: Int) {
        let interval = calendar.dateInterval(of: .month, for: month)!
        let end = calendar.date(byAdding: .day, value: -1, to: interval.end)!
        let filters = filters(dates: interval.start...end, direction: direction == .all ? .expense : direction)
        let csrf = try await transactionCSRF()
        var seen = Set<String>()
        var total = Decimal.zero
        var page = 1
        while true {
            try Task.checkCancellation()
            let document = try await query(page: page, tab: 4, csrf: csrf, filters: filters)
            for row in try transactionRows(in: document, section: "#succ") where row.children().count >= 5 {
                guard let bill = try billNumber(in: row),
                      let amount = Decimal(string: try row.child(3).text().trimmingCharacters(in: .whitespacesAndNewlines),
                                           locale: Locale(identifier: "en_US_POSIX")) else { throw LocatableError() }
                if seen.insert(bill).inserted { total += amount }
            }
            guard try hasNextPage(in: document, section: "#succ", page: page) else { break }
            page += 1
        }
        return (total, seen.count)
    }

    public static func getTransactionDetail(billNumber: String) async throws -> [WalletDetailField] {
        var url = URLComponents(string: "https://ecard.fudan.edu.cn/epay/consume/tradedetail")!
        url.queryItems = [URLQueryItem(name: "billno", value: billNumber)]
        let data = try await authenticateEpay(request: constructRequest(url.url!)).0
        let document = try decodeHTMLDocument(data)
        var fields: [WalletDetailField] = []
        for table in try document.select("table.table") {
            let rows = try table.select("tr")
            guard rows.count >= 2 else { continue }
            let headings = rows[0].children()
            let values = rows[1].children()
            for (heading, cell) in zip(headings, values) {
                let name = try heading.text()
                var value = try cell.text().trimmingCharacters(in: .whitespacesAndNewlines)
                if name == "消费名称", let separator = value.range(of: "交易号") {
                    value = String(value[..<separator.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if !name.isEmpty, !value.isEmpty, !fields.contains(where: { $0.name == name }) {
                    fields.append(WalletDetailField(name: name, value: value))
                }
            }
        }
        guard !fields.isEmpty else { throw LocatableError() }
        return fields
    }

    private static func transactionCSRF() async throws -> String {
        let url = URL(string: "https://ecard.fudan.edu.cn/epay/consume/index")!
        let data = try await authenticateEpay(request: constructRequest(url)).0
        return try decodeHTMLElement(data, selector: "meta[name=_csrf]").attr("content")
    }

    private static func query(page: Int, tab: Int, csrf: String, filters: [String: String]) async throws -> Document {
        let url = URL(string: "https://ecard.fudan.edu.cn/epay/consume/query")!
        guard page > 0 else { throw LocatableError() }
        var form = filters
        form["pageNo"] = String(page)
        form["tabNo"] = String(tab)
        form["pager.offset"] = String((page - 1) * 10)
        form["_csrf"] = csrf
        let data = try await authenticateEpay(request: constructFormRequest(url, form: form)).0
        return try decodeHTMLDocument(data)
    }

    private static func hasNextPage(in document: Document, section: String, page: Int) throws -> Bool {
        guard let pager = try document.select("\(section) a[onclick*=pageSubmit]").first() else { return false }
        guard let text = try pager.parent()?.parent()?.text(),
              let match = text.firstMatch(of: /当前\s*(\d+)\s*\/\s*(\d+)\s*页/),
              Int(match.1) == page, let lastPage = Int(match.2) else { throw LocatableError() }
        return page < lastPage
    }

    private static func authenticateEpay(request: URLRequest) async throws -> (Data, URLResponse) {
        return try await Authenticator.shared.authenticateRequest(request: request)
    }
}
