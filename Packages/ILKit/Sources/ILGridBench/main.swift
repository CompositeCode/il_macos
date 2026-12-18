// S-2 measurement harness. Opens a window with the grid over a simulated 50,000-row list, runs the
// scenarios below and prints a JSON report. `--demo` opens the interactive demo window instead.
//
//   swift run -c release ILGridBench [--out report.json] [--rows 50000] [--demo]
import AppKit
import ILCore
import ILGrid
import SwiftUI

/// Logs when page requests reach the "network" and when they return (`--trace-fetch`).
struct TracingFetcher: GridRowFetching {
    let inner: any GridRowFetching
    func fetchRows(query: GridQuery, offset: Int, limit: Int) async throws -> GridPage {
        let start = CACurrentMediaTime()
        FileHandle.standardError.write(Data("[fetch] start offset \(offset) at \(String(format: "%.3f", start))\n".utf8))
        let page = try await inner.fetchRows(query: query, offset: offset, limit: limit)
        let end = CACurrentMediaTime()
        FileHandle.standardError.write(Data("[fetch] end offset \(offset) after \(String(format: "%.1f", (end - start) * 1000)) ms at \(String(format: "%.3f", end))\n".utf8))
        return page
    }
}

struct Report: Codable {
    var machine: String
    var build: String
    var rows: Int
    var pageLatencyMs: String
    var serverBuildSeconds: Double
    var footprintBaselineMB: Double
    var footprintAfterServerMB: Double
    var footprintAfterWindowMB: Double
    var footprintAfterScrollingMB: Double
    var footprintClientOnlyEstimateMB: Double
    var timeToFirstRowsMs: [Double]
    var timeToFirstPageDataMs: [Double]
    var scroll: [GridScrollProbe.Summary]
    var jumpFillMs: [String: Double]
    var requests: [String: Int]
    var cachedPagesAfterScroll: Int
    var editRoundTripMs: [String: Double]
    var optimisticApplyMs: [String: Double]
    var conflictRoundTripMs: [String: Double]
    var conflictsDetected: Int
    var pastePlanMs: Double
    var pasteApplyMs: Double
    var pasteResult: String
    var sortToFirstRowsMs: [Double]
    var filterToFirstRowsMs: Double
}

@MainActor
enum Bench {
    static var arguments: [String] { CommandLine.arguments }
    static func value(_ flag: String) -> String? {
        arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
    }

    static func mb(_ bytes: UInt64) -> Double { (Double(bytes) / 1_048_576 * 10).rounded() / 10 }
    static func ms(_ seconds: Double) -> Double { (seconds * 10_000).rounded() / 10 }
    static func now() -> Double { CACurrentMediaTime() }
    static func log(_ text: String) { FileHandle.standardError.write(Data("[bench] \(text)\n".utf8)) }

    static func stats(_ values: [Double]) -> [String: Double] {
        ["p50": ms(GridScrollProbe.percentile(values, 0.5)), "p95": ms(GridScrollProbe.percentile(values, 0.95)),
         "max": ms(values.max() ?? 0), "n": Double(values.count)]
    }

    /// `--screen builtin` / `--screen external` picks the display (refresh rate and scale differ).
    static var screen: NSScreen? {
        switch value("--screen") {
        case "builtin": NSScreen.screens.first { $0.localizedName.localizedCaseInsensitiveContains("built-in") }
        case "external": NSScreen.screens.first { !$0.localizedName.localizedCaseInsensitiveContains("built-in") }
        default: NSScreen.main
        }
    }

    static func makeWindow(content: some View) -> NSWindow {
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1600, height: 1000)
        let size = NSSize(width: min(1500, area.width - 40), height: min(900, area.height - 40))
        let frame = NSRect(x: area.minX + 20, y: area.maxY - size.height - 20, width: size.width, height: size.height)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false, screen: screen)
        window.setFrame(window.frameRect(forContentRect: frame), display: false)
        window.title = "S-2 Data grid"
        window.contentView = NSHostingView(rootView: content)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return window
    }

    /// Waits until the visible rows are all loaded (and drawn).
    static func waitForVisibleRows(_ controller: GridTableController, timeout: Double = 10) async -> Double {
        let start = now()
        while now() - start < timeout {
            let table = controller.tableView
            let visible = table.rows(in: table.visibleRect)
            if visible.length > 0, controller.dataSource.rowCount > 0,
               !(visible.location..<(visible.location + visible.length)).contains(where: { controller.dataSource.row(at: $0) == nil }) {
                table.window?.displayIfNeeded()
                return now() - start
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return timeout
    }

    static func run() async {
        let rows = Int(value("--rows") ?? "") ?? 50_000
        let baseline = GridScrollProbe.physicalFootprint()

        // Server (simulated; in the real app this memory lives on the server, not in the Mac app).
        var start = now()
        let server = SimulatedListServer(rowCount: rows, latency: 0.030...0.080)
        let serverBuild = now() - start
        let afterServer = GridScrollProbe.physicalFootprint()

        let fetcher: any GridRowFetching = arguments.contains("--trace-fetch") ? TracingFetcher(inner: server) : server
        let cache = PagedRowCache(fetcher: fetcher, configuration: {
            var configuration = PagedRowCache.Configuration()
            configuration.reportedTotalCap = nil
            return configuration
        }())
        let editor = GridEditController(cache: cache, writer: server)
        var controller: GridTableController?
        var sort: GridSort?
        let window = makeWindow(content: DataGridView(dataSource: cache, fields: server.fields,
                                                      actions: DataGridActions(sortChanged: { sort = $0 }),
                                                      onReady: { controller = $0 }))
        while controller == nil { try? await Task.sleep(for: .milliseconds(5)) }
        guard let grid = controller else { return }
        grid.flattensRows = arguments.contains("--flatten") || arguments.contains("--async-draw")
        grid.drawsRowsAsynchronously = arguments.contains("--async-draw")
        if arguments.contains("--table-grid") {
            // The S-2 "before": NSTableView draws grid lines and alternating rows.
            grid.tableView.gridStyleMask = [.solidVerticalGridLineMask, .solidHorizontalGridLineMask]
            grid.tableView.usesAlternatingRowBackgroundColors = true
        }
        log("flattensRows = \(grid.flattensRows), async = \(grid.drawsRowsAsynchronously)")
        try? await Task.sleep(for: .milliseconds(300)) // let the window settle on screen

        log("window ready (visible: \(window.occlusionState.contains(.visible)), app active: \(NSApp.isActive), App Nap assertion: \(benchActivity != nil))")
        if !window.occlusionState.contains(.visible), benchActivity == nil {
            log("warning: the window isn't visible and App Nap is allowed; frame times will degrade after a few seconds")
        }
        // 1. Time to first rows (cold cache), 5 runs via fresh queries.
        var ttfr: [Double] = []
        var dataReady: [Double] = []
        for run in 0..<(arguments.contains("--ttfr-once") ? 1 : 5) {
            let t0 = now()
            log("ttfr run \(run) start at \(String(format: "%.3f", t0))")
            cache.invalidate(keepCount: false) // cold: drop everything, count unknown
            while cache.row(at: 0) == nil, now() - t0 < 10 { try? await Task.sleep(for: .milliseconds(1)) }
            dataReady.append(now() - t0)
            _ = await waitForVisibleRows(grid)
            ttfr.append(now() - t0)
        }
        log("data ready ms: \(dataReady.map(ms)), first rows on screen ms: \(ttfr.map(ms))")
        let afterWindow = GridScrollProbe.physicalFootprint()

        log("first rows done")
        // 2. Scrolling.
        let probe = GridScrollProbe(controller: grid)
        var scroll: [GridScrollProbe.Summary] = []
        _ = await probe.run(name: "warm-up", duration: 1) { Int($0 * 200) }
        let steadyStartRequests = cache.requestsIssued
        log("warm-up done")
        if arguments.contains("--post-fling") {
            // Full-screen replacement of loaded rows before and after a fling and after 10 s idle (S-2 §3.4 regression check;
            // add --allow-app-nap to reproduce the old slowdown with a hidden window).
            cache.visibleRangeDidChange(0..<200); await cache.waitUntilIdle()
            var results: [GridScrollProbe.Summary] = []
            results.append(await probe.run(name: "alternate 0/60 before fling", duration: 2) { Int($0 * 240) % 2 == 0 ? 0 : 60 })
            results.append(await probe.run(name: "steady before fling", duration: 3) { Int($0 * 900) })
            let total = cache.rowCount
            results.append(await probe.run(name: "fling", duration: Double(value("--fling-seconds") ?? "") ?? 20) { Int($0 * Double(total)) })
            probe.scroll(toRow: 0); _ = await waitForVisibleRows(grid)
            cache.visibleRangeDidChange(0..<200); await cache.waitUntilIdle()
            results.append(await probe.run(name: "alternate 0/60 after fling", duration: 2) { Int($0 * 240) % 2 == 0 ? 0 : 60 })
            results.append(await probe.run(name: "steady after fling", duration: 3) { Int($0 * 900) })
            try? await Task.sleep(for: .seconds(10))
            results.append(await probe.run(name: "alternate after 10 s idle", duration: 2) { Int($0 * 240) % 2 == 0 ? 0 : 60 })
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: (try? encoder.encode(results)) ?? Data(), as: UTF8.self))
            exit(0)
        }
        if arguments.contains("--stall-repro") {
            // Bottom, back to the top, then a steady scroll: reproduces the one-off stall seen after the flings.
            let rows = cache.rowCount
            for target in [rows - 40, 0] {
                probe.scroll(toRow: target)
                _ = await waitForVisibleRows(grid)
            }
            let first = await probe.run(name: "steady after jump bottom→top", duration: 5) { Int($0 * 1_500) }
            let second = await probe.run(name: "steady again", duration: 5) { 1_500 + Int($0 * 1_500) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: (try? encoder.encode([first, second])) ?? Data(), as: UTF8.self))
            exit(0)
        }
        scroll.append(await probe.run(name: "steady 0→3,000 rows in 10 s (300 rows/s)", duration: 10) { Int($0 * 3_000) })
        let steadyRequests = cache.requestsIssued - steadyStartRequests
        let total = cache.rowCount
        let flingStartRequests = cache.requestsIssued, flingStartCancelled = cache.requestsCancelled
        scroll.append(await probe.run(name: "fling top→bottom \(total) rows in 20 s (2,500 rows/s)", duration: 20) { Int($0 * Double(total)) })
        let flingRequests = cache.requestsIssued - flingStartRequests
        let flingCancelled = cache.requestsCancelled - flingStartCancelled
        _ = await waitForVisibleRows(grid)
        scroll.append(await probe.run(name: "fling bottom→top \(total) rows in 5 s (10,000 rows/s, scroller drag)", duration: 5) { Int((1 - $0) * Double(total)) })
        _ = await waitForVisibleRows(grid)
        scroll.append(await probe.run(name: "steady at the bottom: \(total - 3_000)→\(total) in 10 s", duration: 10) { total - 3_000 + Int($0 * 3_000) })
        probe.scroll(toRow: 0)
        _ = await waitForVisibleRows(grid)
        scroll.append(await probe.run(name: "steady 0→3,000 again (after everything)", duration: 10) { Int($0 * 3_000) })

        log("scrolling done")
        if arguments.contains("--scroll-only") {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: (try? encoder.encode(scroll)) ?? Data(), as: UTF8.self))
            exit(0)
        }
        // 3. Scroller jumps: time until the visible rows are filled.
        var rng = SplitMix64(seed: 7)
        var jumps: [Double] = []
        for _ in 0..<30 {
            probe.scroll(toRow: Int(rng.next() % UInt64(max(total - 40, 1))))
            jumps.append(await waitForVisibleRows(grid))
        }
        await cache.waitUntilIdle()
        let afterScroll = GridScrollProbe.physicalFootprint()
        let cachedAfterScroll = cache.cachedPageCount

        log("jumps done")
        // 4. Edits: optimistic apply + server round trip (sequential, visible rows).
        probe.scroll(toRow: 1_000)
        _ = await waitForVisibleRows(grid)
        let titleField = server.fields[0]
        var optimistic: [Double] = []
        var trips: [Double] = []
        for i in 0..<100 {
            let index = 1_000 + (i % 30)
            let value = JSONValue.string("Edited \(i)")
            let t0 = now()
            let task = Task { await editor.commit(rowIndex: index, key: titleField.key, value: value) }
            // The optimistic replace happens synchronously before the first suspension.
            await Task.yield()
            if cache.row(at: index)?.data[titleField.key] == value { optimistic.append(now() - t0) }
            _ = await task.value
            trips.append(now() - t0)
        }

        log("edits done")
        // 5. Conflicts: remote edit, then a local edit from the stale version.
        var conflictTrips: [Double] = []
        var conflicts = 0
        for i in 0..<20 {
            let index = 1_000 + i
            guard let row = cache.row(at: index) else { continue }
            await server.simulateRemoteEdit(rowID: row.id, key: titleField.key, value: .string("Theirs \(i)"))
            let t0 = now()
            if case .conflict = await editor.commit(rowIndex: index, key: titleField.key, value: .string("Mine \(i)")) { conflicts += 1 }
            conflictTrips.append(now() - t0)
        }

        log("conflicts done")
        // 6. Paste: 200 existing rows × 3 columns + 300 new rows.
        grid.select(row: 2_000, column: 0)
        _ = await waitForVisibleRows(grid)
        await cache.waitUntilIdle()
        // Make sure rows 2,000–2,199 are cached (they span the visible range plus prefetch).
        cache.visibleRangeDidChange(2_000..<2_200)
        await cache.waitUntilIdle()
        let tsv = (0..<200).map { "Pasted \($0)\tdone\thigh" }.joined(separator: "\n")
        let t0 = now()
        let plan = GridPastePlanner.plan(cells: TSV.parse(tsv), anchorRow: 2_000, anchorColumn: 0, fields: server.fields,
                                         rowCount: cache.rowCount) { cache.row(at: $0) }
        let planTime = now() - t0
        let newRows = (0..<300).map { _ in ["title": JSONValue.string("New"), "status": "todo"] as [String: JSONValue] }
        var fullPlan = plan
        fullPlan.newRowBatches = [newRows]
        let t1 = now()
        let pasteResult = await editor.apply(fullPlan)
        let applyTime = now() - t1

        log("paste done")
        // 7. Sort / filter changes → first rows (server sorts 50k in-process; includes page latency).
        var sortTimes: [Double] = []
        for key in ["title", "due", "amount"] {
            cache.setQuery(GridQuery(sort: GridSort(key: key, direction: .descending)))
            sortTimes.append(await waitForVisibleRows(grid))
        }
        cache.setQuery(GridQuery(filter: ["all": [["field": "status", "op": "eq", "value": "done"]]]))
        let filterTime = await waitForVisibleRows(grid)
        _ = sort

        let report = Report(
            machine: machineDescription(), build: buildDescription(), rows: rows, pageLatencyMs: "30–80 (uniform), writes 40–90",
            serverBuildSeconds: (serverBuild * 100).rounded() / 100,
            footprintBaselineMB: mb(baseline), footprintAfterServerMB: mb(afterServer), footprintAfterWindowMB: mb(afterWindow),
            footprintAfterScrollingMB: mb(afterScroll),
            footprintClientOnlyEstimateMB: mb(afterScroll &- (afterServer &- baseline)),
            timeToFirstRowsMs: ttfr.map(ms), timeToFirstPageDataMs: dataReady.map(ms), scroll: scroll, jumpFillMs: stats(jumps),
            requests: ["steadyScroll": steadyRequests, "flingTopToBottom": flingRequests, "flingCancelled": flingCancelled,
                       "totalIssued": cache.requestsIssued, "serverFetches": await server.stats.fetches],
            cachedPagesAfterScroll: cachedAfterScroll,
            editRoundTripMs: stats(trips), optimisticApplyMs: stats(optimistic), conflictRoundTripMs: stats(conflictTrips),
            conflictsDetected: conflicts, pastePlanMs: ms(planTime), pasteApplyMs: ms(applyTime),
            pasteResult: "\(pasteResult.saved) updated, \(pasteResult.created) created, \(pasteResult.conflicts.count) conflicts, \(pasteResult.failures.count) failures (plan valid: \(plan.isValid), \(plan.updates.count) updates)",
            sortToFirstRowsMs: sortTimes.map(ms), filterToFirstRowsMs: ms(filterTime))

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = (try? encoder.encode(report)) ?? Data()
        print(String(decoding: data, as: UTF8.self))
        if let out = value("--out") { try? data.write(to: URL(fileURLWithPath: out)) }
        window.close()
        exit(0)
    }

    static func machineDescription() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
        let cpu = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let screen = (Bench.screen ?? NSScreen.main).map { "\(Int($0.frame.width))×\(Int($0.frame.height)) pt @\(Int($0.backingScaleFactor))x, max \($0.maximumFramesPerSecond) fps" } ?? "?"
        let name = (Bench.screen ?? NSScreen.main)?.localizedName ?? "?"
        return "\(cpu), \(ProcessInfo.processInfo.operatingSystemVersionString), \(name) \(screen)"
    }

    static func buildDescription() -> String {
        #if DEBUG
        "debug"
        #else
        "release"
        #endif
    }
}

nonisolated(unsafe) var benchActivity: NSObjectProtocol?
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    // App Nap throttles a process whose windows aren't visible (or that isn't frontmost) a few seconds
    // after it goes quiet: every frame then costs 10–20× more. That was the S-2 "post-fling slowdown"
    // (docs/spikes/S-2-data-grid.md §3.4). Measurements hold an assertion unless --allow-app-nap.
    if !CommandLine.arguments.contains("--allow-app-nap") {
        benchActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                              reason: "ILGridBench measures frame times")
    }
    if CommandLine.arguments.contains("--demo") {
        let window = Bench.makeWindow(content: GridSpikeDemoView())
        window.title = "S-2 Data grid demo (50,000 simulated rows)"
        window.setFrameAutosaveName("S2GridDemo")
    } else {
        Task { @MainActor in await Bench.run() }
    }
    app.run()
}
