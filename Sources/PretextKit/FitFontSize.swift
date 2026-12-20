import CoreGraphics

// MARK: - Result Type

/// The result of fitting text to a maximum width and line count within a font size range.
public struct FittedFontSize: Equatable, Sendable {
    /// `true` if the text fits within `maxWidth` and `maxLines` at `fontSize`;
    /// `false` if even the lower bound of `fontSizeRange` overflows (or `maxLines < 1` / `maxWidth <= 0`).
    public let fits: Bool

    /// The largest fitting font size found within `fontSizeRange`, or the clamped
    /// lower bound when `fits == false`.
    public let fontSize: CGFloat

    /// The line count produced at `fontSize` and `maxWidth`.
    public let lineCount: Int

    /// The widest laid-out line width produced at `fontSize` and `maxWidth`.
    public let maxLineWidth: CGFloat

    public init(
        fits: Bool,
        fontSize: CGFloat,
        lineCount: Int,
        maxLineWidth: CGFloat
    ) {
        self.fits = fits
        self.fontSize = fontSize
        self.lineCount = lineCount
        self.maxLineWidth = maxLineWidth
    }
}

// MARK: - Zero-Allocation Arithmetic Overloads

/// Finds the largest font size in `fontSizeRange` at which `prepared` fits within
/// `maxWidth` and `maxLines`, assuming linear width scaling from `baseFontSize`
/// (or `prepared.fontSize`).
///
/// Pure arithmetic over cached widths: zero CoreText calls and zero heap allocations.
/// For `maxLines == 1` on standard text this runs in O(1); for `maxLines > 1` it
/// bisects within `precision`.
public func fitFontSize(
    _ prepared: PreparedText,
    allowsWordBreaks: Bool = true,
    baseFontSize: CGFloat? = nil,
    fontSizeRange: ClosedRange<CGFloat>,
    maxLines: Int = 1,
    maxWidth: CGFloat,
    precision: CGFloat = 0.25
) -> FittedFontSize {
    fitPreparedCore(
        prepared.core,
        allowsWordBreaks: allowsWordBreaks,
        baseFontSize: baseFontSize,
        fontSizeRange: fontSizeRange,
        maxLines: maxLines,
        maxWidth: maxWidth,
        precision: precision
    )
}

/// Zero-allocation arithmetic overload for `PreparedTextWithSegments`.
public func fitFontSize(
    _ prepared: PreparedTextWithSegments,
    allowsWordBreaks: Bool = true,
    baseFontSize: CGFloat? = nil,
    fontSizeRange: ClosedRange<CGFloat>,
    maxLines: Int = 1,
    maxWidth: CGFloat,
    precision: CGFloat = 0.25
) -> FittedFontSize {
    fitPreparedCore(
        prepared.core,
        allowsWordBreaks: allowsWordBreaks,
        baseFontSize: baseFontSize,
        fontSizeRange: fontSizeRange,
        maxLines: maxLines,
        maxWidth: maxWidth,
        precision: precision
    )
}

// MARK: - Exact CoreText-Verified Overload

/// Finds the largest font size in `fontSizeRange` at which `text` fits within
/// `maxWidth` and `maxLines`, measuring each candidate font size directly via CoreText.
///
/// Use this overload when font metrics do not scale linearly (for example, SF Pro's
/// 20pt optical-size switch) or when `options.letterSpacing` specifies fixed tracking
/// in points. Text analysis runs once and is reused across all font-size probes.
public func fitFontSize(
    _ text: String,
    allowsWordBreaks: Bool = true,
    fontSizeRange: ClosedRange<CGFloat>,
    maxLines: Int = 1,
    maxWidth: CGFloat,
    options: PrepareOptions = PrepareOptions(),
    precision: CGFloat = 0.25,
    font: (CGFloat) -> FontDescriptor
) -> FittedFontSize {
    fitFontSize(
        text,
        allowsWordBreaks: allowsWordBreaks,
        font: font,
        fontSizeRange: fontSizeRange,
        maxLines: maxLines,
        maxWidth: maxWidth,
        options: options,
        precision: precision,
        useCache: true
    ) { descriptor in
        SegmentMeasurer(font: descriptor.font)
    }
}

/// Internal measurer-injection overload for deterministic testing.
///
/// Defaults `useCache` to `false` so deterministic test measurers do not collide
/// with CoreText entries in `sharedMetricsCache` across parallel suites.
func fitFontSize(
    _ text: String,
    allowsWordBreaks: Bool = true,
    font: (CGFloat) -> FontDescriptor,
    fontSizeRange: ClosedRange<CGFloat>,
    maxLines: Int = 1,
    maxWidth: CGFloat,
    options: PrepareOptions = PrepareOptions(),
    precision: CGFloat = 0.25,
    useCache: Bool = false,
    measurerFactory: (FontDescriptor) -> any TextWidthMeasuring
) -> FittedFontSize {
    let bounds = sanitizeFitBounds(fontSizeRange: fontSizeRange, precision: precision)
    let eps = bounds.eps
    let maxSize = bounds.maxSize
    let minSize = bounds.minSize

    let analysis = analyzeText(text, whiteSpace: options.whiteSpace, wordBreak: options.wordBreak)
    let isEmpty = analysis.segmentation.count == 0
    let isUnbounded = maxWidth.isNaN || maxWidth == .infinity

    func probe(size: CGFloat, width: CGFloat) -> ExactProbe {
        let descriptor = font(size)
        let measurer = measurerFactory(descriptor)
        let measured = measureAnalysis(
            analysis,
            font: descriptor,
            measurer: measurer,
            letterSpacing: options.letterSpacing,
            useCache: useCache
        )
        let result = evaluateCore(
            measured.core,
            allowsWordBreaks: allowsWordBreaks,
            maxLines: maxLines,
            maxWidth: width,
            resolvedBase: size,
            size: size
        )
        return ExactProbe(core: measured.core, result: result)
    }

    if maxLines < 1 || (!isUnbounded && maxWidth <= 0) {
        if isEmpty {
            return FittedFontSize(fits: false, fontSize: minSize, lineCount: 0, maxLineWidth: 0)
        }
        let evalWidth: CGFloat = isUnbounded ? .infinity : max(0, maxWidth)
        let minProbe = probe(size: minSize, width: evalWidth)
        return FittedFontSize(
            fits: false,
            fontSize: minSize,
            lineCount: minProbe.result.lineCount,
            maxLineWidth: minProbe.result.maxLineWidth
        )
    }

    if isEmpty {
        return FittedFontSize(fits: true, fontSize: maxSize, lineCount: 0, maxLineWidth: 0)
    }

    if isUnbounded {
        let maxProbe = probe(size: maxSize, width: .infinity)
        if maxProbe.result.fits {
            return maxProbe.result
        }
        let minProbe = maxSize == minSize ? maxProbe : probe(size: minSize, width: .infinity)
        return FittedFontSize(
            fits: false,
            fontSize: minSize,
            lineCount: minProbe.result.lineCount,
            maxLineWidth: minProbe.result.maxLineWidth
        )
    }

    let maxProbe = probe(size: maxSize, width: maxWidth)
    if maxProbe.result.fits {
        return maxProbe.result
    }

    let unbounded = measurePreparedLineStats(maxProbe.core, maxWidth: .infinity)
    if unbounded.lineCount > maxLines {
        let minProbe = maxSize == minSize ? maxProbe : probe(size: minSize, width: maxWidth)
        return FittedFontSize(
            fits: false,
            fontSize: minSize,
            lineCount: minProbe.result.lineCount,
            maxLineWidth: minProbe.result.maxLineWidth
        )
    }

    if maxSize == minSize {
        return FittedFontSize(
            fits: false,
            fontSize: minSize,
            lineCount: maxProbe.result.lineCount,
            maxLineWidth: maxProbe.result.maxLineWidth
        )
    }

    let minProbe = probe(size: minSize, width: maxWidth)
    if !minProbe.result.fits {
        return FittedFontSize(
            fits: false,
            fontSize: minSize,
            lineCount: minProbe.result.lineCount,
            maxLineWidth: minProbe.result.maxLineWidth
        )
    }

    var lo = minSize
    var hi = maxSize
    var best = minProbe

    if maxLines == 1 {
        var wLo = minProbe.result.maxLineWidth
        var wHi = unbounded.maxLineWidth
        var forceBisection = false

        for _ in 0..<64 where hi - lo > eps {
            let span = hi - lo
            let margin = span * 0.1
            var usedSecant = false
            let mid: CGFloat
            if !forceBisection, wLo.isFinite, wHi.isFinite, wHi > wLo {
                let secant = lo + (maxWidth - wLo) / (wHi - wLo) * span
                if secant > lo + margin && secant < hi - margin {
                    mid = secant
                    usedSecant = true
                } else {
                    mid = lo + span * 0.5
                }
            } else {
                mid = lo + span * 0.5
            }

            if mid <= lo || mid >= hi { break }

            let midProbe = probe(size: mid, width: maxWidth)
            if midProbe.result.fits {
                lo = mid
                best = midProbe
                wLo = midProbe.result.maxLineWidth
            } else {
                hi = mid
                wHi = measurePreparedLineStats(midProbe.core, maxWidth: .infinity).maxLineWidth
            }

            let newSpan = hi - lo
            forceBisection = usedSecant && newSpan > span * 0.5
        }

        return best.result
    }

    // maxLines > 1: seed with zero-alloc arithmetic estimate from maxProbe.core, then bisect.
    let seed = fitPreparedCore(
        maxProbe.core,
        allowsWordBreaks: allowsWordBreaks,
        baseFontSize: maxSize,
        fontSizeRange: lo...hi,
        maxLines: maxLines,
        maxWidth: maxWidth,
        precision: eps
    )
    if seed.fontSize > lo + eps && seed.fontSize < hi - eps {
        let seedProbe = probe(size: seed.fontSize, width: maxWidth)
        if seedProbe.result.fits {
            lo = seed.fontSize
            best = seedProbe
        } else {
            hi = seed.fontSize
        }
    }

    for _ in 0..<64 where hi - lo > eps {
        let mid = lo + (hi - lo) * 0.5
        if mid <= lo || mid >= hi { break }

        let midProbe = probe(size: mid, width: maxWidth)
        if midProbe.result.fits {
            lo = mid
            best = midProbe
        } else {
            hi = mid
        }
    }

    return best.result
}

// MARK: - Internal Implementation

private struct ExactProbe {
    let core: PreparedCore
    let result: FittedFontSize
}

private struct SanitizedFitBounds {
    let eps: CGFloat
    let maxSize: CGFloat
    let minSize: CGFloat
}

private let minimumPositiveFontSize: CGFloat = 1e-3

private func sanitizeFitBounds(
    fontSizeRange: ClosedRange<CGFloat>,
    precision: CGFloat
) -> SanitizedFitBounds {
    let rawLower = fontSizeRange.lowerBound
    let rawUpper = fontSizeRange.upperBound
    let minSize: CGFloat = (rawLower.isFinite && rawLower > 0) ? rawLower : minimumPositiveFontSize
    let maxSize: CGFloat = (rawUpper.isFinite && rawUpper >= minSize) ? rawUpper : minSize
    let eps: CGFloat = (precision.isFinite && precision > 0) ? precision : 0.25
    return SanitizedFitBounds(eps: eps, maxSize: maxSize, minSize: minSize)
}

private func evaluateCore(
    _ core: PreparedCore,
    allowsWordBreaks: Bool,
    maxLines: Int,
    maxWidth: CGFloat,
    resolvedBase: CGFloat,
    size: CGFloat
) -> FittedFontSize {
    let isUnbounded = maxWidth.isNaN || maxWidth == .infinity
    let scale = size / resolvedBase
    let scaledMaxWidth: Float
    if isUnbounded {
        scaledMaxWidth = .infinity
    } else if scale == 1 {
        scaledMaxWidth = max(0, Float(maxWidth))
    } else {
        // LineBreaker's 1.0 walkers clamp negative maxWidth to 0 (`max(0, maxWidth)`),
        // while legacy walkers do not; clamping here keeps both paths consistent.
        let raw = (max(0, maxWidth) + CGFloat(lineFitEpsilon)) / scale - CGFloat(lineFitEpsilon)
        scaledMaxWidth = max(0, Float(raw))
    }

    let hadWordBreak: Bool
    let lineCount: Int
    let unscaledMaxLineWidth: CGFloat

    if allowsWordBreaks {
        let stats = measurePreparedLineStats(core, maxWidth: scaledMaxWidth)
        hadWordBreak = false
        lineCount = stats.lineCount
        unscaledMaxLineWidth = stats.maxLineWidth
    } else {
        var count = 0
        var maxW: Float = 0
        var wordBreak = false
        walkPreparedLines(core, maxWidth: scaledMaxWidth) { line in
            count += 1
            let w = max(0 as Float, line.width)
            if w > maxW { maxW = w }
            if line.startGraphemeIndex > 0 || line.endGraphemeIndex > 0 {
                wordBreak = true
            }
        }
        hadWordBreak = wordBreak
        lineCount = count
        unscaledMaxLineWidth = CGFloat(maxW)
    }

    let maxLineWidth = unscaledMaxLineWidth * scale
    let widthFits = isUnbounded || maxLineWidth <= maxWidth + CGFloat(lineFitEpsilon)
    let fits = maxLines >= 1
        && lineCount <= maxLines
        && widthFits
        && !hadWordBreak

    return FittedFontSize(
        fits: fits,
        fontSize: size,
        lineCount: lineCount,
        maxLineWidth: maxLineWidth
    )
}

private func bisectPreparedCore(
    _ core: PreparedCore,
    allowsWordBreaks: Bool,
    best initialBest: FittedFontSize,
    eps: CGFloat,
    hi initialHi: CGFloat,
    lo initialLo: CGFloat,
    maxLines: Int,
    maxWidth: CGFloat,
    resolvedBase: CGFloat
) -> FittedFontSize {
    var best = initialBest
    var hi = initialHi
    var lo = initialLo

    for _ in 0..<64 where hi - lo > eps {
        let mid = lo + (hi - lo) * 0.5
        if mid <= lo || mid >= hi { break }

        let eval = evaluateCore(
            core,
            allowsWordBreaks: allowsWordBreaks,
            maxLines: maxLines,
            maxWidth: maxWidth,
            resolvedBase: resolvedBase,
            size: mid
        )
        if eval.fits {
            lo = mid
            best = eval
        } else {
            hi = mid
        }
    }

    return best
}

func fitPreparedCore(
    _ core: PreparedCore,
    allowsWordBreaks: Bool,
    baseFontSize: CGFloat?,
    fontSizeRange: ClosedRange<CGFloat>,
    maxLines: Int,
    maxWidth: CGFloat,
    precision: CGFloat
) -> FittedFontSize {
    let bounds = sanitizeFitBounds(fontSizeRange: fontSizeRange, precision: precision)
    let eps = bounds.eps
    let maxSize = bounds.maxSize
    let minSize = bounds.minSize

    let resolvedBase: CGFloat
    if let baseFontSize, baseFontSize.isFinite, baseFontSize > 0 {
        resolvedBase = baseFontSize
    } else if core.fontSize.isFinite, core.fontSize > 0 {
        resolvedBase = CGFloat(core.fontSize)
    } else {
        resolvedBase = maxSize
    }

    let isEmpty = core.widths.isEmpty
    let isUnbounded = maxWidth.isNaN || maxWidth == .infinity

    if maxLines < 1 || (!isUnbounded && maxWidth <= 0) {
        if isEmpty {
            return FittedFontSize(fits: false, fontSize: minSize, lineCount: 0, maxLineWidth: 0)
        }
        let evalWidth: CGFloat = isUnbounded ? .infinity : max(0, maxWidth)
        let eval = evaluateCore(
            core,
            allowsWordBreaks: allowsWordBreaks,
            maxLines: maxLines,
            maxWidth: evalWidth,
            resolvedBase: resolvedBase,
            size: minSize
        )
        return FittedFontSize(
            fits: false,
            fontSize: minSize,
            lineCount: eval.lineCount,
            maxLineWidth: eval.maxLineWidth
        )
    }

    if isEmpty {
        return FittedFontSize(fits: true, fontSize: maxSize, lineCount: 0, maxLineWidth: 0)
    }

    if isUnbounded {
        let maxEval = evaluateCore(
            core,
            allowsWordBreaks: allowsWordBreaks,
            maxLines: maxLines,
            maxWidth: .infinity,
            resolvedBase: resolvedBase,
            size: maxSize
        )
        if maxEval.fits {
            return maxEval
        }
        let minEval = maxSize == minSize
            ? maxEval
            : evaluateCore(
                core,
                allowsWordBreaks: allowsWordBreaks,
                maxLines: maxLines,
                maxWidth: .infinity,
                resolvedBase: resolvedBase,
                size: minSize
            )
        return FittedFontSize(
            fits: false,
            fontSize: minSize,
            lineCount: minEval.lineCount,
            maxLineWidth: minEval.maxLineWidth
        )
    }

    let unbounded = measurePreparedLineStats(core, maxWidth: .infinity)
    if unbounded.lineCount > maxLines {
        let minEval = evaluateCore(
            core,
            allowsWordBreaks: allowsWordBreaks,
            maxLines: maxLines,
            maxWidth: maxWidth,
            resolvedBase: resolvedBase,
            size: minSize
        )
        return FittedFontSize(
            fits: false,
            fontSize: minSize,
            lineCount: minEval.lineCount,
            maxLineWidth: minEval.maxLineWidth
        )
    }

    if maxLines == 1 {
        if unbounded.maxLineWidth <= 0 {
            return FittedFontSize(
                fits: true,
                fontSize: maxSize,
                lineCount: unbounded.lineCount,
                maxLineWidth: 0
            )
        }

        let rawIdeal = resolvedBase * (maxWidth / unbounded.maxLineWidth)
        let ideal = min(max(rawIdeal, minSize), maxSize)
        let idealEval = evaluateCore(
            core,
            allowsWordBreaks: allowsWordBreaks,
            maxLines: 1,
            maxWidth: maxWidth,
            resolvedBase: resolvedBase,
            size: ideal
        )

        if idealEval.fits {
            if core.simpleLineWalkFastPath || ideal >= maxSize {
                return idealEval
            }

            let probeSize = min(maxSize, ideal + eps)
            let probeEval = evaluateCore(
                core,
                allowsWordBreaks: allowsWordBreaks,
                maxLines: 1,
                maxWidth: maxWidth,
                resolvedBase: resolvedBase,
                size: probeSize
            )
            if !probeEval.fits {
                return idealEval
            }
            if probeSize >= maxSize {
                return probeEval
            }

            let maxEval = evaluateCore(
                core,
                allowsWordBreaks: allowsWordBreaks,
                maxLines: 1,
                maxWidth: maxWidth,
                resolvedBase: resolvedBase,
                size: maxSize
            )
            if maxEval.fits {
                return maxEval
            }
            return bisectPreparedCore(
                core,
                allowsWordBreaks: allowsWordBreaks,
                best: probeEval,
                eps: eps,
                hi: maxSize,
                lo: probeSize,
                maxLines: 1,
                maxWidth: maxWidth,
                resolvedBase: resolvedBase
            )
        }

        if ideal > minSize {
            let nudged = max(minSize, ideal * (1 - 1e-5))
            if nudged < ideal {
                let nudgedEval = evaluateCore(
                    core,
                    allowsWordBreaks: allowsWordBreaks,
                    maxLines: 1,
                    maxWidth: maxWidth,
                    resolvedBase: resolvedBase,
                    size: nudged
                )
                if nudgedEval.fits {
                    if ideal - nudged <= eps {
                        return nudgedEval
                    }
                    return bisectPreparedCore(
                        core,
                        allowsWordBreaks: allowsWordBreaks,
                        best: nudgedEval,
                        eps: eps,
                        hi: ideal,
                        lo: nudged,
                        maxLines: 1,
                        maxWidth: maxWidth,
                        resolvedBase: resolvedBase
                    )
                }
            }

            let minEval = evaluateCore(
                core,
                allowsWordBreaks: allowsWordBreaks,
                maxLines: 1,
                maxWidth: maxWidth,
                resolvedBase: resolvedBase,
                size: minSize
            )
            if minEval.fits {
                return bisectPreparedCore(
                    core,
                    allowsWordBreaks: allowsWordBreaks,
                    best: minEval,
                    eps: eps,
                    hi: ideal,
                    lo: minSize,
                    maxLines: 1,
                    maxWidth: maxWidth,
                    resolvedBase: resolvedBase
                )
            }
            return FittedFontSize(
                fits: false,
                fontSize: minSize,
                lineCount: minEval.lineCount,
                maxLineWidth: minEval.maxLineWidth
            )
        }

        return FittedFontSize(
            fits: false,
            fontSize: minSize,
            lineCount: idealEval.lineCount,
            maxLineWidth: idealEval.maxLineWidth
        )
    }

    let maxEval = evaluateCore(
        core,
        allowsWordBreaks: allowsWordBreaks,
        maxLines: maxLines,
        maxWidth: maxWidth,
        resolvedBase: resolvedBase,
        size: maxSize
    )
    if maxEval.fits {
        return maxEval
    }

    if maxSize == minSize {
        return FittedFontSize(
            fits: false,
            fontSize: minSize,
            lineCount: maxEval.lineCount,
            maxLineWidth: maxEval.maxLineWidth
        )
    }

    let minEval = evaluateCore(
        core,
        allowsWordBreaks: allowsWordBreaks,
        maxLines: maxLines,
        maxWidth: maxWidth,
        resolvedBase: resolvedBase,
        size: minSize
    )
    if !minEval.fits {
        return FittedFontSize(
            fits: false,
            fontSize: minSize,
            lineCount: minEval.lineCount,
            maxLineWidth: minEval.maxLineWidth
        )
    }

    return bisectPreparedCore(
        core,
        allowsWordBreaks: allowsWordBreaks,
        best: minEval,
        eps: eps,
        hi: maxSize,
        lo: minSize,
        maxLines: maxLines,
        maxWidth: maxWidth,
        resolvedBase: resolvedBase
    )
}
