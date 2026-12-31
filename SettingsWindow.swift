// The settings window. It only shows `corequeue config` and calls
// `corequeue set`, so the settings file stays the one place they live.
import AppKit
import ServiceManagement
import SwiftUI

// Runs corequeue and returns what it printed, or nil when it failed.
func devQueue(_ arguments: String...) -> String? { devQueue(arguments) }
func devQueue(_ arguments: [String]) -> String? {
    let task = Process(), out = Pipe()
    task.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["COREQUEUE_BIN"] ?? NSHomeDirectory() + "/.local/bin/corequeue")
    task.arguments = arguments
    // What is pressed here, a person pressed, also when a Claude session opened the app.
    task.environment = ProcessInfo.processInfo.environment.filter { !["CLAUDECODE", "CLAUDE_CODE_HOST_SESSION_ID"].contains($0.key) }
    task.standardOutput = out
    task.standardError = FileHandle.nullDevice
    guard (try? task.run()) != nil else { return nil }
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    task.waitUntilExit()
    return task.terminationStatus == 0 ? text : nil
}

// `corequeue config`, as pairs. Run again when the menu opens, as the budget
// can change while this runs.
func readSettings() -> [String: String] {
    var found: [String: String] = [:]
    for line in (devQueue("config") ?? "").split(separator: "\n") {
        let kv = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        if kv.count == 2 { found[kv[0]] = kv[1] }
    }
    return found
}
var settings = readSettings()

struct Cost: Identifiable {
    var id: String; var cores: Double; var isSet: Bool; var note: String // id: "project / job"
    var project: String { id.range(of: " / ").map { String(id[..<$0.lowerBound]) } ?? id }
    var job: String { id.range(of: " / ").map { String(id[$0.upperBound...]) } ?? id }
    var runs: Int { note.split(separator: " ").compactMap { Int($0) }.first ?? 0 }
}

// The measured jobs of each project, the ones that run most first, apart from those
// that ran only once or twice: with agents, that is most of them.
struct Project: Identifiable { var id: String; var often: [Cost]; var seldom: [Cost] }
func byProject(_ costs: [Cost]) -> [Project] {
    let groups = Dictionary(grouping: costs.filter { !$0.isSet }, by: \.project)
    let runs = groups.mapValues { $0.reduce(0) { $0 + $1.runs } }
    return groups.keys.sorted { (runs[$0]!, $1) > (runs[$1]!, $0) }.map { name in
        let jobs = groups[name]!.sorted { ($0.runs, $1.job) > ($1.runs, $0.job) }
        return Project(id: name, often: jobs.filter { $0.runs > 2 }, seldom: jobs.filter { $0.runs <= 2 })
    }
}

final class Settings: ObservableObject {
    @Published var values: [String: String] = [:]
    @Published var costs: [Cost] = []
    @Published var failed = false
    private let work = DispatchQueue(label: "corequeue")
    private var changes = 0 // still on their way to the file
    let computer = Double(ProcessInfo.processInfo.activeProcessorCount)

    func number(_ key: String) -> Double { Double(values[key] ?? "") ?? 0 }

    func read() {
        work.async {
            let config = readSettings(), costs = devQueue("costs") ?? ""
            self.onMain {
                // A newer change is on its way: its own read follows.
                guard self.changes == 0 else { return }
                self.failed = config.isEmpty
                if !config.isEmpty { self.values = config; settings = config }
                self.costs = costs.split(separator: "\n").compactMap { line in
                    let c = line.split(separator: "\t").map(String.init)
                    guard c.count == 3, let n = Double(c[0]) else { return nil }
                    return Cost(id: c[1], cores: n, isSet: c[2].hasPrefix("set"), note: c[2])
                }
            }
        }
    }

    // Nil: back to the default.
    func set(_ key: String, _ value: String?) {
        if let value, !key.hasPrefix("cost ") {
            if values[key] == value { return }
            values[key] = value
        }
        changes += 1
        work.async {
            let done = (value.map { devQueue("set", key, $0) } ?? devQueue("unset", key)) != nil
            self.onMain {
                self.changes -= 1
                self.read()
                if !done { NSSound.beep() }
            }
        }
    }

    func reset() {
        for key in ["budget", "budget_command", "job_max", "slots", "squeeze", "overtake", "fast", "nice", "load_limit", "load_wait_max", "notify", "notify_after"] { set(key, nil) }
    }

    // Also while a menu is open, when the main queue waits.
    private func onMain(_ body: @escaping () -> Void) {
        RunLoop.main.perform(inModes: [.common], block: body)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}

func text(_ n: Double) -> String { n.rounded() == n ? String(Int(n)) : String(format: "%.1f", n) }
func coresLabel(_ n: Double) -> String { text(n) + (n == 1 ? " core" : " cores") }

// A slider that saves when it is let go, not at every step on the way.
struct NumberSlider: View {
    var title: String, help: String, value: Double, range: ClosedRange<Double>, step: Double
    var label: (Double) -> String
    var save: (Double) -> Void
    @State private var moving: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) { Text(label(moving ?? value)).monospacedDigit() }
            Slider(value: Binding(get: { moving ?? min(max(value, range.lowerBound), range.upperBound) }, set: { moving = $0 }), in: range, step: step) { editing in
                guard !editing, let new = moving else { return }
                save(new)
                moving = nil
            }
            .labelsHidden()
            .accessibilityLabel(title)
            .accessibilityValue(label(moving ?? value))
            Text(help).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: Settings
    @State var page = Page.general
    @State var search = ""
    @State var open: Set<String> = [] // projects
    @State var rare: Set<String> = [] // projects that also show the jobs that ran once or twice
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    enum Page: String, CaseIterable { case general = "General", jobs = "Jobs" }

    private func choice(_ key: String, _ options: [Double]) -> Binding<Double> {
        // The nearest option, for a value set by hand in the file.
        Binding(get: { options.min { abs($0 - model.number(key)) < abs($1 - model.number(key)) } ?? 0 }, set: { model.set(key, text($0)) })
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Page", selection: $page) { ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.top, 14)
            if model.failed {
                Text("The corequeue command isn't installed. Run install.sh again.").foregroundStyle(.red).padding(.top, 10)
            }
            if page == .general { general } else { jobs }
        }
        .frame(width: 480)
        .frame(minHeight: 420, idealHeight: 640, maxHeight: .infinity)
    }

    private var general: some View {
        Form {
            Section("Cores") {
                if let command = model.values["budget_command"], !command.isEmpty {
                    LabeledContent("Cores for all jobs") { Text(coresLabel(model.number("budget"))) }
                    LabeledContent("Set by a command") { Text(command).lineLimit(2).truncationMode(.middle).font(.caption).textSelection(.enabled) }
                    Button("Set it here instead") { model.set("budget", text(model.number("budget"))) }
                } else if model.number("budget") > 0 {
                    NumberSlider(title: "Cores for all jobs", help: "Jobs wait when the ones running already use this many. This Mac has \(text(model.computer)).",
                                 value: model.number("budget"), range: 1...model.computer, step: 0.5, label: coresLabel) { model.set("budget", text($0)) }
                }
                Toggle("Count cores, not only jobs", isOn: Binding(get: { model.number("budget") > 0 }, set: { model.set("budget", $0 ? text(model.computer) : "0") }))
                NumberSlider(title: "Most for one job", help: "What a job may use when nothing else runs.",
                             value: model.number("job_max"), range: 1...model.computer, step: 1, label: coresLabel) { model.set("job_max", text($0)) }
                LabeledContent("Jobs at once, at most") {
                    Text(text(model.number("slots"))).monospacedDigit()
                    Stepper("Jobs at once, at most", value: Binding(get: { max(1, Int(model.number("slots"))) }, set: { model.set("slots", String($0)) }), in: 1...20).labelsHidden()
                }
            }
            Section("Order") {
                NumberSlider(title: "Room the next job needs", help: "It starts when this much of what it normally uses is free. Lower starts jobs sooner, but slower.",
                             value: model.number("squeeze"), range: 10...100, step: 10, label: { text($0) + "%" }) { model.set("squeeze", text($0)) }
                Picker("Small jobs may go ahead of a big one for", selection: choice("overtake", [0, 60, 120, 300, 600, 1200])) {
                    Text("Never").tag(0.0)
                    ForEach([1.0, 2, 5, 10, 20], id: \.self) { Text(text($0) + " min").tag($0 * 60) }
                }
            }
            Section("Keeping the Mac responsive") {
                Picker("Priority of jobs", selection: choice("nice", [0, 5, 10, 20])) {
                    Text("Normal").tag(0.0)
                    Text("A little lower").tag(5.0)
                    Text("Low").tag(10.0)
                    Text("Lowest").tag(20.0)
                }
                Toggle("Wait while the Mac is busy", isOn: Binding(get: { model.number("load_limit") > 0 }, set: { model.set("load_limit", $0 ? nil : "0") }))
                if model.number("load_limit") > 0 {
                    Picker("But at most", selection: choice("load_wait_max", [60, 300, 600, 1200, 1800])) {
                        ForEach([1.0, 5, 10, 20, 30], id: \.self) { Text(text($0) + " min").tag($0 * 60) }
                    }
                }
                Toggle("Say which app holds jobs up", isOn: Binding(get: { model.values["notify"] != "0" }, set: { model.set("notify", $0 ? "1" : "0") }))
            }
            Section {
                Toggle("Open CoreQueue at login", isOn: Binding(get: { atLogin }, set: { on in
                    do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() } catch { NSSound.beep() }
                    atLogin = SMAppService.mainApp.status == .enabled
                }))
                Button("Restore defaults") { model.reset() }.help("Keeps the cores you set for single jobs")
            }
        }
        .formStyle(.grouped)
    }

    // The jobs somebody set first, the others by project. Most ran only once or
    // twice, so those wait behind a button.
    private var jobs: some View {
        let mine = model.costs.filter(\.isSet)
        let found = model.costs.filter { $0.id.localizedCaseInsensitiveContains(search) }
        return Form {
            Section {
                TextField("Search", text: $search, prompt: Text("Search jobs")).labelsHidden()
            }
            if model.costs.isEmpty {
                Section { Text("Nothing here yet. Jobs show up after their first run, with the cores they used.").foregroundStyle(.secondary) }
            } else if !search.isEmpty {
                Section {
                    if found.isEmpty { Text("No job has that in its name").foregroundStyle(.secondary) }
                    ForEach(found) { row($0, $0.id) }
                }
            } else {
                if !mine.isEmpty { Section("Set by you") { ForEach(mine) { row($0, $0.id, note: false) } } }
                Section {
                    ForEach(byProject(model.costs)) { group in
                        let project = group.id, count = group.often.count + group.seldom.count
                        let isOpen = open.contains(project)
                        Button { if isOpen { open.remove(project) } else { open.insert(project) } } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 12)
                                Text(project).fontWeight(isOpen ? .semibold : .regular)
                                Spacer()
                                Text("\(count) job\(count == 1 ? "" : "s")").foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityValue(isOpen ? "open" : "closed")
                        if isOpen {
                            ForEach(group.often) { row($0, $0.job).padding(.leading, 18) }
                            if rare.contains(project) || group.often.isEmpty { ForEach(group.seldom) { row($0, $0.job).padding(.leading, 18) } }
                            if !group.seldom.isEmpty, !group.often.isEmpty {
                                Button(rare.contains(project) ? "Hide jobs that ran once or twice" : "Show \(group.seldom.count) that ran once or twice") {
                                    if rare.remove(project) == nil { rare.insert(project) }
                                }.buttonStyle(.link).padding(.leading, 18)
                            }
                        }
                    }
                } header: { Text("Measured") } footer: {
                    Text("The cores each job used. Set one yourself when it's wrong. Jobs that haven't run for 30 days leave the list, and after 3 days when they ran only once or twice.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ cost: Cost, _ name: String, note: Bool = true) -> some View {
        LabeledContent {
            if cost.isSet { Button("Measure") { model.set("cost " + cost.id, nil) }.help("Use the measured cores again") }
            Text(coresLabel(cost.cores)).monospacedDigit()
            Stepper("Cores for \(cost.id)", value: Binding(get: { cost.cores }, set: { model.set("cost " + cost.id, text($0)) }), in: 0.5...model.computer, step: 0.5).labelsHidden()
        } label: {
            Text(name)
            if note { Text(cost.isSet ? "Set by you" : cost.note.prefix(1).uppercased() + cost.note.dropFirst()) }
        }
    }
}
