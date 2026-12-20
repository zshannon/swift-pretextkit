import CoreGraphics
import Foundation
import Testing

@testable import PretextKit

@Suite("Shared contracts and boundary rules", .serialized)
struct SharedContractsAndBoundaryTests {
    private let font: FontDescriptor = makeTestFont(size: 16, name: "Helvetica")
    private let lineHeight: CGFloat = 19
    private let measurer = DeterministicMeasurer(fontSize: 16)

    // MARK: - Helpers

    private func makePrepared(
        _ text: String,
        joinersTakeNoAdvance: Bool = false,
        options: PrepareOptions = PrepareOptions()
    ) -> PreparedText {
        prepare(text, font: font, options: options) { descriptor in
            DeterministicMeasurer(font: descriptor, joinersTakeNoAdvance: joinersTakeNoAdvance)
        }
    }

    private func makePreparedWithSegments(
        _ text: String,
        joinersTakeNoAdvance: Bool = false,
        options: PrepareOptions = PrepareOptions()
    ) -> PreparedTextWithSegments {
        prepareWithSegments(text, font: font, options: options) { descriptor in
            DeterministicMeasurer(font: descriptor, joinersTakeNoAdvance: joinersTakeNoAdvance)
        }
    }

    private func widthOf(_ text: String, joinersTakeNoAdvance: Bool = false) -> CGFloat {
        let activeMeasurer = joinersTakeNoAdvance
            ? DeterministicMeasurer(fontSize: Double(font.size), joinersTakeNoAdvance: true)
            : measurer
        return CGFloat(activeMeasurer.measureWidth(text))
    }

    private func expectClose(
        _ actual: CGFloat,
        _ expected: CGFloat,
        sourceLocation: SourceLocation = #_sourceLocation,
        tolerance: CGFloat = 1e-4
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
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(actual.count == expected.count, sourceLocation: sourceLocation)
        for (lhs, rhs) in zip(actual, expected) {
            #expect(lhs.text == rhs.text, sourceLocation: sourceLocation)
            #expect(lhs.width == rhs.width, sourceLocation: sourceLocation)
            #expect(lhs.start == rhs.start, sourceLocation: sourceLocation)
            #expect(lhs.end == rhs.end, sourceLocation: sourceLocation)
        }
    }

    private func expectRangesEqual(
        _ actual: [LayoutLineRange],
        _ expected: [LayoutLineRange],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(actual.count == expected.count, sourceLocation: sourceLocation)
        for (lhs, rhs) in zip(actual, expected) {
            #expect(lhs.width == rhs.width, sourceLocation: sourceLocation)
            #expect(lhs.start == rhs.start, sourceLocation: sourceLocation)
            #expect(lhs.end == rhs.end, sourceLocation: sourceLocation)
        }
    }

    private func collectStreamedRanges(
        _ prepared: PreparedText,
        maxWidth: CGFloat,
        limit: Int
    ) -> [LayoutLineRange] {
        var ranges: [LayoutLineRange] = []
        var cursor = LayoutCursor.start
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
        maxWidth: CGFloat,
        limit: Int
    ) -> [LayoutLineRange] {
        var ranges: [LayoutLineRange] = []
        var cursor = LayoutCursor.start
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

    private func layoutLineTexts(
        _ text: String,
        joinersTakeNoAdvance: Bool = false,
        maxWidth: CGFloat,
        options: PrepareOptions = PrepareOptions()
    ) -> [String] {
        let prepared = makePreparedWithSegments(
            text,
            joinersTakeNoAdvance: joinersTakeNoAdvance,
            options: options
        )
        let result = layoutWithLines(prepared, maxWidth: maxWidth, lineHeight: lineHeight)
        expectLinesEqual(collectStreamedLines(prepared, maxWidth: maxWidth), result.lines)
        #expect(
            layout(
                makePrepared(text, joinersTakeNoAdvance: joinersTakeNoAdvance, options: options),
                maxWidth: maxWidth,
                lineHeight: lineHeight
            ).lineCount == result.lineCount
        )
        return result.lines.map(\.text)
    }

    // MARK: - Shared Public Contracts

    @Test("a ZWSP-only paragraph retains one line and its complete source range")
    func zwspOnlyParagraphRetainsOneLineAndSourceRange() {
        let cases: [(text: String, whiteSpace: WhiteSpaceMode, letterSpacing: CGFloat)] = [
            ("\u{200B}", .normal, 0),
            ("\u{200B}\u{200B}", .preWrap, -1),
            ("\u{200B}\u{200B}", .normal, 1),
        ]

        for entry in cases {
            let options = PrepareOptions(
                whiteSpace: entry.whiteSpace,
                letterSpacing: entry.letterSpacing
            )
            for width: CGFloat in [0, 100] {
                let prepared = makePreparedWithSegments(entry.text, options: options)
                let result = layoutWithLines(prepared, maxWidth: width, lineHeight: lineHeight)
                #expect(result.lineCount == 1)
                #expect(result.height == lineHeight)
                #expect(result.lines.count == 1)
                if let first = result.lines.first {
                    #expect(first.text == entry.text)
                    #expect(first.width == 0)
                    #expect(first.start == .start)
                    #expect(first.end == terminalCursor(prepared))
                }
                expectLinesEqual(collectStreamedLines(prepared, maxWidth: width), result.lines)
                #expect(
                    layout(makePrepared(entry.text, options: options), maxWidth: width, lineHeight: lineHeight)
                        .lineCount == 1
                )
            }
        }
    }

    @Test("a line's width leaves out the space it ends at")
    func lineWidthLeavesOutTrailingSpace() {
        let prepared = makePreparedWithSegments("hello world")
        let hello = widthOf("hello")
        let world = widthOf("world")
        #expect(widthOf("hello ") < 60)

        let result = layoutWithLines(prepared, maxWidth: 60, lineHeight: lineHeight)
        #expect(result.lines.map(\.width) == [hello, world])
        #expect(measureLineStats(prepared, maxWidth: 60).maxLineWidth == hello)
    }

    @Test("a range kept from a longer text builds only the text a shorter one holds")
    func rangeFromLongerTextMaterializesClampedToShorterText() {
        let before = makePreparedWithSegments("alpha beta gamma")
        let after = makePreparedWithSegments("alpha")
        for width in [widthOf("alpha beta"), CGFloat(1)] {
            var texts: [String] = []
            walkLineRanges(before, maxWidth: width) { range in
                texts.append(materializeLineRange(after, line: range).text)
            }
            let expected = width == 1
                ? "a|l|p|h|a" + String(repeating: "|", count: 9)
                : "alpha|"
            #expect(texts.joined(separator: "|") == expected)
        }
    }

    @Test("a range that ends at segment Int.max builds its text to the end")
    func rangeEndingAtIntMaxMaterializesToEnd() {
        let prepared = makePreparedWithSegments("alpha beta")
        for graphemeIndex in [0, 2] {
            let range = LayoutLineRange(
                width: 0,
                start: .start,
                end: LayoutCursor(segmentIndex: Int.max, graphemeIndex: graphemeIndex)
            )
            #expect(materializeLineRange(prepared, line: range).text == "alpha beta")
        }
    }

    @Test("a line API called once for a paragraph lays a NaN width out as an unbounded one")
    func nanMaxWidthLaysOutAsUnbounded() {
        let cases: [(text: String, options: PrepareOptions)] = [
            ("aaaa bbbb 中文字", PrepareOptions()),
            ("aaaa\u{0085}bbbb cccc", PrepareOptions()),
            ("aaaa bb\u{00AD}bb cccc", PrepareOptions()),
            ("aaaa bbbb cccc", PrepareOptions(letterSpacing: 1)),
            ("aaaa  \nbbbb\t\ncc  ", PrepareOptions(whiteSpace: .preWrap)),
        ]

        for entry in cases {
            let prepared = makePreparedWithSegments(entry.text, options: entry.options)
            let light = makePrepared(entry.text, options: entry.options)

            var unboundedRanges: [LayoutLineRange] = []
            let unboundedRangeCount = walkLineRanges(prepared, maxWidth: .infinity) { unboundedRanges.append($0) }
            let unboundedLayout = layout(light, maxWidth: .infinity, lineHeight: lineHeight)
            let unboundedLines = layoutWithLines(prepared, maxWidth: .infinity, lineHeight: lineHeight)
            let unboundedStats = measureLineStats(prepared, maxWidth: .infinity)

            var nanRanges: [LayoutLineRange] = []
            let nanRangeCount = walkLineRanges(prepared, maxWidth: .nan) { nanRanges.append($0) }
            let nanLayout = layout(light, maxWidth: .nan, lineHeight: lineHeight)
            let nanLines = layoutWithLines(prepared, maxWidth: .nan, lineHeight: lineHeight)
            let nanStats = measureLineStats(prepared, maxWidth: .nan)

            let expectedNewlineCount = entry.text.split(separator: "\n", omittingEmptySubsequences: false).count
            #expect(unboundedLayout.lineCount == expectedNewlineCount)
            #expect(nanLayout.lineCount == unboundedLayout.lineCount)
            #expect(nanLayout.height == unboundedLayout.height)
            #expect(nanLines.lineCount == unboundedLines.lineCount)
            #expect(nanLines.height == unboundedLines.height)
            expectLinesEqual(nanLines.lines, unboundedLines.lines)
            #expect(nanRangeCount == unboundedRangeCount)
            expectRangesEqual(nanRanges, unboundedRanges)
            #expect(nanStats == unboundedStats)
        }
    }

    @Test("the line streams take the width before the cursor and start at the first line without one")
    func lineStreamsTakeWidthBeforeCursorAndDefaultToStart() {
        let text = "a\tbb trans\u{00AD}atlantic 中文字 Superlongword of  spaces"
        for options in [PrepareOptions(), PrepareOptions(whiteSpace: .preWrap)] {
            let prepared = makePreparedWithSegments(text, options: options)
            for width: CGFloat in [0, 30, 60, 137.5, .infinity] {
                let expected = layoutWithLines(prepared, maxWidth: width, lineHeight: lineHeight).lines

                let defaultLine = layoutNextLine(prepared, maxWidth: width)
                let explicitLine = layoutNextLine(prepared, maxWidth: width, start: .start)
                #expect(defaultLine?.text == explicitLine?.text)
                #expect(defaultLine?.width == explicitLine?.width)
                #expect(defaultLine?.start == explicitLine?.start)
                #expect(defaultLine?.end == explicitLine?.end)

                let defaultRange = layoutNextLineRange(prepared, maxWidth: width)
                let explicitRange = layoutNextLineRange(prepared, maxWidth: width, start: .start)
                #expect(defaultRange?.width == explicitRange?.width)
                #expect(defaultRange?.start == explicitRange?.start)
                #expect(defaultRange?.end == explicitRange?.end)

                let streamed = collectStreamedLines(prepared, maxWidth: width)
                expectLinesEqual(streamed, expected)

                let limit = text.utf16.count + 1
                let ranges = collectStreamedRanges(prepared, maxWidth: width, limit: limit)
                let materialized = ranges.map { materializeLineRange(prepared, line: $0) }
                expectLinesEqual(materialized, expected)
            }
        }

        let simple = makePreparedWithSegments("one two three")
        let first = layoutNextLineRange(simple, maxWidth: 40)
        let second = layoutNextLineRange(simple, maxWidth: 40)
        #expect(first?.start == .start)
        #expect(second?.start == .start)
    }

    @Test("the line functions that return no text give the same lines from a prepare() handle")
    func noTextLineFunctionsMatchBetweenPrepareAndPrepareWithSegments() {
        let handleTexts = [
            "Just tried the new update and it's so much better, especially on older devices.",
            "这是一段中文文本，用于测试「文本布局」库。每个字符之间都可以断行。",
            "中」「中」中」 中。」、「中",
            "これはテキストレイアウトのテストです。パフォーマンスは非常に重要です。",
            "이것은 텍스트 레이아웃 라이브러리의 테스트입니다. 한국어 텍스트를 확인합니다.",
            "هذا النص باللغة العربية لاختبار دعم الاتجاه من اليمين إلى اليسار",
            "นี่คือข้อความทดสอบสำหรับไลบรารีจัดวางข้อความ ทดสอบการตัดคำภาษาไทย",
            "Great work! 👏👏👏 exactly what we needed 🎯 👩‍💻 🇯🇵 👍🏽",
            "trans\u{00AD}atlantic co\u{00AD}operation inter\u{00AD}nation\u{00AD}al\u{00AD}isation",
            "a\tbb\tccc\n\n  dd  \tee  \n",
            "see https://example.com/Tomato/Tomorrow?To=more or Superlongwordwithoutanyspaces",
            "aaaa\u{200C}bbbb\u{2060}cccc\u{200D}dddd ab\u{200B}cd\u{200B}ef",
            "中文\u{3000}\u{3000}中文 0123456789012345678901234567890",
            "aaaa\u{0085}bbbb cccc\u{2028}dddd",
            "Hello مرحبا שלום 你好 こんにちは 안녕하세요 สวัสดี",
            "",
            "   ",
        ]
        let optionSets: [PrepareOptions] = [
            PrepareOptions(),
            PrepareOptions(whiteSpace: .preWrap),
            PrepareOptions(wordBreak: .keepAll),
            PrepareOptions(letterSpacing: 2),
            PrepareOptions(whiteSpace: .preWrap, wordBreak: .keepAll, letterSpacing: -1),
        ]
        let widths: [CGFloat] = [0, 9, 28, 40, 85.5, 160, 320, .infinity]

        for text in handleTexts {
            let limit = text.utf16.count + 1
            for options in optionSets {
                let light = makePrepared(text, options: options)
                let withSegments = makePreparedWithSegments(text, options: options)
                #expect(measureNaturalWidth(light) == measureNaturalWidth(withSegments))

                for width in widths {
                    var lightWalked: [LayoutLineRange] = []
                    var segWalked: [LayoutLineRange] = []
                    let lightCount = walkLineRanges(light, maxWidth: width) { lightWalked.append($0) }
                    let segCount = walkLineRanges(withSegments, maxWidth: width) { segWalked.append($0) }
                    #expect(lightCount == segCount)
                    expectRangesEqual(lightWalked, segWalked)

                    let lightStream = collectStreamedRanges(light, maxWidth: width, limit: limit)
                    let segStream = collectStreamedRanges(withSegments, maxWidth: width, limit: limit)
                    expectRangesEqual(lightStream, segStream)

                    #expect(
                        measureLineStats(light, maxWidth: width)
                            == measureLineStats(withSegments, maxWidth: width)
                    )
                }
            }
        }
    }

    @Test("prepareWithSegments exposes matching segments, kinds, and widths")
    func preparedTextWithSegmentsExposesSegmentsKindsAndWidths() {
        let prepared = makePreparedWithSegments("hello world")
        #expect(prepared.segments == ["hello", " ", "world"])
        #expect(prepared.kinds == [.text, .space, .text])
        #expect(prepared.widths == [
            measurer.measureWidth("hello"),
            measurer.measureWidth(" "),
            measurer.measureWidth("world"),
        ])
    }

    @Test("emergency wrapping preserves complete graphemes inside continuous words")
    func emergencyWrappingPreservesCompleteGraphemes() {
        for cluster in ["e\u{0301}", "👩\u{200D}💻", "👍🏽", "क्ष"] {
            #expect(getSegmentGraphemes(cluster).count == 1)
            for text in [cluster, "a\(cluster)b"] {
                let prepared = makePreparedWithSegments(text)
                let lines = layoutWithLines(prepared, maxWidth: 1, lineHeight: lineHeight).lines
                #expect(lines.map(\.text) == getSegmentGraphemes(text))
                expectLinesEqual(collectStreamedLines(prepared, maxWidth: 1), lines)
            }
        }
    }

    @Test("public layout APIs agree across the multilingual corpus")
    func publicContractConsistencyAcrossCorpus() {
        let widths: [CGFloat] = [40, 100, 200, .infinity]
        for entry in TestCorpus.texts {
            let light = makePrepared(entry.text)
            let prepared = makePreparedWithSegments(entry.text)
            let limit = entry.text.utf16.count + 1
            let naturalWidth = measureNaturalWidth(prepared)
            let infiniteStats = measureLineStats(prepared, maxWidth: .infinity)
            #expect(naturalWidth >= infiniteStats.maxLineWidth - 1e-4)
            #expect(measureNaturalWidth(light) == naturalWidth)

            for width in widths {
                let lightLayout = layout(light, maxWidth: width, lineHeight: lineHeight)
                let richLayout = layoutWithLines(prepared, maxWidth: width, lineHeight: lineHeight)
                var walked: [LayoutLineRange] = []
                let walkCount = walkLineRanges(prepared, maxWidth: width) { walked.append($0) }
                let stats = measureLineStats(prepared, maxWidth: width)
                let streamed = collectStreamedLines(prepared, maxWidth: width)
                let streamedRanges = collectStreamedRanges(prepared, maxWidth: width, limit: limit)
                let materialized = streamedRanges.map { materializeLineRange(prepared, line: $0) }

                #expect(lightLayout.lineCount == richLayout.lineCount)
                #expect(lightLayout.height == richLayout.height)
                #expect(walkCount == richLayout.lineCount)
                #expect(stats.lineCount == richLayout.lineCount)
                let expectedMaxWidth = richLayout.lines.map(\.width).max() ?? 0
                expectClose(stats.maxLineWidth, expectedMaxWidth)
                expectLinesEqual(streamed, richLayout.lines)
                expectLinesEqual(materialized, richLayout.lines)
                expectRangesEqual(
                    walked,
                    richLayout.lines.map { LayoutLineRange(width: $0.width, start: $0.start, end: $0.end) }
                )
            }
        }
    }

    // MARK: - Whitespace, Glue, ZWSP, Soft Hyphen & Control Boundary Rules

    @Test("whitespace-only input stays empty in normal mode and visible in pre-wrap mode")
    func whitespaceOnlyInputModes() {
        let normal = makePrepared("  \t\n  ")
        let normalResult = layout(normal, maxWidth: 200, lineHeight: lineHeight)
        #expect(normalResult.lineCount == 0)
        #expect(normalResult.height == 0)

        let preWrap = makePrepared("   ", options: PrepareOptions(whiteSpace: .preWrap))
        let preWrapResult = layout(preWrap, maxWidth: 200, lineHeight: lineHeight)
        #expect(preWrapResult.lineCount == 1)
        #expect(preWrapResult.height == lineHeight)
    }

    @Test("collapses ordinary whitespace in normal mode and preserves spaces, tabs, and hard breaks in pre-wrap")
    func whitespaceNormalizationAndPreWrapSegments() {
        let collapsed = makePreparedWithSegments("  Hello\t \n  World  ")
        #expect(collapsed.segments == ["Hello", " ", "World"])

        let spaces = makePreparedWithSegments("  Hello   World  ", options: PrepareOptions(whiteSpace: .preWrap))
        #expect(spaces.segments == ["  ", "Hello", "   ", "World", "  "])
        #expect(spaces.kinds == [.preservedSpace, .text, .preservedSpace, .text, .preservedSpace])

        let lf = makePreparedWithSegments("Hello\nWorld", options: PrepareOptions(whiteSpace: .preWrap))
        #expect(lf.segments == ["Hello", "\n", "World"])
        #expect(lf.kinds == [.text, .hardBreak, .text])

        let crlf = makePreparedWithSegments("Hello\r\nWorld", options: PrepareOptions(whiteSpace: .preWrap))
        #expect(crlf.segments == ["Hello", "\n", "World"])
        #expect(crlf.kinds == [.text, .hardBreak, .text])

        let tab = makePreparedWithSegments("Hello\tWorld", options: PrepareOptions(whiteSpace: .preWrap))
        #expect(tab.segments == ["Hello", "\t", "World"])
        #expect(tab.kinds == [.text, .tab, .text])
    }

    @Test("NBSP, NNBSP, figure space, and WJ stay inside text segments and take emergency breaks")
    func nonBreakingSpacesAndJoiners() {
        let singleNbsp = makePreparedWithSegments("\u{00A0}")
        #expect(singleNbsp.segments == ["\u{00A0}"])
        #expect(layout(singleNbsp, maxWidth: 200, lineHeight: lineHeight).lineCount == 1)

        let run = makePreparedWithSegments("a \u{00A0}\u{202F}\u{2007} b")
        #expect(run.segments == ["a", " ", "\u{00A0}\u{202F}\u{2007}", " ", "b"])
        #expect(run.kinds == [.text, .space, .text, .space, .text])
        let runWidth = widthOf("\u{00A0}\u{202F}") + 0.1
        #expect(
            layoutWithLines(run, maxWidth: runWidth, lineHeight: lineHeight).lines.map(\.text)
                == ["a ", "\u{00A0}\u{202F}", "\u{2007} ", "b"]
        )
        #expect(layout(makePrepared("a \u{00A0}\u{202F}\u{2007} b"), maxWidth: runWidth, lineHeight: lineHeight).lineCount == 4)

        let figureWord = makePreparedWithSegments("tail\u{2007}word")
        #expect(figureWord.segments == ["tail\u{2007}word"])
        #expect(figureWord.kinds == [.text])
        let figureWidth = widthOf("tail\u{2007}w") + 0.1
        #expect(
            layoutWithLines(figureWord, maxWidth: figureWidth, lineHeight: lineHeight).lines.map(\.text)
                == ["tail\u{2007}w", "ord"]
        )

        for glued in ["Hello\u{00A0}world", "10\u{202F}000", "a\u{2007}\u{2007}b", "foo\u{2060}bar"] {
            let prepared = makePreparedWithSegments(glued)
            #expect(prepared.segments == [glued])
            #expect(prepared.kinds == [.text])
        }
    }

    @Test("treats zero-width spaces as explicit break opportunities")
    func zeroWidthSpaceCreatesBreakOpportunity() {
        let prepared = makePreparedWithSegments("alpha\u{200B}beta")
        #expect(prepared.segments == ["alpha", "\u{200B}", "beta"])
        #expect(prepared.kinds == [.text, .zeroWidthBreak, .text])

        let alphaWidth = CGFloat(prepared.widths[0])
        #expect(layout(prepared, maxWidth: alphaWidth + 0.1, lineHeight: lineHeight).lineCount == 2)
    }

    @Test("treats soft hyphens as discretionary break points")
    func softHyphenDiscretionaryBreakBehavior() {
        let prepared = makePreparedWithSegments("trans\u{00AD}atlantic")
        #expect(prepared.segments == ["trans", "\u{00AD}", "atlantic"])
        #expect(prepared.kinds == [.text, .softHyphen, .text])

        let wide = layoutWithLines(prepared, maxWidth: 200, lineHeight: lineHeight)
        #expect(wide.lineCount == 1)
        #expect(wide.lines.map(\.text) == ["transatlantic"])

        let prefixed = makePreparedWithSegments("foo trans\u{00AD}atlantic")
        let hyphenWidth = widthOf("-")
        let softBreakWidth = max(
            CGFloat(prefixed.widths[0] + prefixed.widths[1] + prefixed.widths[2]) + hyphenWidth,
            CGFloat(prefixed.widths[4])
        ) + 0.1
        let narrow = layoutWithLines(prefixed, maxWidth: softBreakWidth, lineHeight: lineHeight)
        #expect(narrow.lineCount == 2)
        #expect(narrow.lines.map(\.text) == ["foo trans-", "atlantic"])
        expectClose(
            narrow.lines[0].width,
            CGFloat(prefixed.widths[0] + prefixed.widths[1] + prefixed.widths[2]) + hyphenWidth
        )
        #expect(layout(prefixed, maxWidth: softBreakWidth, lineHeight: lineHeight).lineCount == narrow.lineCount)

        let cjk = makePreparedWithSegments("漢字\u{00AD}abc")
        let cjkWidth = widthOf("漢字") + 0.1
        #expect(layoutWithLines(cjk, maxWidth: cjkWidth, lineHeight: lineHeight).lines.map(\.text) == ["漢字", "abc"])
        #expect(collectStreamedLines(cjk, maxWidth: cjkWidth).map(\.text) == ["漢字", "abc"])
    }

    @Test("a line ends only where the break scan allows across soft hyphens, WJ, and controls")
    func lineEndsOnlyAtScanBreaks() {
        let sourceSliceTexts: (String, CGFloat) -> [String] = { text, width in
            let prepared = makePreparedWithSegments(text, joinersTakeNoAdvance: true)
            let result = layoutWithLines(prepared, maxWidth: width, lineHeight: lineHeight)
            expectLinesEqual(collectStreamedLines(prepared, maxWidth: width), result.lines)
            #expect(
                layout(makePrepared(text, joinersTakeNoAdvance: true), maxWidth: width, lineHeight: lineHeight)
                    .lineCount == result.lineCount
            )
            #expect(reconstructFromLineBoundaries(prepared, lines: result.lines) == prepared.segments.joined())
            return result.lines.map { slicePreparedText(prepared, start: $0.start, end: $0.end) }
        }

        // No break on either side of the soft hyphen before WJ, so the glue stays with WJ.
        #expect(sourceSliceTexts("a\u{00AD}\u{2060}b", 0) == ["a", "\u{00AD}\u{2060}", "b"])
        // With no break on the line, graphemes fill it across a control.
        #expect(sourceSliceTexts("ab\u{000B}cd", widthOf("ab\u{000B}c", joinersTakeNoAdvance: true) + 0.1) == ["ab\u{000B}c", "d"])
        // With a break on the line, the line returns to it instead of ending before the control.
        #expect(sourceSliceTexts("a\u{00AD}b\u{0080}b", widthOf("b\u{0080}", joinersTakeNoAdvance: true) + 0.1) == ["a\u{00AD}", "b\u{0080}", "b"])
    }

    @Test("U+0085 next-line control keeps glued content before it, breaks after it, and takes no letter spacing")
    func nelControlCharacterBehavior() {
        let text = "zz ab\u{00A0}\u{0085}\u{0085}cd \u{0085}ef"
        let prepared = makePreparedWithSegments(text)
        #expect(prepared.segments == ["zz", " ", "ab\u{00A0}", "\u{0085}", "\u{0085}", "cd", " ", "\u{0085}", "ef"])
        #expect(prepared.kinds == [.text, .space, .text, .control, .control, .text, .space, .control, .text])

        #expect(
            layoutLineTexts(text, maxWidth: widthOf("zz ab\u{00A0}") + 0.5)
                == ["zz ", "ab\u{00A0}\u{0085}\u{0085}", "cd \u{0085}ef"]
        )
        #expect(
            layoutLineTexts(text, maxWidth: widthOf("ab\u{00A0}") + 0.5)
                == ["zz ", "ab\u{00A0}", "\u{0085}\u{0085}", "cd ", "\u{0085}ef"]
        )

        let keepAll = makePreparedWithSegments(
            "zz ab\u{00A0}\u{0085}cd \u{6F22}\u{00A0}\u{0085}\u{5B57}",
            options: PrepareOptions(wordBreak: .keepAll)
        )
        #expect(keepAll.segments == ["zz", " ", "ab\u{00A0}", "\u{0085}", "cd", " ", "\u{6F22}\u{00A0}", "\u{0085}", "\u{5B57}"])
        #expect(keepAll.kinds == [.text, .space, .text, .control, .text, .space, .text, .control, .text])

        let aWidth = widthOf("a")
        let nelWidth = widthOf("\u{0085}")
        for spacing: CGFloat in [-1, 2] {
            let spacedOptions = PrepareOptions(letterSpacing: spacing)
            let naturalPrepared = makePreparedWithSegments("a\u{0085}\u{0085}b", options: spacedOptions)
            let natural = layoutWithLines(naturalPrepared, maxWidth: 1000, lineHeight: lineHeight).lines
            #expect(natural.map(\.text) == ["a\u{0085}\u{0085}b"])
            expectClose(natural[0].width, 2 * aWidth + 2 * nelWidth + 2 * spacing)

            let splitWidth = aWidth + nelWidth + spacing + 0.5
            let splitPrepared = makePreparedWithSegments("a\u{0085}\u{0085}b", options: spacedOptions)
            let split = layoutWithLines(splitPrepared, maxWidth: splitWidth, lineHeight: lineHeight).lines
            #expect(split.map(\.text) == ["a\u{0085}", "\u{0085}b"])
            for line in split {
                expectClose(line.width, aWidth + nelWidth + spacing)
            }
        }

        #expect(
            layoutLineTexts(
                "a\u{0085} b",
                maxWidth: nelWidth - 0.5,
                options: PrepareOptions(whiteSpace: .preWrap, letterSpacing: 1)
            ) == ["a", "\u{0085}", " ", "b"]
        )
    }

    // MARK: - Kinsoku, Punctuation, Dashes, Curly Quotes & Keep-All Rules

    @Test("CJK closing punctuation and nonstarters cannot start a line")
    func kinsokuClosingPunctuationAndNonstarters() {
        for close in ["\u{300D}", "\u{300F}", "\u{3011}", "\u{300B}", "\u{3009}", "\u{3015}", "\u{FF09}"] {
            #expect(makePreparedWithSegments("\u{6587}\(close)\u{6587}").segments == ["\u{6587}\(close)", "\u{6587}"])
        }
        #expect(makePreparedWithSegments("\u{B2E4}.\u{300D}\u{B77C}\u{ACE0}").segments == ["\u{B2E4}.\u{300D}", "\u{B77C}", "\u{ACE0}"])

        let followers = [
            "\u{301E}", "\u{301F}", "\u{FF3D}", "\u{FF5D}", "\u{FF60}",
            "\u{FF61}", "\u{FF63}", "\u{FF64}", "\u{301C}", "\u{303C}",
            "\u{309B}", "\u{309C}", "\u{30A0}", "\u{FF65}", "\u{3035}",
        ]
        for follower in followers {
            #expect(makePreparedWithSegments("\u{6587}\(follower)\u{6587}").segments == ["\u{6587}\(follower)", "\u{6587}"])
            #expect(makePreparedWithSegments("\u{6587}\u{300D}\(follower)\u{30A2}").segments == ["\u{6587}\u{300D}\(follower)", "\u{30A2}"])
        }

        #expect(makePreparedWithSegments("\u{6587}\u{30FD}\u{30A2}").segments == ["\u{6587}\u{30FD}", "\u{30A2}"])
        #expect(makePreparedWithSegments("中文，测试。").segments == ["中", "文，", "测", "试。"])
        #expect(makePreparedWithSegments("作者はさつき、「下人").segments == ["作", "者", "は", "さ", "つ", "き、", "「下", "人"])

        for sample in ["\u{20000}", "\u{2EBF0}", "\u{31350}", "\u{323B0}"] {
            #expect(makePreparedWithSegments("\(sample)\(sample)").segments == [sample, sample])
            #expect(makePreparedWithSegments("\(sample)。").segments == ["\(sample)。"])
        }
    }

    @Test("keeps opening punctuation attached to the following word")
    func openingPunctuationStaysAttached() {
        let textBefore = "aaaaaaaaaaaaaaaaaaa"
        for opener in ["¡", "¿", "‚", "„", "\u{2E18}"] {
            let prepared = makePreparedWithSegments("\(textBefore) \(opener)Wort")
            #expect(prepared.segments == [textBefore, " ", "\(opener)Wort"])

            let strandedWidth = widthOf("\(textBefore) \(opener)") + 0.1
            #expect(
                layoutWithLines(prepared, maxWidth: strandedWidth, lineHeight: lineHeight).lines.map(\.text)
                    == ["\(textBefore) ", "\(opener)Wort"]
            )
        }

        #expect(makePreparedWithSegments("서울(Seoul)과").segments == ["서", "울", "(Seoul)", "과"])
        #expect(makePreparedWithSegments("東京(Tokyo)と").segments == ["東", "京", "(Tokyo)", "と"])
        #expect(makePreparedWithSegments("北京(Beijing)和").segments == ["北", "京", "(Beijing)", "和"])
        #expect(makePreparedWithSegments("참조[1]와").segments == ["참", "조", "[1]", "와"])
        #expect(makePreparedWithSegments("AB(CD)").segments == ["AB(CD)"])
    }

    @Test("keeps text attached after ASCII punctuation following CJK text")
    func punctuationAfterCJKText() {
        let cases: [(text: String, expected: [String])] = [
            ("甲乙丙.first_week_voltage}户", ["甲", "乙", "丙.first_week_voltage}", "户"]),
            ("甲乙丙,1234户", ["甲", "乙", "丙,1234", "户"]),
            ("甲乙丙:first户", ["甲", "乙", "丙:first", "户"]),
            ("甲乙丙;first户", ["甲", "乙", "丙;first", "户"]),
            ("甲乙丙)first户", ["甲", "乙", "丙)first", "户"]),
            ("甲乙丙]first户", ["甲", "乙", "丙]first", "户"]),
            ("甲乙丙%first户", ["甲", "乙", "丙%first", "户"]),
            ("甲乙丙\"first户", ["甲", "乙", "丙\"first", "户"]),
            ("甲乙丙'first_week户", ["甲", "乙", "丙'first_week", "户"]),
            ("甲乙丙!first户", ["甲", "乙", "丙!first", "户"]),
            ("甲乙丙|first_week户", ["甲", "乙", "丙|first_week", "户"]),
            ("甲乙丙/first_week户", ["甲", "乙", "丙/first_week", "户"]),
            ("가나다.first", ["가", "나", "다.first"]),
            ("甲乙丙.foo-bar", ["甲", "乙", "丙.foo-", "bar"]),
            ("甲乙丙?first户", ["甲", "乙", "丙?", "first", "户"]),
            ("甲乙丙。first户", ["甲", "乙", "丙。", "first", "户"]),
        ]

        for entry in cases {
            #expect(makePreparedWithSegments(entry.text).segments == entry.expected)
        }

        let longJoined = makePreparedWithSegments("丙.first_week_voltage")
        let narrowWidth = widthOf("丙.first") + 0.1
        let lines = layoutWithLines(longJoined, maxWidth: narrowWidth, lineHeight: lineHeight).lines
        #expect(lines.count > 1)
        #expect(lines.map(\.text).joined() == "丙.first_week_voltage")
        expectLinesEqual(collectStreamedLines(longJoined, maxWidth: narrowWidth), lines)
    }

    @Test("dashes, hyphens, and URLs break at valid hyphen opportunities")
    func dashesHyphensAndURLWrapping() {
        let url = "https://alpha-beta-gamma-delta.example.test/path"
        let prepared = makePreparedWithSegments(url)
        #expect(prepared.segments == ["https://alpha-", "beta-", "gamma-", "delta.example.test/path"])

        let width = widthOf("https://alpha-bet") + 0.1
        let batched = layoutWithLines(prepared, maxWidth: width, lineHeight: lineHeight)
        #expect(batched.lines.first?.text == "https://alpha-")
        #expect(batched.lines.dropFirst().first?.text == "beta-gamma-")
        expectLinesEqual(collectStreamedLines(prepared, maxWidth: width), batched.lines)
        #expect(layout(prepared, maxWidth: width, lineHeight: lineHeight).lineCount == batched.lineCount)
        #expect(measureLineStats(prepared, maxWidth: width).lineCount == batched.lineCount)

        let unicodeDash = makePreparedWithSegments("https://alpha\u{2010}beta\u{2010}gamma.example.test/path")
        let unicodeWidth = widthOf("https://alpha\u{2010}b") + 0.1
        #expect(layoutWithLines(unicodeDash, maxWidth: unicodeWidth, lineHeight: lineHeight).lines.first?.text == "https://alpha\u{2010}")

        #expect(layoutLineTexts("x 10\u{2013}20\u{00AD}abcd", maxWidth: 58) == ["x 10\u{2013}", "20abcd"])
        #expect(makePreparedWithSegments("foo—bar").segments == ["foo", "—", "bar"])
        #expect(makePreparedWithSegments("window 7:00-9:00 only").segments == ["window", " ", "7:00-", "9:00", " ", "only"])
        #expect(makePreparedWithSegments("SSN 420-69-8008 filed").segments == ["SSN", " ", "420-", "69-", "8008", " ", "filed"])
        #expect(makePreparedWithSegments("00:00:00\u{FF0C}2025").segments == ["00:00:00\u{FF0C}", "2025"])
        #expect(makePreparedWithSegments("12:30\u{FF0C}b").segments == ["12:30\u{FF0C}", "b"])
    }

    @Test("curly quotes and brackets obey boundary attachment rules")
    func curlyQuotesAndBrackets() {
        #expect(makePreparedWithSegments("“Whenever").segments == ["“Whenever"])
        #expect(makePreparedWithSegments("“Take ’em downstairs").segments == ["“Take", " ", "’em", " ", "downstairs"])
        #expect(makePreparedWithSegments("invented, “‘George B. Wilson").segments == ["invented,", " ", "“‘George", " ", "B.", " ", "Wilson"])
        #expect(makePreparedWithSegments("“ hello").segments == ["“", " ", "hello"])
        #expect(makePreparedWithSegments("said \"hello\" there").segments == ["said", " ", "\"hello\"", " ", "there"])
        #expect(makePreparedWithSegments("((()").segments == ["((()"])
        #expect(makePreparedWithSegments("어.”라고").segments == ["어.”라", "고"])
        #expect(makePreparedWithSegments("中文””tail").segments == ["中", "文””tail"])

        let keepAll = PrepareOptions(wordBreak: .keepAll)
        #expect(makePreparedWithSegments("中文“漢字”中文", options: keepAll).segments == ["中文", "“漢字”", "中文"])
        #expect(makePreparedWithSegments("中文‘漢字’中文", options: keepAll).segments == ["中文", "‘漢字’", "中文"])
        #expect(makePreparedWithSegments("어.”라고", options: keepAll).segments == ["어.”라고"])
        #expect(makePreparedWithSegments("서울(한국)에서", options: keepAll).segments == ["서울", "(한국)", "에서"])
        #expect(makePreparedWithSegments("評価［★★］です", options: keepAll).segments == ["評価", "［★★］", "です"])
    }

    @Test("wordBreak keep-all groups CJK, Korean, Latin/digits, and iteration marks while respecting breaks")
    func wordBreakKeepAllRules() {
        let keepAll = PrepareOptions(wordBreak: .keepAll)

        #expect(makePreparedWithSegments("한국어테스트", options: keepAll).segments == ["한국어테스트"])
        #expect(makePreparedWithSegments("中文，测试。", options: keepAll).segments == ["中文，", "测试。"])
        let longHan = String(repeating: "漢", count: 256)
        #expect(makePreparedWithSegments(longHan, options: keepAll).segments == [longHan])

        for letter in ["\u{3005}", "\u{303C}", "\u{3035}", "\u{309D}", "\u{30FD}", "\u{30FC}"] {
            let text = "中文\(letter)中文"
            #expect(makePreparedWithSegments(text, options: keepAll).segments == [text])
        }
        #expect(makePreparedWithSegments("ラーメン", options: keepAll).segments == ["ラーメン"])

        for punctuation in ["\u{300D}", "\u{3001}", "\u{30FB}"] {
            #expect(makePreparedWithSegments("中文\(punctuation)中文", options: keepAll).segments == ["中文\(punctuation)", "中文"])
        }

        for letter in ["文", "\u{3005}", "\u{30FC}"] {
            #expect(makePreparedWithSegments("中文\(letter)「中文", options: keepAll).segments == ["中文\(letter)", "「中文"])
        }
        #expect(makePreparedWithSegments("中文¡漢字", options: keepAll).segments == ["中文", "¡漢字"])
        #expect(makePreparedWithSegments("中文文\u{3000}「中文", options: keepAll).segments == ["中文文\u{3000}", "「中文"])

        for mixed in [
            "abc日本語", "123日本語", "abc123日本語", "foo_bar日本語",
            "foo.bar日本語", "500円テスト", "日本語foo.bar", "foo\u{00A0}世界",
        ] {
            #expect(makePreparedWithSegments(mixed, options: keepAll).segments == [mixed])
        }

        #expect(makePreparedWithSegments("日本語foo-bar", options: keepAll).segments == ["日本語foo-", "bar"])
        #expect(makePreparedWithSegments("foo-bar日本語", options: keepAll).segments == ["foo-", "bar日本語"])
        #expect(makePreparedWithSegments("日本語foo—bar", options: keepAll).segments == ["日本語foo", "—", "bar"])
        #expect(makePreparedWithSegments("foo—bar日本語", options: keepAll).segments == ["foo", "—", "bar日本語"])
        #expect(makePreparedWithSegments("foo?bar日本語", options: keepAll).segments == ["foo?", "bar日本語"])

        #expect(makePreparedWithSegments("中文ไทย中文", options: keepAll).segments == ["中文", "ไทย", "中文"])
        #expect(makePreparedWithSegments("中文ไทยabc中文", options: keepAll).segments == ["中文", "ไทยabc中文"])

        let emergencyCases: [(text: String, expected: [String])] = [
            ("中文★、中文", ["中", "文", "★", "、", "中", "文"]),
            ("中文「★中文", ["中", "文", "「", "★", "中", "文"]),
        ]
        for entry in emergencyCases {
            let prepared = makePreparedWithSegments(entry.text, options: keepAll)
            #expect(
                layoutWithLines(prepared, maxWidth: 16.1, lineHeight: lineHeight).lines.map(\.text)
                    == entry.expected
            )
            #expect(
                layout(makePrepared(entry.text, options: keepAll), maxWidth: 16.1, lineHeight: lineHeight).lineCount
                    == entry.expected.count
            )
        }
    }
}
