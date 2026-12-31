// A night, live (plan Phase 5a): the log as the referee has it, kept current by the
// streaming service's events, as the web logger's view mode is (frontend/src/App.svelte
// connect(), client.js openStream()).
//
//   - The night is read raw (JSON, not a generated type) so no field of a record is
//     dropped; LiveLog holds it and applies each op through LogState.recordChanges /
//     metaChanges, the rules the web logger uses.
//   - The stream opens from the night's last event id (?last_event_id=, then the
//     Last-Event-ID header on reconnects), with mode=view: reading asserts no presence.
//   - An error reopens it from where it left off, backing off; a stream that goes quiet
//     for 45 seconds (the server pings every 15) is dead without saying so, and gets a
//     full fresh start, as the web's watchdog does.
//   - A finished log is shown as it is, with no stream (the web's render-only path).
//
// Offline (plan Phase 5d), as the web logger (spec 024 §G): the night and its unsent
// changes are kept on the phone (NightStore). A change that can't be sent waits there,
// marked "offline" on its row, with every later change queued behind it; when the
// connection is back (the stream reconnects or brings its next event, a load succeeds,
// the network returns, the app comes forward) the queue is sent in order. Changes
// refused then are listed for review. Opening a night without a connection shows the
// saved copy. A send can fail while the stream stays up (a blip with the phone locked
// and the meter logging, say): the stream's next ping, 15 seconds on at most, is the
// proof the server is back, and sends the queue; nothing waits for the stream to reopen.
//
// Editing (plan Phase 5b): "Edit" reopens the stream with mode=edit (which is what shows
// you as logging to the others), and each change goes through LiveLog's optimistic
// pipeline: shown at once, sent one at a time in order, settled by the answer or the
// stream's echo, rolled back on a refusal.

import CeolAPI
import CeolLogic
import CeolSession
import Foundation
import Network
import Observation
import UIKit

@Observable
final class NightModel {
    enum Status: Equatable {
        case connecting
        case live
        case reconnecting
        /// Couldn't reach the server: showing what we have, retrying.
        case offline
        /// A finished log: nothing to stream.
        case finished
    }

    let instanceID: Int
    private(set) var log: LiveLog? {
        didSet { if running { scheduleSave() } }
    }
    /// The night's bootstrap, raw: names, dates, the people settings.
    private(set) var night: JSONValue?
    private(set) var status: Status = .connecting
    private(set) var loadError: String?
    /// Who's logging right now (the stream's presence events), for the header:
    /// {person_id, arrival_seq (their colour), name, devices, away}.
    private(set) var roster: [JSONValue] = []
    /// Who's typing a tune (the stream's typing events), me included.
    private(set) var typers: [JSONValue] = []

    /// Other people's changes, a line each ("Sarah O'Connor added The Kesh"), for four
    /// seconds, three at most (spec 024 §E).
    struct Activity: Identifiable, Equatable {
        let id: Int
        let text: String
        /// The actor's colour index, if they're on the roster.
        let color: Int?
    }
    private(set) var activities: [Activity] = []
    @ObservationIgnored private var activitySeq = 0
    /// Rows someone else just changed, ringed in their colour for a moment.
    private(set) var flashes: [RecordID: Int?] = [:]

    /// Logging, not just watching.
    private(set) var editing = false
    /// Where the next tune goes.
    var cursor: Cursor = .end
    /// The row whose actions are showing (the cursor hides while one is).
    var selected: RecordID?
    /// The last refusal or failure, for a banner.
    var notice: String?
    /// A passing confirmation ("Copied 3 tunes in 2 sets").
    var flash: String?

    /// Selection mode (spec 029): tap to pick rows, drag to move, bulk actions.
    private(set) var selecting = false
    var picked: Set<RecordID> = []
    /// A drag in progress (select mode).
    var drag: LogDrag?
    /// The last bulk delete, for Undo (for eight seconds).
    private(set) var undoable: (rows: [LogRecord], count: Int)?
    private var undoSeq = 0
    /// Our own last copy: pasting it back keeps the tunes' links.
    private var lastCopy: Selection.Copy?
    /// The session's roster with tonight's check-ins (the starter picker).
    private(set) var people: [JSONValue] = []
    private(set) var peopleLoaded = false

    /// The session's vocabulary as a match index (Composer), loaded after the night.
    private(set) var vocab: VocabIndex?
    /// The typing box: search, matching, the placeholder, editing a logged tune.
    @ObservationIgnored private(set) lazy var composer = LogComposerModel(night: self)
    /// The night's audio, where the segmenter has timestamped its tunes (spec 050).
    @ObservationIgnored private(set) lazy var player = NightPlayer(instanceID: instanceID, app: app)
    @ObservationIgnored private var audioAsked = false
    /// A tune that just merged into the open set, for "Keep both" (seven seconds).
    private(set) var merged: (name: String, payload: [String: JSONValue])?
    private var mergedSeq = 0
    /// Likely-next pairings dismissed this visit ("anchor->next").
    var dismissedNext: [String] = []

    /// Bumped when the insertion point should come into view: after I log a tune, and
    /// on starting to edit (as the web keeps its active seam visible).
    private(set) var revealCursor = 0

    /// Offline changes the server refused once they were sent, for review.
    var review: [ReviewItem]?
    /// The vocabulary as it came, kept with the saved night.
    private var knownRaw: JSONValue?
    private var aliasesRaw: JSONValue?
    /// The copy on the phone, until the night loads.
    private var saved: SavedNight?
    private var stalePaint: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    /// A send failed for want of a connection: new changes queue behind it.
    private var waitingForNetwork = false
    private var flushRejects: [ReviewItem] = []
    private var synced = 0
    private let path = NWPathMonitor()

    struct ReviewItem: Identifiable, Equatable {
        let id = UUID()
        let what: String
        let why: String
    }

    /// Changes waiting on the phone for a connection.
    var queuedCount: Int { log?.queuedCount ?? 0 }

    let app: AppModel
    /// Ops waiting to go, in order.
    private var outbox: [String] = []
    private var sender: Task<Void, Never>?
    private var stream: Task<Void, Never>?
    /// Counts the loads begun (connect). Two can be under way at once (the app comes
    /// forward as the network returns, a pull to refresh): only the newest opens the
    /// stream, so there is never more than one.
    @ObservationIgnored private var connects = 0
    /// The newest event said in an activity line.
    @ObservationIgnored private var lastNoted = 0
    @ObservationIgnored private var queueRetry: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var lastAlive = Date()
    private var failures = 0
    private var running = false

    static let watchdogSeconds: TimeInterval = 45

    init(instanceID: Int, app: AppModel) {
        self.instanceID = instanceID
        self.app = app
    }

    /// Load the night and, unless it's finished, go live.
    func start() async {
        running = true
        path.pathUpdateHandler = { [weak self] p in
            guard p.status == .satisfied else { return }
            Task { @MainActor in await self?.networkBack() }
        }
        path.start(queue: .main)
        await connect()
        // the session's own tunes, kept for listening on the phone with no signal later
        if status != .offline { Task { [app, instanceID] in await KnownTunes.refresh(instanceID, app: app) } }
    }

    /// The phone has a network again: reconnect if we're not live; live, send what waited.
    private func networkBack() async {
        guard running, status != .finished, status != .connecting else { return }
        if status == .live { return await flushIfWaiting() }
        await connect()
    }

    /// A change that failed to send waits for the connection; this is a sign it is back
    /// (the stream carried an event, the network returned, the app came forward).
    private func flushIfWaiting() async {
        guard waitingForNetwork, sender == nil, !outbox.isEmpty else { return }
        await flush()
    }

    /// Test hook: pretend the phone has lost (or regained) its signal.
    func setSimulatedOffline(_ on: Bool) {
        app.simulatedOffline = on
        if on {
            stream?.cancel()
            watchdog?.cancel()
            status = .offline
        } else {
            Task { await connect() }
        }
    }

    func stop() {
        saveNow()
        player.release()
        path.cancel()
        queueRetry?.cancel()
        running = false
        if editing { app.editingNight = false }
        stream?.cancel()
        watchdog?.cancel()
        stream = nil
        watchdog = nil
    }

    /// Back in the foreground: a stream the phone suspended is likely dead. One that is
    /// still live just sends anything that waited.
    func resume() async {
        guard running, status != .finished else { return }
        if status == .live && Date().timeIntervalSince(lastAlive) <= 20 { return await flushIfWaiting() }
        await connect()
    }

    // MARK: -

    private func connect() async {
        connects += 1
        let mine = connects
        stream?.cancel()
        watchdog?.cancel()
        if log == nil {
            status = .connecting
            // The copy on the phone: shown if the load is slow (800ms) or can't happen.
            if saved == nil, let s = NightStore.load(instanceID) {
                saved = s
                stalePaint = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(800))
                    guard let self, !Task.isCancelled, self.log == nil else { return }
                    self.paintSaved()
                }
            }
        }
        do {
            let b = try await app.getJSON("/api/live/instances/\(instanceID)/bootstrap")
            stalePaint?.cancel()
            night = b
            let fresh = LiveLog(records: b["records"]?.arrayValue ?? [], meta: Self.meta(from: b), lastEventID: b["last_event_id"]?.intValue ?? 0)
            // Changes still in flight, or saved from last time, are laid over the fresh
            // log, not lost.
            let wasQueued = queuedCount
            let base = log ?? saved.map { restoredLog($0.log) }
            log = base.map { $0.rebased(onto: fresh) } ?? fresh
            if saved != nil && knownRaw == nil { knownRaw = saved?.knownTunes; aliasesRaw = saved?.knownAliases }
            saved = nil
            // (A send in flight owns the queue's head: leave the order to it.)
            if sender == nil { outbox = log?.sendOrder ?? [] }
            loadError = nil
            failures = 0
            Task { await loadVocabulary() }
            if !audioAsked {
                audioAsked = true
                Task { await player.load() }
            }
            // Send what waited before listening again, as the web does.
            if wasQueued > 0 || !outbox.isEmpty { await flush() }
        } catch {
            stalePaint?.cancel()
            if log == nil {
                if saved != nil { paintSaved() } else { loadError = loadFailureMessage(error) }
            }
            status = .offline
            retryLater()
            return
        }
        if log?.meta["log_complete"] == true && queuedCount == 0 {
            status = .finished
            return
        }
        // a newer load is under way, or has opened the stream already: it's that one's
        guard mine == connects else { return }
        openStream()
    }

    /// Show the saved copy: the night, its log with its waiting changes, the vocabulary.
    private func paintSaved() {
        guard let s = saved, log == nil else { return }
        night = s.night
        log = restoredLog(s.log)
        knownRaw = s.knownTunes
        aliasesRaw = s.knownAliases
        vocab = Composer.buildIndex(known: s.knownTunes?.arrayValue, aliases: s.knownAliases?.arrayValue)
        outbox = log?.sendOrder ?? []
        waitingForNetwork = !outbox.isEmpty
        loadError = nil
    }

    /// A saved log's unanswered changes are waiting, whatever they were doing when saved.
    private func restoredLog(_ l: LiveLog) -> LiveLog {
        var l = l
        for id in l.sendOrder { l.markQueued(id) }
        return l
    }

    /// The log's own fields, from the bootstrap (the Prefetcher builds a night's log too).
    static func meta(from b: JSONValue) -> [String: JSONValue] {
        [
            "notes": b["notes"] ?? .null, "instance_date": b["instance_date"] ?? .null,
            "session_date": b["session_date"] ?? .null, "start_time": b["start_time"] ?? .null,
            "end_time": b["end_time"] ?? .null, "instance_name": b["instance_name"] ?? .null,
            "log_complete": b["log_complete"] ?? false,
            "is_cancelled": b["is_cancelled"] ?? false,
        ]
    }

    // MARK: - Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        guard let log, let night else { return }
        NightStore.save(
            SavedNight(night: night, log: log, knownTunes: knownRaw, knownAliases: aliasesRaw, savedAt: Date()), instanceID)
    }

    private func openStream() {
        guard running, let from = log?.highWater else { return }
        // Only ever one stream: a second would say every change twice (each stream's
        // copy of an event got its own activity line).
        stream?.cancel()
        watchdog?.cancel()
        status = failures == 0 ? .connecting : .reconnecting
        lastAlive = Date()
        stream = Task { [weak self] in
            guard let self else { return }
            do {
                if self.app.simulatedOffline { throw URLError(.notConnectedToInternet) }
                let base = try await self.app.streamingBase()
                let url = base.appending(path: "live/instances/\(self.instanceID)/events")
                    .appending(queryItems: [.init(name: "last_event_id", value: String(from)), .init(name: "mode", value: self.editing ? "edit" : "view")])
                var request = self.app.authorized(URLRequest(url: url))
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                request.setValue(String(from), forHTTPHeaderField: "Last-Event-ID")
                request.timeoutInterval = 60
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode
                // A guest is streamed a night only while it is under way (the sidecar's
                // 403 otherwise): the log is as loaded, with nothing to reconnect to.
                if code == 403 && self.app.isGuest {
                    self.status = .finished
                    return
                }
                guard code == 200 else { throw URLError(.badServerResponse) }
                self.status = .live
                self.failures = 0
                self.startWatchdog()
                Task { await self.flush() }
                var parser = SSEParser(lastEventID: String(from))
                for try await byte in bytes {
                    if Task.isCancelled { return }
                    self.lastAlive = Date()
                    for event in parser.feed(CollectionOfOne(byte)) { self.handle(event) }
                }
                throw URLError(.networkConnectionLost)  // the server closed it
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                self.failures += 1
                self.status = .reconnecting
                self.roster = []
                self.typers = []
                self.watchdog?.cancel()
                // Reopen from where it left off, backing off: 1, 2, 5, 10 seconds.
                let delay = [1.0, 2, 5, 10][min(self.failures - 1, 3)]
                try? await Task.sleep(for: .seconds(delay))
                if !Task.isCancelled && self.running { self.openStream() }
            }
        }
    }

    private func handle(_ event: SSEEvent) {
        // Anything from the server, a ping included, says it can be reached: a change
        // that failed to send goes again now.
        if waitingForNetwork { Task { await flushIfWaiting() } }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(event.data.utf8)) else { return }
        switch event.type {
        case "op":
            // Each event is said once, however often it arrives (a reconnect's replay).
            // Not by the log's high-water mark: my own change's answer raises that
            // before its echo comes, and the echo is what says it while watching.
            let eid = json["event_id"]?.intValue
            if eid.map({ $0 > lastNoted }) ?? true { noteRemote(json) }
            if let eid { lastNoted = max(lastNoted, eid) }
            let changed = log?.apply(json) == true
            if changed { settleCursor() }
            if changed, log?.meta["log_complete"] == true {
                // Finished while we watched: nothing more to stream, or to edit.
                status = .finished
                stop()
                editing = false
                running = true
            }
        case "presence":
            roster = json["roster"]?.arrayValue ?? []
        case "typing":
            typers = json["typing"]?.arrayValue ?? []
        default:
            break  // ping: proof of life only
        }
        // Someone checked in or out: the attendance list changed.
        if event.type == "op", json["op_type"]?.stringValue?.hasPrefix("attendance_") == true {
            Task { await loadPeople() }
        }
    }

    // MARK: - Editing

    /// Start or stop logging: the stream reopens in the new mode.
    func setEditing(_ on: Bool) {
        guard editing != on else { return }
        if !on {
            composer.reset()
            stopTyping()
        }
        editing = on
        selected = nil
        selecting = false
        picked = []
        if on { revealCursor += 1 }
        cursor = .end
        app.editingNight = on
        guard running, status != .finished else { return }
        stream?.cancel()
        watchdog?.cancel()
        failures = 0
        openStream()
    }

    /// Log a tune at a cursor (the current one unless a placeholder captured another):
    /// {tune_id, name, tune_type}, {name} for the server to match, or {thesession_id}. A
    /// tune the open set already has merges into it, with "Keep both" offered. Returns
    /// the new row's id (temporary until the server answers: `removeLogged` follows it),
    /// or nil when it merged into a row already there.
    @discardableResult
    func logTune(_ payload: [String: JSONValue], at: Cursor? = nil) -> RecordID? {
        guard var l = log else { return nil }
        selected = nil
        let at = at ?? cursor
        let opID = LiveLog.newOpID()
        let r = l.logTune(payload, at: at, opID: opID)
        log = l
        if cursor == at { cursor = r.cursor }
        revealCursor += 1
        enqueue(r.ops)
        guard let target = r.mergedInto else { return .temp("temp-\(opID)") }
        let name = target["name"]?.stringValue ?? payload["name"]?.stringValue ?? tr("that tune")
        mergedSeq += 1
        let seq = mergedSeq
        merged = (name, payload)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(7))
            if self?.mergedSeq == seq { self?.merged = nil }
        }
        return nil
    }

    /// "Keep both": log the merged tune again as its own row at the end.
    func keepBoth() {
        guard let m = merged else { return }
        merged = nil
        logTune(m.payload.merging(["no_merge": true]) { _, b in b }, at: .end)
    }

    func dismissMerged() { merged = nil }

    /// A placeholder row while the server decides what typed text names.
    func startPlaceholder(_ text: String, at cursor: Cursor) -> String? {
        guard var l = log else { return nil }
        let id = l.startResolving(text, at: cursor)
        log = l
        return id
    }

    func dropPlaceholder(_ id: String) {
        log?.dropPlaceholder(id)
    }

    /// Relink, unlink or rename a logged tune.
    func changeTune(_ id: RecordID, _ payload: [String: JSONValue], patch: [String: JSONValue]) {
        guard var l = log, let op = l.changeTune(id, payload, patch: patch) else { return }
        log = l
        enqueue([op])
    }

    func loadVocabulary() async {
        guard !app.isGuest else { return }  // an account's (spec 060)
        guard let v = try? await app.getJSON("/api/live/instances/\(instanceID)/vocabulary") else { return }
        knownRaw = v["known_tunes"]
        aliasesRaw = v["known_aliases"]
        vocab = Composer.buildIndex(known: v["known_tunes"]?.arrayValue, aliases: v["known_aliases"]?.arrayValue)
        scheduleSave()
    }

    /// The set the cursor is building, its type and its tunes (for the suggestions).
    var cursorSegment: LogSegment? {
        guard let log else { return nil }
        return Composer.cursorSegment(
            LogState.segmentByBreaks(log.ordered), endIsOpen: !(log.ordered.last?.isBreak ?? true), cursor: cursor)
    }

    /// The cursor is after the last tune of a closed set: "End set" there means done
    /// with it (LogState.cursorAtClosedSetEnd, shared with the web).
    var atClosedSetEnd: Bool {
        guard let log else { return false }
        return LogState.cursorAtClosedSetEnd(cursor, segments: LogState.segmentByBreaks(log.ordered))
    }

    /// Leave "seam mode": the cursor back to the end of the log, no row selected (a tap
    /// on the empty part of the log, or End set at the end of a closed set).
    func leaveSeam() {
        guard editing, !selecting, cursor != .end || selected != nil else { return }
        cursor = .end
        selected = nil
        revealCursor += 1
    }

    /// The tune that usually comes next here, at the end of a set.
    var likelyNext: VocabTune? {
        guard editing, !selecting, log?.meta["log_complete"] != true, composer.resolving == nil, composer.editingID == nil
        else { return nil }
        return Composer.likelyNext(vocab, seg: cursorSegment, cursor: cursor, dismissed: dismissedNext)
    }

    func dismissLikelyNext() {
        guard let nx = likelyNext, let tid = cursorSegment?.tunes.last?["tune_id"]?.intValue else { return }
        dismissedNext.append(Composer.nextAssocKey(tid, nx.tuneID))
    }

    func endSet() {
        guard var l = log, let op = l.endSet() else { return }
        log = l
        cursor = .end
        enqueue([op])
    }

    func split(after id: RecordID) {
        guard var l = log else { return }
        let op = l.split(after: id)
        log = l
        // The spot becomes the gap between the two sets: tapping it again joins them.
        if let next = nextTune(after: id) { cursor = .newSet(next) }
        enqueue([op])
    }

    func join(breakID: RecordID, at cursor: Cursor) {
        guard var l = log else { return }
        // The gap becomes a seam inside the set: tapping it again splits it.
        if case .newSet(let first) = cursor, let prev = previousTune(before: first) { self.cursor = .after(prev) }
        guard let op = l.join(breakID: breakID) else { return }
        log = l
        enqueue([op])
    }

    /// Take back a row `logTune` added, by the id it returned: the server's id once it
    /// has answered. Offline, the removal queues behind the add and is sent with the
    /// real id.
    func removeLogged(_ id: RecordID) {
        guard let l = log else { return }
        remove(l.resolve(id))
    }

    /// A person's check of a row `logTune` added, by the id it returned (as
    /// `removeLogged` follows it): a provisional row is confirmed. A row not answered
    /// yet is confirmed where it stands; the op goes with the real id.
    func confirmLogged(_ id: RecordID) {
        guard var l = log, let op = l.confirm(l.resolve(id)) else { return }
        log = l
        enqueue([op])
    }

    func remove(_ id: RecordID) {
        guard var l = log else { return }
        if selected == id { selected = nil }
        // A cursor anchored on the row moves to the row before it (or the end).
        if cursor == .after(id) || cursor == .before(id) {
            cursor = previousTune(before: id).map { .after($0) } ?? .end
        }
        guard let op = l.remove(id) else { return }
        log = l
        enqueue([op])
    }

    func confirm(_ id: RecordID) {
        guard var l = log, let op = l.confirm(id) else { return }
        log = l
        selected = nil
        enqueue([op])
    }

    // MARK: - Selection mode

    func setSelecting(_ on: Bool) {
        selecting = on
        picked = []
        selected = nil
        drag = nil
    }

    func togglePicked(_ id: RecordID) {
        if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
    }

    func pickAll() {
        guard let log else { return }
        picked = Set(Selection.selectableIDs(LogState.segmentByBreaks(log.ordered)))
    }

    /// Add every settled tune `keep` says (the web's select-by-status): additive, as
    /// Select all is.
    func pick(where keep: (LogRecord) -> Bool) {
        guard let log else { return }
        let selectable = Set(Selection.selectableIDs(LogState.segmentByBreaks(log.ordered)))
        for r in log.ordered where keep(r) {
            if let id = r.recordID, selectable.contains(id) { picked.insert(id) }
        }
    }

    /// Move a block to a drop target; the cursor lands after it, as on the web.
    func move(_ block: Selection.DragBlock, to target: Selection.DropTarget) {
        guard var l = log else { return }
        let op = l.move(block, to: target)
        log = l
        if let last = block.tuneIDs.last { cursor = .after(last) }
        enqueue([op])
    }

    /// Delete the picked tunes in one op, with Undo.
    func deletePicked() {
        guard var l = log, let (op, rows) = l.removeMany(Array(picked)) else { return }
        log = l
        picked = []
        enqueue([op])
        offerUndo(rows)
    }

    /// A tune swiped away, with Undo, as a bulk delete has. A row the server hasn't
    /// answered for yet (just logged, or logged offline) has no id to restore by, and goes
    /// without one, as a bulk delete leaves such rows out.
    func removeWithUndo(_ id: RecordID) {
        guard let row = log?.records.first(where: { $0.recordID == id }) else { return }
        remove(id)
        if !row["_temp"].isTruthy, !row.isBreak { offerUndo([row]) }
    }

    /// "Deleted …, Undo" over the bottom bar for eight seconds.
    private func offerUndo(_ rows: [LogRecord]) {
        undoSeq += 1
        let seq = undoSeq
        undoable = (rows, rows.count)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if self?.undoSeq == seq { self?.undoable = nil }
        }
    }

    func undoDelete() {
        guard let u = undoable, var l = log else { return }
        undoable = nil
        guard let op = l.restore(u.rows) else { return }
        log = l
        enqueue([op])
    }

    func copyPicked() {
        guard let log, let copy = Selection.serializeClipboard(LogState.segmentByBreaks(log.ordered), selected: picked)
        else { return }
        lastCopy = copy
        UIPasteboard.general.string = copy.text
        let tunes = copy.rich.reduce(0) { $0 + $1.count }
        say(tr("Copied \(liveTunes(tunes)) in \(liveSets(copy.rich.count))"))
    }

    /// Paste at the cursor: our own last copy with its links, the old logger's JSON,
    /// or plain text (lines are sets, commas are tunes).
    func paste() {
        let text = UIPasteboard.general.string
        guard let plan = Selection.parseClipboard(text, lastCopy: lastCopy) ?? lastCopy.map({ (.internal, $0.rich) }),
            !plan.sets.isEmpty, var l = log
        else {
            say(tr("Nothing to paste"))
            return
        }
        let ops = l.paste(plan.sets, at: cursor)
        log = l
        enqueue(ops)
        let tunes = plan.sets.reduce(0) { $0 + $1.count }
        say(tr("Pasted \(liveTunes(tunes)) in \(liveSets(plan.sets.count))"))
    }

    /// Who started a set (nil clears it).
    func setStarter(of setTunes: [LogRecord], person: JSONValue?) {
        guard var l = log else { return }
        let id = person?["person_id"]?.intValue
        guard let op = l.setStarter(of: setTunes, personID: id, name: person.map(Self.starterName)) else { return }
        log = l
        enqueue([op])
    }

    /// Assign every set holding a picked tune to one person (or clear it).
    func assignPicked(to person: JSONValue?) {
        guard let log else { return }
        let sets = LogState.segmentByBreaks(log.ordered).filter { $0.tunes.contains { $0.recordID.map(picked.contains) ?? false } }
        for set in sets { setStarter(of: set.tunes, person: person) }
        let n = sets.count
        let name = person?["display_name"]?.stringValue ?? ""
        say(person == nil ? tr("Cleared the starter on \(liveSets(n))") : tr("Assigned \(liveSets(n)) to \(name)"))
    }

    /// "Sarah O": the web's starterAbbrev.
    static func starterName(_ p: JSONValue) -> String {
        let first = p["first_name"]?.stringValue ?? ""
        guard !first.isEmpty else { return p["display_name"]?.stringValue ?? "" }
        if let last = p["last_name"]?.stringValue, let initial = last.first { return "\(first) \(initial)" }
        return first
    }

    /// Someone else changed the log: a line saying so, and their rows flash.
    private func noteRemote(_ d: JSONValue) {
        let actor = d["actor"]?["person_id"]?.intValue
        let color = actor.flatMap { a in roster.first { $0["person_id"]?.intValue == a }?["arrival_seq"]?.intValue }
        if let text = liveActivityLine(d, me: me, viewing: !editing) {
            activitySeq += 1
            let item = Activity(id: activitySeq, text: text, color: color)
            activities = Array((activities + [item]).suffix(People.maxActivity))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                self?.activities.removeAll { $0.id == item.id }
            }
        }
        // As the web: a tune someone else added or changed, or moved, rings in their colour.
        guard let actor, actor != me else { return }
        var ids: [RecordID] = []
        switch d["op_type"]?.stringValue {
        case "add_tune", "change_tune", "set_confidence":
            if let id = RecordID(d["record"]?["session_instance_tune_id"]) { ids = [id] }
        case "move_tunes":
            ids = (d["moved_ids"]?.arrayValue ?? []).compactMap { RecordID($0) }
        default: break
        }
        for id in ids {
            flashes[id] = color
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.4))
                self?.flashes.removeValue(forKey: id)
            }
        }
    }

    /// A row a link pointed at (?highlight=, spec 052 A7): ringed in Ceol's colour, for
    /// longer than someone's change is (the web's flash-highlight, 2.6s).
    func highlight(_ id: RecordID) {
        flashes[id] = .some(nil)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            if self?.flashes[id] == .some(nil) { self?.flashes.removeValue(forKey: id) }
        }
    }

    /// Me, as the night knows me (for my own rows and my own typing).
    var me: Int? { night?["current_person"]?["person_id"]?.intValue }

    /// The session tracks attendance (spec 039); set starters need it too.
    var trackAttendance: Bool { night?["track_attendance"]?.boolValue ?? true }

    // MARK: - Typing (spec 024 §F): others see "X is typing…"

    @ObservationIgnored private var typingSentAt: Date?

    /// The box's text changed: say so at most every 3 seconds (the server forgets after
    /// 10), and say when it's empty again.
    func typed(_ text: String) {
        guard editing else { return }
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            stopTyping()
        } else if typingSentAt.map({ Date().timeIntervalSince($0) > 3 }) ?? true {
            typingSentAt = Date()
            Task { await sendTyping(true) }
        }
    }

    /// Committed, cleared, or the box let go.
    func stopTyping() {
        guard typingSentAt != nil else { return }
        typingSentAt = nil
        Task { await sendTyping(false) }
    }

    private func sendTyping(_ on: Bool) async {
        guard !app.simulatedOffline, let base = try? await app.streamingBase() else { return }
        var request = app.authorized(URLRequest(url: base.appending(path: "live/instances/\(instanceID)/typing")))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The anchor is the log's last row, as the web sends it.
        let anchor = log?.ordered.last?["session_instance_tune_id"] ?? .null
        request.httpBody = try? JSONEncoder().encode(JSONValue.object(["typing": .bool(on), "anchor": anchor]))
        _ = try? await URLSession.shared.data(for: request)  // best effort
    }

    // MARK: - The log's details (spec 052 §B15): need a connection, as on the web

    /// Notes, the date and times, the name, complete or not: one op each, answered
    /// before it shows (the stream's echo updates everyone else). Returns the answer, or
    /// nil with `why` set.
    func metaOp(_ type: String, _ fields: [String: JSONValue], label: String) async -> (answer: JSONValue?, why: String?) {
        var body = fields
        body["op_id"] = .string(LiveLog.newOpID())
        body["op_type"] = .string(type)
        do {
            let (code, answer) = try await app.postJSON("/api/live/instances/\(instanceID)/ops", body: .object(body))
            if code != 200 {
                return (nil, answer["message"]?.stringValue ?? answer["error"]?.stringValue ?? tr("That didn't save."))
            }
            if answer["rejected"].isTruthy || answer["success"] == false {
                return (answer, answer["message"]?.stringValue ?? answer["reason"]?.stringValue ?? tr("That didn't save."))
            }
            var patched = answer
            if case .object(var o) = patched, o["op_type"] == nil { o["op_type"] = .string(type); patched = .object(o) }
            for (k, v) in LogState.metaChanges(patched) { log?.meta[k] = v }
            return (answer, nil)
        } catch {
            return (nil, Self.offlineMessage(label))
        }
    }

    /// "You're offline — … needs a connection." for a metaOp's label, whole sentences so
    /// each reads right in Irish.
    private static func offlineMessage(_ label: String) -> String {
        switch label {
        case "marking complete": tr("You're offline — marking complete needs a connection.")
        case "re-opening": tr("You're offline — re-opening needs a connection.")
        case "notes": tr("You're offline — notes need a connection.")
        case "changing the date": tr("You're offline — changing the date needs a connection.")
        case "naming this log": tr("You're offline — naming this log needs a connection.")
        case "cancelling": tr("You're offline — cancelling needs a connection.")
        default: tr("You're offline — this needs a connection.")
        }
    }

    /// Mark the log complete: editing ends for everyone, and the stream closes.
    func markComplete() async -> String? {
        let r = await metaOp("mark_complete", [:], label: "marking complete")
        guard r.why == nil else { return r.why }
        log?.meta["log_complete"] = true
        setEditing(false)
        stream?.cancel()
        watchdog?.cancel()
        status = .finished
        return nil
    }

    /// Re-open a completed log: it goes live again.
    func reopen() async -> String? {
        let r = await metaOp("mark_incomplete", [:], label: "re-opening")
        guard r.why == nil else { return r.why }
        log?.meta["log_complete"] = false
        running = true
        await connect()
        return nil
    }

    // MARK: - Attendance (spec 034): needs a connection, as on the web

    func checkIn(_ person: JSONValue) async {
        guard let id = person["person_id"]?.intValue else { return }
        await attendanceOp(["op_type": "attendance_add", "person_id": JSONValue(id)], label: "Check in")
    }

    func checkOut(_ person: JSONValue) async {
        guard let id = person["person_id"]?.intValue else { return }
        await attendanceOp(["op_type": "attendance_remove", "person_id": JSONValue(id)], label: "Remove")
    }

    /// Add someone new to the session, checked in. Returns them.
    @discardableResult
    func createPerson(first: String, last: String, email: String, instruments: [String]) async -> JSONValue? {
        await attendanceOp(
            [
                "op_type": "attendance_create_person", "first_name": .string(first), "last_name": .string(last),
                "email": email.isEmpty ? .null : .string(email), "instruments": .array(instruments.map(JSONValue.string)),
            ], label: "Add person")
    }

    @discardableResult
    private func attendanceOp(_ fields: [String: JSONValue], label: String) async -> JSONValue? {
        var body = fields
        body["op_id"] = .string(LiveLog.newOpID())
        do {
            let (code, answer) = try await app.postJSON("/api/live/instances/\(instanceID)/ops", body: .object(body))
            if code != 200 || answer["success"] == false {
                notice = answer["message"]?.stringValue ?? answer["error"]?.stringValue ?? Self.attendanceFailed(label)
                return nil
            }
            await loadPeople()
            return answer["person"]
        } catch {
            notice = Self.attendanceOffline(label)
            return nil
        }
    }

    private static func attendanceFailed(_ label: String) -> String {
        switch label {
        case "Check in": tr("Check in didn't work.")
        case "Remove": tr("Remove didn't work.")
        default: tr("Add person didn't work.")
        }
    }

    private static func attendanceOffline(_ label: String) -> String {
        switch label {
        case "Check in": tr("You're offline — check in needs a connection.")
        case "Remove": tr("You're offline — remove needs a connection.")
        default: tr("You're offline — add person needs a connection.")
        }
    }

    func loadPeople() async {
        guard !app.isGuest else { return }  // an account's (spec 060)
        guard let p = try? await app.getJSON("/api/live/instances/\(instanceID)/people") else { return }
        people = p["people"]?.arrayValue ?? []
        peopleLoaded = true
    }

    func say(_ text: String) {
        flash = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if self?.flash == text { self?.flash = nil }
        }
    }

    private func nextTune(after id: RecordID) -> RecordID? {
        guard let ord = log?.ordered, let i = ord.firstIndex(where: { $0.recordID == id }) else { return nil }
        return ord[(i + 1)...].first { !$0.isBreak }?.recordID
    }

    private func previousTune(before id: RecordID) -> RecordID? {
        guard let ord = log?.ordered, let i = ord.firstIndex(where: { $0.recordID == id }) else { return nil }
        return ord[..<i].last { !$0.isBreak }?.recordID
    }

    /// A cursor on a row that has since been answered follows it to its real id; one
    /// whose row went away falls back to the end.
    private func settleCursor() {
        guard let l = log else { return }
        func fix(_ id: RecordID) -> RecordID? {
            let r = l.resolve(id)
            return l.records.contains { $0.recordID == r } ? r : nil
        }
        switch cursor {
        case .end: break
        case .after(let id): cursor = fix(id).map { .after($0) } ?? .end
        case .before(let id): cursor = fix(id).map { .before($0) } ?? .end
        case .newSet(let id): cursor = fix(id).map { .newSet($0) } ?? .end
        }
        if let sel = selected { selected = fix(sel) }
        // Rows removed elsewhere leave the selection.
        picked = Set(picked.compactMap(fix))
    }

    private func enqueue(_ ops: [PendingOp]) {
        notice = nil
        outbox += ops.map(\.opID)
        if waitingForNetwork {
            // Behind a queue: never jump ahead of changes already waiting.
            for op in ops { log?.markQueued(op.opID) }
            saveNow()
            return
        }
        if sender == nil { sender = Task { await drain() } }
    }

    /// Send what's waiting (the connection is back).
    private func flush() async {
        guard !outbox.isEmpty else { return }
        waitingForNetwork = false
        if sender == nil { sender = Task { await drain() } }
        await sender?.value
    }

    /// Send the outbox one op at a time, in order: a later op may anchor on an earlier
    /// one's row, and needs its real id. No connection: this op and everything behind
    /// it wait on the phone (the server knows an op_id it has seen, so a resend is
    /// safe). A refusal or a server error rolls the op back; a refusal of a change that
    /// waited offline is kept for review.
    private func drain() async {
        while let opID = outbox.first {
            guard let l = log, let op = l.pending[opID] else {
                outbox.removeFirst()  // settled already, by the stream's echo
                continue
            }
            guard var body = l.sendableBody(opID) else {
                // Its row never reached the server (that add was refused): nothing to send.
                log?.rollback(opID)
                outbox.removeFirst()
                if op.queued { flushRejects.append(reviewItem(op, why: tr("the tune it changed was never saved"))) }
                continue
            }
            // How long this change waited on the phone. The server places a late one by
            // when it was made: a queue sent after others have logged on past it would
            // otherwise log their sets a second time.
            body["age_ms"] = .number(Double(max(0, Int64(Date().timeIntervalSince1970 * 1000) - op.ts)))
            do {
                let (code, answer) = try await app.postJSON("/api/live/instances/\(instanceID)/ops", body: .object(body))
                // The sign-in ran out (postJSON has told the app): not a refusal of
                // this change — it and everything behind it wait, as with no signal,
                // for the next sign-in.
                if code == 401 { throw URLError(.userAuthenticationRequired) }
                outbox.removeFirst()
                if code == 200 {
                    if let reason = log?.settle(opID: opID, answer: answer) {
                        if op.queued { flushRejects.append(reviewItem(op, why: Self.reason(answer) ?? reason)) } else { notice = reason }
                    } else if op.queued {
                        synced += 1
                    }
                } else {
                    log?.rollback(opID)
                    notice = answer["message"]?.stringValue ?? answer["error"]?.stringValue ?? tr("That change wasn't saved.")
                }
                settleCursor()
            } catch {
                waitingForNetwork = true
                for id in outbox { log?.markQueued(id) }
                saveNow()
                retryQueueLater()
                break
            }
        }
        sender = nil
        if outbox.isEmpty {
            if !flushRejects.isEmpty { review = flushRejects }
            if synced > 0 { say(tr("↻ \(synced) synced")) }
            flushRejects = []
            synced = 0
            saveNow()
        }
    }

    /// The web's reconciliation wording (RECONCILE_VERB / RECONCILE_REASON).
    private func reviewItem(_ op: PendingOp, why: String) -> ReviewItem {
        let verbs = [
            "add_tune": tr("Add"), "change_tune": tr("Edit"), "remove_tune": tr("Remove"), "set_break": tr("Set break"),
            "set_confidence": tr("Confirm"), "attribute_set_starter": tr("Set starter"), "edit_notes": tr("Edit notes"),
            "move_tunes": tr("Move"), "remove_tunes": tr("Bulk remove"), "restore_tunes": tr("Restore"),
        ]
        let verb = verbs[op.opType] ?? op.opType
        let name = op.label ?? op.prev.first?["name"]?.stringValue
        return ReviewItem(what: name.map { "\(verb) “\($0)”" } ?? verb, why: why)
    }

    static func reason(_ answer: JSONValue) -> String? {
        switch answer["reason"]?.stringValue {
        case "target_deleted", "target_removed": tr("it had already been removed")
        case "not_found": tr("it no longer exists")
        default: answer["message"]?.stringValue ?? answer["reason"]?.stringValue
        }
    }

    /// A silent half-open stream never errors. If nothing arrives for 45 seconds (the
    /// server pings every 15), start over: a fresh bootstrap closes any gap.
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { return }
                if Date().timeIntervalSince(self.lastAlive) > Self.watchdogSeconds {
                    self.status = .reconnecting
                    await self.connect()
                    return
                }
            }
        }
    }

    /// A change that couldn't be sent goes again every ten seconds until it lands. The
    /// other signs that the connection is back (the stream, the network path, the app
    /// coming forward) can all stay quiet on a locked phone, and a queue that waits for
    /// the unlock lands long after others have logged past it.
    private func retryQueueLater() {
        queueRetry?.cancel()
        queueRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, !Task.isCancelled, self.running else { return }
            await self.flushIfWaiting()
        }
    }

    private func retryLater() {
        guard running else { return }
        failures += 1
        let delay = [2.0, 5, 10, 10][min(failures - 1, 3)]
        stream = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.running else { return }
            await self.connect()
        }
    }
}

extension AppModel {
    /// An authenticated request: the Bearer token and the client header, as the API
    /// client sends them.
    func authorized(_ request: URLRequest) -> URLRequest {
        var r = request
        if let token = auth.store.token() { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        r.setValue(ClientID.current, forHTTPHeaderField: "X-Ceol-Client")
        r.setValue(AppLanguage.code, forHTTPHeaderField: "Accept-Language")
        return r
    }

    /// A GET, as raw JSON: for payloads whose every field must survive (a night's records).
    func getJSON(_ path: String) async throws -> JSONValue {
        if simulatedOffline { throw URLError(.notConnectedToInternet) }
        var request = authorized(URLRequest(url: webURL(path)))
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 426 { heardRefusal(data) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            // A guest sends no token, so a 401 is only "this needs an account" (spec 060).
            if (response as? HTTPURLResponse)?.statusCode == 401, request.value(forHTTPHeaderField: "Authorization") != nil {
                signInExpired()
            }
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// A POST of raw JSON: the status code and the body (an error's body too).
    func postJSON(_ path: String, body: JSONValue) async throws -> (Int, JSONValue) {
        if simulatedOffline { throw URLError(.notConnectedToInternet) }
        var request = authorized(URLRequest(url: webURL(path)))
        request.timeoutInterval = 10
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        // The server no longer answers this build (AppModel.mustUpdate). That is not a
        // refusal of what was sent: it fails as no connection does, so the op waits.
        if http.statusCode == 426 {
            heardRefusal(data)
            throw URLError(.badServerResponse)
        }
        // A request that carried the token: a 401 means it is dead. A guest's carries none.
        if http.statusCode == 401, request.value(forHTTPHeaderField: "Authorization") != nil { signInExpired() }
        let json = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        return (http.statusCode, json)
    }

    /// The streaming service's address (app-config's streaming_base_url).
    func streamingBase() async throws -> URL {
        if let cached = streamingURL { return cached }
        let config = try await auth.appConfig()
        guard let url = URL(string: config.streamingBaseUrl) else { throw URLError(.badURL) }
        streamingURL = url
        return url
    }
}

// MARK: - Spec 057: the live logger's words in the app's language

/// "1 tune" / "3 tunes".
func liveTunes(_ n: Int) -> String { n == 1 ? tr("1 tune") : tr("\(n) tunes") }

/// "1 set" / "3 sets".
func liveSets(_ n: Int) -> String { n == 1 ? tr("1 set") : tr("\(n) sets") }

/// Someone else's change, said in a line. English is People.activityText's output
/// unchanged (it's held to the web's fixtures); in Irish the same sentence is built here,
/// verb first, as the web's livelabels.js irishActivity does.
func liveActivityLine(_ d: JSONValue, me: Int?, viewing: Bool) -> String? {
    guard let english = People.activityText(d, me: me, viewing: viewing) else { return nil }
    guard AppLanguage.code == "ga" else { return english }
    return irishActivity(d) ?? english
}

private func irishActivity(_ d: JSONValue) -> String? {
    let actor = d["actor"]?["name"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? tr("Someone")
    let rec = d["record"]
    let tune = rec?["name"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        ?? (rec?["tune_id"].isTruthy == true ? "#\(rec?["tune_id"]?.intValue.map(String.init) ?? "")" : tr("a tune"))
    let person = d["person"].isTruthy ? (d["person"]?["display_name"]?.stringValue ?? "") : nil
    func count(_ key: String) -> Int { d[key]?.arrayValue?.count ?? 0 }
    switch d["op_type"]?.stringValue {
    case "add_tune": return tr("\(actor) added \(tune)")
    case "corroborate": return tr("\(actor) also logged \(tune)")
    case "change_tune": return tr("\(actor) edited \(tune)")
    case "remove_tune": return tr("\(actor) removed \(tune)")
    case "move_tunes": return tr("\(actor) moved \(liveTunes(count("moved_ids")))")
    case "remove_tunes": return tr("\(actor) removed \(liveTunes(count("records")))")
    case "restore_tunes": return tr("\(actor) restored \(liveTunes(count("records")))")
    case "set_break": return d["removed"].isTruthy ? tr("\(actor) removed a break") : tr("\(actor) ended a set")
    case "attribute_set_starter":
        return person.map { tr("\(actor) set \($0) as starting a set") } ?? tr("\(actor) cleared a set starter")
    case "set_confidence": return tr("\(actor) confirmed \(tune)")
    case "attendance_add": return person.map { tr("\(actor) checked in \($0)") } ?? tr("\(actor) updated attendance")
    case "attendance_create_person": return person.map { tr("\(actor) added \($0)") } ?? tr("\(actor) added a player")
    case "attendance_remove": return person.map { tr("\(actor) checked out \($0)") } ?? tr("\(actor) updated attendance")
    case "edit_notes": return tr("\(actor) edited the notes")
    case "set_date":
        let movedDate = !d["previous_date"].isNullish && d["date"] != d["previous_date"]
        let movedTimes =
            (d["start_time"] != nil && d["start_time"] != d["previous_start_time"])
            || (d["end_time"] != nil && d["end_time"] != d["previous_end_time"])
        let time = liveTimeLabel(start: d["start_time"]?.stringValue, end: d["end_time"]?.stringValue)
        let date = d["session_date"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        if movedDate && movedTimes, let date, !time.isEmpty { return tr("\(actor) re-dated this log to \(date), \(time)") }
        if movedDate, let date { return tr("\(actor) re-dated this log to \(date)") }
        if movedTimes { return time.isEmpty ? tr("\(actor) cleared this log's time") : tr("\(actor) set this log's time to \(time)") }
        return tr("\(actor) re-dated this log")
    case "set_name":
        if let name = d["instance_name"]?.stringValue, !name.isEmpty { return tr("\(actor) named this log \"\(name)\"") }
        return tr("\(actor) cleared this log's name")
    case "set_cancelled":
        return d["is_cancelled"] == true ? tr("\(actor) cancelled this session") : tr("\(actor) reinstated this session")
    default: return nil
    }
}

/// A night's times ("7:00pm-10:00pm"): HomeRules' English as it is; in Irish on the
/// 24-hour clock ("19:00-22:00"), as the web's formatTime.
func liveTimeLabel(start: String?, end: String?) -> String {
    guard AppLanguage.code == "ga" else { return HomeRules.instanceTimeLabel(start: start, end: end) }
    guard let start, !start.isEmpty else { return "" }
    func hhmm(_ t: String) -> String {
        let parts = t.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]) else { return t }
        return (h < 10 ? "0" : "") + "\(h):" + parts[1]
    }
    if let end, !end.isEmpty { return hhmm(start) + "-" + hhmm(end) }
    return hhmm(start) + " - ?"
}
