import CoreText
import Darwin
import Foundation
import os

/// Per-segment unspaced measurement results.
struct SegmentMetrics: Sendable {
    /// Whether the segment contains CJK characters.
    let containsCJK: Bool
    /// The measured unspaced width of the segment text.
    let width: Float
}

/// Thread-safe, bounded cache for unspaced segment metrics, keyed by font and segment text.
///
/// Pairs a shared cross-thread cache (guarded by `OSAllocatedUnfairLock`) with a
/// per-thread fast cache and private `CTFont` copy table (via `pthread_key_t`,
/// mirroring `AttributedMeasurementMemo`). Within a `prepare()` call, a `Session`
/// checks the thread-local cache lock-free and synchronizes with the shared cache
/// only on generation changes, misses, and once on commit.
///
/// Total cached segment entries across all fonts are capped at `maxSegmentEntries`
/// (`262_144`, matching pretext 1.0 `#508`). When inserting a new entry would exceed
/// the cap, the entire cache is cleared before inserting the new entry.
final class SegmentMetricsCache: @unchecked Sendable {
    /// Maximum cached segment entries across all fonts (matching pretext 1.0 `#508`).
    static let maxSegmentEntries = 262_144

    private static let maxFontCopies = 64

    fileprivate struct FontState {
        var discretionaryHyphenWidth: Float?
        var metrics: [String: SegmentMetrics] = [:]
        var spaceWidth: Float?
    }

    private struct CacheState {
        var fonts: [String: FontState] = [:]
        var generation: UInt64 = 0
        var totalEntries: Int = 0
    }

    fileprivate final class FontCopy {
        let copy: CTFont
        // Keep the source font alive while its pointer keys the per-thread table.
        let source: CTFont

        init(source: CTFont) {
            self.copy = CTFontCreateCopyWithAttributes(source, 0, nil, nil)
            self.source = source
        }
    }

    fileprivate final class ThreadLocalCache {
        private static let threadKey: pthread_key_t? = {
            var key = pthread_key_t()
            let result = pthread_key_create(&key) { pointer in
                Unmanaged<ThreadLocalCache>.fromOpaque(pointer).release()
            }
            return result == 0 ? key : nil
        }()

        static var current: ThreadLocalCache {
            guard let threadKey else { return ThreadLocalCache() }
            if let pointer = pthread_getspecific(threadKey) {
                return Unmanaged<ThreadLocalCache>.fromOpaque(pointer).takeUnretainedValue()
            }
            let cache = ThreadLocalCache()
            let retained = Unmanaged.passRetained(cache)
            if pthread_setspecific(threadKey, retained.toOpaque()) != 0 {
                retained.release()
            }
            return cache
        }

        var fontCopies: [UnsafeRawPointer: FontCopy] = [:]
        var fonts: [String: FontState] = [:]
        var generation: UInt64 = 0
        var owner: ObjectIdentifier?
        var totalEntries: Int = 0

        func fontCopy(for source: CTFont) -> CTFont {
            let key = UnsafeRawPointer(Unmanaged.passUnretained(source).toOpaque())
            if let existing = fontCopies[key] {
                return existing.copy
            }
            if fontCopies.count >= SegmentMetricsCache.maxFontCopies {
                fontCopies.removeAll()
            }
            let entry = FontCopy(source: source)
            fontCopies[key] = entry
            return entry.copy
        }

        func store(
            _ metrics: SegmentMetrics,
            for segment: String,
            fontKey: String
        ) {
            let existing = fonts[fontKey]?.metrics[segment]
            if existing == nil && totalEntries >= SegmentMetricsCache.maxSegmentEntries {
                fonts.removeAll()
                totalEntries = 0
            }
            if existing == nil {
                totalEntries += 1
            }
            fonts[fontKey, default: FontState()].metrics[segment] = metrics
        }

        func sync(to sharedGeneration: UInt64, owner cacheOwner: ObjectIdentifier) {
            guard owner != cacheOwner || generation != sharedGeneration else { return }
            fontCopies.removeAll()
            fonts.removeAll()
            generation = sharedGeneration
            owner = cacheOwner
            totalEntries = 0
        }
    }

    /// Single-thread session used for the duration of one `measureAnalysis` call.
    ///
    /// Hits in the thread-local cache avoid locking entirely. Misses fall back to
    /// the shared cache, then measure via `measurer` outside the lock, batching
    /// writes back to the shared cache in `commit()`.
    final class Session {
        private let cache: SegmentMetricsCache
        private let fontKey: String
        private let generation: UInt64
        private let local: ThreadLocalCache
        private var pendingDiscretionaryHyphenWidth: Float?
        private var pendingMetrics: [(String, SegmentMetrics)] = []
        private var pendingSpaceWidth: Float?

        fileprivate init(
            cache: SegmentMetricsCache,
            fontKey: String,
            generation: UInt64,
            local: ThreadLocalCache
        ) {
            self.cache = cache
            self.fontKey = fontKey
            self.generation = generation
            self.local = local
        }

        func commit() {
            guard !pendingMetrics.isEmpty
                || pendingSpaceWidth != nil
                || pendingDiscretionaryHyphenWidth != nil
            else {
                return
            }
            let spaceWidth = pendingSpaceWidth
            let hyphenWidth = pendingDiscretionaryHyphenWidth
            let metrics = pendingMetrics
            pendingSpaceWidth = nil
            pendingDiscretionaryHyphenWidth = nil
            pendingMetrics.removeAll(keepingCapacity: false)

            cache.commitBatch(
                discretionaryHyphenWidth: hyphenWidth,
                fontKey: fontKey,
                generation: generation,
                metrics: metrics,
                spaceWidth: spaceWidth
            )
        }

        func discretionaryHyphenWidth(measurer: any TextWidthMeasuring) -> Float {
            if let cached = local.fonts[fontKey]?.discretionaryHyphenWidth {
                return cached
            }
            if let shared = cache.sharedDiscretionaryHyphenWidth(fontKey: fontKey, generation: generation) {
                local.fonts[fontKey, default: FontState()].discretionaryHyphenWidth = shared
                return shared
            }
            let measured = measurer.measureDiscretionaryHyphenWidth()
            local.fonts[fontKey, default: FontState()].discretionaryHyphenWidth = measured
            pendingDiscretionaryHyphenWidth = measured
            return measured
        }

        func metrics(
            for segment: String,
            measurer: any TextWidthMeasuring
        ) -> SegmentMetrics {
            if let cached = local.fonts[fontKey]?.metrics[segment] {
                return cached
            }
            if let shared = cache.sharedMetrics(for: segment, fontKey: fontKey, generation: generation) {
                local.store(shared, for: segment, fontKey: fontKey)
                return shared
            }
            let measured = SegmentMetrics(
                containsCJK: isCJK(segment),
                width: measurer.measureWidth(segment)
            )
            local.store(measured, for: segment, fontKey: fontKey)
            pendingMetrics.append((segment, measured))
            return measured
        }

        func spaceWidth(measurer: any TextWidthMeasuring) -> Float {
            if let cached = local.fonts[fontKey]?.spaceWidth {
                return cached
            }
            if let shared = cache.sharedSpaceWidth(fontKey: fontKey, generation: generation) {
                local.fonts[fontKey, default: FontState()].spaceWidth = shared
                return shared
            }
            let measured = measurer.measureSpaceWidth()
            local.fonts[fontKey, default: FontState()].spaceWidth = measured
            pendingSpaceWidth = measured
            return measured
        }
    }

    private let lock = OSAllocatedUnfairLock(initialState: CacheState())

    /// Number of segment metric entries currently stored in the shared cache.
    var entryCount: Int {
        lock.withLock { $0.totalEntries }
    }

    /// Clear all cached metrics across the shared cache and invalidate thread-local caches.
    func clear() {
        let newGeneration = lock.withLock { state -> UInt64 in
            state.fonts.removeAll()
            state.generation &+= 1
            state.totalEntries = 0
            return state.generation
        }
        ThreadLocalCache.current.sync(to: newGeneration, owner: ObjectIdentifier(self))
    }

    /// Get cached metrics or measure and cache.
    func getOrMeasure(
        _ segment: String,
        font: FontDescriptor,
        measurer: any TextWidthMeasuring
    ) -> SegmentMetrics {
        if let cached = metrics(for: segment, font: font) {
            return cached
        }
        let measured = SegmentMetrics(
            containsCJK: isCJK(segment),
            width: measurer.measureWidth(segment)
        )
        store(measured, for: segment, font: font)
        return measured
    }

    /// Creates a lock-amortized session bound to the current thread and `font`.
    func makeSession(font: FontDescriptor) -> Session {
        let sharedGeneration = lock.withLock { $0.generation }
        let local = ThreadLocalCache.current
        local.sync(to: sharedGeneration, owner: ObjectIdentifier(self))
        return Session(
            cache: self,
            fontKey: font.cacheKey,
            generation: sharedGeneration,
            local: local
        )
    }

    /// Look up cached metrics for a segment in the given font.
    func metrics(for segment: String, font: FontDescriptor) -> SegmentMetrics? {
        lock.withLock { state in
            state.fonts[font.cacheKey]?
                .metrics[segment]
        }
    }

    /// Store metrics for a segment in the given font, evicting the whole cache
    /// when inserting a new entry would exceed `maxSegmentEntries`.
    func store(_ metrics: SegmentMetrics, for segment: String, font: FontDescriptor) {
        let fontKey = font.cacheKey
        let generation = lock.withLock { state -> UInt64 in
            let existing = state.fonts[fontKey]?.metrics[segment]
            if existing == nil && state.totalEntries >= Self.maxSegmentEntries {
                state.fonts.removeAll()
                state.generation &+= 1
                state.totalEntries = 0
            }
            if existing == nil {
                state.totalEntries += 1
            } else {
                state.generation &+= 1
            }
            state.fonts[fontKey, default: FontState()].metrics[segment] = metrics
            return state.generation
        }
        let local = ThreadLocalCache.current
        local.sync(to: generation, owner: ObjectIdentifier(self))
        local.store(metrics, for: segment, fontKey: fontKey)
    }

    /// Returns a private `CTFont` copy owned by the calling thread.
    func threadLocalFontCopy(for source: CTFont) -> CTFont {
        ThreadLocalCache.current.fontCopy(for: source)
    }

    private func commitBatch(
        discretionaryHyphenWidth: Float?,
        fontKey: String,
        generation: UInt64,
        metrics: [(String, SegmentMetrics)],
        spaceWidth: Float?
    ) {
        lock.withLock { state in
            // Drop stale writes if clearCache() ran while this session was measuring.
            guard state.generation == generation else { return }
            for (segment, entry) in metrics {
                let existing = state.fonts[fontKey]?.metrics[segment]
                if existing == nil && state.totalEntries >= Self.maxSegmentEntries {
                    state.fonts.removeAll()
                    state.generation &+= 1
                    state.totalEntries = 0
                }
                if existing == nil {
                    state.totalEntries += 1
                }
                state.fonts[fontKey, default: FontState()].metrics[segment] = entry
            }
            if let spaceWidth {
                state.fonts[fontKey, default: FontState()].spaceWidth = spaceWidth
            }
            if let discretionaryHyphenWidth {
                state.fonts[fontKey, default: FontState()].discretionaryHyphenWidth = discretionaryHyphenWidth
            }
        }
    }

    private func sharedDiscretionaryHyphenWidth(fontKey: String, generation: UInt64) -> Float? {
        lock.withLock { state in
            guard state.generation == generation else { return nil }
            return state.fonts[fontKey]?.discretionaryHyphenWidth
        }
    }

    private func sharedMetrics(
        for segment: String,
        fontKey: String,
        generation: UInt64
    ) -> SegmentMetrics? {
        lock.withLock { state in
            guard state.generation == generation else { return nil }
            return state.fonts[fontKey]?.metrics[segment]
        }
    }

    private func sharedSpaceWidth(fontKey: String, generation: UInt64) -> Float? {
        lock.withLock { state in
            guard state.generation == generation else { return nil }
            return state.fonts[fontKey]?.spaceWidth
        }
    }
}

/// Singleton shared across all prepare() calls.
let sharedMetricsCache = SegmentMetricsCache()
