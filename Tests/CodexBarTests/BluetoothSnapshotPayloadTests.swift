import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct BluetoothSnapshotPayloadTests {
    @Test
    func `payload summarizes widget snapshot without identity or raw errors`() throws {
        let generatedAt = try #require(ISO8601DateFormatter().date(from: "2026-06-02T12:34:56Z"))
        let updatedAt = try #require(ISO8601DateFormatter().date(from: "2026-06-02T12:34:50Z"))
        let snapshot = WidgetSnapshot(
            entries: [
                WidgetSnapshot.ProviderEntry(
                    provider: .codex,
                    updatedAt: updatedAt,
                    primary: RateWindow(usedPercent: 25, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
                    secondary: RateWindow(usedPercent: 40, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
                    tertiary: nil,
                    usageRows: [
                        WidgetSnapshot.WidgetUsageRowSnapshot(id: "session", title: "Session", percentLeft: 75),
                        WidgetSnapshot.WidgetUsageRowSnapshot(id: "weekly", title: "Weekly", percentLeft: 60),
                    ],
                    creditsRemaining: 12.3,
                    codeReviewRemainingPercent: 80,
                    tokenUsage: WidgetSnapshot.TokenUsageSummary(
                        sessionCostUSD: 1.23,
                        sessionTokens: 12345,
                        last30DaysCostUSD: 45.67,
                        last30DaysTokens: 456_789,
                        currencyCode: "usd",
                        sessionLabel: "Today",
                        last30DaysLabel: "30d"),
                    dailyUsage: []),
            ],
            enabledProviders: [.codex],
            generatedAt: generatedAt)

        let payload = BluetoothSnapshotPayload.make(
            from: snapshot,
            reason: "refresh",
            statuses: [.codex: .ok],
            displayNames: [.codex: "Codex"])
        let data = try BluetoothSnapshotPayloadEncoder.encode(payload)
        let json = try #require(String(data: data, encoding: .utf8))

        #expect(payload.schema == "codexbar.bluetooth.snapshot")
        #expect(payload.version == 1)
        #expect(payload.providers.first?.id == "codex")
        #expect(payload.providers.first?.rows.map(\.percentLeft) == [75, 60])
        #expect(payload.providers.first?.tokenUsage?.currencyCode == "USD")
        #expect(json.contains("accountEmail") == false)
        #expect(json.contains("accountOrganization") == false)
        #expect(json.contains("raw") == false)
    }

    @Test
    func `chunk codec splits and restores payload frames`() throws {
        let data = Data(String(repeating: "abcdef", count: 80).utf8)

        let frames = try BluetoothSnapshotChunkCodec.frames(
            data: data,
            messageID: "message-1",
            maximumPayloadBytes: 70)

        #expect(frames.count > 1)
        let restored = try BluetoothSnapshotChunkCodec.reassemble(frames.shuffled())
        #expect(restored == data)
    }

    @Test
    func `chunk codec rejects crc mismatch`() throws {
        let frames = try BluetoothSnapshotChunkCodec.frames(
            data: Data("hello".utf8),
            messageID: "message-2",
            maximumPayloadBytes: 32)
        let corrupted = frames[0].replacingOccurrences(of: "|907060870|", with: "|1|")

        #expect(throws: BluetoothSnapshotChunkCodec.Error.self) {
            _ = try BluetoothSnapshotChunkCodec.reassemble([corrupted])
        }
    }
}
