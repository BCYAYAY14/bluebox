import Domain
@testable import Downloads
import Foundation
import Testing

/// Downloads per profile (DECISIONS.md, downloads per profile, question 8 A):
/// each download says whose it is, two profiles share one copy, and the file
/// goes only when neither wants it.
@Suite(.serialized) struct DownloadOwnersTests {
    let queue = DownloadQueueTests()
    let hash = String(repeating: "d", count: 40)

    @Test func aNewDownloadIsTheWatchingProfiles() throws {
        let m = queue.manager(runner: FakeRunner())
        m.setOwner("me")
        let r = try m.enqueue(queue.torrent(hash), key: .movie(tmdbID: 1), title: "Film")
        #expect(r.owners == ["me"])
        #expect(r.isOwned(by: "me"))
        #expect(!r.isOwned(by: "partner"))
    }

    @Test func askingForOneAnotherProfileHasSharesIt() throws {
        let m = queue.manager(runner: FakeRunner())
        m.setOwner("me")
        try m.enqueue(queue.torrent(hash), key: .movie(tmdbID: 1), title: "Film")
        m.setOwner("partner")
        // Already queued for "me": no error, and one record for both.
        let shared = try m.enqueue(queue.torrent(hash), key: .movie(tmdbID: 1), title: "Film")
        #expect(shared.owners == ["me", "partner"])
        #expect(m.all().count == 1)
        // Asking again as one that has it is still "already in the queue".
        #expect(throws: DownloadError.self) { try m.enqueue(queue.torrent(hash), key: .movie(tmdbID: 1), title: "Film") }
    }

    @Test func theFileStaysUntilNobodyWantsIt() async throws {
        let runner = FakeRunner()
        let m = queue.manager(runner: runner)
        m.setOwner("me")
        let r = try m.enqueue(queue.torrent(hash), key: .movie(tmdbID: 1), title: "Film")
        m.setOwner("partner")
        try m.enqueue(queue.torrent(hash), key: .movie(tmdbID: 1), title: "Film")

        #expect(m.release([r.id], by: "me", everyone: ["me", "partner"]).isEmpty)
        #expect(m.record(id: r.id)?.owners == ["partner"])
        #expect(m.release([r.id], by: "partner", everyone: ["me", "partner"]) == [r.id])
        #expect(m.record(id: r.id) == nil)
    }

    @Test func oneFromBeforeIsEveryonesUntilSomeoneLetsGo() throws {
        let m = queue.manager(runner: FakeRunner())
        let r = try m.enqueue(queue.torrent(hash), key: .movie(tmdbID: 1), title: "Film")  // no owner set: from before
        #expect(r.owners == nil)
        #expect(r.isOwned(by: "anyone"))
        m.release([r.id], by: "me", everyone: ["me", "partner", "kid"])
        #expect(m.record(id: r.id)?.owners == ["partner", "kid"])
    }

    @Test func ownersSurviveARelaunch() throws {
        let dir = DownloadsTests.tempDir()
        let m = queue.manager(dir, runner: FakeRunner())
        m.setOwner("me")
        try m.enqueue(queue.torrent(hash), key: .movie(tmdbID: 1), title: "Film")
        let again = DownloadManager(directory: dir, configuration: .ephemeral, startsQueue: false, monitorsNetwork: false)
        #expect(again.all().first?.owners == ["me"])
    }
}
