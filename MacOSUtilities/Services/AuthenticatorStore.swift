import CryptoKit
import Foundation
import Security

struct AuthenticatorAccount: Identifiable {
    let id: UUID
    let name: String
}

struct AuthenticatorCode {
    let value: String
    let expiresAt: Date
}

enum TOTP {
    static let period: TimeInterval = 30

    static func timeStep(at date: Date) -> UInt64? {
        UInt64(exactly: floor(date.timeIntervalSince1970 / period))
    }

    static func timeRemaining(at date: Date) -> TimeInterval {
        period - date.timeIntervalSince1970.truncatingRemainder(dividingBy: period)
    }

    static func decodeSecret(_ secret: String) -> Data? {
        let input = secret.utf8.filter { ![9, 10, 13, 32, 45].contains($0) }
        let encoded = input.prefix { $0 != 61 }
        let remainder = encoded.count % 8
        let padding = input.count - encoded.count
        guard [0, 2, 4, 5, 7].contains(remainder),
              padding == 0 || (remainder != 0 && padding == 8 - remainder
                  && input.suffix(padding).allSatisfy({ $0 == 61 })) else {
            return nil
        }

        var bytes = Data()
        var bits = 0
        var buffer: UInt16 = 0
        for character in encoded {
            let value: UInt8
            switch character {
            case 65...90: value = character - 65
            case 97...122: value = character - 97
            case 50...55: value = character - 24
            default: return nil
            }

            buffer = (buffer << 5) | UInt16(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8(truncatingIfNeeded: buffer >> bits))
                buffer &= (1 << bits) - 1
            }
        }
        return bytes.isEmpty || buffer != 0 ? nil : bytes
    }

    static func code(secret: Data, at date: Date = Date()) -> String? {
        guard !secret.isEmpty,
              let counter = timeStep(at: date) else {
            return nil
        }

        var bigEndianCounter = counter.bigEndian
        let message = withUnsafeBytes(of: &bigEndianCounter) { Data($0) }
        let digest = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: SymmetricKey(data: secret)))
        let offset = Int(digest[digest.count - 1] & 0x0F)
        let value = digest[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } & 0x7FFF_FFFF
        return String(format: "%06u", value % 1_000_000)
    }
}

@MainActor
final class AuthenticatorStore: ObservableObject {
    static let shared = AuthenticatorStore()

    @Published private(set) var accounts: [AuthenticatorAccount] = []
    @Published private(set) var errorMessage: String?

    private let service = (Bundle.main.bundleIdentifier ?? "MacOSUtilities") + ".totp"

    private var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service]
    }

    private func accountQuery(_ id: UUID) -> [String: Any] {
        var query = keychainQuery
        query[kSecAttrAccount as String] = id.uuidString
        return query
    }

    func refresh() {
        var query = keychainQuery
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            errorMessage = "Could not load authenticator accounts from Keychain (\(status))."
            return
        }

        let attributes = result as? [[String: Any]] ?? []
        accounts = attributes.compactMap { item -> AuthenticatorAccount? in
            guard let account = item[kSecAttrAccount as String] as? String,
                  let id = UUID(uuidString: account),
                  let name = item[kSecAttrLabel as String] as? String else { return nil }
            return AuthenticatorAccount(id: id, name: name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        errorMessage = nil
    }

    @discardableResult
    func add(name: String, secret: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            errorMessage = "Enter an account name."
            return false
        }
        guard let decoded = TOTP.decodeSecret(secret) else {
            errorMessage = "Enter a valid Base32 authenticator setup key."
            return false
        }

        return add(AuthenticatorImportEntry(name: name, secret: decoded))
    }

    @discardableResult
    func add(_ entry: AuthenticatorImportEntry) -> Bool {
        var query = accountQuery(UUID())
        query[kSecAttrLabel as String] = entry.name
        query[kSecValueData as String] = entry.secret
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            errorMessage = "Could not save the authenticator account to Keychain (\(status))."
            return false
        }
        refresh()
        return true
    }

    func remove(_ account: AuthenticatorAccount) {
        let status = SecItemDelete(accountQuery(account.id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            errorMessage = "Could not remove the authenticator account from Keychain (\(status))."
            return
        }
        refresh()
    }

    func code(for id: UUID, at date: Date? = nil) -> AuthenticatorCode? {
        var query = accountQuery(id)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let secret = result as? Data else { return nil }
        let generatedAt = date ?? Date()
        guard let value = TOTP.code(secret: secret, at: generatedAt) else { return nil }
        return AuthenticatorCode(value: value, expiresAt: generatedAt.addingTimeInterval(TOTP.timeRemaining(at: generatedAt)))
    }
}
