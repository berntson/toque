import BrowserCore
import CloudKit
import Foundation

// iCloud, by Apple's own engine for it (CKSyncEngine): the user's private database, one zone, one kind of record
// with one field, which is encrypted before it leaves the device. Record names are made with a secret of
// the account's own, so they say nothing. The engine keeps trying by itself after most errors.
// The engine sends, and takes in what a push tells it of. Asked to fetch without a push it does nothing (seen in macOS
// 27, and by others: lilback.com/cksyncengine-fetchchanges-does-nothing), so `fetch` reads the zone itself, from
// where it last was (`token`). What both bring is taken in twice, which does no harm.

actor CloudCarrier: Carrier, CKSyncEngineDelegate {
    private static let zone = CKRecordZone(zoneName: "Toque"), type = "Item", field = "body"

    private let sync: Sync, container: CKContainer, tell: @Sendable (Set<String>) -> Void
    private var engine: CKSyncEngine?
    private var marks: [String: Int] = [:]   // of what is on its way, which state of it that was
    private var over = false                 // erased elsewhere, or another account: the engine is done with
    private var erased = false               // on another device: not begun again but by the user
    private var trouble: Error?

    init(_ s: Sync, _ id: String, _ t: @escaping @Sendable (Set<String>) -> Void) {
        sync = s; container = CKContainer(identifier: id)
        // Detached: the engine ends the app if it is asked to send by anything that began in its own telling of news.
        tell = { topics in Task.detached { t(topics) } }
    }

    private func start() async throws -> CKSyncEngine {
        if over { engine = nil; over = false }
        if let engine { return engine }
        switch try await container.accountStatus() {
        case .available: break
        case .noAccount: throw Trouble.signedOut
        case .restricted: throw Trouble.notAllowed
        default: throw Trouble.unavailable
        }
        let kept = try sync.meta("engine").flatMap { Data(base64Encoded: $0) }.flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        // Without the engine's own notes everything is fetched again, which does no harm.
        let e = CKSyncEngine(.init(database: container.privateCloudDatabase, stateSerialization: kept, delegate: self))
        if kept == nil { e.state.add(pendingDatabaseChanges: [.saveZone(Self.zone)]) }
        engine = e
        return e
    }

    func fetch() async throws {
        guard !erased else { return }
        let e = try await start()
        trouble = nil
        try await read(e)
        guard !over, !sync.joined else { return }
        let t = try rebuilt(try sync.join())
        if !t.isEmpty { tell(t) }
    }

    private var met: Bool { (try? sync.meta("token")) != nil }

    /// Takes in what is new in the zone.
    private func read(_ e: CKSyncEngine) async throws {
        while !over {
            let from = try sync.meta("token").flatMap { Data(base64Encoded: $0) }.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
            do {
                let r = try await container.privateCloudDatabase.recordZoneChanges(inZoneWith: Self.zone.zoneID, since: from)
                guard !over else { return }
                // One that failed is not passed over: all are read again the next time.
                let got = try r.modificationResultsByID.values.map { try $0.get().record }
                try take(got, r.deletions.map(\.recordID.recordName))
                try sync.setMeta("token", try NSKeyedArchiver.archivedData(withRootObject: r.changeToken, requiringSecureCoding: true).base64EncodedString())
                if !r.moreComing { return }
            } catch let x as CKError where x.code == .changeTokenExpired && from != nil {
                try sync.setMeta("token", nil)
            } catch let x as CKError where x.code == .zoneNotFound || x.code == .userDeletedZone {
                try gone(e, keysLost: x.userInfo[CKErrorUserDidResetEncryptedDataKey] != nil)
                if let trouble { throw trouble }
                return
            }
        }
    }

    /// There is no zone. Erased, if this device has read it before; otherwise it is only not made yet, whatever
    /// iCloud tells of one that was erased before this device's time.
    private func gone(_ e: CKSyncEngine, keysLost: Bool) throws {
        guard met else { e.state.add(pendingDatabaseChanges: [.saveZone(Self.zone)]); return }
        over = true
        try sync.reset()
        // Encrypted records are lost with the keys (a reset Apple Account): what is here goes up again.
        if keysLost { trouble = Trouble.unavailable } else { erased = true; tell(["erased"]) }
    }

    func send() async throws {
        guard !over else { return }
        let e = try await start()
        trouble = nil
        // The secret goes by itself first; then the rest can be named. What another device changed first is
        // merged as the refusal arrives, and goes again.
        for _ in 0..<5 {
            guard try queue(e) else { break }
            // Of records refused one by one, `sent` has heard: it has merged them, or says what the trouble is.
            do { try await e.sendChanges() } catch let p as CKError where p.code == .partialFailure {}
            if let trouble { throw trouble }
            if over { break }
        }
        if !met { try await read(e) }   // from now on, no zone means an erased one
    }

    /// Tells the engine what waits. False if nothing does.
    private func queue(_ e: CKSyncEngine) throws -> Bool {
        let list = try sync.pending()
        e.state.add(pendingRecordZoneChanges: list.map { $0.payload == nil ? .deleteRecord(id($0.name)) : .saveRecord(id($0.name)) })
        return !list.isEmpty
    }
    private func id(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: Self.zone.zoneID) }

    func erase() async throws {
        await engine?.cancelOperations()
        do { try await container.privateCloudDatabase.deleteRecordZone(withID: Self.zone.zoneID) }
        catch let e as CKError where e.code == .zoneNotFound || e.code == .userDeletedZone {}
    }
    func stop() async { await engine?.cancelOperations(); engine = nil }

    // MARK: What the engine asks and says

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine e: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard !over else { return nil }
        let waiting = e.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        var ready: [String: CKRecord] = [:], idle: [CKSyncEngine.PendingRecordZoneChange] = []
        // About a megabyte at a time: iCloud takes no more than 400 records, or two megabytes, at once.
        var some: [CKSyncEngine.PendingRecordZoneChange] = [], size = 0
        for w in waiting {
            guard size < 1_000_000, some.count < 300 else { break }
            switch w {
            case .saveRecord(let id):
                guard let o = try? sync.outgoing(name: id.recordName), let p = o.payload else { idle.append(w); continue }
                let r = o.record.flatMap(Self.thaw) ?? CKRecord(recordType: Self.type, recordID: id)
                r.encryptedValues[Self.field] = p as NSData
                marks[id.recordName] = o.mark
                ready[id.recordName] = r; some.append(w); size += p.count
            default: some.append(w)
            }
        }
        e.state.remove(pendingRecordZoneChanges: idle)
        let now = ready
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: some) { now[$0.recordName] }
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine e: CKSyncEngine) async {
        guard !over else { return }
        do {
            switch event {
            case .stateUpdate(let s): try sync.setMeta("engine", try JSONEncoder().encode(s.stateSerialization).base64EncodedString())
            case .accountChange(let a):
                switch a.changeType {
                case .signIn: break
                case .signOut: try sync.reset(); over = true; trouble = Trouble.signedOut
                case .switchAccounts: try sync.reset(); over = true; trouble = Trouble.unavailable   // joined anew at the next look
                @unknown default: break
                }
            case .fetchedDatabaseChanges(let c):
                for d in c.deletions where d.zoneID == Self.zone.zoneID {
                    if case .encryptedDataReset = d.reason { try gone(e, keysLost: true) } else { try gone(e, keysLost: false) }
                }
            case .fetchedRecordZoneChanges(let c):
                try take(c.modifications.map(\.record), c.deletions.map(\.recordID.recordName))
                _ = try queue(e)
            case .sentDatabaseChanges(let c): if let f = c.failedZoneSaves.first { trouble = f.error }
            case .sentRecordZoneChanges(let c): try sent(c, e)
            default: break
            }
        } catch { trouble = error }
    }

    private func take(_ records: [CKRecord], _ deleted: [String]) throws {
        let t = try rebuilt(try sync.receive(records.compactMap { r in
            (r.encryptedValues[Self.field] as? Data).map { .init(name: r.recordID.recordName, payload: $0, record: Self.freeze(r)) }
        }, deleted: deleted))
        if !t.isEmpty { tell(t) }
    }

    private func sent(_ c: CKSyncEngine.Event.SentRecordZoneChanges, _ e: CKSyncEngine) throws {
        for r in c.savedRecords { try sync.sent(r.recordID.recordName, record: Self.freeze(r), mark: marks.removeValue(forKey: r.recordID.recordName)) }
        for d in c.deletedRecordIDs { try sync.removed(d.recordName) }
        for (id, error) in c.failedRecordDeletes { if error.code == .unknownItem { try sync.removed(id.recordName) } else { trouble = error } }
        var theirs: [CKRecord] = [], again: [CKSyncEngine.PendingRecordZoneChange] = []
        for f in c.failedRecordSaves {
            let name = f.record.recordID.recordName
            switch f.error.code {
            case .serverRecordChanged: if let r = f.error.serverRecord { theirs.append(r) }
            case .unknownItem: try sync.lost(name); again.append(.saveRecord(f.record.recordID))   // deleted there: made anew
            case .zoneNotFound: try sync.lost(name); e.state.add(pendingDatabaseChanges: [.saveZone(Self.zone)]); again.append(.saveRecord(f.record.recordID))
            case .userDeletedZone: over = true; erased = true; try sync.reset(); tell(["erased"]); return
            default: trouble = f.error
            }
        }
        if !theirs.isEmpty { try take(theirs, []) }
        e.state.add(pendingRecordZoneChanges: again)
        _ = try queue(e)
    }

    /// A record's version as iCloud knows it, without what is in it.
    private static func freeze(_ r: CKRecord) -> Data {
        let a = NSKeyedArchiver(requiringSecureCoding: true)
        r.encodeSystemFields(with: a)
        a.finishEncoding()
        return a.encodedData
    }
    private static func thaw(_ d: Data) -> CKRecord? {
        guard let u = try? NSKeyedUnarchiver(forReadingFrom: d) else { return nil }
        u.requiresSecureCoding = true
        return CKRecord(coder: u)
    }
}

/// What is in the way, in words for the settings page.
enum Trouble: Error {
    case signedOut, notAllowed, unavailable

    static func words(_ e: Error) -> String {
        switch e {
        case Trouble.signedOut: return "Not signed in to iCloud on this device"
        case Trouble.notAllowed: return "iCloud is not allowed on this device"
        case Trouble.unavailable: return "Waiting for iCloud"
        case let e as CKError:
            switch e.code {
            case .networkUnavailable, .networkFailure: return "Offline"
            case .quotaExceeded: return "iCloud storage is full"
            case .notAuthenticated, .accountTemporarilyUnavailable: return "iCloud asks you to sign in again, in Settings"
            case .serviceUnavailable, .requestRateLimited, .zoneBusy, .operationCancelled: return "Waiting for iCloud"
            case .partialFailure: return (e.partialErrorsByItemID?.values.first).map(words) ?? "Waiting for iCloud"
            default: return "iCloud refused: \(e.localizedDescription)"
            }
        case let e as URLError where e.code == .notConnectedToInternet: return "Offline"
        default: return "\(e)"
        }
    }
}
