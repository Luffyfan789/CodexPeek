import CryptoKit
import Foundation

/// A manual reading is independent of quota and API-equivalent token estimates.
/// Only the storage record below is Codable. The account email stays in memory.
struct BillingDetails: Equatable {
    var accountEmail: String
    var organization: String
    var apiCreditBalanceUSD: Decimal
    var renewalDate: Date?
    var checkedAt: Date

    func applying(to account: CodexAccountSnapshot) -> CodexAccountSnapshot {
        guard let renewalDate, account.authMode != .apikey,
              let email = Self.normalizedEmail(accountEmail), Self.normalizedEmail(account.email) == email,
              (account.subscriptionCheckedAt ?? .distantPast) < checkedAt else { return account }
        var updated = account
        updated.renewsAt = renewalDate
        updated.subscriptionCheckedAt = checkedAt
        return updated
    }

    var formattedBalance: String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSDecimalNumber(decimal: apiCreditBalanceUSD)) ?? "Unavailable"
    }

    static func parseBalance(_ text: String) -> Decimal? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.range(of: #"^[0-9]{1,12}(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil else {
            return nil
        }
        return Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func isValidOrganization(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= 120
            && text.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil
    }

    fileprivate static func normalizedEmail(_ email: String?) -> String? {
        guard let key = email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !key.isEmpty, key.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return key
    }

    static func dateText(_ date: Date?) -> String {
        guard let date else { return "" }
        return dateFormatter().string(from: date)
    }

    static func parseDate(_ text: String) -> Date? {
        guard text.utf8.count == 10 else { return nil }
        let formatter = dateFormatter()
        guard let date = formatter.date(from: text), formatter.string(from: date) == text else { return nil }
        return date
    }

    private static func dateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }
}

struct BillingDetailsStore {
    var rootURL: URL = AccountProfileStore.baseSupportURL().appendingPathComponent("Billing", isDirectory: true)

    private struct InvalidRecord: LocalizedError {
        var errorDescription: String? { "Check the organization, balance, and renewal date." }
    }

    private struct Record: Codable {
        let key: String
        let organization: String
        let balanceUSD: Decimal
        // Keep the user's calendar day unchanged if the Mac changes time zones.
        let renewalDay: String?
        let checkedAt: Date

        var isValid: Bool {
            BillingDetails.isValidOrganization(organization)
                && BillingDetails.parseBalance(NSDecimalNumber(decimal: balanceUSD).stringValue) == balanceUSD
                && checkedAt.timeIntervalSinceReferenceDate.isFinite
                && (renewalDay == nil || renewalDay.flatMap(BillingDetails.parseDate) != nil)
        }
    }

    func load(profileID: String, accountEmail: String?) -> BillingDetails? {
        guard let email = BillingDetails.normalizedEmail(accountEmail),
              let file = try? fileURL(profileID: profileID, email: email),
              (try? fileType(at: rootURL)) == .typeDirectory,
              (try? fileType(at: file)) == .typeRegular,
              let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.key == file.deletingPathExtension().lastPathComponent, record.isValid else { return nil }
        return BillingDetails(
            accountEmail: email, organization: record.organization, apiCreditBalanceUSD: record.balanceUSD,
            renewalDate: record.renewalDay.flatMap(BillingDetails.parseDate), checkedAt: record.checkedAt
        )
    }

    func save(_ details: BillingDetails, profileID: String) throws {
        let file = try fileURL(profileID: profileID, email: details.accountEmail)
        let record = Record(
            key: file.deletingPathExtension().lastPathComponent,
            organization: details.organization,
            balanceUSD: details.apiCreditBalanceUSD,
            renewalDay: details.renewalDate.map { BillingDetails.dateText($0) },
            checkedAt: details.checkedAt
        )
        guard record.isValid else { throw InvalidRecord() }
        let manager = FileManager.default
        try manager.createDirectory(at: rootURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try fileType(at: rootURL) == .typeDirectory else { throw CocoaError(.fileWriteNoPermission) }
        if let kind = try fileType(at: file), kind != .typeRegular { throw CocoaError(.fileWriteNoPermission) }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rootURL.path)
        try JSONEncoder().encode(record).write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    func remove(profileID: String, accountEmail: String) throws {
        let file = try fileURL(profileID: profileID, email: accountEmail)
        guard let rootType = try fileType(at: rootURL) else { return }
        guard rootType == .typeDirectory else { throw CocoaError(.fileWriteNoPermission) }
        guard let kind = try fileType(at: file) else { return }
        guard kind == .typeRegular else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.removeItem(at: file)
    }

    private func fileType(at url: URL) throws -> FileAttributeType? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return attributes[.type] as? FileAttributeType
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private func fileURL(profileID: String, email: String) throws -> URL {
        guard !profileID.isEmpty, profileID.utf8.count <= 128,
              profileID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              let email = BillingDetails.normalizedEmail(email) else { throw CocoaError(.fileWriteInvalidFileName) }
        // This prevents accidental disclosure in filenames. It does not encrypt the record.
        let key = SHA256.hash(data: Data("\(profileID)\0\(email)".utf8)).map { String(format: "%02x", $0) }.joined()
        return rootURL.appendingPathComponent(key).appendingPathExtension("json")
    }
}
