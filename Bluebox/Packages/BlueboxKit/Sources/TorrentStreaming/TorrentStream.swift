//
//  TorrentStream.swift
//  Bluebox
//
//  One file of a torrent being streamed: turns the server's byte reads into
//  piece requests. Pieces the player is about to need get deadlines
//  proportional to the film's bitrate (libtorrent fetches them first, from
//  the fastest peers); the rest downloads in order from the playhead. A seek
//  re-plans at once. A read that can't be served waits, nudges the swarm
//  (re-announce, extra trackers) when it stalls, and gives up with a clear
//  error rather than blocking the player forever. Written for Bluebox.
//

import Foundation

#if canImport(LibTorrentEngine)
import LibTorrentEngine

final class TorrentStream: StreamableFile, @unchecked Sendable {
    let handle: BBTorrentHandle
    let key: String
    let fileIndex: Int
    let fileName: String
    let span: FileSpan
    var length: Int64 { span.length }
    /// Path inside the torrent.
    let filePath: String
    /// Where the (partial) file is on disk now.
    var fileURL: URL { URL(fileURLWithPath: handle.savePath, isDirectory: true).appending(path: filePath) }

    /// Seconds of playback to keep requested ahead of each reader.
    static let readAheadSeconds: Double = 30
    /// How long one read waits for its piece before giving up.
    static let readTimeout: TimeInterval = 60
    /// After this long without the piece, the swarm is nudged.
    static let nudgeAfter: TimeInterval = 8
    /// Faster nudge while blocked on a seek's target piece.
    static let seekNudgeAfter: TimeInterval = 3
    /// Shortest gap between nudges during steady playback vs an active seek.
    static let nudgeCooldown: TimeInterval = 15
    static let seekNudgeCooldown: TimeInterval = 6

    private let lock = NSLock()
    private var waiters: [Int: [UUID: CheckedContinuation<Void, Error>]] = [:]
    private var readers: [UUID: Int64] = [:]
    private var readerPieces: [UUID: Int] = [:]
    /// The active playback reader (ignoring tail index reads); older readers
    /// superseded by a seek are kept out of `planDeadlines` until they close.
    private var primaryReader: UUID?
    private var supersededReaders: Set<UUID> = []
    /// While non-nil, we are waiting on a seek's first piece: deadlines stay
    /// tight on `seekFocusPieces` instead of widening to the 30 s read-ahead.
    private var seekTargetPiece: Int?
    private var seekFocusPieces: Set<Int> = []
    private var bitrate: Double
    private var cache: [Int: Data] = [:]
    private var cacheOrder: [Int] = []
    private let cacheLimit: Int
    private var observer: UUID?
    private var lastNudge = Date.distantPast
    private var mainReaderPiece: Int?
    // Metrics
    private(set) var stalls = 0
    private(set) var stallSeconds: Double = 0
    private var servedAnything = false
    var onFirstByte: (@Sendable () -> Void)?
    /// Set once the stream has been handed to the player; waits after that count as stalls.
    var playing = false
    /// Subtitle files bundled with this video, and where each starts in the torrent.
    var subtitleFiles: [(entry: TorrentFileEntry, offset: Int64)] = []

    init(handle: BBTorrentHandle, file: TorrentFileEntry, offset: Int64) {
        self.handle = handle
        key = handle.infoHash
        fileIndex = file.index
        fileName = file.name
        filePath = file.path
        span = FileSpan(offset: offset, length: file.size, pieceLength: Int64(max(1, handle.pieceLength)),
                        pieceCount: handle.pieceCount)
        bitrate = ReadAheadPlan.bitrate(fileLength: file.size, duration: nil)
        #if os(iOS) || os(tvOS)
        cacheLimit = max(3 * Int(span.pieceLength), 24 * 1024 * 1024)
        #else
        cacheLimit = max(3 * Int(span.pieceLength), 64 * 1024 * 1024)
        #endif
        observer = handle.addPieceObserver { [weak self] piece in self?.pieceArrived(Int(piece)) }
    }

    deinit {
        if let observer { handle.removePieceObserver(observer) }
    }

    func setBitrate(_ value: Double) {
        lock.withLock { bitrate = max(50_000, value) }
    }

    var currentBitrate: Double { lock.withLock { bitrate } }

    // MARK: Pieces

    func have(_ piece: Int) -> Bool { handle.havePiece(piece) }

    /// A snapshot of which pieces are in, for counting many at once.
    func pieceSnapshot() -> (Int) -> Bool {
        let map = handle.pieceMap()
        return { piece in piece >= 0 && piece < map.count && map[piece] != 0 }
    }

    private func pieceArrived(_ piece: Int) {
        let (resumed, expandReadAhead) = lock.withLock { () -> ([UUID: CheckedContinuation<Void, Error>]?, Bool) in
            let w = waiters.removeValue(forKey: piece)
            seekFocusPieces.remove(piece)
            // Once the blocking seek piece lands (or the whole focus finishes),
            // widen back from the tight focus window to the normal 30 s read-ahead.
            let done = seekTargetPiece == piece || (seekTargetPiece != nil && seekFocusPieces.isEmpty)
            if done { seekTargetPiece = nil }
            return (w, done)
        }
        resumed?.values.forEach { $0.resume() }
        if expandReadAhead { planDeadlines() }
    }

    /// Waits until `piece` is downloaded and checked.
    func waitForPiece(_ piece: Int, timeout: TimeInterval) async throws {
        if have(piece) { return }
        let id = UUID()
        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            self?.cancelWait(piece, id, error: TorrentStreamError.stalled)
        }
        defer { timer.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if handle.havePiece(piece) {
                    lock.unlock()
                    continuation.resume()
                    return
                }
                waiters[piece, default: [:]][id] = continuation
                lock.unlock()
            }
        } onCancel: { [weak self] in
            self?.cancelWait(piece, id, error: CancellationError())
        }
    }

    private func cancelWait(_ piece: Int, _ id: UUID, error: Error) {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            let c = waiters[piece]?.removeValue(forKey: id)
            if waiters[piece]?.isEmpty == true { waiters[piece] = nil }
            return c
        }
        continuation?.resume(throwing: error)
    }

    /// A downloaded piece's bytes, from the small cache or libtorrent.
    func pieceData(_ piece: Int) async throws -> Data {
        if let hit = lock.withLock({ cache[piece] }) { return hit }
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            handle.readPiece(piece) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? TorrentStreamError.stalled) }
            }
        }
        lock.withLock {
            cache[piece] = data
            cacheOrder.removeAll { $0 == piece }
            cacheOrder.append(piece)
            var total = cache.values.reduce(0) { $0 + $1.count }
            while total > cacheLimit, cacheOrder.count > 1 {
                let oldest = cacheOrder.removeFirst()
                total -= cache.removeValue(forKey: oldest)?.count ?? 0
            }
        }
        return data
    }

    // MARK: StreamableFile

    func read(offset: Int64, maxLength: Int, reader: UUID) async throws -> Data {
        guard offset < length, maxLength > 0 else { return Data() }
        let piece = span.piece(at: offset)
        if !have(piece) {
            let began = Date()
            handle.setDeadlines([0], pieces: [NSNumber(value: piece)])
            var waited = false
            while !have(piece) {
                try Task.checkCancellation()
                let elapsed = Date().timeIntervalSince(began)
                guard elapsed < Self.readTimeout else {
                    StreamMetrics.shared.event("read-timeout", ["piece": piece, "offset": offset])
                    throw TorrentStreamError.stalled
                }
                let urgent = lock.withLock { seekTargetPiece == piece || seekFocusPieces.contains(piece) }
                do {
                    try await waitForPiece(piece, timeout: urgent ? Self.seekNudgeAfter : Self.nudgeAfter)
                } catch TorrentStreamError.stalled {
                    nudge(reason: "read waited \(Int(Date().timeIntervalSince(began)))s for piece \(piece)", urgent: urgent)
                }
                waited = true
            }
            let seconds = Date().timeIntervalSince(began)
            if waited, playing, seconds >= 1 {
                lock.withLock {
                    stalls += 1
                    stallSeconds += seconds
                }
                StreamMetrics.shared.event("stall", ["seconds": (seconds * 100).rounded() / 100, "piece": piece,
                                                     "offsetMB": Int(offset / 1_048_576)])
            }
        }
        let data = try await pieceData(piece)
        let pieceStartInTorrent = Int64(piece) * span.pieceLength
        let start = Int(span.offset + offset - pieceStartInTorrent)
        guard start >= 0, start < data.count else { throw TorrentStreamError.stalled }
        let count = min(maxLength, data.count - start, Int(length - offset))
        let first = lock.withLock { () -> Bool in
            defer { servedAnything = true }
            return !servedAnything
        }
        if first { onFirstByte?() }
        return data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + count))
    }

    func readerStarted(_ reader: UUID, at offset: Int64) {
        noteActivity()
        let piece = span.piece(at: offset)
        let tail = isTailRead(offset)
        let pieceReady = have(piece)
        let (isSeek, rate) = lock.withLock { () -> (Bool, Double) in
            let activeOthers = readers.filter { $0.key != reader && !supersededReaders.contains($0.key) && !isTailRead($0.value) }
            let currentPiece = primaryReader.flatMap { readerPieces[$0] } ?? mainReaderPiece
            let seek = !tail && ReadAheadPlan.isSeek(offset: offset, piece: piece, span: span,
                                                     activeOffsets: Array(activeOthers.values),
                                                     primaryPiece: currentPiece, havePiece: pieceReady)
            readers[reader] = offset
            readerPieces[reader] = piece
            if seek {
                // Old connections often linger briefly while AVPlayer/VLC tears them down;
                // stop giving them deadlines so they don't split bandwidth with the seek.
                for id in activeOthers.keys { supersededReaders.insert(id) }
                primaryReader = reader
                mainReaderPiece = piece
            } else if !tail, primaryReader == nil {
                primaryReader = reader
                mainReaderPiece = piece
            }
            return (seek, bitrate)
        }
        if isSeek {
            focusSeek(at: offset, piece: piece, rate: rate, logEvent: true)
            if pieceReady { planDeadlines() }
            return
        }
        planDeadlines()
    }

    /// Moves sequential order and focus onto a seek point. When the target piece
    /// isn't downloaded yet, deadlines stay tight on the focus window until it
    /// lands so libtorrent doesn't dilute peer slots with pieces 30 s ahead.
    private func focusSeek(at offset: Int64, piece: Int, rate: Double, logEvent: Bool) {
        handle.clearDeadlines()
        handle.setSequential(from: piece, to: span.lastPiece)
        let haveMap = pieceSnapshot()
        if haveMap(piece) {
            lock.withLock {
                seekTargetPiece = nil
                seekFocusPieces = []
            }
            return
        }
        let focus = ReadAheadPlan.focusPieces(span: span, offset: offset, bitrate: rate, have: haveMap)
        lock.withLock {
            seekTargetPiece = piece
            seekFocusPieces = Set(focus)
        }
        if !focus.isEmpty {
            let deadlines = ReadAheadPlan.focusDeadlines(pieces: focus)
            handle.focus(on: focus.map { NSNumber(value: $0) })
            handle.setDeadlines(deadlines.map { NSNumber(value: $0.milliseconds) },
                                pieces: deadlines.map { NSNumber(value: $0.piece) })
        }
        if logEvent { StreamMetrics.shared.event("seek", ["toMB": Int(offset / 1_048_576)]) }
    }

    /// Pre-fetches around `fraction` (0…1) before AVPlayer/VLC even opens a new
    /// HTTP range. `committed` (seek tap / scrub release) reprioritizes at once;
    /// uncommitted (lingering while scrubbing) gently warms the next couple of pieces.
    func hintSeek(fraction: Double, committed: Bool) {
        guard length > 0, fraction.isFinite else { return }
        noteActivity()
        let clamped = min(max(fraction, 0), 1)
        let offset = min(max(0, Int64(Double(length) * clamped)), max(0, length - 1))
        let piece = span.piece(at: offset)
        guard !have(piece) else { return }
        if committed {
            let rate = lock.withLock { () -> Double in
                mainReaderPiece = piece
                return bitrate
            }
            focusSeek(at: offset, piece: piece, rate: rate, logEvent: false)
        } else {
            let busy = lock.withLock { seekTargetPiece != nil }
            guard !busy else { return }
            let end = min(span.lastPiece, piece + 1)
            let missing = (piece...end).filter { !have($0) }
            guard !missing.isEmpty else { return }
            handle.setDeadlines(missing.enumerated().map { NSNumber(value: 50 + $0.offset * 50) },
                                pieces: missing.map { NSNumber(value: $0) })
        }
    }

    /// Warms a future jump target (e.g. Skip Intro's end) in the background at a
    /// lower deadline than the active playhead so it never slows current playback.
    func prefetch(fraction: Double, seconds: Double = 4) {
        guard length > 0, fraction.isFinite else { return }
        let clamped = min(max(fraction, 0), 1)
        let offset = min(max(0, Int64(Double(length) * clamped)), max(0, length - 1))
        let (busy, rate) = lock.withLock { (seekTargetPiece != nil, bitrate) }
        guard !busy else { return }
        let pieces = ReadAheadPlan.focusPieces(span: span, offset: offset, bitrate: rate,
                                               seconds: seconds, maxPieces: 3, have: pieceSnapshot())
        guard !pieces.isEmpty else { return }
        handle.setDeadlines(pieces.enumerated().map { NSNumber(value: 500 + $0.offset * 100) },
                            pieces: pieces.map { NSNumber(value: $0) })
    }

    func readerAdvanced(_ reader: UUID, to offset: Int64) {
        let piece = span.piece(at: min(offset, max(0, length - 1)))
        let moved = lock.withLock { () -> Bool in
            readers[reader] = offset
            guard readerPieces[reader] != piece else { return false }
            readerPieces[reader] = piece
            if primaryReader == reader { mainReaderPiece = piece }
            return !supersededReaders.contains(reader)
        }
        if moved { planDeadlines() }
    }

    func readerFinished(_ reader: UUID) {
        lock.withLock {
            lastActivity = Date()
            readers[reader] = nil
            readerPieces[reader] = nil
            supersededReaders.remove(reader)
            if primaryReader == reader {
                primaryReader = readers.first { !supersededReaders.contains($0.key) && !isTailRead($0.value) }?.key
            }
        }
    }

    /// Reads near the end are the container's index, not playback.
    func isTailRead(_ offset: Int64) -> Bool {
        offset > length - max(16 * 1024 * 1024, length / 50)
    }

    /// Where playback is: the furthest-back active reader that isn't reading the index.
    var playhead: Int64? {
        lock.withLock {
            let positions = readers.filter { !supersededReaders.contains($0.key) && !isTailRead($0.value) }.values
            return positions.min()
        }
    }

    /// Deadlines for the next adaptive read-ahead window of every active reader.
    /// While blocked on a seek's first piece, only tail reads are added so the
    /// tight seek focus isn't diluted by pieces 30 s ahead.
    func planDeadlines() {
        let (positions, rate, seeking) = lock.withLock { () -> ([Int64], Double, Bool) in
            let active = readers.filter { !supersededReaders.contains($0.key) }.values
            return (Array(active), bitrate, seekTargetPiece != nil)
        }
        let targets = seeking ? positions.filter(isTailRead) : positions
        guard !targets.isEmpty else { return }
        let have = pieceSnapshot()
        let windowSeconds = ReadAheadPlan.adaptiveWindowSeconds(
            downloadRate: Double(handle.status().downloadRate), bitrate: rate, base: Self.readAheadSeconds)
        var best: [Int: Int] = [:]
        for position in targets {
            let tail = isTailRead(position)
            let plan = ReadAheadPlan.deadlines(span: span, position: position, bitrate: rate,
                                               seconds: tail ? 2 : windowSeconds,
                                               minimumBytes: tail ? 0 : 4 * span.pieceLength,
                                               maxPieces: 128,
                                               have: have)
            for (piece, ms) in plan { best[piece] = min(best[piece] ?? .max, ms) }
        }
        guard !best.isEmpty else { return }
        let sorted = best.sorted { $0.key < $1.key }
        handle.setDeadlines(sorted.map { NSNumber(value: $0.value) }, pieces: sorted.map { NSNumber(value: $0.key) })
    }

    /// Head and tail first: deadlines on the pieces a player reads before its
    /// first frame (the start, and the container's index at the end).
    func requestStart(headBytes: Int64, tail: Range<Int64>?) {
        let have = pieceSnapshot()
        var pieces: [Int] = []
        var deadlines: [Int] = []
        let head = span.pieces(covering: 0..<max(1, min(length, headBytes)))
        for (i, p) in head.enumerated() where !have(p) {
            pieces.append(p)
            deadlines.append(i * 40)
        }
        if let tail, !tail.isEmpty {
            for p in span.pieces(covering: tail) where !have(p) {
                pieces.append(p)
                deadlines.append(100)
            }
        }
        if !pieces.isEmpty {
            handle.setDeadlines(deadlines.map { NSNumber(value: $0) }, pieces: pieces.map { NSNumber(value: $0) })
            // The whole swarm works on these until they're in.
            handle.focus(on: pieces.map { NSNumber(value: $0) })
        }
        handle.setSequential(from: span.firstPiece, to: span.lastPiece)
    }

    /// Resume start: only the container header, index tail, and the resume
    /// offset's window are focused instead of prebuffering megabytes at 0:00.
    func requestResumeStart(headBytes: Int64, resumeOffset: Int64, resumeBytes: Int64, tail: Range<Int64>?) {
        let have = pieceSnapshot()
        var seen = Set<Int>()
        var pieces: [Int] = []
        var deadlines: [Int] = []
        func add(_ p: Int, ms: Int) {
            guard !have(p), seen.insert(p).inserted else { return }
            pieces.append(p)
            deadlines.append(ms)
        }
        for (i, p) in span.pieces(covering: 0..<max(1, min(length, headBytes))).enumerated() {
            add(p, ms: i * 30)
        }
        if let tail, !tail.isEmpty {
            for p in span.pieces(covering: tail) { add(p, ms: 60) }
        }
        let clampedResume = min(max(0, resumeOffset), max(0, length - 1))
        let resumeEnd = min(length, clampedResume + max(span.pieceLength, resumeBytes))
        for (i, p) in span.pieces(covering: clampedResume..<resumeEnd).enumerated() {
            add(p, ms: 80 + i * 40)
        }
        if !pieces.isEmpty {
            handle.setDeadlines(deadlines.map { NSNumber(value: $0) }, pieces: pieces.map { NSNumber(value: $0) })
            handle.focus(on: pieces.map { NSNumber(value: $0) })
        }
        let startPiece = span.piece(at: clampedResume)
        handle.setSequential(from: startPiece, to: span.lastPiece)
    }

    /// Re-announces to trackers, the DHT and LSD, and adds fallback trackers;
    /// at most every 15 s (or 6 s while blocked on a seek's target piece).
    func nudge(reason: String, urgent: Bool = false) {
        let cooldown = urgent ? Self.seekNudgeCooldown : Self.nudgeCooldown
        let go = lock.withLock { () -> Bool in
            guard Date().timeIntervalSince(lastNudge) > cooldown else { return false }
            lastNudge = Date()
            return true
        }
        guard go else { return }
        torrentLog.notice("stream: recovering (\(reason, privacy: .public)): re-announcing")
        StreamMetrics.shared.event("recovery", ["reason": reason])
        handle.addTrackers(DefaultTrackers.fallback)
        TorrentEngine.shared.allowOutgoingUTP(reason: reason)
        handle.reannounce()
        planDeadlines()
    }

    /// Fails every pending read (the stream is stopping).
    func cancelAll() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            defer { waiters = [:] }
            return waiters.values.flatMap(\.values)
        }
        all.forEach { $0.resume(throwing: CancellationError()) }
    }

    var stallTotals: (count: Int, seconds: Double) { lock.withLock { (stalls, stallSeconds) } }

    // MARK: Idle

    private var lastActivity = Date()
    private var pausedForIdle = false

    private func noteActivity() {
        let resume = lock.withLock { () -> Bool in
            lastActivity = Date()
            defer { pausedForIdle = false }
            return pausedForIdle
        }
        if resume {
            torrentLog.notice("stream: reader back; resuming the torrent")
            handle.resume()
        }
    }

    /// Pauses the torrent when no reader has been active for `seconds`
    /// (the player was left paused); the next read resumes it.
    func checkIdle(after seconds: TimeInterval) {
        let pause = lock.withLock { () -> Bool in
            guard readers.isEmpty, !pausedForIdle, Date().timeIntervalSince(lastActivity) > seconds else { return false }
            pausedForIdle = true
            return true
        }
        if pause {
            torrentLog.notice("stream: idle for \(Int(seconds))s; pausing the torrent")
            StreamMetrics.shared.event("idle-pause")
            handle.pause()
        }
    }
}
#endif
