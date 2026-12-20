import CoreGraphics

// MARK: - Rich Inline Break Mode

/// Controls whether a rich inline item can break across lines.
public enum RichInlineBreakMode: Sendable, Equatable {
    case normal
    case never
}

// MARK: - Rich Inline Entries

/// A styled text run within a rich inline flow.
public struct RichInlineItem: Sendable {
    public var text: String
    public var font: FontDescriptor
    public var letterSpacing: CGFloat
    public var breakMode: RichInlineBreakMode
    public var extraWidth: CGFloat

    public init(
        text: String,
        font: FontDescriptor,
        letterSpacing: CGFloat = 0,
        breakMode: RichInlineBreakMode = .normal,
        extraWidth: CGFloat = 0
    ) {
        self.text = text
        self.font = font
        self.letterSpacing = letterSpacing
        self.breakMode = breakMode
        self.extraWidth = extraWidth
    }
}

/// An inline atomic box (e.g. badge, image, or spacer) of fixed width.
public struct RichInlineBox: Sendable, Equatable {
    public var width: CGFloat

    public init(width: CGFloat) {
        self.width = width
    }
}

/// An entry in a rich inline sequence — either a text item or a fixed-width box.
public enum RichInlineEntry: Sendable {
    case item(RichInlineItem)
    case box(RichInlineBox)
}

// MARK: - Rich Inline Options

/// Options controlling whitespace and word breaking for a rich inline flow.
public struct RichInlineOptions: Sendable, Equatable {
    public var whiteSpace: WhiteSpaceMode
    public var wordBreak: WordBreakMode

    public init(
        whiteSpace: WhiteSpaceMode = .normal,
        wordBreak: WordBreakMode = .normal
    ) {
        self.whiteSpace = whiteSpace
        self.wordBreak = wordBreak
    }
}

// MARK: - Rich Inline Cursor & Ranges

/// Position within a prepared rich inline sequence.
public struct RichInlineCursor: Sendable, Equatable {
    public var itemIndex: Int
    public var segmentIndex: Int
    public var graphemeIndex: Int

    public init(itemIndex: Int, segmentIndex: Int, graphemeIndex: Int) {
        self.itemIndex = itemIndex
        self.segmentIndex = segmentIndex
        self.graphemeIndex = graphemeIndex
    }

    public static let start = RichInlineCursor(itemIndex: 0, segmentIndex: 0, graphemeIndex: 0)
}

/// Geometry and cursor span for a single item fragment on a rich inline line.
public struct RichInlineFragmentRange: Sendable, Equatable {
    public var itemIndex: Int
    public var gapBefore: CGFloat
    public var gapItemIndex: Int
    public var occupiedWidth: CGFloat
    public var start: LayoutCursor
    public var end: LayoutCursor

    public init(
        itemIndex: Int,
        gapBefore: CGFloat,
        gapItemIndex: Int,
        occupiedWidth: CGFloat,
        start: LayoutCursor,
        end: LayoutCursor
    ) {
        self.itemIndex = itemIndex
        self.gapBefore = gapBefore
        self.gapItemIndex = gapItemIndex
        self.occupiedWidth = occupiedWidth
        self.start = start
        self.end = end
    }
}

/// A laid-out rich inline line represented by fragment ranges without materialized text.
public struct RichInlineLineRange: Sendable, Equatable {
    public var fragments: [RichInlineFragmentRange]
    public var width: CGFloat
    public var end: RichInlineCursor

    public init(
        fragments: [RichInlineFragmentRange],
        width: CGFloat,
        end: RichInlineCursor
    ) {
        self.fragments = fragments
        self.width = width
        self.end = end
    }
}

// MARK: - Materialized Rich Inline Line

/// A materialized fragment on a rich inline line with its slice of text and source offsets.
public struct RichInlineFragment: Sendable, Equatable {
    public var itemIndex: Int
    public var text: String
    public var gapBefore: CGFloat
    public var gapItemIndex: Int
    public var occupiedWidth: CGFloat
    public var sourceStart: Int
    public var sourceEnd: Int

    public init(
        itemIndex: Int,
        text: String,
        gapBefore: CGFloat,
        gapItemIndex: Int,
        occupiedWidth: CGFloat,
        sourceStart: Int,
        sourceEnd: Int
    ) {
        self.itemIndex = itemIndex
        self.text = text
        self.gapBefore = gapBefore
        self.gapItemIndex = gapItemIndex
        self.occupiedWidth = occupiedWidth
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
    }
}

/// A materialized rich inline line containing its fragments, width, and end cursor.
public struct RichInlineLine: Sendable, Equatable {
    public var fragments: [RichInlineFragment]
    public var width: CGFloat
    public var end: RichInlineCursor

    public init(
        fragments: [RichInlineFragment],
        width: CGFloat,
        end: RichInlineCursor
    ) {
        self.fragments = fragments
        self.width = width
        self.end = end
    }
}

// MARK: - Rich Inline Stats & Prepared Handle

/// Summary statistics for a rich inline layout at a given maximum width.
public struct RichInlineStats: Sendable, Equatable {
    public var lineCount: Int
    public var maxLineWidth: CGFloat

    public init(lineCount: Int, maxLineWidth: CGFloat) {
        self.lineCount = lineCount
        self.maxLineWidth = maxLineWidth
    }
}

/// Opaque prepared representation of a rich inline entry sequence.
public struct PreparedRichInline: @unchecked Sendable {
    let storage: RichInlineStorage

    init(storage: RichInlineStorage) {
        self.storage = storage
    }
}

// MARK: - Internal Rich Inline Segment Classification & Storage

enum RichInlineSegmentKind: UInt8, Sendable {
    case text = 0
    case space = 1
    case preservedSpace = 2
    case tab = 3
    case zeroWidthBreak = 4
    case softHyphen = 5
    case hardBreak = 6
    case zeroWidthGlue = 7
    case control = 8
    case object = 9
    case glue = 10
}

enum RichInlineSegmentFlags {
    static let kindBits: UInt8 = 0x0F
    static let unbroken: UInt8 = 0x10
    static let spaced: UInt8 = 0x20
    static let returnable: UInt8 = 0x40

    @inline(__always)
    static func breaksAfter(_ kind: RichInlineSegmentKind) -> Bool {
        switch kind {
        case .preservedSpace, .softHyphen, .space, .tab, .zeroWidthBreak:
            return true
        case .control, .glue, .hardBreak, .object, .text, .zeroWidthGlue:
            return false
        }
    }

    @inline(__always)
    static func fromBreakKind(_ kind: SegmentBreakKind) -> RichInlineSegmentKind {
        switch kind {
        case .control: return .control
        case .glue: return .glue
        case .hardBreak: return .hardBreak
        case .preservedSpace: return .preservedSpace
        case .softHyphen: return .softHyphen
        case .space: return .space
        case .tab: return .tab
        case .text: return .text
        case .zeroWidthBreak: return .zeroWidthBreak
        case .zeroWidthGlue: return .zeroWidthGlue
        }
    }

    @inline(__always)
    static func isHangingKind(_ kind: RichInlineSegmentKind) -> Bool {
        kind == .preservedSpace || kind == .tab
    }

    @inline(__always)
    static func kind(of flags: UInt8) -> RichInlineSegmentKind {
        RichInlineSegmentKind(rawValue: flags & kindBits) ?? .text
    }
}

/// Immutable prepared backing store for `PreparedRichInline`.
final class RichInlineStorage: Sendable {
    static let empty = RichInlineStorage(
        breakableFitAdvances: [],
        discretionaryHyphenContexts: nil,
        discretionaryHyphenWidth: 0,
        fillExtras: nil,
        gapSegments: [],
        hasItemData: false,
        hyphenWidths: nil,
        insideExtras: nil,
        itemSegments: [0],
        letterSpacing: 0,
        lineEndTrims: nil,
        lineStartExtras: nil,
        onlyItem: -1,
        openingEdges: nil,
        plainWidths: true,
        segmentFlags: [],
        segmentItems: [],
        segments: [],
        simpleLineWalkFastPath: true,
        sourceEnds: [],
        sourceStarts: [],
        sourceUnits: nil,
        tabStopAdvance: 0,
        tabStopAdvances: nil,
        wholeEnd: 0,
        wholeStart: 0,
        wholeWidth: nil,
        widths: []
    )

    let breakableFitAdvances: [[Double]?]
    let discretionaryHyphenContexts: [Double]?
    let discretionaryHyphenWidth: Double
    let fillExtras: [Double]?
    let gapSegments: [UInt8]
    let hasItemData: Bool
    let hyphenWidths: [Double]?
    let insideExtras: [Double]?
    let itemSegments: [Int]
    let letterSpacing: Double
    let lineEndTrims: [Double]?
    let lineStartExtras: [Double]?
    let onlyItem: Int
    let openingEdges: [Double]?
    let plainWidths: Bool
    let segmentFlags: [UInt8]
    let segmentItems: [Int]
    let segments: [String]
    let simpleLineWalkFastPath: Bool
    let sourceEnds: [Int]
    let sourceStarts: [Int]
    let sourceUnits: [[Int]?]?
    let tabStopAdvance: Double
    let tabStopAdvances: [Double]?
    let wholeEnd: Int
    let wholeStart: Int
    let wholeWidth: Double?
    let widths: [Double]

    init(
        breakableFitAdvances: [[Double]?],
        discretionaryHyphenContexts: [Double]?,
        discretionaryHyphenWidth: Double,
        fillExtras: [Double]?,
        gapSegments: [UInt8],
        hasItemData: Bool,
        hyphenWidths: [Double]?,
        insideExtras: [Double]?,
        itemSegments: [Int],
        letterSpacing: Double,
        lineEndTrims: [Double]?,
        lineStartExtras: [Double]?,
        onlyItem: Int,
        openingEdges: [Double]?,
        plainWidths: Bool,
        segmentFlags: [UInt8],
        segmentItems: [Int],
        segments: [String],
        simpleLineWalkFastPath: Bool,
        sourceEnds: [Int],
        sourceStarts: [Int],
        sourceUnits: [[Int]?]?,
        tabStopAdvance: Double,
        tabStopAdvances: [Double]?,
        wholeEnd: Int,
        wholeStart: Int,
        wholeWidth: Double?,
        widths: [Double]
    ) {
        self.breakableFitAdvances = breakableFitAdvances
        self.discretionaryHyphenContexts = discretionaryHyphenContexts
        self.discretionaryHyphenWidth = discretionaryHyphenWidth
        self.fillExtras = fillExtras
        self.gapSegments = gapSegments
        self.hasItemData = hasItemData
        self.hyphenWidths = hyphenWidths
        self.insideExtras = insideExtras
        self.itemSegments = itemSegments
        self.letterSpacing = letterSpacing
        self.lineEndTrims = lineEndTrims
        self.lineStartExtras = lineStartExtras
        self.onlyItem = onlyItem
        self.openingEdges = openingEdges
        self.plainWidths = plainWidths
        self.segmentFlags = segmentFlags
        self.segmentItems = segmentItems
        self.segments = segments
        self.simpleLineWalkFastPath = simpleLineWalkFastPath
        self.sourceEnds = sourceEnds
        self.sourceStarts = sourceStarts
        self.sourceUnits = sourceUnits
        self.tabStopAdvance = tabStopAdvance
        self.tabStopAdvances = tabStopAdvances
        self.wholeEnd = wholeEnd
        self.wholeStart = wholeStart
        self.wholeWidth = wholeWidth
        self.widths = widths
    }
}
