import AppKit
import Darwin
import QuartzCore

/// Measurement tooling for S-2 (and later the CI performance tests in SPECIFICATION.md 18).
///
/// Drives the grid's clip view from a `CADisplayLink` and records, per display frame:
/// - the interval between display-link callbacks (a late callback = a dropped/hitched frame), and
/// - scroll work: scroll + table tiling + cell configuration (`layoutSubtreeIfNeeded` forced), and
/// - frame busy time: from the callback until the main run loop next goes idle, which also covers the
///   Core Animation commit where layer-backed cells draw. Busy time is the number to hold to the budget.
/// Programmatic scrolling is pessimistic: it bypasses AppKit's responsive-scrolling overdraw.
@MainActor
public final class GridScrollProbe: NSObject {
    public struct Summary: Codable, Sendable {
        public var name: String
        public var frames: Int
        public var durationSeconds: Double
        public var rowsScrolled: Int
        public var displayHz: Double
        public var intervalP50ms: Double
        public var intervalP95ms: Double
        public var intervalP99ms: Double
        public var intervalMaxms: Double
        /// Callbacks later than 1.5 × the display's frame duration.
        public var hitches: Int
        /// Sum of (interval − nominal) over hitched frames, per second of scrolling (Apple's hitch-time ratio).
        public var hitchMsPerSecond: Double
        public var workP50ms: Double
        public var workP95ms: Double
        public var workP99ms: Double
        public var workMaxms: Double
        public var busyP50ms: Double
        public var busyP95ms: Double
        public var busyP99ms: Double
        public var busyMaxms: Double
        /// Frames whose main-thread busy time exceeded the 60 Hz budget (16.7 ms) / the 120 Hz budget (8.3 ms).
        public var framesOver60HzBudget: Int
        public var framesOver120HzBudget: Int
        /// Fraction of frames showing at least one placeholder row.
        public var placeholderFrameFraction: Double
        /// Mean cell draws and cell configurations per frame.
        public var cellDrawsPerFrame: Double
        public var cellConfiguresPerFrame: Double
        /// "display-link", or "timer" when the display link never fired (display asleep / session locked).
        public var clock: String
    }

    private let controller: GridTableController
    private var link: CADisplayLink?
    private var intervals: [Double] = []
    private var nominals: [Double] = []
    private var work: [Double] = []
    private var busy: [Double] = []
    private var frameStart: CFTimeInterval?
    private var idleObserver: CFRunLoopObserver?
    private var placeholderFrames = 0
    private var lastTimestamp: CFTimeInterval?
    private var startTime: CFTimeInterval = 0
    private var duration: Double = 1
    private var path: (Double) -> Int = { _ in 0 }
    private var continuation: CheckedContinuation<Void, Never>?
    private var timer: Timer?
    private var usedTimer = false
    private var timerLast: CFTimeInterval?
    private var runID = 0
    private var drawsAtStart = 0
    private var configuresAtStart = 0

    public init(controller: GridTableController) {
        self.controller = controller
    }

    /// Scrolls so that `path(progress)` is the top visible row, for `progress` 0 → 1 over `duration`.
    public func run(name: String, duration: Double, path: @escaping (Double) -> Int) async -> Summary {
        intervals = []; nominals = []; work = []; busy = []; frameStart = nil; placeholderFrames = 0; lastTimestamp = nil
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, let start = self.frameStart else { return }
                self.busy.append(CACurrentMediaTime() - start)
                self.frameStart = nil
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        idleObserver = observer
        self.duration = duration
        self.path = path
        startTime = CACurrentMediaTime()
        drawsAtStart = GridCellView.drawCount
        configuresAtStart = GridCellView.configureCount
        let link = controller.scrollView.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        usedTimer = false
        runID += 1
        let thisRun = runID
        // Watchdog: no display-link callback within 1 s → drive from a 120 Hz timer instead.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, self.runID == thisRun, self.link != nil, self.work.isEmpty else { return }
            self.link?.invalidate()
            self.link = nil
            self.usedTimer = true
            self.startTime = CACurrentMediaTime()
            let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in MainActor.assumeIsolated { self.timerStep() } }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        await withCheckedContinuation { continuation = $0 }
        if let idleObserver { CFRunLoopRemoveObserver(CFRunLoopGetMain(), idleObserver, .commonModes) }
        idleObserver = nil
        let first = path(0), last = path(1)
        return summarize(name: name, rows: abs(last - first))
    }

    private func timerStep() {
        let now = CACurrentMediaTime()
        if let timerLast { intervals.append(now - timerLast); nominals.append(1.0 / 120) }
        timerLast = now
        frame { [weak self] in
            self?.timer?.invalidate()
            self?.timer = nil
            self?.timerLast = nil
        }
    }

    @objc private func step(_ link: CADisplayLink) {
        if let lastTimestamp {
            intervals.append(link.timestamp - lastTimestamp)
            nominals.append(link.duration)
        }
        lastTimestamp = link.timestamp
        frame { [weak self] in
            link.invalidate()
            self?.link = nil
        }
    }

    private func frame(finish: () -> Void) {
        let progress = min((CACurrentMediaTime() - startTime) / duration, 1)

        let start = CACurrentMediaTime()
        // The run loop never idled since the last frame: that frame was busy the whole interval.
        if let previous = frameStart { busy.append(start - previous) }
        frameStart = start
        scroll(toRow: path(progress))
        let elapsed = CACurrentMediaTime() - start
        work.append(elapsed)

        let table = controller.tableView
        let visible = table.rows(in: table.visibleRect)
        if (visible.location..<(visible.location + visible.length)).contains(where: { controller.dataSource.row(at: $0) == nil }) {
            placeholderFrames += 1
        }
        if progress >= 1 {
            finish()
            continuation?.resume()
            continuation = nil
        }
    }

    /// Scrolls and forces layout so the tiling work is attributable to this frame.
    public func scroll(toRow row: Int) {
        let clip = controller.scrollView.contentView
        let y = CGFloat(row) * (controller.tableView.rowHeight + controller.tableView.intercellSpacing.height)
        let maxY = max(controller.tableView.frame.height - clip.bounds.height, 0)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(y, maxY)))
        controller.scrollView.reflectScrolledClipView(clip)
        controller.scrollView.layoutSubtreeIfNeeded()
    }

    private func summarize(name: String, rows: Int) -> Summary {
        let nominal = nominals.isEmpty ? 1.0 / 60 : nominals.sorted()[nominals.count / 2]
        var hitches = 0
        var hitchTime = 0.0
        for interval in intervals where interval > nominal * 1.5 {
            hitches += 1
            hitchTime += interval - nominal
        }
        let total = intervals.reduce(0, +)
        return Summary(
            name: name, frames: work.count, durationSeconds: total, rowsScrolled: rows, displayHz: 1 / nominal,
            intervalP50ms: Self.percentile(intervals, 0.50) * 1000, intervalP95ms: Self.percentile(intervals, 0.95) * 1000,
            intervalP99ms: Self.percentile(intervals, 0.99) * 1000, intervalMaxms: (intervals.max() ?? 0) * 1000,
            hitches: hitches, hitchMsPerSecond: total > 0 ? hitchTime * 1000 / total : 0,
            workP50ms: Self.percentile(work, 0.50) * 1000, workP95ms: Self.percentile(work, 0.95) * 1000,
            workP99ms: Self.percentile(work, 0.99) * 1000, workMaxms: (work.max() ?? 0) * 1000,
            busyP50ms: Self.percentile(busy, 0.50) * 1000, busyP95ms: Self.percentile(busy, 0.95) * 1000,
            busyP99ms: Self.percentile(busy, 0.99) * 1000, busyMaxms: (busy.max() ?? 0) * 1000,
            framesOver60HzBudget: busy.filter { $0 > 1.0 / 60 }.count, framesOver120HzBudget: busy.filter { $0 > 1.0 / 120 }.count,
            placeholderFrameFraction: work.isEmpty ? 0 : Double(placeholderFrames) / Double(work.count),
            cellDrawsPerFrame: Double(GridCellView.drawCount - drawsAtStart) / Double(max(work.count, 1)),
            cellConfiguresPerFrame: Double(GridCellView.configureCount - configuresAtStart) / Double(max(work.count, 1)),
            clock: usedTimer ? "timer" : "display-link")
    }

    public static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(Int((Double(sorted.count - 1) * p).rounded()), sorted.count - 1)]
    }

    /// Physical footprint of this process (what Activity Monitor's "Memory" shows), in bytes.
    public nonisolated static func physicalFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(task_self_trap(), task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
