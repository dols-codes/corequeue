// The list under the menu bar icon. Waiting jobs can be dragged into another
// order; the buttons of a job show when the pointer is on it. Everything it does,
// it asks of corequeue.
import AppKit
import SwiftUI

// One thing a person can do with a job: corequeue's word for it, and the button's.
struct Action: Identifiable {
    var id: String, title: String, help: String
    static let next = Action(id: "next", title: "Start Next", help: "It goes to the top, and nothing starts before it. Running jobs go on.")
    static let back = Action(id: "back", title: "Put Back", help: "It gets the place in line it had.")
    static let hold = Action(id: "hold", title: "Hold", help: "It keeps its place, but the others go first until you press Resume.")
    static let resume = Action(id: "resume", title: "Resume", help: "It gets its place in line back.")
    static let leave = Action(id: "stop", title: "Stop", help: "It leaves the line without starting. The thread is told that you stopped it.")
    static let stop = Action(id: "stop", title: "Stop", help: "It ends now, and its work is lost. It asks first.")
    static let allow = Action(id: "allow", title: "Allow Again", help: "The thread may start it again. It doesn't start by itself.")
}

func actions(_ job: Job) -> [Action] {
    switch job.state {
    case .running: job.can == "stop" ? [.stop] : []
    case .waiting: job.held ? [.resume, .leave] : job.can == "all" ? [job.moved ? .back : .next, .hold, .leave] : job.ticket != nil ? [job.moved ? .back : .next] : []
    case .stopped: [.allow]
    case .finished: []
    }
}

final class Jobs: ObservableObject {
    @Published private(set) var rows: [Row] = []
    @Published var hovered: String?
    @Published var asking: String? // the running job it asks about: really stop it?
    @Published var dragged: String?
    @Published var distance = 0.0
    @Published private(set) var failed = false
    private(set) var asked = 0 // still being done
    private let work = DispatchQueue(label: "asks")
    var changed: () -> Void = {}

    // Not while a job is dragged or just moved: the list would jump back.
    func read() {
        guard dragged == nil, asked == 0 else { return }
        rows = currentRows()
        if let asking, !rows.contains(where: { $0.job?.key == asking }) { self.asking = nil }
    }

    // The jobs that have an order: waiting, and not on hold.
    var line: [Job] { rows.compactMap(\.job).filter { $0.state == .waiting && !$0.held } }

    func act(_ action: Action, _ job: Job) {
        if action.id == "stop", job.state == .running, asking != job.key { asking = job.key; return }
        asking = nil
        ask([action.id, job.name])
    }

    // Moves a job in the line by some places, down or, below 0, up.
    func move(_ job: Job, by places: Int) {
        var line = line
        guard job.can == "all", let from = line.firstIndex(where: { $0.key == job.key }) else { return }
        let to = min(max(from + places, 0), line.count - 1)
        guard to != from else { return }
        line.insert(line.remove(at: from), at: to)
        // Shown at once; the queue follows within a second or two.
        var next = line.makeIterator()
        rows = rows.map { row in
            guard case .line(_, let old, _, let color) = row, old.state == .waiting, !old.held, let job = next.next() else { return row }
            let place = (line.firstIndex { $0.key == job.key } ?? 0) + 1
            return .line("\(place).circle", job, job.key == old.key ? row.detail : self.detail(job), color)
        }
        ask(to + 1 < line.count ? ["before", job.name, line[to + 1].name] : ["last", job.name])
    }
    private func detail(_ job: Job) -> String { rows.first { $0.job?.key == job.key }?.detail ?? "" }

    private func ask(_ words: [String]) {
        asked += 1
        failed = false
        work.async {
            let done = devQueue(words) != nil
            // Also while something else holds the main queue, such as a menu.
            RunLoop.main.perform(inModes: [.common]) {
                self.asked -= 1
                self.failed = !done
                self.changed()
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }
    func opened() { failed = false; asking = nil; hovered = nil; dragged = nil }
}

let rowHeight = 40.0
extension Row {
    var job: Job? { if case .line(_, let job, _, _) = self { job } else { nil } }
    var detail: String { if case .line(_, _, let detail, _) = self { detail } else { "" } }
    var height: Double {
        switch self {
        case .title: 24
        case .line: rowHeight
        case .empty: 22
        case .gap: 11
        }
    }
}

struct JobRow: View {
    @ObservedObject var model: Jobs
    var symbol: String, job: Job, detail: String, color: NSColor

    private var movable: Bool { job.state == .waiting && !job.held && job.can == "all" && model.line.count > 1 }

    var body: some View {
        let asking = model.asking == job.key, hovered = model.hovered == job.key && model.dragged == nil, isDragged = model.dragged == job.key
        let buttons = actions(job)
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").font(.system(size: 10)).foregroundStyle(.tertiary)
                .opacity(movable && (hovered || isDragged) ? 1 : 0).frame(width: 12).accessibilityHidden(true)
            Image(systemName: symbol).font(.system(size: 15))
                .symbolRenderingMode(symbol.hasSuffix(".circle.fill") ? .palette : .monochrome)
                .foregroundStyle(symbol.hasSuffix(".circle.fill") ? .white : Color(nsColor: color), Color(nsColor: color))
                .frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title(job)).font(.system(size: 13)).lineLimit(1)
                if asking {
                    Text("Stop it? \(span(Date().timeIntervalSince(job.start))) of work is lost, and the thread is told that you stopped it.")
                        .font(.system(size: 11)).lineLimit(1)
                } else {
                    let symbol = Text(Image(systemName: kind(job).symbol)).font(.system(size: 10, weight: .medium))
                    let does = Text(doing(job)).font(.system(size: 11, weight: .semibold))
                    let rest = Text(", \(detail)").foregroundStyle(.secondary)
                    Text("\(symbol) \(does)\(rest)").font(.system(size: 11)).monospacedDigit().lineLimit(1)
                }
            }
            .opacity(job.held ? 0.6 : 1)
            Spacer(minLength: 8)
            if asking {
                Button("Keep Running") { model.asking = nil }
                Button("Stop") { model.act(.stop, job) }.tint(.red).buttonStyle(.borderedProminent)
            } else if hovered || job.held || job.state == .stopped {
                // What brings a job back stays in sight; the rest shows at the pointer.
                ForEach(hovered ? buttons : Array(buttons.prefix(1))) { action in
                    Button(action.title) { model.act(action, job) }.help(action.help)
                }
            }
        }
        .buttonStyle(.bordered).controlSize(.small)
        .padding(.horizontal, 8)
        .frame(height: rowHeight)
        .background(RoundedRectangle(cornerRadius: 7).fill(isDragged ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(hovered || asking ? 0.07 : 0))
            .shadow(color: .black.opacity(isDragged ? 0.3 : 0), radius: 6, y: 2))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { model.hovered = job.key } else if model.hovered == job.key { model.hovered = nil }
        }
        .offset(y: shift)
        .zIndex(isDragged ? 1 : 0)
        .animation(isDragged ? nil : .easeOut(duration: 0.12), value: shift)
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global).onChanged { drag in
            model.dragged = job.key
            model.distance = drag.translation.height
        }.onEnded { _ in
            let places = self.places
            model.dragged = nil
            model.distance = 0
            model.move(job, by: places)
        }, including: movable ? .all : .subviews)
        .help(details(job))
        .contextMenu {
            ForEach(buttons) { action in Button(action.title) { model.act(action, job) } }
            if movable {
                Divider()
                Button("Move Up") { model.move(job, by: -1) }
                Button("Move Down") { model.move(job, by: 1) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title(job)), \(doing(job)), \(detail)")
        .accessibilityActions {
            ForEach(buttons) { action in Button(action.title) { model.act(action, job) } }
            if movable {
                Button("Move Up") { model.move(job, by: -1) }
                Button("Move Down") { model.move(job, by: 1) }
            }
        }
    }

    // How many places the dragged job has gone.
    private var places: Int {
        let line = model.line
        guard let from = line.firstIndex(where: { $0.key == model.dragged }) else { return 0 }
        return min(max(from + Int((model.distance / rowHeight).rounded()), 0), line.count - 1) - from
    }
    // The dragged row follows the pointer, within the line; those it passes make room.
    private var shift: Double {
        let line = model.line
        guard let from = line.firstIndex(where: { $0.key == model.dragged }), let mine = line.firstIndex(where: { $0.key == job.key }) else { return 0 }
        if mine == from { return min(max(model.distance, -Double(from) * rowHeight), Double(line.count - 1 - from) * rowHeight) }
        let to = from + places
        return mine > from && mine <= to ? -rowHeight : mine < from && mine >= to ? rowHeight : 0
    }
}

struct JobsView: View {
    @ObservedObject var model: Jobs
    @ObservedObject var settings: Settings
    var tallest: Double
    var showSettings: () -> Void

    var body: some View {
        let tall = model.rows.reduce(12) { $0 + $1.height }
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.rows.enumerated()), id: \.element.id) { _, row in
                        switch row {
                        case .title(let text): Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 10).frame(height: row.height).accessibilityAddTraits(.isHeader)
                        case .empty(let text): Text(text).font(.system(size: 13)).foregroundStyle(.secondary).padding(.horizontal, 28).frame(height: row.height)
                        case .gap: Divider().padding(.horizontal, 10).frame(height: row.height)
                        case .line(let symbol, let job, let detail, let color): JobRow(model: model, symbol: symbol, job: job, detail: detail, color: color)
                                .zIndex(model.dragged == job.key ? 1 : 0)
                        }
                    }
                }
                .padding(6)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(tall, tallest))
            Divider()
            HStack(spacing: 10) {
                Text(model.failed ? "That didn't work. The job may have just started or ended." : load())
                    .font(.system(size: 11)).foregroundStyle(model.failed ? .primary : .secondary)
                Spacer()
                Menu("Cores for All Jobs: \(settings.number("budget") > 0 ? text(settings.number("budget")) : "not counted")") {
                    ForEach(Array(stride(from: Int(settings.computer), through: 1, by: -1)), id: \.self) { n in
                        Toggle(coresLabel(Double(n)), isOn: Binding(get: { settings.number("budget") == Double(n) }, set: { _ in settings.set("budget", String(n)) }))
                    }
                }
                .fixedSize()
                Button("Settings…", action: showSettings).keyboardShortcut(",")
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
            .controlSize(.small)
            .padding(.horizontal, 14).padding(.vertical, 9)
        }
        .frame(width: 660)
    }
}
