import Foundation
import Testing
@testable import MoraxCockpitKit

@Suite("Morax One signal outbox")
struct MoraxOneSignalOutboxTests {
    @Test("a maintenance signal names the install and the cleanup start, and carries no content")
    func maintenanceSignalShape() throws {
        let installID = try #require(UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF"))
        let startedAt = Date(timeIntervalSince1970: 1_792_500_000.25)
        let completedAt = startedAt.addingTimeInterval(4)

        let signal = MoraxOneSignal.maintenance(installID: installID, startedAt: startedAt, completedAt: completedAt)

        #expect(signal.id == "maint:6f9619ff-8b86-d011-b42d-00c04fc964ff:2026-10-20T12:40:00.250Z")
        #expect(signal.app == "garage")
        #expect(signal.type == "mac.maintained")
        #expect(signal.amount == 1)
        #expect(signal.at == "2026-10-20T12:40:04.250Z")
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(signal)) as? [String: Any])
        #expect(Set(json.keys) == ["id", "app", "type", "amount", "at"])
    }

    @Test("enqueuing the same id twice keeps one signal")
    func enqueueDeduplicates() {
        let outbox = MoraxOneSignalOutbox()
            .enqueuing(MoraxOneFixtures.signal(1))
            .enqueuing(MoraxOneFixtures.signal(1))
            .enqueuing(MoraxOneFixtures.signal(2))
        #expect(outbox.signals.map(\.id) == ["maint:test:1", "maint:test:2"])
    }

    @Test("past its capacity the outbox keeps the newest signals")
    func capacityDropsOldest() {
        let outbox = (0..<(MoraxOneSignalOutbox.capacity + 5)).reduce(MoraxOneSignalOutbox()) { $0.enqueuing(MoraxOneFixtures.signal($1)) }
        #expect(outbox.count == MoraxOneSignalOutbox.capacity)
        #expect(outbox.signals.first?.id == "maint:test:5")
        #expect(outbox.signals.last?.id == "maint:test:\(MoraxOneSignalOutbox.capacity + 4)")
    }

    @Test("batches are the oldest signals, never more than 50")
    func batchesAreCapped() {
        let outbox = MoraxOneSignalOutbox(signals: (0..<120).map(MoraxOneFixtures.signal))
        #expect(outbox.nextBatch().count == 50)
        #expect(outbox.nextBatch().first?.id == "maint:test:0")
        #expect(outbox.nextBatch(limit: 500).count == 50)
        #expect(outbox.nextBatch(limit: 7).count == 7)
        #expect(outbox.nextBatch(limit: 0).count == 1)
    }

    @Test("removing a batch leaves the rest in order and the original untouched")
    func removingIsImmutable() {
        let outbox = MoraxOneSignalOutbox(signals: (0..<4).map(MoraxOneFixtures.signal))
        let remaining = outbox.removing(outbox.nextBatch(limit: 2))
        #expect(remaining.signals.map(\.id) == ["maint:test:2", "maint:test:3"])
        #expect(outbox.count == 4)
    }

    @Test("the outbox file survives a reload, and an empty outbox removes it")
    func filePersistence() {
        let directory = MoraxOneFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = MoraxOneOutboxFile(url: directory.appending(path: "nested/outbox.json"))
        let outbox = MoraxOneSignalOutbox(signals: [MoraxOneFixtures.signal(1), MoraxOneFixtures.signal(2)])

        file.save(outbox)
        #expect(MoraxOneOutboxFile(url: file.url).load() == outbox)

        file.save(MoraxOneSignalOutbox())
        #expect(!FileManager.default.fileExists(atPath: file.url.path))
        #expect(file.load().isEmpty)
    }

    @Test("only Garage maintenance facts are loaded from the outbox file")
    func loadKeepsOnlyGarageMaintenance() throws {
        let directory = MoraxOneFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = MoraxOneOutboxFile(url: directory.appending(path: "outbox.json"))
        let valid = MoraxOneFixtures.signal(1)
        let foreign = [
            MoraxOneSignal(id: "maint:x", app: "voice", type: "mac.maintained", amount: 1, at: valid.at),
            MoraxOneSignal(id: "maint:y", app: "garage", type: "dictation.completed", amount: 1, at: valid.at),
            MoraxOneSignal(id: "maint:z", app: "garage", type: "mac.maintained", amount: 500, at: valid.at),
            MoraxOneSignal(id: "other", app: "garage", type: "mac.maintained", amount: 1, at: valid.at),
            MoraxOneSignal(id: "maint:w", app: "garage", type: "mac.maintained", amount: 1, at: "yesterday")
        ]
        try JSONEncoder().encode(MoraxOneSignalOutbox(signals: foreign + [valid])).write(to: file.url)

        #expect(file.load().signals == [valid])
    }

    @Test("an unreadable outbox file loads as empty")
    func corruptFileLoadsEmpty() throws {
        let directory = MoraxOneFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "outbox.json")
        try Data("not json".utf8).write(to: url)
        #expect(MoraxOneOutboxFile(url: url).load().isEmpty)
    }
}
