import CoreGraphics
import Foundation

/// Minimum unspaced segment width (points) at which emergency grapheme breaking
/// switches from standalone grapheme widths to prefix-difference advances.
private let richPrefixFitMinWidth: Double = 80

/// Upper bound on grapheme count for prefix-difference measurement; longer segments
/// fall back to linear pair-context differences.
private let richMaxPrefixFitGraphemes = 96

// MARK: - Public & Internal Preparation Entry Points

/// Prepares a sequence of rich inline entries for fast line-breaking queries.
public func prepareRichInline(
    _ entries: [RichInlineEntry],
    options: RichInlineOptions = RichInlineOptions()
) -> PreparedRichInline {
    prepareRichInlineImpl(
        entries: entries,
        options: options,
        useCache: true
    ) { descriptor in
        SegmentMeasurer(font: descriptor.font)
    }
}

/// Internal measurer-injection overload for deterministic testing.
func prepareRichInline(
    _ entries: [RichInlineEntry],
    options: RichInlineOptions = RichInlineOptions(),
    measurerFactory: (FontDescriptor) -> any TextWidthMeasuring
) -> PreparedRichInline {
    prepareRichInlineImpl(
        entries: entries,
        options: options,
        useCache: false,
        measurerFactory: measurerFactory
    )
}

// MARK: - Font Measurement Pool

/// Per-prepare pool reusing `TextWidthMeasuring` instances and `SegmentMetricsCache.Session`s
/// across items that share a `FontDescriptor`.
private final class RichFontMeasurementPool {
    private var measurers: [FontDescriptor: any TextWidthMeasuring] = [:]
    private var sessions: [FontDescriptor: SegmentMetricsCache.Session] = [:]
    private let useCache: Bool

    init(useCache: Bool) {
        self.useCache = useCache
    }

    func commitAll() {
        for session in sessions.values {
            session.commit()
        }
    }

    func context(
        for font: FontDescriptor,
        measurerFactory: (FontDescriptor) -> any TextWidthMeasuring
    ) -> (measurer: any TextWidthMeasuring, session: SegmentMetricsCache.Session?) {
        let measurer: any TextWidthMeasuring
        if let existing = measurers[font] {
            measurer = existing
        } else {
            let created = measurerFactory(font)
            measurers[font] = created
            measurer = created
        }

        let session: SegmentMetricsCache.Session?
        if useCache {
            if let existing = sessions[font] {
                session = existing
            } else {
                let created = sharedMetricsCache.makeSession(font: font)
                sessions[font] = created
                session = created
            }
        } else {
            session = nil
        }

        return (measurer: measurer, session: session)
    }
}

// MARK: - Core Preparation Implementation

private func prepareRichInlineImpl(
    entries: [RichInlineEntry],
    options: RichInlineOptions,
    useCache: Bool,
    measurerFactory: (FontDescriptor) -> any TextWidthMeasuring
) -> PreparedRichInline {
    let whiteSpace = options.whiteSpace
    let wordBreak = options.wordBreak
    let preserve = whiteSpace == .preWrap

    let pool = RichFontMeasurementPool(useCache: useCache)
    defer { pool.commitAll() }

    // Fast path: a paragraph with a single non-empty, non-atomic, unpadded text item
    // lays out identically to plain text (skipping multi-item paragraph assembly).
    var onlyIndex = -1
    for index in 0..<entries.count {
        if case .item(let item) = entries[index], item.text.isEmpty {
            continue
        }
        if onlyIndex >= 0 {
            onlyIndex = -1
            break
        }
        onlyIndex = index
    }

    if onlyIndex >= 0,
       case .item(let only) = entries[onlyIndex],
       only.breakMode != .never,
       sanitizeFinite(only.extraWidth) == 0
    {
        let analysis = analyzeText(only.text, whiteSpace: whiteSpace, wordBreak: wordBreak)
        let letterSpacing = sanitizeFinite(only.letterSpacing)
        let seg = analysis.segmentation
        let count = seg.count

        var widths: [Double] = []
        var segmentFlags: [UInt8] = []
        var breakableFitAdvances: [[Double]?] = []
        widths.reserveCapacity(count)
        segmentFlags.reserveCapacity(count)
        breakableFitAdvances.reserveCapacity(count)

        let ctx = pool.context(for: only.font, measurerFactory: measurerFactory)
        let measured = measureRichSegments(
            analysis: analysis,
            breakableFitAdvances: &breakableFitAdvances,
            from: 0,
            letterSpacing: letterSpacing,
            measurer: ctx.measurer,
            overflowBreaks: true,
            segmentFlags: &segmentFlags,
            session: ctx.session,
            to: count,
            widths: &widths
        )

        var itemSegments: [Int] = []
        itemSegments.reserveCapacity(entries.count + 1)
        for index in 0...entries.count {
            itemSegments.append(index <= onlyIndex ? 0 : count)
        }

        let (sourceStarts, sourceEnds, sourceUnits) = buildSingleItemSources(
            analysis: analysis,
            source: only.text,
            whiteSpace: whiteSpace
        )

        let draft = RichInlineStorage(
            breakableFitAdvances: breakableFitAdvances,
            discretionaryHyphenContexts: measured.discretionaryHyphenContexts,
            discretionaryHyphenWidth: measured.discretionaryHyphenWidth,
            fillExtras: nil,
            gapSegments: [],
            hasItemData: false,
            hyphenWidths: nil,
            insideExtras: nil,
            itemSegments: itemSegments,
            letterSpacing: letterSpacing,
            lineEndTrims: nil,
            lineStartExtras: nil,
            onlyItem: onlyIndex,
            openingEdges: nil,
            plainWidths: false,
            segmentFlags: segmentFlags,
            segmentItems: [],
            segments: seg.texts,
            simpleLineWalkFastPath: measured.simpleKinds && !seg.hasUnbroken,
            sourceEnds: sourceEnds,
            sourceStarts: sourceStarts,
            sourceUnits: sourceUnits,
            tabStopAdvance: measured.tabStopAdvance,
            tabStopAdvances: nil,
            wholeEnd: 0,
            wholeStart: 0,
            wholeWidth: nil,
            widths: widths
        )

        return PreparedRichInline(storage: attachWholeLine(to: draft))
    }

    // Multi-item / box / atomic / padded paragraph assembly.
    var source = ""
    var sourceUTF16Length = 0
    var starts: [Int] = []
    var atomic: [Bool] = []
    starts.reserveCapacity(entries.count)
    atomic.reserveCapacity(entries.count)

    var paddedOrObject = false
    var padded = 0
    var sharedSpacing: Double?
    var spacingsDiffer = false
    var mayNarrow = false

    for entry in entries {
        starts.append(sourceUTF16Length)
        switch entry {
        case .box:
            atomic.append(true)
            source.append("\u{FFFC}")
            sourceUTF16Length += 1
            paddedOrObject = true

        case .item(let item):
            let isAtomic = item.breakMode == .never && !item.text.isEmpty
            let extraWidth = sanitizeFinite(item.extraWidth)
            atomic.append(isAtomic)
            if isAtomic {
                source.append("\u{FFFC}")
                sourceUTF16Length += 1
            } else {
                source.append(item.text)
                sourceUTF16Length += item.text.utf16.count
                if !item.text.isEmpty {
                    let letterSpacing = sanitizeFinite(item.letterSpacing)
                    if let existing = sharedSpacing, existing != letterSpacing {
                        spacingsDiffer = true
                    }
                    if sharedSpacing == nil {
                        sharedSpacing = letterSpacing
                    }
                    if letterSpacing < 0 {
                        mayNarrow = true
                    }
                }
            }
            if isAtomic || extraWidth != 0 {
                paddedOrObject = true
            }
            if !isAtomic && !item.text.isEmpty && extraWidth != 0 {
                padded += 1
            }
            if !item.text.isEmpty && extraWidth < 0 {
                mayNarrow = true
            }
        }
    }

    let boundaries = ParagraphItemBoundaries(atomic: atomic, starts: starts)
    let paraAnalysis = analyzeParagraph(
        source,
        boundaries: boundaries,
        whiteSpace: whiteSpace,
        wordBreak: wordBreak
    )
    let analysis = paraAnalysis.analysis
    let seg = analysis.segmentation
    let offsets = paraAnalysis.sourceOffsets
    let count = seg.count

    guard count > 0 else {
        let itemSegments = [Int](repeating: 0, count: entries.count + 1)
        let emptyStorage = RichInlineStorage(
            breakableFitAdvances: [],
            discretionaryHyphenContexts: nil,
            discretionaryHyphenWidth: 0,
            fillExtras: nil,
            gapSegments: [],
            hasItemData: false,
            hyphenWidths: nil,
            insideExtras: nil,
            itemSegments: itemSegments,
            letterSpacing: 0,
            lineEndTrims: nil,
            lineStartExtras: nil,
            onlyItem: -1,
            openingEdges: nil,
            plainWidths: true,
            segmentFlags: [],
            segmentItems: [],
            segments: [],
            simpleLineWalkFastPath: true,
            sourceEnds: [],
            sourceStarts: [],
            sourceUnits: nil,
            tabStopAdvance: 0,
            tabStopAdvances: nil,
            wholeEnd: 0,
            wholeStart: 0,
            wholeWidth: nil,
            widths: []
        )
        return PreparedRichInline(storage: emptyStorage)
    }

    let maxSegments = count + padded
    let sourceUTF16 = preserve ? Array(source.utf16) : []

    var widths: [Double] = []
    var segmentFlags: [UInt8] = []
    var breakableFitAdvances: [[Double]?] = []
    var segments: [String] = []
    var sourceStarts: [Int] = []
    var sourceEnds: [Int] = []
    var sourceUnits: [[Int]?]?
    var itemSegments: [Int] = []

    widths.reserveCapacity(maxSegments)
    segmentFlags.reserveCapacity(maxSegments)
    breakableFitAdvances.reserveCapacity(maxSegments)
    segments.reserveCapacity(maxSegments)
    sourceStarts.reserveCapacity(maxSegments)
    sourceEnds.reserveCapacity(maxSegments)
    itemSegments.reserveCapacity(entries.count + 1)

    var lineStartExtras: [Double]?
    var lineEndTrims: [Double]?
    var discretionaryHyphenContexts: [Double]?
    var insideExtras: [Double]?
    var fillExtras: [Double]?
    var openingEdges: [Double]?

    let readsItemFonts = source.contains("\u{00AD}") || (preserve && source.contains("\t"))
    var hyphenWidths = readsItemFonts ? [Double](repeating: 0, count: entries.count) : []
    var tabStopAdvances = readsItemFonts ? [Double](repeating: 0, count: entries.count) : []
    var firstTextItem = -1
    var fontsDiffer = false
    var simple = !seg.hasUnbroken
    var marksReturnable = false
    var itemStart = 0

    var from = 0
    while from < count {
        let offset = offsets[seg.starts[from]]
        var index = itemSegments.isEmpty ? 0 : itemSegments.count - 1
        while index + 1 < starts.count && starts[index + 1] <= offset {
            index += 1
        }
        while itemSegments.count <= index {
            itemSegments.append(widths.count)
        }
        let itemEnd = index + 1 < starts.count ? starts[index + 1] : sourceUTF16Length
        var to = from + 1
        while to < count && offsets[seg.starts[to]] < itemEnd {
            to += 1
        }

        let entry = entries[index]
        let previousItemStart = itemStart
        itemStart = widths.count

        // Atomic box or `breakMode: .never` item -> single `.object` segment.
        if case .box(let box) = entry {
            let boxWidth = sanitizeBoxWidth(box.width)
            simple = false
            segmentFlags.append(RichInlineSegmentKind.object.rawValue)
            widths.append(boxWidth)
            segments.append("")
            breakableFitAdvances.append(nil)
            sourceStarts.append(0)
            sourceEnds.append(0)
            from = to
            continue
        }

        guard case .item(let item) = entry else {
            from = to
            continue
        }

        if atomic[index] {
            let ownAnalysis = analyzeText(item.text, whiteSpace: .normal, wordBreak: wordBreak)
            let ownSeg = ownAnalysis.segmentation
            let ownLetterSpacing = sanitizeFinite(item.letterSpacing)
            let ownExtraWidth = sanitizeFinite(item.extraWidth)

            var ownWidths: [Double] = []
            var ownFlags: [UInt8] = []
            var ownBreakable: [[Double]?] = []
            ownWidths.reserveCapacity(ownSeg.count)
            ownFlags.reserveCapacity(ownSeg.count)
            ownBreakable.reserveCapacity(ownSeg.count)

            let ctx = pool.context(for: item.font, measurerFactory: measurerFactory)
            let ownMeasured = measureRichSegments(
                analysis: ownAnalysis,
                breakableFitAdvances: &ownBreakable,
                from: 0,
                letterSpacing: ownLetterSpacing,
                measurer: ctx.measurer,
                overflowBreaks: false,
                segmentFlags: &ownFlags,
                session: ctx.session,
                to: ownSeg.count,
                widths: &ownWidths
            )

            let ownStorage = RichInlineStorage(
                breakableFitAdvances: ownBreakable,
                discretionaryHyphenContexts: ownMeasured.discretionaryHyphenContexts,
                discretionaryHyphenWidth: ownMeasured.discretionaryHyphenWidth,
                fillExtras: nil,
                gapSegments: [],
                hasItemData: false,
                hyphenWidths: nil,
                insideExtras: nil,
                itemSegments: [0, ownSeg.count],
                letterSpacing: ownLetterSpacing,
                lineEndTrims: nil,
                lineStartExtras: nil,
                onlyItem: 0,
                openingEdges: nil,
                plainWidths: false,
                segmentFlags: ownFlags,
                segmentItems: [],
                segments: ownSeg.texts,
                simpleLineWalkFastPath: ownMeasured.simpleKinds && !ownSeg.hasUnbroken,
                sourceEnds: [],
                sourceStarts: [],
                sourceUnits: nil,
                tabStopAdvance: ownMeasured.tabStopAdvance,
                tabStopAdvances: nil,
                wholeEnd: 0,
                wholeStart: 0,
                wholeWidth: nil,
                widths: ownWidths
            )

            var atomicWidth: Double = 0
            var ownCursor = LayoutCursor.start
            if normalizeRichLineStart(ownStorage, cursor: &ownCursor),
               let stepped = stepRichLineGeometryFromStart(ownStorage, cursor: &ownCursor, maxWidth: .infinity)
            {
                atomicWidth = stepped
            }
            atomicWidth += ownExtraWidth

            // Build collapsed/trimmed chip text without soft hyphens or hard breaks.
            var chipText = ""
            chipText.reserveCapacity(ownAnalysis.normalized.utf8.count)
            for i in 0..<ownSeg.count {
                let kind = RichInlineSegmentFlags.kind(of: ownFlags[i])
                let ownText = ownSeg.texts[i]
                if kind == .softHyphen || kind == .hardBreak {
                    continue
                }
                if (kind == .zeroWidthGlue || kind == .zeroWidthBreak), ownText.utf16.first == 0x00AD {
                    continue
                }
                chipText.append(ownText)
            }

            let (textStart, textEnd) = trimmedCollapsibleUTF16Bounds(of: item.text)

            simple = false
            segmentFlags.append(RichInlineSegmentKind.object.rawValue)
            widths.append(atomicWidth)
            segments.append(chipText)
            breakableFitAdvances.append(nil)
            sourceStarts.append(textStart)
            sourceEnds.append(textEnd)
            from = to
            continue
        }

        // Regular breakable text item.
        let letterSpacing = sanitizeFinite(item.letterSpacing)
        let extraWidth = sanitizeFinite(item.extraWidth)
        let ctx = pool.context(for: item.font, measurerFactory: measurerFactory)

        // Single collapsible space item (e.g. styled gap between two words).
        if to == from + 1, seg.kinds[from] == .space, seg.texts[from] == " " {
            if letterSpacing != 0 {
                simple = false
            }
            var spaceFlags = RichInlineSegmentKind.space.rawValue
            if seg.unbrokenBefore[from] {
                spaceFlags |= RichInlineSegmentFlags.unbroken
            } else if seg.hasUnbroken {
                spaceFlags |= RichInlineSegmentFlags.returnable
            }
            if letterSpacing != 0 {
                spaceFlags |= RichInlineSegmentFlags.spaced
            }
            let spaceWidth = Double(ctx.session?.spaceWidth(measurer: ctx.measurer) ?? ctx.measurer.measureSpaceWidth())
            segmentFlags.append(spaceFlags)
            widths.append(spaceWidth + (spacingsDiffer ? letterSpacing : 0))
            segments.append(" ")
            breakableFitAdvances.append(nil)
            sourceStarts.append(offset - starts[index])
            sourceEnds.append(offset + 1 - starts[index])
            from = to
            continue
        }

        // Padded item (`extraWidth != 0`): opening edge for preserved whitespace, hard break, or ZWSP.
        var first = to
        if extraWidth != 0 {
            first = from
            while first < to && (seg.kinds[first] == .softHyphen || (first == from && seg.kinds[from] == .space)) {
                first += 1
            }
            let firstKind = first < to ? RichInlineSegmentFlags.fromBreakKind(seg.kinds[first]) : .text
            if firstKind == .preservedSpace
                || firstKind == .tab
                || firstKind == .hardBreak
                || (firstKind == .zeroWidthBreak && first == from)
            {
                let at = widths.count
                let prevKind = at > 0 ? RichInlineSegmentFlags.kind(of: segmentFlags[at - 1]) : .text
                let afterObject = at > 0 && prevKind == .object
                let prevPrevKind = at > 1 ? RichInlineSegmentFlags.kind(of: segmentFlags[at - 2]) : .text
                let afterTextSpaces = at - 1 > previousItemStart
                    && prevKind == .preservedSpace
                    && prevPrevKind != .tab
                    && prevPrevKind != .hardBreak
                    && (openingEdges == nil || openingEdges![at - 2] == 0)

                let fit = getOpeningFit(
                    afterTextSpaces: afterTextSpaces,
                    extraWidth: extraWidth,
                    from: from,
                    kinds: seg.kinds,
                    to: to
                )
                let breaksBefore = at == 0
                    || (firstKind == .zeroWidthBreak
                        ? (afterObject || prevKind == .space || prevKind == .preservedSpace || prevKind == .tab)
                        : afterObject)

                let edgeFlags: UInt8
                if fit == 0 {
                    edgeFlags = RichInlineSegmentKind.preservedSpace.rawValue
                } else if breaksBefore {
                    edgeFlags = RichInlineSegmentKind.object.rawValue
                } else {
                    edgeFlags = RichInlineSegmentKind.object.rawValue | RichInlineSegmentFlags.unbroken
                }

                segmentFlags.append(edgeFlags)
                widths.append(extraWidth)
                if openingEdges == nil {
                    openingEdges = [Double](repeating: 0, count: maxSegments)
                }
                openingEdges![at] = extraWidth

                if !breaksBefore && !seg.hasUnbroken {
                    marksReturnable = true
                }
                simple = false
                segments.append("")
                breakableFitAdvances.append(nil)
                sourceStarts.append(offset - starts[index])
                sourceEnds.append(offset - starts[index])

                if fit != 0 && fit != extraWidth {
                    if lineEndTrims == nil {
                        lineEndTrims = [Double](repeating: 0, count: maxSegments)
                    }
                    lineEndTrims![at] = extraWidth - fit
                }
                first = from - 1
            }
        }

        let itemAt = widths.count
        let sub = measureRichSegments(
            analysis: analysis,
            breakableFitAdvances: &breakableFitAdvances,
            from: from,
            letterSpacing: letterSpacing,
            measurer: ctx.measurer,
            overflowBreaks: true,
            segmentFlags: &segmentFlags,
            session: ctx.session,
            to: to,
            widths: &widths
        )
        simple = simple && sub.simpleKinds

        if readsItemFonts {
            hyphenWidths[index] = sub.discretionaryHyphenWidth
            tabStopAdvances[index] = sub.tabStopAdvance
            if firstTextItem < 0 {
                firstTextItem = index
            } else if hyphenWidths[index] != hyphenWidths[firstTextItem]
                || tabStopAdvances[index] != tabStopAdvances[firstTextItem]
            {
                fontsDiffer = true
            }
        }

        let normalizedUTF16 = analysis.normalized.utf16
        for i in from..<to {
            let s = i - from
            let at = itemAt + s
            let isSpaced = spacingsDiffer && (segmentFlags[at] & RichInlineSegmentFlags.spaced) != 0
            let holdsExtra = i == first

            if isSpaced || holdsExtra {
                if var advances = breakableFitAdvances[at] {
                    if isSpaced {
                        for g in 0..<advances.count {
                            advances[g] += letterSpacing
                        }
                    }
                    if holdsExtra && !advances.isEmpty {
                        advances[0] += extraWidth
                    }
                    breakableFitAdvances[at] = advances
                }
                if isSpaced {
                    widths[at] += letterSpacing
                }
                if holdsExtra {
                    widths[at] += extraWidth
                }
            }

            // No break inside a run of preserved spaces/tabs that continues across items.
            if s == 0 && at > 0 {
                let currKind = RichInlineSegmentFlags.kind(of: segmentFlags[at])
                let prevKind = RichInlineSegmentFlags.kind(of: segmentFlags[at - 1])
                if RichInlineSegmentFlags.isHangingKind(currKind) && RichInlineSegmentFlags.isHangingKind(prevKind) {
                    segmentFlags[at] |= RichInlineSegmentFlags.unbroken
                    if !seg.hasUnbroken {
                        marksReturnable = true
                    }
                }
            }

            let normStart = seg.starts[i]
            let normEnd = i + 1 < count ? seg.starts[i + 1] : offsets.count
            let rawSourceEnd = offsets[normEnd - 1] + 1
            var textEnd = normEnd
            sourceStarts.append(offsets[normStart] - starts[index])

            if rawSourceEnd > itemEnd {
                while textEnd > normStart && offsets[textEnd - 1] >= itemEnd {
                    textEnd -= 1
                }
                let startUTF16Idx = normalizedUTF16.index(normalizedUTF16.startIndex, offsetBy: normStart)
                let endUTF16Idx = normalizedUTF16.index(normalizedUTF16.startIndex, offsetBy: textEnd)
                segments.append(String(normalizedUTF16[startUTF16Idx..<endUTF16Idx]) ?? "")
                sourceEnds.append(itemEnd - starts[index])
            } else {
                segments.append(seg.texts[i])
                let adjustedEnd: Int
                if preserve,
                   rawSourceEnd < itemEnd,
                   sourceUTF16[rawSourceEnd - 1] == 0x0D,
                   sourceUTF16[rawSourceEnd] == 0x0A
                {
                    adjustedEnd = rawSourceEnd + 1
                } else {
                    adjustedEnd = rawSourceEnd
                }
                sourceEnds.append(adjustedEnd - starts[index])
            }

            if let units = getSourceUnits(from: normStart, itemStart: starts[index], offsets: offsets, to: textEnd) {
                if sourceUnits == nil {
                    sourceUnits = [[Int]?](repeating: nil, count: maxSegments)
                }
                sourceUnits![at] = units
            }

            if i > first && extraWidth != 0 {
                if lineStartExtras == nil {
                    lineStartExtras = [Double](repeating: 0, count: maxSegments)
                }
                lineStartExtras![at] = extraWidth
            }

            if let subContexts = sub.discretionaryHyphenContexts {
                if discretionaryHyphenContexts == nil {
                    discretionaryHyphenContexts = [Double](repeating: 0, count: maxSegments)
                }
                discretionaryHyphenContexts![at] = subContexts[s]
            }

            if i >= first && first < to && extraWidth != 0 {
                if insideExtras == nil {
                    insideExtras = [Double](repeating: 0, count: maxSegments)
                }
                insideExtras![at] = extraWidth
            }

            if i > first && first < to && extraWidth != 0 {
                if fillExtras == nil {
                    fillExtras = [Double](repeating: 0, count: maxSegments)
                }
                fillExtras![at] = extraWidth
            }
        }

        from = to
    }

    let segmentCount = widths.count
    while itemSegments.count <= entries.count {
        itemSegments.append(segmentCount)
    }

    if lineStartExtras != nil && lineStartExtras!.count > segmentCount {
        lineStartExtras!.removeLast(lineStartExtras!.count - segmentCount)
    }
    if lineEndTrims != nil && lineEndTrims!.count > segmentCount {
        lineEndTrims!.removeLast(lineEndTrims!.count - segmentCount)
    }
    if discretionaryHyphenContexts != nil && discretionaryHyphenContexts!.count > segmentCount {
        discretionaryHyphenContexts!.removeLast(discretionaryHyphenContexts!.count - segmentCount)
    }
    if insideExtras != nil && insideExtras!.count > segmentCount {
        insideExtras!.removeLast(insideExtras!.count - segmentCount)
    }
    if fillExtras != nil && fillExtras!.count > segmentCount {
        fillExtras!.removeLast(fillExtras!.count - segmentCount)
    }
    if openingEdges != nil && openingEdges!.count > segmentCount {
        openingEdges!.removeLast(openingEdges!.count - segmentCount)
    }
    if sourceUnits != nil && sourceUnits!.count > segmentCount {
        sourceUnits!.removeLast(sourceUnits!.count - segmentCount)
    }

    if marksReturnable || (discretionaryHyphenContexts != nil && !seg.hasUnbroken) {
        for i in 0..<segmentCount where (segmentFlags[i] & RichInlineSegmentFlags.unbroken) == 0 {
            segmentFlags[i] |= RichInlineSegmentFlags.returnable
        }
    }

    var segmentItems = [Int](repeating: 0, count: segmentCount)
    var gapSegments = [UInt8](repeating: 0, count: segmentCount)
    for index in 0..<entries.count {
        let firstSeg = itemSegments[index]
        let endSeg = itemSegments[index + 1]
        for i in firstSeg..<endSeg {
            segmentItems[i] = index
            if (i == firstSeg || i == endSeg - 1),
               RichInlineSegmentFlags.kind(of: segmentFlags[i]) == .space,
               segments[i].utf16.count == 1
            {
                gapSegments[i] = 1
            }
        }
    }

    var segmentHyphenWidths: [Double]?
    var segmentTabStopAdvances: [Double]?
    if fontsDiffer {
        var hws: [Double] = []
        var tss: [Double] = []
        hws.reserveCapacity(segmentCount)
        tss.reserveCapacity(segmentCount)
        for i in 0..<segmentCount {
            let itemIdx = segmentItems[i]
            hws.append(hyphenWidths[itemIdx])
            tss.append(tabStopAdvances[itemIdx])
        }
        segmentHyphenWidths = hws
        segmentTabStopAdvances = tss
    }

    let resolvedLetterSpacing: Double = (spacingsDiffer || sharedSpacing == nil) ? 0 : (sharedSpacing ?? 0)
    let defaultHyphenWidth = firstTextItem < 0 ? 0 : hyphenWidths[firstTextItem]
    let defaultTabStopAdvance = firstTextItem < 0 ? 0 : tabStopAdvances[firstTextItem]

    var onlyItem = -1
    if !paddedOrObject {
        for index in 0..<entries.count {
            if itemSegments[index] == itemSegments[index + 1] {
                continue
            }
            if onlyItem >= 0 {
                onlyItem = -1
                break
            }
            onlyItem = index
        }
    }

    let plainWidths = resolvedLetterSpacing == 0 && !(preserve && source.contains("\t"))

    let draft = RichInlineStorage(
        breakableFitAdvances: breakableFitAdvances,
        discretionaryHyphenContexts: discretionaryHyphenContexts,
        discretionaryHyphenWidth: defaultHyphenWidth,
        fillExtras: fillExtras,
        gapSegments: gapSegments,
        hasItemData: true,
        hyphenWidths: segmentHyphenWidths,
        insideExtras: insideExtras,
        itemSegments: itemSegments,
        letterSpacing: resolvedLetterSpacing,
        lineEndTrims: lineEndTrims,
        lineStartExtras: lineStartExtras,
        onlyItem: onlyItem,
        openingEdges: openingEdges,
        plainWidths: plainWidths,
        segmentFlags: segmentFlags,
        segmentItems: segmentItems,
        segments: segments,
        simpleLineWalkFastPath: simple,
        sourceEnds: sourceEnds,
        sourceStarts: sourceStarts,
        sourceUnits: sourceUnits,
        tabStopAdvance: defaultTabStopAdvance,
        tabStopAdvances: segmentTabStopAdvances,
        wholeEnd: 0,
        wholeStart: 0,
        wholeWidth: nil,
        widths: widths
    )

    if mayNarrow && onlyItem < 0 && narrowsLine(draft) {
        return PreparedRichInline(storage: draft)
    }
    return PreparedRichInline(storage: attachWholeLine(to: draft))
}

// MARK: - Per-Item Segment Measurement

private struct MeasuredRichItemResult {
    let discretionaryHyphenContexts: [Double]?
    let discretionaryHyphenWidth: Double
    let simpleKinds: Bool
    let tabStopAdvance: Double
}

private func measureRichSegments(
    analysis: TextAnalysis,
    breakableFitAdvances: inout [[Double]?],
    from: Int,
    letterSpacing: Double,
    measurer: any TextWidthMeasuring,
    overflowBreaks: Bool,
    segmentFlags: inout [UInt8],
    session: SegmentMetricsCache.Session?,
    to: Int,
    widths: inout [Double]
) -> MeasuredRichItemResult {
    let seg = analysis.segmentation
    let hasLetterSpacing = letterSpacing != 0

    var hasSpaceOrTab = false
    for i in from..<to {
        let kind = seg.kinds[i]
        if kind == .space || kind == .preservedSpace || kind == .tab {
            hasSpaceOrTab = true
            break
        }
    }

    let spaceWidth: Double = hasSpaceOrTab
        ? Double(session?.spaceWidth(measurer: measurer) ?? measurer.measureSpaceWidth())
        : 0
    let tabStopAdvance = (spaceWidth + letterSpacing) * 8

    var simpleKinds = !hasLetterSpacing
    var discretionaryHyphenContexts: [Double]?
    var previousJoinablePiece: String?
    var previousJoinableWidth: Double = 0

    for i in from..<to {
        let text = seg.texts[i]
        let baseKind = seg.kinds[i]
        let richKind = RichInlineSegmentFlags.fromBreakKind(baseKind)

        var width: Double = 0
        var spacingGraphemeCount = 0
        var fitAdvances: [Double]?

        switch richKind {
        case .text:
            let rawWidth = measureRichWidth(text, measurer: measurer, session: session)
            previousJoinablePiece = text
            previousJoinableWidth = rawWidth
            width = rawWidth

            var unspaced: [Int]?
            if hasLetterSpacing {
                var graphemeIndex = 0
                for char in text {
                    if isJoinedGrapheme(char) {
                        if unspaced == nil {
                            unspaced = []
                        }
                        unspaced!.append(graphemeIndex)
                    }
                    graphemeIndex += 1
                }
                spacingGraphemeCount = graphemeIndex
                if let unspaced {
                    width -= Double(unspaced.count) * letterSpacing
                }
            }

            if overflowBreaks && text.count > 1 {
                var advances = measureRichBreakableAdvances(
                    measurer: measurer,
                    rawWidth: rawWidth,
                    session: session,
                    text: text
                )
                if let unspaced, advances != nil {
                    for g in unspaced {
                        advances![g] -= letterSpacing
                    }
                }
                fitAdvances = advances
            }

        case .space, .preservedSpace:
            width = measureRichWidth(text, measurer: measurer, session: session)
            if hasLetterSpacing {
                spacingGraphemeCount = text.count
            }

        case .zeroWidthBreak:
            width = measureRichWidth(text, measurer: measurer, session: session)

        case .tab:
            width = 0

        case .control:
            width = measureRichWidth(text, measurer: measurer, session: session)

        case .glue:
            width = measureRichWidth(text, measurer: measurer, session: session)
            if hasLetterSpacing {
                spacingGraphemeCount = text.count
            }

        case .softHyphen, .zeroWidthGlue, .hardBreak, .object:
            width = 0
        }

        if richKind != .text && richKind != .space && richKind != .zeroWidthBreak {
            simpleKinds = false
        }
        if richKind != .text && richKind != .softHyphen {
            previousJoinablePiece = nil
        }

        var flags = richKind.rawValue
        if seg.unbrokenBefore[i] {
            flags |= RichInlineSegmentFlags.unbroken
        } else if seg.hasUnbroken {
            flags |= RichInlineSegmentFlags.returnable
        }
        if hasLetterSpacing && spacingGraphemeCount > 0 {
            flags |= RichInlineSegmentFlags.spaced
        }

        if spacingGraphemeCount > 1 {
            width += Double(spacingGraphemeCount - 1) * letterSpacing
        }

        segmentFlags.append(flags)
        widths.append(width)
        breakableFitAdvances.append(fitAdvances)

        if richKind != .text && text.utf16.first == 0x00AD {
            if discretionaryHyphenContexts == nil {
                discretionaryHyphenContexts = [Double](repeating: 0, count: i - from)
            }
            let narrowing = joinedSoftHyphenNarrowing(
                afterIndex: i,
                beforePiece: previousJoinablePiece,
                beforeWidth: previousJoinableWidth,
                measurer: measurer,
                seg: seg,
                session: session,
                to: to
            )
            discretionaryHyphenContexts!.append(narrowing)
        } else if discretionaryHyphenContexts != nil {
            discretionaryHyphenContexts!.append(0)
        }
    }

    let discretionaryHyphenWidth: Double
    if discretionaryHyphenContexts != nil {
        discretionaryHyphenWidth = Double(
            session?.discretionaryHyphenWidth(measurer: measurer)
                ?? measurer.measureDiscretionaryHyphenWidth()
        )
    } else {
        discretionaryHyphenWidth = 0
    }

    return MeasuredRichItemResult(
        discretionaryHyphenContexts: discretionaryHyphenContexts,
        discretionaryHyphenWidth: discretionaryHyphenWidth,
        simpleKinds: simpleKinds,
        tabStopAdvance: tabStopAdvance
    )
}

@inline(__always)
private func measureRichWidth(
    _ text: String,
    measurer: any TextWidthMeasuring,
    session: SegmentMetricsCache.Session?
) -> Double {
    if let session {
        return Double(session.metrics(for: text, measurer: measurer).width)
    }
    return Double(measurer.measureWidth(text))
}

private func measureRichBreakableAdvances(
    measurer: any TextWidthMeasuring,
    rawWidth: Double,
    session: SegmentMetricsCache.Session?,
    text: String
) -> [Double]? {
    let graphemeCount = text.count
    guard graphemeCount > 1 else { return nil }

    var advances: [Double] = []
    advances.reserveCapacity(graphemeCount)

    if rawWidth >= richPrefixFitMinWidth {
        if graphemeCount <= richMaxPrefixFitGraphemes {
            var prefix = ""
            prefix.reserveCapacity(text.utf8.count)
            var previousWidth: Double = 0
            for (index, char) in text.enumerated() {
                prefix.append(char)
                let prefixWidth = index == graphemeCount - 1
                    ? rawWidth
                    : measureRichWidth(prefix, measurer: measurer, session: session)
                advances.append(prefixWidth - previousWidth)
                previousWidth = prefixWidth
            }
            return advances
        }

        var previousGrapheme = ""
        var previousStandalone: Double = 0
        for (index, char) in text.enumerated() {
            let grapheme = String(char)
            let standalone = measureRichWidth(grapheme, measurer: measurer, session: session)
            if index == 0 {
                advances.append(standalone)
            } else {
                let pairWidth = measureRichWidth(previousGrapheme + grapheme, measurer: measurer, session: session)
                advances.append(pairWidth - previousStandalone)
            }
            previousGrapheme = grapheme
            previousStandalone = standalone
        }
        return advances
    }

    if session == nil {
        let measured = measurer.measureGraphemeWidths(text)
        for w in measured {
            advances.append(Double(w))
        }
        return advances
    }

    for char in text {
        advances.append(measureRichWidth(String(char), measurer: measurer, session: session))
    }
    return advances
}

private func joinedSoftHyphenNarrowing(
    afterIndex: Int,
    beforePiece: String?,
    beforeWidth: Double,
    measurer: any TextWidthMeasuring,
    seg: MergedSegmentation,
    session: SegmentMetricsCache.Session?,
    to: Int
) -> Double {
    guard let before = beforePiece else { return 0 }
    var next = afterIndex + 1
    while next < to && seg.kinds[next] == .softHyphen {
        next += 1
    }
    guard next < to && seg.kinds[next] == .text else { return 0 }
    let after = seg.texts[next]
    let afterWidth = measureRichWidth(after, measurer: measurer, session: session)
    let together = measureRichWidth(before + after, measurer: measurer, session: session)
    let diff = (beforeWidth + afterWidth) - together
    return diff > Double(lineFitEpsilon) ? diff : 0
}

// MARK: - Preparation Helpers

@inline(__always)
private func sanitizeFinite(_ value: CGFloat) -> Double {
    value.isFinite ? Double(value) : 0
}

@inline(__always)
private func sanitizeBoxWidth(_ value: CGFloat) -> Double {
    value.isFinite ? max(0, Double(value)) : 0
}

private func trimmedCollapsibleUTF16Bounds(of text: String) -> (start: Int, end: Int) {
    let scalars = text.unicodeScalars
    var sIdx = scalars.startIndex
    var textStart = 0
    while sIdx < scalars.endIndex && isCollapsibleWhitespaceScalar(scalars[sIdx]) {
        textStart += scalars[sIdx].utf16.count
        sIdx = scalars.index(after: sIdx)
    }
    var eIdx = scalars.endIndex
    var textEnd = text.utf16.count
    while eIdx > sIdx {
        let prev = scalars.index(before: eIdx)
        if isCollapsibleWhitespaceScalar(scalars[prev]) {
            textEnd -= scalars[prev].utf16.count
            eIdx = prev
        } else {
            break
        }
    }
    return (start: textStart, end: textEnd)
}

private func getOpeningFit(
    afterTextSpaces: Bool,
    extraWidth: Double,
    from: Int,
    kinds: [SegmentBreakKind],
    to: Int
) -> Double {
    let firstKind = kinds[from]
    let opensWithWhiteSpace = firstKind == .preservedSpace || firstKind == .tab
    let opensWithBreak = firstKind == .hardBreak || firstKind == .zeroWidthBreak
    var whiteSpaceEnd = from
    while whiteSpaceEnd < to && (kinds[whiteSpaceEnd] == .preservedSpace || kinds[whiteSpaceEnd] == .tab) {
        whiteSpaceEnd += 1
    }
    if opensWithWhiteSpace || opensWithBreak {
        return (afterTextSpaces || whiteSpaceEnd == to) ? 0 : extraWidth / 2
    }
    return extraWidth
}

private func getSourceUnits(
    from: Int,
    itemStart: Int,
    offsets: [Int],
    to: Int
) -> [Int]? {
    if to <= from || offsets[to - 1] - offsets[from] == to - 1 - from {
        return nil
    }
    var units: [Int] = []
    units.reserveCapacity(to - from)
    for unit in from..<to {
        units.append(offsets[unit] - itemStart)
    }
    return units
}

private func buildSingleItemSources(
    analysis: TextAnalysis,
    source: String,
    whiteSpace: WhiteSpaceMode
) -> (starts: [Int], ends: [Int], units: [[Int]?]?) {
    let seg = analysis.segmentation
    let count = seg.count
    guard count > 0 else {
        return (starts: [], ends: [], units: nil)
    }

    let sourceUTF16Count = source.utf16.count
    if analysis.normalized == source {
        var starts: [Int] = []
        var ends: [Int] = []
        starts.reserveCapacity(count)
        ends.reserveCapacity(count)
        for i in 0..<count {
            let s = seg.starts[i]
            let e = i + 1 < count ? seg.starts[i + 1] : sourceUTF16Count
            starts.append(s)
            ends.append(e)
        }
        return (starts: starts, ends: ends, units: nil)
    }

    let offsets = alignNormalizedToSource(
        normalized: analysis.normalized,
        source: source,
        whiteSpace: whiteSpace
    )
    let sourceUTF16 = whiteSpace == .preWrap ? Array(source.utf16) : []

    var starts: [Int] = []
    var ends: [Int] = []
    var units: [[Int]?]?
    starts.reserveCapacity(count)
    ends.reserveCapacity(count)

    for i in 0..<count {
        let normStart = seg.starts[i]
        let normEnd = i + 1 < count ? seg.starts[i + 1] : offsets.count
        starts.append(offsets[normStart])
        let rawEnd = offsets[normEnd - 1] + 1
        if whiteSpace == .preWrap,
           seg.texts[i] == "\n",
           rawEnd < sourceUTF16.count,
           sourceUTF16[rawEnd - 1] == 0x0D,
           sourceUTF16[rawEnd] == 0x0A
        {
            ends.append(rawEnd + 1)
        } else {
            ends.append(rawEnd)
        }
        if let segUnits = getSourceUnits(from: normStart, itemStart: 0, offsets: offsets, to: normEnd) {
            if units == nil {
                units = [[Int]?](repeating: nil, count: count)
            }
            units![i] = segUnits
        }
    }

    return (starts: starts, ends: ends, units: units)
}

private func narrowsLine(_ storage: RichInlineStorage) -> Bool {
    let widths = storage.widths
    let segmentFlags = storage.segmentFlags
    let letterSpacing = storage.letterSpacing
    let itemSegments = storage.itemSegments
    for index in 0..<(itemSegments.count - 1) {
        var width: Double = 0
        for i in itemSegments[index]..<itemSegments[index + 1] {
            let spaced = (segmentFlags[i] & RichInlineSegmentFlags.spaced) != 0
            width += widths[i] + (spaced ? letterSpacing : 0)
        }
        if width < 0 {
            return true
        }
    }
    return false
}

private func attachWholeLine(to storage: RichInlineStorage) -> RichInlineStorage {
    var wholeWidth: Double?
    var wholeStart = 0
    var wholeEnd = 0
    var stats = RichInlineStats(lineCount: 0, maxLineWidth: 0)

    let lineCount = walkRichPreparedLinesRaw(
        storage,
        maxWidth: .infinity,
        stats: &stats
    ) { width, startSegmentIndex, _, endSegmentIndex, _ in
        wholeWidth = width
        wholeStart = startSegmentIndex
        wholeEnd = endSegmentIndex
    }

    guard lineCount == 1, let resolvedWholeWidth = wholeWidth else {
        return storage
    }

    return RichInlineStorage(
        breakableFitAdvances: storage.breakableFitAdvances,
        discretionaryHyphenContexts: storage.discretionaryHyphenContexts,
        discretionaryHyphenWidth: storage.discretionaryHyphenWidth,
        fillExtras: storage.fillExtras,
        gapSegments: storage.gapSegments,
        hasItemData: storage.hasItemData,
        hyphenWidths: storage.hyphenWidths,
        insideExtras: storage.insideExtras,
        itemSegments: storage.itemSegments,
        letterSpacing: storage.letterSpacing,
        lineEndTrims: storage.lineEndTrims,
        lineStartExtras: storage.lineStartExtras,
        onlyItem: storage.onlyItem,
        openingEdges: storage.openingEdges,
        plainWidths: storage.plainWidths,
        segmentFlags: storage.segmentFlags,
        segmentItems: storage.segmentItems,
        segments: storage.segments,
        simpleLineWalkFastPath: storage.simpleLineWalkFastPath,
        sourceEnds: storage.sourceEnds,
        sourceStarts: storage.sourceStarts,
        sourceUnits: storage.sourceUnits,
        tabStopAdvance: storage.tabStopAdvance,
        tabStopAdvances: storage.tabStopAdvances,
        wholeEnd: wholeEnd,
        wholeStart: wholeStart,
        wholeWidth: resolvedWholeWidth,
        widths: storage.widths
    )
}
