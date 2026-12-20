import CoreGraphics
import Foundation

/// Minimum unspaced segment width (points) at which emergency grapheme breaking
/// switches from standalone grapheme widths to prefix-difference advances
/// (matching pretext 1.0 `#435`).
private let prefixFitMinWidth: Float = 80

/// Upper bound on grapheme count for O(n^2) prefix-difference measurement;
/// longer segments fall back to O(n) pair-context differences (matching
/// pretext 1.0 `MAX_PREFIX_FIT_GRAPHEMES`).
private let maxPrefixFitGraphemes = 96

/// Measures per-grapheme widths within a segment for overflow-wrap breaking.
func measureGraphemeWidths(
    _ text: String,
    measurer: any TextWidthMeasuring
) -> ContiguousArray<Float>? {
    let graphemeCount = text.count
    guard graphemeCount > 1 else { return nil }
    return measurer.measureGraphemeWidths(text)
}

// MARK: - Prepared Segment Builder

/// Collects measured segments during the measurement phase, handling CJK grapheme splitting.
struct PreparedSegmentBuilder {
    var breakableWidths: [ContiguousArray<Float>?] = []
    var kinds: [SegmentBreakKind] = []
    var lineEndFitAdvances: [Float] = []
    var lineEndPaintAdvances: [Float] = []
    var segments: [String] = []
    var simpleLineWalkFastPath = true
    var spacedFlags: [Bool] = []
    var widths: [Float] = []

    /// Pre-allocate arrays when the segment count is known (non-CJK texts).
    mutating func reserveCapacity(_ n: Int) {
        widths.reserveCapacity(n)
        lineEndFitAdvances.reserveCapacity(n)
        lineEndPaintAdvances.reserveCapacity(n)
        kinds.reserveCapacity(n)
        breakableWidths.reserveCapacity(n)
        segments.reserveCapacity(n)
        spacedFlags.reserveCapacity(n)
    }

    mutating func push(
        text: String,
        width: Float,
        fitAdvance: Float,
        paintAdvance: Float,
        kind: SegmentBreakKind,
        breakable: ContiguousArray<Float>? = nil,
        spaced: Bool = false
    ) {
        widths.append(width)
        lineEndFitAdvances.append(fitAdvance)
        lineEndPaintAdvances.append(paintAdvance)
        kinds.append(kind)
        breakableWidths.append(breakable)
        segments.append(text)
        spacedFlags.append(spaced)
        if kind != .text && kind != .space && kind != .zeroWidthBreak {
            simpleLineWalkFastPath = false
        }
    }
}

// MARK: - Main Measurement

/// Result of measurement: the PreparedCore plus the segment texts and
/// per-segment letter-spacing and unbroken-boundary flags.
struct MeasurementResult {
    let core: PreparedCore
    let letterSpacing: Float
    let segments: [String]
    let spacedFlags: [Bool]
    let unbrokenBefore: [Bool]
}

/// Measures all segments in the analysis and builds the PreparedCore.
///
/// Applies internal inter-grapheme `letterSpacing` to measured segment widths
/// (skipping joined/cursive scripts, zero-width breaks, controls, hard breaks,
/// tabs, and the discretionary soft hyphen). Non-finite `letterSpacing` values
/// are sanitized to `0`; strict throwing validation belongs in
/// `PrepareOptions.validate()`.
func measureAnalysis(
    _ analysis: TextAnalysis,
    font: FontDescriptor,
    measurer: any TextWidthMeasuring,
    letterSpacing: CGFloat = 0,
    useCache: Bool = true
) -> MeasurementResult {
    let seg = analysis.segmentation
    let sanitizedSpacing: Float = letterSpacing.isFinite ? Float(letterSpacing) : 0
    let effectiveLetterSpacing: Float = sanitizedSpacing == 0 ? 0 : sanitizedSpacing
    let hasLetterSpacing = effectiveLetterSpacing != 0

    var builder = PreparedSegmentBuilder()
    builder.reserveCapacity(seg.count)
    if hasLetterSpacing || seg.hasUnbroken {
        builder.simpleLineWalkFastPath = false
    }

    let session = useCache ? sharedMetricsCache.makeSession(font: font) : nil
    defer { session?.commit() }

    let spaceWidth = session?.spaceWidth(measurer: measurer) ?? measurer.measureSpaceWidth()
    let hyphenWidth = session?.discretionaryHyphenWidth(measurer: measurer) ?? measurer.measureDiscretionaryHyphenWidth()
    let tabStopAdvance = spaceWidth * 8
    var hasSoftHyphen = false

    for i in 0..<seg.count {
        let text = seg.texts[i]
        let kind = seg.kinds[i]

        switch kind {
        case .softHyphen:
            hasSoftHyphen = true
            builder.push(
                text: text,
                width: 0,
                fitAdvance: hyphenWidth,
                paintAdvance: hyphenWidth,
                kind: kind
            )

        case .hardBreak:
            builder.push(
                text: text,
                width: 0,
                fitAdvance: 0,
                paintAdvance: 0,
                kind: kind
            )

        case .tab:
            builder.push(
                text: text,
                width: 0,
                fitAdvance: 0,
                paintAdvance: 0,
                kind: kind
            )

        case .space, .preservedSpace:
            let rawWidth = measuredMetrics(text, measurer: measurer, session: session).width
            let w = spacedNonCursiveWidth(
                rawWidth: rawWidth,
                text: text,
                letterSpacing: effectiveLetterSpacing
            )
            builder.push(
                text: text,
                width: w,
                fitAdvance: 0,
                paintAdvance: 0,
                kind: kind,
                spaced: hasLetterSpacing
            )

        case .glue:
            let rawWidth = measuredMetrics(text, measurer: measurer, session: session).width
            let w = spacedNonCursiveWidth(
                rawWidth: rawWidth,
                text: text,
                letterSpacing: effectiveLetterSpacing
            )
            builder.push(
                text: text,
                width: w,
                fitAdvance: w,
                paintAdvance: w,
                kind: kind,
                spaced: hasLetterSpacing
            )

        case .zeroWidthBreak, .zeroWidthGlue:
            builder.push(
                text: text,
                width: 0,
                fitAdvance: 0,
                paintAdvance: 0,
                kind: kind
            )

        case .control:
            let rawWidth = measuredMetrics(text, measurer: measurer, session: session).width
            builder.push(
                text: text,
                width: rawWidth,
                fitAdvance: rawWidth,
                paintAdvance: rawWidth,
                kind: kind
            )

        case .text:
            let metrics = measuredMetrics(text, measurer: measurer, session: session)
            let spacing = applyTextLetterSpacing(
                rawWidth: metrics.width,
                text: text,
                letterSpacing: effectiveLetterSpacing
            )
            let breakable = measureBreakableWidths(
                text,
                rawWidth: metrics.width,
                measurer: measurer,
                session: session
            )
            builder.push(
                text: text,
                width: spacing.width,
                fitAdvance: spacing.width,
                paintAdvance: spacing.width,
                kind: .text,
                breakable: breakable,
                spaced: spacing.isSpaced
            )
        }
    }

    let chunks = analysis.chunks.map {
        PreparedLineChunk(
            startSegmentIndex: $0.startSegmentIndex,
            endSegmentIndex: $0.endSegmentIndex,
            consumedEndSegmentIndex: $0.consumedEndSegmentIndex
        )
    }

    let core = PreparedCore(
        widths: builder.widths,
        lineEndFitAdvances: builder.lineEndFitAdvances,
        lineEndPaintAdvances: builder.lineEndPaintAdvances,
        kinds: builder.kinds,
        simpleLineWalkFastPath: builder.simpleLineWalkFastPath,
        breakableWidths: builder.breakableWidths,
        discretionaryHyphenWidth: hyphenWidth,
        tabStopAdvance: tabStopAdvance,
        chunks: chunks,
        letterSpacing: effectiveLetterSpacing,
        spacedFlags: builder.spacedFlags,
        unbrokenBefore: seg.unbrokenBefore,
        hasSoftHyphen: hasSoftHyphen,
        hangsPreservedWhitespace: true,
        fontSize: Float(font.size)
    )
    return MeasurementResult(
        core: core,
        letterSpacing: effectiveLetterSpacing,
        segments: builder.segments,
        spacedFlags: builder.spacedFlags,
        unbrokenBefore: seg.unbrokenBefore
    )
}

// MARK: - Measurement Helpers

private func measuredMetrics(
    _ text: String,
    measurer: any TextWidthMeasuring,
    session: SegmentMetricsCache.Session?
) -> SegmentMetrics {
    if let session {
        return session.metrics(for: text, measurer: measurer)
    }
    return SegmentMetrics(
        containsCJK: isCJK(text),
        width: measurer.measureWidth(text)
    )
}

private func measuredWidth(
    _ text: String,
    measurer: any TextWidthMeasuring,
    session: SegmentMetricsCache.Session?
) -> Float {
    measuredMetrics(text, measurer: measurer, session: session).width
}

/// Computes unspaced per-grapheme widths for emergency overflow-wrap breaking.
///
/// Segments narrower than `prefixFitMinWidth` (80pt) use standalone grapheme
/// widths. Segments at or above 80pt use prefix-difference advances up to
/// `maxPrefixFitGraphemes` (96) so kerned pairs like `"AV"` match shaped width,
/// and fall back to O(n) pair-context differences beyond 96 graphemes.
private func measureBreakableWidths(
    _ text: String,
    rawWidth: Float,
    measurer: any TextWidthMeasuring,
    session: SegmentMetricsCache.Session?
) -> ContiguousArray<Float>? {
    let graphemeCount = text.count
    guard graphemeCount > 1 else { return nil }

    if rawWidth >= prefixFitMinWidth {
        var widths = ContiguousArray<Float>()
        widths.reserveCapacity(graphemeCount)

        if graphemeCount <= maxPrefixFitGraphemes {
            var prefix = ""
            prefix.reserveCapacity(text.utf8.count)
            var previousWidth: Float = 0
            for (index, char) in text.enumerated() {
                prefix.append(char)
                let prefixWidth = index == graphemeCount - 1
                    ? rawWidth
                    : measuredWidth(prefix, measurer: measurer, session: session)
                widths.append(prefixWidth - previousWidth)
                previousWidth = prefixWidth
            }
            return widths
        }

        // Pair-context fallback keeps preparation linear for very long segments.
        var previousGrapheme = ""
        var previousStandalone: Float = 0
        for (index, char) in text.enumerated() {
            let grapheme = String(char)
            let standalone = measuredWidth(grapheme, measurer: measurer, session: session)
            if index == 0 {
                widths.append(standalone)
            } else {
                let pairWidth = measuredWidth(previousGrapheme + grapheme, measurer: measurer, session: session)
                widths.append(pairWidth - previousStandalone)
            }
            previousGrapheme = grapheme
            previousStandalone = standalone
        }
        return widths
    }

    guard session != nil else {
        return measurer.measureGraphemeWidths(text)
    }

    var widths = ContiguousArray<Float>()
    widths.reserveCapacity(graphemeCount)
    for char in text {
        widths.append(measuredWidth(String(char), measurer: measurer, session: session))
    }
    return widths
}

// MARK: - Letter Spacing Helpers

private func applyTextLetterSpacing(
    rawWidth: Float,
    text: String,
    letterSpacing: Float
) -> (isSpaced: Bool, width: Float) {
    guard letterSpacing != 0 else {
        return (false, rawWidth)
    }

    var totalGraphemes = 0
    var unspacedGraphemes = 0
    var lastIsCursive = false

    for char in text {
        totalGraphemes += 1
        let isCursive = isJoinedGrapheme(char)
        if isCursive {
            unspacedGraphemes += 1
        }
        lastIsCursive = isCursive
    }

    guard totalGraphemes > 0 else {
        return (false, max(0, rawWidth))
    }

    if unspacedGraphemes == totalGraphemes {
        return (false, max(0, rawWidth))
    }

    let internalGapCount = max(0, totalGraphemes - 1 - unspacedGraphemes)
    let adjusted = rawWidth + Float(internalGapCount) * letterSpacing
    return (!lastIsCursive, max(0, adjusted))
}

private func spacedNonCursiveWidth(
    rawWidth: Float,
    text: String,
    letterSpacing: Float
) -> Float {
    guard letterSpacing != 0 else { return rawWidth }
    let internalGapCount = max(0, text.count - 1)
    return max(0, rawWidth + Float(internalGapCount) * letterSpacing)
}
