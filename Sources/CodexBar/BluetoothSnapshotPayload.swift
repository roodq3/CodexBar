import CodexBarCore
import Foundation

enum BluetoothProviderSnapshotStatus: String, Codable, Sendable {
    case ok
    case error
    case stale
    case disabled
}

struct BluetoothSnapshotPayload: Codable, Sendable {
    struct Provider: Codable, Sendable {
        let id: String
        let name: String
        let updatedAt: Date
        let status: BluetoothProviderSnapshotStatus
        let rows: [Row]
        let creditsRemaining: Double?
        let codeReviewRemainingPercent: Double?
        let tokenUsage: TokenUsage?
    }

    struct Row: Codable, Sendable {
        let id: String
        let title: String
        let percentLeft: Double?
    }

    struct TokenUsage: Codable, Sendable {
        let sessionLabel: String
        let sessionTokens: Int?
        let sessionCostUSD: Double?
        let periodLabel: String
        let periodTokens: Int?
        let periodCostUSD: Double?
        let currencyCode: String
    }

    let schema: String
    let version: Int
    let generatedAt: Date
    let reason: String
    let providers: [Provider]

    static func make(
        from snapshot: WidgetSnapshot,
        reason: String,
        statuses: [UsageProvider: BluetoothProviderSnapshotStatus],
        displayNames: [UsageProvider: String]) -> Self
    {
        let enabled = Set(snapshot.enabledProviders)
        let providers = snapshot.entries
            .filter { enabled.contains($0.provider) }
            .map { entry in
                Provider(
                    id: entry.provider.rawValue,
                    name: displayNames[entry.provider] ?? entry.provider.rawValue,
                    updatedAt: entry.updatedAt,
                    status: statuses[entry.provider] ?? .ok,
                    rows: Self.rows(from: entry),
                    creditsRemaining: entry.creditsRemaining,
                    codeReviewRemainingPercent: entry.codeReviewRemainingPercent,
                    tokenUsage: entry.tokenUsage.map(Self.tokenUsage(from:)))
            }

        return BluetoothSnapshotPayload(
            schema: "codexbar.bluetooth.snapshot",
            version: 1,
            generatedAt: snapshot.generatedAt,
            reason: reason,
            providers: providers)
    }

    private static func rows(from entry: WidgetSnapshot.ProviderEntry) -> [Row] {
        let rows = entry.usageRows ?? [
            WidgetSnapshot.WidgetUsageRowSnapshot(
                id: "primary",
                title: "Primary",
                percentLeft: entry.primary?.remainingPercent),
            WidgetSnapshot.WidgetUsageRowSnapshot(
                id: "secondary",
                title: "Secondary",
                percentLeft: entry.secondary?.remainingPercent),
            WidgetSnapshot.WidgetUsageRowSnapshot(
                id: "tertiary",
                title: "Tertiary",
                percentLeft: entry.tertiary?.remainingPercent),
        ]
        return rows.compactMap { row in
            guard row.percentLeft != nil else { return nil }
            return Row(id: row.id, title: row.title, percentLeft: row.percentLeft)
        }
    }

    private static func tokenUsage(from usage: WidgetSnapshot.TokenUsageSummary) -> TokenUsage {
        TokenUsage(
            sessionLabel: usage.sessionLabel,
            sessionTokens: usage.sessionTokens,
            sessionCostUSD: usage.sessionCostUSD,
            periodLabel: usage.last30DaysLabel,
            periodTokens: usage.last30DaysTokens,
            periodCostUSD: usage.last30DaysCostUSD,
            currencyCode: usage.currencyCode)
    }
}

enum BluetoothSnapshotPayloadEncoder {
    static func encode(_ payload: BluetoothSnapshotPayload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(payload)
    }
}

enum BluetoothSnapshotChunkCodec {
    enum Error: Swift.Error, Equatable {
        case invalidMaximumPayloadBytes
        case invalidFrame
        case messageMismatch
        case duplicateChunk
        case missingChunk
        case checksumMismatch
        case invalidPayload
    }

    static func frames(
        data: Data,
        messageID: String = UUID().uuidString,
        maximumPayloadBytes: Int) throws -> [String]
    {
        guard maximumPayloadBytes > 0 else { throw Error.invalidMaximumPayloadBytes }
        let checksum = Self.crc32(data)
        let chunks = stride(from: 0, to: data.count, by: maximumPayloadBytes).map { offset in
            data[offset..<min(offset + maximumPayloadBytes, data.count)]
        }
        let nonEmptyChunks = chunks.isEmpty ? [Data()] : chunks.map { Data($0) }
        return nonEmptyChunks.enumerated().map { index, chunk in
            let encoded = Self.base64URLEncoded(chunk)
            return "CB1|\(messageID)|\(index)|\(nonEmptyChunks.count)|\(checksum)|\(encoded)"
        }
    }

    static func reassemble(_ frames: [String]) throws -> Data {
        guard !frames.isEmpty else { throw Error.missingChunk }

        var messageID: String?
        var expectedCount: Int?
        var expectedChecksum: UInt32?
        var chunks: [Int: Data] = [:]

        for frame in frames {
            let parts = frame.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 6, parts[0] == "CB1",
                  let index = Int(parts[2]),
                  let count = Int(parts[3]),
                  let checksum = UInt32(parts[4])
            else { throw Error.invalidFrame }

            let currentMessageID = String(parts[1])
            if let messageID, messageID != currentMessageID { throw Error.messageMismatch }
            if let expectedCount, expectedCount != count { throw Error.messageMismatch }
            if let expectedChecksum, expectedChecksum != checksum { throw Error.messageMismatch }
            guard index >= 0, index < count else { throw Error.invalidFrame }
            guard chunks[index] == nil else { throw Error.duplicateChunk }
            guard let data = Self.base64URLDecoded(String(parts[5])) else { throw Error.invalidPayload }

            messageID = currentMessageID
            expectedCount = count
            expectedChecksum = checksum
            chunks[index] = data
        }

        guard let expectedCount, let expectedChecksum else { throw Error.invalidFrame }
        guard chunks.count == expectedCount else { throw Error.missingChunk }
        let data = (0..<expectedCount).reduce(into: Data()) { result, index in
            guard let chunk = chunks[index] else { return }
            result.append(chunk)
        }
        guard Self.crc32(data) == expectedChecksum else { throw Error.checksumMismatch }
        return data
    }

    private static func base64URLEncoded(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecoded(_ value: String) -> Data? {
        var base64 = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padding = (4 - base64.count % 4) % 4
        if padding > 0 {
            base64 += String(repeating: "=", count: padding)
        }
        return Data(base64Encoded: base64)
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = 0 &- (crc & 1)
                crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
            }
        }
        return ~crc
    }
}
