import CoreGraphics
import Foundation
import Testing

@testable import PretextKit

// MARK: - Custom Deterministic Measurers

/// Measurer where the shaped pair `"AV"` is 2pt narrower than `"A"` + `"V"` isolated.
private struct ShapedPairMeasurer: TextWidthMeasuring, Sendable {
    let base: DeterministicMeasurer
    let counter: MeasurementCounter?

    init(counter: MeasurementCounter? = nil, fontSize: Double = 16) {
        self.base = DeterministicMeasurer(fontSize: fontSize)
        self.counter = counter
    }

    func measureWidth(_ text: String) -> Float {
        counter?.record(text)
        let raw = Double(base.measureWidth(text))
        let pairCount = text.components(separatedBy: "AV").count - 1
        return Float(raw - 2.0 * Double(pairCount))
    }

    func measureHyphenWidth() -> Float {
        measureWidth("-")
    }

    func measureSpaceWidth() -> Float {
        measureWidth(" ")
    }

    func measureGraphemeWidths(_ text: String) -> ContiguousArray<Float> {
        let graphemes = getSegmentGraphemes(text)
        var widths = ContiguousArray<Float>()
        widths.reserveCapacity(graphemes.count)
        for grapheme in graphemes {
            widths.append(measureWidth(grapheme))
        }
        return widths
    }
}

/// Measurer where every string measures 0pt (invisible/zero-width glyphs).
private struct ZeroWidthMeasurer: TextWidthMeasuring, Sendable {
    let counter: MeasurementCounter?

    init(counter: MeasurementCounter? = nil) {
        self.counter = counter
    }

    func measureWidth(_ text: String) -> Float {
        counter?.record(text)
        return 0
    }

    func measureHyphenWidth() -> Float {
        measureWidth("-")
    }

    func measureSpaceWidth() -> Float {
        measureWidth(" ")
    }

    func measureGraphemeWidths(_ text: String) -> ContiguousArray<Float> {
        let graphemes = getSegmentGraphemes(text)
        var widths = ContiguousArray<Float>()
        widths.reserveCapacity(graphemes.count)
        for grapheme in graphemes {
            widths.append(measureWidth(grapheme))
        }
        return widths
    }
}

/// Measurer where each scalar measures a tiny fixed sub-1pt width (default 0.25pt).
private struct TinyUnitMeasurer: TextWidthMeasuring, Sendable {
    let scalarWidth: Float

    init(scalarWidth: Float = 0.25) {
        self.scalarWidth = scalarWidth
    }

    func measureWidth(_ text: String) -> Float {
        Float(text.unicodeScalars.count) * scalarWidth
    }

    func measureHyphenWidth() -> Float {
        scalarWidth
    }

    func measureSpaceWidth() -> Float {
        scalarWidth
    }

    func measureGraphemeWidths(_ text: String) -> ContiguousArray<Float> {
        let graphemes = getSegmentGraphemes(text)
        var widths = ContiguousArray<Float>()
        widths.reserveCapacity(graphemes.count)
        for grapheme in graphemes {
            widths.append(measureWidth(grapheme))
        }
        return widths
    }
}

// MARK: - Layout Invariants Suite

@Suite("Layout invariants", .serialized)
struct LayoutInvariantsTests {
    private let font: FontDescriptor = makeTestFont(size: 16, name: "Helvetica")
    private let lineHeight: CGFloat = 20
    private let measurer = DeterministicMeasurer(fontSize: 16)

    // MARK: - Helpers

    private func makePrepared(
        _ text: String,
        counter: MeasurementCounter? = nil,
        options: PrepareOptions = PrepareOptions()
    ) -> PreparedText {
        prepare(text, font: font, options: options) { descriptor in
            DeterministicMeasurer(font: descriptor, counter: counter)
        }
    }

    private func makePreparedWithSegments(
        _ text: String,
        counter: MeasurementCounter? = nil,
        options: PrepareOptions = PrepareOptions()
    ) -> PreparedTextWithSegments {
        prepareWithSegments(text, font: font, options: options) { descriptor in
            DeterministicMeasurer(font: descriptor, counter: counter)
        }
    }

    private func widthOf(_ text: String) -> CGFloat {
        CGFloat(measurer.measureWidth(text))
    }

    private func expectClose(
        _ actual: CGFloat,
        _ expected: CGFloat,
        sourceLocation: SourceLocation = #_sourceLocation,
        tolerance: CGFloat = 1e-3
    ) {
        #expect(
            abs(actual - expected) <= tolerance,
            "Expected \(actual) to be within \(tolerance) of \(expected)",
            sourceLocation: sourceLocation
        )
    }

    private func expectLinesEqual(
        _ actual: [LayoutLine],
        _ expected: [LayoutLine],
        sourceLocation: SourceLocation = #_sourceLocation,
        tolerance: CGFloat = 1e-3
    ) {
        #expect(actual.count == expected.count, sourceLocation: sourceLocation)
        for (lhs, rhs) in zip(actual, expected) {
            #expect(lhs.text == rhs.text, sourceLocation: sourceLocation)
            expectClose(lhs.width, rhs.width, sourceLocation: sourceLocation, tolerance: tolerance)
            #expect(lhs.start == rhs.start, sourceLocation: sourceLocation)
            #expect(lhs.end == rhs.end, sourceLocation: sourceLocation)
        }
    }

    private func expectRangesEqual(
        _ actual: [LayoutLineRange],
        _ expected: [LayoutLineRange],
        sourceLocation: SourceLocation = #_sourceLocation,
        tolerance: CGFloat = 1e-3
    ) {
        #expect(actual.count == expected.count, sourceLocation: sourceLocation)
        for (lhs, rhs) in zip(actual, expected) {
            expectClose(lhs.width, rhs.width, sourceLocation: sourceLocation, tolerance: tolerance)
            #expect(lhs.start == rhs.start, sourceLocation: sourceLocation)
            #expect(lhs.end == rhs.end, sourceLocation: sourceLocation)
        }
    }

    private func collectStreamedRanges(
        _ prepared: PreparedText,
        limit: Int,
        maxWidth: CGFloat,
        start: LayoutCursor = .start
    ) -> [LayoutLineRange] {
        var ranges: [LayoutLineRange] = []
        var cursor = start
        while let range = layoutNextLineRange(prepared, maxWidth: maxWidth, start: cursor) {
            ranges.append(range)
            if ranges.count > limit {
                Issue.record("layoutNextLineRange exceeded \(limit) lines")
                break
            }
            cursor = range.end
        }
        return ranges
    }

    private func collectStreamedRanges(
        _ prepared: PreparedTextWithSegments,
        limit: Int,
        maxWidth: CGFloat,
        start: LayoutCursor = .start
    ) -> [LayoutLineRange] {
        var ranges: [LayoutLineRange] = []
        var cursor = start
        while let range = layoutNextLineRange(prepared, maxWidth: maxWidth, start: cursor) {
            ranges.append(range)
            if ranges.count > limit {
                Issue.record("layoutNextLineRange exceeded \(limit) lines")
                break
            }
            cursor = range.end
        }
        return ranges
    }

    private func collectLegacyStreamedLines(
        _ prepared: PreparedTextWithSegments,
        limit: Int,
        maxWidth: CGFloat,
        start: LayoutCursor = .start
    ) -> [LayoutLine] {
        var lines: [LayoutLine] = []
        var cursor = start
        while let line = layoutNextLine(prepared, start: cursor, maxWidth: maxWidth) {
            lines.append(line)
            if lines.count > limit {
                Issue.record("legacy layoutNextLine exceeded \(limit) lines")
                break
            }
            cursor = line.end
        }
        return lines
    }

    // MARK: - 1. measureNaturalWidth

    @Test("measureNaturalWidth handles empty, whitespace-only, and single-line text on both handle types")
    func measureNaturalWidthEmptyAndSingleLine() {
        for mode in [WhiteSpaceMode.normal, WhiteSpaceMode.preWrap] {
            let options = PrepareOptions(whiteSpace: mode)
            let compactEmpty = makePrepared("", options: options)
            let richEmpty = makePreparedWithSegments("", options: options)
            #expect(measureNaturalWidth(compactEmpty) == 0)
            #expect(measureNaturalWidth(richEmpty) == 0)
        }

        let blankCompact = makePrepared("   ")
        let blankRich = makePreparedWithSegments("   ")
        #expect(measureNaturalWidth(blankCompact) == 0)
        #expect(measureNaturalWidth(blankRich) == 0)

        let text = "Hello world"
        let compact = makePrepared(text)
        let rich = makePreparedWithSegments(text)
        let expected = widthOf(text)
        expectClose(measureNaturalWidth(compact), expected)
        expectClose(measureNaturalWidth(rich), expected)
    }

    @Test("measureNaturalWidth returns the widest forced line in pre-wrap mode")
    func measureNaturalWidthMultiLinePreWrap() {
        let options = PrepareOptions(whiteSpace: .preWrap)
        let compact = makePrepared("wide line\nfit\nmid", options: options)
        let rich = makePreparedWithSegments("wide line\nfit\nmid", options: options)
        let expected = widthOf("wide line")

        expectClose(measureNaturalWidth(compact), expected)
        expectClose(measureNaturalWidth(rich), expected)
    }

    @Test("measureNaturalWidth counts trailing spaces before newlines and tabs as max-content in pre-wrap")
    func measureNaturalWidthPreWrapTrailingSpacesAndTabs() {
        let options = PrepareOptions(whiteSpace: .preWrap)
        let trailingSpacesCompact = makePrepared("foo   \nbar", options: options)
        let trailingSpacesRich = makePreparedWithSegments("foo   \nbar", options: options)
        let expectedWithSpaces = widthOf("foo   ")

        expectClose(measureNaturalWidth(trailingSpacesCompact), expectedWithSpaces)
        expectClose(measureNaturalWidth(trailingSpacesRich), expectedWithSpaces)

        let tabsCompact = makePrepared("foo\t\t", options: options)
        let tabsRich = makePreparedWithSegments("foo\t\t", options: options)
        let expectedTabs = widthOf(" ") * 16

        expectClose(measureNaturalWidth(tabsCompact), expectedTabs)
        expectClose(measureNaturalWidth(tabsRich), expectedTabs)
    }

    @Test("measureNaturalWidth treats soft hyphens as invisible and includes letterSpacing")
    func measureNaturalWidthSoftHyphenAndLetterSpacing() {
        let softCompact = makePrepared("trans\u{00AD}atlantic")
        let softRich = makePreparedWithSegments("trans\u{00AD}atlantic")
        let plainWidth = widthOf("transatlantic")

        expectClose(measureNaturalWidth(softCompact), plainWidth)
        expectClose(measureNaturalWidth(softRich), plainWidth)

        let terminalCompact = makePrepared("abc\u{00AD}")
        let terminalRich = makePreparedWithSegments("abc\u{00AD}")
        expectClose(measureNaturalWidth(terminalCompact), widthOf("abc"))
        expectClose(measureNaturalWidth(terminalRich), widthOf("abc"))

        let spacing: CGFloat = 4
        let spacedOptions = PrepareOptions(letterSpacing: spacing)
        let pairCompact = makePrepared("AB", options: spacedOptions)
        let pairRich = makePreparedWithSegments("AB", options: spacedOptions)
        expectClose(measureNaturalWidth(pairCompact), widthOf("AB") + spacing * 2)
        expectClose(measureNaturalWidth(pairRich), widthOf("AB") + spacing * 2)

        let segmentedCompact = makePrepared("A B", options: spacedOptions)
        let segmentedRich = makePreparedWithSegments("A B", options: spacedOptions)
        expectClose(measureNaturalWidth(segmentedCompact), widthOf("A B") + spacing * 3)
        expectClose(measureNaturalWidth(segmentedRich), widthOf("A B") + spacing * 3)
    }

    // MARK: - 2. measureLineStats, walkLineRanges, layoutNextLine, layoutNextLineRange

    @Test("measureLineStats matches layout lineCount and layoutWithLines max width on both handle types")
    func measureLineStatsMatchesLayoutAndLayoutWithLines() {
        let cases: [(String, PrepareOptions)] = [
            ("", PrepareOptions()),
            ("The quick brown fox jumps over the lazy dog.", PrepareOptions()),
            ("wide line\nfoo   bar\nmid", PrepareOptions(whiteSpace: .preWrap)),
            ("foo trans\u{00AD}atlantic labels", PrepareOptions()),
            ("spaced text example", PrepareOptions(letterSpacing: 2)),
        ]
        let widths: [CGFloat] = [0, 30, 60, 120, 500]

        for (text, options) in cases {
            let compact = makePrepared(text, options: options)
            let rich = makePreparedWithSegments(text, options: options)
            for maxWidth in widths {
                let compactLayout = layout(compact, maxWidth: maxWidth, lineHeight: lineHeight)
                let richLines = layoutWithLines(rich, maxWidth: maxWidth, lineHeight: lineHeight)
                let compactStats = measureLineStats(compact, maxWidth: maxWidth)
                let richStats = measureLineStats(rich, maxWidth: maxWidth)
                let expectedMaxWidth = richLines.lines.map(\.width).max() ?? 0

                #expect(compactStats.lineCount == compactLayout.lineCount)
                #expect(compactStats.lineCount == richLines.lineCount)
                #expect(richStats.lineCount == compactStats.lineCount)
                expectClose(compactStats.maxLineWidth, expectedMaxWidth)
                expectClose(richStats.maxLineWidth, expectedMaxWidth)
            }
        }
    }

    @Test("walkLineRanges on plain PreparedText matches PreparedTextWithSegments overload")
    func walkLineRangesOnPreparedTextMatchesPreparedTextWithSegments() {
        let text = "a\tbb trans\u{00AD}atlantic 中文字 Superlongword"
        for mode in [WhiteSpaceMode.normal, WhiteSpaceMode.preWrap] {
            let options = PrepareOptions(whiteSpace: mode)
            let compact = makePrepared(text, options: options)
            let rich = makePreparedWithSegments(text, options: options)

            for maxWidth: CGFloat in [0, 30, 60, 120, 500] {
                var compactRanges: [LayoutLineRange] = []
                let compactCount = walkLineRanges(compact, maxWidth: maxWidth) {
                    compactRanges.append($0)
                }

                var richRanges: [LayoutLineRange] = []
                let richCount = walkLineRanges(rich, maxWidth: maxWidth) {
                    richRanges.append($0)
                }

                #expect(compactCount == richCount)
                expectRangesEqual(compactRanges, richRanges)
            }
        }
    }

    @Test("layoutNextLine new 1.0 argument order matches layoutWithLines and legacy overload")
    func layoutNextLineNewOrderMatchesLayoutWithLinesAndLegacy() {
        let text = "a\tbb trans\u{00AD}atlantic 中文字 Superlongword of  spaces"
        for mode in [WhiteSpaceMode.normal, WhiteSpaceMode.preWrap] {
            let options = PrepareOptions(whiteSpace: mode)
            let prepared = makePreparedWithSegments(text, options: options)
            let limit = text.utf16.count + 2

            for maxWidth: CGFloat in [0, 30, 60, 137.5, .infinity] {
                let batched = layoutWithLines(prepared, maxWidth: maxWidth, lineHeight: lineHeight)

                let firstDefault = layoutNextLine(prepared, maxWidth: maxWidth)
                let firstExplicit = layoutNextLine(prepared, maxWidth: maxWidth, start: .start)
                if let firstDefault, let firstExplicit {
                    expectLinesEqual([firstDefault], [firstExplicit])
                } else {
                    #expect(firstDefault == nil && firstExplicit == nil)
                }

                let streamedNew = collectStreamedLines(prepared, maxWidth: maxWidth)
                let streamedLegacy = collectLegacyStreamedLines(
                    prepared,
                    limit: limit,
                    maxWidth: maxWidth
                )

                expectLinesEqual(streamedNew, batched.lines)
                expectLinesEqual(streamedLegacy, batched.lines)
            }
        }
    }

    @Test("layoutNextLineRange on both handle types matches walkLineRanges and materializes cleanly")
    func layoutNextLineRangeMatchesBothHandlesAndMaterializes() {
        let text = "a\tbb trans\u{00AD}atlantic 中文字 Superlongword"
        for mode in [WhiteSpaceMode.normal, WhiteSpaceMode.preWrap] {
            let options = PrepareOptions(whiteSpace: mode)
            let compact = makePrepared(text, options: options)
            let rich = makePreparedWithSegments(text, options: options)
            let limit = text.utf16.count + 2

            for maxWidth: CGFloat in [0, 30, 60, 137.5, .infinity] {
                let compactDefault = layoutNextLineRange(compact, maxWidth: maxWidth)
                let compactExplicit = layoutNextLineRange(compact, maxWidth: maxWidth, start: .start)
                let richDefault = layoutNextLineRange(rich, maxWidth: maxWidth)
                let richExplicit = layoutNextLineRange(rich, maxWidth: maxWidth, start: .start)

                if let compactDefault, let compactExplicit, let richDefault, let richExplicit {
                    expectRangesEqual([compactDefault], [compactExplicit])
                    expectRangesEqual([richDefault], [richExplicit])
                    expectRangesEqual([compactDefault], [richDefault])
                } else {
                    #expect(
                        compactDefault == nil && compactExplicit == nil
                            && richDefault == nil && richExplicit == nil
                    )
                }

                var walked: [LayoutLineRange] = []
                walkLineRanges(compact, maxWidth: maxWidth) { walked.append($0) }

                let compactStreamed = collectStreamedRanges(compact, limit: limit, maxWidth: maxWidth)
                let richStreamed = collectStreamedRanges(rich, limit: limit, maxWidth: maxWidth)

                expectRangesEqual(compactStreamed, walked)
                expectRangesEqual(richStreamed, walked)

                let materialized = richStreamed.map { materializeLineRange(rich, line: $0) }
                let batched = layoutWithLines(rich, maxWidth: maxWidth, lineHeight: lineHeight)
                expectLinesEqual(materialized, batched.lines)
            }
        }
    }

    // MARK: - 3. materializeLineRange

    @Test("materializeLineRange slices mid-segment single-segment ranges without returning empty")
    func materializeLineRangeSingleSegmentMidSegmentSlice() {
        let prepared = makePreparedWithSegments("Superlongword")

        let middleRange = LayoutLineRange(
            width: widthOf("per"),
            start: LayoutCursor(segmentIndex: 0, graphemeIndex: 2),
            end: LayoutCursor(segmentIndex: 0, graphemeIndex: 5)
        )
        let middleLine = materializeLineRange(prepared, line: middleRange)
        #expect(middleLine.text == "per")
        #expect(middleLine.start == middleRange.start)
        #expect(middleLine.end == middleRange.end)
        expectClose(middleLine.width, widthOf("per"))

        let prefixRange = LayoutLineRange(
            width: widthOf("Supe"),
            start: LayoutCursor(segmentIndex: 0, graphemeIndex: 0),
            end: LayoutCursor(segmentIndex: 0, graphemeIndex: 4)
        )
        #expect(materializeLineRange(prepared, line: prefixRange).text == "Supe")

        let suffixRange = LayoutLineRange(
            width: widthOf("word"),
            start: LayoutCursor(segmentIndex: 0, graphemeIndex: 9),
            end: LayoutCursor(segmentIndex: 0, graphemeIndex: 13)
        )
        #expect(materializeLineRange(prepared, line: suffixRange).text == "word")

        let emptySlice = LayoutLineRange(
            width: 0,
            start: LayoutCursor(segmentIndex: 0, graphemeIndex: 3),
            end: LayoutCursor(segmentIndex: 0, graphemeIndex: 3)
        )
        #expect(materializeLineRange(prepared, line: emptySlice).text == "")

        // Multi-codepoint grapheme clusters stay intact when sliced mid-segment.
        // Word joiners keep the clusters inside one segment under 1.0 UAX #14 rules.
        let emojiPrepared = makePreparedWithSegments("a\u{2060}\u{1F469}\u{200D}\u{1F4BB}\u{2060}b")
        #expect(emojiPrepared.segments.count == 1)
        let emojiRange = LayoutLineRange(
            width: 0,
            start: LayoutCursor(segmentIndex: 0, graphemeIndex: 2),
            end: LayoutCursor(segmentIndex: 0, graphemeIndex: 3)
        )
        #expect(materializeLineRange(emojiPrepared, line: emojiRange).text == "\u{1F469}\u{200D}\u{1F4BB}")

        // Bare ZWJ emoji surrounded by ASCII round-trips cleanly through walk + materialize.
        let bareEmojiText = "a\u{1F469}\u{200D}\u{1F4BB}b"
        let bareEmojiPrepared = makePreparedWithSegments(bareEmojiText)
        for maxWidth: CGFloat in [1, 200] {
            var bareEmojiRanges: [LayoutLineRange] = []
            walkLineRanges(bareEmojiPrepared, maxWidth: maxWidth) { bareEmojiRanges.append($0) }
            let bareEmojiLines = bareEmojiRanges.map { materializeLineRange(bareEmojiPrepared, line: $0) }
            #expect(bareEmojiLines.map(\.text).joined() == bareEmojiText)
            if maxWidth == 1 {
                #expect(bareEmojiLines.map(\.text) == ["a", "\u{1F469}\u{200D}\u{1F4BB}", "b"])
            }
        }

        let combiningPrepared = makePreparedWithSegments("cafe\u{0301}x")
        #expect(combiningPrepared.segments.count == 1)
        let combiningRange = LayoutLineRange(
            width: 0,
            start: LayoutCursor(segmentIndex: 0, graphemeIndex: 3),
            end: LayoutCursor(segmentIndex: 0, graphemeIndex: 4)
        )
        #expect(materializeLineRange(combiningPrepared, line: combiningRange).text == "e\u{0301}")

        // Walking an emergency-wrapped word produces single-segment ranges that materialize cleanly.
        var walkedRanges: [LayoutLineRange] = []
        walkLineRanges(prepared, maxWidth: widthOf("Sup") + 0.1) { walkedRanges.append($0) }
        #expect(walkedRanges.count > 1)
        let materialized = walkedRanges.map { materializeLineRange(prepared, line: $0) }
        #expect(materialized.map(\.text).joined() == "Superlongword")
        #expect(materialized.allSatisfy { !$0.text.isEmpty })
        let batched = layoutWithLines(prepared, maxWidth: widthOf("Sup") + 0.1, lineHeight: lineHeight)
        expectLinesEqual(materialized, batched.lines)
    }

    @Test("materializeLineRange clamps stale and out-of-range cursors cleanly without crashing")
    func materializeLineRangeOutOfRangeAndStaleCursorClamping() {
        let before = makePreparedWithSegments("alpha beta gamma")
        let after = makePreparedWithSegments("alpha")

        for maxWidth in [widthOf("alpha beta"), CGFloat(1)] {
            var texts: [String] = []
            walkLineRanges(before, maxWidth: maxWidth) { range in
                texts.append(materializeLineRange(after, line: range).text)
            }
            let expected = maxWidth == 1
                ? "a|l|p|h|a" + String(repeating: "|", count: 9)
                : "alpha|"
            #expect(texts.joined(separator: "|") == expected)
        }

        let twoWords = makePreparedWithSegments("alpha beta")
        for endSegment in [twoWords.segments.count + 10, 999, Int.max] {
            for endGrapheme in [0, 2] {
                let range = LayoutLineRange(
                    width: 0,
                    start: .start,
                    end: LayoutCursor(segmentIndex: endSegment, graphemeIndex: endGrapheme)
                )
                #expect(materializeLineRange(twoWords, line: range).text == "alpha beta")
            }
        }

        for startSegment in [twoWords.segments.count, 999, Int.max] {
            let pastStart = LayoutLineRange(
                width: 0,
                start: LayoutCursor(segmentIndex: startSegment, graphemeIndex: 0),
                end: LayoutCursor(segmentIndex: Int.max, graphemeIndex: 0)
            )
            #expect(materializeLineRange(twoWords, line: pastStart).text == "")
        }
    }

    // MARK: - 4. letterSpacing Invariants

    @Test("letterSpacing preserves terminal line-end gaps")
    func letterSpacingPreservesTerminalLineEndGaps() {
        let spacing: CGFloat = 4
        let options = PrepareOptions(letterSpacing: spacing)

        let single = layoutWithLines(
            makePreparedWithSegments("A", options: options),
            maxWidth: 200,
            lineHeight: lineHeight
        )
        #expect(single.lines.count == 1)
        expectClose(single.lines[0].width, widthOf("A") + spacing)

        let pair = layoutWithLines(
            makePreparedWithSegments("AB", options: options),
            maxWidth: 200,
            lineHeight: lineHeight
        )
        #expect(pair.lines.count == 1)
        expectClose(pair.lines[0].width, widthOf("AB") + spacing * 2)

        let segmented = layoutWithLines(
            makePreparedWithSegments("A B", options: options),
            maxWidth: 200,
            lineHeight: lineHeight
        )
        #expect(segmented.lines.count == 1)
        expectClose(segmented.lines[0].width, widthOf("A B") + spacing * 3)
    }

    @Test("letterSpacing zero preserves prepared widths")
    func letterSpacingZeroPreservesPreparedWidths() {
        let base = makePreparedWithSegments("Hello World")
        let zero = makePreparedWithSegments("Hello World", options: PrepareOptions(letterSpacing: 0))

        #expect(zero.widths == base.widths)
        #expect(zero.core.breakableWidths == base.core.breakableWidths)
    }

    @Test("non-finite letterSpacing fails validation with PretextError.nonFiniteLetterSpacing")
    func nonFiniteLetterSpacingThrowsValidationError() {
        for invalid in [CGFloat.nan, CGFloat.infinity, -CGFloat.infinity] {
            let options = PrepareOptions(letterSpacing: invalid)
            #expect(throws: PretextError.nonFiniteLetterSpacing) {
                try options.validate()
            }
        }

        for valid: CGFloat in [-2, 0, 4] {
            #expect(throws: Never.self) {
                try PrepareOptions(letterSpacing: valid).validate()
            }
        }
    }

    @Test("letterSpacing trims the gap before hanging collapsible spaces")
    func letterSpacingTrimsGapBeforeHangingCollapsibleSpaces() {
        let spacing: CGFloat = 6
        let lineAWidth = widthOf("A")
        let wrapped = layoutWithLines(
            makePreparedWithSegments("A B", options: PrepareOptions(letterSpacing: spacing)),
            maxWidth: lineAWidth + 0.1,
            lineHeight: lineHeight
        )

        #expect(wrapped.lines.map(\.text) == ["A ", "B"])
        expectClose(wrapped.lines[0].width, lineAWidth + spacing)
    }

    @Test("letterSpacing restarts at grapheme line breaks inside a word")
    func letterSpacingRestartsAtGraphemeBreaksInsideWord() {
        let spacing: CGFloat = 5
        let options = PrepareOptions(letterSpacing: spacing)
        let prepared = makePreparedWithSegments("abcd", options: options)
        let compact = makePrepared("abcd", options: options)
        let twoGraphemesWidth = widthOf("ab") + spacing * 2
        let wrapped = layoutWithLines(
            prepared,
            maxWidth: twoGraphemesWidth + 0.1,
            lineHeight: lineHeight
        )

        #expect(wrapped.lines.map(\.text) == ["ab", "cd"])
        expectClose(wrapped.lines[0].width, twoGraphemesWidth)
        expectClose(wrapped.lines[1].width, twoGraphemesWidth)
        #expect(
            layout(compact, maxWidth: twoGraphemesWidth + 0.1, lineHeight: lineHeight).lineCount
                == wrapped.lineCount
        )
    }

    @Test("letterSpacing uses the trailing fit gap when wrapping inside a word")
    func letterSpacingUsesTrailingFitGapWhenWrappingInsideWord() {
        let spacing: CGFloat = 5
        let text = "abcd"
        let prepared = makePreparedWithSegments(text, options: PrepareOptions(letterSpacing: spacing))
        let allPaintWidth = widthOf(text) + spacing * CGFloat(getSegmentGraphemes(text).count - 1)
        let wrapped = layoutWithLines(
            prepared,
            maxWidth: allPaintWidth + spacing / 2,
            lineHeight: lineHeight
        )

        #expect(wrapped.lines.map(\.text) == ["abc", "d"])
        expectClose(wrapped.lines[0].width, widthOf("abc") + spacing * 3)
    }

    @Test("letterSpacing preserves terminal spacing after a visible soft hyphen")
    func letterSpacingPreservesTerminalSpacingAfterVisibleSoftHyphen() {
        let spacing: CGFloat = 5
        let prepared = makePreparedWithSegments(
            "trans\u{00AD}atlantic",
            options: PrepareOptions(letterSpacing: spacing)
        )
        let softHyphenLineWidth = CGFloat(prepared.widths[0] + prepared.core.discretionaryHyphenWidth)
        let wrapped = layoutWithLines(
            prepared,
            maxWidth: softHyphenLineWidth - spacing / 2,
            lineHeight: lineHeight
        )

        #expect(wrapped.lines.count >= 2)
        #expect(wrapped.lines[0].text == "trans-")
        expectClose(wrapped.lines[0].width, softHyphenLineWidth)
        #expect(!wrapped.lines[1].text.hasPrefix("-"))
    }

    @Test("letterSpacing trailing fit gap respects combining graphemes")
    func letterSpacingTrailingFitGapRespectsCombiningGraphemes() {
        let spacing: CGFloat = 5
        let text = "Cafe\u{0301} naive"
        let prepared = makePreparedWithSegments(text, options: PrepareOptions(letterSpacing: spacing))
        let prefix = "Cafe\u{0301}"
        let prefixPaintWidth = widthOf(prefix) + spacing * CGFloat(getSegmentGraphemes(prefix).count - 1)
        let wrapped = layoutWithLines(
            prepared,
            maxWidth: prefixPaintWidth + spacing / 2,
            lineHeight: lineHeight
        )

        #expect(wrapped.lines.first?.text == "Caf")
    }

    @Test("letterSpacing trailing fit gap applies to mixed-direction text")
    func letterSpacingTrailingFitGapAppliesToMixedDirectionText() {
        let spacing: CGFloat = 5
        let text = "abc \u{05D0}\u{05D1}\u{05D2} def"
        let prepared = makePreparedWithSegments(text, options: PrepareOptions(letterSpacing: spacing))
        let prefixPaintWidth = widthOf("abc") + spacing * 2
        let wrapped = layoutWithLines(
            prepared,
            maxWidth: prefixPaintWidth + spacing / 2,
            lineHeight: lineHeight
        )

        #expect(wrapped.lines.first?.text == "ab")
    }

    @Test("negative letterSpacing tightens inter-grapheme gaps")
    func negativeLetterSpacingTightensInterGraphemeGaps() {
        let spacing: CGFloat = -1.5
        let lines = layoutWithLines(
            makePreparedWithSegments("AB", options: PrepareOptions(letterSpacing: spacing)),
            maxWidth: 200,
            lineHeight: lineHeight
        ).lines

        #expect(lines.count == 1)
        expectClose(lines[0].width, widthOf("AB") + spacing * 2)
    }

    @Test("letterSpacing applies across CJK segment boundaries")
    func letterSpacingAppliesAcrossCJKSegmentBoundaries() {
        let spacing: CGFloat = 3
        let lines = layoutWithLines(
            makePreparedWithSegments("春天", options: PrepareOptions(letterSpacing: spacing)),
            maxWidth: 200,
            lineHeight: lineHeight
        ).lines

        #expect(lines.count == 1)
        expectClose(lines[0].width, widthOf("春天") + spacing * 2)
    }

    @Test("letterSpacing applies through digits and punctuation")
    func letterSpacingAppliesThroughDigitsAndPunctuation() {
        let spacing: CGFloat = 2
        let text = "24×7, 7:00-9:00?"
        let lines = layoutWithLines(
            makePreparedWithSegments(text, options: PrepareOptions(letterSpacing: spacing)),
            maxWidth: 300,
            lineHeight: lineHeight
        ).lines
        let gapCount = CGFloat(getSegmentGraphemes(text).count)

        #expect(lines.count == 1)
        expectClose(lines[0].width, widthOf(text) + spacing * gapCount)
    }

    @Test("letterSpacing applies across emoji graphemes")
    func letterSpacingAppliesAcrossEmojiGraphemes() {
        let spacing: CGFloat = 2
        let lines = layoutWithLines(
            makePreparedWithSegments("A😀B", options: PrepareOptions(letterSpacing: spacing)),
            maxWidth: 200,
            lineHeight: lineHeight
        ).lines

        #expect(lines.count == 1)
        expectClose(lines[0].width, widthOf("A😀B") + spacing * 3)
    }

    @Test("letterSpacing stays line-local across hard breaks")
    func letterSpacingStaysLineLocalAcrossHardBreaks() {
        let spacing: CGFloat = 4
        let lines = layoutWithLines(
            makePreparedWithSegments(
                "A\nB",
                options: PrepareOptions(whiteSpace: .preWrap, letterSpacing: spacing)
            ),
            maxWidth: 200,
            lineHeight: lineHeight
        ).lines

        #expect(lines.map(\.text) == ["A", "B"])
        expectClose(lines[0].width, widthOf("A") + spacing)
        expectClose(lines[1].width, widthOf("B") + spacing)
    }

    @Test("reported line widths are clamped to at least zero under strongly negative letterSpacing")
    func lineWidthClampedNonNegativeUnderStronglyNegativeLetterSpacing() {
        let options = PrepareOptions(letterSpacing: -20)
        for text in ["abcd", "Hello world"] {
            let compact = makePrepared(text, options: options)
            let rich = makePreparedWithSegments(text, options: options)

            #expect(measureNaturalWidth(compact) >= 0)
            #expect(measureNaturalWidth(rich) >= 0)

            for maxWidth: CGFloat in [0, 50, 200] {
                let batched = layoutWithLines(rich, maxWidth: maxWidth, lineHeight: lineHeight)
                let statsCompact = measureLineStats(compact, maxWidth: maxWidth)
                let statsRich = measureLineStats(rich, maxWidth: maxWidth)

                #expect(statsCompact.maxLineWidth >= 0)
                #expect(statsRich.maxLineWidth >= 0)
                #expect(batched.lines.allSatisfy { $0.width >= 0 })

                var walkedWidths: [CGFloat] = []
                walkLineRanges(compact, maxWidth: maxWidth) { walkedWidths.append($0.width) }
                #expect(walkedWidths.allSatisfy { $0 >= 0 })

                let streamed = collectStreamedLines(rich, maxWidth: maxWidth)
                #expect(streamed.allSatisfy { $0.width >= 0 })

                let streamedRanges = collectStreamedRanges(
                    compact,
                    limit: text.utf16.count + 2,
                    maxWidth: maxWidth
                )
                #expect(streamedRanges.allSatisfy { $0.width >= 0 })
            }
        }

        // For "abcd" with -20pt letterSpacing (9.6 - 20 = -10.4pt per char), clamped width is exactly 0.
        let negativeWord = makePreparedWithSegments("abcd", options: options)
        let lines = layoutWithLines(negativeWord, maxWidth: 200, lineHeight: lineHeight).lines
        #expect(lines.count == 1)
        #expect(lines[0].width == 0)
        #expect(measureNaturalWidth(negativeWord) == 0)
        #expect(measureLineStats(negativeWord, maxWidth: 200).maxLineWidth == 0)
    }

    // MARK: - 5. Wrapping, Empty Input, Whitespace & Pre-Wrap Invariants

    @Test("empty string yields zero lines and zero height, and trailing newline in pre-wrap adds no extra line")
    func emptyStringAndTrailingNewlineInPreWrap() {
        for mode in [WhiteSpaceMode.normal, WhiteSpaceMode.preWrap] {
            let options = PrepareOptions(whiteSpace: mode)
            let compact = makePrepared("", options: options)
            let rich = makePreparedWithSegments("", options: options)

            let compactLayout = layout(compact, maxWidth: 200, lineHeight: lineHeight)
            let richLayout = layout(rich, maxWidth: 200, lineHeight: lineHeight)
            let batched = layoutWithLines(rich, maxWidth: 200, lineHeight: lineHeight)

            #expect(compactLayout.lineCount == 0)
            #expect(compactLayout.height == 0)
            #expect(richLayout.lineCount == 0)
            #expect(richLayout.height == 0)
            #expect(batched.lineCount == 0)
            #expect(batched.height == 0)
            #expect(batched.lines.isEmpty)
            #expect(measureLineStats(compact, maxWidth: 200) == LineStats(lineCount: 0, maxLineWidth: 0))
            #expect(measureLineStats(rich, maxWidth: 200) == LineStats(lineCount: 0, maxLineWidth: 0))
            #expect(measureNaturalWidth(compact) == 0)
            #expect(measureNaturalWidth(rich) == 0)

            var walkedCount = 0
            #expect(walkLineRanges(compact, maxWidth: 200) { _ in walkedCount += 1 } == 0)
            #expect(walkedCount == 0)
            #expect(layoutNextLine(rich, maxWidth: 200) == nil)
            #expect(layoutNextLineRange(compact, maxWidth: 200) == nil)
            #expect(layoutNextLineRange(rich, maxWidth: 200) == nil)
        }

        // Trailing newline in pre-wrap does not invent an extra trailing empty line.
        let trailingCompact = makePrepared("a\n", options: PrepareOptions(whiteSpace: .preWrap))
        let trailingRich = makePreparedWithSegments("a\n", options: PrepareOptions(whiteSpace: .preWrap))
        let trailingLines = layoutWithLines(trailingRich, maxWidth: 200, lineHeight: lineHeight)
        let trailingLayout = layout(trailingCompact, maxWidth: 200, lineHeight: lineHeight)

        #expect(trailingLines.lines.map(\.text) == ["a"])
        #expect(trailingLayout.lineCount == 1)
        #expect(trailingLayout.height == lineHeight)
    }

    @Test("ordinary positive-width words gain lines as the container shrinks")
    func ordinaryWordsGainLinesAsContainerShrinks() {
        let prepared = makePrepared("The quick brown fox jumps over the lazy dog")
        var previous = 0

        for maxWidth: CGFloat in [320, 200, 140, 90] {
            let lineCount = layout(prepared, maxWidth: maxWidth, lineHeight: lineHeight).lineCount
            #expect(lineCount >= previous)
            previous = lineCount
        }
    }

    @Test("normal mode trims trailing paragraph whitespace before layout")
    func normalModeTrimsTrailingParagraphWhitespace() {
        let prepared = makePreparedWithSegments("Hello ")
        let widthOfHello = CGFloat(prepared.widths[0])

        #expect(layout(prepared, maxWidth: widthOfHello, lineHeight: lineHeight).lineCount == 1)

        let withLines = layoutWithLines(prepared, maxWidth: widthOfHello, lineHeight: lineHeight)
        #expect(withLines.lineCount == 1)
        #expect(withLines.lines.count == 1)
        #expect(withLines.lines[0].text == "Hello")
        expectClose(withLines.lines[0].width, widthOfHello)
        #expect(withLines.lines[0].start == LayoutCursor(segmentIndex: 0, graphemeIndex: 0))
        #expect(withLines.lines[0].end == LayoutCursor(segmentIndex: 1, graphemeIndex: 0))
    }

    @Test("breaks long words at grapheme boundaries and keeps layout APIs aligned")
    func breaksLongWordsAtGraphemeBoundariesAcrossAPIs() {
        let prepared = makePreparedWithSegments("Superlongword")
        let compact = makePrepared("Superlongword")
        let maxWidth = widthOf("Sup") + 0.1

        let plain = layout(compact, maxWidth: maxWidth, lineHeight: lineHeight)
        let rich = layoutWithLines(prepared, maxWidth: maxWidth, lineHeight: lineHeight)

        #expect(plain.lineCount > 1)
        #expect(rich.lineCount == plain.lineCount)
        #expect(rich.height == plain.height)
        #expect(rich.lines.map(\.text).joined() == "Superlongword")
        #expect(rich.lines.first?.start == LayoutCursor(segmentIndex: 0, graphemeIndex: 0))
        #expect(rich.lines.last?.end == LayoutCursor(segmentIndex: 1, graphemeIndex: 0))
    }

    @Test("a word that fits past its soft hyphen stays whole, and the overflow after it breaks at the space")
    func wordFittingPastSoftHyphenStaysWholeAndBreaksAtSpace() {
        let prepared = makePreparedWithSegments("foo trans\u{00AD}atlantic labels")
        let compact = makePrepared("foo trans\u{00AD}atlantic labels")
        let maxWidth = widthOf("foo transatlantic") + 0.1
        let result = layoutWithLines(prepared, maxWidth: maxWidth, lineHeight: lineHeight)

        #expect(result.lines.map(\.text) == ["foo transatlantic ", "labels"])
        #expect(layout(compact, maxWidth: maxWidth, lineHeight: lineHeight).lineCount == result.lineCount)
    }

    @Test("pre-wrap mode keeps hanging spaces visible at line end")
    func preWrapKeepsHangingSpacesVisibleAtLineEnd() {
        let options = PrepareOptions(whiteSpace: .preWrap)
        let prepared = makePreparedWithSegments("foo   bar", options: options)
        let compact = makePrepared("foo   bar", options: options)
        let maxWidth = widthOf("foo") + 0.1
        let result = layoutWithLines(prepared, maxWidth: maxWidth, lineHeight: lineHeight)

        #expect(result.lineCount == 2)
        #expect(result.lines.map(\.text) == ["foo   ", "bar"])
        #expect(layout(compact, maxWidth: maxWidth, lineHeight: lineHeight).lineCount == 2)
    }

    @Test("pre-wrap line widths leave out hanging spaces and tabs at wrapped line ends")
    func preWrapLineWidthsExcludeHangingSpacesAndTabs() {
        let foo = widthOf("foo")
        let bar = widthOf("bar")
        let cases: [(String, CGFloat)] = [
            ("foo   bar", foo + 0.1),
            ("foo\tbar", foo + 0.1),
            ("foo\tbar", 50),
            ("foo \t bar", foo),
            ("foo \t bar", 60),
        ]

        for (text, maxWidth) in cases {
            let options = PrepareOptions(whiteSpace: .preWrap)
            let prepared = makePreparedWithSegments(text, options: options)
            let compact = makePrepared(text, options: options)
            let result = layoutWithLines(prepared, maxWidth: maxWidth, lineHeight: lineHeight)
            let expectedFirst = String(text.dropLast(3))

            #expect(result.lines.map(\.text) == [expectedFirst, "bar"])
            #expect(result.lines.count == 2)
            expectClose(result.lines[0].width, foo)
            expectClose(result.lines[1].width, bar)

            var walked: [CGFloat] = []
            walkLineRanges(prepared, maxWidth: maxWidth) { walked.append($0.width) }
            #expect(walked.count == 2)
            expectClose(walked[0], foo)
            expectClose(walked[1], bar)

            expectLinesEqual(collectStreamedLines(prepared, maxWidth: maxWidth), result.lines)

            let stats = measureLineStats(compact, maxWidth: maxWidth)
            #expect(stats.lineCount == 2)
            expectClose(stats.maxLineWidth, max(foo, bar))

            // Laid out at its widest line width, the text wraps identically.
            let relaid = layoutWithLines(prepared, maxWidth: max(foo, bar), lineHeight: lineHeight)
            #expect(relaid.lines.map(\.text) == [expectedFirst, "bar"])
        }

        // With letterSpacing, pre-wrap hanging-space widths match normal mode.
        for spacing: CGFloat in [2, -1] {
            let preWrap = layoutWithLines(
                makePreparedWithSegments(
                    "foo bar",
                    options: PrepareOptions(whiteSpace: .preWrap, letterSpacing: spacing)
                ),
                maxWidth: 50,
                lineHeight: lineHeight
            ).lines
            let normal = layoutWithLines(
                makePreparedWithSegments("foo bar", options: PrepareOptions(letterSpacing: spacing)),
                maxWidth: 50,
                lineHeight: lineHeight
            ).lines

            #expect(preWrap.map(\.text) == ["foo ", "bar"])
            #expect(preWrap.count == normal.count)
            for (lhs, rhs) in zip(preWrap, normal) {
                expectClose(lhs.width, rhs.width)
            }
        }
    }

    @Test("pre-wrap spaces and tabs before a hard break or end of text count only up to maxWidth")
    func preWrapSpacesAndTabsBeforeHardBreakOrEOFCountUpToMaxWidth() {
        let options = PrepareOptions(whiteSpace: .preWrap)
        let foo = widthOf("foo")
        let bar = widthOf("bar")
        let withSpaces = widthOf("foo   ")
        let prepared = makePreparedWithSegments("foo   \nbar", options: options)

        let wide = layoutWithLines(prepared, maxWidth: 200, lineHeight: lineHeight).lines
        #expect(wide.count == 2)
        expectClose(wide[0].width, withSpaces)
        expectClose(wide[1].width, bar)

        let clamped = layoutWithLines(prepared, maxWidth: foo + 5, lineHeight: lineHeight).lines
        #expect(clamped.map(\.text) == ["foo   ", "bar"])
        expectClose(clamped[0].width, foo + 5)
        expectClose(clamped[1].width, bar)
        expectClose(measureNaturalWidth(prepared), withSpaces)

        // Two trailing tabs stay on one line whose width clamps to maxWidth.
        let tabs = makePreparedWithSegments("foo\t\t", options: options)
        let tabsCompact = makePrepared("foo\t\t", options: options)
        let tabLines = layoutWithLines(tabs, maxWidth: 60, lineHeight: lineHeight).lines
        #expect(tabLines.map(\.text) == ["foo\t\t"])
        expectClose(tabLines[0].width, 60)
        #expect(layout(tabsCompact, maxWidth: 60, lineHeight: lineHeight).lineCount == 1)
        expectClose(measureNaturalWidth(tabs), widthOf(" ") * 16)
    }

    @Test("pre-wrap mode handles hard breaks, tab stops, whitespace-only lines, and tab reset after newline")
    func preWrapHardBreaksAndTabsAlignment() {
        let options = PrepareOptions(whiteSpace: .preWrap)
        let spaceWidth = Double(measurer.measureSpaceWidth())

        // Forced line boundary on \n.
        let hardBreak = makePreparedWithSegments("a\nb", options: options)
        #expect(layoutWithLines(hardBreak, maxWidth: 200, lineHeight: lineHeight).lines.map(\.text) == ["a", "b"])
        #expect(layout(hardBreak, maxWidth: 200, lineHeight: lineHeight).lineCount == 2)

        // Single tab aligned to tab stop hangs when following word overflows.
        let singleTab = makePreparedWithSegments("a\tb", options: options)
        let prefixA = Double(measurer.measureWidth("a"))
        let tabAdvance = nextTabAdvance(lineWidth: prefixA, spaceWidth: spaceWidth, tabSize: 8)
        let widthSingleTab = CGFloat(prefixA + tabAdvance + Double(measurer.measureWidth("b")) - 0.1)
        #expect(
            layoutWithLines(singleTab, maxWidth: widthSingleTab, lineHeight: lineHeight).lines.map(\.text)
                == ["a\t", "b"]
        )
        #expect(layout(singleTab, maxWidth: widthSingleTab, lineHeight: lineHeight).lineCount == 2)

        // Consecutive tabs advance to distinct tab stops.
        let doubleTab = makePreparedWithSegments("a\t\tb", options: options)
        let firstTab = nextTabAdvance(lineWidth: prefixA, spaceWidth: spaceWidth, tabSize: 8)
        let secondTab = nextTabAdvance(lineWidth: prefixA + firstTab, spaceWidth: spaceWidth, tabSize: 8)
        let widthDoubleTab = CGFloat(prefixA + firstTab + secondTab - 0.1)
        #expect(
            layoutWithLines(doubleTab, maxWidth: widthDoubleTab, lineHeight: lineHeight).lines.map(\.text)
                == ["a\t\t", "b"]
        )
        #expect(layout(doubleTab, maxWidth: widthDoubleTab, lineHeight: lineHeight).lineCount == 2)

        // Whitespace-only middle line stays visible.
        let middleSpaces = makePreparedWithSegments("foo\n  \nbar", options: options)
        #expect(
            layoutWithLines(middleSpaces, maxWidth: 200, lineHeight: lineHeight).lines.map(\.text)
                == ["foo", "  ", "bar"]
        )
        let middleLayout = layout(middleSpaces, maxWidth: 200, lineHeight: lineHeight)
        #expect(middleLayout.lineCount == 3)
        #expect(middleLayout.height == lineHeight * 3)

        // Trailing spaces and trailing tabs before a hard break stay on the current line.
        let trailingSpaceBreak = makePreparedWithSegments("foo  \nbar", options: options)
        #expect(
            layoutWithLines(trailingSpaceBreak, maxWidth: 200, lineHeight: lineHeight).lines.map(\.text)
                == ["foo  ", "bar"]
        )
        let trailingTabBreak = makePreparedWithSegments("foo\t\nbar", options: options)
        #expect(
            layoutWithLines(trailingTabBreak, maxWidth: 200, lineHeight: lineHeight).lines.map(\.text)
                == ["foo\t", "bar"]
        )

        // Tab stops restart at x = 0 after a hard break.
        let restartTab = makePreparedWithSegments("foo\n\tbar", options: options)
        let restartLines = layoutWithLines(restartTab, maxWidth: 200, lineHeight: lineHeight).lines
        let expectedSecondWidth = CGFloat(
            nextTabAdvance(lineWidth: 0, spaceWidth: spaceWidth, tabSize: 8)
                + Double(measurer.measureWidth("bar"))
        )
        #expect(restartLines.map(\.text) == ["foo", "\tbar"])
        expectClose(restartLines[1].width, expectedSecondWidth)
    }

    @Test("pre-wrap soft hyphen does not preempt closer preserved space or hanging tab break")
    func preWrapSoftHyphenAndStreamingHangingBreaks() {
        let options = PrepareOptions(whiteSpace: .preWrap)

        let arabicPreWrap = makePreparedWithSegments("A\nb\u{0627} \u{00AD}b\u{060C} b", options: options)
        let arabicWidth = widthOf("b\u{0627}") + widthOf(" ") + widthOf("b\u{060C}") + widthOf(" ") + 0.1
        let expected = layoutWithLines(arabicPreWrap, maxWidth: arabicWidth, lineHeight: lineHeight)

        #expect(expected.lines.map(\.text) == ["A", "b\u{0627} b\u{060C} ", "b"])
        expectLinesEqual(collectStreamedLines(arabicPreWrap, maxWidth: arabicWidth), expected.lines)
        #expect(layout(arabicPreWrap, maxWidth: arabicWidth, lineHeight: lineHeight).lineCount == expected.lineCount)

        // Streaming keeps a later hanging break after an unselected soft hyphen.
        let tabAfterShy = makePreparedWithSegments("a\u{00AD}\tb", options: options)
        let tabWidth = widthOf("a-") + 0.1
        let tabResult = layoutWithLines(tabAfterShy, maxWidth: tabWidth, lineHeight: lineHeight)
        #expect(tabResult.lines.map(\.text) == ["a\t", "b"])
        expectLinesEqual(collectStreamedLines(tabAfterShy, maxWidth: tabWidth), tabResult.lines)
        #expect(
            reconstructFromLineBoundaries(tabAfterShy, lines: tabResult.lines)
                == tabAfterShy.segments.joined()
        )
    }

    @Test("pre-wrap preserves consecutive hard breaks and control-only soft-hyphen or ZWSP chunks")
    func preWrapConsecutiveHardBreaksAndControlChunks() {
        let options = PrepareOptions(whiteSpace: .preWrap)

        let twoBreaks = makePreparedWithSegments("\n\n", options: options)
        #expect(layoutWithLines(twoBreaks, maxWidth: 200, lineHeight: lineHeight).lines.map(\.text) == ["", ""])
        let twoBreaksLayout = layout(twoBreaks, maxWidth: 200, lineHeight: lineHeight)
        #expect(twoBreaksLayout.lineCount == 2)
        #expect(twoBreaksLayout.height == lineHeight * 2)

        let mixed = makePreparedWithSegments("中文\n\n世界", options: options)
        let mixedLines = layoutWithLines(mixed, maxWidth: 200, lineHeight: lineHeight).lines
        #expect(mixedLines.map(\.text) == ["中文", "", "世界"])
        expectLinesEqual(collectStreamedLines(mixed, maxWidth: 200), mixedLines)

        for control in ["\u{00AD}", "\u{200B}"] {
            for prefix in ["", "a\n"] {
                for emptyLine in ["", "\n"] {
                    let source = prefix + control + "\n" + control + "\n" + emptyLine + "b"
                    let prepared = makePreparedWithSegments(source, options: options)
                    let compact = makePrepared(source, options: options)
                    let retained = control == "\u{200B}" ? [control, control] : ["", ""]
                    let expected = (prefix.isEmpty ? [] : ["a"])
                        + retained
                        + (emptyLine.isEmpty ? [] : [""])
                        + ["b"]

                    let batch = layoutWithLines(prepared, maxWidth: 100, lineHeight: lineHeight)
                    #expect(batch.lines.map(\.text) == expected)
                    #expect(layout(compact, maxWidth: 100, lineHeight: lineHeight).lineCount == expected.count)
                    #expect(measureLineStats(compact, maxWidth: 100).lineCount == expected.count)

                    var ranges: [LayoutLineRange] = []
                    walkLineRanges(prepared, maxWidth: 100) { ranges.append($0) }
                    let streamed = collectStreamedRanges(
                        prepared,
                        limit: expected.count + 1,
                        maxWidth: 100
                    )
                    expectRangesEqual(streamed, ranges)
                    #expect(streamed.map { materializeLineRange(prepared, line: $0).text } == expected)
                }
            }
        }
    }

    @Test("overlong breakable segments wrap onto a fresh line when the current line already has content")
    func overlongBreakableSegmentWrapsOntoFreshLineWhenLineHasContent() {
        let prepared = makePreparedWithSegments("foo abcdefghijk")
        let compact = makePrepared("foo abcdefghijk")
        let width = widthOf("foo ab") + 0.1

        let batched = layoutWithLines(prepared, maxWidth: width, lineHeight: lineHeight)
        #expect(batched.lines.first?.text == "foo ")
        #expect(batched.lines.count >= 2)
        #expect(batched.lines[1].text.hasPrefix("ab"))

        let first = layoutNextLine(prepared, maxWidth: width, start: .start)
        #expect(first?.text == "foo ")
        #expect(layout(compact, maxWidth: width, lineHeight: lineHeight).lineCount == batched.lineCount)
    }

    @Test("mixed CJK-plus-numeric runs use cumulative widths when breaking the numeric suffix")
    func mixedCJKPlusNumericRunsUseCumulativeWidths() {
        let prepared = makePreparedWithSegments("中文11111111111111111")
        let compact = makePrepared("中文11111111111111111")
        let width = widthOf("11111") + 0.1

        #expect(prepared.segments == ["中", "文", "11111111111111111"])

        let batched = layoutWithLines(prepared, maxWidth: width, lineHeight: lineHeight)
        #expect(batched.lines.map(\.text) == ["中文", "11111", "11111", "11111", "11"])

        expectLinesEqual(collectStreamedLines(prepared, maxWidth: width), batched.lines)
        let compactLayout = layout(compact, maxWidth: width, lineHeight: lineHeight)
        #expect(compactLayout.lineCount == 5)
        #expect(compactLayout.height == lineHeight * 5)
    }

    @Test("wordBreak keep-all suppresses ordinary CJK breaks and allows script-boundary overflow breaking")
    func keepAllCJKBreakRules() {
        let keepAllOptions = PrepareOptions(wordBreak: .keepAll)

        let spacedText = "A 中文测试"
        let normalSpaced = makePreparedWithSegments(spacedText)
        let keepAllSpaced = makePreparedWithSegments(spacedText, options: keepAllOptions)
        let spacedWidth = widthOf("A 中") + 0.1

        #expect(layoutWithLines(normalSpaced, maxWidth: spacedWidth, lineHeight: lineHeight).lines.first?.text == "A 中")
        #expect(layoutWithLines(keepAllSpaced, maxWidth: spacedWidth, lineHeight: lineHeight).lines.first?.text == "A ")
        #expect(
            layout(keepAllSpaced, maxWidth: spacedWidth, lineHeight: lineHeight).lineCount
                > layout(normalSpaced, maxWidth: spacedWidth, lineHeight: lineHeight).lineCount
        )

        let mixedText = "日本語foo-bar"
        let normalMixed = makePreparedWithSegments(mixedText)
        let keepAllMixed = makePreparedWithSegments(mixedText, options: keepAllOptions)
        let mixedWidth = widthOf("日本語f") + 0.1

        #expect(layoutWithLines(normalMixed, maxWidth: mixedWidth, lineHeight: lineHeight).lines.first?.text == "日本語")
        #expect(layoutWithLines(keepAllMixed, maxWidth: mixedWidth, lineHeight: lineHeight).lines.first?.text == "日本語f")
    }

    // MARK: - 6. Edge Widths, Soft-Hyphen Backtracking & Line-Count Alignment

    @Test("negative maxWidth behaves identically to maxWidth == 0 across all layout APIs")
    func negativeMaxWidthMatchesZeroAcrossAllAPIs() {
        let cases: [(String, PrepareOptions)] = [
            ("Hello world", PrepareOptions()),
            ("Superlongword", PrepareOptions()),
            ("a\tb\ncd", PrepareOptions(whiteSpace: .preWrap)),
            (" \u{200B}abc", PrepareOptions()),
        ]
        let negativeWidths: [CGFloat] = [-100, -5, -1, -0.01]

        for (text, options) in cases {
            let compact = makePrepared(text, options: options)
            let rich = makePreparedWithSegments(text, options: options)
            let limit = text.utf16.count + 2

            let zeroLayoutCompact = layout(compact, maxWidth: 0, lineHeight: lineHeight)
            let zeroLayoutRich = layout(rich, maxWidth: 0, lineHeight: lineHeight)
            let zeroStatsCompact = measureLineStats(compact, maxWidth: 0)
            let zeroStatsRich = measureLineStats(rich, maxWidth: 0)
            let zeroBatched = layoutWithLines(rich, maxWidth: 0, lineHeight: lineHeight)
            let zeroStreamed = collectStreamedLines(rich, maxWidth: 0)
            let zeroRangesCompact = collectStreamedRanges(compact, limit: limit, maxWidth: 0)
            let zeroRangesRich = collectStreamedRanges(rich, limit: limit, maxWidth: 0)

            var zeroWalkCompact: [LayoutLineRange] = []
            let zeroWalkCompactCount = walkLineRanges(compact, maxWidth: 0) { zeroWalkCompact.append($0) }
            var zeroWalkRich: [LayoutLineRange] = []
            let zeroWalkRichCount = walkLineRanges(rich, maxWidth: 0) { zeroWalkRich.append($0) }

            for negativeWidth in negativeWidths {
                let negLayoutCompact = layout(compact, maxWidth: negativeWidth, lineHeight: lineHeight)
                let negLayoutRich = layout(rich, maxWidth: negativeWidth, lineHeight: lineHeight)
                #expect(negLayoutCompact.lineCount == zeroLayoutCompact.lineCount)
                #expect(negLayoutCompact.height == zeroLayoutCompact.height)
                #expect(negLayoutRich.lineCount == zeroLayoutRich.lineCount)
                #expect(negLayoutRich.height == zeroLayoutRich.height)

                #expect(measureLineStats(compact, maxWidth: negativeWidth) == zeroStatsCompact)
                #expect(measureLineStats(rich, maxWidth: negativeWidth) == zeroStatsRich)

                var negWalkCompact: [LayoutLineRange] = []
                let negWalkCompactCount = walkLineRanges(compact, maxWidth: negativeWidth) {
                    negWalkCompact.append($0)
                }
                var negWalkRich: [LayoutLineRange] = []
                let negWalkRichCount = walkLineRanges(rich, maxWidth: negativeWidth) {
                    negWalkRich.append($0)
                }
                #expect(negWalkCompactCount == zeroWalkCompactCount)
                #expect(negWalkRichCount == zeroWalkRichCount)
                expectRangesEqual(negWalkCompact, zeroWalkCompact)
                expectRangesEqual(negWalkRich, zeroWalkRich)

                let negBatched = layoutWithLines(rich, maxWidth: negativeWidth, lineHeight: lineHeight)
                expectLinesEqual(negBatched.lines, zeroBatched.lines)
                expectLinesEqual(collectStreamedLines(rich, maxWidth: negativeWidth), zeroStreamed)
                expectRangesEqual(
                    collectStreamedRanges(compact, limit: limit, maxWidth: negativeWidth),
                    zeroRangesCompact
                )
                expectRangesEqual(
                    collectStreamedRanges(rich, limit: limit, maxWidth: negativeWidth),
                    zeroRangesRich
                )
            }
        }
    }

    @Test("negative maxWidth behaves as 0 across zero-width graphemes with zero extra measurements")
    func negativeMaxWidthAsZeroAcrossZeroWidthGraphemes() {
        let counter = MeasurementCounter()
        let prepared = prepareWithSegments("abc", font: font) { _ in
            ZeroWidthMeasurer(counter: counter)
        }
        let compact = prepare("abc", font: font) { _ in
            ZeroWidthMeasurer(counter: counter)
        }
        let measuredBeforeLayout = counter.count

        for maxWidth: CGFloat in [0, -5] {
            let lines = layoutWithLines(prepared, maxWidth: maxWidth, lineHeight: lineHeight)
            #expect(lines.lines.map(\.text) == ["abc"])
            #expect(layout(compact, maxWidth: maxWidth, lineHeight: lineHeight).lineCount == 1)
            #expect(measureLineStats(compact, maxWidth: maxWidth).lineCount == 1)
        }

        #expect(counter.count == measuredBeforeLayout)
    }

    @Test("sub-1pt maxWidth is handled with exact floating-point precision")
    func sub1ptMaxWidthExactHandling() {
        // Standard measurer: sub-1pt widths cleanly break every grapheme without looping.
        let standard = makePreparedWithSegments("abc")
        let standardCompact = makePrepared("abc")
        for subWidth: CGFloat in [0.5, 0.1, 0.01] {
            let batched = layoutWithLines(standard, maxWidth: subWidth, lineHeight: lineHeight)
            #expect(batched.lines.map(\.text) == ["a", "b", "c"])
            #expect(layout(standardCompact, maxWidth: subWidth, lineHeight: lineHeight).lineCount == 3)
            expectLinesEqual(collectStreamedLines(standard, maxWidth: subWidth), batched.lines)
        }

        // Tiny 0.25pt-per-char measurer: maxWidth 0.6pt fits 2 chars (0.5pt), proving sub-1pt widths are not truncated to 0.
        let tinyRich = prepareWithSegments("abcdef", font: font) { _ in TinyUnitMeasurer(scalarWidth: 0.25) }
        let tinyCompact = prepare("abcdef", font: font) { _ in TinyUnitMeasurer(scalarWidth: 0.25) }

        let twoPerLine = layoutWithLines(tinyRich, maxWidth: 0.6, lineHeight: lineHeight)
        #expect(twoPerLine.lines.map(\.text) == ["ab", "cd", "ef"])
        #expect(layout(tinyCompact, maxWidth: 0.6, lineHeight: lineHeight).lineCount == 3)
        expectLinesEqual(collectStreamedLines(tinyRich, maxWidth: 0.6), twoPerLine.lines)

        let threePerLine = layoutWithLines(tinyRich, maxWidth: 0.8, lineHeight: lineHeight)
        #expect(threePerLine.lines.map(\.text) == ["abc", "def"])
        #expect(layout(tinyCompact, maxWidth: 0.8, lineHeight: lineHeight).lineCount == 2)
    }

    @Test("first word wider than line followed by space or ZWSP ends that line")
    func firstWordWiderThanLineFollowedBySpaceOrZWSP() {
        let cases: [(text: String, maxWidth: CGFloat, expected: [String])] = [
            ("W a", 4, ["W ", "a"]),
            ("a b", 0, ["a ", "b"]),
            ("a\u{200B}b", 0, ["a\u{200B}", "b"]),
            ("字\u{200B}字", 0, ["字\u{200B}", "字"]),
            ("abcd ef", 20, ["ab", "cd ", "ef"]),
            ("abcd\u{200B}ef", 20, ["ab", "cd\u{200B}", "ef"]),
        ]

        for entry in cases {
            let rich = makePreparedWithSegments(entry.text)
            let compact = makePrepared(entry.text)
            let batched = layoutWithLines(rich, maxWidth: entry.maxWidth, lineHeight: lineHeight)

            #expect(batched.lines.map(\.text) == entry.expected)
            #expect(layout(compact, maxWidth: entry.maxWidth, lineHeight: lineHeight).lineCount == entry.expected.count)
            #expect(measureLineStats(compact, maxWidth: entry.maxWidth).lineCount == entry.expected.count)
            expectLinesEqual(collectStreamedLines(rich, maxWidth: entry.maxWidth), batched.lines)
        }
    }

    @Test("soft-hyphen overflow backtracks to the latest earlier break opportunity")
    func softHyphenOverflowBacktracking() {
        let cases: [(label: String, text: String, maxWidth: CGFloat, expected: [String])] = [
            // Backtrack to earlier space.
            (
                label: "earlier space",
                text: "foo trans\u{00AD}atlantic",
                maxWidth: widthOf("foo trans") + 0.1,
                expected: ["foo ", "trans-", "atlantic"]
            ),
            // Backtrack to earlier ZWSP.
            (
                label: "earlier ZWSP",
                text: "foo\u{200B}trans\u{00AD}atlantic",
                maxWidth: widthOf("footrans") + 0.1,
                expected: ["foo\u{200B}", "trans-", "atlantic"]
            ),
            // Backtrack to earlier soft hyphen whose visible hyphen fits.
            (
                label: "earlier soft hyphen",
                text: "the interna\u{00AD}tion\u{00AD}al",
                maxWidth: widthOf("the internation") + 0.1,
                expected: ["the interna-", "tional"]
            ),
            // Backtrack to earlier compound hyphen `-`.
            (
                label: "earlier compound hyphen",
                text: "x ab-cd\u{00AD}efgh",
                maxWidth: widthOf("x ab-cd") + 0.1,
                expected: ["x ab-", "cdefgh"]
            ),
            (
                label: "sole compound hyphen",
                text: "ab-cd\u{00AD}efgh",
                maxWidth: widthOf("ab-cd") + 0.1,
                expected: ["ab-", "cd-", "efgh"]
            ),
            // Backtrack to earlier CJK break.
            (
                label: "earlier CJK break",
                text: "x 日本語\u{00AD}日本",
                maxWidth: widthOf("x 日本語") + 0.1,
                expected: ["x 日本", "語日本"]
            ),
        ]

        for entry in cases {
            let rich = makePreparedWithSegments(entry.text)
            let compact = makePrepared(entry.text)
            let batched = layoutWithLines(rich, maxWidth: entry.maxWidth, lineHeight: lineHeight)

            #expect(
                batched.lines.map(\.text) == entry.expected,
                "[\(entry.label)] expected \(entry.expected), got \(batched.lines.map(\.text))"
            )
            // First line must never overflow maxWidth when an earlier break exists.
            if let first = batched.lines.first {
                #expect(
                    first.width <= entry.maxWidth + CGFloat(lineFitEpsilon),
                    "[\(entry.label)] first line width \(first.width) overflowed \(entry.maxWidth)"
                )
            }
            expectLinesEqual(collectStreamedLines(rich, maxWidth: entry.maxWidth), batched.lines)
            #expect(measureLineStats(compact, maxWidth: entry.maxWidth).lineCount == entry.expected.count)
            #expect(layout(compact, maxWidth: entry.maxWidth, lineHeight: lineHeight).lineCount == entry.expected.count)
        }
    }

    @Test("unchosen terminal soft hyphens consume source without painting a hyphen")
    func unchosenTerminalSoftHyphensConsumeSourceWithoutPaintingHyphen() {
        for mode in [WhiteSpaceMode.normal, WhiteSpaceMode.preWrap] {
            for spacing: CGFloat in [-1, 0, 2] {
                let options = PrepareOptions(whiteSpace: mode, letterSpacing: spacing)
                for text in ["abc\u{00AD}", "abc\u{00AD}\u{00AD}", "abc\u{00AD}\nx"] {
                    let prepared = makePreparedWithSegments(text, options: options)
                    let compact = makePrepared(text, options: options)
                    let stripped = text.replacingOccurrences(of: "\u{00AD}", with: "")
                    let reference = makePreparedWithSegments(stripped, options: options)

                    let expected = layoutWithLines(reference, maxWidth: 500, lineHeight: lineHeight)
                    let actual = layoutWithLines(prepared, maxWidth: 500, lineHeight: lineHeight)

                    #expect(actual.lines.map(\.text) == expected.lines.map(\.text))
                    #expect(layout(compact, maxWidth: 500, lineHeight: lineHeight).lineCount == expected.lineCount)
                    expectClose(measureNaturalWidth(prepared), measureNaturalWidth(reference))
                    expectClose(
                        measureLineStats(prepared, maxWidth: 500).maxLineWidth,
                        measureLineStats(reference, maxWidth: 500).maxLineWidth
                    )

                    var cursor = LayoutCursor.start
                    for expectedLine in actual.lines {
                        let range = layoutNextLineRange(prepared, maxWidth: 500, start: cursor)
                        #expect(range != nil)
                        if let range {
                            expectLinesEqual([materializeLineRange(prepared, line: range)], [expectedLine])
                            cursor = range.end
                        }
                    }
                    #expect(cursor.segmentIndex == prepared.segments.count)
                    #expect(layoutNextLine(prepared, maxWidth: 500, start: cursor) == nil)
                }
            }
        }
    }

    @Test("countPreparedLines stays aligned with walked line count across dense widths and segment boundaries")
    func countPreparedLinesStaysAlignedWithWalkedLinesAcrossWidths() {
        let epsilon = CGFloat(lineFitEpsilon)
        let texts = [
            "The quick brown fox jumps over the lazy dog.",
            "said \"hello\" to 世界 and waved.",
            "مرحبا، عالم؟",
            "author 7:00-9:00 only",
            "alpha\u{200B}beta gamma",
            "a\u{200B} b",
            "https://a-bc-defgh-ij/klm-nopq",
            "\u{200B}alpha-beta \u{200B}\u{200B}gamma",
            "春眠不觉晓，处处闻啼鸟。",
        ]

        for text in texts {
            let rich = makePreparedWithSegments(text)
            let compact = makePrepared(text)
            var widths: [CGFloat] = [-5, 0]
            for step in 1...400 {
                widths.append(CGFloat(step))
            }
            var prefix: CGFloat = 0
            for width in rich.widths {
                prefix += CGFloat(width)
                widths.append(prefix - epsilon)
                widths.append(prefix - 0.001)
                widths.append(prefix)
                widths.append(prefix + 0.001)
            }

            for maxWidth in widths {
                let counted = layout(compact, maxWidth: maxWidth, lineHeight: lineHeight).lineCount
                let walked = walkLineRanges(rich, maxWidth: maxWidth) { _ in }
                let statsCount = measureLineStats(compact, maxWidth: maxWidth).lineCount
                #expect(counted == walked, "text='\(text)' width=\(maxWidth): layout=\(counted) != walk=\(walked)")
                #expect(statsCount == walked, "text='\(text)' width=\(maxWidth): stats=\(statsCount) != walk=\(walked)")
            }
        }
    }

    @Test("line counts preserve leading and resumed zero-width spaces at emergency widths")
    func lineCountsPreserveLeadingAndResumedZWSPAtEmergencyWidths() {
        let cases: [(text: String, expected: [String])] = [
            (" \u{200B}abc", ["\u{200B}", "a", "b", "c"]),
            ("a \u{200B}abc", ["a ", "a", "b", "c"]),
            ("\u{200B}\u{200B}ab", ["\u{200B}\u{200B}", "a", "b"]),
            ("abc", ["a", "b", "c"]),
            ("字\u{200B}字", ["字\u{200B}", "字"]),
        ]

        for entry in cases {
            let counter = MeasurementCounter()
            let rich = makePreparedWithSegments(entry.text, counter: counter)
            let compact = makePrepared(entry.text, counter: counter)
            let measuredBefore = counter.count

            for maxWidth: CGFloat in [0, -5, 0] {
                let batched = layoutWithLines(rich, maxWidth: maxWidth, lineHeight: lineHeight)
                #expect(batched.lines.map(\.text) == entry.expected)

                let streamed = collectStreamedLines(rich, maxWidth: maxWidth)
                #expect(streamed.map(\.text) == batched.lines.map(\.text))
                #expect(streamed.map(\.start) == batched.lines.map(\.start))
                #expect(streamed.map(\.end) == batched.lines.map(\.end))

                let walked = walkLineRanges(rich, maxWidth: maxWidth) { _ in }
                #expect(walked == entry.expected.count)

                let compactLayout = layout(compact, maxWidth: maxWidth, lineHeight: lineHeight)
                #expect(compactLayout.lineCount == entry.expected.count)
                #expect(compactLayout.height == CGFloat(entry.expected.count) * lineHeight)
            }

            #expect(counter.count == measuredBefore)
        }
    }

    @Test("line counts follow the break segments of a hyphenated URL across widths")
    func lineCountsFollowHyphenatedURLBreakSegments() {
        let text = "https://a-bc-defgh-ij"
        let width = widthOf("bc-def") + 0.1
        let counter = MeasurementCounter()
        let rich = makePreparedWithSegments(text, counter: counter)
        let compact = makePrepared(text, counter: counter)
        let measuredBefore = counter.count

        let expected = ["https:", "//a-", "bc-", "defgh-", "ij"]
        let batched = layoutWithLines(rich, maxWidth: width, lineHeight: lineHeight)
        #expect(batched.lines.map(\.text) == expected)
        expectLinesEqual(collectStreamedLines(rich, maxWidth: width), batched.lines)

        for nextWidth in [width + 20, 0, width, width + 20, width] {
            let ranges = layoutWithLines(rich, maxWidth: nextWidth, lineHeight: lineHeight)
            #expect(layout(compact, maxWidth: nextWidth, lineHeight: lineHeight).lineCount == ranges.lineCount)
            #expect(measureLineStats(compact, maxWidth: nextWidth).lineCount == ranges.lineCount)
        }

        #expect(layout(compact, maxWidth: width, lineHeight: lineHeight).lineCount == expected.count)
        #expect(counter.count == measuredBefore)
    }

    @Test("line counts admit a shaped whole before using isolated emergency advances")
    func lineCountsAdmitShapedWholeBeforeEmergencyAdvances() {
        let counter = MeasurementCounter()
        // Whole "AV" measures 17.2pt while isolated "A" + "V" sum to 19.2pt.
        let rich = prepareWithSegments("AV", font: font) { descriptor in
            ShapedPairMeasurer(counter: counter, fontSize: Double(descriptor.size))
        }
        let compact = prepare("AV", font: font) { descriptor in
            ShapedPairMeasurer(counter: counter, fontSize: Double(descriptor.size))
        }
        let measuredBefore = counter.count

        let cases: [(maxWidth: CGFloat, expected: [String])] = [
            (18, ["AV"]),
            (0, ["A", "V"]),
            (18, ["AV"]),
        ]
        for entry in cases {
            let batched = layoutWithLines(rich, maxWidth: entry.maxWidth, lineHeight: lineHeight)
            #expect(batched.lines.map(\.text) == entry.expected)
            expectLinesEqual(collectStreamedLines(rich, maxWidth: entry.maxWidth), batched.lines)
            #expect(layout(compact, maxWidth: entry.maxWidth, lineHeight: lineHeight).lineCount == entry.expected.count)
            #expect(measureLineStats(compact, maxWidth: entry.maxWidth).lineCount == entry.expected.count)
        }

        #expect(counter.count == measuredBefore)
    }

    @Test("line counts preserve spacing, tabs, hard breaks, and selected soft hyphens")
    func lineCountsPreserveSpacingTabsHardBreaksAndSelectedSoftHyphens() {
        let cases: [(text: String, options: PrepareOptions, maxWidth: CGFloat, expected: [String])] = [
            ("abc", PrepareOptions(letterSpacing: -2), 16, ["ab", "c"]),
            ("abc", PrepareOptions(letterSpacing: 2), 23.3, ["ab", "c"]),
            ("ab\n\ncd", PrepareOptions(whiteSpace: .preWrap, letterSpacing: -1), 100, ["ab", "", "cd"]),
            ("a\tb\nc\u{00AD}d", PrepareOptions(whiteSpace: .preWrap, letterSpacing: 2), 100, ["a\tb", "cd"]),
            ("foo trans\u{00AD}atlantic", PrepareOptions(), widthOf("foo trans-") + 0.1, ["foo trans-", "atlantic"]),
        ]

        for entry in cases {
            let counter = MeasurementCounter()
            let rich = makePreparedWithSegments(entry.text, counter: counter, options: entry.options)
            let compact = makePrepared(entry.text, counter: counter, options: entry.options)
            let measuredBefore = counter.count

            let batched = layoutWithLines(rich, maxWidth: entry.maxWidth, lineHeight: lineHeight)
            #expect(batched.lines.map(\.text) == entry.expected)
            expectLinesEqual(collectStreamedLines(rich, maxWidth: entry.maxWidth), batched.lines)
            #expect(layout(compact, maxWidth: entry.maxWidth, lineHeight: lineHeight).lineCount == entry.expected.count)

            for nextWidth in [0, entry.maxWidth / 2, entry.maxWidth, 0] {
                let next = layoutWithLines(rich, maxWidth: nextWidth, lineHeight: lineHeight)
                #expect(layout(compact, maxWidth: nextWidth, lineHeight: lineHeight).lineCount == next.lineCount)
                #expect(measureLineStats(compact, maxWidth: nextWidth).lineCount == next.lineCount)
            }

            #expect(counter.count == measuredBefore)
        }
    }

    // MARK: - 7. Arithmetic Scaling (scaled(by:))

    @Test("PreparedText.scaled(by:) and PreparedTextWithSegments.scaled(by:) perform exact arithmetic reflow")
    func preparedTextScaledByFactor() {
        let cases: [(label: String, text: String, options: PrepareOptions)] = [
            ("Latin prose", "The quick brown fox jumps over the lazy dog", PrepareOptions()),
            ("CJK", "春天到了万物复苏百花齐放鸟语花香", PrepareOptions()),
            ("Soft hyphens", "foo trans\u{00AD}atlantic labels", PrepareOptions()),
            ("Pre-wrap tabs", "a\tbb\nfoo   bar\nwide line", PrepareOptions(whiteSpace: .preWrap)),
        ]
        let scaleFactors: [CGFloat] = [0.5, 1.5, 2.0]
        let widths: [CGFloat] = [40, 80, 120, 200]

        for entry in cases {
            let counter = MeasurementCounter()
            let baseCompact = makePrepared(entry.text, counter: counter, options: entry.options)
            let baseRich = makePreparedWithSegments(entry.text, counter: counter, options: entry.options)
            let measuredBeforeScale = counter.count

            let baseNaturalCompact = measureNaturalWidth(baseCompact)
            let baseNaturalRich = measureNaturalWidth(baseRich)
            #expect(baseNaturalCompact > 0)
            expectClose(baseNaturalCompact, baseNaturalRich)

            for scale in scaleFactors {
                let scaledCompact = baseCompact.scaled(by: scale)
                let scaledRich = baseRich.scaled(by: scale)

                expectClose(
                    measureNaturalWidth(scaledCompact),
                    baseNaturalCompact * scale,
                    tolerance: 1e-2
                )
                expectClose(
                    measureNaturalWidth(scaledRich),
                    baseNaturalRich * scale,
                    tolerance: 1e-2
                )

                for maxWidth in widths {
                    let unscaledWidth = maxWidth / scale
                    let baseLayout = layout(baseCompact, maxWidth: unscaledWidth, lineHeight: lineHeight)
                    let scaledLayout = layout(scaledCompact, maxWidth: maxWidth, lineHeight: lineHeight)
                    #expect(
                        scaledLayout.lineCount == baseLayout.lineCount,
                        "[\(entry.label)] s=\(scale) w=\(maxWidth): scaled lines \(scaledLayout.lineCount) != base \(baseLayout.lineCount)"
                    )

                    let baseLines = layoutWithLines(baseRich, maxWidth: unscaledWidth, lineHeight: lineHeight)
                    let scaledLines = layoutWithLines(scaledRich, maxWidth: maxWidth, lineHeight: lineHeight)
                    #expect(
                        scaledLines.lines.map(\.text) == baseLines.lines.map(\.text),
                        "[\(entry.label)] s=\(scale) w=\(maxWidth): wrap boundaries shifted"
                    )
                    for (scaledLine, baseLine) in zip(scaledLines.lines, baseLines.lines) {
                        expectClose(scaledLine.width, baseLine.width * scale, tolerance: 1e-2)
                    }

                    let baseStats = measureLineStats(baseCompact, maxWidth: unscaledWidth)
                    let scaledStats = measureLineStats(scaledCompact, maxWidth: maxWidth)
                    #expect(scaledStats.lineCount == baseStats.lineCount)
                    expectClose(scaledStats.maxLineWidth, baseStats.maxLineWidth * scale, tolerance: 1e-2)
                }
            }

            // Scaling and reflowing must be pure arithmetic with zero measurement calls.
            #expect(counter.count == measuredBeforeScale)
        }
    }
}
