import CoreGraphics
import CoreText
import Foundation
import Testing

@testable import PretextKit

@Suite("Corpus and CoreText tests", .serialized)
struct CorpusAndCoreTextTests {
    private static let comparisonWidths: [CGFloat] = [120, 200, 320]
    private static let consistencyWidths: [CGFloat] = [0, 1, 20, 60, 120, 200, 320, 600, 1000]
    private static let letterSpacings: [CGFloat] = [-0.5, 0, 2.0]
    private static let lineHeight: CGFloat = 20
    private static let scaleFactors: [CGFloat] = [0.5, 1.5, 2.0]
    private static let scaleWidths: [CGFloat] = [60, 120, 200, 320]

    private let font = makeTestFont(size: 16)

    // MARK: - 1. Cross-API Consistency

    @Test("All 30 corpus entries match across layout, measureLineStats, walkLineRanges, and layoutWithLines")
    func crossAPIConsistency() {
        #expect(TestCorpus.texts.count == 30)

        for entry in TestCorpus.texts {
            let prepared = prepare(entry.text, font: font) { DeterministicMeasurer(font: $0) }
            let preparedWithSegs = prepareWithSegments(entry.text, font: font) {
                DeterministicMeasurer(font: $0)
            }

            for maxWidth in Self.consistencyWidths {
                let compactLayout = layout(prepared, maxWidth: maxWidth, lineHeight: Self.lineHeight)
                let segLayout = layout(preparedWithSegs, maxWidth: maxWidth, lineHeight: Self.lineHeight)
                let compactStats = measureLineStats(prepared, maxWidth: maxWidth)
                let segStats = measureLineStats(preparedWithSegs, maxWidth: maxWidth)
                let fullLines = layoutWithLines(preparedWithSegs, maxWidth: maxWidth, lineHeight: Self.lineHeight)

                var compactRanges: [LayoutLineRange] = []
                let compactWalkCount = walkLineRanges(prepared, maxWidth: maxWidth) { compactRanges.append($0) }

                var segRanges: [LayoutLineRange] = []
                let segWalkCount = walkLineRanges(preparedWithSegs, maxWidth: maxWidth) { segRanges.append($0) }

                #expect(
                    compactLayout.lineCount == compactStats.lineCount,
                    "[\(entry.label)] w=\(maxWidth): layout=\(compactLayout.lineCount) != measureLineStats=\(compactStats.lineCount)"
                )
                #expect(
                    compactLayout.lineCount == segLayout.lineCount,
                    "[\(entry.label)] w=\(maxWidth): compact layout=\(compactLayout.lineCount) != seg layout=\(segLayout.lineCount)"
                )
                #expect(
                    segLayout.lineCount == compactWalkCount,
                    "[\(entry.label)] w=\(maxWidth): layout=\(segLayout.lineCount) != walkLineRanges(prepared)=\(compactWalkCount)"
                )
                #expect(
                    compactWalkCount == segWalkCount,
                    "[\(entry.label)] w=\(maxWidth): walkLineRanges(prepared)=\(compactWalkCount) != walkLineRanges(segs)=\(segWalkCount)"
                )
                #expect(
                    segWalkCount == fullLines.lineCount,
                    "[\(entry.label)] w=\(maxWidth): walkLineRanges(segs)=\(segWalkCount) != layoutWithLines=\(fullLines.lineCount)"
                )
                #expect(
                    compactStats.maxLineWidth == segStats.maxLineWidth,
                    "[\(entry.label)] w=\(maxWidth): compact maxLineWidth=\(compactStats.maxLineWidth) != seg maxLineWidth=\(segStats.maxLineWidth)"
                )

                let expectedMaxWidth = fullLines.lines.map(\.width).max() ?? 0
                #expect(
                    abs(compactStats.maxLineWidth - expectedMaxWidth) <= 0.001,
                    "[\(entry.label)] w=\(maxWidth): maxLineWidth=\(compactStats.maxLineWidth) != expected=\(expectedMaxWidth)"
                )
                #expect(
                    compactRanges.count == fullLines.lines.count,
                    "[\(entry.label)] w=\(maxWidth): compactRanges.count=\(compactRanges.count) != fullLines.count=\(fullLines.lines.count)"
                )
                #expect(
                    segRanges.count == fullLines.lines.count,
                    "[\(entry.label)] w=\(maxWidth): segRanges.count=\(segRanges.count) != fullLines.count=\(fullLines.lines.count)"
                )

                for index in 0..<min(compactRanges.count, fullLines.lines.count) {
                    let expected = fullLines.lines[index]
                    #expect(compactRanges[index].start == expected.start, "[\(entry.label)] w=\(maxWidth) line \(index) compact start mismatch")
                    #expect(compactRanges[index].end == expected.end, "[\(entry.label)] w=\(maxWidth) line \(index) compact end mismatch")
                    #expect(abs(compactRanges[index].width - expected.width) <= 0.001, "[\(entry.label)] w=\(maxWidth) line \(index) compact width mismatch")
                }

                for index in 0..<min(segRanges.count, fullLines.lines.count) {
                    let expected = fullLines.lines[index]
                    #expect(segRanges[index].start == expected.start, "[\(entry.label)] w=\(maxWidth) line \(index) seg start mismatch")
                    #expect(segRanges[index].end == expected.end, "[\(entry.label)] w=\(maxWidth) line \(index) seg end mismatch")
                    #expect(abs(segRanges[index].width - expected.width) <= 0.001, "[\(entry.label)] w=\(maxWidth) line \(index) seg width mismatch")
                }
            }
        }
    }

    @Test("Streaming layoutNextLine matches layoutWithLines across all 30 corpus entries")
    func streamingLayoutNextLineConsistency() {
        for entry in TestCorpus.texts {
            let preparedWithSegs = prepareWithSegments(entry.text, font: font) {
                DeterministicMeasurer(font: $0)
            }

            for maxWidth in Self.consistencyWidths {
                let fullLines = layoutWithLines(preparedWithSegs, maxWidth: maxWidth, lineHeight: Self.lineHeight)
                let streamed = collectStreamedLines(preparedWithSegs, maxWidth: maxWidth)

                #expect(
                    streamed.count == fullLines.lines.count,
                    "[\(entry.label)] w=\(maxWidth): streamed count=\(streamed.count) != layoutWithLines count=\(fullLines.lines.count)"
                )

                for index in 0..<min(streamed.count, fullLines.lines.count) {
                    let got = streamed[index]
                    let expected = fullLines.lines[index]
                    #expect(got.text == expected.text, "[\(entry.label)] w=\(maxWidth) line \(index): text '\(got.text)' != '\(expected.text)'")
                    #expect(abs(got.width - expected.width) <= 0.001, "[\(entry.label)] w=\(maxWidth) line \(index): width \(got.width) != \(expected.width)")
                    #expect(got.start == expected.start, "[\(entry.label)] w=\(maxWidth) line \(index): start mismatch")
                    #expect(got.end == expected.end, "[\(entry.label)] w=\(maxWidth) line \(index): end mismatch")
                }
            }
        }
    }

    @Test("Streaming layoutNextLineRange and materializeLineRange match layoutWithLines across all 30 corpus entries")
    func streamingLineRangesAndMaterializeConsistency() {
        for entry in TestCorpus.texts {
            let prepared = prepare(entry.text, font: font) { DeterministicMeasurer(font: $0) }
            let preparedWithSegs = prepareWithSegments(entry.text, font: font) {
                DeterministicMeasurer(font: $0)
            }
            let maxLines = entry.text.utf16.count + 1

            for maxWidth in Self.consistencyWidths {
                let fullLines = layoutWithLines(preparedWithSegs, maxWidth: maxWidth, lineHeight: Self.lineHeight)
                let compactRanges = collectStreamedRanges(
                    label: entry.label,
                    maxLines: maxLines,
                    maxWidth: maxWidth,
                    prepared: prepared
                )
                let segRanges = collectStreamedRanges(
                    label: entry.label,
                    maxLines: maxLines,
                    maxWidth: maxWidth,
                    prepared: preparedWithSegs
                )

                #expect(
                    compactRanges.count == fullLines.lines.count,
                    "[\(entry.label)] w=\(maxWidth): compact streamed ranges=\(compactRanges.count) != layoutWithLines=\(fullLines.lines.count)"
                )
                #expect(
                    segRanges.count == fullLines.lines.count,
                    "[\(entry.label)] w=\(maxWidth): seg streamed ranges=\(segRanges.count) != layoutWithLines=\(fullLines.lines.count)"
                )

                for index in 0..<min(segRanges.count, fullLines.lines.count) {
                    let expected = fullLines.lines[index]
                    let materialized = materializeLineRange(preparedWithSegs, line: segRanges[index])

                    #expect(materialized.text == expected.text, "[\(entry.label)] w=\(maxWidth) line \(index): materialized text '\(materialized.text)' != '\(expected.text)'")
                    #expect(abs(materialized.width - expected.width) <= 0.001, "[\(entry.label)] w=\(maxWidth) line \(index): materialized width \(materialized.width) != \(expected.width)")
                    #expect(materialized.start == expected.start, "[\(entry.label)] w=\(maxWidth) line \(index): materialized start mismatch")
                    #expect(materialized.end == expected.end, "[\(entry.label)] w=\(maxWidth) line \(index): materialized end mismatch")
                }

                for index in 0..<min(compactRanges.count, fullLines.lines.count) {
                    let expected = fullLines.lines[index]
                    #expect(compactRanges[index].start == expected.start, "[\(entry.label)] w=\(maxWidth) line \(index): compact range start mismatch")
                    #expect(compactRanges[index].end == expected.end, "[\(entry.label)] w=\(maxWidth) line \(index): compact range end mismatch")
                    #expect(abs(compactRanges[index].width - expected.width) <= 0.001, "[\(entry.label)] w=\(maxWidth) line \(index): compact range width mismatch")
                }
            }
        }
    }

    // MARK: - 2. measureNaturalWidth

    @Test("measureNaturalWidth agrees across handles and fits single line in normal mode")
    func naturalWidthNormalMode() {
        for entry in TestCorpus.texts {
            let prepared = prepare(entry.text, font: font) { DeterministicMeasurer(font: $0) }
            let preparedWithSegs = prepareWithSegments(entry.text, font: font) {
                DeterministicMeasurer(font: $0)
            }

            let compactNatural = measureNaturalWidth(prepared)
            let segNatural = measureNaturalWidth(preparedWithSegs)

            #expect(
                compactNatural == segNatural,
                "[\(entry.label)]: measureNaturalWidth(prepared)=\(compactNatural) != measureNaturalWidth(segs)=\(segNatural)"
            )

            let isBlank = entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if isBlank {
                #expect(compactNatural == 0, "[\(entry.label)]: blank text naturalWidth should be 0, got \(compactNatural)")
                #expect(
                    layout(prepared, maxWidth: compactNatural, lineHeight: Self.lineHeight).lineCount == 0,
                    "[\(entry.label)]: blank text should lay out to 0 lines"
                )
            } else {
                #expect(compactNatural > 0, "[\(entry.label)]: non-blank text naturalWidth should be > 0")
                let lineCount = layout(prepared, maxWidth: compactNatural, lineHeight: Self.lineHeight).lineCount
                #expect(
                    lineCount == 1,
                    "[\(entry.label)]: expected 1 line at naturalWidth=\(compactNatural), got \(lineCount)"
                )
            }
        }
    }

    @Test("measureNaturalWidth matches widest forced line under preWrap mode")
    func naturalWidthPreWrapMode() {
        let options = PrepareOptions(whiteSpace: .preWrap)

        for entry in TestCorpus.texts {
            let prepared = prepare(entry.text, font: font, options: options) {
                DeterministicMeasurer(font: $0)
            }
            let preparedWithSegs = prepareWithSegments(entry.text, font: font, options: options) {
                DeterministicMeasurer(font: $0)
            }

            let compactNatural = measureNaturalWidth(prepared)
            let segNatural = measureNaturalWidth(preparedWithSegs)
            let unwrapped = layoutWithLines(
                preparedWithSegs,
                maxWidth: .greatestFiniteMagnitude,
                lineHeight: Self.lineHeight
            )
            let expectedMaxWidth = unwrapped.lines.map(\.width).max() ?? 0

            #expect(
                compactNatural == segNatural,
                "[\(entry.label)] preWrap: naturalWidth mismatch \(compactNatural) != \(segNatural)"
            )
            #expect(
                abs(compactNatural - expectedMaxWidth) <= 0.001,
                "[\(entry.label)] preWrap: naturalWidth=\(compactNatural) != widest forced line=\(expectedMaxWidth)"
            )

            if entry.text.isEmpty {
                #expect(compactNatural == 0, "[\(entry.label)] preWrap: empty naturalWidth should be 0")
                #expect(unwrapped.lineCount == 0, "[\(entry.label)] preWrap: empty should have 0 lines")
            } else {
                let atNaturalCount = layout(prepared, maxWidth: compactNatural, lineHeight: Self.lineHeight).lineCount
                #expect(
                    atNaturalCount == unwrapped.lineCount,
                    "[\(entry.label)] preWrap: lineCount at naturalWidth (\(atNaturalCount)) != forced lineCount (\(unwrapped.lineCount))"
                )
            }

            if entry.label == "Newlines" {
                #expect(unwrapped.lineCount == 4, "[Newlines] preWrap should produce 4 forced lines, got \(unwrapped.lineCount)")
            }
        }
    }

    // MARK: - 3. scaled(by:)

    @Test("scaled(by:) scales measureNaturalWidth proportionally and preserves line counts")
    func scaledPreparedText() {
        for entry in TestCorpus.texts {
            let base = prepare(entry.text, font: font) { DeterministicMeasurer(font: $0) }
            let baseSegs = prepareWithSegments(entry.text, font: font) { DeterministicMeasurer(font: $0) }
            let baseNatural = measureNaturalWidth(base)

            for factor in Self.scaleFactors {
                let scaled = base.scaled(by: factor)
                let scaledSegs = baseSegs.scaled(by: factor)

                let scaledNatural = measureNaturalWidth(scaled)
                let scaledSegsNatural = measureNaturalWidth(scaledSegs)
                let expectedNatural = baseNatural * factor
                let tolerance = max(0.01, expectedNatural * 1e-4)

                #expect(
                    abs(scaledNatural - expectedNatural) <= tolerance,
                    "[\(entry.label)] factor=\(factor): naturalWidth=\(scaledNatural), expected=\(expectedNatural)"
                )
                #expect(
                    abs(scaledSegsNatural - expectedNatural) <= tolerance,
                    "[\(entry.label)] factor=\(factor): segs naturalWidth=\(scaledSegsNatural), expected=\(expectedNatural)"
                )

                for width in Self.scaleWidths {
                    let baseCount = layout(base, maxWidth: width, lineHeight: Self.lineHeight).lineCount
                    let scaledCount = layout(
                        scaled,
                        maxWidth: width * factor,
                        lineHeight: Self.lineHeight * factor
                    ).lineCount
                    let scaledSegsCount = layout(
                        scaledSegs,
                        maxWidth: width * factor,
                        lineHeight: Self.lineHeight * factor
                    ).lineCount

                    #expect(
                        scaledCount == baseCount,
                        "[\(entry.label)] factor=\(factor) w=\(width): scaled count=\(scaledCount) != base count=\(baseCount)"
                    )
                    #expect(
                        scaledSegsCount == baseCount,
                        "[\(entry.label)] factor=\(factor) w=\(width): scaledSegs count=\(scaledSegsCount) != base count=\(baseCount)"
                    )
                }
            }
        }
    }

    // MARK: - 4. letterSpacing

    @Test("letterSpacing stays non-negative across corpus and expands Latin natural width")
    func letterSpacingSanity() {
        for entry in TestCorpus.texts {
            var naturalWidthsBySpacing: [CGFloat: CGFloat] = [:]

            for spacing in Self.letterSpacings {
                let options = PrepareOptions(letterSpacing: spacing)
                let prepared = prepare(entry.text, font: font, options: options) {
                    DeterministicMeasurer(font: $0)
                }
                let preparedWithSegs = prepareWithSegments(entry.text, font: font, options: options) {
                    DeterministicMeasurer(font: $0)
                }

                let natural = measureNaturalWidth(prepared)
                let segNatural = measureNaturalWidth(preparedWithSegs)
                naturalWidthsBySpacing[spacing] = natural

                #expect(
                    natural == segNatural,
                    "[\(entry.label)] letterSpacing=\(spacing): naturalWidth mismatch \(natural) != \(segNatural)"
                )
                #expect(
                    natural >= 0,
                    "[\(entry.label)] letterSpacing=\(spacing): negative naturalWidth \(natural)"
                )

                let laidOut = layoutWithLines(preparedWithSegs, maxWidth: 200, lineHeight: Self.lineHeight)
                for (index, line) in laidOut.lines.enumerated() {
                    #expect(
                        line.width >= 0,
                        "[\(entry.label)] letterSpacing=\(spacing) line \(index): negative width \(line.width)"
                    )
                }
            }

            if entry.label.hasPrefix("Latin"),
               let baseline = naturalWidthsBySpacing[0],
               let expanded = naturalWidthsBySpacing[2.0]
            {
                #expect(
                    expanded > baseline,
                    "[\(entry.label)]: letterSpacing=2.0 naturalWidth (\(expanded)) should be > baseline (\(baseline))"
                )
            }
        }
    }

    // MARK: - 5. CoreText CTFramesetter Comparison

    @Test("CoreText prepare matches CTFramesetter within tolerance across all 30 corpus entries")
    func coreTextFramesetterComparison() {
        for entry in TestCorpus.texts {
            let isBlank = entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let options = entry.text.contains("\n")
                ? PrepareOptions(whiteSpace: .preWrap)
                : PrepareOptions(whiteSpace: .normal)
            let prepared = prepare(entry.text, font: font, options: options)

            if isBlank {
                for maxWidth in Self.comparisonWidths {
                    let count = layout(prepared, maxWidth: maxWidth, lineHeight: Self.lineHeight).lineCount
                    #expect(count == 0, "[\(entry.label)] w=\(maxWidth): blank text should produce 0 lines, got \(count)")
                }
                continue
            }

            let naturalWidth = measureNaturalWidth(prepared)
            #expect(naturalWidth > 0, "[\(entry.label)]: non-blank CoreText naturalWidth should be > 0")

            let tolerance = entry.label.hasPrefix("Latin") ? 1 : 2
            for maxWidth in Self.comparisonWidths {
                let pretextCount = layout(prepared, maxWidth: maxWidth, lineHeight: Self.lineHeight).lineCount
                let statsCount = measureLineStats(prepared, maxWidth: maxWidth).lineCount
                let referenceCount = referenceLineCount(entry.text, font: font.font, maxWidth: maxWidth)

                #expect(
                    pretextCount == statsCount,
                    "[\(entry.label)] w=\(maxWidth): layout=\(pretextCount) != measureLineStats=\(statsCount)"
                )
                #expect(
                    pretextCount >= 1,
                    "[\(entry.label)] w=\(maxWidth): non-blank text should produce at least 1 line"
                )
                #expect(
                    abs(pretextCount - referenceCount) <= tolerance,
                    "[\(entry.label)] w=\(maxWidth): pretext=\(pretextCount), CTFramesetter=\(referenceCount), tolerance=\(tolerance)"
                )
            }
        }
    }

    // MARK: - Helpers

    private func collectStreamedRanges(
        label: String,
        maxLines: Int,
        maxWidth: CGFloat,
        prepared: PreparedText
    ) -> [LayoutLineRange] {
        var ranges: [LayoutLineRange] = []
        var cursor = LayoutCursor.start

        while let range = layoutNextLineRange(prepared, maxWidth: maxWidth, start: cursor) {
            ranges.append(range)
            if ranges.count > maxLines {
                Issue.record("[\(label)] w=\(maxWidth): layoutNextLineRange(prepared) exceeded \(maxLines) lines")
                break
            }
            cursor = range.end
        }

        return ranges
    }

    private func collectStreamedRanges(
        label: String,
        maxLines: Int,
        maxWidth: CGFloat,
        prepared: PreparedTextWithSegments
    ) -> [LayoutLineRange] {
        var ranges: [LayoutLineRange] = []
        var cursor = LayoutCursor.start

        while let range = layoutNextLineRange(prepared, maxWidth: maxWidth, start: cursor) {
            ranges.append(range)
            if ranges.count > maxLines {
                Issue.record("[\(label)] w=\(maxWidth): layoutNextLineRange(segs) exceeded \(maxLines) lines")
                break
            }
            cursor = range.end
        }

        return ranges
    }

    private func referenceLineCount(_ text: String, font: CTFont, maxWidth: CGFloat) -> Int {
        guard !text.isEmpty else { return 0 }
        let attrs = [kCTFontAttributeName: font] as CFDictionary
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs) else {
            return 0
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: maxWidth, height: 100000), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, nil)
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        return lines.count
    }
}
