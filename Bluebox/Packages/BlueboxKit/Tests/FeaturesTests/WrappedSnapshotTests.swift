#if os(macOS)
import AppKit
import Domain
@testable import Features
import Foundation
import ImageIO
import SwiftUI
import Testing

/// Draws each Wrapped slide, the share card and My Bluebox at phone width in
/// offscreen windows and saves PNGs, for design review. Runs only when
/// /tmp/bluebox-wrapped-shots exists.
@MainActor
@Suite struct WrappedSnapshotTests {
    nonisolated static let folder = "/tmp/bluebox-wrapped-shots"

    static func ranked(_ id: String, _ name: String, _ hours: Double, _ count: Int = 1) -> WatchStatistics.Ranked {
        .init(id: id, name: name, seconds: hours * 3600, count: count)
    }

    /// The open Blender films the demo catalogue already shows, standing in
    /// for a year of shows: their real TMDB posters (and a still for the
    /// actor, who has no photo here).
    nonisolated static let art: [(id: String, path: String)] = [
        ("tmdb:tv:1", "/t/p/w780/l98Zns4oQe1BSvbF4hJ8oL6VSf0.jpg"),   // Sintel
        ("tmdb:tv:2", "/t/p/w780/8qy3jRmaHR7f8VZh3iXCqCWfFsH.jpg"),   // Tears of Steel
        ("tmdb:tv:3", "/t/p/w780/5ZXi0oitpEgAdoJglFTc5SZF9nt.jpg"),   // Cosmos Laundromat
        ("tmdb:tv:4", "/t/p/w780/i9jJzvoXET4D9pOkoEwncSdNNER.jpg"),   // Big Buck Bunny
        ("tmdb:tv:5", "/t/p/w780/9zROtU9TkpZQrOuEaMAp68FOWLK.jpg"),   // Elephants Dream
        ("tmdb:tv:6", "/t/p/w780/753kJbZ5iS7DUomTKX9qF5Cs5NY.jpg"),   // Caminandes
        ("tmdb:movie:10", "/t/p/w780/AjWJQOogG4Irpff6K49tzrUTb1s.jpg"), // Sprite Fright
        ("actor", "/t/p/w780/fOy6SL5Zs2PFcNXwqEPIDPrLB1q.jpg"),       // a still from Tears of Steel
    ]

    static var sample: WrappedStoryData {
        var months = [TimeInterval](repeating: 0, count: 12)
        for (m, h) in [20, 18, 41, 25, 30, 22, 35, 28, 19, 33, 38, 26].enumerated() { months[m] = Double(h) * 3600 }
        var hours = [TimeInterval](repeating: 600, count: 24)
        for (h, v) in [(19, 14), (20, 26), (21, 40), (22, 52), (23, 30), (0, 12), (1, 5), (14, 4), (17, 6)] { hours[h] = Double(v) * 3600 }
        let year = WatchStatistics.Year(
            year: 2026, seconds: 412 * 3600, filmsFinished: 23, episodesFinished: 286,
            topShows: [ranked("tmdb:tv:1", "Sintel", 31, 24), ranked("tmdb:tv:2", "Tears of Steel", 24, 18),
                       ranked("tmdb:tv:3", "Cosmos Laundromat", 19, 16), ranked("tmdb:tv:4", "Big Buck Bunny", 14, 10),
                       ranked("tmdb:tv:5", "Elephants Dream", 9, 8)],
            topFilms: [ranked("tmdb:movie:10", "Sprite Fright", 1.9)],
            topGenres: [ranked("genre:16", "Animation", 120, 14), ranked("genre:14", "Fantasy", 90, 20),
                        ranked("genre:35", "Comedy", 40, 9), ranked("genre:878", "Science Fiction", 22, 4)],
            byMonth: months, byHour: hours,
            longestBinge: .init(show: MediaKey(rawValue: "tmdb:tv:6"), name: "Caminandes", episodes: 9,
                                day: Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 14))!))
        let actor = Wrapped.Actor(id: 1, name: "Ada Lindqvist", profile: nil, seconds: 55 * 3600,
                                  titles: ["Sintel", "Cosmos Laundromat", "Sprite Fright"])
        let posters = Dictionary(uniqueKeysWithValues: art.filter { $0.id != "actor" }.map {
            ($0.id, Artwork(.poster, path: "https://image.tmdb.org" + $0.path))
        })
        return WrappedStoryData(wrapped: Wrapped(figures: year, topActor: actor), posters: posters)
    }

    /// The real pictures, fetched once into the shots folder; a gradient
    /// stand-in for any that can't be had.
    static func images() async -> [String: CGImage] {
        var out = [String: CGImage]()
        for (id, path) in art {
            let file = URL(fileURLWithPath: "\(folder)/art-\(id.replacingOccurrences(of: ":", with: "-")).jpg")
            if !FileManager.default.fileExists(atPath: file.path),
               let url = URL(string: "https://image.tmdb.org" + path),
               let (data, _) = try? await URLSession.shared.data(from: url) {
                try? data.write(to: file)
            }
            if let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                out[id] = image
            } else {
                let stand = NSImage(size: NSSize(width: 200, height: 300), flipped: false) { rect in
                    NSGradient(starting: .systemTeal, ending: .black)?.draw(in: rect, angle: -70)
                    return true
                }
                out[id] = stand.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
        }
        return out
    }

    func shoot<V: View>(_ view: V, size: CGSize, wait: Int, name: String, app: AppModel, directory: String? = nil) async throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: view.environment(app))
        if directory != nil { host.sizingOptions = [] }
        window.contentView = host
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(wait))
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(directory ?? Self.folder)/\(name).png"))
        }
        window.orderOut(nil)
    }

    /// The earlier portrait-only snapshots could never catch a short laptop sheet.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BLUEBOX_WRAPPED_REVIEW_DIR"] != nil))
    func laptopWindows() async throws {
        let folder = try #require(ProcessInfo.processInfo.environment["BLUEBOX_WRAPPED_REVIEW_DIR"])
        let app = AppModel.demo()
        await app.bootstrap()
        let data = Self.sample
        let slides = WrappedSlide.slides(for: data.wrapped)
        for (i, slide) in slides.enumerated() {
            let story = WrappedStoryView(data: data, images: [:], startAt: i) {}
            // Count-ups and the ranked titles finish entering after the first second.
            try await shoot(story, size: CGSize(width: 860, height: 580), wait: 2500,
                            name: "laptop-\(slide)", app: app, directory: folder)
        }
        for slide in [WrappedSlide.intro, .guessShow, .finale] {
            let index = try #require(slides.firstIndex(of: slide))
            let story = WrappedStoryView(data: data, images: [:], startAt: index) {}
            try await shoot(story, size: CGSize(width: 540, height: 470), wait: 2100,
                            name: "small-\(slide)", app: app, directory: folder)
        }
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: WrappedSnapshotTests.folder)))
    func snapshotEverySlide() async throws {
        let app = AppModel.demo()
        await app.bootstrap()
        let data = Self.sample
        let images = await Self.images()
        let slides = WrappedSlide.slides(for: data.wrapped)
        #expect(slides.count == WrappedSlide.allCases.count)  // the sample has material for every slide
        for (i, slide) in slides.enumerated() {
            let story = WrappedStoryView(data: data, images: images, startAt: i) {}
            // Two and a half seconds: each slide's own entrance has played, none has moved on.
            try await shoot(story, size: CGSize(width: 620, height: 830), wait: 2500,
                            name: String(format: "%02d-%@", i + 1, String(describing: slide)), app: app)
        }
        // The guesses answered: the top show revealed, and the hours with the verdict.
        let guessShow = try #require(slides.firstIndex(of: .guessShow)), hours = try #require(slides.firstIndex(of: .hours))
        try await shoot(WrappedStoryView(data: data, images: images, startAt: guessShow, showGuess: "tmdb:tv:2") {},
                        size: CGSize(width: 620, height: 830), wait: 1200, name: "\(String(format: "%02d", guessShow + 1))b-guessShow-answered", app: app)
        try await shoot(WrappedStoryView(data: data, images: images, startAt: hours, hourGuess: 250) {},
                        size: CGSize(width: 620, height: 830), wait: 2800, name: "\(String(format: "%02d", hours + 1))b-hours-guessed", app: app)
        for style in WrappedShareStyle.allCases {
            try await shoot(WrappedShareCard(data: data, images: images, style: style).frame(width: 360, height: 640),
                            size: CGSize(width: 360, height: 640), wait: 300, name: "zz-share-card-\(style.rawValue)", app: app)
        }
        try await shoot(ScrollView { WrappedCard(data: data) {}.padding(20) }.background(Color.black),
                        size: CGSize(width: 390, height: 400), wait: 5000, name: "zz-my-bluebox-card", app: app)
    }

    /// My Bluebox at an iPhone's width, for the When You Watch chart's hour labels.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: WrappedSnapshotTests.folder)))
    func snapshotMyBlueboxAtPhoneWidth() async throws {
        let app = AppModel.demo()
        await app.bootstrap()
        try await shoot(NavigationStack { StatisticsPage(rhythm: .hour) }, size: CGSize(width: 390, height: 2600), wait: 3000,
                        name: "zz-my-bluebox-phone-width", app: app)
    }
}
#endif
