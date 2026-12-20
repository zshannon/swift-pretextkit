import Foundation
import os

// MARK: - Analysis Output Types

/// The result of text analysis: normalized text, segments, and chunk boundaries.
struct TextAnalysis {
    let chunks: [AnalysisChunk]
    let normalized: String
    let segmentation: MergedSegmentation
}

/// Hard-break chunk boundaries within the segment array.
struct AnalysisChunk {
    let consumedEndSegmentIndex: Int
    let endSegmentIndex: Int
    let startSegmentIndex: Int

    init(
        startSegmentIndex: Int,
        endSegmentIndex: Int,
        consumedEndSegmentIndex: Int
    ) {
        self.startSegmentIndex = startSegmentIndex
        self.endSegmentIndex = endSegmentIndex
        self.consumedEndSegmentIndex = consumedEndSegmentIndex
    }
}

/// Item boundary metadata for single-paragraph rich-inline analysis.
struct ParagraphItemBoundaries {
    /// Whether each item is atomic (represented as a single `U+FFFC` in the joined source).
    let atomic: [Bool]
    /// UTF-16 start offset of each item in the raw joined paragraph source.
    let starts: [Int]
}

/// Result of single-paragraph rich-inline analysis: the full `TextAnalysis` plus
/// a per-UTF-16-unit map from `analysis.normalized` back into the raw joined source.
struct ParagraphTextAnalysis {
    let analysis: TextAnalysis
    let sourceOffsets: [Int]
}

/// The merged segmentation of analyzed text.
struct MergedSegmentation {
    var hasUnbroken: Bool
    var isWordLike: [Bool]
    var kinds: [SegmentBreakKind]
    var starts: [Int]
    var texts: [String]
    /// Whether there is NO line-break opportunity immediately before segment `i`.
    var unbrokenBefore: [Bool]

    init(
        texts: [String],
        isWordLike: [Bool],
        kinds: [SegmentBreakKind],
        starts: [Int],
        unbrokenBefore: [Bool]? = nil,
        hasUnbroken: Bool? = nil
    ) {
        self.texts = texts
        self.isWordLike = isWordLike
        self.kinds = kinds
        self.starts = starts
        if let unbrokenBefore {
            self.unbrokenBefore = unbrokenBefore
            self.hasUnbroken = hasUnbroken ?? unbrokenBefore.contains(true)
        } else {
            self.unbrokenBefore = [Bool](repeating: false, count: texts.count)
            self.hasUnbroken = false
        }
    }

    var count: Int { texts.count }

    /// Remove empty entries (compact in-place).
    ///
    /// Uses `removeLast(_:)` instead of `removeSubrange` to avoid
    /// intermediate range allocation — mirrors the TS `.length = n` truncation.
    mutating func compact() {
        var write = 0
        var anyUnbroken = false
        for read in 0..<texts.count {
            if texts[read].isEmpty { continue }
            if write != read {
                texts[write] = texts[read]
                isWordLike[write] = isWordLike[read]
                kinds[write] = kinds[read]
                starts[write] = starts[read]
                unbrokenBefore[write] = unbrokenBefore[read]
            }
            if unbrokenBefore[write] {
                anyUnbroken = true
            }
            write += 1
        }
        let excess = texts.count - write
        if excess > 0 {
            texts.removeLast(excess)
            isWordLike.removeLast(excess)
            kinds.removeLast(excess)
            starts.removeLast(excess)
            unbrokenBefore.removeLast(excess)
        }
        hasUnbroken = anyUnbroken
    }
}

// MARK: - Whitespace Normalization

/// Collapses ASCII whitespace runs (` `, `\t`, `\n`, `\r`, `\f`) to a single space
/// and trims leading/trailing edges (CSS `white-space: normal`).
///
/// Preserves ZWSP (`\u{200B}`), non-breaking spaces (`\u{00A0}`, `\u{202F}`, `\u{2007}`),
/// and Unicode line/paragraph separators (`\u{2028}`, `\u{2029}`).
func normalizeWhitespaceNormal(_ text: String) -> String {
    let needsNormalization = text.unicodeScalars.contains {
        $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{000C}"
    } || text.contains("  ") || text.hasPrefix(" ") || text.hasSuffix(" ")

    guard needsNormalization else { return text }

    var result = ""
    result.reserveCapacity(text.utf8.count)
    var lastWasSpace = true
    for scalar in text.unicodeScalars {
        if isCollapsibleWhitespaceScalar(scalar) {
            if !lastWasSpace {
                result.unicodeScalars.append(" ")
                lastWasSpace = true
            }
        } else {
            result.unicodeScalars.append(scalar)
            lastWasSpace = false
        }
    }

    if result.hasSuffix(" ") {
        result.removeLast()
    }
    return result
}

/// Normalizes line endings for `white-space: pre-wrap` mode:
/// collapses `\r\n`, lone `\r`, and `\u{000C}` into `\n` in a single pass.
func normalizeWhitespacePreWrap(_ text: String) -> String {
    var needsWork = false
    for s in text.unicodeScalars {
        if s == "\r" || s == "\u{000C}" {
            needsWork = true
            break
        }
    }
    guard needsWork else { return text }

    var result = ""
    result.reserveCapacity(text.utf8.count)
    var prev: Unicode.Scalar?
    for s in text.unicodeScalars {
        if s == "\n" && prev == "\r" {
            prev = s
            continue
        }
        if s == "\r" || s == "\u{000C}" {
            result.unicodeScalars.append("\n")
        } else {
            result.unicodeScalars.append(s)
        }
        prev = s
    }
    return result
}

// MARK: - Shared Locale State

private let analysisLocale = OSAllocatedUnfairLock<Locale?>(initialState: nil)

func setAnalysisLocale(_ locale: Locale?) {
    analysisLocale.withLock { $0 = locale }
}

func getAnalysisLocale() -> Locale? {
    analysisLocale.withLock { $0 }
}

// MARK: - Main Analysis Entry Points

/// Analyzes text: normalizes whitespace, runs the direct UAX #14 / WebKit-CoreText
/// line-break scanner, segments at break opportunities, and compiles hard-break chunks.
func analyzeText(
    _ text: String,
    whiteSpace: WhiteSpaceMode = .normal,
    wordBreak: WordBreakMode = .normal
) -> TextAnalysis {
    let normalized: String
    switch whiteSpace {
    case .normal:
        normalized = normalizeWhitespaceNormal(text)
    case .preWrap:
        normalized = normalizeWhitespacePreWrap(text)
    }

    guard !normalized.isEmpty else {
        return TextAnalysis(
            chunks: [],
            normalized: normalized,
            segmentation: MergedSegmentation(texts: [], isWordLike: [], kinds: [], starts: [])
        )
    }

    let segmentation = buildMergedSegmentation(normalized, whiteSpace: whiteSpace, wordBreak: wordBreak)
    let chunks = compileAnalysisChunks(segmentation, whiteSpace: whiteSpace)

    return TextAnalysis(
        chunks: chunks,
        normalized: normalized,
        segmentation: segmentation
    )
}

/// Analyzes text without normalizing whitespace, preserving exact 1:1 UTF-16 offsets
/// into the caller's source string.
func analyzeTextAsIs(
    _ text: String,
    whiteSpace: WhiteSpaceMode = .preWrap,
    wordBreak: WordBreakMode = .normal
) -> TextAnalysis {
    guard !text.isEmpty else {
        return TextAnalysis(
            chunks: [],
            normalized: text,
            segmentation: MergedSegmentation(texts: [], isWordLike: [], kinds: [], starts: [])
        )
    }

    let segmentation = buildMergedSegmentation(text, whiteSpace: whiteSpace, wordBreak: wordBreak)
    let chunks = compileAnalysisChunks(segmentation, whiteSpace: whiteSpace)

    return TextAnalysis(
        chunks: chunks,
        normalized: text,
        segmentation: segmentation
    )
}

/// Runs single-paragraph analysis on joined rich-inline item text, forcing a segment
/// boundary at every item start while preserving exact cross-item break rules and
/// atomic-item breakability on both sides.
func analyzeParagraph(
    _ text: String,
    boundaries: ParagraphItemBoundaries,
    whiteSpace: WhiteSpaceMode = .normal,
    wordBreak: WordBreakMode = .normal
) -> ParagraphTextAnalysis {
    let normalized: String
    switch whiteSpace {
    case .normal:
        normalized = normalizeWhitespaceNormal(text)
    case .preWrap:
        normalized = normalizeWhitespacePreWrap(text)
    }

    guard !normalized.isEmpty else {
        let empty = TextAnalysis(
            chunks: [],
            normalized: normalized,
            segmentation: MergedSegmentation(texts: [], isWordLike: [], kinds: [], starts: [])
        )
        return ParagraphTextAnalysis(analysis: empty, sourceOffsets: [])
    }

    let locale = getAnalysisLocale()
    var breaks = computeLineBreaks(
        normalized,
        locale: locale,
        whiteSpace: whiteSpace,
        wordBreak: wordBreak
    )
    let sourceOffsets = markParagraphItemStarts(
        boundaries: boundaries,
        breaks: &breaks,
        normalized: normalized,
        source: text,
        whiteSpace: whiteSpace
    )
    let segmentation = segmentAtLineBreaks(normalized, breaks: breaks, whiteSpace: whiteSpace)
    let chunks = compileAnalysisChunks(segmentation, whiteSpace: whiteSpace)

    return ParagraphTextAnalysis(
        analysis: TextAnalysis(
            chunks: chunks,
            normalized: normalized,
            segmentation: segmentation
        ),
        sourceOffsets: sourceOffsets
    )
}

// MARK: - Build Merged Segmentation

/// Main segmentation pipeline: UAX #14 line-break scan → segment construction.
/// Internal rather than private: `AttributedPrepare` runs it on an un-normalized string
/// so segment offsets map directly onto the caller's text.
func buildMergedSegmentation(
    _ normalized: String,
    whiteSpace: WhiteSpaceMode,
    wordBreak: WordBreakMode = .normal
) -> MergedSegmentation {
    guard !normalized.isEmpty else {
        return MergedSegmentation(texts: [], isWordLike: [], kinds: [], starts: [])
    }
    let locale = getAnalysisLocale()
    let breaks = computeLineBreaks(
        normalized,
        locale: locale,
        whiteSpace: whiteSpace,
        wordBreak: wordBreak
    )
    return segmentAtLineBreaks(normalized, breaks: breaks, whiteSpace: whiteSpace)
}

// MARK: - Chunk Compilation

/// Compiles hard-break chunk boundaries across both `.normal` and `.preWrap` modes.
///
/// Splits at every `.hardBreak` segment (`\n` in `.preWrap`, and `U+2028`/`U+2029` in any mode).
func compileAnalysisChunks(
    _ seg: MergedSegmentation,
    whiteSpace: WhiteSpaceMode = .normal
) -> [AnalysisChunk] {
    guard seg.count > 0 else { return [] }

    var chunks: [AnalysisChunk] = []
    var chunkStart = 0

    for i in 0..<seg.count where seg.kinds[i] == .hardBreak {
        chunks.append(AnalysisChunk(
            startSegmentIndex: chunkStart,
            endSegmentIndex: i,
            consumedEndSegmentIndex: i + 1
        ))
        chunkStart = i + 1
    }

    if chunkStart < seg.count {
        chunks.append(AnalysisChunk(
            startSegmentIndex: chunkStart,
            endSegmentIndex: seg.count,
            consumedEndSegmentIndex: seg.count
        ))
    }

    return chunks
}
