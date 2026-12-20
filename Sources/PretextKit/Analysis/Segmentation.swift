import Foundation

// MARK: - Line Break Flags

/// Bitflags produced by the line-break scanner at each UTF-16 offset in a string.
enum LineBreakFlags {
    /// A soft wrap (line-break) opportunity exists immediately before this UTF-16 offset.
    static let breakOpportunity: UInt8 = 1
    /// A forced break occurs immediately after a preceding hard-break separator (`\n`, U+2028, U+2029).
    static let forcedBreak: UInt8 = 4
    /// A break after a soft hyphen that does not require a visible hyphen (e.g. CJK followed by Latin).
    static let softHyphenZeroWidthBreak: UInt8 = 8
    /// A rich-inline paragraph item starts at this UTF-16 offset (forces a segment boundary).
    static let itemStart: UInt8 = 16
}

// MARK: - Direct UAX #14 / WebKit-CoreText Line Break Scanner

private struct ScalarEntry {
    let cls: LineBreakClass
    let scalar: Unicode.Scalar
    let utf16Start: Int
}

/// Computes line-break opportunity flags at every UTF-16 offset `0...text.utf16.count`.
///
/// Uses a fast direct UAX #14 / WebKit-CoreText scalar scan and invokes `CFStringTokenizer`
/// ONLY on contiguous runs of Southeast Asian complex-context scripts (Thai, Lao, Khmer,
/// Myanmar, etc.), avoiding tokenizer overhead on Latin, CJK, emoji, Arabic, and Hebrew text.
func computeLineBreaks(
    _ text: String,
    locale: Locale?,
    whiteSpace: WhiteSpaceMode,
    wordBreak: WordBreakMode
) -> [UInt8] {
    let utf16Length = text.utf16.count
    var breaks = [UInt8](repeating: 0, count: utf16Length + 1)
    guard utf16Length > 0 else { return breaks }

    var entries: [ScalarEntry] = []
    entries.reserveCapacity(text.unicodeScalars.count)

    var sawComplexContext = false
    var utf16Offset = 0
    for scalar in text.unicodeScalars {
        let cls = classifyLineBreak(scalar)
        if cls == .sa {
            sawComplexContext = true
        }
        entries.append(ScalarEntry(cls: cls, scalar: scalar, utf16Start: utf16Offset))
        utf16Offset += scalar.utf16.count
    }

    guard !entries.isEmpty else { return breaks }

    let first = entries[0]
    if entries.count == 1 {
        if first.cls == .bk || first.cls == .lf || first.cls == .cr {
            breaks[utf16Length] |= LineBreakFlags.forcedBreak
        }
        return breaks
    }

    let keepAll = wordBreak == .keepAll
    var baseClass = first.cls
    var baseScalar = first.scalar
    var preQuoteClass = first.cls
    var riRunCount = first.cls == .ri ? 1 : 0
    var lastNonShyBaseClass: LineBreakClass? = first.scalar.value == 0x00AD ? nil : first.cls

    for i in 1..<entries.count {
        let prev = entries[i - 1]
        let curr = entries[i]
        let prevPrev: Unicode.Scalar? = i >= 2 ? entries[i - 2].scalar : nil

        let decision = evaluateBreakBetween(
            baseClass: baseClass,
            baseScalar: baseScalar,
            curr: curr,
            keepAll: keepAll,
            lastNonShyBaseClass: lastNonShyBaseClass,
            preQuoteClass: preQuoteClass,
            prev: prev,
            prevPrev: prevPrev,
            riRunCount: riRunCount
        )
        if decision != 0 {
            breaks[curr.utf16Start] |= decision
        }

        // LB9: combining marks and ZWJ inherit the preceding base character's class.
        if curr.cls != .cm && curr.cls != .zwj {
            if curr.cls != .quPf {
                preQuoteClass = curr.cls
            }
            baseClass = curr.cls
            baseScalar = curr.scalar
            if curr.scalar.value != 0x00AD {
                lastNonShyBaseClass = curr.cls
            }
            riRunCount = curr.cls == .ri ? (riRunCount + 1) : 0
        }
    }

    if let last = entries.last, last.cls == .bk || last.cls == .lf || last.cls == .cr {
        breaks[utf16Length] |= LineBreakFlags.forcedBreak
    }

    if sawComplexContext {
        markDictionaryWordBreaks(in: text, breaks: &breaks, entries: entries, locale: locale)
    }

    return breaks
}

/// Evaluates whether a line-break opportunity exists immediately before `curr`.
@inline(__always)
private func evaluateBreakBetween(
    baseClass: LineBreakClass,
    baseScalar: Unicode.Scalar,
    curr: ScalarEntry,
    keepAll: Bool,
    lastNonShyBaseClass: LineBreakClass?,
    preQuoteClass: LineBreakClass,
    prev: ScalarEntry,
    prevPrev: Unicode.Scalar?,
    riRunCount: Int
) -> UInt8 {
    // LB4 / LB5: Mandatory breaks after BK, LF, CR (not CRLF), and NL (U+0085).
    if prev.cls == .bk || prev.cls == .lf {
        return LineBreakFlags.breakOpportunity | LineBreakFlags.forcedBreak
    }
    if prev.cls == .cr {
        return curr.cls == .lf ? 0 : (LineBreakFlags.breakOpportunity | LineBreakFlags.forcedBreak)
    }
    if prev.cls == .nl {
        return keepAll ? 0 : LineBreakFlags.breakOpportunity
    }

    // LB6: Do not break before hard breaks; for NEL (U+0085), break only after space or ZWSP.
    if curr.cls == .bk || curr.cls == .cr || curr.cls == .lf {
        return 0
    }
    if curr.cls == .nl {
        return (prev.cls == .sp || prev.cls == .zw) ? LineBreakFlags.breakOpportunity : 0
    }

    // LB7: Do not break before spaces or ZWSP.
    if curr.cls == .sp || curr.cls == .zw {
        return 0
    }

    // LB8: Break after ZWSP.
    if prev.cls == .zw {
        return LineBreakFlags.breakOpportunity
    }

    // Space break: break after ordinary spaces and tabs.
    if prev.cls == .sp {
        return LineBreakFlags.breakOpportunity
    }

    // LB8a: Do not break after ZWJ.
    if prev.cls == .zwj {
        return 0
    }

    // LB9: Do not break before combining marks or ZWJ (base is not BK/CR/LF/NL/SP/ZW).
    if curr.cls == .cm || curr.cls == .zwj {
        return 0
    }

    // Soft hyphen (U+00AD): never breaks before; breaks after unless blocked by WJ/closing/nonstarter.
    if curr.scalar.value == 0x00AD {
        return 0
    }
    if prev.scalar.value == 0x00AD {
        switch curr.cls {
        case .cl, .cpNarrow, .ex, .is_, .ns, .sy, .wj:
            return 0
        default:
            if lastNonShyBaseClass == .id && (curr.cls == .al || curr.cls == .nu) {
                return LineBreakFlags.breakOpportunity | LineBreakFlags.softHyphenZeroWidthBreak
            }
            return LineBreakFlags.breakOpportunity
        }
    }

    let prevValue = prev.scalar.value
    let currValue = curr.scalar.value

    // Fast ASCII pair lookup (matches Blink/WebKit kFastLineBreakTable for U+0000..U+007F).
    if prevValue <= 0x7F && currValue <= 0x7F {
        if prevValue < 0x20 || currValue < 0x20 {
            return 0
        }
        if prevValue == 0x2D { // '-'
            if isASCIIDigit(currValue) {
                if let pp = prevPrev, isASCIIAlphaNum(pp.value) {
                    return LineBreakFlags.breakOpportunity
                }
                return 0
            }
            if isASCIIAlpha(currValue) || currValue == 0x28 || currValue == 0x5B || currValue == 0x7B {
                return LineBreakFlags.breakOpportunity
            }
            return 0
        }
        if prevValue == 0x3F { // '?'
            if isASCIIAlphaNum(currValue) || currValue == 0x28 || currValue == 0x5B || currValue == 0x7B {
                return LineBreakFlags.breakOpportunity
            }
            return 0
        }
        return 0
    }

    // Other C1 controls (U+007F..U+009F excluding U+0085 NEL): do not break around them.
    if isOtherC1Control(prevValue) || isOtherC1Control(currValue) {
        return 0
    }

    // CSS word-break: keep-all — keep non-dictionary letters/numbers unbroken across script boundaries.
    if keepAll
        && isLetterOrNumber(baseScalar) && !isComplexContextScalar(baseScalar)
        && isLetterOrNumber(curr.scalar) && !isComplexContextScalar(curr.scalar)
    {
        return 0
    }

    // UAX #14 LB11–LB31 for non-ASCII and mixed-script pairs.
    let lhs = baseClass
    let rhs = curr.cls

    // LB11: Do not break before or after Word Joiner.
    if lhs == .wj || rhs == .wj { return 0 }

    // LB12 / LB12a: Non-breaking glue (NBSP, NNBSP, figure space, etc.).
    if lhs == .gl { return 0 }
    if rhs == .gl && lhs != .sp && lhs != .ba && lhs != .hy { return 0 }

    // LB13: Do not break before closing punctuation, exclamation/interrogation, or numeric separators.
    if rhs == .cl || rhs == .cpNarrow || rhs == .ex || rhs == .is_ || rhs == .sy { return 0 }

    // LB14: Do not break after opening punctuation.
    if lhs == .opNarrow || lhs == .opWide { return 0 }

    // LB17: Do not break within '——'.
    if lhs == .b2 && rhs == .b2 { return 0 }

    // LB19 / LB19a: Ambiguous and East-Asian directional quotation marks.
    if lhs == .qu || rhs == .qu { return 0 }
    if lhs == .quPi { return 0 }
    if rhs == .quPi {
        return lhs.isEastAsianForQuotes ? LineBreakFlags.breakOpportunity : 0
    }
    if rhs == .quPf { return 0 }
    if lhs == .quPf {
        return (preQuoteClass.isEastAsianForQuotes && rhs.isEastAsianForQuotes)
            ? LineBreakFlags.breakOpportunity
            : 0
    }

    // LB21: Do not break before hyphen, break-after, or nonstarters; break after BA/HY.
    if rhs == .ba || rhs == .hy || rhs == .ns { return 0 }
    if lhs == .ba || lhs == .hy { return LineBreakFlags.breakOpportunity }

    // LB22: Do not break before ellipses / inseparable characters.
    if rhs == .in_ { return 0 }

    // LB23 / LB24 / LB25: Letters, numbers, and prefix/postfix currency or percent signs.
    if (lhs == .al || lhs == .sa) && rhs == .nu { return 0 }
    if lhs == .nu && (rhs == .al || rhs == .sa) { return 0 }
    if lhs == .pr && (rhs == .id || rhs == .eb || rhs == .em || rhs == .nu || rhs == .al || rhs == .sa || rhs == .opNarrow) {
        return 0
    }
    if (lhs == .id || lhs == .eb || lhs == .em || lhs == .nu || lhs == .al || lhs == .sa || lhs == .cpNarrow) && rhs == .po {
        return 0
    }
    if lhs == .po && (rhs == .al || rhs == .sa || rhs == .nu) { return 0 }
    if lhs == .nu && rhs == .nu { return 0 }
    if (lhs == .is_ || lhs == .sy) && rhs == .nu { return 0 }

    // LB28: Do not break between alphabetics (and SA adjacent to AL).
    if (lhs == .al || lhs == .sa) && (rhs == .al || rhs == .sa) { return 0 }

    // LB29: Do not break between numeric punctuation and alphabetics.
    if lhs == .is_ && (rhs == .al || rhs == .sa) { return 0 }

    // LB30: Do not break between letters/numbers and narrow opening/closing brackets.
    if (lhs == .al || lhs == .sa || lhs == .nu) && rhs == .opNarrow { return 0 }
    if lhs == .cpNarrow && (rhs == .al || rhs == .sa || rhs == .nu) { return 0 }

    // LB30a: Keep regional indicator pairs (flags) together.
    if lhs == .ri && rhs == .ri {
        return (riRunCount % 2 == 1) ? 0 : LineBreakFlags.breakOpportunity
    }

    // LB30b: Do not break between emoji base and Fitzpatrick skin-tone modifier.
    if lhs == .eb && rhs == .em { return 0 }

    // LB31: Break everywhere else.
    return LineBreakFlags.breakOpportunity
}

// MARK: - Southeast Asian Dictionary Breaking (CFStringTokenizer on SA Runs Only)

/// Invokes `CFStringTokenizer` ONLY on contiguous runs of complex-context dictionary scripts
/// (Thai, Lao, Khmer, Myanmar, etc.) to mark internal word-break opportunities.
private func markDictionaryWordBreaks(
    in text: String,
    breaks: inout [UInt8],
    entries: [ScalarEntry],
    locale: Locale?
) {
    let cfLocale = locale.map { $0 as CFLocale }
    var runStartIndex = -1

    func flushRun(endIndex: Int) {
        guard runStartIndex >= 0 else { return }
        let startIdx = runStartIndex
        runStartIndex = -1
        guard endIndex - startIdx > 1 else { return }

        let runUTF16Start = entries[startIdx].utf16Start
        let lastEntry = entries[endIndex - 1]
        let runUTF16End = lastEntry.utf16Start + lastEntry.scalar.utf16.count
        let runUTF16Length = runUTF16End - runUTF16Start
        guard runUTF16Length > 1 else { return }

        let startStringIdx = String.Index(utf16Offset: runUTF16Start, in: text)
        let endStringIdx = String.Index(utf16Offset: runUTF16End, in: text)
        let substring = String(text[startStringIdx..<endStringIdx])
        let cfSub = substring as CFString
        let subLength = CFStringGetLength(cfSub)

        let tokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault,
            cfSub,
            CFRangeMake(0, subLength),
            kCFStringTokenizerUnitWord,
            cfLocale
        )

        while true {
            let tokenType = CFStringTokenizerAdvanceToNextToken(tokenizer)
            if tokenType == [] { break }
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            guard range.location > 0 else { continue }

            // Preserve Myanmar medial glue U+104F attachment.
            let prevCodeUnit = CFStringGetCharacterAtIndex(cfSub, range.location - 1)
            if prevCodeUnit == 0x104F { continue }

            let utf16Pos = runUTF16Start + range.location
            if utf16Pos < breaks.count {
                breaks[utf16Pos] |= LineBreakFlags.breakOpportunity
            }
        }
    }

    for i in 0..<entries.count {
        let cls = entries[i].cls
        if cls == .sa {
            if runStartIndex < 0 {
                runStartIndex = i
            }
        } else if cls == .cm && runStartIndex >= 0 {
            // Keep combining vowel/tone marks inside the active dictionary run.
            continue
        } else {
            flushRun(endIndex: i)
        }
    }
    flushRun(endIndex: entries.count)
}

// MARK: - Segment Construction From Line Breaks

/// Builds `MergedSegmentation` by slicing `normalized` at line-break opportunities,
/// break-kind transitions, and rich-inline item boundaries.
func segmentAtLineBreaks(
    _ normalized: String,
    breaks: [UInt8],
    whiteSpace: WhiteSpaceMode
) -> MergedSegmentation {
    guard !normalized.isEmpty else {
        return MergedSegmentation(texts: [], isWordLike: [], kinds: [], starts: [])
    }

    var segmentUTF16Starts: [Int] = []
    var segmentStringStarts: [String.Index] = []
    var kinds: [SegmentBreakKind] = []

    let estimatedCount = max(4, normalized.utf8.count / 4)
    segmentUTF16Starts.reserveCapacity(estimatedCount)
    segmentStringStarts.reserveCapacity(estimatedCount)
    kinds.reserveCapacity(estimatedCount)

    var lastKind: SegmentBreakKind?
    var utf16Offset = 0
    var scalarIndex = normalized.unicodeScalars.startIndex

    while scalarIndex < normalized.unicodeScalars.endIndex {
        let scalar = normalized.unicodeScalars[scalarIndex]
        let scalarUTF16Count = scalar.utf16.count
        let nextUTF16Offset = utf16Offset + scalarUTF16Count

        let kind = classifyUnitBreakKind(
            breaks: breaks,
            nextUTF16Offset: nextUTF16Offset,
            normalized: normalized,
            scalar: scalar,
            scalarIndex: scalarIndex,
            whiteSpace: whiteSpace
        )

        let breakFlags = breaks[utf16Offset]
        let startsNewSegment: Bool
        if let prevKind = lastKind,
           (breakFlags & (LineBreakFlags.breakOpportunity | LineBreakFlags.itemStart)) == 0,
           kind == prevKind,
           kind.gathersInSegment
        {
            startsNewSegment = false
        } else {
            startsNewSegment = true
        }

        if startsNewSegment {
            segmentUTF16Starts.append(utf16Offset)
            segmentStringStarts.append(scalarIndex)
            kinds.append(kind)
            lastKind = kind
        }

        utf16Offset = nextUTF16Offset
        scalarIndex = normalized.unicodeScalars.index(after: scalarIndex)
    }

    // Resolve non-breaking segment boundaries (UNBROKEN) and downgrade unbreakable
    // soft hyphens or ZWSPs to `.zeroWidthGlue` (mirrors pretext 1.0 analysis.ts:397-412).
    let (unbrokenBefore, hasUnbroken) = resolveUnbrokenAndZeroWidthGlue(
        breaks: breaks,
        kinds: &kinds,
        starts: segmentUTF16Starts
    )

    let count = segmentStringStarts.count
    var texts: [String] = []
    var wordLikes: [Bool] = []
    texts.reserveCapacity(count)
    wordLikes.reserveCapacity(count)

    for j in 0..<count {
        let startIdx = segmentStringStarts[j]
        let endIdx = (j + 1 < count) ? segmentStringStarts[j + 1] : normalized.endIndex
        texts.append(String(normalized[startIdx..<endIdx]))
        wordLikes.append(kinds[j] == .text)
    }

    return MergedSegmentation(
        texts: texts,
        isWordLike: wordLikes,
        kinds: kinds,
        starts: segmentUTF16Starts,
        unbrokenBefore: unbrokenBefore,
        hasUnbroken: hasUnbroken
    )
}

/// Classifies a single scalar's `SegmentBreakKind` in context of `whiteSpace` and `breaks`.
@inline(__always)
private func classifyUnitBreakKind(
    breaks: [UInt8],
    nextUTF16Offset: Int,
    normalized: String,
    scalar: Unicode.Scalar,
    scalarIndex: String.UnicodeScalarView.Index,
    whiteSpace: WhiteSpaceMode
) -> SegmentBreakKind {
    let v = scalar.value
    if v == 0x2028 || v == 0x2029 {
        return .hardBreak
    }
    if v == 0x00AD {
        if nextUTF16Offset < breaks.count,
           (breaks[nextUTF16Offset] & LineBreakFlags.softHyphenZeroWidthBreak) != 0,
           followsChunkContent(in: normalized, before: scalarIndex)
        {
            return .zeroWidthBreak
        }
        return .softHyphen
    }
    if whiteSpace == .preWrap {
        switch v {
        case 0x0009:
            return .tab
        case 0x000A:
            return .hardBreak
        case 0x0020:
            return .preservedSpace
        default:
            break
        }
    }
    return classifyBreakKind(scalar)
}

/// Returns whether a soft hyphen at `scalarIndex` is preceded by non-soft-hyphen content
/// on the same hard-break chunk.
private func followsChunkContent(
    in normalized: String,
    before scalarIndex: String.UnicodeScalarView.Index
) -> Bool {
    let scalars = normalized.unicodeScalars
    var idx = scalarIndex
    while idx > scalars.startIndex {
        idx = scalars.index(before: idx)
        let v = scalars[idx].value
        if v == 0x00AD { continue }
        return v != 0x000A && v != 0x2028 && v != 0x2029
    }
    return false
}

// MARK: - ASCII Helpers

@inline(__always)
private func isASCIIDigit(_ value: UInt32) -> Bool {
    value >= 0x30 && value <= 0x39
}

@inline(__always)
private func isASCIIAlpha(_ value: UInt32) -> Bool {
    let lower = value | 0x20
    return lower >= 0x61 && lower <= 0x7A
}

@inline(__always)
private func isASCIIAlphaNum(_ value: UInt32) -> Bool {
    isASCIIDigit(value) || isASCIIAlpha(value)
}

@inline(__always)
private func isOtherC1Control(_ value: UInt32) -> Bool {
    value >= 0x7F && value <= 0x9F && value != 0x85
}
