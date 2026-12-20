import CoreText
import Foundation

/// Protocol abstracting text width measurement so deterministic test measurers
/// can be injected in place of CoreText during unit testing.
protocol TextWidthMeasuring {
    func measureDiscretionaryHyphenWidth() -> Float
    func measureGlyphCount(_ text: String) -> Int
    func measureGraphemeWidths(_ text: String) -> ContiguousArray<Float>
    func measureHyphenWidth() -> Float
    func measureSpaceWidth() -> Float
    func measureWidth(_ text: String) -> Float
}

extension TextWidthMeasuring {
    func measureDiscretionaryHyphenWidth() -> Float {
        measureHyphenWidth()
    }

    func measureGlyphCount(_ text: String) -> Int {
        text.count
    }
}

/// Measures text segment widths using CoreText's CTLine.
///
/// Reuses a mutable attributed string to reduce allocation overhead
/// during the measurement phase. Each measurer is bound to a single font,
/// using a thread-local private `CTFont` copy to avoid cross-thread CoreText
/// font contention during concurrent `prepare()` calls.
///
/// Thread safety: Each measurer instance should be used from a single thread.
/// The shared `SegmentMetricsCache` handles cross-thread coordination.
final class SegmentMeasurer: TextWidthMeasuring {
    private let font: CTFont
    private let mutableAttrString: CFMutableAttributedString

    init(font: CTFont) {
        self.font = sharedMetricsCache.threadLocalFontCopy(for: font)
        self.mutableAttrString = CFAttributedStringCreateMutable(kCFAllocatorDefault, 0)
        CFAttributedStringReplaceString(mutableAttrString, CFRangeMake(0, 0), " " as CFString)
        CFAttributedStringSetAttribute(mutableAttrString, CFRangeMake(0, 1), kCTFontAttributeName, self.font)
    }

    /// Measures the width of a visible hyphen for a chosen soft-hyphen break.
    ///
    /// Prefers `U+2010` HYPHEN when the primary font provides a glyph for it
    /// with positive advance (matching pretext 1.0), otherwise falls back to
    /// ASCII `"-"`.
    func measureDiscretionaryHyphenWidth() -> Float {
        var char: UniChar = 0x2010
        var glyph: CGGlyph = 0
        if CTFontGetGlyphsForCharacters(font, &char, &glyph, 1), glyph != 0 {
            let width = measureWidth("\u{2010}")
            if width > 0 {
                return width
            }
        }
        return measureHyphenWidth()
    }

    /// Measures per-grapheme widths for a segment (for overflow-wrap breaking).
    ///
    /// Pre-allocates the result array to avoid incremental growth.
    func measureGraphemeWidths(_ text: String) -> ContiguousArray<Float> {
        let count = text.count
        var widths = ContiguousArray<Float>()
        widths.reserveCapacity(count)
        for char in text {
            widths.append(measureWidth(String(char)))
        }
        return widths
    }

    /// Measures the width of a visible ASCII hyphen character in this font.
    func measureHyphenWidth() -> Float {
        measureWidth("-")
    }

    /// Measures the width of a space character in this font.
    func measureSpaceWidth() -> Float {
        measureWidth(" ")
    }

    /// Measures the width of a text segment using CTLine.
    func measureWidth(_ text: String) -> Float {
        let cfStr = text as CFString
        let len = CFStringGetLength(cfStr)
        let currentLen = CFAttributedStringGetLength(mutableAttrString)
        CFAttributedStringReplaceString(mutableAttrString, CFRangeMake(0, currentLen), cfStr)
        CFAttributedStringSetAttribute(mutableAttrString, CFRangeMake(0, len), kCTFontAttributeName, font)
        let line = CTLineCreateWithAttributedString(mutableAttrString)
        return Float(CTLineGetTypographicBounds(line, nil, nil, nil))
    }
}
