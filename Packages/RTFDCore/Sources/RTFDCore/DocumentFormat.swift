import Foundation

/// Presentation mode for a document tab.
public enum DocumentViewMode: String, Codable, Sendable, CaseIterable, Hashable {
    case formatted
    case rawText

    public var toggled: DocumentViewMode {
        switch self {
        case .formatted: .rawText
        case .rawText: .formatted
        }
    }
}

/// Extensible protocol describing a supported document format in `rtfd`.
/// v1 registers Markdown; v2 adds PDF; future milestones can add `.txt` and `.docx`.
public protocol DocumentFormat: Sendable {
    var id: String { get }
    var displayName: String { get }
    var fileExtensions: Set<String> { get }
    var defaultExtension: String { get }
    var supportsRawTextEditing: Bool { get }
    var canCreateNew: Bool { get }
    var defaultViewMode: DocumentViewMode { get }
}

public extension DocumentFormat {
    var defaultExtension: String {
        fileExtensions.sorted().first ?? ""
    }

    var canCreateNew: Bool {
        supportsRawTextEditing
    }
}

/// Built-in Markdown document format (v1).
public struct MarkdownFormat: DocumentFormat, Hashable, Sendable {
    public let id = "markdown"
    public let displayName = "Markdown"
    public let fileExtensions: Set<String> = ["md", "markdown"]
    public let defaultExtension = "md"
    public let supportsRawTextEditing = true
    public let canCreateNew = true
    public let defaultViewMode: DocumentViewMode = .formatted

    public init() {}
}

/// Registry mapping file URLs and extensions to registered `DocumentFormat` implementations.
public struct DocumentFormatRegistry: Sendable {
    private let formatsByExtension: [String: any DocumentFormat]
    public let formats: [any DocumentFormat]

    public static let v1Default = DocumentFormatRegistry(formats: [MarkdownFormat()])

    public init(formats: [any DocumentFormat]) {
        self.formats = formats
        var lookup: [String: any DocumentFormat] = [:]
        for format in formats {
            for ext in format.fileExtensions {
                lookup[Self.normalizeExtension(ext)] = format
            }
        }
        self.formatsByExtension = lookup
    }

    public var supportedExtensions: Set<String> {
        Set(formatsByExtension.keys)
    }

    /// Formats that can be created as new blank files from the Explorer context menu.
    public var creatableFormats: [any DocumentFormat] {
        formats.filter(\.canCreateNew)
    }

    public func format(forID id: String) -> (any DocumentFormat)? {
        formats.first { $0.id == id }
    }

    public func format(for url: URL) -> (any DocumentFormat)? {
        format(forExtension: url.pathExtension)
    }

    public func format(forExtension ext: String) -> (any DocumentFormat)? {
        let normalized = Self.normalizeExtension(ext)
        guard !normalized.isEmpty else { return nil }
        return formatsByExtension[normalized]
    }

    public func isSupported(_ url: URL) -> Bool {
        format(for: url) != nil
    }

    public func isSupported(extension ext: String) -> Bool {
        format(forExtension: ext) != nil
    }

    public func registering(_ format: any DocumentFormat) -> DocumentFormatRegistry {
        DocumentFormatRegistry(formats: formats + [format])
    }

    private static func normalizeExtension(_ ext: String) -> String {
        ext.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
    }
}
