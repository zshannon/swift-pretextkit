import CoreGraphics
import Foundation
import Testing

@testable import PretextKit

@Suite("Rich inline invariants", .serialized)
struct RichInlineTests {

    // MARK: - Fixtures & Helpers

    private let boldFont = makeTestFont(size: 16, name: "Helvetica-Bold")
    private let codeFont = makeTestFont(size: 12, name: "Courier")
    private let font = makeTestFont(size: 16, name: "Helvetica")
    private let largeFont = makeTestFont(size: 24, name: "Helvetica")
    private let lineHeight: CGFloat = 19
    private let quarterFont = makeTestFont(size: 0.25, name: "Helvetica")
    private let smallFont = makeTestFont(size: 12, name: "Helvetica")
    private let spaceFont = makeTestFont(size: 8, name: "Helvetica")
    private let tinyFont = makeTestFont(size: 0.5, name: "Helvetica")
    private let xlargeFont = makeTestFont(size: 32, name: "Helvetica")

    private func deterministicMeasurer(_ descriptor: FontDescriptor) -> any TextWidthMeasuring {
        DeterministicMeasurer(font: descriptor)
    }

    private func measureWidth(font: FontDescriptor, text: String) -> CGFloat {
        CGFloat(DeterministicMeasurer(font: font).measureWidth(text))
    }

    private func item(
        breakMode: RichInlineBreakMode = .normal,
        extraWidth: CGFloat = 0,
        font: FontDescriptor? = nil,
        letterSpacing: CGFloat = 0,
        text: String
    ) -> RichInlineEntry {
        .item(RichInlineItem(
            text: text,
            font: font ?? self.font,
            letterSpacing: letterSpacing,
            breakMode: breakMode,
            extraWidth: extraWidth
        ))
    }

    private func box(width: CGFloat) -> RichInlineEntry {
        .box(RichInlineBox(width: width))
    }

    private func prepareRich(
        entries: [RichInlineEntry],
        options: RichInlineOptions = RichInlineOptions()
    ) -> PreparedRichInline {
        prepareRichInline(entries, options: options, measurerFactory: deterministicMeasurer)
    }

    private func preparePlain(
        font: FontDescriptor? = nil,
        options: PrepareOptions = PrepareOptions(),
        text: String
    ) -> PreparedTextWithSegments {
        prepareWithSegments(
            text,
            font: font ?? self.font,
            options: options,
            measurerFactory: deterministicMeasurer
        )
    }

    private func isClose(
        _ lhs: CGFloat,
        _ rhs: CGFloat,
        tolerance: CGFloat = 1e-4
    ) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    private func trimTrailingSpaces(_ text: String) -> String {
        var scalars = text.unicodeScalars
        while let last = scalars.last, last == " " {
            scalars.removeLast()
        }
        return String(scalars)
    }

    private func trimTrailingSpaceAndInvisibles(_ text: String) -> String {
        var scalars = text.unicodeScalars
        while let last = scalars.last,
            last == " " || last == "\u{00AD}" || last == "\u{200B}"
        {
            scalars.removeLast()
        }
        return String(scalars)
    }

    private func utf16Slice(end: Int, start: Int, text: String) -> String {
        let utf16 = text.utf16
        let lo = min(max(start, 0), utf16.count)
        let hi = min(max(end, lo), utf16.count)
        let startIdx = utf16.index(utf16.startIndex, offsetBy: lo)
        let endIdx = utf16.index(utf16.startIndex, offsetBy: hi)
        return String(utf16[startIdx..<endIdx]) ?? ""
    }

    private func collectWalkedRanges(
        maxWidth: CGFloat,
        prepared: PreparedRichInline
    ) -> [RichInlineLineRange] {
        var ranges: [RichInlineLineRange] = []
        let count = walkRichInlineLineRanges(prepared, maxWidth: maxWidth) { range in
            ranges.append(range)
        }
        #expect(count == ranges.count)
        return ranges
    }

    private func collectStreamedRanges(
        limit: Int = 256,
        maxWidth: CGFloat,
        prepared: PreparedRichInline,
        start: RichInlineCursor = .start
    ) -> [RichInlineLineRange] {
        var ranges: [RichInlineLineRange] = []
        var cursor = start
        while let range = layoutNextRichInlineLineRange(prepared, maxWidth: maxWidth, start: cursor) {
            ranges.append(range)
            if ranges.count > limit {
                Issue.record("layoutNextRichInlineLineRange exceeded \(limit) lines at maxWidth=\(maxWidth)")
                break
            }
            cursor = range.end
        }
        return ranges
    }

    private func richLineTextsWithGaps(
        entries: [RichInlineEntry],
        maxWidth: CGFloat,
        options: RichInlineOptions = RichInlineOptions()
    ) -> [String] {
        let prepared = prepareRich(entries: entries, options: options)
        let ranges = collectWalkedRanges(maxWidth: maxWidth, prepared: prepared)
        let stats = measureRichInlineStats(prepared, maxWidth: maxWidth)
        #expect(stats.lineCount == ranges.count)
        return ranges.map { range in
            let line = materializeRichInlineLineRange(prepared, line: range)
            let joined = line.fragments.map { fragment in
                (fragment.gapItemIndex < 0 ? "" : " ") + fragment.text
            }.joined()
            return trimTrailingSpaces(joined)
        }
    }

    private func plainLineTexts(
        font: FontDescriptor? = nil,
        maxWidth: CGFloat,
        options: PrepareOptions = PrepareOptions(),
        text: String
    ) -> [String] {
        let prepared = preparePlain(font: font, options: options, text: text)
        return layoutWithLines(prepared, maxWidth: maxWidth, lineHeight: lineHeight)
            .lines
            .map { trimTrailingSpaces($0.text) }
    }

    private func normalizedCursor(_ cursor: RichInlineCursor, itemCount: Int) -> RichInlineCursor {
        cursor.itemIndex == itemCount
            ? RichInlineCursor(itemIndex: 1, segmentIndex: cursor.segmentIndex, graphemeIndex: cursor.graphemeIndex)
            : cursor
    }

    private struct WalkSnapshot: Equatable {
        let count: Int
        let lineCount: Int
        let lines: [RichInlineLine]
        let maxLineWidth: CGFloat
        let stream: [RichInlineLineRange]
    }

    private func snapshotParagraph(
        itemCount: Int,
        maxWidth: CGFloat,
        prepared: PreparedRichInline
    ) -> WalkSnapshot {
        var lines: [RichInlineLine] = []
        let count = walkRichInlineLineRanges(prepared, maxWidth: maxWidth) { range in
            let materialized = materializeRichInlineLineRange(prepared, line: range)
            lines.append(RichInlineLine(
                fragments: materialized.fragments,
                width: materialized.width,
                end: normalizedCursor(materialized.end, itemCount: itemCount)
            ))
        }
        var stream: [RichInlineLineRange] = []
        var cursor = RichInlineCursor.start
        while stream.count <= lines.count {
            guard let range = layoutNextRichInlineLineRange(prepared, maxWidth: maxWidth, start: cursor) else {
                break
            }
            stream.append(RichInlineLineRange(
                fragments: range.fragments,
                width: range.width,
                end: normalizedCursor(range.end, itemCount: itemCount)
            ))
            cursor = range.end
        }
        let stats = measureRichInlineStats(prepared, maxWidth: maxWidth)
        return WalkSnapshot(
            count: count,
            lineCount: stats.lineCount,
            lines: lines,
            maxLineWidth: stats.maxLineWidth,
            stream: stream
        )
    }

    // MARK: - 1. Boundary Trimming

    @Test("Rich boundary trimming preserves internal spaces and non-collapsible content")
    func boundaryTrimmingPreservesInternalSpacesAndNonCollapsibleContent() throws {
        let spaceWidth = measureWidth(font: font, text: " ")
        for boundary in [" ", "\t", "\n", "\u{000C}", "\r"] {
            let repeated = String(repeating: boundary, count: 64)
            let prepared = prepareRich(entries: [
                item(text: "\(boundary)A\(repeated)B\(boundary)"),
                item(text: ""),
                item(font: xlargeFont, text: boundary),
                item(text: "\u{00A0}C\u{00A0}"),
            ])
            let range = try #require(layoutNextRichInlineLineRange(prepared, maxWidth: .infinity))
            let line = materializeRichInlineLineRange(prepared, line: range)
            #expect(line.fragments.count == 2)
            #expect(line.fragments[0].itemIndex == 0)
            #expect(line.fragments[0].text == "A B")
            #expect(line.fragments[1].itemIndex == 3)
            #expect(line.fragments[1].text == "\u{00A0}C\u{00A0}")
            #expect(isClose(line.fragments[1].gapBefore, spaceWidth))
            #expect(range.end == RichInlineCursor(itemIndex: 4, segmentIndex: 0, graphemeIndex: 0))
        }
    }

    // MARK: - 2. Zero-Width Rich Item at Line End

    @Test("A whole zero-width rich item fits at the end of an exactly filled line")
    func zeroWidthRichItemFitsEndOfExactlyFilledLine() throws {
        let prepared = prepareRich(entries: [
            item(text: "A"),
            item(text: ""),
            item(text: "\u{200B}"),
        ])
        let widthA = measureWidth(font: font, text: "A")
        let line = try #require(layoutNextRichInlineLineRange(prepared, maxWidth: widthA))
        #expect(line.fragments.map(\.itemIndex) == [0, 2])
        #expect(line.end == RichInlineCursor(itemIndex: 3, segmentIndex: 0, graphemeIndex: 0))
        #expect(layoutNextRichInlineLineRange(prepared, maxWidth: 1, start: line.end) == nil)
        #expect(measureRichInlineStats(prepared, maxWidth: widthA).lineCount == 1)
    }

    // MARK: - 3. Single-Item vs Trailing Empty Item

    @Test("A paragraph of one item lays out identically with an empty item after it")
    func singleItemParagraphMatchesItemWithTrailingEmptyItem() {
        let widths: [CGFloat] = [-1, 0, 0.5, 1, 8, 12, 20, 37.5, 60, 1000, .infinity]
        let styles: [(RichInlineBreakMode, CGFloat)] = [(.normal, 0), (.never, 0), (.normal, 3)]

        func expectSame(
            font: FontDescriptor? = nil,
            letterSpacings: [CGFloat],
            options: RichInlineOptions = RichInlineOptions(),
            text: String
        ) {
            let itemFont = font ?? self.font
            for letterSpacing in letterSpacings {
                for (breakMode, extraWidth) in styles {
                    let firstEntry = item(
                        breakMode: breakMode,
                        extraWidth: extraWidth,
                        font: itemFont,
                        letterSpacing: letterSpacing,
                        text: text
                    )
                    let one = prepareRich(entries: [firstEntry], options: options)
                    let two = prepareRich(entries: [firstEntry, item(text: "")], options: options)
                    let whole = measureRichInlineStats(two, maxWidth: .infinity).maxLineWidth
                    for maxWidth in widths + [whole - 0.004] {
                        let s1 = snapshotParagraph(itemCount: 1, maxWidth: maxWidth, prepared: one)
                        let s2 = snapshotParagraph(itemCount: 2, maxWidth: maxWidth, prepared: two)
                        #expect(s1.count == s2.count)
                        #expect(s1.lineCount == s2.lineCount)
                        #expect(isClose(s1.maxLineWidth, s2.maxLineWidth))
                        #expect(s1.lines == s2.lines)
                        #expect(s1.stream == s2.stream)
                    }
                }
            }
        }

        let normalTexts = [
            "alpha beta gamma delta",
            "A B",
            "supercalifragilistic word",
            "\u{200B}ab cd",
            "ab\u{00AD}cd ef",
            " lead trail ",
            "\u{00AD}ab cd",
            " \u{200B}",
            "\u{00AD}",
        ]
        for text in normalTexts {
            expectSame(letterSpacings: [0, -6, -12, 2], text: text)
        }

        // Sub-1px font where widths under 1px break words.
        expectSame(font: tinyFont, letterSpacings: [0], text: "ab cd")

        // Pre-wrap texts with hard breaks, tabs, emoji, and spaces.
        let preWrapTexts = [
            "ab\ncd",
            "a\n\u{1F600}",
            "\nab\n\ncd\n",
            "ab\tcd ef",
            "\tab",
            "ab cd\t",
            "   ",
            "ab  cd",
        ]
        for text in preWrapTexts {
            expectSame(
                letterSpacings: [0, -6, -12, 2],
                options: RichInlineOptions(whiteSpace: .preWrap),
                text: text
            )
        }

        // Keep-all and soft-hyphen combinations.
        for text in [" \u{00AD} \u{00AD}中", " \u{00AD}\u{00AD}中文 中", "\u{00AD} \u{00AD}ab", "민수 씨 오늘"] {
            expectSame(letterSpacings: [0, -6, -12, 2], text: text)
            expectSame(
                letterSpacings: [0, -6, -12, 2],
                options: RichInlineOptions(wordBreak: .keepAll),
                text: text
            )
        }

        // A single text item matches plain prepareWithSegments + measureLineStats for non-negative letterSpacing.
        for text in normalTexts {
            for letterSpacing: CGFloat in [0, 2] {
                let one = prepareRich(entries: [item(letterSpacing: letterSpacing, text: text)])
                let plain = preparePlain(options: PrepareOptions(letterSpacing: letterSpacing), text: text)
                for maxWidth in widths {
                    let richStats = measureRichInlineStats(one, maxWidth: maxWidth)
                    let plainStats = measureLineStats(plain, maxWidth: maxWidth)
                    #expect(richStats.lineCount == plainStats.lineCount)
                    #expect(isClose(richStats.maxLineWidth, plainStats.maxLineWidth))
                }
            }
        }

        // Whole-line fit under negative letterSpacing: "A B" at -6 fits whole at 8px where plain text breaks.
        let whole = prepareRich(entries: [item(letterSpacing: -6, text: "A B")])
        #expect(measureRichInlineStats(whole, maxWidth: 8).lineCount == 1)
        #expect(measureLineStats(preparePlain(options: PrepareOptions(letterSpacing: -6), text: "A B"), maxWidth: 8).lineCount == 2)
    }

    // MARK: - 4. Sub-1px & Negative maxWidth

    @Test("Sub-1px maxWidth is handled exactly and negative maxWidth behaves as 0")
    func subOnePixelMaxWidthExactAndNegativeBehavesAsZero() {
        func lay(maxWidth: CGFloat, prepared: PreparedRichInline) -> [(String, CGFloat)] {
            var walked: [(String, CGFloat)] = []
            let count = walkRichInlineLineRanges(prepared, maxWidth: maxWidth) { range in
                let text = materializeRichInlineLineRange(prepared, line: range).fragments.map {
                    "\($0.gapItemIndex >= 0 ? " " : "")\($0.text)"
                }.joined()
                walked.append((text, range.width))
            }
            #expect(count == walked.count)

            var streamed: [(String, CGFloat)] = []
            var cursor = RichInlineCursor.start
            while let range = layoutNextRichInlineLineRange(prepared, maxWidth: maxWidth, start: cursor),
                streamed.count <= walked.count
            {
                let text = materializeRichInlineLineRange(prepared, line: range).fragments.map {
                    "\($0.gapItemIndex >= 0 ? " " : "")\($0.text)"
                }.joined()
                streamed.append((text, range.width))
                cursor = range.end
            }
            #expect(streamed.count == walked.count)
            for (s, w) in zip(streamed, walked) {
                #expect(s.0 == w.0)
                #expect(isClose(s.1, w.1))
            }

            let stats = measureRichInlineStats(prepared, maxWidth: maxWidth)
            #expect(stats.lineCount == walked.count)
            let expectedMax = walked.map(\.1).max() ?? 0
            #expect(isClose(stats.maxLineWidth, expectedMax))
            return walked
        }

        let cases: [(String, FontDescriptor, WhiteSpaceMode)] = [
            ("ab cd", tinyFont, .normal),
            ("ab cd", font, .normal),
            ("ab\u{00AD}cd\u{200B}ef", tinyFont, .normal),
            ("ab  cd \n e", tinyFont, .preWrap),
            ("   ", font, .preWrap),
        ]
        for (text, caseFont, ws) in cases {
            let one = prepareRich(entries: [item(font: caseFont, text: text)], options: RichInlineOptions(whiteSpace: ws))
            let plain = preparePlain(font: caseFont, options: PrepareOptions(whiteSpace: ws), text: text)
            for maxWidth: CGFloat in [-5, -0.5, 0, 0.2, 0.5, 0.7, 1, 1.4] {
                let richLines = lay(maxWidth: maxWidth, prepared: one)
                let plainLines = layoutWithLines(plain, maxWidth: maxWidth, lineHeight: lineHeight).lines
                #expect(richLines.count == plainLines.count)
                for (r, p) in zip(richLines, plainLines) {
                    #expect(r.0 == p.text)
                    #expect(isClose(r.1, p.width))
                }
            }
        }

        // In 0.5px font, a letter is 0.3px and a space is 0.165px.
        let words = prepareRich(entries: [item(font: tinyFont, text: "ab cd")])
        let atOne = lay(maxWidth: 1, prepared: words)
        #expect(atOne.map(\.0) == ["ab ", "cd"])
        #expect(isClose(atOne[0].1, 0.6))
        #expect(isClose(atOne[1].1, 0.6))
        for maxWidth: CGFloat in [0.5, 0.2, 0, -0.5, -5] {
            let lines = lay(maxWidth: maxWidth, prepared: words)
            #expect(lines.map(\.0) == ["a", "b ", "c", "d"])
            for line in lines {
                #expect(isClose(line.1, 0.3))
            }
        }

        // Multi-item 0.25px paragraph narrower than 1px (width 0.6825px).
        let items = prepareRich(entries: [
            item(font: quarterFont, text: "ab "),
            item(font: quarterFont, text: "cd"),
        ])
        let quarterOne = lay(maxWidth: 1, prepared: items)
        #expect(quarterOne.map(\.0) == ["ab cd"])
        #expect(isClose(quarterOne[0].1, 0.6825))
        let quarterHalf = lay(maxWidth: 0.5, prepared: items)
        #expect(quarterHalf.map(\.0) == ["ab", "cd"])
        #expect(isClose(quarterHalf[0].1, 0.3))
        #expect(isClose(quarterHalf[1].1, 0.3))
        for maxWidth: CGFloat in [0.2, 0, -0.5, -5] {
            let lines = lay(maxWidth: maxWidth, prepared: items)
            #expect(lines.map(\.0) == ["a", "b", "c", "d"])
            for line in lines {
                #expect(isClose(line.1, 0.15))
            }
        }

        // Pre-wrap line of only spaces hangs and caps width at max(0, maxWidth).
        let spaces = prepareRich(
            entries: [item(text: "  "), item(font: boldFont, text: " ")],
            options: RichInlineOptions(whiteSpace: .preWrap)
        )
        let spaceExpectations: [(CGFloat, CGFloat)] = [(1, 1), (0.5, 0.5), (0, 0), (-5, 0)]
        for (maxWidth, expectedWidth) in spaceExpectations {
            let lines = lay(maxWidth: maxWidth, prepared: spaces)
            #expect(lines.map(\.0) == ["   "])
            #expect(isClose(lines[0].1, expectedWidth))
        }

        // Negative maxWidth clamps to 0 for whole-line fit as well.
        let whole = prepareRich(entries: [item(letterSpacing: -14, text: "A B")])
        #expect(measureRichInlineStats(whole, maxWidth: .infinity).maxLineWidth == 0)
        for maxWidth: CGFloat in [0, -1, -5, -100] {
            #expect(lay(maxWidth: maxWidth, prepared: whole).count == 1)
        }
        #expect(layoutWithLines(preparePlain(options: PrepareOptions(letterSpacing: -14), text: "A B"), maxWidth: 0, lineHeight: lineHeight).lineCount == 2)
    }

    // MARK: - 5. Negative-Advance Overflow Guard

    @Test("A following negative-advance rich item cannot undo forced overflow")
    func followingNegativeAdvanceRichItemCannotUndoForcedOverflow() throws {
        let prepared = prepareRich(entries: [
            item(text: "A"),
            item(letterSpacing: -measureWidth(font: font, text: "B") - 1, text: "B"),
        ])
        let width = measureWidth(font: font, text: "A") - 0.02
        let first = try #require(layoutNextRichInlineLineRange(prepared, maxWidth: width))
        #expect(first.fragments.map(\.itemIndex) == [0])
        #expect(first.end == RichInlineCursor(itemIndex: 1, segmentIndex: 0, graphemeIndex: 0))
        #expect(measureRichInlineStats(prepared, maxWidth: width).lineCount == 2)
    }

    // MARK: - 6. Collapsed Whitespace Style & Gap Attribution

    @Test("Collapsed rich whitespace keeps the first space style even at nonpositive advance")
    func collapsedWhitespaceKeepsFirstSpaceStyleEvenAtNonpositiveAdvance() throws {
        let baseSpaceWidth = measureWidth(font: spaceFont, text: " ")
        for letterSpacing: CGFloat in [-5, -baseSpaceWidth, 1] {
            let source = preparePlain(
                font: spaceFont,
                options: PrepareOptions(whiteSpace: .preWrap, letterSpacing: letterSpacing),
                text: " "
            )
            let spaceRange = try #require(layoutNextLineRange(source, maxWidth: .infinity, start: .start))
            let spaceAdvance = baseSpaceWidth + letterSpacing
            #expect(isClose(spaceRange.width, max(0, spaceAdvance)))

            let prepared = prepareRich(entries: [
                item(text: "A"),
                item(font: spaceFont, letterSpacing: letterSpacing, text: " "),
                item(font: xlargeFont, letterSpacing: 3, text: " "),
                item(text: "B"),
            ])
            let line = try #require(layoutNextRichInlineLineRange(prepared, maxWidth: .infinity))
            #expect(line.fragments.map(\.itemIndex) == [0, 3])
            #expect(isClose(line.fragments[1].gapBefore, spaceAdvance))
            let expectedLineWidth = measureWidth(font: font, text: "A") + spaceAdvance + measureWidth(font: font, text: "B")
            #expect(isClose(line.width, expectedLineWidth))
        }
    }

    @Test("A rich fragment names the item whose collapsed whitespace made its gap")
    func fragmentGapItemIndexNamesCollapsedWhitespaceOrigin() throws {
        func gapItems(entries: [RichInlineEntry], maxWidth: CGFloat = .infinity) -> [[(Int, Int)]] {
            let prepared = prepareRich(entries: entries)
            return collectWalkedRanges(maxWidth: maxWidth, prepared: prepared).map { range in
                range.fragments.map { ($0.itemIndex, $0.gapItemIndex) }
            }
        }

        let cases: [([String], [(Int, Int)])] = [
            (["a", "b"], [(0, -1), (1, -1)]),
            (["a ", " b"], [(0, -1), (1, 0)]),
            (["a", " b"], [(0, -1), (1, 1)]),
            (["a", " ", "  ", "b"], [(0, -1), (3, 1)]),
            (["a ", "\t", "b"], [(0, -1), (2, 0)]),
            (["a", "", "\n b"], [(0, -1), (2, 2)]),
            (["a ", "\u{200B}", "b"], [(0, -1), (1, 0), (2, -1)]),
            (["a ", "\u{00AD}", " b"], [(0, -1), (1, 0), (2, 2)]),
        ]
        for (texts, expected) in cases {
            let actual = gapItems(entries: texts.map { item(text: $0) })
            #expect(actual.count == 1)
            #expect(actual[0].map(\.0) == expected.map(\.0))
            #expect(actual[0].map(\.1) == expected.map(\.1))
        }

        // Atomic item's own whitespace is trimmed inside its box, so it creates no inter-item gap.
        let atomicCases: [([RichInlineEntry], [(Int, Int)])] = [
            ([item(text: "Tag"), item(breakMode: .never, text: " @maya")], [(0, -1), (1, -1)]),
            ([item(breakMode: .never, text: "@maya "), item(text: "Tag")], [(0, -1), (1, -1)]),
            ([item(breakMode: .never, text: "@maya "), item(text: " Tag")], [(0, -1), (1, 1)]),
        ]
        for (entries, expected) in atomicCases {
            let actual = gapItems(entries: entries)
            #expect(actual.count == 1)
            #expect(actual[0].map(\.0) == expected.map(\.0))
            #expect(actual[0].map(\.1) == expected.map(\.1))
        }

        // A gap of zero or negative advance still names its item.
        let spaceWidth = measureWidth(font: font, text: " ")
        for letterSpacing: CGFloat in [-spaceWidth, -spaceWidth - 2] {
            let actual = gapItems(entries: [item(text: "A"), item(letterSpacing: letterSpacing, text: " B")])
            #expect(actual.count == 1)
            #expect(actual[0].map(\.0) == [0, 1])
            #expect(actual[0].map(\.1) == [-1, 1])
        }

        // A wrapped line's first fragment has no gap.
        let wrapped = gapItems(entries: [item(text: "A "), item(text: "B")], maxWidth: measureWidth(font: font, text: "A"))
        #expect(wrapped.count == 2)
        #expect(wrapped[0].map(\.0) == [0])
        #expect(wrapped[0].map(\.1) == [-1])
        #expect(wrapped[1].map(\.0) == [1])
        #expect(wrapped[1].map(\.1) == [-1])

        // Materialized fragments preserve gapItemIndex and gapBefore uses that item's font.
        let prepared = prepareRich(entries: [
            item(text: "Call"),
            item(font: codeFont, text: " make build"),
            item(text: " now"),
        ])
        let range = try #require(layoutNextRichInlineLineRange(prepared, maxWidth: .infinity))
        let materialized = materializeRichInlineLineRange(prepared, line: range)
        #expect(materialized.fragments.map(\.text) == ["Call", "make build", "now"])
        #expect(materialized.fragments.map(\.gapItemIndex) == [-1, 1, 2])
        #expect(isClose(range.fragments[1].gapBefore, measureWidth(font: codeFont, text: " ")))
    }

    // MARK: - 7. Single-Paragraph Breaking & Plain-Text Parity

    @Test("Rich items in one font lay out identically to plain text walkers on joined text")
    func richItemsInOneFontMatchPlainTextWalkersOnJoinedText() {
        let rows: [[String]] = [
            ["see", " \u{00AD}", "this word"],
            ["see", " \u{00AD}", "this", "word"],
            ["see", " \u{00AD}", " \u{00AD}"],
            ["see", " \u{00AD} ", "this word"],
            ["ab", " \u{00AD} \u{00AD}", "cd"],
            ["ab", " \u{00AD} ", "cd"],
            ["ab", " \u{00AD} \u{00AD}", ")x"],
            ["ab", " \u{00AD} \u{00AD}xyzw"],
            ["ab ", "\u{00AD}\u{200B}xyzw"],
            ["see\u{00AD}", " this word"],
            ["see ", "x", " this word"],
            ["\u{300D}", "\u{00AD} \u{00AD}", "ab"],
            ["the ", "inter", "na\u{00AD}tion\u{00AD}al"],
            ["al", "pha be", "ta gam", "ma del", "ta"],
            ["a\u{200B}", "b c", "\u{200B}d"],
            ["ab", "c\u{0085}d", "e f"],
        ]
        let widths: [CGFloat] = [1, 9, 17, 25, 33, 41, 49, 57, 65, 81, 97, .infinity]

        for parts in rows {
            let richPrepared = prepareRich(entries: parts.map { item(text: $0) })
            let plainPrepared = preparePlain(text: parts.joined())

            for maxWidth in widths {
                var plainLines: [(CGFloat, String)] = []
                walkLineRanges(plainPrepared, maxWidth: maxWidth) { range in
                    let line = materializeLineRange(plainPrepared, line: range)
                    plainLines.append((range.width, trimTrailingSpaceAndInvisibles(line.text)))
                }

                var richLines: [(CGFloat, String)] = []
                walkRichInlineLineRanges(richPrepared, maxWidth: maxWidth) { range in
                    let line = materializeRichInlineLineRange(richPrepared, line: range)
                    var sum: CGFloat = 0
                    var text = ""
                    for fragment in line.fragments {
                        sum += fragment.gapBefore + fragment.occupiedWidth
                        text += (fragment.gapBefore == 0 ? "" : " ") + fragment.text
                    }
                    #expect(isClose(range.width, max(0, sum), tolerance: 1e-3))
                    richLines.append((range.width, trimTrailingSpaceAndInvisibles(text)))
                }

                #expect(measureRichInlineStats(richPrepared, maxWidth: maxWidth).lineCount == richLines.count)
                #expect(richLines.count == plainLines.count)
                for (r, p) in zip(richLines, plainLines) {
                    #expect(r.1 == p.1)
                    #expect(isClose(r.0, p.0, tolerance: 1e-3))
                }
            }
        }
    }

    @Test("Single-paragraph breaking keeps punctuation and split words together across item boundaries")
    func singleParagraphBreakingMatchesJoinedTextAcrossItemBoundaries() {
        func expectMatchesJoined(maxWidth: CGFloat, parts: [String]) {
            let entries = parts.map { item(text: $0) }
            let richLines = richLineTextsWithGaps(entries: entries, maxWidth: maxWidth)
            let flatLines = plainLineTexts(maxWidth: maxWidth, text: parts.joined())
            #expect(richLines == flatLines)
        }

        let cases: [([String], CGFloat)] = [
            // Punctuation `,` at start of item stays with previous word "community,"
            (
                [
                    "Midjourney operates non-traditionally. Our features are suggested and prioritized by our ",
                    "community",
                    ", projects are led by engineers and the founder, and the team is strikingly small compared to the size of our community and ambitions.",
                ],
                258
            ),
            // Closing parenthesis `)` at start of item stays with previous word
            (["see (word", ") next"], measureWidth(font: font, text: "see (word") + 0.5),
            (["hello (alpha", ") beta"], measureWidth(font: font, text: "hello (alpha") + 0.5),
            // Word split across items wraps as one word
            (["Hello wor", "ld again"], 85),
            // Dictionary scripts (Thai, Lao, Myanmar) split across items
            (["\u{0E04}\u{0E27}\u{0E32}\u{0E21}\u{0E2A}\u{0E27}\u{0E22}\u{0E07}", "\u{0E32}\u{0E21}\u{0E02}\u{0E2D}\u{0E07}\u{0E18}\u{0E23}\u{0E23}\u{0E21}\u{0E0A}\u{0E32}\u{0E15}\u{0E34}"], 50),
            (["\u{0E9E}\u{0EB2}\u{0EAA}\u{0EB2}\u{0EA5}", "\u{0EB2}\u{0EA7}\u{0EC0}\u{0E9B}\u{0EB1}\u{0E99}\u{0E9E}\u{0EB2}\u{0EAA}\u{0EB2}"], 60),
            (["\u{0E9E}\u{0EB2}\u{0EAA}\u{0EB2}\u{0EA5}", "\u{0EB2}\u{0EA7}\u{0EC0}\u{0E9B}\u{0EB1}\u{0E99}\u{0E9E}\u{0EB2}\u{0EAA}\u{0EB2}"], 30),
            (["\u{1019}\u{103C}\u{1014}\u{103A}\u{1019}\u{102C}\u{1018}\u{102C}\u{101E}", "\u{102C}\u{101E}\u{100A}\u{103A}\u{101C}\u{103E}\u{1015}\u{101E}\u{1031}\u{102C}"], 100),
            // CJK kinsoku across item boundaries
            (["\u{4E2D}\u{6587}\u{4E2D}\u{6587}", "\u{3002}\u{65E5}\u{672C}\u{8A9E}"], 40),
            (["a xxxx", "\u{FF0C}b"], 54.5),
            // Soft hyphens across item boundaries
            (["foo ba", "r\u{00AD} baz"], 64),
            (["T", "po\u{00AD}d"], 28.8),
            (["u", "\u{00AD}zv", "uo"], 20),
            (["u", "\u{00AD}zv", "uo"], 28.8),
            (["nmdo", "\u{00AD}au", "o a"], 50),
            (["nmdo", "\u{00AD}au", "o a"], 57.6),
            // Quotes + emoji + CJK
            (["\u{4E2D}\u{6587}\u{201C}", "\u{1F60A}\u{201D}\u{4E2D}\u{6587}"], 44),
            // Thai inner breaks
            (["\u{0E2A}\u{0E27}\u{0E31}\u{0E2A}", "\u{0E2A}\u{0E27}\u{0E31}\u{0E2A}"], 48),
            (["\u{0E2D}\u{0E32}\u{0E2B}\u{0E32}\u{0E23}", "\u{0E2D}"], 32),
        ]

        for (parts, width) in cases {
            expectMatchesJoined(maxWidth: width, parts: parts)
        }

        // Explicit check: closing `)` moves with the preceding word rather than stranding on the next line.
        let parenWidth = measureWidth(font: font, text: "see (word") + 0.5
        let parenLines = richLineTextsWithGaps(
            entries: [item(text: "see (word"), item(text: ") next")],
            maxWidth: parenWidth
        )
        #expect(parenLines == ["see", "(word)", "next"])

        // Explicit check: split word wraps intact rather than splitting at the item boundary.
        let splitWordLines = richLineTextsWithGaps(
            entries: [item(text: "Hello wor"), item(text: "ld again")],
            maxWidth: 85
        )
        #expect(splitWordLines == ["Hello", "world", "again"])

        // ZWSP + newline + soft-hyphen combinations across widths.
        for width in stride(from: CGFloat(16), through: 72, by: 4) {
            expectMatchesJoined(maxWidth: width, parts: ["  cd", "\u{0E44}\u{0E17}\u{0E22}", "\u{200B}\u{4E2D}\u{200B}", "\u{00AD}", "-"])
            expectMatchesJoined(maxWidth: width, parts: ["ab\u{200B}", "\n\u{00AD}\nc", "d"])
            expectMatchesJoined(maxWidth: width, parts: ["ab\n", "\u{200B}cd"])
            expectMatchesJoined(maxWidth: width, parts: ["wor", "d", "\n", "\u{200B}n", "ext words"])
        }
    }

    // MARK: - 8. Zero & Negative Space Advances

    @Test("Rich ordinary break rights survive zero and negative space advances")
    func ordinaryBreakRightsSurviveZeroAndNegativeSpaceAdvances() throws {
        let spaceWidth = measureWidth(font: font, text: " ")
        let maxWidth = measureWidth(font: font, text: "AB")
        for gap: CGFloat in [-2, 0, 2] {
            let prepared = prepareRich(entries: [
                item(text: "A"),
                item(letterSpacing: gap - spaceWidth, text: " "),
                item(text: "BCDEF"),
            ])
            let first = try #require(layoutNextRichInlineLineRange(prepared, maxWidth: maxWidth))
            #expect(materializeRichInlineLineRange(prepared, line: first).fragments.map(\.text) == ["A"])
            #expect(first.end == RichInlineCursor(itemIndex: 2, segmentIndex: 0, graphemeIndex: 0))
        }
    }

    @Test("A signed rich gap retains the width deficit after forced overflow")
    func signedRichGapRetainsWidthDeficitAfterForcedOverflow() throws {
        let letterSpacing = -measureWidth(font: font, text: " ") - 2
        let prepared = prepareRich(entries: [
            item(letterSpacing: letterSpacing, text: "x "),
            item(letterSpacing: letterSpacing, text: "y"),
        ])
        let first = try #require(layoutNextRichInlineLineRange(prepared, maxWidth: 1))
        #expect(materializeRichInlineLineRange(prepared, line: first).fragments.map(\.text) == ["x"])
        let second = try #require(layoutNextRichInlineLineRange(prepared, maxWidth: 1, start: first.end))
        #expect(materializeRichInlineLineRange(prepared, line: second).fragments.map(\.text) == ["y"])
        #expect(second.fragments[0].gapBefore == 0)
    }

    // MARK: - 9. Letter Spacing

    @Test("letterSpacing works inside items, across styled boundaries, and leaves no gap after a box or chip")
    func letterSpacingInsideItemsAcrossBoundariesAndAfterObjects() throws {
        let spacing: CGFloat = 3

        // Inside a single item: terminal gap preserved.
        let single = prepareRich(entries: [item(letterSpacing: spacing, text: "AB")])
        let singleStats = measureRichInlineStats(single, maxWidth: 200)
        #expect(singleStats.lineCount == 1)
        #expect(isClose(singleStats.maxLineWidth, measureWidth(font: font, text: "AB") + spacing * 2))

        // Across styled item boundaries.
        let boundary = prepareRich(entries: [
            item(font: boldFont, letterSpacing: spacing, text: "A"),
            item(font: font, letterSpacing: spacing, text: "BC"),
        ])
        let firstItemWidth = measureWidth(font: boldFont, text: "A") + spacing
        let expectedBoundaryWidth =
            measureWidth(font: boldFont, text: "A")
            + measureWidth(font: font, text: "BC")
            + spacing * 3
        let boundaryStats = measureRichInlineStats(boundary, maxWidth: 200)
        #expect(boundaryStats.lineCount == 1)
        #expect(isClose(boundaryStats.maxLineWidth, expectedBoundaryWidth))

        let wrappedBoundary = try #require(layoutNextRichInlineLineRange(boundary, maxWidth: firstItemWidth + 0.1))
        #expect(wrappedBoundary.fragments.map(\.itemIndex) == [0])
        #expect(isClose(wrappedBoundary.width, firstItemWidth))

        // No letterSpacing gap after a RichInlineBox or atomic chip.
        let textEntry = item(letterSpacing: spacing, text: "CD")
        let chipEntry = item(breakMode: .never, text: "ab")
        let boxEntry = box(width: 10)
        let textWidth = measureWidth(font: font, text: "CD") + spacing * 2
        let chipWidth = measureWidth(font: font, text: "ab")

        let paragraphs: [([RichInlineEntry], [CGFloat])] = [
            ([chipEntry, textEntry], [chipWidth, textWidth]),
            ([boxEntry, boxEntry, textEntry], [10, 10, textWidth]),
            ([textEntry, boxEntry, textEntry, chipEntry], [textWidth, 10, textWidth, chipWidth]),
        ]
        for (entries, expectedWidths) in paragraphs {
            let prepared = prepareRich(entries: entries)
            let line = try #require(layoutNextRichInlineLineRange(prepared, maxWidth: 500))
            #expect(line.fragments.count == expectedWidths.count)
            for (fragment, expectedWidth) in zip(line.fragments, expectedWidths) {
                #expect(isClose(fragment.occupiedWidth, expectedWidth))
            }
            let totalWidth = expectedWidths.reduce(0, +)
            #expect(isClose(line.width, totalWidth))
            let stats = measureRichInlineStats(prepared, maxWidth: 500)
            #expect(stats.lineCount == 1)
            #expect(isClose(stats.maxLineWidth, line.width))
        }
    }

    // MARK: - 10. Line Starting After Removed Collapsible Space

    @Test("A rich line starts after the collapsible space its start removes")
    func richLineStartsAfterCollapsibleSpaceItRemoves() {
        for letterSpacing: CGFloat in [-1, -0.2, -0.08] {
            let width = measureWidth(font: font, text: "zz ab") + 5 * letterSpacing - letterSpacing / 2
            for parts in [["zz ", "ab cd"], ["zz ab cd"]] {
                let prepared = prepareRich(entries: parts.map {
                    item(letterSpacing: letterSpacing, text: $0)
                })
                let lines = collectWalkedRanges(maxWidth: width, prepared: prepared).map { range in
                    materializeRichInlineLineRange(prepared, line: range)
                        .fragments
                        .map(\.text)
                        .joined(separator: "|")
                }
                let flat = plainLineTexts(
                    maxWidth: width,
                    options: PrepareOptions(letterSpacing: letterSpacing),
                    text: parts.joined()
                )
                #expect(flat == ["zz ab", "cd"])
                #expect(lines == [parts.count == 1 ? "zz ab" : "zz|ab", "cd"])
            }
        }
    }

    // MARK: - 11. Atomic Items (`breakMode: .never`)

    @Test("Atomic items preserve extraWidth geometry and paint collapsed, trimmed text without soft hyphens")
    func atomicItemGeometryPreservedAndTextCollapsedTrimmedWithoutSoftHyphen() throws {
        // Styled atomic-item geometry preserved across walk, stats, and materialization.
        let boldSmall = makeTestFont(size: 12, name: "Helvetica-Bold")
        let prepared = prepareRich(entries: [
            item(text: "Ship "),
            item(breakMode: .never, extraWidth: 18, font: boldSmall, text: "@maya"),
            item(text: "'s rich note wraps cleanly"),
        ])
        let ranges = collectWalkedRanges(maxWidth: 120, prepared: prepared)
        let stats = measureRichInlineStats(prepared, maxWidth: 120)
        #expect(stats.lineCount == ranges.count)
        let maxRangeWidth = ranges.map(\.width).max() ?? 0
        #expect(isClose(stats.maxLineWidth, maxRangeWidth))

        for range in ranges {
            let line = materializeRichInlineLineRange(prepared, line: range)
            #expect(isClose(line.width, range.width))
            #expect(line.end == range.end)
            #expect(line.fragments.count == range.fragments.count)
            for (materialized, raw) in zip(line.fragments, range.fragments) {
                #expect(materialized.itemIndex == raw.itemIndex)
                #expect(isClose(materialized.gapBefore, raw.gapBefore))
                #expect(materialized.gapItemIndex == raw.gapItemIndex)
                #expect(isClose(materialized.occupiedWidth, raw.occupiedWidth))
            }
        }

        // Atomic item text has whitespace collapsed/trimmed and soft hyphens stripped in both modes.
        let samples: [(String, String)] = [
            ("co\u{00AD}op\u{00AD}er\u{00AD}ate", "cooperate"),
            ("\u{00AD}ab\u{00AD}", "ab"),
            ("a\u{00AD} b", "a b"),
            (" a \n b ", "a b"),
            ("a\u{200B}b", "a\u{200B}b"),
        ]
        for whiteSpace in [WhiteSpaceMode.normal, .preWrap] {
            for (rawText, expectedText) in samples {
                let flow = prepareRich(
                    entries: [item(text: "ab "), item(breakMode: .never, text: rawText)],
                    options: RichInlineOptions(whiteSpace: whiteSpace)
                )
                let range = try #require(layoutNextRichInlineLineRange(flow, maxWidth: .infinity))
                let line = materializeRichInlineLineRange(flow, line: range)
                #expect(line.fragments.count == 2)
                #expect(line.fragments[1].text == expectedText)
            }
        }
    }

    @Test("Whitespace-only atomic item becomes a box of extraWidth and empty atomic item is dropped")
    func whitespaceOnlyAtomicItemBecomesBoxOfExtraWidthAndEmptyAtomicItemDropped() {
        let ab = measureWidth(font: font, text: "ab")

        struct FragmentInfo: Equatable {
            let itemIndex: Int
            let sourceEnd: Int
            let sourceStart: Int
            let text: String
            let width: CGFloat
        }

        func layoutInfo(
            entries: [RichInlineEntry],
            maxWidth: CGFloat,
            whiteSpace: WhiteSpaceMode
        ) -> [[FragmentInfo]] {
            let prepared = prepareRich(entries: entries, options: RichInlineOptions(whiteSpace: whiteSpace))
            let ranges = collectWalkedRanges(maxWidth: maxWidth, prepared: prepared)
            #expect(measureRichInlineStats(prepared, maxWidth: maxWidth).lineCount == ranges.count)
            return ranges.map { range in
                materializeRichInlineLineRange(prepared, line: range).fragments.map {
                    FragmentInfo(
                        itemIndex: $0.itemIndex,
                        sourceEnd: $0.sourceEnd,
                        sourceStart: $0.sourceStart,
                        text: $0.text,
                        width: $0.occupiedWidth
                    )
                }
            }
        }

        for whiteSpace in [WhiteSpaceMode.normal, .preWrap] {
            for text in ["  ", "\n"] {
                let entries = [
                    item(text: "ab"),
                    item(breakMode: .never, extraWidth: 10, text: text),
                    item(text: "cd"),
                ]
                let expectedChip = FragmentInfo(
                    itemIndex: 1,
                    sourceEnd: text.utf16.count,
                    sourceStart: text.utf16.count,
                    text: "",
                    width: 10
                )
                let expectedAb = FragmentInfo(itemIndex: 0, sourceEnd: 2, sourceStart: 0, text: "ab", width: ab)
                let expectedCd = FragmentInfo(itemIndex: 2, sourceEnd: 2, sourceStart: 0, text: "cd", width: ab)

                let allOne = layoutInfo(entries: entries, maxWidth: .infinity, whiteSpace: whiteSpace)
                #expect(allOne.count == 1)
                #expect(allOne[0].count == 3)
                #expect(allOne[0][0].itemIndex == expectedAb.itemIndex && allOne[0][0].text == "ab" && isClose(allOne[0][0].width, ab))
                #expect(allOne[0][1].itemIndex == expectedChip.itemIndex && allOne[0][1].text == "" && isClose(allOne[0][1].width, 10))
                #expect(allOne[0][1].sourceStart == text.utf16.count && allOne[0][1].sourceEnd == text.utf16.count)
                #expect(allOne[0][2].itemIndex == expectedCd.itemIndex && allOne[0][2].text == "cd" && isClose(allOne[0][2].width, ab))

                let stats = measureRichInlineStats(
                    prepareRich(entries: entries, options: RichInlineOptions(whiteSpace: whiteSpace)),
                    maxWidth: .infinity
                )
                #expect(isClose(stats.maxLineWidth, 2 * ab + 10))

                // Breaks after the whitespace-only atomic item at ab + 10.
                let twoLines = layoutInfo(entries: entries, maxWidth: ab + 10, whiteSpace: whiteSpace)
                #expect(twoLines.map { $0.map(\.itemIndex) } == [[0, 1], [2]])

                // Breaks on both sides at ab + 9.
                let threeLines = layoutInfo(entries: entries, maxWidth: ab + 9, whiteSpace: whiteSpace)
                #expect(threeLines.map { $0.map(\.itemIndex) } == [[0], [1], [2]])
                #expect(isClose(threeLines[1][0].width, 10))
            }

            // Empty text atomic items (with or without extraWidth) are dropped completely.
            let hidden = [
                item(text: "ab"),
                item(breakMode: .never, text: ""),
                item(breakMode: .never, extraWidth: 10, text: ""),
                item(text: "cd"),
            ]
            let hiddenLines = layoutInfo(entries: hidden, maxWidth: .infinity, whiteSpace: whiteSpace)
            #expect(hiddenLines.count == 1)
            #expect(hiddenLines[0].map(\.itemIndex) == [0, 3])
            #expect(hiddenLines[0].map(\.text) == ["ab", "cd"])
            #expect(isClose(
                measureRichInlineStats(
                    prepareRich(entries: hidden, options: RichInlineOptions(whiteSpace: whiteSpace)),
                    maxWidth: .infinity
                ).maxLineWidth,
                2 * ab
            ))
            #expect(layoutInfo(entries: hidden, maxWidth: 2 * ab, whiteSpace: whiteSpace).count == 1)
            #expect(layoutInfo(
                entries: [item(breakMode: .never, extraWidth: 10, text: "")],
                maxWidth: .infinity,
                whiteSpace: whiteSpace
            ).isEmpty)
        }
    }

    // MARK: - 12. Forced-Progress Overflow & Split CJK

    @Test("Item boundaries do not accept forced-progress overflow and split CJK stays within line width")
    func itemBoundariesDoNotAcceptForcedProgressOverflowAndSplitCJKStaysInsideWidth() {
        let maxWidthA = measureWidth(font: font, text: "A") + 1
        let latinPrepared = prepareRich(entries: [item(text: "A"), item(text: "C"), item(text: "D")])
        let latinWidths = collectWalkedRanges(maxWidth: maxWidthA, prepared: latinPrepared).map(\.width)
        let expectedLatin = [
            measureWidth(font: font, text: "A"),
            measureWidth(font: font, text: "C"),
            measureWidth(font: font, text: "D"),
        ]
        #expect(latinWidths.count == expectedLatin.count)
        for (actual, expected) in zip(latinWidths, expectedLatin) {
            #expect(isClose(actual, expected))
        }
        let latinStats = measureRichInlineStats(latinPrepared, maxWidth: maxWidthA)
        #expect(latinStats.lineCount == latinWidths.count)
        #expect(isClose(latinStats.maxLineWidth, latinWidths.max() ?? 0))

        let maxWidthCJK = measureWidth(font: font, text: "中") + 1
        let cjkPrepared = prepareRich(entries: [item(text: "中"), item(text: "国 "), item(text: "文")])
        let cjkWidths = collectWalkedRanges(maxWidth: maxWidthCJK, prepared: cjkPrepared).map { range in
            materializeRichInlineLineRange(cjkPrepared, line: range).width
        }
        let expectedCJK = [
            measureWidth(font: font, text: "中"),
            measureWidth(font: font, text: "国"),
            measureWidth(font: font, text: "文"),
        ]
        #expect(cjkWidths.count == expectedCJK.count)
        for (actual, expected) in zip(cjkWidths, expectedCJK) {
            #expect(isClose(actual, expected))
        }
        let cjkStats = measureRichInlineStats(cjkPrepared, maxWidth: maxWidthCJK)
        #expect(cjkStats.lineCount == cjkWidths.count)
        #expect(isClose(cjkStats.maxLineWidth, cjkWidths.max() ?? 0))
    }

    // MARK: - 13. Fit-Epsilon Consistency

    @Test("Rich line counts do not jump where an item fits within the 0.005 fit epsilon")
    func fitEpsilonConsistencyAcrossWordsAndAtomicItems() {
        let epsilon = CGFloat(lineFitEpsilon)
        #expect(isClose(epsilon, 0.005, tolerance: 1e-6))

        func verifiedLineTexts(maxWidth: CGFloat, prepared: PreparedRichInline) -> [String] {
            let streamed = collectStreamedRanges(limit: 24, maxWidth: maxWidth, prepared: prepared)
            let walked = collectWalkedRanges(maxWidth: maxWidth, prepared: prepared)
            #expect(walked == streamed)
            let stats = measureRichInlineStats(prepared, maxWidth: maxWidth)
            #expect(stats.lineCount == streamed.count)
            #expect(isClose(stats.maxLineWidth, streamed.map(\.width).max() ?? 0))
            return streamed.map { range in
                let joined = materializeRichInlineLineRange(prepared, line: range).fragments.map {
                    ($0.gapItemIndex < 0 ? "" : " ") + $0.text
                }.joined()
                return trimTrailingSpaces(joined)
            }
        }

        let words = prepareRich(entries: [
            item(text: "Is that "),
            item(font: boldFont, text: "on the roadmap?"),
        ])
        let wider = measureWidth(font: font, text: "Is that on the") - epsilon / 2
        #expect(verifiedLineTexts(maxWidth: wider - 0.1, prepared: words) == ["Is that on", "the roadmap?"])
        #expect(verifiedLineTexts(maxWidth: wider, prepared: words) == ["Is that on the", "roadmap?"])

        let chip = prepareRich(entries: [
            item(text: "Tag "),
            item(breakMode: .never, extraWidth: 18, text: "@maya"),
        ])
        let chipFit = measureWidth(font: font, text: "Tag @maya") + 18 - epsilon / 2
        #expect(verifiedLineTexts(maxWidth: chipFit, prepared: chip) == ["Tag @maya"])
    }

    // MARK: - 14. Soft Hyphens Across Items

    @Test("Soft hyphen spanning or ending an item draws and counts a hyphen when breaking there")
    func softHyphenSpanningAndEndingItemsDrawsAndCountsHyphenOnBreak() throws {
        // Soft hyphen ending an item: invisible when unwrapped, visible + counted when broken.
        let endingHyphen = prepareRich(entries: [item(text: "co\u{00AD}"), item(text: "op")])
        let wideRange = try #require(layoutNextRichInlineLineRange(endingHyphen, maxWidth: 500))
        let wideLine = materializeRichInlineLineRange(endingHyphen, line: wideRange)
        #expect(wideLine.fragments.map(\.text) == ["co", "op"])
        #expect(isClose(wideLine.width, measureWidth(font: font, text: "coop")))

        let hyphenBreakWidth = measureWidth(font: font, text: "co-")
        let brokenRanges = collectWalkedRanges(maxWidth: hyphenBreakWidth, prepared: endingHyphen)
        try #require(brokenRanges.count == 2)
        #expect(collectStreamedRanges(maxWidth: hyphenBreakWidth, prepared: endingHyphen) == brokenRanges)
        let endingStats = measureRichInlineStats(endingHyphen, maxWidth: hyphenBreakWidth)
        #expect(endingStats.lineCount == 2)
        #expect(isClose(
            endingStats.maxLineWidth,
            max(measureWidth(font: font, text: "co-"), measureWidth(font: font, text: "op"))
        ))
        let firstBroken = materializeRichInlineLineRange(endingHyphen, line: brokenRanges[0])
        let secondBroken = materializeRichInlineLineRange(endingHyphen, line: brokenRanges[1])
        #expect(firstBroken.fragments.map(\.text) == ["co-"])
        #expect(firstBroken.fragments.map(\.itemIndex) == [0])
        #expect(isClose(firstBroken.width, measureWidth(font: font, text: "co-")))
        try #require(firstBroken.fragments.count == 1)
        #expect(isClose(firstBroken.fragments[0].occupiedWidth, measureWidth(font: font, text: "co-")))
        #expect(secondBroken.fragments.map(\.text) == ["op"])
        #expect(secondBroken.fragments.map(\.itemIndex) == [1])
        #expect(isClose(secondBroken.width, measureWidth(font: font, text: "op")))
        try #require(secondBroken.fragments.count == 1)
        #expect(isClose(secondBroken.fragments[0].occupiedWidth, measureWidth(font: font, text: "op")))

        // Soft hyphen starting the next item: hyphen painted on break and width counted.
        let startingHyphen = prepareRich(entries: [item(text: "ab"), item(text: "\u{00AD}cd")])
        let abHyphenWidth = measureWidth(font: font, text: "ab-")
        let startBroken = collectWalkedRanges(maxWidth: abHyphenWidth, prepared: startingHyphen)
        try #require(startBroken.count == 2)
        #expect(collectStreamedRanges(maxWidth: abHyphenWidth, prepared: startingHyphen) == startBroken)
        let startStats = measureRichInlineStats(startingHyphen, maxWidth: abHyphenWidth)
        #expect(startStats.lineCount == 2)
        #expect(isClose(
            startStats.maxLineWidth,
            max(measureWidth(font: font, text: "ab-"), measureWidth(font: font, text: "cd"))
        ))
        let startFirst = materializeRichInlineLineRange(startingHyphen, line: startBroken[0])
        let startSecond = materializeRichInlineLineRange(startingHyphen, line: startBroken[1])
        #expect(startFirst.fragments.map(\.text) == ["ab", "-"])
        #expect(startFirst.fragments.map(\.itemIndex) == [0, 1])
        try #require(startFirst.fragments.count == 2)
        #expect(isClose(startFirst.fragments[0].occupiedWidth, measureWidth(font: font, text: "ab")))
        #expect(isClose(startFirst.fragments[1].occupiedWidth, measureWidth(font: font, text: "-")))
        #expect(isClose(startFirst.width, measureWidth(font: font, text: "ab-")))
        #expect(startSecond.fragments.map(\.text) == ["cd"])
        #expect(startSecond.fragments.map(\.itemIndex) == [1])
        #expect(isClose(startSecond.width, measureWidth(font: font, text: "cd")))
        try #require(startSecond.fragments.count == 1)
        #expect(isClose(startSecond.fragments[0].occupiedWidth, measureWidth(font: font, text: "cd")))

        // Unfit-hyphen retreat consistency across split items, spaces, and atomic chips.
        let split = [item(font: smallFont, text: "T"), item(text: "po\u{00AD}d")]
        let poFits = measureWidth(font: smallFont, text: "T") + measureWidth(font: font, text: "po")
        #expect(richLineTextsWithGaps(entries: split, maxWidth: poFits - 0.1) == ["Tp", "od"])
        #expect(richLineTextsWithGaps(entries: split, maxWidth: poFits) == ["Tpo-", "d"])
        #expect(richLineTextsWithGaps(entries: [item(text: "T"), item(text: "p\u{00AD}d")], maxWidth: 12) == ["T", "p-", "d"])

        // Retreats to space break before item, whichever item holds the space, matching plain text.
        let aPoWidth = measureWidth(font: font, text: "a po") + 0.1
        #expect(richLineTextsWithGaps(entries: [item(text: "a "), item(text: "po\u{00AD}d")], maxWidth: aPoWidth) == ["a", "pod"])
        #expect(richLineTextsWithGaps(entries: [item(text: "a"), item(text: " po\u{00AD}d")], maxWidth: aPoWidth) == ["a", "pod"])
        #expect(plainLineTexts(maxWidth: aPoWidth, text: "a po\u{00AD}d") == ["a", "pod"])

        // Soft hyphen right after an atomic item breaks with hyphen when it fits, else retreats before it.
        let afterChip = [item(text: "ab "), item(breakMode: .never, text: "xy"), item(text: "\u{00AD}cd ef")]
        let chipHyphenFits = measureWidth(font: font, text: "xy-")
        #expect(richLineTextsWithGaps(entries: afterChip, maxWidth: chipHyphenFits - 0.1) == ["ab", "xy", "cd", "ef"])
        #expect(richLineTextsWithGaps(entries: afterChip, maxWidth: chipHyphenFits) == ["ab", "xy-", "cd", "ef"])

        // Soft hyphen ending an item before an atomic item needs room for its hyphen and retreats to space.
        let beforeChip = [item(text: "ab cd\u{00AD}"), item(breakMode: .never, text: "xyz")]
        let bareWidth = measureWidth(font: font, text: "ab cd") + 0.1
        #expect(richLineTextsWithGaps(entries: beforeChip, maxWidth: bareWidth) == ["ab", "cd-", "xyz"])
    }

    // MARK: - 15. Kinsoku Emergency Breaks

    @Test("Rich item boundaries keep their breaks while kinsoku units take emergency breaks")
    func kinsokuUnitsTakeEmergencyBreaksWhileItemBoundariesKeepBreaks() {
        func richLines(maxWidth: CGFloat, parts: [String]) -> [String] {
            let prepared = prepareRich(entries: parts.map { item(text: $0) })
            let ranges = collectWalkedRanges(maxWidth: maxWidth, prepared: prepared)
            #expect(measureRichInlineStats(prepared, maxWidth: maxWidth).lineCount == ranges.count)
            return ranges.map {
                materializeRichInlineLineRange(prepared, line: $0).fragments.map(\.text).joined()
            }
        }

        let hanPeriod = measureWidth(font: font, text: "漢。")
        let ziPeriod = measureWidth(font: font, text: "字。")
        let zi = measureWidth(font: font, text: "字")
        #expect(richLines(maxWidth: hanPeriod + 0.1, parts: ["漢", "。字"]) == ["漢。", "字"])
        #expect(richLines(maxWidth: hanPeriod - 0.1, parts: ["漢", "。字"]) == ["漢", "。", "字"])
        #expect(richLines(maxWidth: ziPeriod + 0.1, parts: ["漢", "字。字"]) == ["漢", "字。", "字"])
        #expect(richLines(maxWidth: zi + 0.1, parts: ["漢", "字。字"]) == ["漢", "字", "。", "字"])
    }

    // MARK: - 16. `wordBreak: .keepAll`

    @Test("Rich items under keep-all break identically to joined text and respect atomic chips")
    func keepAllAcrossRichItemsMatchesJoinedText() {
        let wide = measureWidth(font: font, text: "\u{4E2D}")
        let boldSmall = makeTestFont(size: 12, name: "Helvetica-Bold")

        let korean = [
            item(text: "\u{BBFC}\u{C218} \u{C528}, \u{C624}\u{B298} "),
            item(font: boldFont, text: "\u{D68C}\u{C758}"),
            item(text: "\u{B294} \u{C138}\u{C2DC}\u{C5D0} \u{C2DC}\u{C791}\u{D569}\u{B2C8}\u{B2E4}"),
        ]
        let chinese = [
            item(text: "\u{4E2D}\u{6587}\u{5B57}"),
            item(font: boldFont, text: "\u{4F53}\u{6392}\u{7248}"),
            item(text: "\u{6D4B}\u{8BD5}\u{6587}\u{672C}"),
        ]
        let stop = [
            item(text: "\u{65E5}\u{672C}\u{8A9E}\u{306E}"),
            item(font: boldFont, text: "\u{30C6}\u{30AD}\u{30B9}\u{30C8}\u{3067}\u{3059}\u{3002}"),
            item(text: "\u{6B21}\u{306E}\u{6587}\u{3067}\u{3059}"),
        ]
        let preserved = [
            item(text: "\u{BBFC}\u{C218} \u{C528},  \u{C624}\u{B298} "),
            item(font: boldFont, text: "\u{D68C}\u{C758}"),
            item(text: "\u{C5D0}\u{C11C}\u{B294}\n\u{C138} \u{AC00}\u{C9C0}\u{B97C}  \u{C815}\u{D569}\u{B2C8}\u{B2E4}"),
        ]

        func joinedText(_ entries: [RichInlineEntry]) -> String {
            entries.compactMap { entry in
                if case .item(let richItem) = entry { return richItem.text }
                return nil
            }.joined()
        }

        let keepAll = RichInlineOptions(whiteSpace: .normal, wordBreak: .keepAll)
        let keepAllPlain = PrepareOptions(whiteSpace: .normal, wordBreak: .keepAll)
        let keepAllPreWrap = RichInlineOptions(whiteSpace: .preWrap, wordBreak: .keepAll)
        let keepAllPreWrapPlain = PrepareOptions(whiteSpace: .preWrap, wordBreak: .keepAll)

        var width = wide
        while width <= 26 * wide {
            for entries in [korean, chinese, stop] {
                #expect(
                    richLineTextsWithGaps(entries: entries, maxWidth: width, options: keepAll)
                        == plainLineTexts(maxWidth: width, options: keepAllPlain, text: joinedText(entries))
                )
            }
            #expect(
                richLineTextsWithGaps(entries: preserved, maxWidth: width, options: keepAllPreWrap)
                    == plainLineTexts(maxWidth: width, options: keepAllPreWrapPlain, text: joinedText(preserved))
            )
            width += wide / 4
        }

        #expect(
            richLineTextsWithGaps(entries: preserved, maxWidth: 5 * wide + 0.1, options: keepAllPreWrap)
                == ["\u{BBFC}\u{C218} \u{C528},", "\u{C624}\u{B298}", "\u{D68C}\u{C758}\u{C5D0}\u{C11C}\u{B294}", "\u{C138} \u{AC00}\u{C9C0}\u{B97C}", "\u{C815}\u{D569}\u{B2C8}\u{B2E4}"]
        )
        #expect(
            richLineTextsWithGaps(entries: preserved, maxWidth: 5 * wide + 0.1, options: RichInlineOptions(whiteSpace: .preWrap, wordBreak: .normal))
                != richLineTextsWithGaps(entries: preserved, maxWidth: 5 * wide + 0.1, options: keepAllPreWrap)
        )
        #expect(
            richLineTextsWithGaps(entries: korean, maxWidth: 5 * wide + 0.1, options: keepAll)
                == ["\u{BBFC}\u{C218} \u{C528},", "\u{C624}\u{B298}", "\u{D68C}\u{C758}\u{B294}", "\u{C138}\u{C2DC}\u{C5D0}", "\u{C2DC}\u{C791}\u{D569}\u{B2C8}\u{B2E4}"]
        )
        #expect(
            richLineTextsWithGaps(entries: korean, maxWidth: 5 * wide + 0.1)
                == plainLineTexts(maxWidth: 5 * wide + 0.1, text: joinedText(korean))
        )
        #expect(
            richLineTextsWithGaps(entries: korean, maxWidth: 5 * wide + 0.1)
                != richLineTextsWithGaps(entries: korean, maxWidth: 5 * wide + 0.1, options: keepAll)
        )

        // Full stop break in Japanese under keep-all.
        let stopWidth = 12 * wide + 0.1
        #expect(
            richLineTextsWithGaps(entries: stop, maxWidth: stopWidth, options: keepAll)
                == ["\u{65E5}\u{672C}\u{8A9E}\u{306E}\u{30C6}\u{30AD}\u{30B9}\u{30C8}\u{3067}\u{3059}\u{3002}", "\u{6B21}\u{306E}\u{6587}\u{3067}\u{3059}"]
        )

        // Atomic chip still breaks on both sides under keep-all.
        let chip = [
            item(text: "\u{C548}\u{B155}"),
            item(breakMode: .never, extraWidth: 24, font: boldSmall, text: "@\u{BBFC}\u{C218}"),
            item(text: "\u{B2D8} \u{BC18}\u{AC00}\u{C6CC}\u{C694}"),
        ]
        let chipWidth = measureWidth(font: boldSmall, text: "@\u{BBFC}\u{C218}") + 24
        #expect(
            richLineTextsWithGaps(entries: chip, maxWidth: 2 * wide + chipWidth - 0.1, options: keepAll)
                == ["\u{C548}\u{B155}", "@\u{BBFC}\u{C218}\u{B2D8}", "\u{BC18}\u{AC00}\u{C6CC}\u{C694}"]
        )
        #expect(
            richLineTextsWithGaps(entries: chip, maxWidth: chipWidth + wide - 0.1, options: keepAll)
                == ["\u{C548}\u{B155}", "@\u{BBFC}\u{C218}", "\u{B2D8}", "\u{BC18}\u{AC00}\u{C6CC}\u{C694}"]
        )
    }

    // MARK: - 17. `whiteSpace: .preWrap`

    @Test("Rich items in pre-wrap lay out identically to plain pre-wrap across spaces, tabs, and newlines")
    func preWrapRichItemsMatchPlainPreWrapAcrossSpacesTabsAndNewlines() {
        let preWrap = RichInlineOptions(whiteSpace: .preWrap)
        let preWrapPlain = PrepareOptions(whiteSpace: .preWrap)

        let rows: [[RichInlineEntry]] = [
            [item(text: "Ship it   "), item(font: boldFont, text: "today"), item(text: " and"), item(font: boldFont, text: "   then"), item(text: " more words")],
            [item(text: "one  "), item(font: boldFont, text: "  "), item(text: "two three")],
            [item(text: "foo   "), item(font: boldFont, text: "  bar"), item(text: "baz more")],
            [item(text: "say it "), item(font: boldFont, text: "!ok"), item(text: " now")],
            [item(text: "first line\n"), item(font: boldFont, text: "second"), item(text: " line"), item(font: boldFont, text: "\nthird"), item(text: "\n"), item(font: boldFont, text: "four")],
            [item(text: "\na b\n"), item(font: boldFont, text: "\nc d\n")],
            [item(text: "words   "), item(font: boldFont, text: "\nnext"), item(text: " end"), item(font: boldFont, text: "      ")],
            [item(text: "col\t"), item(font: boldFont, text: "\tcol two"), item(text: "\tthree\t"), item(font: boldFont, text: " x")],
            [item(text: "first\r"), item(font: boldFont, text: "\nsecond\r"), item(text: "\n\nthird")],
        ]

        func extraWidthFor(_ entry: RichInlineEntry) -> CGFloat {
            if case .item(let richItem) = entry { return richItem.extraWidth }
            return 0
        }

        func joinedText(_ entries: [RichInlineEntry]) -> String {
            entries.compactMap { entry in
                if case .item(let richItem) = entry { return richItem.text }
                return nil
            }.joined()
        }

        for entries in rows {
            let richPrepared = prepareRich(entries: entries, options: preWrap)
            let plainPrepared = preparePlain(options: preWrapPlain, text: joinedText(entries))

            var width: CGFloat = 4
            while width <= 320 {
                let ranges = collectWalkedRanges(maxWidth: width, prepared: richPrepared)
                #expect(measureRichInlineStats(richPrepared, maxWidth: width).lineCount == ranges.count)

                let richLines: [(String, CGFloat)] = ranges.map { range in
                    let line = materializeRichInlineLineRange(richPrepared, line: range)
                    var sum: CGFloat = 0
                    for fragment in line.fragments {
                        #expect(fragment.gapBefore == 0)
                        #expect(fragment.occupiedWidth >= extraWidthFor(entries[fragment.itemIndex]) - 1e-5)
                        sum += fragment.occupiedWidth
                    }
                    #expect(isClose(sum, line.width, tolerance: 1e-3))
                    return (line.fragments.map(\.text).joined(), line.width)
                }

                let plainLines = layoutWithLines(plainPrepared, maxWidth: width, lineHeight: lineHeight).lines
                #expect(richLines.count == plainLines.count)
                for (r, p) in zip(richLines, plainLines) {
                    #expect(r.0 == p.text)
                    #expect(isClose(r.1, p.width, tolerance: 1e-3))
                }
                width += 3.7
            }
        }

        // Hanging spaces after "one" stay on its line across items and contribute 0 width.
        let hangPrepared = prepareRich(entries: rows[1], options: preWrap)
        let hangWidth = measureWidth(font: font, text: "three") + 1
        let hangLines = collectWalkedRanges(maxWidth: hangWidth, prepared: hangPrepared).map { range -> (String, CGFloat) in
            let line = materializeRichInlineLineRange(hangPrepared, line: range)
            return (line.fragments.map(\.text).joined(), line.width)
        }
        #expect(hangLines.map(\.0) == ["one    ", "two ", "three"])
        #expect(isClose(hangLines[0].1, measureWidth(font: font, text: "one")))
        #expect(isClose(hangLines[1].1, measureWidth(font: font, text: "two")))
        #expect(isClose(hangLines[2].1, measureWidth(font: font, text: "three")))
    }

    @Test("Rich pre-wrap tab stops count from the line start at eight of the item's own spaces")
    func preWrapTabStopsCountFromLineStartAtEightItemSpaces() {
        let stop = 8 * measureWidth(font: font, text: " ")
        let abc = measureWidth(font: largeFont, text: "abc")
        let x = measureWidth(font: font, text: "x")

        func lineWidths(_ entries: [RichInlineEntry], maxWidth: CGFloat = 1000) -> [CGFloat] {
            let prepared = prepareRich(entries: entries, options: RichInlineOptions(whiteSpace: .preWrap))
            return collectWalkedRanges(maxWidth: maxWidth, prepared: prepared).map(\.width)
        }

        // 24pt "abc" ends past the first 16pt tab stop, so the tab lands on the second stop.
        #expect(abc > stop)
        #expect(isClose(lineWidths([item(font: largeFont, text: "abc"), item(text: "\tx")])[0], 2 * stop + x, tolerance: 1e-3))

        // Item text starts after half its extraWidth (start edge); end edge follows text.
        #expect(isClose(
            lineWidths([item(font: largeFont, text: "abc"), item(extraWidth: 10, text: "\tx")])[0],
            2 * stop + x + 5,
            tolerance: 1e-3
        ))

        // A tab on a wrapped line counts from that line's start.
        #expect(lineWidths([item(font: largeFont, text: "abc "), item(text: "x\t\tx")]).count == 1)
        let wrappedWidths = lineWidths([item(font: largeFont, text: "abc "), item(text: "x\tx")], maxWidth: abc + 10)
        #expect(wrappedWidths.count == 2)
        #expect(isClose(wrappedWidths[0], abc, tolerance: 1e-3))
        #expect(isClose(wrappedWidths[1], stop + x, tolerance: 1e-3))

        // A tab starting a line inside a padded item comes after that line's start edge.
        let paddedWidths = lineWidths([item(extraWidth: 10, text: "x\n\tx")])
        #expect(paddedWidths.count == 2)
        #expect(isClose(paddedWidths[1], stop + x + 5, tolerance: 1e-3))

        // Tab stops include the item's own letterSpacing in each space.
        let shared = lineWidths([item(letterSpacing: 2, text: "x\tx"), item(letterSpacing: 2, text: "x")])
        let differ = lineWidths([item(letterSpacing: 2, text: "x\tx"), item(letterSpacing: 1, text: "x")])
        let expectedShared = 8 * (measureWidth(font: font, text: " ") + 2) + x + 2 + x + 2
        #expect(isClose(shared[0], expectedShared, tolerance: 1e-3))
        #expect(isClose(differ[0], shared[0] - 1, tolerance: 1e-3))
    }

    @Test("Rich pre-wrap lines exclude hanging spaces at line end across items and from fragments")
    func preWrapLinesExcludeHangingSpacesAcrossItemsAndFromFragments() {
        let foo = measureWidth(font: font, text: "foo")
        let bar = measureWidth(font: font, text: "bar")
        let baz = measureWidth(font: font, text: "baz")
        let space = measureWidth(font: font, text: " ")

        func lines(entries: [RichInlineEntry], maxWidth: CGFloat) -> [(width: CGFloat, fragments: [(String, CGFloat)])] {
            let prepared = prepareRich(entries: entries, options: RichInlineOptions(whiteSpace: .preWrap))
            return collectWalkedRanges(maxWidth: maxWidth, prepared: prepared).map { range in
                let line = materializeRichInlineLineRange(prepared, line: range)
                return (width: line.width, fragments: line.fragments.map { ($0.text, $0.occupiedWidth) })
            }
        }

        // Wrapped line hangs all spaces across items while keeping padded item's extraWidth.
        let wrapped1 = lines(
            entries: [item(text: "foo  "), item(extraWidth: 6, font: boldFont, text: "  "), item(text: "bar")],
            maxWidth: foo + 7
        )
        #expect(wrapped1.count == 2)
        #expect(isClose(wrapped1[0].width, foo + 6, tolerance: 1e-3))
        #expect(wrapped1[0].fragments.map(\.0) == ["foo  ", "  "])
        #expect(isClose(wrapped1[0].fragments[0].1, foo, tolerance: 1e-3))
        #expect(isClose(wrapped1[0].fragments[1].1, 6, tolerance: 1e-3))
        #expect(wrapped1[1].fragments.map(\.0) == ["bar"])
        #expect(isClose(wrapped1[1].width, bar, tolerance: 1e-3))

        let wrapped2 = lines(
            entries: [item(text: "foo  "), item(extraWidth: 6, font: boldFont, text: " x"), item(text: " bar")],
            maxWidth: foo + 7
        )
        #expect(isClose(wrapped2[0].width, foo + 6, tolerance: 1e-3))
        #expect(wrapped2[0].fragments.map(\.0) == ["foo  ", " "])
        #expect(isClose(wrapped2[0].fragments[0].1, foo, tolerance: 1e-3))
        #expect(isClose(wrapped2[0].fragments[1].1, 6, tolerance: 1e-3))

        // Under letterSpacing, a padded edge follows the preceding glyph's gap and leaves none after itself.
        let spacedEdge = lines(
            entries: [item(letterSpacing: 2, text: "foo"), item(extraWidth: 6, letterSpacing: 2, text: " ")],
            maxWidth: foo + 7
        )
        #expect(isClose(spacedEdge[0].width, foo + 6 + 6, tolerance: 1e-3))
        #expect(isClose(spacedEdge[0].fragments[0].1, foo + 6, tolerance: 1e-3))
        #expect(isClose(spacedEdge[0].fragments[1].1, 6, tolerance: 1e-3))

        let spacedAfterLF = lines(
            entries: [item(letterSpacing: 2, text: "foo\n"), item(extraWidth: 6, letterSpacing: 2, text: "  ")],
            maxWidth: .infinity
        )
        #expect(spacedAfterLF.count == 2)
        #expect(isClose(spacedAfterLF[1].width, 6 + 2 * space + 4, tolerance: 1e-3))
        #expect(isClose(spacedAfterLF[1].fragments[0].1, 6 + 2 * space + 4, tolerance: 1e-3))

        // Continuing into the padded item counts extraWidth once with the spaces after it.
        let continuous = lines(
            entries: [item(text: "foo  "), item(extraWidth: 6, font: boldFont, text: " x")],
            maxWidth: .infinity
        )
        #expect(continuous.count == 1)
        let expectedContWidth = foo + 2 * space + 6 + measureWidth(font: boldFont, text: " x")
        #expect(isClose(continuous[0].width, expectedContWidth, tolerance: 1e-3))
        #expect(isClose(continuous[0].fragments[0].1, foo + 2 * space, tolerance: 1e-3))
        #expect(isClose(continuous[0].fragments[1].1, 6 + measureWidth(font: boldFont, text: " x"), tolerance: 1e-3))

        // Padded item before trailing spaces in next item: next item's hanging spaces have occupiedWidth 0.
        let paddedFirst = lines(
            entries: [item(extraWidth: 6, text: "foo  "), item(font: boldFont, text: "  "), item(text: "bar")],
            maxWidth: foo + 7
        )
        #expect(isClose(paddedFirst[0].width, foo + 6, tolerance: 1e-3))
        #expect(paddedFirst[0].fragments.map(\.0) == ["foo  ", "  "])
        #expect(isClose(paddedFirst[0].fragments[0].1, foo + 6, tolerance: 1e-3))
        #expect(isClose(paddedFirst[0].fragments[1].1, 0, tolerance: 1e-3))

        // At paragraph end and before a hard break, only overflowing spaces hang, trimmed from the last fragment first.
        let partialHangWidth = foo + 3.5 * space
        let endHang = lines(
            entries: [item(text: "foo  "), item(font: boldFont, text: "     ")],
            maxWidth: partialHangWidth
        )
        #expect(endHang.count == 1)
        #expect(isClose(endHang[0].width, partialHangWidth, tolerance: 1e-3))
        #expect(isClose(endHang[0].fragments[0].1, foo + 2 * space, tolerance: 1e-3))
        #expect(isClose(endHang[0].fragments[1].1, 1.5 * space, tolerance: 1e-3))

        let lfHang = lines(
            entries: [item(text: "foo  "), item(font: boldFont, text: "     \nbar")],
            maxWidth: partialHangWidth
        )
        #expect(isClose(lfHang[0].width, partialHangWidth, tolerance: 1e-3))
        #expect(isClose(lfHang[0].fragments[0].1, foo + 2 * space, tolerance: 1e-3))
        #expect(isClose(lfHang[0].fragments[1].1, 1.5 * space, tolerance: 1e-3))

        // Line wrapping inside second item after a space run starting in first item.
        let crossRun = lines(
            entries: [item(text: "foo   "), item(font: boldFont, text: "  bar baz")],
            maxWidth: foo + space
        )
        #expect(isClose(crossRun[0].width, foo, tolerance: 1e-3))
        #expect(crossRun[0].fragments.map(\.0) == ["foo   ", "  "])
        #expect(isClose(crossRun[0].fragments[0].1, foo, tolerance: 1e-3))
        #expect(isClose(crossRun[0].fragments[1].1, 0, tolerance: 1e-3))

        // Blank line inside a padded item paints one empty fragment of width extraWidth.
        let blankPadded = lines(entries: [item(extraWidth: 15, text: "foo\n\nbar")], maxWidth: 1000)
        #expect(blankPadded.count == 3)
        #expect(blankPadded[0].fragments.map(\.0) == ["foo"])
        #expect(isClose(blankPadded[0].width, foo + 15, tolerance: 1e-3))
        #expect(blankPadded[1].fragments.map(\.0) == [""])
        #expect(isClose(blankPadded[1].width, 15, tolerance: 1e-3))
        #expect(blankPadded[2].fragments.map(\.0) == ["bar"])
        #expect(isClose(blankPadded[2].width, bar + 15, tolerance: 1e-3))

        // Trailing line feed at paragraph end makes no extra line and appends an empty fragment.
        let trailingLF = lines(
            entries: [item(text: "foo\n"), item(extraWidth: 8, text: "\nbaz"), item(text: "\n")],
            maxWidth: 200
        )
        #expect(trailingLF.count == 3)
        #expect(trailingLF[0].fragments.map(\.0) == ["foo"])
        #expect(trailingLF[1].fragments.map(\.0) == [""])
        #expect(isClose(trailingLF[1].width, 8, tolerance: 1e-3))
        #expect(trailingLF[2].fragments.map(\.0) == ["baz", ""])
        #expect(isClose(trailingLF[2].width, baz + 8, tolerance: 1e-3))

        // Spaces and line feeds after an overflowing atomic item stay on its line and hang.
        let alice = item(breakMode: .never, extraWidth: 20, text: "@alice")
        let bob = item(breakMode: .never, extraWidth: 20, text: "@bob")
        let overflowWidth = measureWidth(font: font, text: "@bob") + 10
        let atomicPreWrap = lines(
            entries: [item(text: "Ping "), alice, item(text: "\n"), bob, item(text: "  go")],
            maxWidth: overflowWidth
        )
        #expect(atomicPreWrap.map { $0.fragments.map(\.0).joined(separator: "|") } == ["Ping ", "@alice|", "@bob|  ", "go"])

        let multiSpaceAfterAtomic = lines(
            entries: [bob, item(text: " "), item(font: boldFont, text: "  "), item(text: "go")],
            maxWidth: overflowWidth
        )
        #expect(multiSpaceAfterAtomic.map { $0.fragments.map(\.0).joined(separator: "|") } == ["@bob| |  ", "go"])
    }

    // MARK: - 18. `RichInlineBox`

    @Test("A RichInlineBox lays out identically to an atomic NBSP with equivalent total width")
    func richInlineBoxMatchesAtomicNBSPWithEquivalentWidth() {
        let nbspWidth = measureWidth(font: font, text: "\u{00A0}")

        func standInEntries(_ entries: [RichInlineEntry]) -> [RichInlineEntry] {
            entries.map { entry in
                switch entry {
                case .box(let inlineBox):
                    return item(
                        breakMode: .never,
                        extraWidth: inlineBox.width - nbspWidth,
                        text: "\u{00A0}"
                    )
                case .item:
                    return entry
                }
            }
        }

        let rows: [[RichInlineEntry]] = [
            [item(text: "Ship "), box(width: 20), item(text: " today, and"), box(width: 44), item(text: ", then more words")],
            [item(text: "ab"), box(width: 22), item(text: "cd ef"), box(width: 0), item(text: "gh")],
            [item(text: "see ("), box(width: 16), item(text: ") now"), item(text: "word\u{00AD}"), box(width: 18), item(text: "\u{00AD}more text")],
            [item(text: "日本"), box(width: 16), item(text: "語のテキスト"), item(text: "안녕하세요"), box(width: 20), item(text: "님, 반가워요")],
            [item(text: "Ping  "), box(width: 30), item(text: "  "), item(font: boldFont, text: "\tgo"), item(text: "\n"), box(width: 12), item(text: "   end   "), box(width: 60)],
            [item(text: "first\n"), box(width: 24), item(text: "\nsecond"), box(width: 24), box(width: 24), item(text: " ")],
        ]

        let optionSets = [
            RichInlineOptions(),
            RichInlineOptions(whiteSpace: .preWrap),
            RichInlineOptions(wordBreak: .keepAll),
        ]

        for options in optionSets {
            for entries in rows {
                let boxPrepared = prepareRich(entries: entries, options: options)
                let nbspPrepared = prepareRich(entries: standInEntries(entries), options: options)

                var width: CGFloat = 1
                while width <= 300 {
                    let boxRanges = collectWalkedRanges(maxWidth: width, prepared: boxPrepared)
                    let nbspRanges = collectWalkedRanges(maxWidth: width, prepared: nbspPrepared)
                    #expect(boxRanges.count == nbspRanges.count)

                    for (bRange, nRange) in zip(boxRanges, nbspRanges) {
                        #expect(isClose(bRange.width, nRange.width, tolerance: 1e-3))
                        #expect(bRange.end == nRange.end)
                        let bLine = materializeRichInlineLineRange(boxPrepared, line: bRange)
                        let nLine = materializeRichInlineLineRange(nbspPrepared, line: nRange)
                        #expect(bLine.fragments.count == nLine.fragments.count)
                        for (bf, nf) in zip(bLine.fragments, nLine.fragments) {
                            #expect(bf.itemIndex == nf.itemIndex)
                            #expect(bf.gapItemIndex == nf.gapItemIndex)
                            #expect(isClose(bf.gapBefore, nf.gapBefore, tolerance: 1e-3))
                            #expect(isClose(bf.occupiedWidth, nf.occupiedWidth, tolerance: 1e-3))
                            if case .box = entries[bf.itemIndex] {
                                #expect(bf.text == "")
                                #expect(bf.sourceStart == 0)
                                #expect(bf.sourceEnd == 0)
                            } else {
                                #expect(bf.text == nf.text)
                            }
                        }
                    }

                    let boxStats = measureRichInlineStats(boxPrepared, maxWidth: width)
                    let nbspStats = measureRichInlineStats(nbspPrepared, maxWidth: width)
                    #expect(boxStats.lineCount == nbspStats.lineCount)
                    #expect(isClose(boxStats.maxLineWidth, nbspStats.maxLineWidth, tolerance: 1e-3))

                    width += 11.3
                }
            }
        }
    }

    @Test("A RichInlineBox produces an empty-text fragment of its width with breaks allowed on either side")
    func richInlineBoxGeometryBreaksSpacesAndPreWrapHanging() throws {
        func summarize(
            entries: [RichInlineEntry],
            maxWidth: CGFloat,
            options: RichInlineOptions = RichInlineOptions()
        ) -> [[(Int, String, CGFloat)]] {
            let prepared = prepareRich(entries: entries, options: options)
            let ranges = collectWalkedRanges(maxWidth: maxWidth, prepared: prepared)
            #expect(measureRichInlineStats(prepared, maxWidth: maxWidth).lineCount == ranges.count)
            return ranges.map { range in
                materializeRichInlineLineRange(prepared, line: range).fragments.map {
                    ($0.itemIndex, $0.text, $0.occupiedWidth)
                }
            }
        }

        let ab = measureWidth(font: font, text: "ab")
        let abCd = measureWidth(font: font, text: "ab cd")

        // Alone, beside another, and wider than the line.
        let alone = summarize(entries: [box(width: 30)], maxWidth: 100)
        #expect(alone.count == 1 && alone[0].count == 1)
        #expect(alone[0][0].0 == 0 && alone[0][0].1 == "" && isClose(alone[0][0].2, 30))

        let triple = summarize(entries: [box(width: 30), box(width: 30), box(width: 30)], maxWidth: 70)
        #expect(triple.map { $0.map(\.0) } == [[0, 1], [2]])
        #expect(triple.flatMap { $0 }.allSatisfy { $0.1 == "" && isClose($0.2, 30) })

        let overflowing = summarize(entries: [box(width: 30), box(width: 30)], maxWidth: 20)
        #expect(overflowing.map { $0.map(\.0) } == [[0], [1]])

        // First and last, and wider than the line between words.
        let bookended = summarize(entries: [box(width: 10), item(text: "ab cd"), box(width: 10)], maxWidth: 100_000)
        #expect(bookended.count == 1)
        #expect(bookended[0].map(\.0) == [0, 1, 2])
        #expect(bookended[0].map(\.1) == ["", "ab cd", ""])
        #expect(isClose(bookended[0][0].2, 10))
        #expect(isClose(bookended[0][1].2, abCd))
        #expect(isClose(bookended[0][2].2, 10))

        let wideBetween = summarize(entries: [item(text: "ab "), box(width: 50), item(text: " cd")], maxWidth: 30)
        #expect(wideBetween.map(\.count) == [1, 1, 1])

        // Box of width 0 allows a break inside a word; empty text item makes no fragment.
        let zeroBox = summarize(entries: [item(text: "ab"), box(width: 0), item(text: "cd")], maxWidth: ab + 5)
        #expect(zeroBox.map { $0.map(\.0) } == [[0, 1], [2]])
        #expect(zeroBox[0][1].1 == "" && isClose(zeroBox[0][1].2, 0))

        let emptyText = summarize(entries: [item(text: "ab"), item(text: ""), item(text: "cd")], maxWidth: 100_000)
        #expect(emptyText[0].map(\.0) == [0, 2])

        // Spaces on both sides of a box do not collapse into one.
        let prepared = prepareRich(entries: [item(text: "ab "), box(width: 20), item(text: " cd")])
        let line = try #require(layoutNextRichInlineLineRange(prepared, maxWidth: 100_000))
        let space = measureWidth(font: font, text: " ")
        #expect(line.fragments.count == 3)
        #expect(line.fragments[0].itemIndex == 0 && line.fragments[0].gapItemIndex == -1 && isClose(line.fragments[0].gapBefore, 0) && isClose(line.fragments[0].occupiedWidth, ab))
        #expect(line.fragments[0].start == LayoutCursor(segmentIndex: 0, graphemeIndex: 0))
        #expect(line.fragments[0].end == LayoutCursor(segmentIndex: 1, graphemeIndex: 0))
        #expect(line.fragments[1].itemIndex == 1 && line.fragments[1].gapItemIndex == 0 && isClose(line.fragments[1].gapBefore, space) && isClose(line.fragments[1].occupiedWidth, 20))
        #expect(line.fragments[1].start == LayoutCursor(segmentIndex: 0, graphemeIndex: 0))
        #expect(line.fragments[1].end == LayoutCursor(segmentIndex: 1, graphemeIndex: 0))
        #expect(line.fragments[2].itemIndex == 2 && line.fragments[2].gapItemIndex == 2 && isClose(line.fragments[2].gapBefore, space) && isClose(line.fragments[2].occupiedWidth, ab))
        #expect(line.fragments[2].start == LayoutCursor(segmentIndex: 1, graphemeIndex: 0))
        #expect(line.fragments[2].end == LayoutCursor(segmentIndex: 2, graphemeIndex: 0))
        #expect(isClose(line.width, 2 * ab + 2 * space + 20, tolerance: 1e-3))

        // Line ending after a box ends at the next item; starting at a box starts at it.
        let wrapped = prepareRich(entries: [item(text: "ab"), box(width: 20), box(width: 20)])
        let first = try #require(layoutNextRichInlineLineRange(wrapped, maxWidth: ab + 25))
        #expect(first.end == RichInlineCursor(itemIndex: 2, segmentIndex: 0, graphemeIndex: 0))
        let second = try #require(layoutNextRichInlineLineRange(wrapped, maxWidth: ab + 25, start: first.end))
        #expect(second.fragments.map(\.itemIndex) == [2])

        // In pre-wrap, spaces after an overflowing box stay on its line and hang with 0 occupiedWidth.
        let preWrapBox = summarize(
            entries: [box(width: 50), item(text: " "), item(text: "  next")],
            maxWidth: 40,
            options: RichInlineOptions(whiteSpace: .preWrap)
        )
        #expect(preWrapBox.count == 2)
        #expect(preWrapBox[0].map(\.0) == [0, 1, 2])
        #expect(preWrapBox[0].map(\.1) == ["", " ", "  "])
        #expect(isClose(preWrapBox[0][0].2, 50))
        #expect(isClose(preWrapBox[0][1].2, 0))
        #expect(isClose(preWrapBox[0][2].2, 0))
        #expect(preWrapBox[1].map(\.0) == [2])
        #expect(preWrapBox[1].map(\.1) == ["next"])
        #expect(isClose(preWrapBox[1][0].2, measureWidth(font: font, text: "next")))
    }

    // MARK: - 19. Materialized Fragment UTF-16 Source Offsets

    @Test("Materialized fragment UTF-16 sourceStart and sourceEnd point cleanly into original item text")
    func materializedFragmentSourceOffsetsAccurateInUTF16() throws {
        // 1. Trimmed and collapsed whitespace inside a single item.
        let raw1 = "   alpha   beta   "
        let p1 = prepareRich(entries: [item(text: raw1)])
        let r1 = try #require(layoutNextRichInlineLineRange(p1, maxWidth: .infinity))
        let l1 = materializeRichInlineLineRange(p1, line: r1)
        #expect(l1.fragments.count == 1)
        #expect(l1.fragments[0].text == "alpha beta")
        #expect(l1.fragments[0].sourceStart == 3)
        #expect(l1.fragments[0].sourceEnd == 15)
        #expect(utf16Slice(end: l1.fragments[0].sourceEnd, start: l1.fragments[0].sourceStart, text: raw1) == "alpha   beta")

        // 2. Multi-item splits where whitespace collapses across items.
        let raw2a = "  foo  "
        let raw2b = "  bar  baz  "
        let p2 = prepareRich(entries: [item(text: raw2a), item(font: boldFont, text: raw2b)])
        let r2 = try #require(layoutNextRichInlineLineRange(p2, maxWidth: .infinity))
        let l2 = materializeRichInlineLineRange(p2, line: r2)
        #expect(l2.fragments.count == 2)
        #expect(l2.fragments[0].text == "foo")
        #expect(utf16Slice(end: l2.fragments[0].sourceEnd, start: l2.fragments[0].sourceStart, text: raw2a) == "foo")
        #expect(l2.fragments[1].text == "bar baz")
        #expect(utf16Slice(end: l2.fragments[1].sourceEnd, start: l2.fragments[1].sourceStart, text: raw2b) == "bar  baz")

        // 3. Mid-word grapheme breaking with UTF-16 surrogate pairs (emoji = 2 UTF-16 code units).
        let emojiWord = "\u{1F600}ab\u{1F30D}cd"
        let p3 = prepareRich(entries: [item(text: emojiWord)])
        let emojiRanges = collectWalkedRanges(maxWidth: 1, prepared: p3)
        var reconstructed = ""
        var prevEnd = 0
        for range in emojiRanges {
            let line = materializeRichInlineLineRange(p3, line: range)
            for fragment in line.fragments {
                #expect(fragment.sourceStart >= 0)
                #expect(fragment.sourceStart <= fragment.sourceEnd)
                #expect(fragment.sourceEnd <= emojiWord.utf16.count)
                #expect(fragment.sourceStart == prevEnd)
                let slice = utf16Slice(end: fragment.sourceEnd, start: fragment.sourceStart, text: emojiWord)
                #expect(slice == fragment.text)
                reconstructed += slice
                prevEnd = fragment.sourceEnd
            }
        }
        #expect(reconstructed == emojiWord)
        #expect(prevEnd == emojiWord.utf16.count)

        // 4. Pre-wrap with spaces, tabs, and newlines.
        let preRaw0 = "line1  \n"
        let preRaw1 = "\tline2"
        let p4 = prepareRich(
            entries: [item(text: preRaw0), item(font: boldFont, text: preRaw1)],
            options: RichInlineOptions(whiteSpace: .preWrap)
        )
        let preRanges = collectWalkedRanges(maxWidth: 500, prepared: p4)
        #expect(preRanges.count == 2)
        let preL0 = materializeRichInlineLineRange(p4, line: preRanges[0])
        let preL1 = materializeRichInlineLineRange(p4, line: preRanges[1])
        #expect(preL0.fragments.count == 1)
        #expect(preL0.fragments[0].text == "line1  ")
        #expect(preL0.fragments[0].sourceStart == 0)
        #expect(preL0.fragments[0].sourceEnd == preRaw0.utf16.count)
        #expect(utf16Slice(end: preL0.fragments[0].sourceEnd, start: preL0.fragments[0].sourceStart, text: preRaw0) == preRaw0)
        #expect(preL1.fragments.count == 1)
        #expect(preL1.fragments[0].text == "\tline2")
        #expect(utf16Slice(end: preL1.fragments[0].sourceEnd, start: preL1.fragments[0].sourceStart, text: preRaw1) == "\tline2")

        // 5. Padded item starting with soft hyphens and spaces in pre-wrap: sourceStart never passes sourceEnd.
        let paddedEntries = [item(text: "ab"), item(extraWidth: 5, text: "\u{00AD}\u{00AD}  x")]
        let paddedRawTexts = ["ab", "\u{00AD}\u{00AD}  x"]
        for width: CGFloat in [0, 20, 1000] {
            let prepared = prepareRich(entries: paddedEntries, options: RichInlineOptions(whiteSpace: .preWrap))
            for range in collectWalkedRanges(maxWidth: width, prepared: prepared) {
                for fragment in materializeRichInlineLineRange(prepared, line: range).fragments {
                    #expect(fragment.sourceStart >= 0)
                    #expect(fragment.sourceStart <= fragment.sourceEnd)
                    #expect(fragment.sourceEnd <= paddedRawTexts[fragment.itemIndex].utf16.count)
                }
            }
        }
    }

    // MARK: - 20. Cross-API Consistency & Stale/Out-of-Bounds Clamping

    @Test("All rich inline APIs are consistent and clamp stale or out-of-bounds ranges safely")
    func crossAPIConsistencyAndStaleOutOfBoundsRangeClamping() throws {
        let scenarios: [([RichInlineEntry], RichInlineOptions, [CGFloat])] = [
            ([], RichInlineOptions(), [0, 100, .infinity]),
            ([item(text: "   \t\n  ")], RichInlineOptions(), [0, 100, .infinity]),
            (
                [
                    item(text: "Ship "),
                    item(breakMode: .never, extraWidth: 16, font: smallFont, text: "@maya"),
                    item(text: " "),
                    box(width: 24),
                    item(font: boldFont, letterSpacing: 1.5, text: " notes across lines"),
                ],
                RichInlineOptions(),
                [0, 15, 60, 120, 400, .infinity]
            ),
            (
                [
                    item(text: "col1\t"),
                    item(font: boldFont, text: "col2  \n"),
                    box(width: 18),
                    item(text: "  tail   "),
                ],
                RichInlineOptions(whiteSpace: .preWrap),
                [0, 30, 90, 250, .infinity]
            ),
            (
                [
                    item(text: "\u{BBFC}\u{C218} \u{C528}, "),
                    item(font: boldFont, text: "\u{D68C}\u{C758}\u{B294} "),
                    item(text: "\u{C2DC}\u{C791}\u{D569}\u{B2C8}\u{B2E4}"),
                ],
                RichInlineOptions(wordBreak: .keepAll),
                [20, 65, 140, .infinity]
            ),
        ]

        for (entries, options, widths) in scenarios {
            let prepared = prepareRich(entries: entries, options: options)
            for maxWidth in widths {
                let walked = collectWalkedRanges(maxWidth: maxWidth, prepared: prepared)
                let streamed = collectStreamedRanges(maxWidth: maxWidth, prepared: prepared)
                #expect(walked == streamed)

                let stats = measureRichInlineStats(prepared, maxWidth: maxWidth)
                #expect(stats.lineCount == walked.count)
                #expect(isClose(stats.maxLineWidth, walked.map(\.width).max() ?? 0, tolerance: 1e-3))

                for range in walked {
                    let materialized = materializeRichInlineLineRange(prepared, line: range)
                    #expect(isClose(materialized.width, range.width))
                    #expect(materialized.end == range.end)
                    #expect(materialized.fragments.count == range.fragments.count)
                    for (mFrag, rFrag) in zip(materialized.fragments, range.fragments) {
                        #expect(mFrag.itemIndex == rFrag.itemIndex)
                        #expect(isClose(mFrag.gapBefore, rFrag.gapBefore))
                        #expect(mFrag.gapItemIndex == rFrag.gapItemIndex)
                        #expect(isClose(mFrag.occupiedWidth, rFrag.occupiedWidth))
                        #expect(mFrag.sourceStart >= 0)
                        #expect(mFrag.sourceStart <= mFrag.sourceEnd)
                        #expect(mFrag.itemIndex >= 0 && mFrag.itemIndex < entries.count)
                        if entries.indices.contains(mFrag.itemIndex) {
                            let maxSourceEnd: Int
                            switch entries[mFrag.itemIndex] {
                            case .box:
                                maxSourceEnd = 0
                            case .item(let entryItem):
                                maxSourceEnd = entryItem.text.utf16.count
                            }
                            #expect(mFrag.sourceEnd <= maxSourceEnd)
                        }
                    }
                }
            }

            // Out-of-bounds and negative start cursors return nil.
            #expect(layoutNextRichInlineLineRange(
                prepared,
                maxWidth: 100,
                start: RichInlineCursor(itemIndex: -1, segmentIndex: 0, graphemeIndex: 0)
            ) == nil)
            #expect(layoutNextRichInlineLineRange(
                prepared,
                maxWidth: 100,
                start: RichInlineCursor(itemIndex: 0, segmentIndex: -1, graphemeIndex: 0)
            ) == nil)
            #expect(layoutNextRichInlineLineRange(
                prepared,
                maxWidth: 100,
                start: RichInlineCursor(itemIndex: 0, segmentIndex: 0, graphemeIndex: -1)
            ) == nil)
            #expect(layoutNextRichInlineLineRange(
                prepared,
                maxWidth: 100,
                start: RichInlineCursor(itemIndex: entries.count, segmentIndex: 0, graphemeIndex: 0)
            ) == nil)
            #expect(layoutNextRichInlineLineRange(
                prepared,
                maxWidth: 100,
                start: RichInlineCursor(itemIndex: entries.count + 5, segmentIndex: 0, graphemeIndex: 0)
            ) == nil)
            if !entries.isEmpty {
                #expect(layoutNextRichInlineLineRange(
                    prepared,
                    maxWidth: 100,
                    start: RichInlineCursor(itemIndex: 0, segmentIndex: 9999, graphemeIndex: 0)
                ) == nil)
            }
        }

        // Stale range from a longer paragraph materialized against a shorter paragraph clamps cleanly.
        let longer = prepareRich(entries: [
            item(text: "alpha beta gamma delta"),
            item(font: boldFont, text: " epsilon zeta eta"),
        ])
        let shorterRaw0 = "alpha"
        let shorterRaw1 = " epsilon"
        let shorter = prepareRich(entries: [
            item(text: shorterRaw0),
            item(font: boldFont, text: shorterRaw1),
        ])
        let staleRange = try #require(layoutNextRichInlineLineRange(longer, maxWidth: .infinity))
        let clampedLine = materializeRichInlineLineRange(shorter, line: staleRange)
        #expect(clampedLine.fragments.count == staleRange.fragments.count)
        let shorterRaws = [shorterRaw0, shorterRaw1]
        for fragment in clampedLine.fragments {
            let rawText = shorterRaws[fragment.itemIndex]
            #expect(fragment.sourceStart >= 0)
            #expect(fragment.sourceStart <= fragment.sourceEnd)
            #expect(fragment.sourceEnd <= rawText.utf16.count)
        }

        // Synthetic out-of-bounds segment/grapheme indices clamp cleanly without crashing.
        let syntheticRange = RichInlineLineRange(
            fragments: [
                RichInlineFragmentRange(
                    itemIndex: 0,
                    gapBefore: 0,
                    gapItemIndex: -1,
                    occupiedWidth: measureWidth(font: font, text: shorterRaw0),
                    start: LayoutCursor(segmentIndex: 0, graphemeIndex: 0),
                    end: LayoutCursor(segmentIndex: 50, graphemeIndex: 99)
                ),
                RichInlineFragmentRange(
                    itemIndex: 1,
                    gapBefore: measureWidth(font: boldFont, text: " "),
                    gapItemIndex: 1,
                    occupiedWidth: measureWidth(font: boldFont, text: "epsilon"),
                    start: LayoutCursor(segmentIndex: 50, graphemeIndex: 10),
                    end: LayoutCursor(segmentIndex: 60, graphemeIndex: 20)
                ),
            ],
            width: 100,
            end: RichInlineCursor(itemIndex: 2, segmentIndex: 0, graphemeIndex: 0)
        )
        let syntheticMaterialized = materializeRichInlineLineRange(shorter, line: syntheticRange)
        #expect(syntheticMaterialized.fragments.count == 2)
        for fragment in syntheticMaterialized.fragments {
            let rawText = shorterRaws[fragment.itemIndex]
            #expect(fragment.sourceStart >= 0)
            #expect(fragment.sourceStart <= fragment.sourceEnd)
            #expect(fragment.sourceEnd <= rawText.utf16.count)
        }
    }
}
