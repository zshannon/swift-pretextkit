import CoreGraphics
@preconcurrency import CoreText
#if canImport(UIKit)
import UIKit
#endif

// MARK: - White Space Mode

/// Controls how whitespace is handled during text analysis.
///
/// Mirrors the CSS `white-space` property behavior:
/// - `.normal`: Collapses runs of whitespace to a single space, trims edges.
/// - `.preWrap`: Preserves ordinary spaces, tabs, and hard breaks.
public enum WhiteSpaceMode: Sendable, Equatable {
    case normal
    case preWrap
}

// MARK: - Word Break Mode

/// Controls how words break across lines.
///
/// Mirrors the CSS `word-break` property behavior:
/// - `.normal`: Standard line-breaking rules (CJK breaks between graphemes).
/// - `.keepAll`: Prevents breaks within CJK word runs.
public enum WordBreakMode: Sendable, Equatable {
    case normal
    case keepAll
}

// MARK: - Pretext Error

/// Validation errors thrown by PretextKit APIs.
public enum PretextError: Error, Equatable, Sendable {
    case nonFiniteLetterSpacing
    case nonFiniteBoxWidth
}

// MARK: - Prepare Options

/// Options for the `prepare()` function.
public struct PrepareOptions: Sendable, Equatable {
    /// How whitespace should be handled. Defaults to `.normal`.
    public var whiteSpace: WhiteSpaceMode

    /// How word breaking should behave. Defaults to `.normal`.
    public var wordBreak: WordBreakMode

    /// Additional spacing between glyphs in points. Defaults to `0`.
    public var letterSpacing: CGFloat

    public init(
        whiteSpace: WhiteSpaceMode = .normal,
        wordBreak: WordBreakMode = .normal,
        letterSpacing: CGFloat = 0
    ) {
        self.whiteSpace = whiteSpace
        self.wordBreak = wordBreak
        self.letterSpacing = letterSpacing
    }

    /// Validates option values, throwing `PretextError` for invalid inputs.
    public func validate() throws {
        guard letterSpacing.isFinite else {
            throw PretextError.nonFiniteLetterSpacing
        }
    }
}

// MARK: - Font Descriptor

/// A lightweight, hashable wrapper around `CTFont` for cache keying and thread-safe use.
///
/// Unlike the JS version which uses a CSS font string like `"16px Inter"`,
/// iOS uses `CTFont` / `UIFont` objects directly.
public struct FontDescriptor: Hashable, Sendable {
    /// The underlying CoreText font.
    public let font: CTFont

    /// Cache key string: `"FontName|Size"`.
    public let cacheKey: String

    /// The font size in points.
    public let size: CGFloat

    public init(_ font: CTFont) {
        self.font = font
        let name = CTFontCopyPostScriptName(font) as String
        let size = CTFontGetSize(font)
        self.size = size
        self.cacheKey = "\(name)|\(size)"
    }

    #if canImport(UIKit)
    public init(_ uiFont: UIFont) {
        self.init(uiFont as CTFont)
    }
    #endif

    public static func == (lhs: FontDescriptor, rhs: FontDescriptor) -> Bool {
        lhs.cacheKey == rhs.cacheKey
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(cacheKey)
    }
}
