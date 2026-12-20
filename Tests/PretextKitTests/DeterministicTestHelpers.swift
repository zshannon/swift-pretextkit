import CoreGraphics
import CoreText
import Foundation
import Testing

@testable import PretextKit

// MARK: - Measurement Counter

/// Thread-safe counter box for recording measurement calls made by `DeterministicMeasurer`.
final class MeasurementCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count: Int = 0
    private var _measuredTexts: [String] = []

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }

    var measuredTexts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _measuredTexts
    }

    func record(_ text: String) {
        lock.lock()
        _count += 1
        _measuredTexts.append(text)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        _count = 0
        _measuredTexts.removeAll()
        lock.unlock()
    }
}

// MARK: - Deterministic Measurer

/// Deterministic text width measurer ported from `chenglou/pretext` 1.0 `src/layout.test.ts`.
struct DeterministicMeasurer: TextWidthMeasuring, Sendable {
    let fontSize: Double
    let joinersTakeNoAdvance: Bool
    let counter: MeasurementCounter?

    init(
        fontSize: Double = 16,
        joinersTakeNoAdvance: Bool = false,
        counter: MeasurementCounter? = nil
    ) {
        self.fontSize = fontSize
        self.joinersTakeNoAdvance = joinersTakeNoAdvance
        self.counter = counter
    }

    init(
        font: FontDescriptor,
        joinersTakeNoAdvance: Bool = false,
        counter: MeasurementCounter? = nil
    ) {
        self.fontSize = Double(font.size)
        self.joinersTakeNoAdvance = joinersTakeNoAdvance
        self.counter = counter
    }

    func measureWidth(_ text: String) -> Float {
        counter?.record(text)

        var width: Double = 0
        var previousWasDecimalDigit = false

        for scalar in text.unicodeScalars {
            let code = scalar.value
            // Real fonts give ZWSP and bidi controls no advance.
            if Self.isZeroAdvanceControl(code) { continue }
            if joinersTakeNoAdvance && (code == 0x2060 || code == 0xFEFF) { continue }

            if code == 0x0020 {
                width += fontSize * 0.33
                previousWasDecimalDigit = false
            } else if code == 0x0009 {
                width += fontSize * 1.32
                previousWasDecimalDigit = false
            } else if scalar.properties.isEmojiPresentation || code == 0xFE0F {
                width += fontSize
                previousWasDecimalDigit = false
            } else if scalar.properties.generalCategory == .decimalNumber {
                width += fontSize * (previousWasDecimalDigit ? 0.48 : 0.52)
                previousWasDecimalDigit = true
            } else if Self.isWideCharacter(code) {
                width += fontSize
                previousWasDecimalDigit = false
            } else if Self.punctuationScalars.contains(scalar) {
                width += fontSize * 0.4
                previousWasDecimalDigit = false
            } else {
                width += fontSize * 0.6
                previousWasDecimalDigit = false
            }
        }

        return Float(width)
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

    static func isWideCharacter(_ code: UInt32) -> Bool {
        (code >= 0x4E00 && code <= 0x9FFF)
            || (code >= 0x3400 && code <= 0x4DBF)
            || (code >= 0xF900 && code <= 0xFAFF)
            || (code >= 0x2F800 && code <= 0x2FA1F)
            || (code >= 0x20000 && code <= 0x2A6DF)
            || (code >= 0x2A700 && code <= 0x2B73F)
            || (code >= 0x2B740 && code <= 0x2B81F)
            || (code >= 0x2B820 && code <= 0x2CEAF)
            || (code >= 0x2CEB0 && code <= 0x2EBEF)
            || (code >= 0x2EBF0 && code <= 0x2EE5D)
            || (code >= 0x30000 && code <= 0x3134F)
            || (code >= 0x31350 && code <= 0x323AF)
            || (code >= 0x323B0 && code <= 0x33479)
            || (code >= 0x3000 && code <= 0x303F)
            || (code >= 0x3040 && code <= 0x309F)
            || (code >= 0x30A0 && code <= 0x30FF)
            || (code >= 0x3130 && code <= 0x318F)
            || (code >= 0xAC00 && code <= 0xD7AF)
            || (code >= 0xFF00 && code <= 0xFFEF)
    }

    private static func isZeroAdvanceControl(_ code: UInt32) -> Bool {
        code == 0x200B
            || code == 0x061C
            || code == 0x200E
            || code == 0x200F
            || (code >= 0x202A && code <= 0x202E)
            || (code >= 0x2066 && code <= 0x2069)
    }

    private static let punctuationScalars: Set<Unicode.Scalar> = Set(
        ".,!?;:%)]}'\"\u{201D}\u{2019}\u{00BB}\u{203A}\u{2026}\u{2014}-".unicodeScalars
    )
}

// MARK: - Test Helpers

func makeTestFont(size: CGFloat = 16, name: String = "Helvetica") -> FontDescriptor {
    let ctFont = CTFontCreateWithName(name as CFString, size, nil)
    return FontDescriptor(ctFont)
}

func nextTabAdvance(lineWidth: Double, spaceWidth: Double, tabSize: Int = 8) -> Double {
    let tabStopAdvance = spaceWidth * Double(tabSize)
    let remainder = lineWidth.truncatingRemainder(dividingBy: tabStopAdvance)
    return remainder == 0 ? tabStopAdvance : tabStopAdvance - remainder
}

func getSegmentGraphemes(_ text: String) -> [String] {
    text.map(String.init)
}

func slicePreparedText(
    _ prepared: PreparedTextWithSegments,
    start: LayoutCursor,
    end: LayoutCursor
) -> String {
    if start.segmentIndex == end.segmentIndex {
        guard start.segmentIndex >= 0, start.segmentIndex < prepared.segments.count else {
            return ""
        }
        let graphemes = getSegmentGraphemes(prepared.segments[start.segmentIndex])
        let lo = min(max(start.graphemeIndex, 0), graphemes.count)
        let hi = min(max(end.graphemeIndex, lo), graphemes.count)
        return graphemes[lo..<hi].joined()
    }

    var result = ""
    if start.segmentIndex < end.segmentIndex {
        for segmentIndex in max(start.segmentIndex, 0)..<end.segmentIndex {
            guard segmentIndex < prepared.segments.count else { break }
            let segment = prepared.segments[segmentIndex]
            if segmentIndex == start.segmentIndex && start.graphemeIndex > 0 {
                let graphemes = getSegmentGraphemes(segment)
                let lo = min(start.graphemeIndex, graphemes.count)
                result += graphemes[lo...].joined()
            } else {
                result += segment
            }
        }
    }

    if end.graphemeIndex > 0, end.segmentIndex >= 0, end.segmentIndex < prepared.segments.count {
        let graphemes = getSegmentGraphemes(prepared.segments[end.segmentIndex])
        let hi = min(end.graphemeIndex, graphemes.count)
        result += graphemes[..<hi].joined()
    }

    return result
}

func reconstructFromLineBoundaries(
    _ prepared: PreparedTextWithSegments,
    lines: [LayoutLine]
) -> String {
    lines.map { slicePreparedText(prepared, start: $0.start, end: $0.end) }.joined()
}

func collectStreamedLines(
    _ prepared: PreparedTextWithSegments,
    maxWidth: CGFloat,
    start: LayoutCursor = .start
) -> [LayoutLine] {
    var lines: [LayoutLine] = []
    var cursor = start
    // A stream that goes past a line per unit, plus one, fails instead of running on.
    let most = prepared.segments.joined().utf16.count + 1

    while let line = layoutNextLine(prepared, maxWidth: maxWidth, start: cursor) {
        lines.append(line)
        if lines.count > most {
            Issue.record("layoutNextLine gives more than \(most) lines")
            break
        }
        cursor = line.end
    }

    return lines
}

func terminalCursor(_ prepared: PreparedTextWithSegments) -> LayoutCursor {
    LayoutCursor(segmentIndex: prepared.segments.count, graphemeIndex: 0)
}

// MARK: - Test Corpus (from pretext 1.0 src/test-data.ts)

enum TestCorpus {
    static let texts: [(label: String, text: String)] = [
        // Latin
        (
            label: "Latin update",
            text: "Just tried the new update and it's so much better. The performance improvements are really noticeable, especially on older devices."
        ),
        (
            label: "Latin compatibility",
            text: "Does anyone know if this works with the latest version? I've been having some issues since the upgrade."
        ),
        (
            label: "Latin short",
            text: "This is exactly what I was looking for. Simple, clean, and does exactly what it says on the tin."
        ),
        (
            label: "Latin caching",
            text: "The key insight is that you can cache word measurements separately from layout results. This gives you the best of both worlds."
        ),
        (
            label: "Latin punctuation",
            text: "Performance is critical for this kind of library. If you can't measure hundreds of text blocks per frame, it's not useful for real applications."
        ),
        (
            label: "Latin hyphenation",
            text: "One thing I noticed is that the line breaking algorithm doesn't handle hyphenation. Is that on the roadmap?"
        ),

        // Arabic
        (
            label: "Arabic",
            text: "هذا النص باللغة العربية لاختبار دعم الاتجاه من اليمين إلى اليسار في مكتبة تخطيط النص"
        ),
        (
            label: "Arabic short",
            text: "مرحبا بالعالم، هذه تجربة لقياس النص العربي وكسر الأسطر بشكل صحيح"
        ),

        // Hebrew
        (
            label: "Hebrew",
            text: "זהו טקסט בעברית כדי לבדוק תמיכה בכיוון מימין לשמאל בספריית פריסת הטקסט"
        ),
        (
            label: "Hebrew short",
            text: "שלום עולם, זוהי בדיקה למדידת טקסט עברי ושבירת שורות"
        ),

        // Mixed LTR + RTL
        (
            label: "Mixed en+ar",
            text: "The meeting is scheduled for يوم الثلاثاء at the main office. Please bring your مستندات with you."
        ),
        (
            label: "Mixed report",
            text: "According to the report by محمد الأحمد, the results show significant improvement in performance."
        ),
        (
            label: "Mixed en+he",
            text: "The project name is פרויקט חדש and it was started last month by the research team."
        ),
        (
            label: "Mixed version",
            text: "Version 3.2.1 של התוכנה was released on January 15th with many improvements."
        ),

        // CJK
        (
            label: "Chinese",
            text: "这是一段中文文本，用于测试文本布局库对中日韩字符的支持。每个字符之间都可以断行。"
        ),
        (
            label: "Chinese short",
            text: "性能测试显示，新的文本测量方法比传统方法快了将近一千五百倍。"
        ),
        (
            label: "Japanese",
            text: "これはテキストレイアウトライブラリのテストです。日本語のテキストを正しく処理できるか確認します。"
        ),
        (
            label: "Japanese short",
            text: "パフォーマンスは非常に重要です。フレームごとに数百のテキストブロックを測定する必要があります。"
        ),
        (
            label: "Korean",
            text: "이것은 텍스트 레이아웃 라이브러리의 테스트입니다. 한국어 텍스트를 올바르게 처리할 수 있는지 확인합니다."
        ),

        // Thai
        (
            label: "Thai",
            text: "นี่คือข้อความทดสอบสำหรับไลบรารีจัดวางข้อความ ทดสอบการตัดคำภาษาไทย"
        ),

        // Emoji
        (
            label: "Emoji mixed",
            text: "The quick 🦊 jumped over the lazy 🐕 and then went home 🏠 to rest 😴 for the night."
        ),
        (
            label: "Emoji dense",
            text: "Great work! 👏👏👏 This is exactly what we needed 🎯 for the project 🚀"
        ),

        // Mixed everything
        (
            label: "Multi-script",
            text: "Hello مرحبا שלום 你好 こんにちは 안녕하세요 สวัสดี — a greeting in seven scripts!"
        ),
        (
            label: "Numbers+RTL",
            text: "The price is $42.99 (approximately ٤٢٫٩٩ ريال or ₪158.50) including tax."
        ),

        // Edge cases
        (label: "Empty", text: ""),
        (label: "Single char", text: "A"),
        (label: "Whitespace", text: "   "),
        (label: "Newlines", text: "Hello\nWorld\nMultiple\nLines"),
        (
            label: "Long word",
            text: "Superlongwordwithoutanyspacesthatshouldjustoverflowthelineandkeepgoing"
        ),
        (
            label: "Long mixed",
            text: "In the heart of القاهرة القديمة, you can find ancient mosques alongside modern cafés. The city's history spans millennia. كل شارع يحكي قصة مختلفة about the rich cultural heritage."
        ),
    ]
}
