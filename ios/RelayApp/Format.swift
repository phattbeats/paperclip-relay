import Foundation

/// Date formatting, and the reason this file exists.
///
/// `Format` used to live at the bottom of `IssueDetailView`, which was a
/// legacy surface. Every surviving screen formats a board timestamp through
/// it, so deleting the view meant giving the enum its own host rather than
/// leaving a reader file depending on a file that no longer exists.

/// Date formatting. The board returns ISO-8601 with fractional seconds, and
/// the phone only needs "how long ago" at a glance plus an absolute stamp
/// for the detail view.
enum Format {
    private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private static let absoluteFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return isoFractional.date(from: value) ?? isoPlain.date(from: value)
    }

    static func relative(_ value: String?) -> String {
        guard let value, let parsed = date(value) else { return "—" }
        return relativeFormatter.localizedString(for: parsed, relativeTo: Date())
    }

    static func absolute(_ value: String?) -> String {
        guard let value, let parsed = date(value) else { return "—" }
        return absoluteFormatter.string(from: parsed)
    }
}
