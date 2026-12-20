/// Classification of how a text segment participates in line breaking.
///
/// Each segment produced by the analysis phase carries one of these kinds,
/// which the line breaker uses to decide where lines can wrap.
public enum SegmentBreakKind: UInt8, Sendable {
    /// Regular word text — not a break opportunity by itself.
    case text

    /// Collapsible space (white-space: normal). Hangs past line edge.
    case space

    /// Preserved space (white-space: pre-wrap). Visible, but still a break opportunity.
    case preservedSpace

    /// Tab character. Width computed dynamically from tab stops.
    case tab

    /// Non-breaking glue (legacy / attributed compatibility).
    /// Visible content that prevents wrapping.
    case glue

    /// Zero-width break opportunity (ZWSP U+200B, or a soft hyphen at an existing break).
    /// Invisible, but allows line breaking.
    case zeroWidthBreak

    /// Soft hyphen (SHY U+00AD). Invisible unless chosen as a break point,
    /// in which case a visible `-` appears at end of line.
    case softHyphen

    /// Hard break (newline in pre-wrap mode, or U+2028/U+2029 in any mode). Forces a new line.
    case hardBreak

    /// Zero-width non-breaking glue (e.g. a ZWSP or soft hyphen that cannot break after).
    case zeroWidthGlue

    /// Control character segment (U+0085 NEL: glued to preceding content, breaks after).
    case control
}

extension SegmentBreakKind {
    /// Whether the line breaker can break after this segment.
    var canBreakAfter: Bool {
        switch self {
        case .control, .preservedSpace, .softHyphen, .space, .tab, .zeroWidthBreak:
            return true
        case .glue, .hardBreak, .text, .zeroWidthGlue:
            return false
        }
    }

    /// Whether adjacent scalars of this kind share a segment when no break falls between them.
    ///
    /// Tabs, hard breaks, ZWSPs, zero-width glue, and NEL controls each stay their own segment.
    var gathersInSegment: Bool {
        switch self {
        case .preservedSpace, .softHyphen, .space, .text:
            return true
        case .control, .glue, .hardBreak, .tab, .zeroWidthBreak, .zeroWidthGlue:
            return false
        }
    }

    /// Whether this is a simple collapsible space.
    var isSimpleCollapsibleSpace: Bool {
        self == .space
    }
}
