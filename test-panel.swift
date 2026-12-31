
// Appended to QueueBar.swift by test-menu.sh, instead of the last line that runs the
// app: does what the panel's buttons and dragging do, to jobs in a queue of its own.
// With a file name, it draws the panel there and does nothing else.
guard let bin = ProcessInfo.processInfo.environment["COREQUEUE_BIN"], !bin.isEmpty, dir.contains("/corequeue-") else { fatalError("run it from test-menu.sh") }
let jobs = Jobs()
jobs.changed = { jobs.read() }
if CommandLine.arguments.count > 1 {
    jobs.read()
    pullRequests.wait()
    jobs.read()
    let line = jobs.line
    // Shown together: the pointer on a waiting job, one being dragged, or the question before a stop.
    switch CommandLine.arguments.dropFirst(2).first {
    case "hover": jobs.hovered = line.last?.key
    case "drag": (jobs.dragged, jobs.distance) = (line.last?.key, -52)
    case "stop": jobs.asking = jobs.rows.compactMap(\.job).first { $0.can == "stop" }?.key
    default: break
    }
    let model = Settings()
    let view = NSHostingView(rootView: JobsView(model: jobs, settings: model, tallest: 900) {}.background(Color(nsColor: .windowBackgroundColor)))
    let dark = CommandLine.arguments.last == "dark"
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = view
    model.read()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))
    let scale = 2.0, size = view.bounds.size
    guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
    image.size = size
    view.cacheDisplay(in: view.bounds, to: image)
    try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    exit(0)
}

var failures = 0
func check(_ name: String, _ good: Bool) {
    if !good { failures += 1 }
    print(good ? "ok: \(name)" : "FAIL: \(name): \(line()), \(jobs.failed)")
}
func line() -> [String] { jobs.rows.compactMap(\.job).filter { $0.state == .waiting }.map { $0.what } }
func job(_ what: String) -> Job { jobs.rows.compactMap(\.job).first { $0.what == what }! }
func settle() {
    let until = Date(timeIntervalSinceNow: 20)
    repeat { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1)) } while jobs.asked > 0 && until.timeIntervalSinceNow > 0
}
jobs.read()
check("the panel has the waiting jobs", line() == ["browser tests", "huge", "third"])
check("a running job has only Stop", actions(job("check")).map(\.title) == ["Stop"])
check("a waiting one Start Next, Hold and Stop", actions(job("huge")).map(\.title) == ["Start Next", "Hold", "Stop"])

// The first move with the mouse, in a window outside the screen.
let shown = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 660, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
let content = NSHostingView(rootView: JobsView(model: jobs, settings: Settings(), tallest: 560) {}.frame(height: 640, alignment: .top))
shown.contentView = content
shown.orderFrontRegardless()
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
func mouse(_ kind: NSEvent.EventType, _ x: Double, _ fromTop: Double) {
    let event = NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: 640 - fromTop), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: shown.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: kind == .leftMouseUp ? 0 : 1)!
    shown.sendEvent(event)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
}
func middle(_ what: String) -> Double {
    var y = 6.0
    for row in jobs.rows {
        if row.job?.what == what { return y + row.height / 2 }
        y += row.height
    }
    return 0
}
let from = middle("third"), to = middle("huge")
mouse(.leftMouseDown, 300, from)
for step in 1...10 { mouse(.leftMouseDragged, 300, from + (to - from) * Double(step) / 10) }
check("a job follows the mouse", jobs.dragged == job("third").key && abs(jobs.distance + rowHeight) < 1)
mouse(.leftMouseUp, 300, to)
check("let go, it is shown in its new place at once", line() == ["browser tests", "third", "huge"])
settle()
check("and the queue has it there", line() == ["browser tests", "third", "huge"] && !jobs.failed)
jobs.move(job("browser tests"), by: 5)
settle()
check("one dragged past the end is last", line() == ["third", "huge", "browser tests"] && !jobs.failed)
jobs.act(.hold, job("third"))
settle()
check("a job on hold is behind the others", line() == ["huge", "browser tests", "third"] && job("third").held && actions(job("third")).map(\.title) == ["Resume", "Stop"])
check("and can't be dragged", !jobs.line.contains { $0.what == "third" })
jobs.act(.resume, job("third"))
settle()
check("resumed, it is back in its place", line() == ["third", "huge", "browser tests"])
jobs.act(.leave, job("third"))
settle()
check("a waiting job that is stopped is listed as stopped by a person", line() == ["huge", "browser tests"] && job("third").state == .stopped)
jobs.act(.allow, job("third"))
settle()
check("until it is allowed again", !jobs.rows.contains { $0.job?.what == "third" })
jobs.act(.stop, job("check"))
check("stopping a running job asks first", jobs.asked == 0 && jobs.asking == job("check").key)
jobs.act(.stop, job("check"))
settle()
check("then it stops", job("check").state == .stopped && !jobs.failed)
exit(failures == 0 ? 0 : 1)
