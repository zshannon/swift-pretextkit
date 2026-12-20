import Foundation

// MARK: - CJK Detection

/// Returns true if the string contains any CJK ideograph, kana, hangul, or fullwidth character.
///
/// Covers: CJK Unified Ideographs, Extensions A–J, Compatibility Ideographs,
/// CJK Symbols, Hiragana, Katakana, Hangul Syllables, Hangul Compatibility Jamo,
/// and Halfwidth/Fullwidth Forms.
func isCJK(_ s: String) -> Bool {
    for scalar in s.unicodeScalars {
        if isCJKScalar(scalar) {
            return true
        }
    }
    return false
}

func isCJKScalar(_ scalar: Unicode.Scalar) -> Bool {
    let c = scalar.value
    return (c >= 0x4E00 && c <= 0x9FFF)       // CJK Unified Ideographs
        || (c >= 0x3400 && c <= 0x4DBF)       // CJK Extension A
        || (c >= 0x20000 && c <= 0x2A6DF)     // CJK Extension B
        || (c >= 0x2A700 && c <= 0x2B73F)     // CJK Extension C
        || (c >= 0x2B740 && c <= 0x2B81F)     // CJK Extension D
        || (c >= 0x2B820 && c <= 0x2CEAF)     // CJK Extension E
        || (c >= 0x2CEB0 && c <= 0x2EBEF)     // CJK Extension F
        || (c >= 0x2EBF0 && c <= 0x2EE5D)     // CJK Extension I
        || (c >= 0x30000 && c <= 0x3134F)     // CJK Extension G
        || (c >= 0x31350 && c <= 0x323AF)     // CJK Extension H
        || (c >= 0x323B0 && c <= 0x33479)     // CJK Extension J
        || (c >= 0xF900 && c <= 0xFAFF)       // CJK Compatibility Ideographs
        || (c >= 0x2F800 && c <= 0x2FA1F)     // CJK Compatibility Supplement
        || (c >= 0x3000 && c <= 0x303F)       // CJK Symbols and Punctuation
        || (c >= 0x3040 && c <= 0x309F)       // Hiragana
        || (c >= 0x30A0 && c <= 0x30FF)       // Katakana
        || (c >= 0x3130 && c <= 0x318F)       // Hangul Compatibility Jamo
        || (c >= 0x31F0 && c <= 0x31FF)       // Katakana Phonetic Extensions
        || (c >= 0xAC00 && c <= 0xD7AF)       // Hangul Syllables
        || (c >= 0xFF00 && c <= 0xFFEF)       // Halfwidth and Fullwidth Forms
}

// MARK: - Kinsoku Sets

/// Characters prohibited at the start of a line (kinsoku-start / line-start prohibited).
/// Closing brackets, periods, commas, iteration marks, and other trailing punctuation in CJK.
let kinsokuStartScalars: Set<Unicode.Scalar> = [
    "\u{00B0}",  // °
    "\u{2019}",  // ’
    "\u{201D}",  // ”
    "\u{2026}",  // …
    "\u{2032}",  // ′
    "\u{2033}",  // ″
    "\u{3001}",  // 、
    "\u{3002}",  // 。
    "\u{3005}",  // 々 (CJK ideographic iteration mark)
    "\u{3009}",  // 〉
    "\u{300B}",  // 》
    "\u{300D}",  // 」
    "\u{300F}",  // 』
    "\u{3011}",  // 】
    "\u{3015}",  // 〕
    "\u{3017}",  // 〗
    "\u{3019}",  // 〙
    "\u{301B}",  // 〛
    "\u{301C}",  // 〜
    "\u{301E}",  // 〞
    "\u{301F}",  // 〟
    "\u{3035}",  // 〵
    "\u{303B}",  // 〻
    "\u{303C}",  // 〼
    "\u{309B}",  // ゛
    "\u{309C}",  // ゜
    "\u{309D}",  // ゝ
    "\u{309E}",  // ゞ
    "\u{30A0}",  // ゠
    "\u{30FB}",  // ・
    "\u{30FC}",  // ー
    "\u{30FD}",  // ヽ
    "\u{30FE}",  // ヾ
    "\u{FF01}",  // ！
    "\u{FF05}",  // ％
    "\u{FF09}",  // ）
    "\u{FF0C}",  // ，
    "\u{FF0E}",  // ．
    "\u{FF1A}",  // ：
    "\u{FF1B}",  // ；
    "\u{FF1F}",  // ？
    "\u{FF3D}",  // ］
    "\u{FF5D}",  // ｝
    "\u{FF5E}",  // ～
    "\u{FF60}",  // ｠
    "\u{FF61}",  // ｡
    "\u{FF63}",  // ｣
    "\u{FF64}",  // ､
    "\u{FF65}",  // ･
]

/// Characters prohibited at the end of a line (kinsoku-end / line-end prohibited).
/// Opening brackets and similar opening punctuation in CJK and Latin.
let kinsokuEndScalars: Set<Unicode.Scalar> = [
    "\u{00A1}",  // ¡
    "\u{00BF}",  // ¿
    "\u{2018}",  // ‘
    "\u{201A}",  // ‚
    "\u{201C}",  // “
    "\u{201E}",  // „
    "\u{2E18}",  // ⸘
    "\u{3008}",  // 〈
    "\u{300A}",  // 《
    "\u{300C}",  // 「
    "\u{300E}",  // 『
    "\u{3010}",  // 【
    "\u{3014}",  // 〔
    "\u{3016}",  // 〖
    "\u{3018}",  // 〘
    "\u{301A}",  // 〚
    "\u{301D}",  // 〝
    "\u{FF08}",  // （
    "\u{FF3B}",  // ［
    "\u{FF5B}",  // ｛
    "\u{FF5F}",  // ｟
    "\u{FF62}",  // ｢
]

/// Left-sticky (trailing) punctuation that merges with the preceding segment.
let leftStickyPunctuation: Set<Unicode.Scalar> = [
    ".", ",", ":", "!", "?", ";", "%",
    ")", "]", "}",
    "\u{2019}",  // ’
    "\u{201D}",  // ”
    "'", "\"",
]

// MARK: - Script & Character Classification

/// Whether a scalar is an Arabic script character.
func isArabicScript(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    return (v >= 0x0600 && v <= 0x06FF)       // Arabic
        || (v >= 0x0750 && v <= 0x077F)       // Arabic Supplement
        || (v >= 0x0870 && v <= 0x089F)       // Arabic Extended-B
        || (v >= 0x08A0 && v <= 0x08FF)       // Arabic Extended-A
        || (v >= 0xFB50 && v <= 0xFDFF)       // Arabic Presentation Forms-A
        || (v >= 0xFE70 && v <= 0xFEFF)       // Arabic Presentation Forms-B
        || (v >= 0x10EC0 && v <= 0x10EFF)     // Arabic Extended-C
        || (v >= 0x1EE00 && v <= 0x1EEFF)     // Arabic Mathematical Alphabetic Symbols
}

/// Whether a string contains any Arabic script character.
func containsArabicScript(_ text: String) -> Bool {
    text.unicodeScalars.contains { isArabicScript($0) }
}

/// Whether a scalar belongs to a cursive/joined script whose letters connect and
/// do not receive inter-letter spacing (Arabic, Syriac, N'Ko, Mandaic, Mongolian,
/// Phags-pa, Hanifi Rohingya, Adlam).
func isJoinedScriptScalar(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    if v < 0x0600 { return false }
    return isArabicScript(scalar)
        || (v >= 0x0700 && v <= 0x074F)       // Syriac
        || (v >= 0x07C0 && v <= 0x07FF)       // N'Ko
        || (v >= 0x0840 && v <= 0x085F)       // Mandaic
        || (v >= 0x0860 && v <= 0x086F)       // Syriac Supplement
        || (v >= 0x1800 && v <= 0x18AF)       // Mongolian
        || (v >= 0xA840 && v <= 0xA87F)       // Phags-pa
        || (v >= 0x10D00 && v <= 0x10D3F)     // Hanifi Rohingya
        || (v >= 0x11660 && v <= 0x1167F)     // Mongolian Supplement
        || (v >= 0x1E900 && v <= 0x1E95F)     // Adlam
}

/// Whether a string contains any cursive/joined script character.
func containsCursiveScript(_ text: String) -> Bool {
    text.unicodeScalars.contains { isJoinedScriptScalar($0) }
}

/// Alias for `containsCursiveScript(_:)` used by measurement and rich-inline passes.
func isJoinedScript(_ text: String) -> Bool {
    containsCursiveScript(text)
}

/// Whether `character` is a grapheme cluster whose leading non-ignorable scalar
/// belongs to a cursive/joined script (which does not receive inter-letter spacing).
func isJoinedGrapheme(_ character: Character) -> Bool {
    guard let scalar = character.unicodeScalars.first(where: { !isDefaultIgnorableForSpacing($0) }) else {
        return false
    }
    return isJoinedScriptScalar(scalar)
}

@inline(__always)
private func isDefaultIgnorableForSpacing(_ scalar: Unicode.Scalar) -> Bool {
    if isBidiControlScalar(scalar) {
        return true
    }
    let v = scalar.value
    return v == 0x200B || v == 0x200C || v == 0x200D || v == 0x2060 || v == 0xFEFF
}

/// Whether a scalar belongs to a Southeast Asian dictionary-breaking script (UAX #14 `SA`:
/// Thai, Lao, Myanmar, Khmer, Tai Le, New Tai Lue, Tai Tham, Tai Viet, Ahom).
///
/// Only runs containing these scalars invoke `CFStringTokenizer`.
func isComplexContextScalar(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    if v < 0x0E01 { return false }
    if v <= 0x0E4E { return v != 0x0E3F && !(v >= 0x0E3B && v <= 0x0E3E) } // Thai
    if v >= 0x0E81 && v <= 0x0EDF {
        return (v <= 0x0EBC) || (v >= 0x0EC0 && v <= 0x0ECE) || (v >= 0x0EDC) // Lao
    }
    if v >= 0x1000 && v <= 0x109F {
        return v <= 0x103F || v == 0x104F || (v >= 0x1050 && v <= 0x108F) || v >= 0x109A // Myanmar
    }
    if v >= 0x1780 && v <= 0x17DD {
        return v <= 0x17D3 || v == 0x17D7 || v == 0x17DC || v == 0x17DD // Khmer
    }
    if v >= 0x1950 && v <= 0x1974 { return true }       // Tai Le
    if v >= 0x1980 && v <= 0x19C9 { return true }       // New Tai Lue
    if v >= 0x1A20 && v <= 0x1A7F { return true }       // Tai Tham
    if v >= 0xA9E0 && v <= 0xA9FF { return true }       // Myanmar Extended-B
    if v >= 0xAA60 && v <= 0xAA7F { return true }       // Myanmar Extended-A
    if v >= 0xAA80 && v <= 0xAAC2 { return true }       // Tai Viet
    if v >= 0x11700 && v <= 0x1172B { return true }     // Ahom
    return false
}

/// Whether a scalar is ordinary collapsible ASCII whitespace (SPACE, TAB, LF, CR, FF).
func isCollapsibleWhitespaceScalar(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x0009, 0x000A, 0x000C, 0x000D, 0x0020:
        return true
    default:
        return false
    }
}

/// Whether a scalar is an explicit Unicode bidi control character.
func isBidiControlScalar(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    return v == 0x061C
        || v == 0x200E
        || v == 0x200F
        || (v >= 0x202A && v <= 0x202E)
        || (v >= 0x2066 && v <= 0x2069)
}

/// Whether a scalar is a Unicode combining mark.
func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool {
    let category = scalar.properties.generalCategory
    return category == .nonspacingMark
        || category == .spacingMark
        || category == .enclosingMark
}

/// Whether a scalar is a decimal digit (any script).
func isDecimalDigit(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.numericType == .decimal
}

/// Whether a scalar has Unicode general category Letter (`\p{L}`) or Number (`\p{N}`).
func isLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .decimalNumber, .letterNumber, .lowercaseLetter, .modifierLetter,
         .otherLetter, .otherNumber, .titlecaseLetter, .uppercaseLetter:
        return true
    default:
        return false
    }
}

/// Classify a scalar's segment break kind (mode-independent base classification).
///
/// No-break spaces (NBSP U+00A0, NNBSP U+202F, figure space U+2007) and word joiners
/// (WJ U+2060, ZWNBSP U+FEFF) are classified as `.text` per Pretext 1.0 so the line-break
/// scanner decides their breaks and overflow runs remain breakable at grapheme boundaries.
func classifyBreakKind(_ scalar: Unicode.Scalar) -> SegmentBreakKind {
    switch scalar.value {
    case 0x0009:
        return .tab
    case 0x000A, 0x000C, 0x000D, 0x2028, 0x2029:
        return .hardBreak
    case 0x0020:
        return .space
    case 0x0085:
        return .control
    case 0x00AD:
        return .softHyphen
    case 0x200B:
        return .zeroWidthBreak
    default:
        return .text
    }
}

/// Whether the character closes a quote (right single/double quote, ASCII quotes).
func isClosingQuote(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar {
    case "\"", "'", "\u{2019}", "\u{201D}":
        return true
    default:
        return false
    }
}

/// Whether the character opens a quote.
func isOpeningQuote(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar {
    case "\u{2018}", "\u{201C}":
        return true
    default:
        return false
    }
}

/// Whether the string ends with a closing quote character.
func endsWithClosingQuote(_ text: String) -> Bool {
    guard let last = text.unicodeScalars.last else { return false }
    return isClosingQuote(last)
}

// MARK: - UAX #14 Line Break Classification

/// Compact UAX #14 line-breaking class for the direct line-break scanner.
enum LineBreakClass: UInt8 {
    case al
    case b2
    case ba
    case bk
    case cl
    case cm
    case cpNarrow
    case cr
    case eb
    case em
    case ex
    case gl
    case hy
    case id
    case in_
    case is_
    case lf
    case nl
    case ns
    case nu
    case opNarrow
    case opWide
    case po
    case pr
    case qu
    case quPf
    case quPi
    case ri
    case sa
    case sp
    case sy
    case wj
    case zw
    case zwj

    /// Whether this class counts as East Asian for UAX #14 LB19a quotation mark rules.
    var isEastAsianForQuotes: Bool {
        switch self {
        case .cl, .eb, .em, .id, .ns, .opWide:
            return true
        default:
            return false
        }
    }
}

/// Classifies a Unicode scalar into its UAX #14 `LineBreakClass`.
func classifyLineBreak(_ scalar: Unicode.Scalar) -> LineBreakClass {
    let v = scalar.value

    // Fast path: ASCII (U+0000..U+007F)
    if v < 0x80 {
        switch v {
        case 0x09, 0x20:
            return .sp
        case 0x0A:
            return .lf
        case 0x0C:
            return .bk
        case 0x0D:
            return .cr
        case 0x21, 0x3F:
            return .ex
        case 0x22, 0x27:
            return .qu
        case 0x24:
            return .pr
        case 0x25:
            return .po
        case 0x28, 0x5B, 0x7B:
            return .opNarrow
        case 0x29, 0x5D:
            return .cpNarrow
        case 0x2C, 0x2E, 0x3A, 0x3B:
            return .is_
        case 0x2D:
            return .hy
        case 0x2F:
            return .sy
        case 0x30...0x39:
            return .nu
        case 0x7C:
            return .ba
        case 0x7D:
            return .cl
        default:
            return .al
        }
    }

    // Fast path: Latin-1 Supplement (U+0080..U+00FF)
    if v <= 0xFF {
        switch v {
        case 0x85:
            return .nl
        case 0xA0:
            return .gl
        case 0xA1, 0xBF:
            return .opNarrow
        case 0xA2, 0xB0:
            return .po
        case 0xA3, 0xA5:
            return .pr
        case 0xAB:
            return .quPi
        case 0xAD:
            return .ba
        case 0xBB:
            return .quPf
        default:
            return .al
        }
    }

    // Special glue / format / break controls above U+00FF
    switch v {
    case 0x034F, 0x035C...0x0362, 0x0F0C, 0x2007, 0x2011, 0x202F:
        return .gl
    case 0x060C, 0x061B, 0x066B, 0x066C:
        return .is_
    case 0x061F, 0x203C, 0x2047...0x2049, 0xFE15, 0xFE16, 0xFE56, 0xFE57, 0xFF01, 0xFF1F:
        return .ex
    case 0x0964, 0x0965, 0x104A, 0x104B, 0x17D4, 0x17D5,
         0x2000...0x2006, 0x2008...0x200A, 0x2010, 0x2012, 0x2013, 0x3000:
        return .ba
    case 0x0E3F:
        return .pr
    case 0x200B:
        return .zw
    case 0x200C:
        return .cm
    case 0x200D:
        return .zwj
    case 0x2014:
        return .b2
    case 0x2018, 0x201C, 0x2039:
        return .quPi
    case 0x2019, 0x201D, 0x203A:
        return .quPf
    case 0x201A, 0x201E, 0x2E18:
        return .opNarrow
    case 0x2025, 0x2026:
        return .in_
    case 0x2028, 0x2029:
        return .bk
    case 0x2030...0x2033, 0x20AC, 0xFF05:
        return .po
    case 0x2060, 0xFEFF:
        return .wj
    case 0x20A0...0x20CF:
        return .pr
    // CJK Wide Opening Punctuation
    case 0x3008, 0x300A, 0x300C, 0x300E, 0x3010, 0x3014, 0x3016, 0x3018, 0x301A, 0x301D,
         0xFF08, 0xFF3B, 0xFF5B, 0xFF5F, 0xFF62:
        return .opWide
    // CJK Closing Punctuation
    case 0x3001, 0x3002, 0x3009, 0x300B, 0x300D, 0x300F, 0x3011, 0x3015, 0x3017, 0x3019,
         0x301B, 0x301E, 0x301F, 0xFF09, 0xFF0C, 0xFF0E, 0xFF3D, 0xFF5D, 0xFF60, 0xFF61,
         0xFF63, 0xFF64:
        return .cl
    // CJK Nonstarters & Iteration Marks
    case 0x3005, 0x301C, 0x3035, 0x303B, 0x303C, 0x309B, 0x309C, 0x309D, 0x309E,
         0x30A0, 0x30FB, 0x30FC, 0x30FD, 0x30FE, 0xFF1A, 0xFF1B, 0xFF5E, 0xFF65:
        return .ns
    // Regional Indicators (Flag Emoji)
    case 0x1F1E6...0x1F1FF:
        return .ri
    // Emoji Fitzpatrick Skin-Tone Modifiers
    case 0x1F3FB...0x1F3FF:
        return .em
    // Variation Selectors & Tag Characters
    case 0xFE00...0xFE0F, 0xE0020...0xE007F, 0xE0100...0xE01EF:
        return .cm
    default:
        break
    }

    // Combining marks and explicit bidi controls attach to preceding base (LB9)
    if isCombiningMark(scalar) || isBidiControlScalar(scalar) {
        return .cm
    }

    // Southeast Asian complex-context dictionary scripts (Thai, Lao, Myanmar, Khmer, etc.)
    if isComplexContextScalar(scalar) {
        return .sa
    }

    // Decimal digits in any script (Arabic-Indic, Fullwidth, Devanagari, etc.)
    if scalar.properties.generalCategory == .decimalNumber {
        return .nu
    }

    // Emoji presentation characters (e.g. 🙂, 👏, 👩, 👍, 🦊, 🚀)
    if scalar.properties.isEmojiPresentation || (v >= 0x1F000 && scalar.properties.isEmoji) {
        return .eb
    }

    // CJK Unified Ideographs, Extensions A–J, Hiragana, Katakana, Hangul Syllables & Compat Jamo
    if isCJKScalar(scalar) {
        return .id
    }

    // Remaining Unicode punctuation categories
    switch scalar.properties.generalCategory {
    case .openPunctuation:
        return .opNarrow
    case .closePunctuation:
        return .cl
    case .initialPunctuation:
        return .quPi
    case .finalPunctuation:
        return .quPf
    default:
        return .al
    }
}
