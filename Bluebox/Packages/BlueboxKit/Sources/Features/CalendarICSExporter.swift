import Domain
import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Generates RFC 5545 `.ics` calendars for upcoming Bluebox releases.
///
/// Each release becomes an all-day `VEVENT` with a deterministic `UID`
/// (`bluebox-<mediaKey>-<YYYYMMDD>@bluebox.app`), so re-importing an updated
/// export updates existing events instead of duplicating them.
public enum CalendarICSExporter {
    public static let defaultFilename = "Bluebox Releases.ics"
    private static let maxLineOctets = 75

    /// Renders a complete RFC 5545 VCALENDAR string with CRLF line endings.
    public static func export(
        items: [ComingSoonItem],
        calendarName: String = "Bluebox Releases",
        calendar: Calendar = .current,
        generatedAt: Date = .now
    ) -> String {
        let stamp = formatUTCTimestamp(generatedAt)
        var lines: [String] = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Bluebox//Release Calendar//EN",
            "CALSCALE:GREGORIAN",
            "METHOD:PUBLISH",
            foldLine("X-WR-CALNAME:\(escapeText(calendarName))"),
        ]

        for item in items {
            lines.append(contentsOf: eventLines(for: item, calendar: calendar, dtstamp: stamp))
        }

        lines.append("END:VCALENDAR")
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Deterministic UID for a release on a calendar date:
    /// `bluebox-<mediaKey>-<YYYYMMDD>@bluebox.app`.
    public static func uid(for item: ComingSoonItem, calendar: Calendar = .current) -> String {
        let day = CalendarDay(date: item.date, calendar: calendar)
        let keyPart = sanitizedKey(item.id)
        return "bluebox-\(keyPart)-\(day.isoDateStamp)@bluebox.app"
    }

    /// Escapes text values per RFC 5545 §3.3.11 (`\`, `;`, `,`, and line breaks).
    public static func escapeText(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        for ch in normalized {
            switch ch {
            case "\\": out.append("\\\\")
            case ";": out.append("\\;")
            case ",": out.append("\\,")
            case "\n": out.append("\\n")
            default: out.append(ch)
            }
        }
        return out
    }

    /// Folds a single RFC 5545 content line so no line exceeds 75 UTF-8 octets
    /// (excluding CRLF), inserting `\r\n ` between folded segments without
    /// splitting multi-byte UTF-8 scalars.
    public static func foldLine(_ line: String) -> String {
        guard line.utf8.count > maxLineOctets else { return line }
        var result = ""
        result.reserveCapacity(line.count + (line.utf8.count / maxLineOctets) * 3)
        var currentOctets = 0
        for scalar in line.unicodeScalars {
            let scalarOctets = scalar.utf8.count
            if currentOctets > 0, currentOctets + scalarOctets > maxLineOctets {
                result.append("\r\n ")
                currentOctets = 1
            }
            result.unicodeScalars.append(scalar)
            currentOctets += scalarOctets
        }
        return result
    }

    // MARK: - Private helpers

    private static func eventLines(for item: ComingSoonItem, calendar: Calendar, dtstamp: String) -> [String] {
        let startDay = CalendarDay(date: item.date, calendar: calendar)
        let startDate = startDay.date(in: calendar)
        let endDate = calendar.date(byAdding: .day, value: 1, to: startDate) ?? startDate.addingTimeInterval(86_400)
        let endDay = CalendarDay(date: endDate, calendar: calendar)

        let summary: String
        let description: String
        let category: String
        switch item.kind {
        case .episode(let ep):
            if ep.name.isEmpty {
                summary = "\(item.title.name) · \(ep.code)"
            } else {
                summary = "\(item.title.name) · \(ep.code) · \(ep.name)"
            }
            description = ep.overview.isEmpty ? item.title.overview : ep.overview
            category = "TV Episode"
        case .movie:
            summary = item.title.name
            description = item.title.overview
            category = "Movie"
        }

        var lines: [String] = [
            "BEGIN:VEVENT",
            foldLine("UID:\(uid(for: item, calendar: calendar))"),
            "DTSTAMP:\(dtstamp)",
            "DTSTART;VALUE=DATE:\(startDay.isoDateStamp)",
            "DTEND;VALUE=DATE:\(endDay.isoDateStamp)",
            foldLine("SUMMARY:\(escapeText(summary))"),
        ]
        if !description.isEmpty {
            lines.append(foldLine("DESCRIPTION:\(escapeText(description))"))
        }
        lines.append("CATEGORIES:\(category)")
        lines.append("TRANSP:TRANSPARENT")
        lines.append("END:VEVENT")
        return lines
    }

    private static func sanitizedKey(_ raw: String) -> String {
        String(raw.map { ch in
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ".") {
                return ch
            }
            return "-"
        })
    }

    private static func formatUTCTimestamp(_ date: Date) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02dT%02d%02d%02dZ",
            c.year ?? 1970,
            c.month ?? 1,
            c.day ?? 1,
            c.hour ?? 0,
            c.minute ?? 0,
            c.second ?? 0
        )
    }
}

/// Transferable `.ics` payload for `ShareLink` on iOS.
public struct CalendarICSDocument: Transferable, Sendable {
    public let content: String
    public let filename: String

    public init(items: [ComingSoonItem], filename: String = CalendarICSExporter.defaultFilename) {
        self.content = CalendarICSExporter.export(items: items)
        self.filename = filename
    }

    public static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .calendarEvent) { doc in
            Data(doc.content.utf8)
        }
        .suggestedFileName { $0.filename }
    }
}

#if os(macOS)
/// Presents a native macOS save panel for exporting the `.ics` file.
@MainActor
enum CalendarICSSavePanel {
    static func save(items: [ComingSoonItem]) {
        let content = CalendarICSExporter.export(items: items)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.calendarEvent]
        panel.nameFieldStringValue = CalendarICSExporter.defaultFilename
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            try? Data(content.utf8).write(to: url, options: .atomic)
        }
    }
}
#endif
