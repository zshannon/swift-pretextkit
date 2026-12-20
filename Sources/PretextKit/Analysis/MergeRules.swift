import Foundation

// MARK: - Unbroken Boundary & Zero-Width Glue Resolution

/// Resolves non-breaking segment boundaries (`unbrokenBefore`) and downgrades any
/// `.zeroWidthBreak` or `.softHyphen` whose following segment cannot break before it
/// into `.zeroWidthGlue`.
///
/// Mirrors `pretext` 1.0 `segmentAtLineBreaks` post-pass (`src/analysis.ts:397-412`).
func resolveUnbrokenAndZeroWidthGlue(
    breaks: [UInt8],
    kinds: inout [SegmentBreakKind],
    starts: [Int]
) -> (unbrokenBefore: [Bool], hasUnbroken: Bool) {
    let count = kinds.count
    var unbrokenBefore = [Bool](repeating: false, count: count)
    guard count > 1 else {
        return (unbrokenBefore: unbrokenBefore, hasUnbroken: false)
    }

    var hasUnbroken = false
    for j in stride(from: count - 2, through: 0, by: -1) {
        let kind = kinds[j]
        let nextKind = kinds[j + 1]
        if (breaks[starts[j + 1]] & LineBreakFlags.breakOpportunity) != 0 || kind == .hardBreak {
            continue
        }
        if nextKind == .text || nextKind == .zeroWidthGlue || nextKind == .control {
            if kind == .zeroWidthBreak || kind == .softHyphen {
                kinds[j] = .zeroWidthGlue
            }
            unbrokenBefore[j + 1] = true
            hasUnbroken = true
        }
    }

    return (unbrokenBefore: unbrokenBefore, hasUnbroken: hasUnbroken)
}

// MARK: - Rich-Inline Source Offset Alignment & Item Boundaries

/// Maps each UTF-16 code unit index in `normalized` back to its UTF-16 offset in `source`.
///
/// Normalization only removes or collapses ASCII whitespace runs (in `.normal` mode)
/// or turns `\r\n`, `\r`, and `\u{000C}` into `\n` (in `.preWrap` mode), so a single
/// forward greedy walk aligns every unit in O(n) time.
func alignNormalizedToSource(
    normalized: String,
    source: String,
    whiteSpace: WhiteSpaceMode
) -> [Int] {
    let sourceUnits = Array(source.utf16)
    let normalizedUnits = Array(normalized.utf16)
    var offsets = [Int](repeating: 0, count: normalizedUnits.count)

    var i = 0
    for j in 0..<normalizedUnits.count {
        let unit = normalizedUnits[j]
        while i < sourceUnits.count {
            let code = sourceUnits[i]
            if code == unit {
                break
            }
            if isCollapsibleWhitespaceCodeUnit(code) {
                if whiteSpace == .normal && unit == 0x0020 {
                    break
                }
                if whiteSpace == .preWrap && unit == 0x000A && (code == 0x000D || code == 0x000C) {
                    break
                }
            }
            i += 1
        }
        offsets[j] = i
        i += 1
        // CRLF collapsed into a single LF in pre-wrap mode.
        if whiteSpace == .preWrap,
           unit == 0x000A,
           i - 1 < sourceUnits.count,
           sourceUnits[i - 1] == 0x000D,
           i < sourceUnits.count,
           sourceUnits[i] == 0x000A
        {
            i += 1
        }
    }

    return offsets
}

/// Marks `LineBreakFlags.itemStart` at each rich-inline item's normalized start offset,
/// and marks break opportunities on both sides of each atomic item/box (`U+FFFC`).
///
/// Returns the per-UTF-16-unit `sourceOffsets` alignment array for the paragraph.
func markParagraphItemStarts(
    boundaries: ParagraphItemBoundaries,
    breaks: inout [UInt8],
    normalized: String,
    source: String,
    whiteSpace: WhiteSpaceMode
) -> [Int] {
    let offsets = alignNormalizedToSource(
        normalized: normalized,
        source: source,
        whiteSpace: whiteSpace
    )
    let normalizedLength = offsets.count
    var j = 0

    for k in 0..<boundaries.starts.count {
        let itemStart = boundaries.starts[k]
        while j < normalizedLength && offsets[j] < itemStart {
            j += 1
        }
        if j == normalizedLength { break }
        breaks[j] |= LineBreakFlags.itemStart
        if k < boundaries.atomic.count, boundaries.atomic[k], offsets[j] == itemStart {
            breaks[j] |= LineBreakFlags.breakOpportunity
            if j + 1 < breaks.count {
                breaks[j + 1] |= LineBreakFlags.breakOpportunity | LineBreakFlags.itemStart
            }
        }
    }

    return offsets
}

@inline(__always)
private func isCollapsibleWhitespaceCodeUnit(_ code: UInt16) -> Bool {
    code == 0x0020 || code == 0x0009 || code == 0x000A || code == 0x000D || code == 0x000C
}
