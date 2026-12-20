import Foundation
import SQLite3
import SwiftUI
import WebKit

// MARK: - A read-only connection kept open for many small queries

final class DB {
    private var db: OpaquePointer?

    init?(_ path: String, attach: [String: String] = [:]) {
        guard sqlite3_open_v2("file:\(path)?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        for (alias, p) in attach { sqlite3_exec(db, "ATTACH 'file:\(p)?mode=ro' AS \(alias)", nil, nil, nil) }
    }

    deinit { sqlite3_close(db) }

    func rows(_ sql: String) -> [[String?]] {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        let n = sqlite3_column_count(stmt)
        var out: [[String?]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append((0..<n).map { sqlite3_column_type(stmt, $0) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(stmt, $0)) })
        }
        return out
    }

    func value(_ sql: String) -> String? { rows(sql).first?.first ?? nil }
}

/// SQL string literal.
private func lit(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
/// A stored number as a JSON number when it is one.
private func num(_ s: String?) -> Any { s.flatMap { Int($0) ?? Double($0) } ?? (s ?? "") }

// MARK: - Graph model

final class GNode {
    let id: String
    var kind: String
    private(set) var label: String
    var size: Double
    var info: [String: Any]
    var subject: String?

    init(_ id: String, _ kind: String, _ label: String, _ size: Double, _ info: [String: Any]) {
        (self.id, self.kind, self.label, self.size, self.info) = (id, kind, label, size, info)
    }

    var json: [String: Any] { ["id": id, "kind": kind, "label": label, "size": size, "info": info] }
    func relabel(_ l: String) { label = l }
}

struct Graph {
    var nodes: [String: GNode] = [:]
    var order: [String] = []
    var links: [[String: Any]] = []

    @discardableResult
    mutating func node(_ id: String, _ kind: String, _ label: String, _ size: Double, _ info: [String: Any] = [:]) -> GNode {
        if let n = nodes[id] { return n }
        let n = GNode(id, kind, label, size, info)
        nodes[id] = n
        order.append(id)
        return n
    }

    mutating func link(_ a: String, _ b: String, _ w: Double = 1, _ kind: String = "") {
        links.append(["source": a, "target": b, "w": w, "kind": kind])
    }
}

// MARK: - Build the graph from the local stores

/// Everything the graph screen shows, as the JSON its page expects. Nil without Full Disk Access.
func buildGraphJSON(topContacts: Int = 90) -> String? {
    guard let g = DB(GRAPH, attach: ["o": ONTOLOGY]), let me = g.value("select subject from stable_graph where predicate='nm_isCurrentUser' and object='true'")
    else { return nil }
    let s = DB(SIRI), t = DB(TAGGING), v = DB(INTERNAL), sy = DB(SYNC)
    let epoch = 978307200

    var plabel: [String: String] = [:]
    for r in g.rows("select id, label from o.predicate") { if let id = r[0], let l = r[1] { plabel[id] = l } }

    func nameOf(_ subject: String) -> String? {
        g.value("select object from stable_graph where subject=\(subject) and predicate='PS33' limit 1")
    }
    func nameOfRef(_ ref: String) -> String? {
        ref.hasPrefix("md:") ? Int64(ref.dropFirst(3)).flatMap { nameOf(String($0)) } : ref
    }
    func facts(_ subject: String?) -> [[Any]] {
        guard let subject else { return [] }
        return g.rows("""
            select predicate, object, confidence from stable_graph where subject=\(subject) and predicate not in
            ('nm_entityAliasRelationship','PS72','PS102','nm_hasVisualIdentifier','PS520') limit 60
            """).compactMap { r in
            guard let p = r[0], var o = r[1] else { return nil }
            if o.hasPrefix("md:") { o = nameOfRef(o) ?? o }
            if o.count > 80 || o.hasPrefix("CS") || o.hasPrefix("SB") { return nil }
            return [plabel[p] ?? p, o, ((Double(r[2] ?? "") ?? 0) * 100).rounded() / 100]
        }
    }

    var personSubject: [String: String] = [:]
    for r in g.rows("""
        select subject, object from stable_graph where predicate='PS33' and subject in
        (select subject from stable_graph where predicate='PS1' and object='SB104')
        """) {
        if let subj = r[0], let n = r[1], personSubject[n] == nil { personSubject[n] = subj }
    }

    var G = Graph()

    // You
    G.node("me", "you", "You", 20, ["facts": facts(me)])

    // Messaging apps and the people you talk to on them
    for r in s?.rows("select bundleId, count(*) from interactions group by bundleId having count(*) > 50") ?? [] {
        guard let app = r[0], let n = Double(r[1] ?? "") else { continue }
        let short = (app.split(separator: ".").last.map(String.init) ?? app)
            .replacingOccurrences(of: "MobileSMS", with: "Messages").replacingOccurrences(of: "InCallService", with: "Phone")
            .replacingOccurrences(of: "picaboo", with: "Snapchat").replacingOccurrences(of: "hammerandchisel", with: "Discord")
        G.node("app:\(app)", "app", short, 6 + pow(n, 0.3), ["interactions": Int(n), "bundle": app])
        G.link("me", "app:\(app)", 2, "uses")
    }

    for r in s?.rows("""
        select json_extract(e.fields,'$.name') p, count(distinct i.rowid) n, sum(i.direction=1), sum(i.direction=2),
               round(sum(i.durationSeconds)/60.0), datetime(max(i.startDate)+\(epoch),'unixepoch','localtime')
        from interactionEntities ie join entities e on e.rowid=ie.entityRowid join interactions i on i.rowid=ie.interactionRowid
        where e.type='Person' and p is not null and p != '' group by p order by n desc limit \(topContacts)
        """) ?? [] {
        guard let p = r[0], let n = Double(r[1] ?? "") else { continue }
        let topApp = s?.value("""
            select i.bundleId from interactionEntities ie join entities e on e.rowid=ie.entityRowid
            join interactions i on i.rowid=ie.interactionRowid where e.type='Person' and json_extract(e.fields,'$.name')=\(lit(p))
            group by i.bundleId order by count(*) desc limit 1
            """) ?? ""
        let subj = personSubject[p]
        let node = G.node("p:\(p)", "contact", p, 3 + pow(n, 0.33), [
            "interactions": Int(n), "outgoing": num(r[2]), "incoming": num(r[3]), "call_minutes": num(r[4]),
            "last_contact": r[5] ?? "", "top_app": topApp, "facts": facts(subj),
        ])
        node.subject = subj
        if G.nodes["app:\(topApp)"] != nil { G.link("p:\(p)", "app:\(topApp)", 1 + pow(n, 0.3) / 3, "talks on") }
    }

    // Family: classifier scores (specific relations from 0.45, rolled-up ones only when near-certain)
    let cols = ["mother", "father", "sister", "brother", "partner", "son", "daughter", "child", "parent", "sibling"]
    for r in t?.rows("select mdid, \(cols.joined(separator: ", ")) from entity_tagging") ?? [] {
        guard let subj = r[0], subj != me else { continue }
        var best: (String, Double)?
        for (i, c) in cols.enumerated() {
            let v = Double(r[i + 1] ?? "") ?? 0
            let floor = ["parent", "sibling", "child"].contains(c) ? 0.9 : 0.45
            if v >= floor, v > (best?.1 ?? 0) { best = (c, v) }
        }
        guard let (rel, score) = best else { continue }
        let nm = nameOf(subj) ?? "#\(subj)"
        let n = G.node("p:\(nm)", "family", nm, 12, ["facts": facts(subj)])
        n.kind = "family"
        n.info["scored_as"] = String(format: "%@ (%.2f)", rel, score)
        n.subject = subj
        G.link("me", "p:\(nm)", 3, rel)
    }

    // Family Sharing members
    for r in g.rows("""
        select subject, max(case when predicate='nm_familyMemberType' then object end),
               max(case when predicate='nm_age' then object end) from stable_graph
        where subject in (select subject from stable_graph where predicate='nm_familyMemberType') group by subject
        """) {
        guard let subj = r[0] else { continue }
        let age = r[2] ?? "?"
        if subj == me { G.nodes["me"]?.info["age"] = age; continue }
        let nm = nameOf(subj) ?? "Family member, \(age)"
        let n = G.node("p:\(nm)", "family", nm, 12, ["facts": facts(subj)])
        n.kind = "family"
        n.info["family_sharing"] = "\(r[1] ?? ""), age \(age)"
        n.subject = subj
        G.link("me", "p:\(nm)", 3, "Family Sharing")
    }

    // Employers of everyone on the graph
    for id in G.order {
        guard let subj = G.nodes[id]?.subject else { continue }
        for r in g.rows("select object from stable_graph where subject=\(subj) and predicate='PS500' and relationshipPredicate='PS45'") {
            guard let o = r[0], let org = nameOfRef(o) else { continue }
            G.node("org:\(org)", "organization", org, 7)
            G.link(id, "org:\(org)", 1, "works at")
        }
    }
    for n in G.nodes.values where n.kind == "organization" {
        n.size = 5 + 2 * Double(G.links.filter { $0["target"] as? String == n.id }.count)
    }

    // Wi-Fi networks
    for r in v?.rows("""
        select substr(behaviorIdentifier, instr(behaviorIdentifier,':')+1) net, sum(behaviorIdentifier like 'Connect:%'),
               datetime(max(timestamp)+\(epoch),'unixepoch','localtime') from wifiContextEvents group by net
        """) ?? [] {
        guard let net = r[0] else { continue }
        let n = Double(r[1] ?? "") ?? 0
        G.node("wifi:\(net)", "wifi", net, 4 + pow(n, 0.5), ["connections": Int(n), "last_seen": r[2] ?? ""])
        G.link("me", "wifi:\(net)", 0.7, "joined")
    }

    // Devices that sync with this Mac
    let platform = ["1": "iPhone", "2": "Mac", "3": "iPad", "5": "Watch/Vision"]
    for (i, r) in (sy?.rows("select device_identifier, me, model, platform from DevicePeer") ?? []).enumerated() {
        guard let dev = r[0], r[1] != "1" else { continue }
        G.node("dev:\(dev)", "device", "\(platform[r[3] ?? ""] ?? "Device") \(i)", 9, ["build": r[2] ?? "", "platform": num(r[3])])
        G.link("me", "dev:\(dev)", 1.5, "syncs with")
    }

    // Group chats: who shares which group
    for r in s?.rows("""
        with g as (select ie.interactionRowid i, json_extract(e.fields,'$.name') gname from interactionEntities ie
                   join entities e on e.rowid=ie.entityRowid where e.type='MessageGroup'),
             p as (select ie.interactionRowid i, json_extract(e.fields,'$.name') pname from interactionEntities ie
                   join entities e on e.rowid=ie.entityRowid where e.type='Person')
        select gname, count(distinct g.i) n from g join p using(i) where gname is not null and gname != ''
        group by gname having count(distinct pname) >= 3 and n >= 20 order by n desc
        """) ?? [] {
        guard let gname = r[0], let n = Double(r[1] ?? "") else { continue }
        let gid = "grp:\(gname)"
        let gnode = G.node(gid, "group", gname, 5 + pow(n, 0.3), ["messages": Int(n)])
        let members = s?.rows("""
            select json_extract(pe.fields,'$.name') p from interactionEntities gi
            join entities ge on ge.rowid=gi.entityRowid and ge.type='MessageGroup' and json_extract(ge.fields,'$.name')=\(lit(gname))
            join interactionEntities pi on pi.interactionRowid=gi.interactionRowid
            join entities pe on pe.rowid=pi.entityRowid and pe.type='Person'
            where p is not null and p != '' group by p
            """).compactMap { $0[0] } ?? []
        gnode.info["members"] = members.count
        for p in members {
            if G.nodes["p:\(p)"] == nil {
                let subj = personSubject[p]
                G.node("p:\(p)", "contact", p, 3, ["seen_in_groups": "yes", "facts": facts(subj)]).subject = subj
            }
            G.link("p:\(p)", gid, 0.8, "in group")
        }
    }

    // Cities, from contact-card addresses (person -> their place -> its city)
    for r in g.rows("""
        select p.subject, a.object,
          (select r.object from stable_graph r where r.subject=a.subject and r.predicate='PS317'
             and r.relationshipId=a.relationshipId and r.relationshipPredicate='PS455'),
          (select l.object from stable_graph l where l.subject=p.subject and l.predicate='PS225'
             and l.relationshipId=p.relationshipId and l.relationshipPredicate='PS733')
        from stable_graph p
        join stable_graph a on a.subject=cast(substr(p.object,4) as integer) and a.predicate='PS317' and a.relationshipPredicate='PS453'
        where p.predicate='PS225' and p.relationshipPredicate='PS107' and p.object like 'md:%'
        """) {
        guard let subj = r[0], let nm = nameOf(subj) else { continue }
        let city = (r[1] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !city.isEmpty else { continue }
        let pid = "p:\(nm)"
        if G.nodes[pid] == nil { G.node(pid, "contact", nm, 3, ["has_address": "yes", "facts": facts(subj)]).subject = subj }
        G.node("city:\(city)", "place", city + (r[2].map { ", \($0)" } ?? ""), 5)
        G.link(pid, "city:\(city)", 0.8, "lives in")
        if let label = r[3], G.nodes[pid]?.info["address_label"] == nil {
            G.nodes[pid]?.info["address_label"] = label.trimmingCharacters(in: CharacterSet(charactersIn: "_$!<>"))
        }
    }

    // Calendar events, and where they happen
    for r in g.rows("select subject, object from event_graph where predicate='PS33'") {
        guard let subj = r[0], let title = r[1] else { continue }
        let dates = g.rows("select object from event_graph where subject=\(subj) and predicate='nm_hasDate'").compactMap { $0[0] }.sorted()
        let eid = "ev:\(subj)"
        G.node(eid, "event", title, 6, ["dates": dates.prefix(4).joined(separator: ", ")])
        G.link("me", eid, 0.8, "on your calendar")
        for l in g.rows("select object from event_graph where subject=\(subj) and predicate='PS225' and relationshipPredicate='PS107'") {
            guard let loc = l[0], let place = nameOfRef(loc) else { continue }
            G.node("loc:\(place)", "place", place, 6)
            G.link(eid, "loc:\(place)", 1, "at")
        }
    }

    // Music: top artists by plays
    for r in g.rows("""
        select a.object, count(*) n from event_graph e
        join stable_graph a on a.subject=cast(substr(e.object,4) as integer) and a.predicate='nm_artistName'
        where e.predicate='nm_hasSong' group by a.object order by n desc limit 15
        """) {
        guard let artist = r[0], let plays = Double(r[1] ?? "") else { continue }
        G.node("artist:\(artist)", "artist", artist, 4 + pow(plays, 0.45), ["plays": Int(plays)])
        G.link("me", "artist:\(artist)", 0.8, "listens to")
    }

    // Places grow with how much connects to them
    var degree: [String: Int] = [:]
    for l in G.links {
        for k in ["source", "target"] { if let id = l[k] as? String { degree[id, default: 0] += 1 } }
    }
    for n in G.nodes.values where n.kind == "place" {
        let d = degree[n.id] ?? 0
        n.size = 4 + 2.2 * pow(Double(d), 0.7)
        n.info["people_or_events"] = d
    }

    if demoMode { anonymize(G) }

    // Demo mode: ids embed real names (p:<name>, grp:<group>), so swap them for opaque ones too.
    var ids = Dictionary(uniqueKeysWithValues: G.order.map { ($0, $0) })
    if demoMode { for (i, id) in G.order.enumerated() { ids[id] = id == "me" ? "me" : "n\(i)" } }
    let data: [String: Any] = [
        "nodes": G.order.compactMap { id in G.nodes[id].map { var j = $0.json; j["id"] = ids[id]; return j } },
        "links": G.links.map { l in
            var l = l
            for k in ["source", "target"] { if let v = l[k] as? String { l[k] = ids[v] ?? v } }
            return l
        },
        "stats": [
            "people": Int(g.value("select count(distinct subject) from stable_graph where predicate='PS1' and object='SB104'") ?? "") ?? 0,
            "facts": Int(g.value("select count(*) from stable_graph") ?? "") ?? 0,
            "interactions": Int(s?.value("select count(*) from interactions") ?? "") ?? 0,
        ].mapValues { demoMode ? ($0 + 500) / 1000 * 1000 : $0 },   // demo: round to the nearest thousand
    ]
    guard let json = try? JSONSerialization.data(withJSONObject: data) else { return nil }
    return String(decoding: json, as: UTF8.self)
}

// MARK: - Demo mode (for screenshots)

/// MACKNOWS_DEMO=1 keeps the graph's real shape but replaces every name, place, group, employer,
/// network, event and artist with invented ones, and drops stored facts.
let demoMode = ProcessInfo.processInfo.environment["MACKNOWS_DEMO"] != nil

private func anonymize(_ G: Graph) {
    let first = ["Ava", "Ben", "Cleo", "Dev", "Ema", "Finn", "Gia", "Hugo", "Iris", "Jude", "Kai", "Lena", "Milo", "Nora",
                 "Owen", "Pia", "Quinn", "Rosa", "Sam", "Tess", "Uma", "Vic", "Wren", "Xavi", "Yara", "Zed"]
    let last = ["Abbott", "Barlow", "Quill", "Dunn", "Ellery", "Fischer", "Gallo", "Hart", "Ito", "Jensen", "Kowal",
                "Lund", "Moreau", "Novak", "Okafor", "Price"]
    let groups = ["Book Club", "Climbing Crew", "Family", "Roommates", "Soccer Sundays", "Design Team", "Wedding Party",
                  "Neighbors", "College Friends", "Trip Planning", "Band Practice", "Game Night", "Cousins", "Run Club",
                  "Launch Team", "Brunch"]
    let orgs = ["Northwind Labs", "Bluebird Coffee", "Harbor Health", "Atlas Freight", "Juniper Studio", "Fernway Bank",
                "Tidewater School"]
    let cities = ["Portland, OR", "Amarillo, TX", "Denver, CO", "Madison, WI", "Asheville, NC", "Boise, ID", "Savannah, GA", "Tucson, AZ", "Burlington, VT", "Duluth, MN", "Salem, OR", "Bend, OR", "Spokane, WA", "Tacoma, WA", "Reno, NV", "Provo, UT", "Fargo, ND", "Omaha, NE", "Tulsa, OK", "Wichita, KS", "Lubbock, TX", "El Paso, TX", "Santa Fe, NM", "Flagstaff, AZ", "Fresno, CA", "Napa, CA", "Monterey, CA", "Ventura, CA", "Boulder, CO", "Durango, CO", "Missoula, MT", "Billings, MT", "Ann Arbor, MI", "Grand Rapids, MI", "Dayton, OH", "Akron, OH", "Erie, PA", "Albany, NY", "Ithaca, NY", "Hartford, CT", "Providence, RI", "Portland, ME", "Concord, NH", "Richmond, VA", "Norfolk, VA", "Raleigh, NC", "Durham, NC", "Charleston, SC", "Athens, GA", "Macon, GA", "Mobile, AL", "Huntsville, AL", "Knoxville, TN", "Memphis, TN", "Lexington, KY", "Louisville, KY", "Tallahassee, FL", "Gainesville, FL", "Naples, FL", "Baton Rouge, LA", "Little Rock, AR", "Des Moines, IA", "Peoria, IL", "Bloomington, IN", "Lisbon", "Porto", "Kyoto", "Osaka", "Vienna", "Graz", "Melbourne", "Perth", "Toronto", "Halifax", "Dublin", "Cork", "Lyon", "Bordeaux", "Seville", "Valencia", "Bergen", "Gothenburg", "Krakow", "Ljubljana", "Tallinn", "Bruges", "Utrecht", "Basel", "Bologna", "Split"]
    let wifi = ["Home-5G", "Bluebird Guest", "Office-Secure", "Library Free WiFi", "Airport_Free", "Gym-WiFi",
                "Hotel Lobby", "Parents' House", "Cowork Hub", "Train WiFi"]
    let events = ["Dentist", "Team offsite", "Flight to Lisbon", "Birthday dinner", "Quarterly review", "Yoga", "Concert",
                  "Moving day", "Vet appointment", "Wedding", "Book club", "Car service"]
    let apps = ["Messages", "Phone", "FaceTime", "WhatsApp", "Instagram", "Signal", "Telegram", "Discord", "Slack",
                "Snapchat", "Facebook", "Mail", "Skype", "Viber", "LINE", "WeChat"]
    let artists = ["The Paper Kites", "Lumen Drive", "Velvet Arcade", "North Coast", "Midnight Orchard", "Glass Harbor",
                   "Saffron Skies", "Echo Parade", "Low Tide", "Copper Moon", "Neon Valley", "Hollow Pines",
                   "Silver Static", "Wild Ferns", "Quiet Engines"]

    var counters: [String: Int] = [:]
    func pick(_ list: [String], _ key: String) -> String {
        let i = counters[key, default: 0]
        counters[key] = i + 1
        return i < list.count ? list[i] : "\(list[i % list.count]) \(i / list.count + 1)"
    }
    func person() -> String {
        let i = counters["person", default: 0]
        counters["person"] = i + 1
        return "\(first[i % first.count]) \(last[(i / first.count + i) % last.count])"
    }

    for id in G.order {
        guard let n = G.nodes[id] else { continue }
        let label: String
        switch n.kind {
        case "contact", "family": label = person()
        case "group": label = pick(groups, "group")
        case "organization": label = pick(orgs, "org")
        case "place": label = pick(cities, "city")
        case "wifi": label = pick(wifi, "wifi")
        case "event": label = pick(events, "event")
        case "artist": label = pick(artists, "artist")
        case "app": label = pick(apps, "app")
        default: label = n.label   // you, devices (already generic: "iPhone 3")
        }
        n.relabel(label)
        n.info["facts"] = n.kind == "you" ? [["name", "You", 1.0]] : (["contact", "family"].contains(n.kind) ? [["name", label, 1.0]] : nil)
        n.info["last_contact"] = nil
        n.info["last_seen"] = nil
        n.info["build"] = nil
        n.info["bundle"] = nil
        n.info["top_app"] = nil
    }
}

// MARK: - Screen

struct GraphView: View {
    @State private var html: String?
    @State private var failed = false

    var body: some View {
        Group {
            if let html {
                WebView(html: html)
            } else if failed {
                Text("Couldn't read the knowledge graph.").foregroundStyle(.secondary)
            } else {
                ProgressView("Building your graph…")
            }
        }
        .task {
            let json = await Task.detached { buildGraphJSON() }.value
            if let json { html = graphTemplate.replacingOccurrences(of: "/*DATA*/null", with: json) } else { failed = true }
        }
    }
}

struct WebView: NSViewRepresentable {
    let html: String

    func makeNSView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.setValue(false, forKey: "drawsBackground")   // no white flash before the page paints
        web.loadHTMLString(html, baseURL: nil)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {}
}
