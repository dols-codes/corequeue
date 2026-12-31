// Presses the controls of the settings window and checks what lands in the
// settings file. test.sh runs it on a Mac, with a file of its own; the window
// is never shown.
import AppKit
import SwiftUI

let env = ProcessInfo.processInfo.environment
guard let file = env["COREQUEUE_CONFIG"], file.contains("test"), env["COREQUEUE_BIN"] != nil else { fatalError("run it from test.sh") }
var failures = 0
func check(_ name: String, _ good: Bool) {
    if !good { failures += 1 }
    print(good ? "ok: \(name)" : "FAIL: \(name): \(saved())")
}
func saved() -> [String] { ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
func settle(_ seconds: Double = 0.8) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

_ = NSApplication.shared
let model = Settings()
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 1300), styleMask: [.titled], backing: .buffered, defer: false)
window.contentView = NSHostingView(rootView: SettingsView(model: model).frame(height: 1300))
model.read()
settle(1.5)

// The controls of one kind, from the top of the window down.
func all<T: NSView>(_ kind: T.Type, in view: NSView? = window.contentView) -> [T] {
    guard let view else { return [] }
    return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(kind, in: $0) }
}
func byHeight<T: NSView>(_ kind: T.Type) -> [T] {
    all(kind).sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
}

check("shows the budget from the file", model.values["budget"] == "6")
let switches = byHeight(NSSwitch.self), steppers = byHeight(NSStepper.self)
check("finds the controls (\(switches.count) switches, \(steppers.count) steppers)", switches.count == 4 && steppers.count == 1)
if failures > 0 { exit(1) }

switches[1].performClick(nil); settle()
check("the busy switch saves", saved().contains("load_limit=0"))
byHeight(NSSwitch.self)[1].performClick(nil); settle()
check("and goes back to the default", !saved().contains { $0.hasPrefix("load_limit") })
steppers[0].doubleValue += steppers[0].increment
steppers[0].sendAction(steppers[0].action, to: steppers[0].target); settle()
check("the jobs stepper saves", saved().contains("slots=7"))
let groups = byProject(model.costs)
check("jobs by project, the most used first", groups.map(\.id) == ["shop", "blog", "zoo"] && groups[0].often.map(\.job) == ["test", "unit"])
check("and one-off jobs apart", groups[1].often.map(\.job) == ["build"] && groups[1].seldom.map(\.job) == ["trial"])
window.contentView = NSHostingView(rootView: SettingsView(model: model, page: .jobs).frame(height: 1300)); settle()
check("closed projects show no jobs", byHeight(NSStepper.self).count == 1)
window.contentView = NSHostingView(rootView: SettingsView(model: model, page: .jobs, open: ["blog"]).frame(height: 1300)); settle()
check("an open one shows its regular jobs", byHeight(NSStepper.self).count == 2)
window.contentView = NSHostingView(rootView: SettingsView(model: model, page: .jobs, search: "BLOG").frame(height: 1300)); settle()
check("search finds all of them", byHeight(NSStepper.self).count == 2)
window.contentView = NSHostingView(rootView: SettingsView(model: model, page: .jobs).frame(height: 1300)); settle()
let job = byHeight(NSStepper.self)[0]
job.doubleValue += job.increment // one press
job.sendAction(job.action, to: job.target); settle()
check("a job's cores are saved", saved().contains("cost shop / check=2.5"))
window.contentView = NSHostingView(rootView: SettingsView(model: model).frame(height: 1300)); settle()
byHeight(NSSwitch.self)[0].performClick(nil); settle()
check("counting jobs only", saved().contains("budget=0"))
model.set("overtake", "600"); settle() // what its pop-up menu does; that isn't an AppKit control
check("overtaking is saved", saved().contains("overtake=600"))
model.set("budget", "7.5"); model.set("budget", "8"); settle()
check("the last of two quick changes wins", saved().contains("budget=8") && model.values["budget"] == "8")
check("the rest of the file is left alone", saved().first == "# mine" && saved().contains { $0.hasPrefix("dir=") })
model.reset(); settle(2)
check("restoring defaults keeps the folder and a job's cores", saved().count == 3 && saved()[1].hasPrefix("dir=") && saved()[2] == "cost shop / check=2.5")
exit(failures == 0 ? 0 : 1)
