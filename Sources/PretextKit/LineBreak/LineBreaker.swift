import CoreGraphics
import Foundation

/// Line-fit rounding tolerance. On iOS there's only one text engine (CoreText),
/// so we use a single fixed epsilon rather than per-browser values.
let lineFitEpsilon: Float = 0.005

/// Internal representation of a laid-out line for the line walker.
struct InternalLayoutLine {
    var startSegmentIndex: Int
    var startGraphemeIndex: Int
    var endSegmentIndex: Int
    var endGraphemeIndex: Int
    var width: Float
    /// The comparisons against the maximum width that made the line, where its
    /// walker keeps them (`walkSingleLine`); `never` from the chunk walker.
    var bounds: LineWidthBounds = .never
}

// MARK: - Width Normalization & Discretionary Break Helpers

/// Normalizes a caller-supplied `maxWidth`: `NaN` lays out as unbounded (`.infinity`),
/// matching Pretext 1.0 `normalizeMaxWidth()`.
@inline(__always)
func normalizeMaxWidth(_ maxWidth: CGFloat) -> Float {
    maxWidth.isNaN ? Float.infinity : Float(maxWidth)
}

/// Whether a line ending at `(endSegmentIndex, endGraphemeIndex)` ends at a chosen
/// discretionary soft hyphen and should paint `"-"`.
///
/// A soft hyphen at the end of the text is consumed without painting a hyphen, and a
/// soft hyphen before a hard break is followed by the hard-break segment itself.
@inline(__always)
func isDiscretionaryLineEnd(
    _ core: PreparedCore,
    endSegmentIndex: Int,
    endGraphemeIndex: Int
) -> Bool {
    endGraphemeIndex == 0
        && endSegmentIndex > 0
        && endSegmentIndex < core.widths.count
        && core.kinds[endSegmentIndex - 1] == .softHyphen
}

/// Whether `kind` is a break-after segment with hanging/discretionary break semantics
/// (matching Pretext 1.0 `BREAK_AFTER_KINDS`).
@inline(__always)
private func isBreakAfterKind(_ kind: SegmentBreakKind) -> Bool {
    switch kind {
    case .preservedSpace, .softHyphen, .space, .tab, .zeroWidthBreak:
        return true
    case .control, .glue, .hardBreak, .text, .zeroWidthGlue:
        return false
    }
}

/// Whether a segment of `kind` is skipped at the start of a line.
///
/// At a paragraph or hard-break start (`atChunkStart == true`), ZWSP is real source
/// that establishes the line; after a wrapped line it is consumed.
@inline(__always)
private func consumesAtLineStart(kind: SegmentBreakKind, atChunkStart: Bool) -> Bool {
    kind == .space || kind == .softHyphen || (kind == .zeroWidthBreak && !atChunkStart)
}

/// Advances `(segmentIndex, graphemeIndex)` to the next renderable line start.
/// Returns `false` when no line remains.
func normalizePreparedLineStart(
    _ core: PreparedCore,
    segmentIndex: inout Int,
    graphemeIndex: inout Int
) -> Bool {
    let segmentCount = core.widths.count
    guard segmentIndex >= 0 && segmentIndex < segmentCount else { return false }
    if graphemeIndex > 0 {
        if let advances = core.breakableWidths[segmentIndex], graphemeIndex < advances.count {
            return true
        }
        segmentIndex += 1
        if segmentIndex >= segmentCount { return false }
        graphemeIndex = 0
    }

    var atChunkStart = segmentIndex == 0 || core.kinds[segmentIndex - 1] == .hardBreak
    while true {
        let kind = core.kinds[segmentIndex]
        if kind == .hardBreak {
            if atChunkStart {
                graphemeIndex = 0
                return true
            }
            segmentIndex += 1
            if segmentIndex >= segmentCount { return false }
            graphemeIndex = 0
            atChunkStart = true
        } else if consumesAtLineStart(kind: kind, atChunkStart: atChunkStart) {
            segmentIndex += 1
            if segmentIndex >= segmentCount { return false }
        } else {
            graphemeIndex = 0
            return true
        }
    }
}

// MARK: - Tab Advance

/// The advance of a tab piece: from `lineW` to the next tab stop, or one
/// whole stop when `lineW` stands on one. Zero when there is no stop.
///
/// Out of line, so that only a tab piece pays for the remainder, a call of
/// `fmodf` on arm64. Inlined, it is arithmetic that the optimizer can compute
/// for every piece of a line and select once the kind is known; a call that
/// it cannot inline never runs ahead of the walkers' `kind == .tab` test.
@inline(never)
func getTabAdvance(lineW: Float, tabStopAdvance: Float) -> Float {
    guard tabStopAdvance > 0 else { return 0 }
    let remainder = lineW.truncatingRemainder(dividingBy: tabStopAdvance)
    if abs(remainder) <= 1e-6 { return tabStopAdvance }
    return tabStopAdvance - remainder
}

@inline(never)
private func getPretextTabAdvance(lineW: Float, tabStopAdvance: Float) -> Float {
    guard tabStopAdvance > 0 else { return 0 }
    let remainder = lineW.truncatingRemainder(dividingBy: tabStopAdvance)
    let snap = max(1e-6 as Float, max(abs(lineW).ulp, tabStopAdvance.ulp) * 4)
    if abs(remainder) <= snap || (remainder > 0 && tabStopAdvance - remainder <= snap) {
        return tabStopAdvance
    }
    return tabStopAdvance - remainder
}

// MARK: - Terminal Letter Spacing

/// Returns the trailing letter-spacing gap owned by a laid-out line `[start, end)`.
private func getTerminalLetterSpacing(
    _ core: PreparedCore,
    startSegmentIndex: Int,
    startGraphemeIndex: Int,
    endSegmentIndex: Int,
    endGraphemeIndex: Int
) -> Float {
    let letterSpacing = core.letterSpacing
    guard letterSpacing != 0 else { return 0 }

    if endGraphemeIndex > 0 {
        return (endSegmentIndex < core.spacedFlags.count && core.spacedFlags[endSegmentIndex])
            ? letterSpacing
            : 0
    }

    let segmentCount = core.widths.count
    if isDiscretionaryLineEnd(core, endSegmentIndex: endSegmentIndex, endGraphemeIndex: endGraphemeIndex) {
        return 0
    }

    // A run of preserved spaces and tabs that hangs at a wrapped line end already
    // charged the gap after the glyph before it.
    if endSegmentIndex > startSegmentIndex,
       endSegmentIndex < segmentCount,
       core.kinds[endSegmentIndex] != .hardBreak
    {
        let prevKind = core.kinds[endSegmentIndex - 1]
        if prevKind == .preservedSpace || prevKind == .tab {
            return 0
        }
    }

    var i = endSegmentIndex - 1
    while i >= startSegmentIndex {
        let kind = core.kinds[i]
        let spaced = i < core.spacedFlags.count ? core.spacedFlags[i] : false
        if kind == .space || (kind != .control && kind != .tab && !spaced) {
            i -= 1
            continue
        }
        return spaced ? letterSpacing : 0
    }

    return 0
}

// MARK: - Simple Line Counter (Fast Path)

/// Ultra-fast line counter for text that only contains `.text`, `.space`,
/// and `.zeroWidthBreak` segments with no `letterSpacing` and no unbroken boundaries.
///
/// This is the hot path: pure arithmetic on cached widths, zero allocations.
func countPreparedLinesSimple(_ core: PreparedCore, maxWidth: Float) -> Int {
    let segmentCount = core.widths.count
    guard segmentCount > 0 else { return 0 }

    let fitLimit = max(0 as Float, maxWidth) + lineFitEpsilon
    var count = 0
    var lineW: Float = 0
    var hasContent = false

    return core.widths.withUnsafeBufferPointer { widthsBuf in
        core.kinds.withUnsafeBufferPointer { kindsBuf in
            core.breakableWidths.withUnsafeBufferPointer { breakableBuf in
                for i in 0..<segmentCount {
                    let kind = kindsBuf[i]
                    let w = widthsBuf[i]

                    if hasContent {
                        if lineW + w <= fitLimit {
                            lineW += w
                            continue
                        }
                        count += 1
                        lineW = 0
                        hasContent = false
                        if kind != .text { continue }
                    } else if kind == .space || (kind == .zeroWidthBreak && i > 0) {
                        continue
                    }

                    if w <= fitLimit {
                        lineW += w
                        hasContent = true
                        continue
                    }

                    guard let advances = breakableBuf[i] else {
                        lineW += w
                        hasContent = true
                        continue
                    }

                    let advCount = advances.count
                    var g = 0
                    while g < advCount {
                        lineW += advances[g]
                        g += 1
                        while g < advCount && lineW + advances[g] <= fitLimit {
                            lineW += advances[g]
                            g += 1
                        }
                        if g < advCount {
                            count += 1
                            lineW = 0
                        } else {
                            hasContent = true
                        }
                    }
                }

                return count + (hasContent ? 1 : 0)
            }
        }
    }
}

// MARK: - Line Counting, Stats & Walking Entry Points

/// Full-featured line counter that handles all segment kinds:
/// tabs, soft hyphens, hard breaks, preserved spaces, glue, controls, and letter spacing.
func countPreparedLines(_ core: PreparedCore, maxWidth: Float) -> Int {
    if !core.hangsPreservedWhitespace {
        return countPreparedLinesLegacy(core, maxWidth: maxWidth)
    }
    if core.simpleLineWalkFastPath {
        return countPreparedLinesSimple(core, maxWidth: maxWidth)
    }
    return measurePreparedLineStats(core, maxWidth: maxWidth).lineCount
}

/// Measures line count and maximum painted line width at `maxWidth` with zero string allocations.
func measurePreparedLineStats(_ core: PreparedCore, maxWidth: Float) -> LineStats {
    guard !core.widths.isEmpty else {
        return LineStats(lineCount: 0, maxLineWidth: 0)
    }
    if !core.hangsPreservedWhitespace {
        var lineCount = 0
        var maxLineWidth: Float = 0
        walkPreparedLinesLegacy(core, maxWidth: maxWidth) { line in
            lineCount += 1
            let w = max(0 as Float, line.width)
            if w > maxLineWidth { maxLineWidth = w }
        }
        return LineStats(lineCount: lineCount, maxLineWidth: CGFloat(maxLineWidth))
    }

    var lineCount = 0
    var maxLineWidth: Float = 0
    walkPreparedLinesRaw(
        core,
        maxWidth: maxWidth,
        lineCount: &lineCount,
        maxLineWidth: &maxLineWidth,
        onLine: nil
    )
    return LineStats(lineCount: lineCount, maxLineWidth: CGFloat(maxLineWidth))
}

/// Walks all lines, calling `onLine` for each. Used by `layoutWithLines()` and `walkLineRanges()`.
func walkPreparedLines(
    _ core: PreparedCore,
    maxWidth: Float,
    onLine: (InternalLayoutLine) -> Void
) {
    guard !core.widths.isEmpty else { return }
    if !core.hangsPreservedWhitespace {
        walkPreparedLinesLegacy(core, maxWidth: maxWidth, onLine: onLine)
        return
    }
    var lineCount = 0
    var maxLineWidth: Float = 0
    withoutActuallyEscaping(onLine) { escapingOnLine in
        walkPreparedLinesRaw(
            core,
            maxWidth: maxWidth,
            lineCount: &lineCount,
            maxLineWidth: &maxLineWidth,
            onLine: escapingOnLine
        )
    }
}

/// Steps one line range at a time from `start` at `maxWidth`.
func stepPreparedLineRange(
    _ core: PreparedCore,
    maxWidth: Float,
    start: LayoutCursor
) -> LayoutLineRange? {
    let segmentCount = core.widths.count
    guard start.segmentIndex >= 0 && start.segmentIndex < segmentCount else { return nil }

    if !core.hangsPreservedWhitespace {
        var result: LayoutLineRange?
        walkSingleLineLegacy(core, start: start, maxWidth: maxWidth) { line in
            result = LayoutLineRange(
                width: CGFloat(max(0 as Float, line.width)),
                start: LayoutCursor(segmentIndex: line.startSegmentIndex, graphemeIndex: line.startGraphemeIndex),
                end: LayoutCursor(segmentIndex: line.endSegmentIndex, graphemeIndex: line.endGraphemeIndex),
                bounds: line.bounds
            )
        }
        return result
    }

    var segIdx = start.segmentIndex
    var graphIdx = max(0, start.graphemeIndex)
    guard normalizePreparedLineStart(core, segmentIndex: &segIdx, graphemeIndex: &graphIdx) else {
        return nil
    }

    let lineStartSegmentIndex = segIdx
    let lineStartGraphemeIndex = graphIdx

    if core.simpleLineWalkFastPath {
        let width = stepPreparedSimpleLine(
            core,
            segmentIndex: &segIdx,
            graphemeIndex: &graphIdx,
            maxWidth: maxWidth
        )
        return LayoutLineRange(
            width: CGFloat(max(0 as Float, width)),
            start: LayoutCursor(segmentIndex: lineStartSegmentIndex, graphemeIndex: lineStartGraphemeIndex),
            end: LayoutCursor(segmentIndex: segIdx, graphemeIndex: graphIdx)
        )
    }

    var lineCount = 0
    var maxLineWidth: Float = 0
    var result: LayoutLineRange?
    walkPreparedComplexLines(
        core,
        segmentIndex: &segIdx,
        graphemeIndex: &graphIdx,
        maxWidth: maxWidth,
        lineCount: &lineCount,
        maxLineWidth: &maxLineWidth,
        singleLine: true
    ) { line in
        result = LayoutLineRange(
            width: CGFloat(max(0 as Float, line.width)),
            start: LayoutCursor(segmentIndex: line.startSegmentIndex, graphemeIndex: line.startGraphemeIndex),
            end: LayoutCursor(segmentIndex: line.endSegmentIndex, graphemeIndex: line.endGraphemeIndex)
        )
    }
    return result
}

// MARK: - 1.0 Line Walkers

/// Walks every line of a 1.0 `PreparedCore`, accumulating stats and optionally visiting each line.
private func walkPreparedLinesRaw(
    _ core: PreparedCore,
    maxWidth: Float,
    lineCount: inout Int,
    maxLineWidth: inout Float,
    onLine: ((InternalLayoutLine) -> Void)?
) {
    let segmentCount = core.widths.count
    guard segmentCount > 0 else { return }

    var segIdx = 0
    var graphIdx = 0

    if !core.simpleLineWalkFastPath {
        if normalizePreparedLineStart(core, segmentIndex: &segIdx, graphemeIndex: &graphIdx) {
            walkPreparedComplexLines(
                core,
                segmentIndex: &segIdx,
                graphemeIndex: &graphIdx,
                maxWidth: maxWidth,
                lineCount: &lineCount,
                maxLineWidth: &maxLineWidth,
                singleLine: false,
                onLine: onLine
            )
        }
        return
    }

    core.kinds.withUnsafeBufferPointer { kindsBuf in
        while true {
            var startSegmentIndex = segIdx
            if graphIdx == 0 {
                let atTextStart = startSegmentIndex == 0
                while startSegmentIndex < segmentCount
                    && consumesAtLineStart(kind: kindsBuf[startSegmentIndex], atChunkStart: atTextStart)
                {
                    startSegmentIndex += 1
                }
            }
            if startSegmentIndex >= segmentCount { return }

            let startGraphemeIndex = graphIdx
            segIdx = startSegmentIndex
            let rawWidth = stepPreparedSimpleLine(
                core,
                segmentIndex: &segIdx,
                graphemeIndex: &graphIdx,
                maxWidth: maxWidth
            )
            let clampedWidth = max(0 as Float, rawWidth)
            lineCount += 1
            if clampedWidth > maxLineWidth { maxLineWidth = clampedWidth }
            onLine?(InternalLayoutLine(
                startSegmentIndex: startSegmentIndex,
                startGraphemeIndex: startGraphemeIndex,
                endSegmentIndex: segIdx,
                endGraphemeIndex: graphIdx,
                width: clampedWidth
            ))
        }
    }
}

/// Steps one line of a fast-path `PreparedCore` from a normalized line start.
private func stepPreparedSimpleLine(
    _ core: PreparedCore,
    segmentIndex: inout Int,
    graphemeIndex: inout Int,
    maxWidth: Float
) -> Float {
    let fitLimit = max(0 as Float, maxWidth) + lineFitEpsilon
    let start = segmentIndex
    let segmentCount = core.widths.count

    return core.widths.withUnsafeBufferPointer { widthsBuf in
        core.kinds.withUnsafeBufferPointer { kindsBuf in
            core.breakableWidths.withUnsafeBufferPointer { breakableBuf in
                let startW = widthsBuf[start]
                var lineW: Float

                if graphemeIndex > 0 || (startW > fitLimit && breakableBuf[start] != nil) {
                    if let fitAdvances = breakableBuf[start], graphemeIndex < fitAdvances.count {
                        var g = graphemeIndex + 1
                        lineW = fitAdvances[g - 1]
                        while g < fitAdvances.count {
                            if lineW + fitAdvances[g] > fitLimit {
                                segmentIndex = start
                                graphemeIndex = g
                                return lineW
                            }
                            lineW += fitAdvances[g]
                            g += 1
                        }
                    } else {
                        lineW = startW
                    }
                } else {
                    lineW = startW
                }

                var i = start + 1
                while i < segmentCount {
                    let w = widthsBuf[i]
                    if lineW + w > fitLimit {
                        let hangs = isBreakAfterKind(kindsBuf[i])
                        segmentIndex = hangs ? i + 1 : i
                        graphemeIndex = 0
                        return (!hangs && isBreakAfterKind(kindsBuf[i - 1]))
                            ? lineW - widthsBuf[i - 1]
                            : lineW
                    }
                    lineW += w
                    i += 1
                }

                segmentIndex = segmentCount
                graphemeIndex = 0
                return lineW
            }
        }
    }
}

/// Full Pretext 1.0 line walker handling pre-wrap hanging spaces/tabs, soft-hyphen
/// overflow backtracking, letterSpacing, unbroken boundaries, controls, and hard breaks.
private func walkPreparedComplexLines(
    _ core: PreparedCore,
    segmentIndex: inout Int,
    graphemeIndex: inout Int,
    maxWidth: Float,
    lineCount: inout Int,
    maxLineWidth: inout Float,
    singleLine: Bool,
    onLine: ((InternalLayoutLine) -> Void)?
) {
    let segmentCount = core.widths.count
    let availableWidth = max(0 as Float, maxWidth)
    let fitLimit = availableWidth + lineFitEpsilon
    let discretionaryHyphenWidth = core.discretionaryHyphenWidth
    let letterSpacing = core.letterSpacing
    let tabStopAdvance = core.tabStopAdvance
    let retreatsFromUnfitHyphen = core.hasSoftHyphen
    let hasUnbroken = core.hasUnbroken && core.unbrokenBefore.count == segmentCount
    let hasSpacedFlags = core.spacedFlags.count == segmentCount

    core.widths.withUnsafeBufferPointer { widthsBuf in
        core.kinds.withUnsafeBufferPointer { kindsBuf in
            core.breakableWidths.withUnsafeBufferPointer { breakableBuf in
                core.spacedFlags.withUnsafeBufferPointer { spacedBuf in
                    core.unbrokenBefore.withUnsafeBufferPointer { unbrokenBuf in
                        while true {
                            let lineStartSegmentIndex = segmentIndex
                            let lineStartGraphemeIndex = graphemeIndex
                            var lineW: Float = 0
                            var hasContent = false
                            var lineEndSegmentIndex = lineStartSegmentIndex
                            var lineEndGraphemeIndex = lineStartGraphemeIndex
                            var pendingBreakSegmentIndex = -1
                            var pendingBreakWidth: Float = 0
                            var fitBreakSegmentIndex = -1
                            var fitBreakPaintWidth: Float = 0
                            var hangEndSegmentIndex = -1
                            var hangStartWidth: Float = 0
                            var zeroWidthPrefix = true
                            var afterUnspacedControl = false
                            var endSegmentIndex = -1
                            var endGraphemeIndex = 0
                            var endWidth: Float = 0
                            var returnsFromHyphen = false

                            var lineWidth: Float? = nil
                            if kindsBuf[lineStartSegmentIndex] == .hardBreak {
                                segmentIndex = lineStartSegmentIndex + 1
                                graphemeIndex = 0
                                lineWidth = 0
                            } else {
                                decided: do {
                                    var consumedEndSegmentIndex = segmentCount
                                    var i = lineStartSegmentIndex
                                    while true {
                                        if i >= segmentCount {
                                            consumedEndSegmentIndex = segmentCount
                                            break
                                        }
                                        let kind = kindsBuf[i]
                                        if kind == .hardBreak {
                                            consumedEndSegmentIndex = i + 1
                                            break
                                        }

                                        let spaced = hasSpacedFlags ? spacedBuf[i] : false
                                        let breakAfter = isBreakAfterKind(kind)
                                        let startGraphemeIndex = (i == lineStartSegmentIndex) ? lineStartGraphemeIndex : 0

                                        let gap: Float = (letterSpacing != 0 && hasContent && !zeroWidthPrefix && !afterUnspacedControl)
                                            ? letterSpacing
                                            : 0
                                        var leadingSpacing: Float = 0
                                        if letterSpacing != 0 && (spaced || kind == .control || kind == .tab) {
                                            leadingSpacing = gap
                                            afterUnspacedControl = !spaced
                                        }
                                        if kind != .zeroWidthBreak && kind != .zeroWidthGlue {
                                            zeroWidthPrefix = false
                                        }

                                        let w: Float = kind != .tab
                                            ? widthsBuf[i]
                                            : getPretextTabAdvance(lineW: lineW + leadingSpacing, tabStopAdvance: tabStopAdvance)
                                        let advance = leadingSpacing + w

                                        if kind == .softHyphen && startGraphemeIndex == 0 {
                                            if hasContent {
                                                lineEndSegmentIndex = i + 1
                                                lineEndGraphemeIndex = 0
                                                if i + 1 < segmentCount && kindsBuf[i + 1] != .hardBreak {
                                                    pendingBreakSegmentIndex = i + 1
                                                    pendingBreakWidth = lineW + discretionaryHyphenWidth
                                                    if retreatsFromUnfitHyphen && pendingBreakWidth <= fitLimit {
                                                        fitBreakSegmentIndex = pendingBreakSegmentIndex
                                                        fitBreakPaintWidth = pendingBreakWidth
                                                    }
                                                }
                                            }
                                            i += 1
                                            continue
                                        }

                                        var fitAdvance: Float = 0
                                        if letterSpacing != 0 && !spaced && !breakAfter && kind != .control {
                                            fitAdvance = gap + w
                                        } else if breakAfter ? (kind == .tab) : (w != 0 || kind == .control) {
                                            let contribution = w + (spaced ? letterSpacing : 0)
                                            if contribution != 0 {
                                                fitAdvance = leadingSpacing + contribution
                                            }
                                        }

                                        let hangs = (kind == .preservedSpace || kind == .tab)
                                        if hangs {
                                            if hangEndSegmentIndex != i {
                                                hangStartWidth = lineW + leadingSpacing
                                            }
                                            hangEndSegmentIndex = i + 1
                                        }

                                        if !hasContent && kind == .zeroWidthGlue {
                                            lineEndSegmentIndex = i + 1
                                            lineEndGraphemeIndex = 0
                                            i += 1
                                            continue
                                        }

                                        var fillStart = 0
                                        var fillSpacing: Float = 0

                                        if !hasContent {
                                            if startGraphemeIndex > 0 {
                                                fillStart = startGraphemeIndex
                                            } else {
                                                let followedBySoftHyphen = i + 1 < segmentCount && kindsBuf[i + 1] == .softHyphen
                                                let startFitAdvance: Float = (letterSpacing > 0 && spaced && followedBySoftHyphen)
                                                    ? w
                                                    : fitAdvance
                                                if startFitAdvance > fitLimit && breakableBuf[i] != nil && !hangs {
                                                    fillStart = 0
                                                } else {
                                                    hasContent = true
                                                    lineEndSegmentIndex = i + 1
                                                    lineEndGraphemeIndex = 0
                                                    lineW = w
                                                    if breakAfter && (i + 1 == segmentCount || !(hasUnbroken && unbrokenBuf[i + 1])) {
                                                        pendingBreakSegmentIndex = i + 1
                                                        pendingBreakWidth = hangs ? hangStartWidth : lineW - advance
                                                    }
                                                    if retreatsFromUnfitHyphen && breakAfter && pendingBreakSegmentIndex >= 0 && pendingBreakWidth <= fitLimit {
                                                        fitBreakSegmentIndex = pendingBreakSegmentIndex
                                                        fitBreakPaintWidth = pendingBreakWidth
                                                    }
                                                    i += 1
                                                    continue
                                                }
                                            }
                                        } else {
                                            let newFitW: Float = hangs ? hangStartWidth : (lineW + fitAdvance)
                                            if newFitW > fitLimit {
                                                if breakAfter && (lineW <= fitLimit
                                                    || (pendingBreakSegmentIndex < 0 && (kind == .space || kind == .zeroWidthBreak)))
                                                {
                                                    endWidth = hangs ? hangStartWidth : lineW
                                                    lineW += advance
                                                    endSegmentIndex = i + 1
                                                    endGraphemeIndex = 0
                                                    break decided
                                                }

                                                let unbroken = hasUnbroken && unbrokenBuf[i]
                                                if unbroken && pendingBreakSegmentIndex >= 0 {
                                                    lineEndSegmentIndex = pendingBreakSegmentIndex
                                                    lineEndGraphemeIndex = 0
                                                }
                                                if !unbroken || pendingBreakSegmentIndex >= 0 {
                                                    returnsFromHyphen = true
                                                    break decided
                                                }
                                                if breakableBuf[i] == nil {
                                                    returnsFromHyphen = true
                                                    break decided
                                                }
                                                fillStart = 0
                                                fillSpacing = leadingSpacing
                                            } else {
                                                let unbroken = hasUnbroken && unbrokenBuf[i]
                                                if hasUnbroken && !unbroken && !breakAfter && pendingBreakSegmentIndex != i {
                                                    pendingBreakSegmentIndex = i
                                                    pendingBreakWidth = lineW
                                                }
                                                if retreatsFromUnfitHyphen
                                                    && !breakAfter
                                                    && !unbroken
                                                    && i > lineStartSegmentIndex
                                                    && !isBreakAfterKind(kindsBuf[i - 1])
                                                {
                                                    fitBreakSegmentIndex = i
                                                    fitBreakPaintWidth = lineW
                                                }
                                                lineEndSegmentIndex = i + 1
                                                lineEndGraphemeIndex = 0
                                                lineW += advance
                                                if breakAfter && (i + 1 == segmentCount || !(hasUnbroken && unbrokenBuf[i + 1])) {
                                                    pendingBreakSegmentIndex = i + 1
                                                    pendingBreakWidth = hangs ? hangStartWidth : lineW - advance
                                                }
                                                if retreatsFromUnfitHyphen && breakAfter && pendingBreakSegmentIndex >= 0 && pendingBreakWidth <= fitLimit {
                                                    fitBreakSegmentIndex = pendingBreakSegmentIndex
                                                    fitBreakPaintWidth = pendingBreakWidth
                                                }
                                                i += 1
                                                continue
                                            }
                                        }

                                        if let fitAdvances = breakableBuf[i] {
                                            let fitCount = fitAdvances.count
                                            let graphemeSpacing: Float = spaced ? letterSpacing : 0
                                            var g = fillStart
                                            while g < fitCount {
                                                let baseGw = fitAdvances[g]
                                                if !hasContent {
                                                    hasContent = true
                                                    lineEndSegmentIndex = i
                                                    lineEndGraphemeIndex = g + 1
                                                    lineW = baseGw
                                                } else {
                                                    let candidatePaintWidth = lineW + (baseGw + (g > fillStart ? graphemeSpacing : fillSpacing))
                                                    if candidatePaintWidth + graphemeSpacing > fitLimit {
                                                        break decided
                                                    }
                                                    lineW = candidatePaintWidth
                                                    lineEndSegmentIndex = i
                                                    lineEndGraphemeIndex = g + 1
                                                }
                                                g += 1
                                            }
                                            if hasContent && lineEndSegmentIndex == i && lineEndGraphemeIndex == fitCount {
                                                lineEndSegmentIndex = i + 1
                                                lineEndGraphemeIndex = 0
                                            }
                                        } else if !hasContent {
                                            hasContent = true
                                            lineEndSegmentIndex = i + 1
                                            lineEndGraphemeIndex = 0
                                            lineW = w
                                        }

                                        i += 1
                                    }

                                    endSegmentIndex = consumedEndSegmentIndex
                                    endGraphemeIndex = 0
                                    if pendingBreakSegmentIndex == consumedEndSegmentIndex && lineEndGraphemeIndex == 0 {
                                        endWidth = pendingBreakWidth
                                        returnsFromHyphen = true
                                    } else {
                                        endWidth = lineW
                                    }
                                }

                                if hasContent {
                                    if returnsFromHyphen
                                        && fitBreakSegmentIndex >= 0
                                        && pendingBreakSegmentIndex == lineEndSegmentIndex
                                        && lineEndGraphemeIndex == 0
                                        && lineEndSegmentIndex > lineStartSegmentIndex
                                        && kindsBuf[lineEndSegmentIndex - 1] == .softHyphen
                                        && pendingBreakWidth > fitLimit
                                    {
                                        endSegmentIndex = fitBreakSegmentIndex
                                        endGraphemeIndex = 0
                                        endWidth = fitBreakPaintWidth
                                    } else if endSegmentIndex < 0 {
                                        endSegmentIndex = lineEndSegmentIndex
                                        endGraphemeIndex = lineEndGraphemeIndex
                                        endWidth = (pendingBreakSegmentIndex == lineEndSegmentIndex && lineEndGraphemeIndex == 0)
                                            ? pendingBreakWidth
                                            : lineW
                                    }
                                    segmentIndex = endSegmentIndex
                                    graphemeIndex = endGraphemeIndex

                                    let hangsWhereUnfit =
                                        endGraphemeIndex == 0
                                        && hangEndSegmentIndex >= 0
                                        && (endSegmentIndex == hangEndSegmentIndex || endSegmentIndex == hangEndSegmentIndex + 1)
                                        && (hangEndSegmentIndex == segmentCount || kindsBuf[hangEndSegmentIndex] == .hardBreak)
                                    let terminalSpacing = getTerminalLetterSpacing(
                                        core,
                                        startSegmentIndex: lineStartSegmentIndex,
                                        startGraphemeIndex: lineStartGraphemeIndex,
                                        endSegmentIndex: endSegmentIndex,
                                        endGraphemeIndex: endGraphemeIndex
                                    )
                                    let paintWidth = (hangsWhereUnfit ? lineW : endWidth) + terminalSpacing
                                    lineWidth = hangsWhereUnfit
                                        ? max(hangStartWidth, min(paintWidth, availableWidth))
                                        : paintWidth
                                }
                            }

                            guard let rawWidth = lineWidth else { break }
                            let clampedWidth = max(0 as Float, rawWidth)
                            lineCount += 1
                            if clampedWidth > maxLineWidth { maxLineWidth = clampedWidth }
                            onLine?(InternalLayoutLine(
                                startSegmentIndex: lineStartSegmentIndex,
                                startGraphemeIndex: lineStartGraphemeIndex,
                                endSegmentIndex: segmentIndex,
                                endGraphemeIndex: graphemeIndex,
                                width: clampedWidth
                            ))

                            if singleLine || !normalizePreparedLineStart(
                                core,
                                segmentIndex: &segmentIndex,
                                graphemeIndex: &graphemeIndex
                            ) {
                                break
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Legacy Attributed / Hand-Built Core Walkers

/// Legacy chunk line counter for hand-built / attributed `PreparedCore` instances
/// (`hangsPreservedWhitespace == false`).
private func countPreparedLinesLegacy(_ core: PreparedCore, maxWidth: Float) -> Int {
    if core.simpleLineWalkFastPath {
        return countPreparedLinesSimple(core, maxWidth: maxWidth)
    }

    var lineCount = 0
    for chunk in core.chunks {
        lineCount += countChunkLinesLegacy(core, chunk: chunk, maxWidth: maxWidth)
    }
    return max(lineCount, core.chunks.isEmpty ? 0 : lineCount)
}

private func countChunkLinesLegacy(_ core: PreparedCore, chunk: PreparedLineChunk, maxWidth: Float) -> Int {
    let start = chunk.startSegmentIndex
    let end = chunk.endSegmentIndex

    if start >= end { return 1 }

    return core.widths.withUnsafeBufferPointer { widthsBuf in
        core.kinds.withUnsafeBufferPointer { kindsBuf in
            core.lineEndFitAdvances.withUnsafeBufferPointer { fitBuf in
                core.breakableWidths.withUnsafeBufferPointer { breakableBuf in
                    var lineCount = 1
                    var lineW: Float = 0
                    var hasContent = false
                    var pendingBreakIndex = -1
                    let tabStop = core.tabStopAdvance

                    for i in start..<end {
                        let w = widthsBuf[i]
                        let kind = kindsBuf[i]
                        let advance: Float = kind == .tab
                            ? getTabAdvance(lineW: lineW, tabStopAdvance: tabStop)
                            : w

                        if !hasContent {
                            if kind.isSimpleCollapsibleSpace { continue }
                            lineW = advance
                            hasContent = true
                            if kind.canBreakAfter { pendingBreakIndex = i }

                            if advance > maxWidth + lineFitEpsilon, let graphemeWidths = breakableBuf[i] {
                                lineCount += breakOverflowGraphemesLegacy(
                                    graphemeWidths: graphemeWidths,
                                    lineW: &lineW,
                                    maxWidth: maxWidth,
                                    hasContent: &hasContent
                                )
                                pendingBreakIndex = -1
                            }
                            continue
                        }

                        let fitW = lineW + fitBuf[i]
                        if fitW <= maxWidth + lineFitEpsilon {
                            lineW += advance
                            if kind.canBreakAfter { pendingBreakIndex = i }
                        } else if kind.isSimpleCollapsibleSpace {
                            if kind.canBreakAfter { pendingBreakIndex = i }
                        } else if pendingBreakIndex >= 0 {
                            lineCount += 1
                            lineW = advance
                            hasContent = true
                            pendingBreakIndex = -1
                            if kind.canBreakAfter { pendingBreakIndex = i }

                            if advance > maxWidth + lineFitEpsilon, let graphemeWidths = breakableBuf[i] {
                                lineCount += breakOverflowGraphemesLegacy(
                                    graphemeWidths: graphemeWidths,
                                    lineW: &lineW,
                                    maxWidth: maxWidth,
                                    hasContent: &hasContent
                                )
                                pendingBreakIndex = -1
                            }
                        } else {
                            lineCount += 1
                            lineW = advance
                            hasContent = true
                            pendingBreakIndex = -1

                            if advance > maxWidth + lineFitEpsilon, let graphemeWidths = breakableBuf[i] {
                                lineCount += breakOverflowGraphemesLegacy(
                                    graphemeWidths: graphemeWidths,
                                    lineW: &lineW,
                                    maxWidth: maxWidth,
                                    hasContent: &hasContent
                                )
                            }
                        }
                    }

                    return lineCount
                }
            }
        }
    }
}

private func breakOverflowGraphemesLegacy(
    graphemeWidths: ContiguousArray<Float>,
    lineW: inout Float,
    maxWidth: Float,
    hasContent: inout Bool
) -> Int {
    var additionalLines = 0
    var currentW: Float = 0

    for gw in graphemeWidths {
        if currentW + gw > maxWidth + lineFitEpsilon, currentW > 0 {
            additionalLines += 1
            currentW = gw
        } else {
            currentW += gw
        }
    }

    lineW = currentW
    hasContent = currentW > 0
    return additionalLines
}

private func walkPreparedLinesLegacy(
    _ core: PreparedCore,
    maxWidth: Float,
    onLine: (InternalLayoutLine) -> Void
) {
    for chunk in core.chunks {
        walkChunkLinesLegacy(core, chunk: chunk, maxWidth: maxWidth, onLine: onLine)
    }
}

private func walkChunkLinesLegacy(
    _ core: PreparedCore,
    chunk: PreparedLineChunk,
    maxWidth: Float,
    onLine: (InternalLayoutLine) -> Void
) {
    let start = chunk.startSegmentIndex
    let end = chunk.endSegmentIndex

    if start >= end {
        onLine(InternalLayoutLine(
            startSegmentIndex: start,
            startGraphemeIndex: 0,
            endSegmentIndex: start,
            endGraphemeIndex: 0,
            width: 0
        ))
        return
    }

    core.widths.withUnsafeBufferPointer { widthsBuf in
        core.kinds.withUnsafeBufferPointer { kindsBuf in
            core.lineEndFitAdvances.withUnsafeBufferPointer { fitBuf in
                core.lineEndPaintAdvances.withUnsafeBufferPointer { paintBuf in
                    core.breakableWidths.withUnsafeBufferPointer { breakableBuf in
                        var lineStart = start
                        var lineStartGrapheme = 0
                        var lineW: Float = 0
                        var hasContent = false
                        var pendingBreakIndex = -1
                        var pendingBreakPaintWidth: Float = 0
                        let tabStop = core.tabStopAdvance

                        for i in start..<end {
                            let w = widthsBuf[i]
                            let kind = kindsBuf[i]
                            let advance: Float = kind == .tab
                                ? getTabAdvance(lineW: lineW, tabStopAdvance: tabStop)
                                : w

                            if !hasContent {
                                if kind.isSimpleCollapsibleSpace { continue }
                                lineW = advance
                                hasContent = true
                                if lineStart > i { lineStart = i }
                                if kind.canBreakAfter {
                                    pendingBreakIndex = i
                                    pendingBreakPaintWidth = paintBuf[i]
                                }

                                if advance > maxWidth + lineFitEpsilon, let graphemeWidths = breakableBuf[i] {
                                    emitGraphemeBreakLinesLegacy(
                                        segmentIndex: i,
                                        graphemeWidths: graphemeWidths,
                                        maxWidth: maxWidth,
                                        lineStart: &lineStart,
                                        lineStartGrapheme: &lineStartGrapheme,
                                        lineW: &lineW,
                                        hasContent: &hasContent,
                                        onLine: onLine
                                    )
                                    pendingBreakIndex = -1
                                }
                                continue
                            }

                            let fitW = lineW + fitBuf[i]
                            if fitW <= maxWidth + lineFitEpsilon {
                                lineW += advance
                                if kind.canBreakAfter {
                                    pendingBreakIndex = i
                                    pendingBreakPaintWidth = lineW
                                }
                            } else if kind.isSimpleCollapsibleSpace {
                                if kind.canBreakAfter {
                                    pendingBreakIndex = i
                                    pendingBreakPaintWidth = lineW
                                }
                            } else {
                                let endSeg = pendingBreakIndex >= 0 ? pendingBreakIndex + 1 : i
                                let paintW = pendingBreakIndex >= 0 ? pendingBreakPaintWidth : lineW
                                onLine(InternalLayoutLine(
                                    startSegmentIndex: lineStart,
                                    startGraphemeIndex: lineStartGrapheme,
                                    endSegmentIndex: endSeg,
                                    endGraphemeIndex: 0,
                                    width: paintW
                                ))

                                lineStart = pendingBreakIndex >= 0 ? pendingBreakIndex + 1 : i
                                lineStartGrapheme = 0
                                lineW = advance
                                hasContent = true
                                pendingBreakIndex = -1

                                if kind.canBreakAfter {
                                    pendingBreakIndex = i
                                    pendingBreakPaintWidth = advance
                                }

                                if advance > maxWidth + lineFitEpsilon, let graphemeWidths = breakableBuf[i] {
                                    emitGraphemeBreakLinesLegacy(
                                        segmentIndex: i,
                                        graphemeWidths: graphemeWidths,
                                        maxWidth: maxWidth,
                                        lineStart: &lineStart,
                                        lineStartGrapheme: &lineStartGrapheme,
                                        lineW: &lineW,
                                        hasContent: &hasContent,
                                        onLine: onLine
                                    )
                                    pendingBreakIndex = -1
                                }
                            }
                        }

                        if hasContent || lineStart < end {
                            onLine(InternalLayoutLine(
                                startSegmentIndex: lineStart,
                                startGraphemeIndex: lineStartGrapheme,
                                endSegmentIndex: end,
                                endGraphemeIndex: 0,
                                width: lineW
                            ))
                        }
                    }
                }
            }
        }
    }
}

private func emitGraphemeBreakLinesLegacy(
    segmentIndex: Int,
    graphemeWidths: ContiguousArray<Float>,
    maxWidth: Float,
    lineStart: inout Int,
    lineStartGrapheme: inout Int,
    lineW: inout Float,
    hasContent: inout Bool,
    onLine: (InternalLayoutLine) -> Void
) {
    var currentW: Float = 0
    var graphemeStart = 0

    for (gi, gw) in graphemeWidths.enumerated() {
        if currentW + gw > maxWidth + lineFitEpsilon, currentW > 0 {
            onLine(InternalLayoutLine(
                startSegmentIndex: lineStart,
                startGraphemeIndex: lineStartGrapheme,
                endSegmentIndex: segmentIndex,
                endGraphemeIndex: gi,
                width: currentW
            ))
            lineStart = segmentIndex
            lineStartGrapheme = gi
            graphemeStart = gi
            currentW = gw
        } else {
            currentW += gw
        }
    }

    lineW = currentW
    hasContent = currentW > 0
    lineStartGrapheme = graphemeStart
}

private func walkSingleLineLegacy(
    _ core: PreparedCore,
    start: LayoutCursor,
    maxWidth: Float,
    onLine: (InternalLayoutLine) -> Void
) {
    walkSingleLine(
        core,
        segmentCount: core.widths.count,
        start: start,
        maxWidth: maxWidth,
        onLine: onLine
    )
}
