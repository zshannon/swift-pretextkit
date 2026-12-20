import CoreGraphics

// MARK: - Internal Core

/// Internal storage shared by both `PreparedText` and `PreparedTextWithSegments`.
/// Contains all cached segment widths and metadata needed for arithmetic reflow.
struct PreparedCore: @unchecked Sendable {
    /// Per-segment measured widths.
    let widths: [Float]

    /// Advance contribution when the line ends after this segment (for fit testing).
    /// Spaces contribute 0 here (they "hang" past the line edge).
    let lineEndFitAdvances: [Float]

    /// Advance contribution when the line ends after this segment (for paint/rendering).
    let lineEndPaintAdvances: [Float]

    /// Break classification for each segment.
    let kinds: [SegmentBreakKind]

    /// True if all segments are text, space, or zero-width-break —
    /// enables a stripped-down fast-path line walker.
    let simpleLineWalkFastPath: Bool

    /// Per-grapheme widths for segments that may need overflow-wrap breaking.
    /// `nil` for segments that don't need grapheme-level breaking.
    let breakableWidths: [ContiguousArray<Float>?]

    /// Width of a visible hyphen `-` in the current font.
    /// Used when a soft-hyphen break is chosen.
    let discretionaryHyphenWidth: Float

    /// Tab stop advance: `spaceWidth * 8`.
    let tabStopAdvance: Float

    /// Hard-break chunk boundaries. Normal text has one chunk covering everything.
    /// Pre-wrap text with `\n` characters splits into multiple chunks.
    let chunks: [PreparedLineChunk]

    /// Extra advance between rendered graphemes on the same line.
    let letterSpacing: Float

    /// Per-segment flag indicating whether the segment takes letter spacing after its graphemes.
    let spacedFlags: [Bool]

    /// Per-segment flag indicating there is no break opportunity immediately before segment `i`.
    let unbrokenBefore: [Bool]

    /// Whether any segment in this core has `unbrokenBefore == true`.
    let hasUnbroken: Bool

    /// Whether the prepared text contains any soft hyphen (enables soft-hyphen overflow backtracking).
    let hasSoftHyphen: Bool

    /// Whether preserved spaces and tabs hang per CSS Text 3 §4.1.2 / §8.2 (Pretext 1.0 plain-text mode).
    /// Legacy attributed / hand-built cores default to `false` to preserve attributed line-bounds semantics.
    let hangsPreservedWhitespace: Bool

    /// Font size in points at which this core was prepared (`0` if unspecified).
    let fontSize: Float

    init(
        widths: [Float],
        lineEndFitAdvances: [Float],
        lineEndPaintAdvances: [Float],
        kinds: [SegmentBreakKind],
        simpleLineWalkFastPath: Bool,
        breakableWidths: [ContiguousArray<Float>?],
        discretionaryHyphenWidth: Float,
        tabStopAdvance: Float,
        chunks: [PreparedLineChunk],
        letterSpacing: Float = 0,
        spacedFlags: [Bool] = [],
        unbrokenBefore: [Bool] = [],
        hasSoftHyphen: Bool = false,
        hangsPreservedWhitespace: Bool = false,
        fontSize: Float = 0
    ) {
        self.widths = widths
        self.lineEndFitAdvances = lineEndFitAdvances
        self.lineEndPaintAdvances = lineEndPaintAdvances
        self.kinds = kinds
        self.simpleLineWalkFastPath = simpleLineWalkFastPath
        self.breakableWidths = breakableWidths
        self.discretionaryHyphenWidth = discretionaryHyphenWidth
        self.tabStopAdvance = tabStopAdvance
        self.chunks = chunks
        self.letterSpacing = letterSpacing
        self.spacedFlags = spacedFlags
        self.unbrokenBefore = unbrokenBefore
        self.hasUnbroken = unbrokenBefore.contains(true)
        self.hasSoftHyphen = hasSoftHyphen
        self.hangsPreservedWhitespace = hangsPreservedWhitespace
        self.fontSize = fontSize
    }

    /// The same core at another size: every width and advance multiplied by
    /// `factor` — pure arithmetic, no measuring — for text whose fonts scale
    /// uniformly. Kinds, chunks, and flags are unchanged.
    func scaled(by factor: Float) -> PreparedCore {
        PreparedCore(
            widths: widths.map { $0 * factor },
            lineEndFitAdvances: lineEndFitAdvances.map { $0 * factor },
            lineEndPaintAdvances: lineEndPaintAdvances.map { $0 * factor },
            kinds: kinds,
            simpleLineWalkFastPath: simpleLineWalkFastPath,
            breakableWidths: breakableWidths.map { widths in
                widths.map { ContiguousArray($0.map { $0 * factor }) }
            },
            discretionaryHyphenWidth: discretionaryHyphenWidth * factor,
            tabStopAdvance: tabStopAdvance * factor,
            chunks: chunks,
            letterSpacing: letterSpacing * factor,
            spacedFlags: spacedFlags,
            unbrokenBefore: unbrokenBefore,
            hasSoftHyphen: hasSoftHyphen,
            hangsPreservedWhitespace: hangsPreservedWhitespace,
            fontSize: fontSize * factor
        )
    }
}

/// A contiguous region between hard breaks.
struct PreparedLineChunk: Sendable {
    let startSegmentIndex: Int
    let endSegmentIndex: Int
    /// Includes the hard-break segment itself (for the line walker to consume it).
    let consumedEndSegmentIndex: Int
}

// MARK: - Public Types

/// The opaque result of `prepare()`.
///
/// Contains all cached segment widths and metadata needed for `layout()` to
/// compute line count and height using pure arithmetic — no CoreText calls,
/// no string work, no allocations.
///
/// Thread-safe and immutable after creation.
public struct PreparedText: @unchecked Sendable {
    let core: PreparedCore

    /// The font size in points at which this text was prepared.
    public var fontSize: CGFloat { CGFloat(core.fontSize) }
}

/// Rich variant of `PreparedText` that also exposes segment text arrays
/// for custom rendering via `layoutWithLines()`, `walkLineRanges()`, and `layoutNextLine()`.
public struct PreparedTextWithSegments: @unchecked Sendable {
    let core: PreparedCore

    /// The text of each segment, in order.
    public let segments: [String]

    /// The font size in points at which this text was prepared.
    public var fontSize: CGFloat { CGFloat(core.fontSize) }

    /// The break kind of each segment.
    public var kinds: [SegmentBreakKind] { core.kinds }

    /// The measured width of each segment.
    public var widths: [Float] { core.widths }
}

extension PreparedText {
    /// Returns a scaled copy of this prepared text by multiplying all cached widths by `factor`.
    public func scaled(by factor: CGFloat) -> PreparedText {
        PreparedText(core: core.scaled(by: Float(factor)))
    }
}

extension PreparedTextWithSegments {
    /// Returns a scaled copy of this prepared text by multiplying all cached widths by `factor`.
    public func scaled(by factor: CGFloat) -> PreparedTextWithSegments {
        PreparedTextWithSegments(core: core.scaled(by: Float(factor)), segments: segments)
    }
}
