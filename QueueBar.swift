// The Mac's job queue in the menu bar: what is running, what waits, and what
// finished lately. It reads the queue's small files, every 3 seconds. To move, hold
// or stop a job it asks corequeue.
//   QueueBar            the menu bar item
//   QueueBar --print    the same as text, once (for a terminal)
//   QueueBar --forget   no longer opens at login (uninstall.sh uses it)
// Where they are and how many cores the jobs may use, it asks corequeue.
import AppKit
import ServiceManagement
import SwiftUI

var dir: String { settings["dir"] ?? NSHomeDirectory() + "/Library/Caches/corequeue/slots" }
var budget: Double { Double(settings["budget"] ?? "") ?? 0 }

// `cores`: what a running job counts for in the budget, or used on average.
// `ended`: passed, failed, stopped, or empty when the system didn't say.
// `why`: what a waiting job waits for, in corequeue's own words. `ticket`: its
// place in line, when it can move. `moved`: somebody put it at the top. `work`: the
// piece of work it is for, when corequeue knew. `can`: what corequeue lets people
// do with it: "stop" for a running job, "all" for a waiting one. `held`: on hold.
struct Job {
    enum State { case running, waiting, stopped, finished } // stopped: by a person, and not allowed again
    var project: String, what: String, folder: String, start: Date
    var branch = "", commit = "", work = "", end: Date?, waited = 0, cores: Double?, ended = "", why = "", alone = false, ticket: String?, moved = false
    var state = State.finished, id = "", can = "", held = false
    var took: TimeInterval { (end ?? start).timeIntervalSince(start) }
    // What corequeue calls it, and the same for one that waits after it moved.
    var name: String { ticket ?? id }
    var key: String { ticket.map { "waits \($0.split(separator: "-").last ?? "")" } ?? "\(state) \(id) \(end?.timeIntervalSince1970 ?? 0) \(project) \(what)" }
}

// Whether some process holds the file's lock: how the queue marks a slot or
// a place in line as taken. A stale file is never held.
func isHeld(_ path: String) -> Bool {
    let fd = open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    if flock(fd, LOCK_SH | LOCK_NB) == 0 { flock(fd, LOCK_UN); return false }
    return errno == EWOULDBLOCK
}

// The project a folder belongs to, for jobs from an older copy of the queue,
// which doesn't write it down. A worktree's .git is a file that names the main
// checkout; the worktree's own name then stands in for the branch.
var places: [String: (String, String)] = [:]
func place(_ folder: String) -> (project: String, worktree: String) {
    if let known = places[folder] { return known }
    let name = (folder as NSString).lastPathComponent
    var found = (name, "")
    if let git = try? String(contentsOfFile: folder + "/.git", encoding: .utf8),
       let end = git.range(of: "/.git/worktrees/"), git.hasPrefix("gitdir: ") {
        let main = (String(git.dropFirst(8)[..<end.lowerBound]) as NSString).lastPathComponent
        // "app-fix" beside "app" is shown as "fix".
        found = (main, name.hasPrefix(main + "-") ? String(name.dropFirst(main.count + 1)) : name)
    }
    places[folder] = found
    return found
}

// A job from its label, "name (job)", and folder.
func job(_ label: String, _ folder: String, start: Date) -> Job {
    var name = label, what = "job"
    if let open = label.range(of: " (", options: .backwards), label.hasSuffix(")") {
        name = String(label[..<open.lowerBound])
        what = String(label[open.upperBound...].dropLast())
    }
    let at = folder.isEmpty ? (name, "") : place(folder)
    return Job(project: at.0, what: what, folder: folder, start: start, branch: at.1)
}

// A slot or ticket file: the label and folder, a line for the queue, and the
// branch, commit and project, and the piece of work (not from an older copy of
// the queue).
func job(file: String, start: Date) -> Job {
    let lines = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").components(separatedBy: "\n")
    let label = lines[0].components(separatedBy: "\t")
    var found = job(label[0].isEmpty ? "starting" : label[0], label.count > 1 ? label[1] : "", start: start)
    if lines.count > 2, let end = lines[2].range(of: " project=") {
        for part in lines[2][..<end.lowerBound].split(separator: " ") {
            if part.hasPrefix("branch=") { found.branch = String(part.dropFirst(7)) }
            if part.hasPrefix("commit=") { found.commit = String(part.dropFirst(7)) }
            if part == "alone=1" { found.alone = true }
            if part.hasPrefix("can=") { found.can = String(part.dropFirst(4)) }
            // Its ticket's name says when it came too, until it is moved.
            if part.hasPrefix("since="), let at = Double(part.dropFirst(6)) {
                found.start = Date(timeIntervalSince1970: at)
                found.ticket = (file as NSString).lastPathComponent
            }
        }
        found.project = String(lines[2][end.upperBound...])
        if lines.count > 3 { found.work = lines[3] }
    }
    return found
}

func firstLine(_ path: String) -> String {
    ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").first.map(String.init) ?? "starting"
}

// The cores a running job counts for: its slot file's second line, or what it
// uses now when that is more. Nil for a job from an older copy of the queue.
func coresNow(_ slot: String) -> Double? {
    let lines = ((try? String(contentsOfFile: "\(dir)/\(slot)", encoding: .utf8)) ?? "").split(separator: "\n")
    guard lines.count > 1 else { return nil }
    var parts: [String: String] = [:]
    for part in lines[1].split(separator: " ") {
        let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
        if kv.count == 2 { parts[kv[0]] = kv[1] }
    }
    guard let planned = Double(parts["cores"] ?? "") else { return nil }
    let use = firstLine("\(dir)/use-\(slot.dropFirst(5))").split(separator: " ").map(String.init)
    return use.count == 2 && use[0] == parts["id"] ? max(planned, Double(use[1]) ?? 0) : planned
}

func running() -> [Job] {
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasPrefix("slot-") }.sorted()
    return files.compactMap { f in
        let path = "\(dir)/\(f)"
        guard isHeld(path) else { return nil }
        let at = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
        var found = job(file: path, start: at ?? Date())
        found.state = .running
        if let id = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").components(separatedBy: "\n").dropFirst().first?.split(separator: " ").first(where: { $0.hasPrefix("id=") }) { found.id = String(id.dropFirst(3)) }
        found.cores = budget > 0 && !found.alone ? coresNow(f) : nil
        return found
    }.sorted { $0.start < $1.start }
}

func waiting() -> [Job] {
    // Tickets are named <seconds>-<pid>, so sorting gives their place in line. A
    // time before 2001 is one that was moved to the top.
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: "\(dir)/queue")) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    return files.compactMap { f in
        guard isHeld("\(dir)/queue/\(f)"), let at = Double(f.split(separator: "-")[0]) else { return nil }
        var found = job(file: "\(dir)/queue/\(f)", start: Date(timeIntervalSince1970: at))
        found.state = .waiting
        found.moved = at < 1e9
        found.held = at > 9e9 // on hold it stands behind all others, at a time far ahead
        found.why = ((try? String(contentsOfFile: "\(dir)/queue/.why-\(f)", encoding: .utf8)) ?? "").trimmingCharacters(in: .newlines)
        return found
    }
}

// Every finished job still in the list, the latest last. The columns are
// described at the top of corequeue; an older copy writes fewer.
func finished() -> [Job] {
    let text = (try? String(contentsOfFile: "\(dir)/done.tsv", encoding: .utf8)) ?? ""
    return text.split(separator: "\n").compactMap { line in
        let c = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard c.count > 4, let s = Double(c[0]), let e = Double(c[1]) else { return nil }
        var found = job(c[3], c[4], start: Date(timeIntervalSince1970: s))
        found.end = Date(timeIntervalSince1970: e)
        found.waited = Int(c[2]) ?? 0
        found.cores = c.count > 5 ? Double(c[5]) : nil
        if c.count > 10 { (found.ended, found.branch, found.commit, found.project) = (c[7], c[8], c[9], c[10]) }
        if c.count > 11 { found.work = c[11] }
        if c.count > 12 { found.id = c[12] }
        return found
    }
}

// The jobs a person stopped and didn't allow again, the latest last.
func stopped() -> [Job] {
    let text = (try? String(contentsOfFile: "\(dir)/stopped.tsv", encoding: .utf8)) ?? ""
    return text.split(separator: "\n").compactMap { line in
        let c = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard c.count > 9, let at = Double(c[0]) else { return nil }
        var found = job(c[4], c[5], start: Date(timeIntervalSince1970: at))
        (found.state, found.id, found.end, found.branch, found.commit, found.project, found.work) = (.stopped, c[1], found.start, c[6], c[7], c[8], c[9])
        return found
    }
}

// How much longer a job takes that has run for `elapsed`: the middle one of
// its last 20 runs that took at least that long. One that failed or was
// stopped says nothing about it. Nil without such a run.
func left(_ job: Job, _ elapsed: TimeInterval, _ done: [Job]) -> TimeInterval? {
    let runs = done.filter { $0.project == job.project && $0.what == job.what && $0.ended != "failed" && $0.ended != "stopped" }
    // Under 20 seconds it often had nothing to do: that counts only for a job that is always that short.
    let real = runs.filter { $0.took >= 20 }
    let longer = (real.isEmpty ? runs : real).suffix(20).map(\.took).filter { $0 > elapsed }.sorted()
    return longer.isEmpty ? nil : longer[longer.count / 2] - elapsed
}

func about(_ seconds: TimeInterval) -> String {
    let minutes = Int((seconds / 60).rounded())
    return seconds < 50 ? "less than a minute" : minutes < 60 ? "about \(max(1, minutes)) min" : "about \(minutes / 60)h \(minutes % 60)m"
}

// --- Pull requests ---------------------------------------------------------

// The pull request of a branch, asked of GitHub's `gh` when that is installed
// and signed in. Only while the menu is open, once per project in 5 minutes,
// and never on the main thread. Without it the menu shows the branch.
struct Request: Decodable { var number: Int; var title: String; var headRefName: String; var headRefOid: String }
final class PullRequests {
    private struct Known { var at: Date; var branches: [String: Request] = [:]; var commits: [String: Request] = [:] }
    private var known: [String: Known] = [:]
    private let lock = NSLock()
    private let work = DispatchQueue(label: "pull-requests")
    private let gh = ProcessInfo.processInfo.environment["COREQUEUE_GH"]
        ?? ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh", NSHomeDirectory() + "/.local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }

    func of(_ job: Job) -> Request? {
        lock.lock()
        defer { lock.unlock() }
        // A folder on no branch, as in a check of one commit, goes by the commit.
        return job.branch.isEmpty ? known[job.project]?.commits[job.commit] : known[job.project]?.branches[job.branch]
    }

    func look(_ jobs: [Job]) {
        guard let gh, settings["pull_requests"] != "0" else { return }
        var folders: [String: String] = [:]
        for job in jobs where !job.commit.isEmpty && FileManager.default.fileExists(atPath: job.folder) { folders[job.project] = job.folder }
        for (project, folder) in folders {
            lock.lock()
            let due = known[project].map { $0.at.timeIntervalSinceNow < -300 } ?? true
            if due { known[project, default: Known(at: Date())].at = Date() }
            lock.unlock()
            if due { work.async { self.ask(gh, project, folder) } }
        }
    }
    func wait() { work.sync {} }

    private func ask(_ gh: String, _ project: String, _ folder: String) {
        let task = Process(), out = Pipe()
        task.executableURL = URL(fileURLWithPath: gh)
        task.arguments = ["pr", "list", "--state", "all", "--limit", "100", "--json", "number,title,headRefName,headRefOid"]
        task.currentDirectoryURL = URL(fileURLWithPath: folder)
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = out
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return }
        let stop = DispatchWorkItem { task.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: stop)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        stop.cancel()
        guard task.terminationStatus == 0, let found = try? JSONDecoder().decode([Request].self, from: data) else { return }
        var new = Known(at: Date())
        // The latest first: that one counts for a branch used twice.
        for r in found.reversed() where !["main", "master"].contains(r.headRefName) {
            new.branches[r.headRefName] = r
            new.commits[r.headRefOid] = r
        }
        lock.lock()
        known[project] = new
        lock.unlock()
    }
}
let pullRequests = PullRequests()

// A branch's name in words: "checks/faster-pages" is "Checks faster pages". Empty
// for one that says nothing: the main branch, and names made up by a program.
func words(_ branch: String) -> String {
    let last = branch.split(separator: "/").last.map(String.init) ?? ""
    if ["main", "master"].contains(branch) || last.range(of: "^project-thread-|-[0-9a-f]{6,}$|^[^a-zA-Z]*$", options: .regularExpression) != nil { return "" }
    let text = branch.replacingOccurrences(of: "^claude/", with: "", options: .regularExpression).replacingOccurrences(of: "[-_/]+", with: " ", options: .regularExpression)
    return text.prefix(1).uppercased() + text.dropFirst()
}

// Which piece of work a job is for: the title of what started it, else its pull
// request's, else its branch in words, else only the project.
func title(_ job: Job) -> String {
    let name = pullRequests.of(job)?.title ?? words(job.branch)
    let text = !job.work.isEmpty ? job.work : name.isEmpty ? job.project : "\(job.project): \(name)"
    return text.count > 64 ? text.prefix(63).trimmingCharacters(in: .whitespaces) + "…" : text
}

// What kind of job it is, from words in its name, and that kind's symbol. The
// first that fits counts: "browser test timing" is a measurement, "test build" a build.
let kinds: [(name: String, symbol: String, words: String)] = [
    ("Build", "hammer", "build|rebuild|package|compile"),
    ("Measurement", "gauge.with.needle", "bench|memory|measur|timing|trial|profile"),
    ("Pictures", "camera", "pictures?|screenshots?|shots"),
    ("Browser tests", "globe", "browser|screens|screen tests|playwright"),
    ("Unit tests", "checklist", "unit"),
    ("App tests", "iphone", "app tests"),
    ("Tests", "checklist", "tests?|vitest"),
    ("Release", "shippingbox", "release|deploy|install"),
    ("Full check", "checkmark.shield", "^check$"),
    ("Code check", "curlybraces", "clippy|lint|types|quick"),
    ("Check", "checkmark.shield", "check"),
]
func ownName(_ job: Job) -> String {
    let project = job.project.lowercased() + " "
    return job.what.lowercased().hasPrefix(project) ? String(job.what.dropFirst(project.count)) : job.what
}
func kind(_ job: Job) -> (name: String, symbol: String) {
    let own = ownName(job)
    let found = kinds.first { own.range(of: "\\b(\($0.words))", options: [.regularExpression, .caseInsensitive]) != nil }
    return found.map { ($0.name, $0.symbol) } ?? ("Other job", "gearshape")
}

// The kind, then the job's own name when that says more: "Code check, quick", but "Some browser tests" as it is.
func named(_ job: Job) -> String {
    let kind = kind(job).name, own = ownName(job)
    let same = own.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "s\\b", with: "", options: .regularExpression)
    let plain = kind.lowercased().replacingOccurrences(of: "s\\b", with: "", options: .regularExpression)
    if plain.contains(same) { return kind }
    return kind == "Other job" || same.hasPrefix(plain) || " \(same) ".contains(" \(plain) ") ? own.prefix(1).uppercased() + own.dropFirst() : "\(kind), \(own)"
}

// What it does: "Browser tests, PR 12". The branch or commit only when nothing
// else tells the job from another.
func doing(_ job: Job) -> String {
    let what = named(job)
    if let request = pullRequests.of(job) { return "\(what), PR \(request.number)" }
    if !job.work.isEmpty || !words(job.branch).isEmpty { return what }
    if !job.branch.isEmpty { return "\(what), \(job.branch)" }
    return job.commit.isEmpty ? what : "\(what), commit \(job.commit.prefix(7))"
}

// The rest, shown when the pointer rests on the job.
func details(_ job: Job) -> String {
    let request = pullRequests.of(job)
    return [job.work, "Job: \(job.what)", request.map { "PR \($0.number): \($0.title)" } ?? "", "Project: \(job.project)",
            job.branch.isEmpty ? "" : "Branch: \(job.branch)", job.commit.isEmpty ? "" : "Commit: \(job.commit.prefix(7))",
            job.folder.isEmpty ? "" : "Folder: \((job.folder as NSString).abbreviatingWithTildeInPath)"].filter { !$0.isEmpty }.joined(separator: "\n")
}

func span(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds))
    return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m \(s % 60)s" : "\(s / 3600)h \(s % 3600 / 60)m"
}

func load() -> String {
    var l = [0.0]
    getloadavg(&l, 1)
    return String(format: "Load %.0f on %d cores", l[0], ProcessInfo.processInfo.activeProcessorCount)
}

// A line is a job: its symbol, what there is to say about it and the symbol's
// color.
enum Row { case title(String), line(String, Job, String, NSColor), empty(String), gap(Int)
    // The same for the same job at the next look, wherever it stands then.
    var id: String {
        switch self {
        case .title(let text): "title \(text.prefix(7))"
        case .line(_, let job, _, _): job.key
        case .empty(let text): "empty \(text)"
        case .gap(let n): "gap \(n)"
        }
    }
}

func currentRows() -> [Row] {
    let now = Date(), run = running(), wait = waiting(), all = finished(), off = Array(stopped().reversed())
    let done = Array(all.filter { job in job.id.isEmpty || !off.contains { $0.id == job.id } }.suffix(6).reversed())
    pullRequests.look(run + wait + off + done)
    func say(_ parts: String?...) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    let used = run.reduce(0) { $0 + ($1.cores ?? 0) }
    let alone = run.contains { $0.alone }
    var out: [Row] = [.title("Running (\(run.count))" + (alone ? ": alone, nothing else starts until it ends" : budget > 0 ? ": \(text(used)) of \(text(budget)) cores" : ""))]
    out += run.isEmpty ? [.empty("Nothing")] : run.map { job in
        let elapsed = now.timeIntervalSince(job.start)
        let known = left(job, 0, all) != nil
        return .line("play.circle.fill", job, say(left(job, elapsed, all).map { about($0) + " left" } ?? (known ? "taking longer than usual" : nil),
                     "running for " + span(elapsed), job.alone ? nil : job.cores.map(coresLabel)), job.alone ? .systemPurple : .systemGreen)
    }
    out += [.gap(1), .title("Waiting (\(wait.count))")]
    out += wait.isEmpty ? [.empty("Nothing waits")] : wait.enumerated().map { place, job in
        .line(job.held ? "pause.circle" : "\(place + 1).circle", job, say(job.moved ? "starts next" : nil, job.why, "waiting for " + span(now.timeIntervalSince(job.start)), left(job, 0, all).map { "takes " + about($0) }), job.held ? .secondaryLabelColor : .systemOrange)
    }
    out += [.gap(2), .title("Finished lately")]
    out += off.map { job in
        .line("stop.circle.fill", job, say("stopped by you \(span(now.timeIntervalSince(job.start))) ago", "can't start again until you allow it"), .systemGray)
    }
    out += done.isEmpty && off.isEmpty ? [.empty("Nothing yet")] : done.map { job in
        let (symbol, word, color): (String, String, NSColor) = switch job.ended {
        case "passed": ("checkmark.circle.fill", "passed", .systemGreen)
        case "failed": ("xmark.circle.fill", "failed", .systemRed)
        case "stopped": ("stop.circle.fill", job.id.isEmpty ? "stopped" : "stopped by you", .systemGray)
        default: ("circle.fill", "ended", .tertiaryLabelColor)
        }
        return .line(symbol, job, say("\(word) \(span(now.timeIntervalSince(job.end!))) ago", "took " + span(job.took),
                     job.waited > 5 ? "waited " + span(Double(job.waited)) : nil, job.cores.map(coresLabel)), color)
    }
    return out
}

if CommandLine.arguments.contains("--print") {
    _ = currentRows() // asks for the pull requests
    pullRequests.wait()
    for row in currentRows() {
        switch row {
        case .title(let t): print(t)
        case .line(_, let job, let detail, _): print("  \(title(job))  \(doing(job)), \(detail)")
        case .empty(let t): print("  \(t)")
        case .gap: print("")
        }
    }
    print("\n  \(load())")
    exit(0)
}

final class Bar: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let panel = NSPopover()
    let jobs = Jobs()
    let model = Settings()
    var window: NSWindow?

    func applicationDidFinishLaunching(_ note: Notification) {
        panel.behavior = .transient // a click anywhere else closes it
        panel.delegate = self
        jobs.changed = { [weak self] in self?.refresh() }
        item.button?.target = self
        item.button?.action = #selector(openOrClose)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        item.button?.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Job queue")
        item.button?.imagePosition = .imageLeading
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common) // also while a menu is open
        refresh()
    }

    // Opening the app again shows the settings: a full menu bar can hide the icon.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return false
    }

    // The menu bar shows running and waiting: "2", or "3 +4" with four waiting.
    func refresh() {
        let running = running(), run = running.count, wait = waiting().count
        let text = run + wait == 0 ? "" : wait > 0 ? " \(run) +\(wait)" : " \(run)"
        if item.button?.title != text { item.button?.title = text }
        item.button?.toolTip = "\(run) running\(running.contains { $0.alone } ? " alone" : ""), \(wait) waiting"
        if panel.isShown { jobs.read() }
    }

    @objc func openOrClose() {
        guard let button = item.button else { return }
        if panel.isShown { return panel.performClose(nil) }
        jobs.opened()
        jobs.read()
        model.read()
        // Made anew each time: closed, it costs nothing.
        let tallest = (button.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let view = NSHostingController(rootView: JobsView(model: jobs, settings: model, tallest: tallest - 90) { [weak self] in
            self?.panel.performClose(nil)
            self?.showSettings()
        })
        view.sizingOptions = .preferredContentSize
        panel.contentViewController = view
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        view.view.window?.makeKey()
    }
    func popoverDidClose(_ note: Notification) { panel.contentViewController = nil }

    // Made anew each time, like the panel: closed, it would keep its memory.
    func windowWillClose(_ note: Notification) {
        window?.contentViewController = nil
        window = nil
    }

    @objc func showSettings() {
        model.read()
        if window == nil {
            let new = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            new.title = "CoreQueue Settings"
            new.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            new.isReleasedWhenClosed = false
            new.delegate = self
            new.setContentSize(NSSize(width: 480, height: 640))
            new.center()
            window = new
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

if CommandLine.arguments.contains("--forget") {
    if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() }
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
let bar = Bar()
app.delegate = bar
// For checking the window without opening it: --snapshot <file.png> [dark]
if let at = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > at + 1 {
    app.appearance = NSAppearance(named: CommandLine.arguments.last == "dark" ? .darkAqua : .aqua)
    let model = Settings()
    let view = NSHostingView(rootView: SettingsView(model: model).frame(height: 1180).background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 1180), styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = view
    model.read()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 2))
    view.layoutSubtreeIfNeeded()
    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
    view.cacheDisplay(in: view.bounds, to: image)
    try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[at + 1]))
    exit(0)
}
app.run()
