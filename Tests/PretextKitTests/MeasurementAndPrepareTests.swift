import CoreGraphics
import Foundation
import Testing

@testable import PretextKit

/// Ported from `chenglou/pretext` 1.0 `src/layout.test.ts`:
/// - `describe('measurement invariants')` (Apple/CoreText-relevant cases)
/// - `describe('prepare invariants')` (Apple/CoreText-relevant cases)
///
/// Browser-only cases (Blink/Gecko/WebKit profile detection, `navigator.userAgent`,
/// `<html lang>`, Canvas2D CSS font parser RangeErrors, Firefox 1/60px letterSpacing
/// quantization, macOS DPR emoji quirks, `Intl.Segmenter` global mocking, WebKit
/// generic family rewriting) are intentionally omitted.
@Suite("Measurement and prepare invariants", .serialized)
struct MeasurementAndPrepareTests {

    // MARK: - Helpers

    private let font = makeTestFont(size: 16, name: "Helvetica")
    private let lineHeight: CGFloat = 20

    private func makeFactory(
        counter: MeasurementCounter? = nil,
        joinersTakeNoAdvance: Bool = false
    ) -> (FontDescriptor) -> any TextWidthMeasuring {
        { descriptor in
            DeterministicMeasurer(
                font: descriptor,
                joinersTakeNoAdvance: joinersTakeNoAdvance,
                counter: counter
            )
        }
    }

    private func measureDeterministic(_ text: String, font: FontDescriptor? = nil) -> Float {
        DeterministicMeasurer(font: font ?? self.font).measureWidth(text)
    }

    /// Deterministic measurer that models kerning between `"A"` and `"V"` (`-2pt` per `"AV"` pair).
    private struct KernedAVMeasurer: TextWidthMeasuring, Sendable {
        let base: DeterministicMeasurer

        init(font: FontDescriptor) {
            self.base = DeterministicMeasurer(font: font)
        }

        func measureWidth(_ text: String) -> Float {
            let pairs = Self.countOccurrences(of: "AV", in: text)
            return base.measureWidth(text) - Float(pairs * 2)
        }

        func measureHyphenWidth() -> Float {
            base.measureHyphenWidth()
        }

        func measureSpaceWidth() -> Float {
            base.measureSpaceWidth()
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

        private static func countOccurrences(of needle: String, in haystack: String) -> Int {
            var count = 0
            var searchStart = haystack.startIndex
            while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
                count += 1
                searchStart = range.upperBound
            }
            return count
        }
    }

    /// Deterministic measurer where `U+2010` HYPHEN has a distinct width from ASCII `-`.
    private struct DistinctUnicodeHyphenMeasurer: TextWidthMeasuring, Sendable {
        let base: DeterministicMeasurer
        let prefersUnicodeHyphen: Bool
        let unicodeHyphenWidth: Float

        init(
            font: FontDescriptor,
            prefersUnicodeHyphen: Bool,
            unicodeHyphenWidth: Float = 4
        ) {
            self.base = DeterministicMeasurer(font: font)
            self.prefersUnicodeHyphen = prefersUnicodeHyphen
            self.unicodeHyphenWidth = unicodeHyphenWidth
        }

        func measureWidth(_ text: String) -> Float {
            var width = base.measureWidth(text)
            let defaultUnit = base.fontSize * 0.6
            for scalar in text.unicodeScalars where scalar.value == 0x2010 {
                width += unicodeHyphenWidth - Float(defaultUnit)
            }
            return width
        }

        func measureHyphenWidth() -> Float {
            prefersUnicodeHyphen ? unicodeHyphenWidth : base.measureHyphenWidth()
        }

        func measureSpaceWidth() -> Float {
            base.measureSpaceWidth()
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

    private func isClose(_ lhs: Double, _ rhs: Double, tolerance: Double = 1e-4) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    // MARK: - Measurement & Cache Invariants

    @Test("segment cache reuses widths across prepare calls and clearCache invalidates it")
    func cacheReuseAndClearCache() {
        let cacheFont = makeTestFont(size: 16.25, name: "Helvetica")
        clearCache()
        defer { clearCache() }

        let counter = MeasurementCounter()
        let factory = makeFactory(counter: counter)

        let first = prepareWithSegments("seen before", font: cacheFont, useCache: true, measurerFactory: factory)
        let afterFirstCount = counter.count
        #expect(afterFirstCount > 0)

        let second = prepareWithSegments("seen before", font: cacheFont, useCache: true, measurerFactory: factory)
        #expect(counter.count == afterFirstCount)
        #expect(second.widths == first.widths)

        // Clearing the cache forces subsequent prepares to re-measure, while existing handles stay immutable.
        let cachedNaturalWidth = measureNaturalWidth(first)
        clearCache()

        let third = prepareWithSegments("seen before", font: cacheFont, useCache: true, measurerFactory: factory)
        #expect(counter.count > afterFirstCount)
        #expect(third.widths == first.widths)
        #expect(measureNaturalWidth(first) == cachedNaturalWidth)
    }

    @Test("setLocale clears the segment measurement cache while preserving existing handles")
    func setLocaleClearsCacheAndPreservesHandles() {
        let cacheFont = makeTestFont(size: 16.25, name: "Helvetica")
        clearCache()
        defer {
            setLocale(nil)
            clearCache()
        }

        let counter = MeasurementCounter()
        let factory = makeFactory(counter: counter)

        let root = prepareWithSegments("Hello world", font: cacheFont, useCache: true, measurerFactory: factory)
        let rootWidth = measureNaturalWidth(root)
        let countBeforeLocaleChange = counter.count
        #expect(countBeforeLocaleChange > 0)

        setLocale(Locale(identifier: "ja"))

        let afterLocale = prepareWithSegments("Hello world", font: cacheFont, useCache: true, measurerFactory: factory)
        #expect(counter.count > countBeforeLocaleChange)
        #expect(afterLocale.widths == root.widths)
        #expect(measureNaturalWidth(root) == rootWidth)
    }

    @Test("overlong words (>= 80pt) use kerned per-grapheme advances for emergency breaking")
    func overlongWordKernedBreakableAdvances() {
        let narrowFont = makeTestFont(size: 16, name: "Helvetica")
        let factory: (FontDescriptor) -> any TextWidthMeasuring = { descriptor in
            KernedAVMeasurer(font: descriptor)
        }
        let measurer = KernedAVMeasurer(font: narrowFont)
        let aWidth = measurer.measureWidth("A")
        let vWidth = measurer.measureWidth("V")

        // Short word (< 80pt): standalone grapheme widths without prefix-difference kerning adjustment.
        let shortPrepared = prepareWithSegments("AVA", font: narrowFont, measurerFactory: factory)
        #expect(shortPrepared.widths[0] < 80)
        let shortAdvances = shortPrepared.core.breakableWidths[0]
        #expect(shortAdvances != nil)
        if let shortAdvances {
            #expect(shortAdvances.count == 3)
            #expect(isClose(Double(shortAdvances[0]), Double(aWidth)))
            #expect(isClose(Double(shortAdvances[1]), Double(vWidth)))
            #expect(isClose(Double(shortAdvances[2]), Double(aWidth)))
        }

        // Overlong word (>= 80pt): prefix-difference advances capture the -2pt "AV" kerning on "V".
        let overlong = "AVAVAVAVAVAV"
        let overlongPrepared = prepareWithSegments(overlong, font: narrowFont, measurerFactory: factory)
        #expect(overlongPrepared.widths[0] >= 80)
        let overlongAdvances = overlongPrepared.core.breakableWidths[0]
        #expect(overlongAdvances != nil)
        if let overlongAdvances {
            #expect(overlongAdvances.count == overlong.count)
            #expect(isClose(Double(overlongAdvances[0]), Double(aWidth)))
            #expect(isClose(Double(overlongAdvances[1]), Double(vWidth - 2)))
            #expect(isClose(Double(overlongAdvances[2]), Double(aWidth)))
        }

        // Breaking at width just under one AV pair splits inside the overlong segment without losing text.
        let wrapWidth = CGFloat(aWidth + vWidth)
        let lines = layoutWithLines(overlongPrepared, maxWidth: wrapWidth, lineHeight: lineHeight).lines
        #expect(lines.count > 1)
        #expect(lines.map(\.text).joined() == overlong)
    }

    // MARK: - Letter Spacing Invariants

    @Test("PrepareOptions.validate rejects non-finite letterSpacing and accepts finite values")
    func letterSpacingValidation() {
        #expect(throws: PretextError.nonFiniteLetterSpacing) {
            try PrepareOptions(letterSpacing: .nan).validate()
        }
        #expect(throws: PretextError.nonFiniteLetterSpacing) {
            try PrepareOptions(letterSpacing: .infinity).validate()
        }
        #expect(throws: PretextError.nonFiniteLetterSpacing) {
            try PrepareOptions(letterSpacing: -.infinity).validate()
        }

        #expect(throws: Never.self) {
            try PrepareOptions(letterSpacing: 0).validate()
            try PrepareOptions(letterSpacing: 2.5).validate()
            try PrepareOptions(letterSpacing: -1.5).validate()
        }
    }

    @Test("positive, zero, and negative letterSpacing adjust inter-grapheme widths accurately")
    func letterSpacingPositiveZeroNegative() {
        let factory = makeFactory()
        let baseWidth = measureDeterministic("hello")
        let singleWidth = measureDeterministic("A")

        let zero = prepareWithSegments(
            "hello",
            font: font,
            options: PrepareOptions(letterSpacing: 0),
            measurerFactory: factory
        )
        let defaultPrepared = prepareWithSegments("hello", font: font, measurerFactory: factory)
        #expect(zero.widths == defaultPrepared.widths)
        #expect(isClose(Double(zero.widths[0]), Double(baseWidth)))

        let positive = prepareWithSegments(
            "hello",
            font: font,
            options: PrepareOptions(letterSpacing: 2),
            measurerFactory: factory
        )
        // 5 graphemes -> 4 internal gaps.
        #expect(isClose(Double(positive.widths[0]), Double(baseWidth + 8)))

        let negative = prepareWithSegments(
            "hello",
            font: font,
            options: PrepareOptions(letterSpacing: -1),
            measurerFactory: factory
        )
        #expect(isClose(Double(negative.widths[0]), Double(baseWidth - 4)))

        // Single-grapheme word has 0 internal gaps.
        let singleSpaced = prepareWithSegments(
            "A",
            font: font,
            options: PrepareOptions(letterSpacing: 3),
            measurerFactory: factory
        )
        #expect(isClose(Double(singleSpaced.widths[0]), Double(singleWidth)))
    }

    @Test("strongly negative letterSpacing clamps segment and natural widths to >= 0")
    func letterSpacingNegativeClamping() {
        let factory = makeFactory()
        let prepared = prepareWithSegments(
            "hello world",
            font: font,
            options: PrepareOptions(letterSpacing: -100),
            measurerFactory: factory
        )

        for width in prepared.widths {
            #expect(width >= 0)
        }
        #expect(measureNaturalWidth(prepared) >= 0)
        let result = layoutWithLines(prepared, maxWidth: 200, lineHeight: lineHeight)
        for line in result.lines {
            #expect(line.width >= 0)
        }
    }

    @Test("joined cursive scripts do not receive inter-letter spacing inside runs")
    func letterSpacingSkipsCursiveScripts() {
        let factory = makeFactory()
        let cursiveSamples: [(label: String, text: String)] = [
            ("Arabic", "مرحبا"),
            ("Persian", "سلام"),
            ("Syriac", "ܫܠܡܐ"),
            ("Urdu", "پاکستان"),
        ]

        for sample in cursiveSamples {
            let unspaced = prepareWithSegments(
                sample.text,
                font: font,
                options: PrepareOptions(letterSpacing: 0),
                measurerFactory: factory
            )
            let spaced = prepareWithSegments(
                sample.text,
                font: font,
                options: PrepareOptions(letterSpacing: 3),
                measurerFactory: factory
            )
            #expect(
                isClose(Double(measureNaturalWidth(spaced)), Double(measureNaturalWidth(unspaced))),
                "Expected \(sample.label) cursive run width to stay unchanged under letterSpacing"
            )
        }
    }

    @Test("soft hyphen visible hyphen does not receive extra letter spacing")
    func letterSpacingDoesNotSpaceDiscretionaryHyphen() {
        let factory = makeFactory()
        let hyphenWidth = DeterministicMeasurer(font: font).measureHyphenWidth()

        let unspaced = prepareWithSegments(
            "trans\u{00AD}atlantic",
            font: font,
            options: PrepareOptions(letterSpacing: 0),
            measurerFactory: factory
        )
        let spaced = prepareWithSegments(
            "trans\u{00AD}atlantic",
            font: font,
            options: PrepareOptions(letterSpacing: 2),
            measurerFactory: factory
        )

        #expect(isClose(Double(spaced.core.discretionaryHyphenWidth), Double(hyphenWidth)))
        #expect(isClose(Double(spaced.core.discretionaryHyphenWidth), Double(unspaced.core.discretionaryHyphenWidth)))
    }

    @Test("zero-width break takes no letter spacing")
    func letterSpacingSkipsZeroWidthBreak() {
        let factory = makeFactory()
        let prepared = prepareWithSegments(
            "a\u{200B}b",
            font: font,
            options: PrepareOptions(letterSpacing: 4),
            measurerFactory: factory
        )
        #expect(prepared.segments == ["a", "\u{200B}", "b"])
        #expect(prepared.kinds == [.text, .zeroWidthBreak, .text])
        #expect(prepared.widths[1] == 0)
        #expect(prepared.core.lineEndFitAdvances[1] == 0)
        #expect(prepared.core.lineEndPaintAdvances[1] == 0)

        let expectedWidth = Double(measureDeterministic("a") + measureDeterministic("b")) + 8
        #expect(isClose(Double(measureNaturalWidth(prepared)), expectedWidth))

        let lines = layoutWithLines(prepared, maxWidth: 200, lineHeight: lineHeight).lines
        #expect(lines.map(\.text) == ["a\u{200B}b"])
        if let line = lines.first {
            #expect(isClose(Double(line.width), expectedWidth))
        }
    }

    // MARK: - Whitespace & Pre-Wrap Invariants

    @Test("whitespace-only input stays empty in normal mode")
    func whitespaceOnlyStaysEmpty() {
        let prepared = prepare("  \t\n  ", font: font, measurerFactory: makeFactory())
        let result = layout(prepared, maxWidth: 200, lineHeight: lineHeight)
        #expect(result.lineCount == 0)
        #expect(result.height == 0)
    }

    @Test("normal mode collapses ordinary whitespace runs and trims edges")
    func normalCollapsesWhitespace() {
        let prepared = prepareWithSegments("  Hello\t \n  World  ", font: font, measurerFactory: makeFactory())
        #expect(prepared.segments == ["Hello", " ", "World"])
        #expect(prepared.kinds == [.text, .space, .text])
    }

    @Test("pre-wrap mode keeps ordinary spaces instead of collapsing them")
    func preWrapKeepsOrdinarySpaces() {
        let prepared = prepareWithSegments(
            "  Hello   World  ",
            font: font,
            options: PrepareOptions(whiteSpace: .preWrap),
            measurerFactory: makeFactory()
        )
        #expect(prepared.segments == ["  ", "Hello", "   ", "World", "  "])
        #expect(prepared.kinds == [.preservedSpace, .text, .preservedSpace, .text, .preservedSpace])
    }

    @Test("pre-wrap mode keeps hard breaks as explicit segments")
    func preWrapKeepsHardBreaks() {
        let prepared = prepareWithSegments(
            "Hello\nWorld",
            font: font,
            options: PrepareOptions(whiteSpace: .preWrap),
            measurerFactory: makeFactory()
        )
        #expect(prepared.segments == ["Hello", "\n", "World"])
        #expect(prepared.kinds == [.text, .hardBreak, .text])
    }

    @Test("pre-wrap mode normalizes CRLF and standalone CR into a single hard break")
    func preWrapNormalizesCRLFAndCR() {
        let crlf = prepareWithSegments(
            "Hello\r\nWorld",
            font: font,
            options: PrepareOptions(whiteSpace: .preWrap),
            measurerFactory: makeFactory()
        )
        #expect(crlf.segments == ["Hello", "\n", "World"])
        #expect(crlf.kinds == [.text, .hardBreak, .text])

        let cr = prepareWithSegments(
            "Hello\rWorld",
            font: font,
            options: PrepareOptions(whiteSpace: .preWrap),
            measurerFactory: makeFactory()
        )
        #expect(cr.segments == ["Hello", "\n", "World"])
        #expect(cr.kinds == [.text, .hardBreak, .text])
    }

    @Test("pre-wrap trailing newline adds no extra empty line")
    func preWrapTrailingNewlineAddsNoExtraLine() {
        let one = prepareWithSegments(
            "Hello\n",
            font: font,
            options: PrepareOptions(whiteSpace: .preWrap),
            measurerFactory: makeFactory()
        )
        #expect(layout(one, maxWidth: 200, lineHeight: lineHeight).lineCount == 1)

        let two = prepareWithSegments(
            "Hello\n\n",
            font: font,
            options: PrepareOptions(whiteSpace: .preWrap),
            measurerFactory: makeFactory()
        )
        #expect(layout(two, maxWidth: 200, lineHeight: lineHeight).lineCount == 2)
    }

    @Test("pre-wrap mode keeps tabs as explicit segments")
    func preWrapKeepsTabs() {
        let prepared = prepareWithSegments(
            "Hello\tWorld",
            font: font,
            options: PrepareOptions(whiteSpace: .preWrap),
            measurerFactory: makeFactory()
        )
        #expect(prepared.segments == ["Hello", "\t", "World"])
        #expect(prepared.kinds == [.text, .tab, .text])
    }

    @Test("pre-wrap mode keeps whitespace-only input visible")
    func preWrapWhitespaceOnlyVisible() {
        let prepared = prepare(
            "   ",
            font: font,
            options: PrepareOptions(whiteSpace: .preWrap),
            measurerFactory: makeFactory()
        )
        let result = layout(prepared, maxWidth: 200, lineHeight: lineHeight)
        #expect(result.lineCount == 1)
        #expect(result.height == lineHeight)
    }

    @Test("pre-wrap preserves zero-width space at start and after hard break")
    func preWrapZWSPAtStartAndAfterHardBreak() {
        let leading = prepareWithSegments(
            "\u{200B}Hello",
            font: font,
            options: PrepareOptions(whiteSpace: .preWrap),
            measurerFactory: makeFactory()
        )
        #expect(leading.segments == ["\u{200B}", "Hello"])
        #expect(leading.kinds == [.zeroWidthBreak, .text])

        let afterBreak = prepareWithSegments(
            "Hello\n\u{200B}World",
            font: font,
            options: PrepareOptions(whiteSpace: .preWrap),
            measurerFactory: makeFactory()
        )
        #expect(afterBreak.segments == ["Hello", "\n", "\u{200B}", "World"])
        #expect(afterBreak.kinds == [.text, .hardBreak, .zeroWidthBreak, .text])
    }

    @Test("U+2028 and U+2029 end a line including empty lines between separators")
    func unicodeLineAndParagraphSeparators() {
        let factory = makeFactory()

        for text in ["aaa\u{2028}bbb ccc", "aaa\u{2029}bbb ccc"] {
            let prepared = prepareWithSegments(text, font: font, measurerFactory: factory)
            let result = layoutWithLines(prepared, maxWidth: 1000, lineHeight: lineHeight)
            #expect(result.lines.map(\.text) == ["aaa", "bbb ccc"])
            #expect(collectStreamedLines(prepared, maxWidth: 1000).map(\.text) == ["aaa", "bbb ccc"])
            #expect(layout(prepare(text, font: font, measurerFactory: factory), maxWidth: 1000, lineHeight: lineHeight).lineCount == 2)
        }

        for text in ["aaa\u{2028} \u{2028}bbb", "aaa\u{2029}  \u{2029}bbb", "aaa\u{2028}\u{00AD}\u{2028}bbb"] {
            let prepared = prepareWithSegments(text, font: font, measurerFactory: factory)
            let result = layoutWithLines(prepared, maxWidth: 1000, lineHeight: lineHeight)
            #expect(result.lines.map(\.text) == ["aaa", "", "bbb"])
            #expect(collectStreamedLines(prepared, maxWidth: 1000).map(\.text) == ["aaa", "", "bbb"])
            #expect(layout(prepare(text, font: font, measurerFactory: factory), maxWidth: 1000, lineHeight: lineHeight).lineCount == 3)
        }
    }

    // MARK: - Non-Breaking Spaces & Zero-Width Breaks

    @Test("runs of NBSP, NNBSP, and figure space are visible text that break on overflow")
    func noBreakSpaceRunsBreakOnOverflow() {
        let factory = makeFactory()
        let single = prepareWithSegments("\u{00A0}", font: font, measurerFactory: factory)
        #expect(single.segments == ["\u{00A0}"])
        let singleLayout = layout(single, maxWidth: 200, lineHeight: lineHeight)
        #expect(singleLayout.lineCount == 1)
        #expect(singleLayout.height == lineHeight)

        let run = prepareWithSegments("a \u{00A0}\u{202F}\u{2007} b", font: font, measurerFactory: factory)
        #expect(run.segments == ["a", " ", "\u{00A0}\u{202F}\u{2007}", " ", "b"])
        #expect(run.kinds == [.text, .space, .text, .space, .text])

        let width = CGFloat(measureDeterministic("\u{00A0}\u{202F}")) + 0.1
        #expect(layoutWithLines(run, maxWidth: width, lineHeight: lineHeight).lines.map(\.text) == ["a ", "\u{00A0}\u{202F}", "\u{2007} ", "b"])
        #expect(layout(prepare("a \u{00A0}\u{202F}\u{2007} b", font: font, measurerFactory: factory), maxWidth: width, lineHeight: lineHeight).lineCount == 4)
    }

    @Test("a word holding a figure space takes emergency breaks")
    func figureSpaceWordBreaksOnOverflow() {
        let prepared = prepareWithSegments("tail\u{2007}word", font: font, measurerFactory: makeFactory())
        #expect(prepared.segments == ["tail\u{2007}word"])
        #expect(prepared.kinds == [.text])
        let width = CGFloat(measureDeterministic("tail\u{2007}w")) + 0.1
        #expect(layoutWithLines(prepared, maxWidth: width, lineHeight: lineHeight).lines.map(\.text) == ["tail\u{2007}w", "ord"])
    }

    @Test("zero-width spaces are explicit break opportunities")
    func zeroWidthSpacesBreak() {
        let prepared = prepareWithSegments("alpha\u{200B}beta", font: font, measurerFactory: makeFactory())
        #expect(prepared.segments == ["alpha", "\u{200B}", "beta"])
        #expect(prepared.kinds == [.text, .zeroWidthBreak, .text])

        let alphaWidth = CGFloat(prepared.widths[0])
        #expect(layout(prepared, maxWidth: alphaWidth + 0.1, lineHeight: lineHeight).lineCount == 2)
    }

    // MARK: - Soft Hyphens

    @Test("soft hyphens act as discretionary break points")
    func softHyphensDiscretionaryBreakPoints() {
        let factory = makeFactory()
        let prepared = prepareWithSegments("trans\u{00AD}atlantic", font: font, measurerFactory: factory)
        #expect(prepared.segments == ["trans", "\u{00AD}", "atlantic"])
        #expect(prepared.kinds == [.text, .softHyphen, .text])

        let wide = layoutWithLines(prepared, maxWidth: 200, lineHeight: lineHeight)
        #expect(wide.lineCount == 1)
        #expect(wide.lines.map(\.text) == ["transatlantic"])

        let prefixed = prepareWithSegments("foo trans\u{00AD}atlantic", font: font, measurerFactory: factory)
        let prefixWidth = prefixed.widths[0] + prefixed.widths[1] + prefixed.widths[2] + prefixed.core.discretionaryHyphenWidth
        let softBreakWidth = CGFloat(max(prefixWidth, prefixed.widths[4])) + 0.1
        let narrow = layoutWithLines(prefixed, maxWidth: softBreakWidth, lineHeight: lineHeight)
        #expect(narrow.lineCount == 2)
        #expect(narrow.lines.map(\.text) == ["foo trans-", "atlantic"])
        #expect(isClose(Double(narrow.lines[0].width), Double(prefixWidth)))
        #expect(layout(prefixed, maxWidth: softBreakWidth, lineHeight: lineHeight).lineCount == narrow.lineCount)
    }

    @Test("soft hyphen uses U+2010 hyphen width when preferred, otherwise ASCII hyphen width")
    func softHyphenUnicodeHyphenFallback() {
        let asciiHyphenWidth = DeterministicMeasurer(font: font).measureHyphenWidth()

        let unicodeFactory: (FontDescriptor) -> any TextWidthMeasuring = { descriptor in
            DistinctUnicodeHyphenMeasurer(font: descriptor, prefersUnicodeHyphen: true, unicodeHyphenWidth: 4)
        }
        let withUnicode = prepareWithSegments("trans\u{00AD}atlantic", font: font, measurerFactory: unicodeFactory)
        #expect(isClose(Double(withUnicode.core.discretionaryHyphenWidth), 4))

        let asciiFactory: (FontDescriptor) -> any TextWidthMeasuring = { descriptor in
            DistinctUnicodeHyphenMeasurer(font: descriptor, prefersUnicodeHyphen: false, unicodeHyphenWidth: 4)
        }
        let withASCII = prepareWithSegments("trans\u{00AD}atlantic", font: font, measurerFactory: asciiFactory)
        #expect(isClose(Double(withASCII.core.discretionaryHyphenWidth), Double(asciiHyphenWidth)))
    }

    // MARK: - Segmentation & Line-Break Scan Invariants

    @Test("text segments end at standard line-break opportunities in normal mode")
    func normalModeSegmentationInvariants() {
        let factory = makeFactory()
        let cases: [(text: String, expected: [String])] = [
            ("hello.", ["hello."]),
            ("Hello\u{00A0}world", ["Hello\u{00A0}world"]),
            ("10\u{202F}000", ["10\u{202F}000"]),
            ("a\u{2007}\u{2007}b", ["a\u{2007}\u{2007}b"]),
            ("foo\u{2060}bar", ["foo\u{2060}bar"]),
            ("مرحبا، عالم؟", ["مرحبا،", " ", "عالم؟"]),
            ("नमस्ते। दुनिया॥", ["नमस्ते।", " ", "दुनिया॥"]),
            ("“Whenever", ["“Whenever"]),
            ("said \"hello\" there", ["said", " ", "\"hello\"", " ", "there"]),
            ("“ hello", ["“", " ", "hello"]),
            ("$500", ["$500"]),
            ("500€", ["500€"]),
            ("$(12.35)", ["$(12.35)"]),
            ("-1/12", ["-1/12"]),
            ("window 7:00-9:00 only", ["window", " ", "7:00-", "9:00", " ", "only"]),
            ("SSN 420-69-8008 filed", ["SSN", " ", "420-", "69-", "8008", " ", "filed"]),
            ("foo?bar", ["foo?", "bar"]),
            ("foo—bar", ["foo", "—", "bar"]),
            ("foo…bar", ["foo…", "bar"]),
            ("foo‼bar", ["foo‼", "bar"]),
            ("foo🙂bar", ["foo", "🙂", "bar"]),
            ("=== heading ===", ["===", " ", "heading", " ", "==="]),
            (String(repeating: "(", count: 256), [String(repeating: "(", count: 256)]),
            ("中文，测试。", ["中", "文，", "测", "试。"]),
            ("테스트입니다.", ["테", "스", "트", "입", "니", "다."]),
            ("foo\u{00A0}世界", ["foo\u{00A0}世", "界"]),
            ("서울(Seoul)과", ["서", "울", "(Seoul)", "과"]),
            ("東京(Tokyo)と", ["東", "京", "(Tokyo)", "と"]),
            ("北京(Beijing)和", ["北", "京", "(Beijing)", "和"]),
            ("참조[1]와", ["참", "조", "[1]", "와"]),
            ("AB(CD)", ["AB(CD)"]),
        ]

        for entry in cases {
            let prepared = prepareWithSegments(entry.text, font: font, measurerFactory: factory)
            let expectedKinds: [SegmentBreakKind] = entry.expected.map { $0 == " " ? .space : .text }
            #expect(prepared.segments == entry.expected, "Unexpected segments for \(entry.text)")
            #expect(prepared.kinds == expectedKinds, "Unexpected kinds for \(entry.text)")
        }
    }

    @Test("wordBreak keepAll preserves CJK word runs and breaks at punctuation boundaries")
    func keepAllSegmentationInvariants() {
        let factory = makeFactory()
        let keepAll = PrepareOptions(wordBreak: .keepAll)

        let cases: [(text: String, expected: [String])] = [
            ("中文，测试。", ["中文，", "测试。"]),
            ("한국어테스트", ["한국어테스트"]),
            (String(repeating: "漢", count: 256), [String(repeating: "漢", count: 256)]),
            ("abc日本語", ["abc日本語"]),
            ("123日本語", ["123日本語"]),
            ("abc123日本語", ["abc123日本語"]),
            ("foo_bar日本語", ["foo_bar日本語"]),
            ("foo.bar日本語", ["foo.bar日本語"]),
            ("500円テスト", ["500円テスト"]),
            ("日本語foo.bar", ["日本語foo.bar"]),
            ("foo\u{00A0}世界", ["foo\u{00A0}世界"]),
            ("日本語foo-bar", ["日本語foo-", "bar"]),
            ("日本語foo—bar", ["日本語foo", "—", "bar"]),
            ("foo-bar日本語", ["foo-", "bar日本語"]),
            ("foo—bar日本語", ["foo", "—", "bar日本語"]),
            ("foo?bar日本語", ["foo?", "bar日本語"]),
        ]

        for entry in cases {
            let prepared = prepareWithSegments(entry.text, font: font, options: keepAll, measurerFactory: factory)
            #expect(prepared.segments == entry.expected, "Unexpected keepAll segments for \(entry.text)")
        }

        // Keep-all runs continue after letters that cannot start a line.
        for letter in ["\u{3005}", "\u{303C}", "\u{3035}", "\u{309D}", "\u{30FD}", "\u{30FC}"] {
            let text = "\u{4E2D}\u{6587}\(letter)\u{4E2D}\u{6587}"
            let prepared = prepareWithSegments(text, font: font, options: keepAll, measurerFactory: factory)
            #expect(prepared.segments == [text])
        }
        #expect(prepareWithSegments("\u{30E9}\u{30FC}\u{30E1}\u{30F3}", font: font, options: keepAll, measurerFactory: factory).segments == ["\u{30E9}\u{30FC}\u{30E1}\u{30F3}"])

        // Punctuation still ends a run.
        for punctuation in ["\u{300D}", "\u{3001}", "\u{30FB}"] {
            let text = "\u{4E2D}\u{6587}\(punctuation)\u{4E2D}\u{6587}"
            let prepared = prepareWithSegments(text, font: font, options: keepAll, measurerFactory: factory)
            #expect(prepared.segments == ["\u{4E2D}\u{6587}\(punctuation)", "\u{4E2D}\u{6587}"])
        }

        // Emergency grapheme breaks still apply inside keepAll groups when narrower than a single character.
        for (narrow, expectedLines) in [
            ("\u{4E2D}\u{6587}\u{2605}\u{3001}\u{4E2D}\u{6587}", ["\u{4E2D}", "\u{6587}", "\u{2605}", "\u{3001}", "\u{4E2D}", "\u{6587}"]),
            ("\u{4E2D}\u{6587}\u{300C}\u{2605}\u{4E2D}\u{6587}", ["\u{4E2D}", "\u{6587}", "\u{300C}", "\u{2605}", "\u{4E2D}", "\u{6587}"]),
        ] {
            let prepared = prepareWithSegments(narrow, font: font, options: keepAll, measurerFactory: factory)
            #expect(layoutWithLines(prepared, maxWidth: 16.1, lineHeight: lineHeight).lines.map(\.text) == expectedLines)
            #expect(layout(prepare(narrow, font: font, options: keepAll, measurerFactory: factory), maxWidth: 16.1, lineHeight: lineHeight).lineCount == 6)
        }
    }

    @Test("opening punctuation stays attached to the following word")
    func openingPunctuationStaysAttached() {
        let factory = makeFactory()
        let textBefore = String(repeating: "a", count: 19)

        for opener in ["¡", "¿", "‚", "„", "\u{2E18}"] {
            let prepared = prepareWithSegments("\(textBefore) \(opener)Wort", font: font, measurerFactory: factory)
            #expect(prepared.segments == [textBefore, " ", "\(opener)Wort"])

            let strandedWidth = CGFloat(measureDeterministic("\(textBefore) \(opener)")) + 0.1
            #expect(layoutWithLines(prepared, maxWidth: strandedWidth, lineHeight: lineHeight).lines.map(\.text) == [
                "\(textBefore) ",
                "\(opener)Wort",
            ])
        }
    }

    @Test("URL lines return to the latest hyphen that fits")
    func urlBreaksAtLatestHyphen() {
        let factory = makeFactory()
        let text = "https://alpha-beta-gamma-delta.example.test/path"
        let prepared = prepareWithSegments(text, font: font, measurerFactory: factory)
        #expect(prepared.segments == ["https://alpha-", "beta-", "gamma-", "delta.example.test/path"])

        let width = CGFloat(measureDeterministic("https://alpha-bet")) + 0.1
        let batched = layoutWithLines(prepared, maxWidth: width, lineHeight: lineHeight)
        #expect(batched.lines.first?.text == "https://alpha-")
        #expect(batched.lines.dropFirst().first?.text == "beta-gamma-")
        #expect(collectStreamedLines(prepared, maxWidth: width).map(\.text) == batched.lines.map(\.text))
        #expect(layout(prepared, maxWidth: width, lineHeight: lineHeight).lineCount == batched.lineCount)
        #expect(measureLineStats(prepared, maxWidth: width).lineCount == batched.lineCount)

        let unicodeDash = prepareWithSegments("https://alpha\u{2010}beta\u{2010}gamma.example.test/path", font: font, measurerFactory: factory)
        let unicodeWidth = CGFloat(measureDeterministic("https://alpha\u{2010}b")) + 0.1
        #expect(layoutWithLines(unicodeDash, maxWidth: unicodeWidth, lineHeight: lineHeight).lines.first?.text == "https://alpha\u{2010}")
    }

    @Test("marks ending CJK text keep following text attached where line-break rules keep the pair")
    func cjkTrailingMarksKeepFollowingText() {
        let factory = makeFactory()
        let cases: [(text: String, expected: [String])] = [
            ("甲乙丙.first_week_voltage}户", ["甲", "乙", "丙.first_week_voltage}", "户"]),
            ("甲乙丙,1234户", ["甲", "乙", "丙,1234", "户"]),
            ("甲乙丙)first户", ["甲", "乙", "丙)first", "户"]),
            ("甲乙丙%first户", ["甲", "乙", "丙%first", "户"]),
            ("甲乙丙'first_week户", ["甲", "乙", "丙'first_week", "户"]),
            ("甲乙丙|first_week户", ["甲", "乙", "丙|first_week", "户"]),
            ("甲乙丙/first_week户", ["甲", "乙", "丙/first_week", "户"]),
            ("가나다.first", ["가", "나", "다.first"]),
            ("甲乙丙.foo-bar", ["甲", "乙", "丙.foo-", "bar"]),
            ("甲乙丙?first户", ["甲", "乙", "丙?", "first", "户"]),
            ("甲乙丙。first户", ["甲", "乙", "丙。", "first", "户"]),
            ("中文””tail", ["中", "文””tail"]),
        ]

        for entry in cases {
            let prepared = prepareWithSegments(entry.text, font: font, measurerFactory: factory)
            #expect(prepared.segments == entry.expected, "Unexpected segments for \(entry.text)")
        }

        // A joined run that overflows an empty line still breaks between graphemes.
        let joined = prepareWithSegments("丙.first_week_voltage", font: font, measurerFactory: factory)
        let width = CGFloat(measureDeterministic("丙.first")) + 0.1
        let lines = layoutWithLines(joined, maxWidth: width, lineHeight: lineHeight).lines
        #expect(lines.count > 1)
        #expect(lines.map(\.text).joined() == "丙.first_week_voltage")
        #expect(collectStreamedLines(joined, maxWidth: width).map(\.text) == lines.map(\.text))
    }

    @Test("CJK closing brackets, closing punctuation, and nonstarters cannot start a line")
    func cjkClosingPunctuationAndNonstarters() {
        let factory = makeFactory()

        for close in ["\u{300D}", "\u{300F}", "\u{3011}", "\u{300B}", "\u{3009}", "\u{3015}", "\u{FF09}"] {
            #expect(prepareWithSegments("\u{6587}\(close)\u{6587}", font: font, measurerFactory: factory).segments == ["\u{6587}\(close)", "\u{6587}"])
        }

        for follower in [
            "\u{301E}", "\u{301F}", "\u{FF3D}", "\u{FF5D}", "\u{FF60}", "\u{FF61}", "\u{FF63}", "\u{FF64}",
            "\u{301C}", "\u{303C}", "\u{309B}", "\u{309C}", "\u{30A0}", "\u{FF65}", "\u{3035}",
        ] {
            #expect(prepareWithSegments("\u{6587}\(follower)\u{6587}", font: font, measurerFactory: factory).segments == ["\u{6587}\(follower)", "\u{6587}"])
            #expect(prepareWithSegments("\u{6587}\u{300D}\(follower)\u{30A2}", font: font, measurerFactory: factory).segments == ["\u{6587}\u{300D}\(follower)", "\u{30A2}"])
        }

        #expect(prepareWithSegments("\u{6587}\u{30FD}\u{30A2}", font: font, measurerFactory: factory).segments == ["\u{6587}\u{30FD}", "\u{30A2}"])
    }

    @Test("Hangul compatibility jamo are treated as CJK break units")
    func hangulCompatibilityJamo() {
        let factory = makeFactory()
        let prepared = prepareWithSegments("ㅋㅋㅋ 진짜", font: font, measurerFactory: factory)
        #expect(prepared.segments == ["ㅋ", "ㅋ", "ㅋ", " ", "진", "짜"])

        let width = CGFloat(measureDeterministic("ㅋㅋ")) + 0.1
        let lines = layoutWithLines(prepared, maxWidth: width, lineHeight: lineHeight)
        #expect(lines.lines.map(\.text) == ["ㅋㅋ", "ㅋ ", "진짜"])
        let result = layout(prepared, maxWidth: width, lineHeight: lineHeight)
        #expect(result.lineCount == 3)
        #expect(result.height == lineHeight * 3)
    }

    @Test("adjacent CJK text units stay breakable after visible text")
    func adjacentCJKBreakableAfterVisibleText() {
        let prepared = prepareWithSegments("foo 世界 bar", font: font, measurerFactory: makeFactory())
        #expect(prepared.segments == ["foo", " ", "世", "界", " ", "bar"])

        let width = CGFloat(prepared.widths[0] + prepared.widths[1] + prepared.widths[2]) + 0.1
        let batched = layoutWithLines(prepared, maxWidth: width, lineHeight: lineHeight)
        #expect(batched.lines.map(\.text) == ["foo 世", "界 bar"])
        #expect(collectStreamedLines(prepared, maxWidth: width).map(\.text) == ["foo 世", "界 bar"])
        let result = layout(prepared, maxWidth: width, lineHeight: lineHeight)
        #expect(result.lineCount == 2)
        #expect(result.height == lineHeight * 2)
    }

    @Test("kinsoku clusters stay ordinary units but still take emergency grapheme breaks")
    func kinsokuClustersEmergencyBreaks() {
        let factory = makeFactory()
        let text = "漢。字"
        let prepared = prepareWithSegments(text, font: font, measurerFactory: factory)
        #expect(prepared.segments == ["漢。", "字"])

        let clusterWidth = CGFloat(measureDeterministic("漢。"))
        let cases: [(width: CGFloat, expected: [String])] = [
            (clusterWidth + 0.1, ["漢。", "字"]),
            (clusterWidth - 0.1, ["漢", "。", "字"]),
        ]

        for entry in cases {
            let result = layoutWithLines(prepared, maxWidth: entry.width, lineHeight: lineHeight)
            #expect(result.lines.map(\.text) == entry.expected)
            #expect(collectStreamedLines(prepared, maxWidth: entry.width).map(\.text) == entry.expected)
            var walked: [String] = []
            walkLineRanges(prepared, maxWidth: entry.width) { range in
                walked.append(slicePreparedText(prepared, start: range.start, end: range.end))
            }
            #expect(walked == entry.expected)
            #expect(layout(prepare(text, font: font, measurerFactory: factory), maxWidth: entry.width, lineHeight: lineHeight).lineCount == entry.expected.count)
        }

        let graphemeWidth = CGFloat(measureDeterministic("漢"))
        let brackets = prepareWithSegments("「漢字」。", font: font, measurerFactory: factory)
        #expect(layoutWithLines(brackets, maxWidth: graphemeWidth + 0.1, lineHeight: lineHeight).lines.map(\.text) == ["「", "漢", "字", "」", "。"])

        let numberPunct = prepareWithSegments("1234。b", font: font, measurerFactory: factory)
        let midWidth = CGFloat((measureDeterministic("1234") + measureDeterministic("1234。")) / 2)
        #expect(layoutWithLines(numberPunct, maxWidth: midWidth, lineHeight: lineHeight).lines.map(\.text) == ["1234", "。b"])
    }
}
