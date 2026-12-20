import AppKit
import SQLite3
import SwiftUI

// MARK: - Locations

let home = FileManager.default.homeDirectoryForCurrentUser.path
let IP = home + "/Library/IntelligencePlatform"
let ART = IP + "/Artifacts"
let BIOME = home + "/Library/Biome"
let STREAMS = BIOME + "/streams/restricted"

let GRAPH = IP + "/graph.db"
let ONTOLOGY = IP + "/ontology.db"
let TAGGING = ART + "/entityTagging/entityTagging.db"
let SIRI = ART + "/siri/remembers/view.db"
let INTERNAL = ART + "/internal/views.db"
let SYNC = BIOME + "/sync/sync.db"

/// Apple stores dates as seconds since 2001-01-01.
func date(_ col: String) -> String { "datetime(\(col)+978307200,'unixepoch','localtime')" }
/// Display name of a graph entity, from its PS33 (name) fact.
func name(_ col: String, _ db: String = "") -> String {
    "(select object from \(db)stable_graph n where n.subject=\(col) and n.predicate='PS33' limit 1)"
}

// MARK: - SQLite (read-only)

struct Row: Identifiable { let id: Int; let cells: [String] }
struct Result { var columns: [String] = []; var rows: [Row] = []; var error: String? }

func query(_ path: String, _ sql: String, attach: [String: String] = [:], limit: Int = 5000) -> Result {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2("file:\(path)?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
        return Result(error: "Can't open \(path): \(String(cString: sqlite3_errmsg(db))).\nGrant Full Disk Access to this app (or to the terminal you launched it from).")
    }
    for (alias, p) in attach { sqlite3_exec(db, "ATTACH 'file:\(p)?mode=ro' AS \(alias)", nil, nil, nil) }
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
        return Result(error: String(cString: sqlite3_errmsg(db)))
    }
    var r = Result()
    let n = sqlite3_column_count(stmt)
    r.columns = (0..<n).map { String(cString: sqlite3_column_name(stmt, $0)) }
    while r.rows.count < limit, sqlite3_step(stmt) == SQLITE_ROW {
        let cells = (0..<n).map { i -> String in
            switch sqlite3_column_type(stmt, i) {
            case SQLITE_NULL: return ""
            case SQLITE_BLOB: return "<\(sqlite3_column_bytes(stmt, i)) bytes>"
            default: return String(cString: sqlite3_column_text(stmt, i))
            }
        }
        r.rows.append(Row(id: r.rows.count, cells: cells))
    }
    return r
}

/// Turn any list of string tuples into a Result, for the non-SQL views.
func table(_ columns: [String], _ rows: [[String]]) -> Result {
    Result(columns: columns, rows: rows.enumerated().map { Row(id: $0.offset, cells: $0.element) })
}

// MARK: - Reports

struct Report: Identifiable, Hashable {
    let section: String
    let title: String
    let note: String
    let run: @Sendable () -> Result
    var id: String { section + "/" + title }
    static func == (a: Report, b: Report) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

func sql(_ section: String, _ title: String, _ note: String, _ db: String, attach: [String: String] = [:], _ q: String) -> Report {
    Report(section: section, title: title, note: note) { query(db, q, attach: attach) }
}

let reports: [Report] = [
    // Knowledge graph
    sql("Knowledge graph", "Overview", "Row counts of the graph's main tables. expired_* holds facts that were withdrawn but kept.", GRAPH, """
        select 'stable_graph (facts)' as "table", count(*) as rows from stable_graph
        union all select 'event_graph (events)', count(*) from event_graph
        union all select 'expired_stable_graph', count(*) from expired_stable_graph
        union all select 'expired_event_graph', count(*) from expired_event_graph
        union all select 'entity', count(*) from entity
        """),
    sql("Knowledge graph", "Entities by class", "What kinds of things the graph holds, and how many of each.", GRAPH, attach: ["o": ONTOLOGY], """
        select coalesce(c.label, s.object) as class, s.object as id, count(distinct s.subject) as entities
        from stable_graph s left join o.class c on c.id = s.object
        where s.predicate = 'PS1' group by s.object order by entities desc
        """),
    sql("Knowledge graph", "Predicates", "Every kind of fact stored, with counts.", GRAPH, attach: ["o": ONTOLOGY], """
        select s.predicate as id, p.label, count(*) as facts, round(avg(s.confidence), 3) as avg_confidence
        from stable_graph s left join o.predicate p on p.id = s.predicate group by s.predicate order by facts desc
        """),
    sql("Knowledge graph", "You", "Every fact attached to the entity flagged as the device owner.", GRAPH, attach: ["o": ONTOLOGY], """
        select coalesce(p.label, s.predicate) as fact, s.relationshipPredicate as via, s.object as value, s.confidence
        from stable_graph s left join o.predicate p on p.id = s.predicate
        where s.subject = (select subject from stable_graph where predicate = 'nm_isCurrentUser' and object = 'true' limit 1)
        order by fact
        """),
    sql("Knowledge graph", "People", "Every person entity, with how many facts the graph holds on them.", GRAPH, """
        select s.subject as id, \(name("s.subject")) as name, count(*) as facts
        from stable_graph s where s.subject in (select subject from stable_graph where predicate = 'PS1' and object = 'SB104')
        group by s.subject order by facts desc
        """),
    sql("Knowledge graph", "Family Sharing", "Members of your Family Sharing group: type and age.", GRAPH, """
        select s.subject as id, \(name("s.subject")) as name,
          max(case when predicate = 'nm_familyMemberType' then object end) as member_type,
          max(case when predicate = 'nm_age' then object end) as age,
          max(case when predicate = 'nm_isCurrentUser' then 'yes' end) as is_you
        from stable_graph s where subject in (select subject from stable_graph where predicate = 'nm_familyMemberType')
        group by s.subject
        """),
    sql("Knowledge graph", "Relationships (has association)", "PS598 edges: who the graph says is related to whom, and how.", GRAPH, """
        select s.subject as id, \(name("s.subject")) as person, s.relationshipId as rel, s.relationshipPredicate as via, s.object as value, s.confidence
        from stable_graph s where s.predicate = 'PS598' order by s.subject, s.relationshipId
        """),
    sql("Knowledge graph", "Birthdays", "Given and imputed (inferred) dates of birth.", GRAPH, """
        select s.subject as id, \(name("s.subject")) as name, s.predicate as kind, s.object as value, s.confidence
        from stable_graph s where s.predicate in ('PS37', 'nm_imputedBirthday', 'nm_inferredBirthday', 'nm_imputedInferredBirthday')
        order by name
        """),
    sql("Knowledge graph", "Employers", "Organisations linked to people as employer.", GRAPH, """
        select s.subject as id, \(name("s.subject")) as person, \(name("cast(substr(s.object, 4) as integer)")) as employer, s.confidence
        from stable_graph s where s.predicate = 'PS500' and s.relationshipPredicate = 'PS45' order by employer
        """),
    sql("Knowledge graph", "Calendar & events", "Named events in the event graph.", GRAPH, """
        select e.subject as id, e.object as name,
          (select group_concat(object, ', ') from event_graph d where d.subject = e.subject and d.predicate = 'nm_hasDate') as dates
        from event_graph e where e.predicate = 'PS33'
        """),
    sql("Knowledge graph", "Withdrawn facts", "Facts removed from the live graph but still stored, with their confidence.", GRAPH, attach: ["o": ONTOLOGY], """
        select \(date("s.timestamp")) as at, s.subject, coalesce(p.label, s.predicate) as fact, s.object as value, s.confidence
        from expired_stable_graph s left join o.predicate p on p.id = s.predicate order by s.timestamp desc
        """),

    // Inferences
    sql("Inferences", "Relationship scores", "Classifier scores per person (entityTagging). 0.125/0.25 are the usual defaults.", TAGGING, attach: ["g": GRAPH], """
        select \(name("t.mdid", "g.")) as name, mother, father, parent, sibling, partner, child, friend, coworker, family, familyAndFriends
        from entity_tagging t
        order by max(mother, father, sister, brother, partner, child, son, daughter, friend, coworker) desc, familyAndFriends desc
        """),
    sql("Inferences", "Photo face ages", "Ages Photos estimated for faces it matched to people.", INTERNAL, attach: ["g": GRAPH], """
        select \(name("cast(substr(entityIdentifier, 4) as integer)", "g.")) as name, entityIdentifier, \(date("interactionDate")) as seen, observedAge
        from photosObservedAges order by interactionDate desc
        """),
    sql("Inferences", "Languages", "Language profile inferred from keyboards, settings and Messages.", ART + "/internal/inferred_triples.db", """
        select subject, predicate, object from languages
        """),
    sql("Inferences", "Important people", "Long-term relevance ranking of people.", ART + "/entityRelevance/entityRelevanceInferences.db", """
        select * from person_entity_longterm
        """),

    // Communication
    sql("Communication", "By app", "Every call and message Siri logged, by app. Metadata only.", SIRI, """
        select domain, bundleId as app, count(*) as interactions,
          sum(direction = 1) as outgoing, sum(direction = 2) as incoming, round(sum(durationSeconds) / 3600.0, 1) as call_hours
        from interactions group by domain, bundleId order by interactions desc
        """),
    sql("Communication", "By person", "Who you talk to most, across all apps and devices.", SIRI, """
        select json_extract(e.fields, '$.name') as person, count(distinct i.rowid) as interactions,
          sum(i.direction = 1) as outgoing, sum(i.direction = 2) as incoming,
          round(sum(i.durationSeconds) / 60.0) as call_minutes, \(date("max(i.startDate)")) as last
        from interactionEntities ie join entities e on e.rowid = ie.entityRowid join interactions i on i.rowid = ie.interactionRowid
        where e.type = 'Person' group by person order by interactions desc
        """),
    sql("Communication", "By hour of day", "When you communicate. The quiet hours read as sleep.", SIRI, """
        select strftime('%H', startDate + 978307200, 'unixepoch', 'localtime') as hour, count(*) as interactions
        from interactions group by hour order by hour
        """),
    sql("Communication", "Recent", "Latest logged interactions, with which device they came from.", SIRI, """
        select \(date("i.startDate")) as at, i.domain, i.bundleId as app,
          case i.direction when 1 then 'out' when 2 then 'in' else i.direction end as dir, i.durationSeconds as secs,
          (select group_concat(json_extract(e.fields, '$.name'), ', ') from interactionEntities ie join entities e on e.rowid = ie.entityRowid
             where ie.interactionRowid = i.rowid and e.type = 'Person') as people,
          i.remoteDeviceId as device
        from interactions i order by i.startDate desc
        """),

    // Device & places
    sql("Device & places", "Wi-Fi log", "Networks joined and left, with times.", INTERNAL, """
        select \(date("timestamp")) as at, behaviorIdentifier as event from wifiContextEvents order by timestamp desc
        """),
    sql("Device & places", "Interaction mechanisms", "How you reach each person (call, message, app).", INTERNAL, """
        select * from bidirectionalPersonInteractionMechanisms
        """),

    // Sync
    sql("Sync", "Devices", "Your devices that Biome syncs with.", SYNC, """
        select case me when 1 then 'this Mac' else '' end as me, name, model as build, platform, \(date("last_sync_date")) as last_sync
        from DevicePeer
        """),
    sql("Sync", "Synced streams", "Biome streams that sync between devices, with record counts.", SYNC, """
        select stream, count(*) as records from CKAtom group by stream order by records desc
        """),
    sql("Sync", "CloudKit zones", "Streams that sync through iCloud.", SYNC, "select * from CKZone"),
    sql("Sync", "Sessions", "Recent sync sessions. transport differs for peer-to-peer vs iCloud.", SYNC, """
        select \(date("start_timestamp")) as at, transport, reason, round(end_timestamp - start_timestamp, 2) as secs
        from SyncSessionLog order by start_timestamp desc
        """),

    // Biome
    Report(section: "Biome", title: "Streams", note: "Raw event streams in ~/Library/Biome, largest first. Pick one under 'Stream text' to see readable strings.") {
        table(["stream", "MB", "files"], biomeStreams().map { [$0.name, String(format: "%.1f", Double($0.bytes) / 1_048_576), "\($0.files.count)"] })
    },
]

// MARK: - Biome helpers

struct Stream { let name: String; let bytes: Int; let files: [URL] }

func biomeStreams() -> [Stream] {
    let fm = FileManager.default
    let names = (try? fm.contentsOfDirectory(atPath: STREAMS)) ?? []
    return names.map { n in
        let urls = (fm.enumerator(at: URL(fileURLWithPath: STREAMS + "/" + n), includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])?
            .compactMap { $0 as? URL } ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        let bytes = urls.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return Stream(name: n, bytes: bytes, files: urls)
    }.sorted { $0.bytes > $1.bytes }
}

/// Like `strings -n 12`: printable UTF-8 runs in a stream's segment files.
func streamText(_ name: String, minLength: Int = 12) -> Result {
    guard let s = biomeStreams().first(where: { $0.name == name }) else { return Result(error: "No stream \(name)") }
    var out: [[String]] = []
    for url in s.files {
        guard let data = try? Data(contentsOf: url) else { continue }
        var run: [UInt8] = []
        func flush() {
            if run.count >= minLength, let str = String(bytes: run, encoding: .utf8) { out.append([url.lastPathComponent, str]) }
            run.removeAll(keepingCapacity: true)
        }
        for b in data { if b >= 0x20 || b == 0x09 { run.append(b) } else { flush() } }
        flush()
    }
    return table(["file", "text"], out)
}

// MARK: - Browse

func databases() -> [String] {
    var out: [String] = []
    for root in [IP, BIOME] {
        let e = FileManager.default.enumerator(atPath: root)
        while let p = e?.nextObject() as? String {
            if p.hasSuffix(".db"), !p.contains("fullRebuild") { out.append(root + "/" + p) }
        }
    }
    return out.sorted()
}

// MARK: - UI

enum Selection: Hashable { case graph, report(Report), browse, streamText }

struct ResultView: View {
    let title: String
    let note: String
    let load: @Sendable () -> Result
    @State private var result: Result?
    @State private var filter = ""

    var rows: [Row] {
        guard let r = result, !filter.isEmpty else { return result?.rows ?? [] }
        return r.rows.filter { $0.cells.contains { $0.localizedCaseInsensitiveContains(filter) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2.bold())
            Text(note).foregroundStyle(.secondary)
            if let r = result {
                if let err = r.error {
                    Text(err).foregroundStyle(.red).textSelection(.enabled)
                } else {
                    Text("\(rows.count) of \(r.rows.count) rows").font(.caption).foregroundStyle(.secondary)
                    Table(rows) {
                        TableColumnForEach(r.columns.indices, id: \.self) { i in
                            TableColumn(r.columns[i]) { row in Text(row.cells[i]).textSelection(.enabled).help(row.cells[i]) }
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
        .padding()
        .searchable(text: $filter, prompt: "Filter rows")
        .task(id: title) {
            result = nil
            result = await Task.detached { load() }.value
        }
    }
}

struct BrowseView: View {
    @State private var dbs: [String] = []
    @State private var db = ""
    @State private var tables: [String] = []
    @State private var tableName = ""

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Picker("Database", selection: $db) {
                    ForEach(dbs, id: \.self) { Text($0.replacingOccurrences(of: home + "/Library/", with: "")).tag($0) }
                }
                Picker("Table", selection: $tableName) {
                    ForEach(tables, id: \.self) { Text($0).tag($0) }
                }
            }
            .padding([.horizontal, .top])
            if !tableName.isEmpty {
                let (d, t) = (db, tableName)
                ResultView(title: t, note: d, load: { query(d, "select * from \"\(t)\"") })
            }
        }
        .task { dbs = databases(); db = dbs.first ?? "" }
        .onChange(of: db) {
            tables = query(db, "select name from sqlite_master where type in ('table','view') order by name").rows.map { $0.cells[0] }
            tableName = tables.first ?? ""
        }
    }
}

struct StreamTextView: View {
    @State private var streams: [String] = []
    @State private var stream = ""

    var body: some View {
        VStack(alignment: .leading) {
            Picker("Stream", selection: $stream) { ForEach(streams, id: \.self) { Text($0).tag($0) } }
                .padding([.horizontal, .top])
            if !stream.isEmpty {
                let s = stream
                ResultView(title: s, note: "Readable text found in this stream's raw files (12+ printable characters).", load: { streamText(s) })
            }
        }
        .task { streams = biomeStreams().map(\.name); stream = streams.first ?? "" }
    }
}

// MARK: - Full Disk Access onboarding

/// MACKNOWS_FORCE_ONBOARDING=1 shows the setup screen even with access, for testing it.
func hasFullDiskAccess() -> Bool {
    ProcessInfo.processInfo.environment["MACKNOWS_FORCE_ONBOARDING"] == nil && query(GRAPH, "select 1", limit: 1).error == nil
}

let fdaSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
let runningAsApp = Bundle.main.bundlePath.hasSuffix(".app")

@MainActor func relaunch() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-n", Bundle.main.bundlePath]
    try? p.run()
    NSApp.terminate(nil)
}

/// Frame (in Cocoa screen coordinates) of the frontmost System Settings window, if one is on screen.
func settingsWindowFrame() -> NSRect? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
          let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
    for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
        guard let pid = w[kCGWindowOwnerPID as String] as? pid_t,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.systempreferences",
              let bounds = w[kCGWindowBounds as String], let r = CGRect(dictionaryRepresentation: bounds as! CFDictionary),
              r.height > 200 else { continue }
        return NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
    return nil
}

/// Floating "drag me" panel pinned under the System Settings window.
@MainActor final class SettingsHelper {
    static let shared = SettingsHelper()
    private var panel: NSPanel?
    private var timer: Timer?
    private var waited = 0

    func start() {
        NSWorkspace.shared.open(fdaSettingsURL)
        guard runningAsApp else { return }
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in MainActor.assumeIsolated { SettingsHelper.shared.tick() } }
    }

    func stop() {
        timer?.invalidate(); timer = nil; waited = 0
        panel?.close(); panel = nil
    }

    private func tick() {
        guard let frame = settingsWindowFrame() else {
            // Settings closed after we showed up, or never appeared: give up.
            waited += 1
            if panel != nil || waited > 60 { stop() }
            return
        }
        let p = panel ?? makePanel()
        panel = p
        let size = p.frame.size
        var origin = NSPoint(x: frame.midX - size.width / 2, y: frame.minY - size.height - 10)
        // No room below the window: sit inside its bottom edge instead.
        if let visible = NSScreen.screens.first(where: { $0.frame.intersects(frame) })?.visibleFrame, origin.y < visible.minY {
            origin.y = frame.minY + 16
        }
        p.setFrameOrigin(origin)
        p.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let host = NSHostingView(rootView: DragHelperView())
        host.frame.size = host.fittingSize
        let p = NSPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = host
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return p
    }
}

struct DragHelperView: View {
    var body: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                .resizable().frame(width: 64, height: 64)
                .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
                .help("Drag me into the Full Disk Access list")
            VStack(alignment: .leading, spacing: 4) {
                Label("Drag MacKnows into the list above", systemImage: "arrow.up").font(.headline)
                Text("Remove any old MacKnows entry with **–** first.\nThen switch it on and choose **Quit & Reopen**.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Button { SettingsHelper.shared.stop() } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(.secondary).frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(16)
        .fixedSize()
        .background(RoundedRectangle(cornerRadius: 16).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [6])))
    }
}

struct AccessOverlay: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            VStack(spacing: 16) {
                Text("MacKnows needs Full Disk Access").font(.title.bold())
                Text(runningAsApp
                     ? "Apple keeps the knowledge graph in a protected folder. MacKnows only reads it, and nothing leaves your Mac.\n\nClick below: System Settings opens with MacKnows ready to drag into the list."
                     : "You're running MacKnows from a terminal: give **that terminal app** Full Disk Access, then run it again.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
                HStack {
                    Button("Open System Settings") { SettingsHelper.shared.start() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    if runningAsApp { Button("Relaunch", action: relaunch) }
                }
                Text("This screen closes by itself once access is granted.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(32)
            .background(RoundedRectangle(cornerRadius: 20).fill(.background).shadow(radius: 20))
        }
    }
}

struct ContentView: View {
    /// MACKNOWS_START="<screen title>" opens on that screen (used for README screenshots).
    @State private var selection: Selection? = ProcessInfo.processInfo.environment["MACKNOWS_START"]
        .flatMap { t in reports.first { $0.title == t }.map(Selection.report) } ?? .graph
    @State private var hasAccess = hasFullDiskAccess()
    let sections = reports.map(\.section).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }

    var body: some View {
        browser
            .id(hasAccess) // reload every view once access arrives
            .overlay { if !hasAccess { AccessOverlay() } }
            .task {
                while !hasAccess {
                    try? await Task.sleep(for: .seconds(2))
                    hasAccess = hasFullDiskAccess()
                }
                SettingsHelper.shared.stop()
            }
    }

    var browser: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Overview") { Label("Graph", systemImage: "point.3.connected.trianglepath.dotted").tag(Selection.graph) }
                ForEach(sections, id: \.self) { section in
                    Section(section) {
                        ForEach(reports.filter { $0.section == section }) { r in Text(r.title).tag(Selection.report(r)) }
                        if section == "Biome" { Text("Stream text").tag(Selection.streamText) }
                    }
                }
                Section("Raw") { Text("Browse any table").tag(Selection.browse) }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            switch selection {
            case .graph: GraphView()
            case .report(let r): ResultView(title: r.title, note: r.note, load: r.run)
            case .browse: BrowseView()
            case .streamText: StreamTextView()
            case nil: Text("Pick something")
            }
        }
    }
}

@main
struct MacKnowsApp: App {
    init() {
        // `MacKnows --graph-json`: print the graph screen's data and exit.
        if CommandLine.arguments.contains("--graph-json") { print(buildGraphJSON() ?? "null"); exit(0) }
        // `MacKnows --check`: run every report headless, print row counts, exit non-zero on any error.
        if CommandLine.arguments.contains("--check") {
            var failed = false
            for r in reports {
                let res = r.run()
                print("\(res.error == nil ? "ok  " : "FAIL") \(r.id): \(res.error ?? "\(res.rows.count) rows")")
                failed = failed || res.error != nil
            }
            let st = streamText(biomeStreams().first?.name ?? "")
            print("\(st.error == nil ? "ok  " : "FAIL") Biome/Stream text: \(st.error ?? "\(st.rows.count) rows")")
            print("ok   databases: \(databases().count)")
            let graph = buildGraphJSON()
            print("\(graph == nil ? "FAIL" : "ok  ") Graph: \(graph.map { "\($0.count) bytes of JSON" } ?? "could not build")")
            failed = failed || graph == nil
            exit(failed || st.error != nil ? 1 : 0)
        }
        // Lets `swift run` show a normal windowed app.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    var body: some Scene {
        WindowGroup("MacKnows") { ContentView().frame(minWidth: 900, minHeight: 560) }
    }
}
