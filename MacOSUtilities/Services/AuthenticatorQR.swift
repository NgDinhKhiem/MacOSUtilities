import Foundation
import Vision

struct AuthenticatorImportEntry {
    let name: String
    let secret: Data
}

enum AuthenticatorQR {
    struct Part {
        let version: UInt64
        let batchID: UInt64
        let count: Int
        let index: Int
        let entries: [AuthenticatorImportEntry]
        let unsupportedCount: Int
    }

    enum Failure: LocalizedError {
        case unreadable, noCode, wrongQRType, invalidTransfer, unsupportedVersion, mixedTransfers

        var errorDescription: String? {
            switch self {
            case .unreadable: return "Could not read the selected image."
            case .noCode: return "No QR code found in the image."
            case .wrongQRType: return "Use a QR code from Transfer accounts > Export accounts in Google Authenticator."
            case .invalidTransfer: return "The transfer data could not be read. Try scanning the full QR code again."
            case .unsupportedVersion: return "This Google Authenticator export format is newer than this app supports."
            case .mixedTransfers: return "Start over before scanning a different Google Authenticator transfer."
            }
        }
    }

    static func messages(in image: Data) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        do {
            try VNImageRequestHandler(data: image).perform([request])
        } catch {
            throw Failure.unreadable
        }
        let messages = (request.results ?? []).compactMap(\.payloadStringValue)
        guard !messages.isEmpty else { throw Failure.noCode }
        return messages
    }

    static func parse(_ message: String) throws -> Part {
        guard message.utf8.count <= 65_536 else { throw Failure.invalidTransfer }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URLComponents(string: trimmed),
              url.scheme?.lowercased() == "otpauth-migration",
              url.host?.lowercased() == "offline" else { throw Failure.wrongQRType }
        guard let encoded = url.queryItems?.first(where: { $0.name == "data" })?.value,
              let data = decodeTransferData(encoded) else { throw Failure.invalidTransfer }

        var reader = Reader(data: data)
        var entries: [AuthenticatorImportEntry] = []
        var unsupportedCount = 0
        var count: UInt64 = 1
        var index: UInt64 = 0
        var version: UInt64 = 0
        var batchID: UInt64 = 0
        while let field = try reader.next() {
            switch field {
            case (1, .bytes(let value)):
                if let entry = try parseAccount(value) {
                    entries.append(entry)
                } else {
                    unsupportedCount += 1
                }
            case (2, .number(let value)): version = value
            case (3, .number(let value)): count = value
            case (4, .number(let value)): index = value
            case (5, .number(let value)): batchID = value
            default: break
            }
        }
        guard version <= 2 else { throw Failure.unsupportedVersion }
        // Protobuf exporters may leave a single-code batch at the default size.
        count = max(count, 1)
        guard count <= 100, index < count,
              !entries.isEmpty || unsupportedCount > 0 else { throw Failure.invalidTransfer }
        return Part(version: version, batchID: batchID, count: Int(count), index: Int(index),
                    entries: entries, unsupportedCount: unsupportedCount)
    }

    private static func decodeTransferData(_ encoded: String) -> Data? {
        var base64 = encoded.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.utf8.count % 4
        if remainder != 0 {
            guard remainder != 1, !base64.contains("=") else { return nil }
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }

    private static func parseAccount(_ data: Data) throws -> AuthenticatorImportEntry? {
        var reader = Reader(data: data)
        var name = ""
        var issuer = ""
        var secret = Data()
        var algorithm: UInt64 = 0
        var digits: UInt64 = 0
        var kind: UInt64 = 0
        while let field = try reader.next() {
            switch field {
            case (1, .bytes(let value)): secret = value
            case (2, .bytes(let value)): name = String(decoding: value, as: UTF8.self)
            case (3, .bytes(let value)): issuer = String(decoding: value, as: UTF8.self)
            case (4, .number(let value)): algorithm = value
            case (5, .number(let value)): digits = value
            case (6, .number(let value)): kind = value
            default: break
            }
        }
        guard kind == 2, algorithm <= 1, digits <= 1, !secret.isEmpty else { return nil }
        let label = [issuer, name].filter { !$0.isEmpty }
        return AuthenticatorImportEntry(name: label.isEmpty ? "Authenticator account" : label.joined(separator: " - "), secret: secret)
    }

    // Google migration exports use protobuf. Only scalar and length-delimited
    // fields are needed for account records and batch metadata.
    private struct Reader {
        enum Value {
            case number(UInt64)
            case bytes(Data)
            case ignored
        }

        let data: Data
        var offset = 0

        mutating func next() throws -> (UInt64, Value)? {
            guard offset < data.count else { return nil }
            let key = try varint()
            guard key >> 3 > 0 else { throw Failure.invalidTransfer }
            let value: Value
            switch key & 7 {
            case 0: value = .number(try varint())
            case 1:
                _ = try take(8)
                value = .ignored
            case 2:
                let length = try varint()
                guard length <= UInt64(data.count - offset) else { throw Failure.invalidTransfer }
                value = .bytes(try take(Int(length)))
            case 5:
                _ = try take(4)
                value = .ignored
            default: throw Failure.invalidTransfer
            }
            return (key >> 3, value)
        }

        private mutating func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard offset < data.count else { throw Failure.invalidTransfer }
                let byte = data[offset]
                offset += 1
                guard shift < 63 || byte <= 1 else { throw Failure.invalidTransfer }
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
            }
            throw Failure.invalidTransfer
        }

        private mutating func take(_ length: Int) throws -> Data {
            guard length <= data.count - offset else { throw Failure.invalidTransfer }
            defer { offset += length }
            return data.subdata(in: offset..<(offset + length))
        }
    }
}
