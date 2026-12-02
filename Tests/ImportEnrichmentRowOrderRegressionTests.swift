import Foundation

@main
struct ImportEnrichmentRowOrderRegressionTests {
    static func main() {
        preservesLiveRowsAndInvalidatesSortOrder()
        print("Import enrichment row order regression passed")

        if CommandLine.arguments.contains("--benchmark") {
            for rowCount in [1_000, 5_000, 10_000] {
                benchmark(rowCount: rowCount)
            }
        }
    }

    private static func preservesLiveRowsAndInvalidatesSortOrder() {
        var values = [item("Song 10"), item("Song 2"), item("Song 2")]
        let initialIDs = values.map(\.trackID)
        let initialLocale = Locale(identifier: "en_US")
        let nextLocale = Locale(identifier: "sv_SE")
        var comparisonCount = 0
        let compare: (String, String) -> Bool = { lhs, rhs in
            comparisonCount += 1
            return titleIsAscending(lhs, rhs)
        }
        var builder = ImportEnrichmentRowSnapshotBuilder()

        let initialRows = builder.rows(for: values, locale: initialLocale, areTitlesInIncreasingOrder: compare)
        precondition(initialRows.map(\.id) == [initialIDs[1], initialIDs[2], initialIDs[0]])
        precondition(comparisonCount > 0)

        values[1].artist = "Updated artist"
        values[1].includesMetadataFailures = true
        values[1].setState(.running, for: .lyrics)
        values[1].setState(.noResults, for: .albumMetadata)
        comparisonCount = 0
        let runningRows = builder.rows(for: values, locale: initialLocale, areTitlesInIncreasingOrder: compare)
        precondition(comparisonCount == 0, "A status-only update must reuse the title order")
        precondition(runningRows == baselineRows(values))
        precondition(runningRows[0].artist == "Updated artist")
        precondition(runningRows[0].status == .running)
        precondition(runningRows[0].activePartLabels == [ImportEnrichmentPart.lyrics.label])
        precondition(runningRows[0].failedPartLabels == [ImportEnrichmentPart.albumMetadata.label])

        values[1].setState(.flushPending, for: .lyrics)
        let flushingRows = builder.rows(for: values, locale: initialLocale, areTitlesInIncreasingOrder: compare)
        precondition(comparisonCount == 0)
        precondition(flushingRows[0].status == .flushPending && flushingRows[0].activePartLabels.isEmpty)

        values.swapAt(1, 2)
        let reordered = builder.rows(for: values, locale: initialLocale, areTitlesInIncreasingOrder: compare)
        precondition(comparisonCount > 0 && reordered.map(\.id) == [initialIDs[2], initialIDs[1], initialIDs[0]])

        values[0].title = "Song 1"
        precondition(builder.rows(for: values, locale: initialLocale) == baselineRows(values))
        values[1] = item("Song 100")
        precondition(builder.rows(for: values, locale: initialLocale) == baselineRows(values))
        values.removeLast()
        precondition(builder.rows(for: values, locale: initialLocale) == baselineRows(values))

        comparisonCount = 0
        let localeRows = builder.rows(for: values, locale: nextLocale, areTitlesInIncreasingOrder: compare)
        precondition(comparisonCount > 0 && localeRows == baselineRows(values))
        builder.reset()
        comparisonCount = 0
        let resetRows = builder.rows(for: values, locale: nextLocale, areTitlesInIncreasingOrder: compare)
        precondition(comparisonCount > 0 && resetRows == localeRows)
        precondition(builder.rows(for: [], locale: nextLocale).isEmpty)
        comparisonCount = 0
        let restarted = builder.rows(for: values, locale: nextLocale, areTitlesInIncreasingOrder: compare)
        precondition(comparisonCount > 0 && restarted == resetRows)
    }

    private static func item(_ title: String) -> ImportEnrichmentItemState {
        ImportEnrichmentItemState(trackID: UUID(), title: title, artist: "Artist", album: "Album")
    }

    private static func titleIsAscending(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    private static func baselineRows(_ values: [ImportEnrichmentItemState]) -> [ImportEnrichmentRowSnapshot] {
        values.map(ImportEnrichmentRowSnapshot.init(state:)).sorted {
            titleIsAscending($0.title, $1.title)
        }
    }

    private static func benchmark(rowCount: Int) {
        let states: [ImportEnrichmentPartState] = [.pending, .running, .flushPending, .completed, .failed, .noResults, .skipped]
        let titlePrefixes = ["Song", "曲目", "Été", "Remix"]
        var seed: UInt64 = 237
        var values = (0..<rowCount).map { index in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            let title = index.isMultiple(of: 29) ? "同名 Mix 2" : "\(titlePrefixes[index % titlePrefixes.count]) \((seed >> 32) % 8_000)"
            var state = item(title)
            state.includesMetadataFailures = index.isMultiple(of: 2)
            for (offset, part) in ImportEnrichmentPart.allCases.enumerated() where (index + offset) % 3 != 0 {
                state.setState(states[(index / 3 + offset) % states.count], for: part)
            }
            return state
        }
        var builder = ImportEnrichmentRowSnapshotBuilder()
        for _ in 0..<3 {
            precondition(builder.rows(for: values) == baselineRows(values))
        }

        var baselineTimes: [Double] = []
        var cachedTimes: [Double] = []
        var coldTimes: [Double] = []
        for sample in 0..<25 {
            values[sample].setState(states[(sample + 2) % states.count], for: .lyrics)
            let baseline: (rows: [ImportEnrichmentRowSnapshot], milliseconds: Double)
            let cached: (rows: [ImportEnrichmentRowSnapshot], milliseconds: Double)
            if sample.isMultiple(of: 2) {
                baseline = measure { baselineRows(values) }
                cached = measure { builder.rows(for: values) }
            } else {
                cached = measure { builder.rows(for: values) }
                baseline = measure { baselineRows(values) }
            }
            var coldBuilder = ImportEnrichmentRowSnapshotBuilder()
            let cold = measure { coldBuilder.rows(for: values) }
            precondition(baseline.rows == cached.rows && baseline.rows == cold.rows)
            baselineTimes.append(baseline.milliseconds)
            cachedTimes.append(cached.milliseconds)
            coldTimes.append(cold.milliseconds)
        }
        print("\(rowCount) rows | baseline \(percentiles(baselineTimes)) | cached \(percentiles(cachedTimes)) | cold \(percentiles(coldTimes))")
    }

    private static func measure(
        _ buildRows: () -> [ImportEnrichmentRowSnapshot]
    ) -> (rows: [ImportEnrichmentRowSnapshot], milliseconds: Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let rows = buildRows()
        return (rows, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }

    private static func percentiles(_ samples: [Double]) -> String {
        let sorted = samples.sorted()
        let p95Index = Int(ceil(Double(sorted.count) * 0.95)) - 1
        return String(format: "p50 %.3f ms p95 %.3f ms", sorted[sorted.count / 2], sorted[p95Index])
    }
}
