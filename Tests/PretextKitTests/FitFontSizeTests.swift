import CoreGraphics
import CoreText
import Testing
@testable import PretextKit

@Suite("fitFontSize")
struct FitFontSizeTests {

    // MARK: - Deterministic Measurers

    private struct RatioMeasurer: TextWidthMeasuring {
        let charWidth: Float

        func measureGraphemeWidths(_ text: String) -> ContiguousArray<Float> {
            ContiguousArray(repeating: charWidth, count: text.count)
        }

        func measureHyphenWidth() -> Float {
            charWidth
        }

        func measureSpaceWidth() -> Float {
            charWidth
        }

        func measureWidth(_ text: String) -> Float {
            Float(text.count) * charWidth
        }
    }

    // MARK: - Helpers

    private func makeHelvetica(size: CGFloat) -> FontDescriptor {
        FontDescriptor(CTFontCreateWithName("Helvetica" as CFString, size, nil))
    }

    private func makeSystemFont(size: CGFloat) -> FontDescriptor {
        let font = CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        return FontDescriptor(font)
    }

    private func prepareLinear(
        _ text: String,
        options: PrepareOptions = PrepareOptions(),
        ratio: CGFloat = 0.5,
        size: CGFloat = 20
    ) -> PreparedText {
        prepare(
            text,
            font: makeHelvetica(size: size),
            options: options,
            useCache: false
        ) { descriptor in
            RatioMeasurer(charWidth: Float(descriptor.size * ratio))
        }
    }

    private func prepareLinearWithSegments(
        _ text: String,
        options: PrepareOptions = PrepareOptions(),
        ratio: CGFloat = 0.5,
        size: CGFloat = 20
    ) -> PreparedTextWithSegments {
        prepareWithSegments(
            text,
            font: makeHelvetica(size: size),
            options: options,
            useCache: false
        ) { descriptor in
            RatioMeasurer(charWidth: Float(descriptor.size * ratio))
        }
    }

    // MARK: - PreparedText.fontSize & Scaling

    @Test("PreparedText and PreparedTextWithSegments expose fontSize and propagate scaled(by:)")
    func preparedFontSizeAndScalingPropagation() {
        let font = makeHelvetica(size: 18)
        let prepared = prepare("Hello world", font: font)
        let scaled = prepared.scaled(by: 1.5)

        #expect(prepared.fontSize == 18)
        #expect(scaled.fontSize == 27)

        let withSegments = prepareWithSegments("Hello world", font: font)
        let scaledWithSegments = withSegments.scaled(by: 0.5)

        #expect(withSegments.fontSize == 18)
        #expect(scaledWithSegments.fontSize == 9)

        let fittedOriginal = fitFontSize(
            prepared,
            fontSizeRange: 8...48,
            maxLines: 1,
            maxWidth: 120
        )
        let fittedScaled = fitFontSize(
            scaled,
            fontSizeRange: 8...48,
            maxLines: 1,
            maxWidth: 120
        )
        #expect(fittedOriginal.fits)
        #expect(fittedScaled.fits)
        #expect(abs(fittedOriginal.fontSize - fittedScaled.fontSize) < 1e-3)
    }

    // MARK: - Single-Line Fitting

    @Test("single-line shrink, grow to max, clamp at min, and exact boundary fit")
    func singleLineShrinkGrowClampAndBoundary() {
        // "Hello World" has 11 graphemes; at ratio 0.5, width(size) = 5.5 * size.
        let prepared = prepareLinear("Hello World", ratio: 0.5, size: 20)

        // Shrink: 5.5 * size = 55 => size = 10.
        let shrunk = fitFontSize(
            prepared,
            fontSizeRange: 6...32,
            maxLines: 1,
            maxWidth: 55
        )
        #expect(shrunk.fits)
        #expect(abs(shrunk.fontSize - 10) < 1e-3)
        #expect(shrunk.lineCount == 1)
        #expect(abs(shrunk.maxLineWidth - 55) < 0.01)

        // Grow up to maxFontSize: 5.5 * 32 = 176 <= 500.
        let grown = fitFontSize(
            prepared,
            fontSizeRange: 6...32,
            maxLines: 1,
            maxWidth: 500
        )
        #expect(grown.fits)
        #expect(grown.fontSize == 32)
        #expect(grown.lineCount == 1)
        #expect(abs(grown.maxLineWidth - 176) < 0.01)

        // Clamp at minFontSize when even 10pt (width 55) overflows maxWidth 40.
        let clamped = fitFontSize(
            prepared,
            fontSizeRange: 10...32,
            maxLines: 1,
            maxWidth: 40
        )
        #expect(!clamped.fits)
        #expect(clamped.fontSize == 10)
        #expect(clamped.lineCount == 2)
        #expect(abs(clamped.maxLineWidth - 25) < 0.01)

        // Exact boundary fit at lower bound (size 10 => width 55).
        let exactMin = fitFontSize(
            prepared,
            fontSizeRange: 10...32,
            maxLines: 1,
            maxWidth: 55
        )
        #expect(exactMin.fits)
        #expect(exactMin.fontSize == 10)
        #expect(exactMin.lineCount == 1)
        #expect(abs(exactMin.maxLineWidth - 55) < 0.01)

        // Exact boundary fit at upper bound (size 20 => width 110).
        let exactMax = fitFontSize(
            prepared,
            fontSizeRange: 10...20,
            maxLines: 1,
            maxWidth: 110
        )
        #expect(exactMax.fits)
        #expect(exactMax.fontSize == 20)
        #expect(exactMax.lineCount == 1)
        #expect(abs(exactMax.maxLineWidth - 110) < 0.01)
    }

    // MARK: - Hard Breaks & Unbreakable Overflow

    @Test("explicit newlines in preWrap exceeding maxLines fail at minFontSize")
    func preWrapHardBreaksExceedingMaxLines() {
        let options = PrepareOptions(whiteSpace: .preWrap)
        let text = "one\ntwo\nthree"
        let prepared = prepareLinear(text, options: options, ratio: 0.5, size: 20)

        let arithmeticTooMany = fitFontSize(
            prepared,
            fontSizeRange: 8...32,
            maxLines: 2,
            maxWidth: 500
        )
        #expect(!arithmeticTooMany.fits)
        #expect(arithmeticTooMany.fontSize == 8)
        #expect(arithmeticTooMany.lineCount == 3)

        let exactTooMany = fitFontSize(
            text,
            font: makeHelvetica,
            fontSizeRange: 8...32,
            maxLines: 2,
            maxWidth: 500,
            options: options,
            useCache: false
        ) { descriptor in
            RatioMeasurer(charWidth: Float(descriptor.size * 0.5))
        }
        #expect(!exactTooMany.fits)
        #expect(exactTooMany.fontSize == 8)
        #expect(exactTooMany.lineCount == 3)

        let arithmeticFits = fitFontSize(
            prepared,
            fontSizeRange: 8...32,
            maxLines: 3,
            maxWidth: 500
        )
        #expect(arithmeticFits.fits)
        #expect(arithmeticFits.fontSize == 32)
        #expect(arithmeticFits.lineCount == 3)
    }

    @Test("single unbreakable word wider than maxWidth enforces width fit")
    func singleUnbreakableWordEnforcesWidthFit() {
        // Single grapheme has breakableWidths == nil, so lineCount stays 1 even on overflow.
        let prepared = prepareLinear("W", ratio: 1.0, size: 20)

        let arithmetic = fitFontSize(
            prepared,
            fontSizeRange: 12...32,
            maxLines: 1,
            maxWidth: 10
        )
        #expect(!arithmetic.fits)
        #expect(arithmetic.fontSize == 12)
        #expect(arithmetic.lineCount == 1)
        #expect(abs(arithmetic.maxLineWidth - 12) < 0.01)

        let exact = fitFontSize(
            "W",
            font: makeHelvetica,
            fontSizeRange: 12...32,
            maxLines: 1,
            maxWidth: 10,
            useCache: false
        ) { descriptor in
            RatioMeasurer(charWidth: Float(descriptor.size))
        }
        #expect(!exact.fits)
        #expect(exact.fontSize == 12)
        #expect(exact.lineCount == 1)
        #expect(abs(exact.maxLineWidth - 12) < 0.01)

        let exactFits = fitFontSize(
            "W",
            font: makeHelvetica,
            fontSizeRange: 12...32,
            maxLines: 1,
            maxWidth: 15,
            precision: 0.05,
            useCache: false
        ) { descriptor in
            RatioMeasurer(charWidth: Float(descriptor.size))
        }
        #expect(exactFits.fits)
        #expect(abs(exactFits.fontSize - 15) <= 0.05)
        #expect(exactFits.lineCount == 1)
        #expect(exactFits.maxLineWidth <= 15 + CGFloat(lineFitEpsilon))
    }

    // MARK: - Multi-Line & Word-Break Policy

    @Test("multi-line fitting scales cleanly for maxLines 2 and 3")
    func multiLineFitting() {
        // "alpha beta" = 10 chars (5*s), "gamma delta" = 11 chars (5.5*s).
        // At maxWidth = 110:
        // - 2 lines fit up to 5.5*s = 110 => s = 20.
        // - 3 lines ("alpha beta" / "gamma" / "delta") fit up to 5*s = 110 => s = 22.
        let text = "alpha beta gamma delta"
        let prepared = prepareLinear(text, ratio: 0.5, size: 16)

        let twoLines = fitFontSize(
            prepared,
            fontSizeRange: 6...40,
            maxLines: 2,
            maxWidth: 110,
            precision: 0.05
        )
        #expect(twoLines.fits)
        #expect(twoLines.lineCount <= 2)
        #expect(twoLines.fontSize >= 19.9 && twoLines.fontSize <= 20.05)
        #expect(twoLines.maxLineWidth <= 110 + CGFloat(lineFitEpsilon))

        let threeLines = fitFontSize(
            prepared,
            fontSizeRange: 6...40,
            maxLines: 3,
            maxWidth: 110,
            precision: 0.05
        )
        #expect(threeLines.fits)
        #expect(threeLines.lineCount <= 3)
        #expect(threeLines.fontSize >= 21.9 && threeLines.fontSize <= 22.05)
        #expect(threeLines.fontSize > twoLines.fontSize)
        #expect(threeLines.maxLineWidth <= 110 + CGFloat(lineFitEpsilon))
    }

    @Test("allowsWordBreaks false rejects mid-word emergency grapheme splits")
    func allowsWordBreaksFalseRejectsMidWordSplits() {
        // "Hi" (2 chars) + " " + "Supercalifragilistic" (20 chars, width = 10*s at ratio 0.5).
        // At maxWidth = 100 and maxLines = 3:
        // - allowsWordBreaks: true allows the 20-char word to split across lines 2 and 3 (fits at s >= 18).
        // - allowsWordBreaks: false requires the 20-char word unbroken on one line (10*s <= 100 => s <= 10).
        let text = "Hi Supercalifragilistic"
        let prepared = prepareLinear(text, ratio: 0.5, size: 16)

        let breakingAllowed = fitFontSize(
            prepared,
            allowsWordBreaks: true,
            fontSizeRange: 6...30,
            maxLines: 3,
            maxWidth: 100,
            precision: 0.05
        )
        let breakingDisallowed = fitFontSize(
            prepared,
            allowsWordBreaks: false,
            fontSizeRange: 6...30,
            maxLines: 3,
            maxWidth: 100,
            precision: 0.05
        )

        #expect(breakingAllowed.fits)
        #expect(breakingAllowed.fontSize >= 18)

        #expect(breakingDisallowed.fits)
        #expect(breakingDisallowed.fontSize >= 9.9 && breakingDisallowed.fontSize <= 10.05)
        #expect(breakingDisallowed.lineCount <= 3)
        #expect(breakingDisallowed.maxLineWidth <= 100 + CGFloat(lineFitEpsilon))

        let exactDisallowed = fitFontSize(
            text,
            allowsWordBreaks: false,
            font: makeHelvetica,
            fontSizeRange: 6...30,
            maxLines: 3,
            maxWidth: 100,
            precision: 0.05,
            useCache: false
        ) { descriptor in
            RatioMeasurer(charWidth: Float(descriptor.size * 0.5))
        }
        #expect(exactDisallowed.fits)
        #expect(exactDisallowed.fontSize >= 9.9 && exactDisallowed.fontSize <= 10.05)
        #expect(exactDisallowed.lineCount <= 3)
        #expect(exactDisallowed.maxLineWidth <= 100 + CGFloat(lineFitEpsilon))
    }

    // MARK: - Fixed Letter Spacing & Nonlinear Optical Size

    @Test("exact overload preserves fixed-point letterSpacing instead of scaling it linearly")
    func fixedPointLetterSpacingExactVsArithmetic() {
        // "ABCD" has 4 graphemes; CSS/Pretext letterSpacing charges 3 internal gaps plus
        // 1 terminal gap = 4 * letterSpacing.
        // With ratio 0.5 and letterSpacing 4pt: true width(s) = 2*s + 16.
        // At maxWidth = 56: exact root is s = 20.0.
        // Arithmetic scaling from base 32 (width 80) predicts 32 * (56 / 80) = 22.4.
        let text = "ABCD"
        let options = PrepareOptions(letterSpacing: 4)
        let preparedAt32 = prepareLinear(text, options: options, ratio: 0.5, size: 32)

        let arithmetic = fitFontSize(
            preparedAt32,
            fontSizeRange: 8...32,
            maxLines: 1,
            maxWidth: 56,
            precision: 0.05
        )
        let exact = fitFontSize(
            text,
            font: makeHelvetica,
            fontSizeRange: 8...32,
            maxLines: 1,
            maxWidth: 56,
            options: options,
            precision: 0.05,
            useCache: false
        ) { descriptor in
            RatioMeasurer(charWidth: Float(descriptor.size * 0.5))
        }

        #expect(exact.fits)
        #expect(abs(exact.fontSize - 20) <= 0.1)
        #expect(exact.lineCount == 1)
        #expect(exact.maxLineWidth <= 56 + CGFloat(lineFitEpsilon))

        // Arithmetic linearly scales tracking down, overestimating font size relative to fixed tracking.
        #expect(arithmetic.fits)
        #expect(abs(arithmetic.fontSize - 22.4) < 0.05)
        #expect(arithmetic.fontSize > exact.fontSize + 2.0)
    }

    @Test("exact overload handles nonlinear 20pt optical-size width step accurately")
    func nonlinearOpticalSizeStepDeterministic() {
        // Simulates a discontinuous optical-size jump at 20pt:
        //   size < 20  => charWidth = 0.50 * size
        //   size >= 20 => charWidth = 0.62 * size
        // "Headline!!" (10 chars):
        //   width(19.9) = 99.5 <= 105 (fits)
        //   width(20.0) = 124.0 > 105 (overflows)
        let text = "Headline!!"
        let exactSingleLine = fitFontSize(
            text,
            font: makeHelvetica,
            fontSizeRange: 10...30,
            maxLines: 1,
            maxWidth: 105,
            precision: 0.05,
            useCache: false
        ) { descriptor in
            let ratio: CGFloat = descriptor.size < 20 ? 0.50 : 0.62
            return RatioMeasurer(charWidth: Float(descriptor.size * ratio))
        }

        #expect(exactSingleLine.fits)
        #expect(exactSingleLine.fontSize < 20)
        #expect(exactSingleLine.fontSize >= 19.9)
        #expect(exactSingleLine.lineCount == 1)
        #expect(exactSingleLine.maxLineWidth <= 105 + CGFloat(lineFitEpsilon))

        // Arithmetic prepared at 30pt (0.62 ratio) underestimates (~16.935pt) because it cannot see the step.
        let preparedAt30 = prepareLinear(text, ratio: 0.62, size: 30)
        let arithmeticSingleLine = fitFontSize(
            preparedAt30,
            fontSizeRange: 10...30,
            maxLines: 1,
            maxWidth: 105,
            precision: 0.05
        )
        #expect(arithmeticSingleLine.fontSize < 17.5)
        #expect(exactSingleLine.fontSize > arithmeticSingleLine.fontSize + 2.0)

        // Multi-line across the same 20pt step.
        let twoWordText = "Headline!! Headline!!"
        let exactMultiLine = fitFontSize(
            twoWordText,
            font: makeHelvetica,
            fontSizeRange: 10...30,
            maxLines: 2,
            maxWidth: 105,
            precision: 0.05,
            useCache: false
        ) { descriptor in
            let ratio: CGFloat = descriptor.size < 20 ? 0.50 : 0.62
            return RatioMeasurer(charWidth: Float(descriptor.size * ratio))
        }
        #expect(exactMultiLine.fits)
        #expect(exactMultiLine.fontSize < 20)
        #expect(exactMultiLine.fontSize >= 19.9)
        #expect(exactMultiLine.lineCount == 2)
        #expect(exactMultiLine.maxLineWidth <= 105 + CGFloat(lineFitEpsilon))
    }

    @Test("real CoreText system font exact fit crossing 20pt optical-size threshold")
    func realCoreTextSystemFontCrossing20pt() {
        let text = "Swift PretextKit Typography"
        let at20 = prepare(text, font: makeSystemFont(size: 20))
        let targetWidth = measureNaturalWidth(at20)
        #expect(targetWidth > 0)

        let result = fitFontSize(
            text,
            fontSizeRange: 10...36,
            maxLines: 1,
            maxWidth: targetWidth,
            precision: 0.25
        ) { size in
            makeSystemFont(size: size)
        }

        #expect(result.fits)
        #expect(result.fontSize >= 10 && result.fontSize <= 36)
        #expect(result.lineCount == 1)
        #expect(result.maxLineWidth <= targetWidth + CGFloat(lineFitEpsilon))

        // Verify fitted size directly against CoreText prepare + measureLineStats.
        let verified = prepare(text, font: makeSystemFont(size: result.fontSize))
        let verifiedStats = measureLineStats(verified, maxWidth: targetWidth)
        #expect(verifiedStats.lineCount == 1)
        #expect(verifiedStats.maxLineWidth <= targetWidth + CGFloat(lineFitEpsilon))
        #expect(abs(verifiedStats.maxLineWidth - result.maxLineWidth) < 0.01)

        // A noticeably larger size must overflow single-line fit.
        let oversized = prepare(text, font: makeSystemFont(size: min(36, result.fontSize + 1.5)))
        let oversizedStats = measureLineStats(oversized, maxWidth: targetWidth)
        #expect(oversizedStats.lineCount > 1 || oversizedStats.maxLineWidth > targetWidth + CGFloat(lineFitEpsilon))
    }

    // MARK: - Edge Cases & Parity

    @Test("edge cases: empty text, non-positive widths, unbounded widths, invalid maxLines, equal bounds")
    func edgeCases() {
        let emptyPrepared = prepareLinear("", ratio: 0.5, size: 16)
        let emptyArithmetic = fitFontSize(
            emptyPrepared,
            fontSizeRange: 10...28,
            maxLines: 1,
            maxWidth: 100
        )
        #expect(emptyArithmetic == FittedFontSize(fits: true, fontSize: 28, lineCount: 0, maxLineWidth: 0))

        let emptyExact = fitFontSize(
            "   \t\n  ",
            font: makeHelvetica,
            fontSizeRange: 10...28,
            maxLines: 1,
            maxWidth: 100,
            useCache: false
        ) { descriptor in
            RatioMeasurer(charWidth: Float(descriptor.size * 0.5))
        }
        #expect(emptyExact == FittedFontSize(fits: true, fontSize: 28, lineCount: 0, maxLineWidth: 0))

        let prepared = prepareLinear("Hello world", ratio: 0.5, size: 16)

        // maxWidth <= 0 (including negative and -infinity).
        for badWidth: CGFloat in [0, -25, -.infinity] {
            let arithmetic = fitFontSize(
                prepared,
                fontSizeRange: 10...28,
                maxLines: 1,
                maxWidth: badWidth
            )
            #expect(!arithmetic.fits)
            #expect(arithmetic.fontSize == 10)

            let exact = fitFontSize(
                "Hello world",
                font: makeHelvetica,
                fontSizeRange: 10...28,
                maxLines: 1,
                maxWidth: badWidth,
                useCache: false
            ) { descriptor in
                RatioMeasurer(charWidth: Float(descriptor.size * 0.5))
            }
            #expect(!exact.fits)
            #expect(exact.fontSize == 10)
        }

        // maxWidth = .infinity and .nan.
        for unboundedWidth: CGFloat in [.infinity, .nan] {
            let arithmetic = fitFontSize(
                prepared,
                fontSizeRange: 10...28,
                maxLines: 1,
                maxWidth: unboundedWidth
            )
            #expect(arithmetic.fits)
            #expect(arithmetic.fontSize == 28)
            #expect(arithmetic.lineCount == 1)

            let exact = fitFontSize(
                "Hello world",
                font: makeHelvetica,
                fontSizeRange: 10...28,
                maxLines: 1,
                maxWidth: unboundedWidth,
                useCache: false
            ) { descriptor in
                RatioMeasurer(charWidth: Float(descriptor.size * 0.5))
            }
            #expect(exact.fits)
            #expect(exact.fontSize == 28)
            #expect(exact.lineCount == 1)
        }

        // maxLines <= 0.
        for badLines in [0, -2] {
            let arithmetic = fitFontSize(
                prepared,
                fontSizeRange: 10...28,
                maxLines: badLines,
                maxWidth: 500
            )
            #expect(!arithmetic.fits)
            #expect(arithmetic.fontSize == 10)

            let exact = fitFontSize(
                "Hello world",
                font: makeHelvetica,
                fontSizeRange: 10...28,
                maxLines: badLines,
                maxWidth: 500,
                useCache: false
            ) { descriptor in
                RatioMeasurer(charWidth: Float(descriptor.size * 0.5))
            }
            #expect(!exact.fits)
            #expect(exact.fontSize == 10)
        }

        // Equal bounds 24...24 (both fitting and overflowing).
        let equalFits = fitFontSize(
            prepared,
            fontSizeRange: 24...24,
            maxLines: 1,
            maxWidth: 500
        )
        #expect(equalFits.fits)
        #expect(equalFits.fontSize == 24)
        #expect(equalFits.lineCount == 1)

        let equalOverflows = fitFontSize(
            prepared,
            fontSizeRange: 24...24,
            maxLines: 1,
            maxWidth: 40
        )
        #expect(!equalOverflows.fits)
        #expect(equalOverflows.fontSize == 24)

        let exactEqualOverflows = fitFontSize(
            "Hello world",
            font: makeHelvetica,
            fontSizeRange: 24...24,
            maxLines: 1,
            maxWidth: 40,
            useCache: false
        ) { descriptor in
            RatioMeasurer(charWidth: Float(descriptor.size * 0.5))
        }
        #expect(!exactEqualOverflows.fits)
        #expect(exactEqualOverflows.fontSize == 24)
    }

    @Test("PreparedText and PreparedTextWithSegments produce identical FittedFontSize results")
    func preparedAndPreparedWithSegmentsParity() {
        let text = "The quick brown fox jumps over supercalifragilistic lazy dogs"
        let prepared = prepareLinear(text, ratio: 0.5, size: 16)
        let withSegments = prepareLinearWithSegments(text, ratio: 0.5, size: 16)

        for maxLines in [1, 2, 3] {
            for allowsWordBreaks in [true, false] {
                let lhs = fitFontSize(
                    prepared,
                    allowsWordBreaks: allowsWordBreaks,
                    fontSizeRange: 8...32,
                    maxLines: maxLines,
                    maxWidth: 160,
                    precision: 0.1
                )
                let rhs = fitFontSize(
                    withSegments,
                    allowsWordBreaks: allowsWordBreaks,
                    fontSizeRange: 8...32,
                    maxLines: maxLines,
                    maxWidth: 160,
                    precision: 0.1
                )
                #expect(lhs == rhs)
            }
        }
    }

    // MARK: - Audit Regression Tests

    @Test("empty text with invalid maxLines or non-positive maxWidth fails without probing")
    func emptyTextWithInvalidConstraintsReturnsFitsFalseWithoutProbing() {
        let emptyPrepared = prepareLinear("", ratio: 0.5, size: 16)
        let expected = FittedFontSize(fits: false, fontSize: 10, lineCount: 0, maxLineWidth: 0)

        for badLines in [0, -2] {
            let arithmetic = fitFontSize(
                emptyPrepared,
                fontSizeRange: 10...28,
                maxLines: badLines,
                maxWidth: 100
            )
            #expect(arithmetic == expected)

            var probeCount = 0
            let exactEmpty = fitFontSize(
                "",
                font: makeHelvetica,
                fontSizeRange: 10...28,
                maxLines: badLines,
                maxWidth: 100,
                useCache: false
            ) { descriptor in
                probeCount += 1
                return RatioMeasurer(charWidth: Float(descriptor.size * 0.5))
            }
            #expect(exactEmpty == expected)
            #expect(probeCount == 0)

            let exactWhitespace = fitFontSize(
                "   \t\n  ",
                font: makeHelvetica,
                fontSizeRange: 10...28,
                maxLines: badLines,
                maxWidth: 100,
                useCache: false
            ) { descriptor in
                probeCount += 1
                return RatioMeasurer(charWidth: Float(descriptor.size * 0.5))
            }
            #expect(exactWhitespace == expected)
            #expect(probeCount == 0)
        }

        for badWidth: CGFloat in [0, -25, -.infinity] {
            let arithmetic = fitFontSize(
                emptyPrepared,
                fontSizeRange: 10...28,
                maxLines: 1,
                maxWidth: badWidth
            )
            #expect(arithmetic == expected)

            var probeCount = 0
            let exactEmpty = fitFontSize(
                "",
                font: makeHelvetica,
                fontSizeRange: 10...28,
                maxLines: 1,
                maxWidth: badWidth,
                useCache: false
            ) { descriptor in
                probeCount += 1
                return RatioMeasurer(charWidth: Float(descriptor.size * 0.5))
            }
            #expect(exactEmpty == expected)
            #expect(probeCount == 0)
        }
    }

    @Test("Dekker/Brent secant safeguard converges within precision on kinked step curves")
    func secantSafeguardConvergesOnKinkedStepCurves() {
        let precision: CGFloat = 0.25
        let maxWidth: CGFloat = 100

        // Low-side step kink, high-side step kink, and steep flat-tail curve all transitioning at 40pt.
        let curves: [(CGFloat) -> CGFloat] = [
            { size in size < 40 ? 90 + (size - 8) * 0.1 : 150 + (size - 40) * 0.1 },
            { size in size < 40 ? 50 + (size - 8) * 0.1 : 110 + (size - 40) * 0.1 },
            { size in
                if size < 40 {
                    let t = (size - 8) / 32
                    let t2 = t * t
                    let t4 = t2 * t2
                    return 92 + 7.5 * t4 * t4
                }
                return 100.5 + (size - 40) * 2.5
            },
        ]

        for widthCurve in curves {
            var probeCount = 0
            let result = fitFontSize(
                "A",
                font: makeHelvetica,
                fontSizeRange: 8...72,
                maxLines: 1,
                maxWidth: maxWidth,
                precision: precision,
                useCache: false
            ) { descriptor in
                probeCount += 1
                return RatioMeasurer(charWidth: Float(widthCurve(descriptor.size)))
            }

            #expect(result.fits)
            #expect(result.lineCount == 1)
            #expect(result.fontSize >= 40 - precision && result.fontSize <= 40)
            #expect(result.maxLineWidth <= maxWidth + CGFloat(lineFitEpsilon))
            #expect(probeCount <= 24)
        }
    }

    @Test("large-ideal fine precision bisects past 1e-5 nudge and preserves sub-millipt precision")
    func largeIdealFinePrecisionConvergesWithinPrecision() {
        // Sub-1e-3 precision is preserved for multi-line bisection: `fontSize + finePrecision` must overflow.
        let finePrecision: CGFloat = 1e-4
        let multiLinePrepared = prepareLinear("alpha beta gamma delta", ratio: 0.5, size: 16)
        let fineMultiLine = fitFontSize(
            multiLinePrepared,
            fontSizeRange: 6...40,
            maxLines: 2,
            maxWidth: 110,
            precision: finePrecision
        )
        #expect(fineMultiLine.fits)
        #expect(fineMultiLine.lineCount <= 2)
        #expect(fineMultiLine.maxLineWidth <= 110 + CGFloat(lineFitEpsilon))
        let justAbove = fitFontSize(
            multiLinePrepared,
            fontSizeRange: (fineMultiLine.fontSize + finePrecision)...(fineMultiLine.fontSize + finePrecision),
            maxLines: 2,
            maxWidth: 110,
            precision: finePrecision
        )
        #expect(!justAbove.fits)

        // Large-ideal single-line where `ideal * 1e-5 >> precision` (at 1e14, several prime widths
        // cause Double rounding to overshoot `maxWidth + lineFitEpsilon`, entering the nudge + bisect path).
        let hugeMaxWidth: CGFloat = 1e14
        let largePrecision: CGFloat = 1.0
        for width in [3, 7, 11, 13, 17, 19, 23, 29] {
            let prepared = prepareLinear("A", ratio: CGFloat(width), size: 1)
            let expectedIdeal = hugeMaxWidth / CGFloat(width)
            let result = fitFontSize(
                prepared,
                fontSizeRange: 1...hugeMaxWidth,
                maxLines: 1,
                maxWidth: hugeMaxWidth,
                precision: largePrecision
            )

            #expect(result.fits)
            #expect(result.lineCount == 1)
            #expect(result.maxLineWidth <= hugeMaxWidth + CGFloat(lineFitEpsilon))
            #expect(result.fontSize >= expectedIdeal - largePrecision)
            #expect(result.fontSize <= expectedIdeal + largePrecision)
        }
    }
}
