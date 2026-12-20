import CoreGraphics
import Foundation

// MARK: - Public Rich Inline Layout APIs

/// Steps one rich inline line range at a time from `start` at `maxWidth`.
public func layoutNextRichInlineLineRange(
    _ prepared: PreparedRichInline,
    maxWidth: CGFloat,
    start: RichInlineCursor = .start
) -> RichInlineLineRange? {
    let storage = prepared.storage
    let safeWidth = max(0, normalizeRichMaxWidth(maxWidth))

    if start.itemIndex == 0,
       start.segmentIndex == 0,
       start.graphemeIndex == 0,
       fitsWhole(storage, maxWidth: safeWidth),
       let wholeWidth = storage.wholeWidth
    {
        return storage.onlyItem >= 0
            ? createOnlyItemLine(
                endGraphemeIndex: 0,
                endSegmentIndex: storage.wholeEnd,
                startGraphemeIndex: 0,
                startSegmentIndex: storage.wholeStart,
                storage: storage,
                width: wholeWidth
            )
            : createRichLine(
                endGraphemeIndex: 0,
                endSegmentIndex: storage.wholeEnd,
                startGraphemeIndex: 0,
                startSegmentIndex: storage.wholeStart,
                storage: storage,
                width: wholeWidth
            )
    }

    let startSeg = getRichSegmentIndex(storage, cursor: start)
    guard start.graphemeIndex >= 0 else { return nil }
    var cursor = LayoutCursor(segmentIndex: startSeg, graphemeIndex: start.graphemeIndex)
    guard normalizeRichLineStart(storage, cursor: &cursor) else { return nil }

    let startSegmentIndex = cursor.segmentIndex
    let startGraphemeIndex = cursor.graphemeIndex
    guard let width = stepRichLineGeometryFromStart(storage, cursor: &cursor, maxWidth: safeWidth) else {
        return nil
    }

    return storage.onlyItem >= 0
        ? createOnlyItemLine(
            endGraphemeIndex: cursor.graphemeIndex,
            endSegmentIndex: cursor.segmentIndex,
            startGraphemeIndex: startGraphemeIndex,
            startSegmentIndex: startSegmentIndex,
            storage: storage,
            width: width
        )
        : createRichLine(
            endGraphemeIndex: cursor.graphemeIndex,
            endSegmentIndex: cursor.segmentIndex,
            startGraphemeIndex: startGraphemeIndex,
            startSegmentIndex: startSegmentIndex,
            storage: storage,
            width: width
        )
}

/// Walks all rich inline line ranges at `maxWidth`, invoking `onLine` for each.
@discardableResult
public func walkRichInlineLineRanges(
    _ prepared: PreparedRichInline,
    maxWidth: CGFloat,
    onLine: (RichInlineLineRange) -> Void
) -> Int {
    let storage = prepared.storage
    let safeWidth = max(0, normalizeRichMaxWidth(maxWidth))

    if fitsWhole(storage, maxWidth: safeWidth), let wholeWidth = storage.wholeWidth {
        let line = storage.onlyItem >= 0
            ? createOnlyItemLine(
                endGraphemeIndex: 0,
                endSegmentIndex: storage.wholeEnd,
                startGraphemeIndex: 0,
                startSegmentIndex: storage.wholeStart,
                storage: storage,
                width: wholeWidth
            )
            : createRichLine(
                endGraphemeIndex: 0,
                endSegmentIndex: storage.wholeEnd,
                startGraphemeIndex: 0,
                startSegmentIndex: storage.wholeStart,
                storage: storage,
                width: wholeWidth
            )
        onLine(line)
        return 1
    }

    var stats = RichInlineStats(lineCount: 0, maxLineWidth: 0)
    return withoutActuallyEscaping(onLine) { escapingOnLine in
        walkRichPreparedLinesRaw(storage, maxWidth: safeWidth, stats: &stats) { width, startSeg, startGraph, endSeg, endGraph in
            let line = storage.onlyItem >= 0
                ? createOnlyItemLine(
                    endGraphemeIndex: endGraph,
                    endSegmentIndex: endSeg,
                    startGraphemeIndex: startGraph,
                    startSegmentIndex: startSeg,
                    storage: storage,
                    width: width
                )
                : createRichLine(
                    endGraphemeIndex: endGraph,
                    endSegmentIndex: endSeg,
                    startGraphemeIndex: startGraph,
                    startSegmentIndex: startSeg,
                    storage: storage,
                    width: width
                )
            escapingOnLine(line)
        }
    }
}

/// Materializes text fragments for a rich inline line range.
public func materializeRichInlineLineRange(
    _ prepared: PreparedRichInline,
    line: RichInlineLineRange
) -> RichInlineLine {
    let storage = prepared.storage
    let itemSegments = storage.itemSegments
    let lineEndSegmentIndex = getRichSegmentIndex(storage, cursor: line.end)

    var fragments: [RichInlineFragment] = []
    fragments.reserveCapacity(line.fragments.count)

    for i in 0..<line.fragments.count {
        let fragment = line.fragments[i]
        guard fragment.itemIndex >= 0, fragment.itemIndex + 1 < itemSegments.count else {
            fragments.append(RichInlineFragment(
                itemIndex: fragment.itemIndex,
                text: "",
                gapBefore: fragment.gapBefore,
                gapItemIndex: fragment.gapItemIndex,
                occupiedWidth: fragment.occupiedWidth,
                sourceStart: 0,
                sourceEnd: 0
            ))
            continue
        }

        let first = itemSegments[fragment.itemIndex]
        let itemEnd = itemSegments[fragment.itemIndex + 1]
        let startSegmentIndex = min(max(first + fragment.start.segmentIndex, first), itemEnd)
        let endSegmentIndex = min(max(first + fragment.end.segmentIndex, startSegmentIndex), itemEnd)

        var startGraphemeIndex = max(0, fragment.start.graphemeIndex)
        var startEnds: [Int]?
        if startGraphemeIndex > 0 {
            if startSegmentIndex < itemEnd {
                let ends = graphemeUTF16Ends(of: storage.segments[startSegmentIndex])
                startEnds = ends
                if startGraphemeIndex > ends.count {
                    startGraphemeIndex = ends.count
                }
            } else {
                startGraphemeIndex = 0
            }
        }

        var endGraphemeIndex = endSegmentIndex < itemEnd ? max(0, fragment.end.graphemeIndex) : 0
        var endEnds: [Int]?
        if endGraphemeIndex > 0 {
            let ends = (endSegmentIndex == startSegmentIndex ? startEnds : nil)
                ?? graphemeUTF16Ends(of: storage.segments[endSegmentIndex])
            endEnds = ends
            if endGraphemeIndex > ends.count {
                endGraphemeIndex = ends.count
            }
            if endSegmentIndex == startSegmentIndex && endGraphemeIndex < startGraphemeIndex {
                endGraphemeIndex = startGraphemeIndex
            }
        }

        var sourceStart: Int
        if startSegmentIndex < itemEnd {
            if startGraphemeIndex > 0, let ends = startEnds {
                if startGraphemeIndex >= ends.count {
                    sourceStart = storage.sourceEnds[startSegmentIndex]
                } else {
                    sourceStart = getSourceOffset(
                        segmentIndex: startSegmentIndex,
                        storage: storage,
                        unit: ends[startGraphemeIndex - 1]
                    )
                }
            } else {
                sourceStart = storage.sourceStarts[startSegmentIndex]
            }
        } else if startSegmentIndex > first {
            sourceStart = storage.sourceEnds[startSegmentIndex - 1]
        } else {
            sourceStart = 0
        }

        var sourceEnd = sourceStart
        if endGraphemeIndex > 0, let ends = endEnds {
            if endGraphemeIndex >= ends.count {
                sourceEnd = storage.sourceEnds[endSegmentIndex]
            } else {
                sourceEnd = getSourceOffset(
                    segmentIndex: endSegmentIndex,
                    storage: storage,
                    unit: ends[endGraphemeIndex - 1] - 1
                ) + 1
            }
        } else if endSegmentIndex > startSegmentIndex {
            sourceEnd = storage.sourceEnds[endSegmentIndex - 1]
        }
        if sourceEnd < sourceStart {
            sourceEnd = sourceStart
        }

        let endsLine = i == line.fragments.count - 1
            && endSegmentIndex == lineEndSegmentIndex
            && endGraphemeIndex == line.end.graphemeIndex

        let text = endsLine
            ? buildRichLineTextFromRange(
                endGraphemeIndex: endGraphemeIndex,
                endSegmentIndex: endSegmentIndex,
                startGraphemeIndex: startGraphemeIndex,
                startSegmentIndex: startSegmentIndex,
                storage: storage
            )
            : buildRichRangeText(
                endGraphemeIndex: endGraphemeIndex,
                endSegmentIndex: endSegmentIndex,
                startGraphemeIndex: startGraphemeIndex,
                startSegmentIndex: startSegmentIndex,
                storage: storage
            )

        fragments.append(RichInlineFragment(
            itemIndex: fragment.itemIndex,
            text: text,
            gapBefore: fragment.gapBefore,
            gapItemIndex: fragment.gapItemIndex,
            occupiedWidth: fragment.occupiedWidth,
            sourceStart: sourceStart,
            sourceEnd: sourceEnd
        ))
    }

    return RichInlineLine(
        fragments: fragments,
        width: line.width,
        end: line.end
    )
}

/// Measures line count and maximum line width for a prepared rich inline flow.
public func measureRichInlineStats(
    _ prepared: PreparedRichInline,
    maxWidth: CGFloat
) -> RichInlineStats {
    let storage = prepared.storage
    let safeWidth = max(0, normalizeRichMaxWidth(maxWidth))
    if fitsWhole(storage, maxWidth: safeWidth), let wholeWidth = storage.wholeWidth {
        return RichInlineStats(lineCount: 1, maxLineWidth: CGFloat(max(0, wholeWidth)))
    }
    var stats = RichInlineStats(lineCount: 0, maxLineWidth: 0)
    _ = walkRichPreparedLinesRaw(storage, maxWidth: safeWidth, stats: &stats, onLine: nil)
    return stats
}

// MARK: - Internal Line Normalization & Walking

@inline(__always)
private func normalizeRichMaxWidth(_ maxWidth: CGFloat) -> Double {
    let value = Double(maxWidth)
    return value <= .infinity ? value : .infinity
}

@inline(__always)
private func fitsWhole(_ storage: RichInlineStorage, maxWidth: Double) -> Bool {
    guard let wholeWidth = storage.wholeWidth else { return false }
    return wholeWidth <= maxWidth + Double(lineFitEpsilon)
}

@inline(__always)
private func getRichSegmentIndex(_ storage: RichInlineStorage, cursor: RichInlineCursor) -> Int {
    let itemSegments = storage.itemSegments
    guard cursor.itemIndex >= 0,
          cursor.segmentIndex >= 0,
          cursor.itemIndex < itemSegments.count - 1
    else {
        return storage.widths.count
    }
    return itemSegments[cursor.itemIndex] + cursor.segmentIndex
}

@inline(__always)
private func consumesAtLineStart(_ kind: RichInlineSegmentKind, atChunkStart: Bool) -> Bool {
    kind == .space || kind == .softHyphen || (kind == .zeroWidthBreak && !atChunkStart)
}

@inline(__always)
private func isRichDiscretionaryLineEnd(
    endGraphemeIndex: Int,
    endSegmentIndex: Int,
    segmentCount: Int,
    segmentFlags: [UInt8]
) -> Bool {
    endGraphemeIndex == 0
        && endSegmentIndex > 0
        && endSegmentIndex < segmentCount
        && RichInlineSegmentFlags.kind(of: segmentFlags[endSegmentIndex - 1]) == .softHyphen
}

/// Advances `cursor` to the next renderable line start, returning `false` if no line remains.
func normalizeRichLineStart(_ storage: RichInlineStorage, cursor: inout LayoutCursor) -> Bool {
    let segmentFlags = storage.segmentFlags
    let segmentCount = storage.widths.count
    var segmentIndex = cursor.segmentIndex
    guard segmentIndex >= 0, segmentIndex < segmentCount else { return false }

    if cursor.graphemeIndex > 0 {
        if let advances = storage.breakableFitAdvances[segmentIndex],
           cursor.graphemeIndex < advances.count
        {
            return true
        }
        segmentIndex += 1
        if segmentIndex >= segmentCount {
            return false
        }
    }

    var atChunkStart = segmentIndex == 0
        || RichInlineSegmentFlags.kind(of: segmentFlags[segmentIndex - 1]) == .hardBreak

    while true {
        let kind = RichInlineSegmentFlags.kind(of: segmentFlags[segmentIndex])
        if kind == .hardBreak {
            if atChunkStart {
                cursor = LayoutCursor(segmentIndex: segmentIndex, graphemeIndex: 0)
                return true
            }
            segmentIndex += 1
            if segmentIndex >= segmentCount {
                return false
            }
            cursor = LayoutCursor(segmentIndex: segmentIndex, graphemeIndex: 0)
            atChunkStart = true
        } else if consumesAtLineStart(kind, atChunkStart: atChunkStart) {
            segmentIndex += 1
            if segmentIndex >= segmentCount {
                return false
            }
        } else {
            cursor = LayoutCursor(segmentIndex: segmentIndex, graphemeIndex: 0)
            return true
        }
    }
}

/// Steps one line from a normalized start cursor.
func stepRichLineGeometryFromStart(
    _ storage: RichInlineStorage,
    cursor: inout LayoutCursor,
    maxWidth: Double
) -> Double? {
    if storage.simpleLineWalkFastPath {
        return stepRichSimpleLineGeometry(storage, cursor: &cursor, maxWidth: maxWidth)
    }
    var dummyStats = RichInlineStats(lineCount: 0, maxLineWidth: 0)
    return walkRichComplexLines(
        storage,
        cursor: &cursor,
        maxWidth: maxWidth,
        onLine: nil,
        singleLine: true,
        stats: &dummyStats
    )
}

/// Walks every line of `storage`, accumulating `stats` and optionally invoking `onLine`.
@discardableResult
func walkRichPreparedLinesRaw(
    _ storage: RichInlineStorage,
    maxWidth: Double,
    stats: inout RichInlineStats,
    onLine: ((Double, Int, Int, Int, Int) -> Void)?
) -> Int {
    var cursor = LayoutCursor.start
    if !storage.simpleLineWalkFastPath {
        if normalizeRichLineStart(storage, cursor: &cursor) {
            _ = walkRichComplexLines(
                storage,
                cursor: &cursor,
                maxWidth: maxWidth,
                onLine: onLine,
                singleLine: false,
                stats: &stats
            )
        }
        return stats.lineCount
    }

    let segmentFlags = storage.segmentFlags
    let segmentCount = storage.widths.count
    while true {
        var startSegmentIndex = cursor.segmentIndex
        let atTextStart = startSegmentIndex == 0
        while startSegmentIndex < segmentCount
            && consumesAtLineStart(
                RichInlineSegmentFlags.kind(of: segmentFlags[startSegmentIndex]),
                atChunkStart: atTextStart
            )
        {
            startSegmentIndex += 1
        }
        if startSegmentIndex >= segmentCount {
            return stats.lineCount
        }
        let startGraphemeIndex = cursor.graphemeIndex
        cursor = LayoutCursor(segmentIndex: startSegmentIndex, graphemeIndex: startGraphemeIndex)
        let width = stepRichSimpleLineGeometry(storage, cursor: &cursor, maxWidth: maxWidth)
        stats.lineCount += 1
        if CGFloat(width) > stats.maxLineWidth {
            stats.maxLineWidth = CGFloat(width)
        }
        onLine?(width, startSegmentIndex, startGraphemeIndex, cursor.segmentIndex, cursor.graphemeIndex)
    }
}

// MARK: - Simple Fast-Path Stepper

private func stepRichSimpleLineGeometry(
    _ storage: RichInlineStorage,
    cursor: inout LayoutCursor,
    maxWidth: Double
) -> Double {
    let widths = storage.widths
    let segmentFlags = storage.segmentFlags
    let breakableFitAdvances = storage.breakableFitAdvances
    let lineStartExtras = storage.lineStartExtras
    let lineEndTrims = storage.lineEndTrims
    let insideExtras = storage.insideExtras
    let fillExtras = storage.fillExtras

    let fitLimit = max(0, maxWidth) + Double(lineFitEpsilon)
    let start = cursor.segmentIndex
    let startAdvances = breakableFitAdvances[start]
    let startW = widths[start] + (lineStartExtras?[start] ?? 0)
    let startTrim = lineEndTrims?[start] ?? 0

    var lineW: Double
    var endTrimmed: Double = 0

    if let fitAdvances = startAdvances,
       cursor.graphemeIndex > 0 || startW - startTrim > fitLimit
    {
        var g = cursor.graphemeIndex + 1
        lineW = fitAdvances[g - 1] + (g > 1 ? (insideExtras?[start] ?? 0) : (fillExtras?[start] ?? 0))
        while g < fitAdvances.count {
            if lineW + fitAdvances[g] > fitLimit {
                cursor = LayoutCursor(segmentIndex: start, graphemeIndex: g)
                return lineW
            }
            lineW += fitAdvances[g]
            g += 1
        }
    } else {
        lineW = startW
        if startW > fitLimit {
            endTrimmed = startTrim
        }
    }

    let segmentCount = widths.count
    var i = start + 1
    while i < segmentCount {
        let w = widths[i]
        let endTrim = lineEndTrims?[i] ?? 0
        if lineW + w - endTrim > fitLimit {
            let hangs = RichInlineSegmentFlags.breaksAfter(RichInlineSegmentFlags.kind(of: segmentFlags[i]))
            cursor = LayoutCursor(segmentIndex: hangs ? i + 1 : i, graphemeIndex: 0)
            let prevHangs = RichInlineSegmentFlags.breaksAfter(RichInlineSegmentFlags.kind(of: segmentFlags[i - 1]))
            return (!hangs && prevHangs) ? (lineW - widths[i - 1]) : (lineW - endTrimmed)
        }
        lineW += w
        endTrimmed = lineW > fitLimit ? endTrim : 0
        i += 1
    }

    cursor = LayoutCursor(segmentIndex: segmentCount, graphemeIndex: 0)
    return lineW - endTrimmed
}

// MARK: - Full Complex Line Walker

@inline(__always)
private func getRichItemTabAdvance(
    _ storage: RichInlineStorage,
    index: Int,
    lineWidth: Double
) -> Double {
    let stopAdvance = storage.tabStopAdvances?[index] ?? storage.tabStopAdvance
    let endEdge = (storage.insideExtras?[index] ?? 0) / 2
    guard stopAdvance > 0 else { return storage.widths[index] }
    let pos = lineWidth - endEdge
    let remainder = pos.truncatingRemainder(dividingBy: stopAdvance)
    let snap = max(1e-6, max(abs(pos).ulp, stopAdvance.ulp) * 4)
    let advance = (abs(remainder) <= snap || (remainder > 0 && stopAdvance - remainder <= snap))
        ? stopAdvance
        : stopAdvance - remainder
    return advance + storage.widths[index]
}

private func staysAfterObject(
    segmentCount: Int,
    segmentFlags: [UInt8],
    start: Int
) -> Bool {
    var after = start + 1
    while after < segmentCount && RichInlineSegmentFlags.isHangingKind(RichInlineSegmentFlags.kind(of: segmentFlags[after])) {
        after += 1
    }
    return after == segmentCount || RichInlineSegmentFlags.kind(of: segmentFlags[after]) != .tab
}

private func returnsFromUnfitHyphen(
    breakSegmentIndex: Int,
    breakWidth: Double,
    fitLimit: Double,
    lineStartSegmentIndex: Int,
    storage: RichInlineStorage
) -> Bool {
    let softHyphenIndex = breakSegmentIndex - 1
    guard softHyphenIndex >= lineStartSegmentIndex,
          RichInlineSegmentFlags.kind(of: storage.segmentFlags[softHyphenIndex]) == .softHyphen,
          breakWidth > fitLimit
    else {
        return false
    }
    let overflow = breakWidth - fitLimit
    var narrowing: Double = 0
    if let contexts = storage.discretionaryHyphenContexts, lineStartSegmentIndex < softHyphenIndex {
        for i in lineStartSegmentIndex..<softHyphenIndex {
            narrowing += contexts[i]
        }
    }
    return narrowing < overflow
}

private func getTerminalLetterSpacing(
    endGraphemeIndex: Int,
    endSegmentIndex: Int,
    startGraphemeIndex: Int,
    startSegmentIndex: Int,
    storage: RichInlineStorage
) -> Double {
    let letterSpacing = storage.letterSpacing
    guard letterSpacing != 0 else { return 0 }

    let segmentFlags = storage.segmentFlags
    if endGraphemeIndex > 0 {
        return (segmentFlags[endSegmentIndex] & RichInlineSegmentFlags.spaced) != 0 ? letterSpacing : 0
    }

    let segmentCount = storage.widths.count
    if isRichDiscretionaryLineEnd(
        endGraphemeIndex: endGraphemeIndex,
        endSegmentIndex: endSegmentIndex,
        segmentCount: segmentCount,
        segmentFlags: segmentFlags
    ) {
        return 0
    }

    if endSegmentIndex > startSegmentIndex,
       endSegmentIndex < segmentCount,
       RichInlineSegmentFlags.kind(of: segmentFlags[endSegmentIndex]) != .hardBreak,
       RichInlineSegmentFlags.isHangingKind(RichInlineSegmentFlags.kind(of: segmentFlags[endSegmentIndex - 1]))
    {
        return 0
    }

    let openingEdges = storage.openingEdges
    var i = endSegmentIndex - 1
    while i >= startSegmentIndex {
        let flags = segmentFlags[i]
        let kind = RichInlineSegmentFlags.kind(of: flags)
        let isOpeningEdge = (openingEdges?[i] ?? 0) != 0
        if kind == .space
            || (kind != .control
                && kind != .tab
                && (flags & RichInlineSegmentFlags.spaced) == 0
                && kind != .object
                && !isOpeningEdge)
        {
            i -= 1
            continue
        }
        if i == startSegmentIndex && startGraphemeIndex > 0 {
            return letterSpacing
        }
        return (flags & RichInlineSegmentFlags.spaced) != 0 ? letterSpacing : 0
    }
    return 0
}

private func walkRichComplexLines(
    _ storage: RichInlineStorage,
    cursor: inout LayoutCursor,
    maxWidth: Double,
    onLine: ((Double, Int, Int, Int, Int) -> Void)?,
    singleLine: Bool,
    stats: inout RichInlineStats
) -> Double? {
    let widths = storage.widths
    let segmentFlags = storage.segmentFlags
    let breakableFitAdvances = storage.breakableFitAdvances
    let discretionaryHyphenWidth = storage.discretionaryHyphenWidth
    let letterSpacing = storage.letterSpacing
    let lineStartExtras = storage.lineStartExtras
    let lineEndTrims = storage.lineEndTrims
    let hyphenWidths = storage.hyphenWidths
    let insideExtras = storage.insideExtras
    let fillExtras = storage.fillExtras
    let openingEdges = storage.openingEdges
    let hasItemData = storage.hasItemData

    let segmentCount = widths.count
    let availableWidth = max(0, maxWidth)
    let fitLimit = availableWidth + Double(lineFitEpsilon)
    let retreatsFromUnfitHyphen = storage.discretionaryHyphenContexts != nil

    var lastLineWidth: Double?

    while true {
        let lineStartSegmentIndex = cursor.segmentIndex
        let lineStartGraphemeIndex = cursor.graphemeIndex
        var lineW: Double = 0
        var hasContent = false
        var lineEndSegmentIndex = lineStartSegmentIndex
        var lineEndGraphemeIndex = lineStartGraphemeIndex
        var pendingBreakSegmentIndex = -1
        var pendingBreakWidth: Double = 0
        var fitBreakSegmentIndex = -1
        var fitBreakPaintWidth: Double = 0
        var hangEndSegmentIndex = -1
        var hangStartWidth: Double = 0
        var hangStays = false
        var hangEdgesWidth: Double = 0
        var lineEndTrimmed: Double = 0
        var zeroWidthPrefix = true
        var afterUnspacedControl = false
        var endSegmentIndex = -1
        var endGraphemeIndex = 0
        var endWidth: Double = 0
        var returnsFromHyphen = false

        var lineWidth: Double?

        if RichInlineSegmentFlags.kind(of: segmentFlags[lineStartSegmentIndex]) == .hardBreak {
            cursor = LayoutCursor(segmentIndex: lineStartSegmentIndex + 1, graphemeIndex: 0)
            lineWidth = lineStartExtras?[lineStartSegmentIndex] ?? 0
        } else {
            decided: do {
                var consumedEndSegmentIndex = segmentCount
                var i = lineStartSegmentIndex
                while true {
                    if i >= segmentCount {
                        consumedEndSegmentIndex = segmentCount
                        break
                    }

                    var fillStart = 0
                    var fillSpacing: Double = 0
                    let flags = segmentFlags[i]
                    let kind = RichInlineSegmentFlags.kind(of: flags)
                    if kind == .hardBreak {
                        consumedEndSegmentIndex = i + 1
                        break
                    }

                    let spaced = (flags & RichInlineSegmentFlags.spaced) != 0
                    let breakAfter = RichInlineSegmentFlags.breaksAfter(kind)
                    let startGraphemeIndex = i == lineStartSegmentIndex ? lineStartGraphemeIndex : 0

                    let gap: Double = (letterSpacing != 0 && hasContent && !zeroWidthPrefix && !afterUnspacedControl)
                        ? letterSpacing
                        : 0
                    var leadingSpacing: Double = 0
                    let isOpeningEdge = (openingEdges?[i] ?? 0) != 0
                    if letterSpacing != 0
                        && (spaced || kind == .control || kind == .tab || kind == .object || isOpeningEdge)
                    {
                        leadingSpacing = gap
                        afterUnspacedControl = !spaced
                    }
                    if kind != .zeroWidthBreak && kind != .zeroWidthGlue {
                        zeroWidthPrefix = false
                    }

                    let w: Double
                    if kind != .tab {
                        w = widths[i]
                    } else {
                        let tabPos = hasContent ? (lineW + leadingSpacing) : (lineStartExtras?[i] ?? 0)
                        w = getRichItemTabAdvance(storage, index: i, lineWidth: tabPos)
                    }
                    let advance = leadingSpacing + w
                    let endTrim = lineEndTrims?[i] ?? 0

                    if kind == .softHyphen && startGraphemeIndex == 0 {
                        if hasContent {
                            var hyphenWidth = discretionaryHyphenWidth
                            if hasItemData {
                                if retreatsFromUnfitHyphen
                                    && i > lineStartSegmentIndex
                                    && RichInlineSegmentFlags.kind(of: segmentFlags[i - 1]) == .object
                                {
                                    fitBreakSegmentIndex = i
                                    fitBreakPaintWidth = lineW
                                }
                                if let hws = hyphenWidths {
                                    hyphenWidth = hws[i]
                                }
                            }
                            lineEndSegmentIndex = i + 1
                            lineEndGraphemeIndex = 0
                            if i + 1 < segmentCount
                                && RichInlineSegmentFlags.kind(of: segmentFlags[i + 1]) != .hardBreak
                            {
                                pendingBreakSegmentIndex = i + 1
                                pendingBreakWidth = lineW + hyphenWidth
                                if retreatsFromUnfitHyphen && pendingBreakWidth <= fitLimit {
                                    fitBreakSegmentIndex = pendingBreakSegmentIndex
                                    fitBreakPaintWidth = pendingBreakWidth
                                }
                            }
                        }
                        i += 1
                        continue
                    }

                    var fitAdvance: Double = 0
                    if letterSpacing != 0 && !spaced && !breakAfter && kind != .control {
                        fitAdvance = gap + w
                    } else if breakAfter ? (kind == .tab) : (w != 0 || kind == .control) {
                        let contribution = w + (spaced ? letterSpacing : 0)
                        if contribution != 0 {
                            fitAdvance = leadingSpacing + contribution
                        }
                    }

                    let hangs = RichInlineSegmentFlags.isHangingKind(kind)
                    if hangs {
                        if hangEndSegmentIndex != i {
                            hangStartWidth = lineW - lineEndTrimmed + leadingSpacing
                            hangStays = false
                            if hasItemData
                                && i > lineStartSegmentIndex
                                && RichInlineSegmentFlags.kind(of: segmentFlags[i - 1]) == .object
                            {
                                hangStays = staysAfterObject(
                                    segmentCount: segmentCount,
                                    segmentFlags: segmentFlags,
                                    start: i
                                )
                                if !hangStays {
                                    pendingBreakSegmentIndex = i
                                    pendingBreakWidth = lineW - lineEndTrimmed
                                }
                            }
                            hangEdgesWidth = 0
                        }
                        hangEndSegmentIndex = i + 1
                        if let edges = openingEdges {
                            hangStartWidth += edges[i]
                            hangEdgesWidth += edges[i]
                        }
                    }

                    if !hasContent && kind == .zeroWidthGlue {
                        lineEndSegmentIndex = i + 1
                        lineEndGraphemeIndex = 0
                        i += 1
                        continue
                    }

                    if !hasContent {
                        if startGraphemeIndex > 0 {
                            fillStart = startGraphemeIndex
                        } else {
                            let startExtra = lineStartExtras?[i] ?? 0
                            let followedBySoftHyphen = i + 1 < segmentCount
                                && RichInlineSegmentFlags.kind(of: segmentFlags[i + 1]) == .softHyphen
                            let startFitAdvance = (letterSpacing > 0 && spaced && followedBySoftHyphen)
                                ? w
                                : fitAdvance
                            if startFitAdvance + startExtra - endTrim > fitLimit
                                && breakableFitAdvances[i] != nil
                                && !hangs
                            {
                                fillStart = 0
                            } else {
                                hasContent = true
                                lineEndSegmentIndex = i + 1
                                lineEndGraphemeIndex = 0
                                lineW = w + startExtra
                                if hangs {
                                    hangStartWidth += startExtra
                                }
                                lineEndTrimmed = (fitAdvance + startExtra > fitLimit && kind != .object) ? endTrim : 0
                                if breakAfter
                                    && (i + 1 == segmentCount || (segmentFlags[i + 1] & RichInlineSegmentFlags.unbroken) == 0)
                                {
                                    pendingBreakSegmentIndex = i + 1
                                    pendingBreakWidth = hangs ? hangStartWidth : lineW - advance
                                }
                                if retreatsFromUnfitHyphen
                                    && breakAfter
                                    && pendingBreakSegmentIndex >= 0
                                    && pendingBreakWidth <= fitLimit
                                {
                                    fitBreakSegmentIndex = pendingBreakSegmentIndex
                                    fitBreakPaintWidth = pendingBreakWidth
                                }
                                i += 1
                                continue
                            }
                        }
                    } else {
                        let newFitW = hangs ? (hangStartWidth - hangEdgesWidth) : (lineW + fitAdvance)
                        var overflows = newFitW - endTrim > fitLimit
                        if hasItemData {
                            let narrowsOverflow = fitAdvance < 0 && (lineW - lineEndTrimmed) > fitLimit
                            overflows = (overflows || narrowsOverflow) && !(hangs && hangStays)
                        }

                        if overflows {
                            let contentW = lineW - lineEndTrimmed
                            if breakAfter
                                && (contentW <= fitLimit
                                    || (pendingBreakSegmentIndex < 0 && (kind == .space || kind == .zeroWidthBreak))
                                    || (kind == .zeroWidthBreak && i > 0 && RichInlineSegmentFlags.kind(of: segmentFlags[i - 1]) == .object))
                            {
                                endWidth = hangs ? hangStartWidth : contentW
                                lineW += advance
                                endSegmentIndex = i + 1
                                endGraphemeIndex = 0
                                break decided
                            }

                            let unbroken = (flags & RichInlineSegmentFlags.unbroken) != 0
                            if kind == .object
                                && unbroken
                                && hangEndSegmentIndex == i
                                && hangStartWidth - hangEdgesWidth / 2 <= fitLimit
                                && lineW - hangEdgesWidth / 2 > fitLimit
                            {
                                hangEndSegmentIndex = i + 1
                                hangStartWidth += w
                                hangEdgesWidth += w
                                lineW += advance
                                lineEndSegmentIndex = i + 1
                                lineEndGraphemeIndex = 0
                                i += 1
                                continue
                            }

                            if unbroken && pendingBreakSegmentIndex >= 0 {
                                lineEndSegmentIndex = pendingBreakSegmentIndex
                                lineEndGraphemeIndex = 0
                            }
                            if !unbroken || pendingBreakSegmentIndex >= 0 {
                                returnsFromHyphen = true
                                break decided
                            }

                            if breakableFitAdvances[i] == nil {
                                returnsFromHyphen = true
                                break decided
                            }
                            fillStart = 0
                            fillSpacing = leadingSpacing
                        } else {
                            if (flags & RichInlineSegmentFlags.returnable) != 0
                                && !breakAfter
                                && pendingBreakSegmentIndex != i
                            {
                                pendingBreakSegmentIndex = i
                                pendingBreakWidth = lineW
                            }
                            if retreatsFromUnfitHyphen
                                && !breakAfter
                                && (flags & RichInlineSegmentFlags.unbroken) == 0
                                && i > lineStartSegmentIndex
                                && !RichInlineSegmentFlags.breaksAfter(RichInlineSegmentFlags.kind(of: segmentFlags[i - 1]))
                                && lineW <= fitLimit
                            {
                                fitBreakSegmentIndex = i
                                fitBreakPaintWidth = lineW
                            }
                            lineEndSegmentIndex = i + 1
                            lineEndGraphemeIndex = 0
                            lineW += advance
                            if fitAdvance != 0 && !hangs {
                                lineEndTrimmed = (newFitW > fitLimit && kind != .object) ? endTrim : 0
                            }
                            if breakAfter
                                && (i + 1 == segmentCount || (segmentFlags[i + 1] & RichInlineSegmentFlags.unbroken) == 0)
                            {
                                pendingBreakSegmentIndex = i + 1
                                pendingBreakWidth = hangs ? hangStartWidth : lineW - advance - lineEndTrimmed
                            }
                            if retreatsFromUnfitHyphen
                                && breakAfter
                                && pendingBreakSegmentIndex >= 0
                                && pendingBreakWidth <= fitLimit
                            {
                                fitBreakSegmentIndex = pendingBreakSegmentIndex
                                fitBreakPaintWidth = pendingBreakWidth
                            }
                            i += 1
                            continue
                        }
                    }

                    guard let fitAdvances = breakableFitAdvances[i] else {
                        returnsFromHyphen = true
                        break decided
                    }
                    let fitCount = fitAdvances.count
                    for g in fillStart..<fitCount {
                        let baseGw = fitAdvances[g]
                        if !hasContent {
                            hasContent = true
                            lineEndSegmentIndex = i
                            lineEndGraphemeIndex = g + 1
                            lineW = baseGw + (g > 0 ? (insideExtras?[i] ?? 0) : (fillExtras?[i] ?? 0))
                        } else {
                            let candidatePaintWidth = lineW + baseGw + (g > fillStart ? letterSpacing : fillSpacing)
                            if candidatePaintWidth + letterSpacing > fitLimit {
                                break decided
                            }
                            lineW = candidatePaintWidth
                            lineEndSegmentIndex = i
                            lineEndGraphemeIndex = g + 1
                        }
                    }
                    if hasContent && lineEndSegmentIndex == i && lineEndGraphemeIndex == fitCount {
                        lineEndSegmentIndex = i + 1
                        lineEndGraphemeIndex = 0
                    }

                    i += 1
                }

                endSegmentIndex = consumedEndSegmentIndex
                endGraphemeIndex = 0
                if pendingBreakSegmentIndex == consumedEndSegmentIndex && lineEndGraphemeIndex == 0 {
                    endWidth = pendingBreakWidth
                    returnsFromHyphen = true
                } else {
                    endWidth = lineW - lineEndTrimmed
                }
            }

            if hasContent {
                if returnsFromHyphen
                    && fitBreakSegmentIndex >= 0
                    && pendingBreakSegmentIndex == lineEndSegmentIndex
                    && lineEndGraphemeIndex == 0
                    && returnsFromUnfitHyphen(
                        breakSegmentIndex: lineEndSegmentIndex,
                        breakWidth: pendingBreakWidth,
                        fitLimit: fitLimit,
                        lineStartSegmentIndex: lineStartSegmentIndex,
                        storage: storage
                    )
                {
                    endSegmentIndex = fitBreakSegmentIndex
                    endGraphemeIndex = 0
                    endWidth = fitBreakPaintWidth
                } else if endSegmentIndex < 0 {
                    endSegmentIndex = lineEndSegmentIndex
                    endGraphemeIndex = lineEndGraphemeIndex
                    if pendingBreakSegmentIndex == lineEndSegmentIndex && lineEndGraphemeIndex == 0 {
                        endWidth = pendingBreakWidth
                    } else if hasItemData && hangEndSegmentIndex == lineEndSegmentIndex && lineEndGraphemeIndex == 0 {
                        endWidth = hangStartWidth
                    } else {
                        endWidth = lineW - lineEndTrimmed
                    }
                }

                cursor = LayoutCursor(segmentIndex: endSegmentIndex, graphemeIndex: endGraphemeIndex)

                let hangsWhereUnfit = endGraphemeIndex == 0
                    && hangEndSegmentIndex >= 0
                    && (endSegmentIndex == hangEndSegmentIndex || endSegmentIndex == hangEndSegmentIndex + 1)
                    && (hangEndSegmentIndex == segmentCount
                        || RichInlineSegmentFlags.kind(of: segmentFlags[hangEndSegmentIndex]) == .hardBreak)
                let baseWidth = hangsWhereUnfit ? (lineW - lineEndTrimmed) : endWidth
                let paintWidth = baseWidth + getTerminalLetterSpacing(
                    endGraphemeIndex: endGraphemeIndex,
                    endSegmentIndex: endSegmentIndex,
                    startGraphemeIndex: lineStartGraphemeIndex,
                    startSegmentIndex: lineStartSegmentIndex,
                    storage: storage
                )
                lineWidth = hangsWhereUnfit ? max(hangStartWidth, min(paintWidth, availableWidth)) : paintWidth
            }
        }

        guard let resolvedWidth = lineWidth else { break }
        lastLineWidth = resolvedWidth
        stats.lineCount += 1
        if CGFloat(resolvedWidth) > stats.maxLineWidth {
            stats.maxLineWidth = CGFloat(resolvedWidth)
        }
        onLine?(
            resolvedWidth,
            lineStartSegmentIndex,
            lineStartGraphemeIndex,
            cursor.segmentIndex,
            cursor.graphemeIndex
        )
        if singleLine || !normalizeRichLineStart(storage, cursor: &cursor) {
            break
        }
    }

    return lastLineWidth
}

// MARK: - Line Range & Fragment Construction

private func getRichPartWidth(
    from: Int,
    segmentIndex: Int,
    storage: RichInlineStorage,
    to: Int
) -> Double {
    guard let advances = storage.breakableFitAdvances[segmentIndex] else {
        return storage.widths[segmentIndex]
    }
    let end = to < 0 ? advances.count : min(to, advances.count)
    let start = min(max(from, 0), end)
    let letterSpacing = storage.letterSpacing
    var w: Double = 0
    for g in start..<end {
        w += advances[g] + letterSpacing
    }
    if from > 0 {
        w += storage.insideExtras?[segmentIndex] ?? 0
    } else {
        w += storage.fillExtras?[segmentIndex] ?? 0
    }
    return w
}

private func createOnlyItemLine(
    endGraphemeIndex: Int,
    endSegmentIndex: Int,
    startGraphemeIndex: Int,
    startSegmentIndex: Int,
    storage: RichInlineStorage,
    width: Double
) -> RichInlineLineRange {
    let onlyItem = storage.onlyItem
    let ended = endSegmentIndex >= storage.widths.count
    let fragment = RichInlineFragmentRange(
        itemIndex: onlyItem,
        gapBefore: 0,
        gapItemIndex: -1,
        occupiedWidth: CGFloat(width),
        start: LayoutCursor(segmentIndex: startSegmentIndex, graphemeIndex: startGraphemeIndex),
        end: LayoutCursor(segmentIndex: endSegmentIndex, graphemeIndex: endGraphemeIndex)
    )
    let end = RichInlineCursor(
        itemIndex: ended ? (storage.itemSegments.count - 1) : onlyItem,
        segmentIndex: ended ? 0 : endSegmentIndex,
        graphemeIndex: endGraphemeIndex
    )
    return RichInlineLineRange(
        fragments: [fragment],
        width: CGFloat(max(0, width)),
        end: end
    )
}

private func createRichLine(
    endGraphemeIndex: Int,
    endSegmentIndex: Int,
    startGraphemeIndex: Int,
    startSegmentIndex: Int,
    storage: RichInlineStorage,
    width: Double
) -> RichInlineLineRange {
    let widths = storage.widths
    let segmentFlags = storage.segmentFlags
    let lineStartExtras = storage.lineStartExtras
    let letterSpacing = storage.letterSpacing
    let itemSegments = storage.itemSegments
    let segmentItems = storage.segmentItems
    let gapSegments = storage.gapSegments
    let itemCount = itemSegments.count - 1

    let endItemIndex = endSegmentIndex >= widths.count ? itemCount : segmentItems[endSegmentIndex]
    let end = RichInlineCursor(
        itemIndex: endItemIndex,
        segmentIndex: endSegmentIndex - itemSegments[endItemIndex],
        graphemeIndex: endGraphemeIndex
    )

    var fragments: [RichInlineFragmentRange] = []
    let lastSegmentIndex = endGraphemeIndex > 0 ? endSegmentIndex : (endSegmentIndex - 1)

    let firstPartWidth: Double
    if startSegmentIndex <= lastSegmentIndex && (startGraphemeIndex > 0 || startSegmentIndex == endSegmentIndex) {
        firstPartWidth = getRichPartWidth(
            from: startGraphemeIndex,
            segmentIndex: startSegmentIndex,
            storage: storage,
            to: startSegmentIndex < endSegmentIndex ? -1 : endGraphemeIndex
        )
    } else {
        firstPartWidth = 0
    }

    let lastPartWidth: Double
    if endGraphemeIndex > 0 && endSegmentIndex > startSegmentIndex {
        lastPartWidth = getRichPartWidth(
            from: 0,
            segmentIndex: endSegmentIndex,
            storage: storage,
            to: endGraphemeIndex
        )
    } else {
        lastPartWidth = 0
    }

    let bare = storage.plainWidths
        && startGraphemeIndex == 0
        && endGraphemeIndex == 0
        && (lineStartExtras == nil || startSegmentIndex >= widths.count || lineStartExtras![startSegmentIndex] == 0)

    var lineW: Double = 0
    var gap: Double = 0
    var gapItemIndex = -1
    var occupiedWidth: Double = 0
    var to = startSegmentIndex

    if bare {
        if startSegmentIndex <= lastSegmentIndex {
            for i in startSegmentIndex...lastSegmentIndex {
                if i == to {
                    if !fragments.isEmpty {
                        fragments[fragments.count - 1].occupiedWidth = CGFloat(occupiedWidth)
                    }
                    let itemIndex = segmentItems[i]
                    if gapSegments[i] != 0 {
                        gap = widths[i]
                        gapItemIndex = itemIndex
                        to = i + 1
                        continue
                    }
                    let first = itemSegments[itemIndex]
                    to = min(itemSegments[itemIndex + 1], lastSegmentIndex + 1)
                    if to > i && gapSegments[to - 1] != 0 {
                        to -= 1
                    }
                    fragments.append(RichInlineFragmentRange(
                        itemIndex: itemIndex,
                        gapBefore: CGFloat(gap),
                        gapItemIndex: gapItemIndex,
                        occupiedWidth: 0,
                        start: LayoutCursor(segmentIndex: i - first, graphemeIndex: 0),
                        end: LayoutCursor(segmentIndex: to - first, graphemeIndex: 0)
                    ))
                    lineW += gap
                    gap = 0
                    gapItemIndex = -1
                    occupiedWidth = 0
                }
                let segW = widths[i]
                occupiedWidth += segW
                lineW += segW
            }
        }
    } else {
        if startSegmentIndex <= lastSegmentIndex {
            for i in startSegmentIndex...lastSegmentIndex {
                if i == to {
                    if !fragments.isEmpty {
                        fragments[fragments.count - 1].occupiedWidth = CGFloat(occupiedWidth)
                    }
                    let itemIndex = segmentItems[i]
                    if gapSegments[i] != 0 {
                        let isSpaced = letterSpacing != 0 && (segmentFlags[i] & RichInlineSegmentFlags.spaced) != 0
                        gap = widths[i] + (isSpaced ? letterSpacing : 0)
                        gapItemIndex = itemIndex
                        to = i + 1
                        continue
                    }
                    let first = itemSegments[itemIndex]
                    to = min(itemSegments[itemIndex + 1], lastSegmentIndex + 1)
                    if to > i && gapSegments[to - 1] != 0 {
                        to -= 1
                    }
                    let endsInside = to > endSegmentIndex
                    fragments.append(RichInlineFragmentRange(
                        itemIndex: itemIndex,
                        gapBefore: CGFloat(gap),
                        gapItemIndex: gapItemIndex,
                        occupiedWidth: 0,
                        start: LayoutCursor(
                            segmentIndex: i - first,
                            graphemeIndex: i == startSegmentIndex ? startGraphemeIndex : 0
                        ),
                        end: LayoutCursor(
                            segmentIndex: (endsInside ? endSegmentIndex : to) - first,
                            graphemeIndex: endsInside ? endGraphemeIndex : 0
                        )
                    ))
                    lineW += gap
                    gap = 0
                    gapItemIndex = -1
                    occupiedWidth = 0
                }

                let w: Double
                if (i > startSegmentIndex || startGraphemeIndex == 0) && i < endSegmentIndex {
                    let startExtra = (i == startSegmentIndex) ? (lineStartExtras?[i] ?? 0) : 0
                    let baseW = RichInlineSegmentFlags.kind(of: segmentFlags[i]) != .tab
                        ? widths[i]
                        : getRichItemTabAdvance(storage, index: i, lineWidth: lineW + startExtra)
                    let spacedDelta = (letterSpacing != 0 && (segmentFlags[i] & RichInlineSegmentFlags.spaced) != 0)
                        ? letterSpacing
                        : 0
                    w = startExtra + baseW + spacedDelta
                } else {
                    w = i == startSegmentIndex ? firstPartWidth : lastPartWidth
                }
                occupiedWidth += w
                lineW += w
            }
        }
    }

    if !fragments.isEmpty {
        fragments[fragments.count - 1].occupiedWidth = CGFloat(occupiedWidth)
    }

    var rest = lineW - width
    if rest < 0 && !fragments.isEmpty {
        fragments[fragments.count - 1].occupiedWidth -= CGFloat(rest)
    }

    let openingEdges = storage.openingEdges
    var k = fragments.count - 1
    while k >= 0 && rest > 0 {
        let edge: Double
        if let edges = openingEdges, fragments[k].start.graphemeIndex == 0 {
            edge = edges[itemSegments[fragments[k].itemIndex] + fragments[k].start.segmentIndex]
        } else {
            edge = 0
        }
        let currentOccupied = Double(fragments[k].occupiedWidth)
        if currentOccupied > edge {
            let part = min(rest, currentOccupied - edge)
            fragments[k].occupiedWidth = CGFloat(currentOccupied - part)
            rest -= part
        }
        let currentGap = Double(fragments[k].gapBefore)
        if rest > 0 && currentGap > 0 {
            let part = min(rest, currentGap)
            let updatedGap = currentGap - part
            rest -= part
            if updatedGap < 1e-9 {
                fragments[k].gapBefore = 0
                fragments[k].gapItemIndex = -1
            } else {
                fragments[k].gapBefore = CGFloat(updatedGap)
            }
        }
        k -= 1
    }

    return RichInlineLineRange(
        fragments: fragments,
        width: CGFloat(max(0, width)),
        end: end
    )
}

// MARK: - Text Materialization & Source Offset Helpers

private func graphemeUTF16Ends(of text: String) -> [Int] {
    var ends: [Int] = []
    ends.reserveCapacity(text.count)
    var utf16Pos = 0
    for char in text {
        utf16Pos += char.utf16.count
        ends.append(utf16Pos)
    }
    return ends
}

@inline(__always)
private func getSourceOffset(
    segmentIndex: Int,
    storage: RichInlineStorage,
    unit: Int
) -> Int {
    if let units = storage.sourceUnits?[segmentIndex] {
        guard !units.isEmpty else { return storage.sourceStarts[segmentIndex] }
        let clamped = min(max(unit, 0), units.count - 1)
        return units[clamped]
    }
    return storage.sourceStarts[segmentIndex] + unit
}

private func sliceSegmentGraphemes(
    _ text: String,
    endGrapheme: Int?,
    startGrapheme: Int
) -> String {
    let ends = graphemeUTF16Ends(of: text)
    let count = ends.count
    let loGrapheme = min(max(startGrapheme, 0), count)
    let hiGrapheme = min(max(endGrapheme ?? count, loGrapheme), count)
    guard loGrapheme < hiGrapheme else { return "" }

    let utf16 = text.utf16
    let loUTF16 = loGrapheme == 0 ? 0 : ends[loGrapheme - 1]
    let hiUTF16 = ends[hiGrapheme - 1]
    let startIdx = utf16.index(utf16.startIndex, offsetBy: loUTF16)
    let endIdx = utf16.index(utf16.startIndex, offsetBy: hiUTF16)
    return String(utf16[startIdx..<endIdx]) ?? ""
}

private func buildRichRangeText(
    endGraphemeIndex: Int,
    endSegmentIndex: Int,
    startGraphemeIndex: Int,
    startSegmentIndex: Int,
    storage: RichInlineStorage
) -> String {
    let segments = storage.segments
    let segmentFlags = storage.segmentFlags
    let segmentCount = segments.count
    let segmentEnd = min(endSegmentIndex, segmentCount)

    var text = ""
    if startSegmentIndex < segmentEnd {
        for i in startSegmentIndex..<segmentEnd {
            let kind = RichInlineSegmentFlags.kind(of: segmentFlags[i])
            if kind == .softHyphen || kind == .hardBreak {
                continue
            }
            if (kind == .zeroWidthGlue || kind == .zeroWidthBreak), segments[i].utf16.first == 0x00AD {
                continue
            }
            if i == startSegmentIndex && startGraphemeIndex > 0 {
                text.append(sliceSegmentGraphemes(segments[i], endGrapheme: nil, startGrapheme: startGraphemeIndex))
            } else {
                text.append(segments[i])
            }
        }
    }

    if endGraphemeIndex > 0 && endSegmentIndex < segmentCount {
        let startG = startSegmentIndex == endSegmentIndex ? startGraphemeIndex : 0
        text.append(sliceSegmentGraphemes(segments[endSegmentIndex], endGrapheme: endGraphemeIndex, startGrapheme: startG))
    }

    return text
}

private func buildRichLineTextFromRange(
    endGraphemeIndex: Int,
    endSegmentIndex: Int,
    startGraphemeIndex: Int,
    startSegmentIndex: Int,
    storage: RichInlineStorage
) -> String {
    var text = buildRichRangeText(
        endGraphemeIndex: endGraphemeIndex,
        endSegmentIndex: endSegmentIndex,
        startGraphemeIndex: startGraphemeIndex,
        startSegmentIndex: startSegmentIndex,
        storage: storage
    )
    if isRichDiscretionaryLineEnd(
        endGraphemeIndex: endGraphemeIndex,
        endSegmentIndex: endSegmentIndex,
        segmentCount: storage.widths.count,
        segmentFlags: storage.segmentFlags
    ) {
        text.append("-")
    }
    return text
}
