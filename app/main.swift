// Scale Log — menu bar app for the Mi Body Composition Scale 2.
// Listens to the scale's Bluetooth broadcasts, logs each weigh-in's raw readings, and shows a
// dashboard (optionally with history imported from a Zepp export).
// Data: ~/Library/Application Support/ScaleLog (override with SCALELOG_DIR).
// MIT License — see LICENSE.
import AppKit
import CoreBluetooth
import ServiceManagement
import UniformTypeIdentifiers
import UserNotifications
import WebKit

let dataDir = ProcessInfo.processInfo.environment["SCALELOG_DIR"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ScaleLog")
let profilesURL = dataDir.appendingPathComponent("profiles.json")
let historyURL = dataDir.appendingPathComponent("history.csv")
let logURL = dataDir.appendingPathComponent("weighins.csv")
let dashURL = dataDir.appendingPathComponent("dashboard.html")
let measuresURL = dataDir.appendingPathComponent("measurements.csv")  // waist/hip/neck, typed in by hand
let notesURL = dataDir.appendingPathComponent("notes.json")            // tags/notes per weigh-in
let MFIELDS = ["date", "person", "waist", "hip", "neck"]
// The log keeps only what the scale measured; the dashboard derives everything else
// with published formulas (see dashboard_template.html), so formulas can change without
// rewriting history.
let FIELDS = ["scale_time", "logged_at", "person", "weight", "impedance", "raw"]
let DELETED = "deleted"  // person of a log row deleted on the dashboard

// MARK: - Profiles

struct Profile: Codable {
    var name: String; var height: Double; var birth: String; var male: Bool; var last_weight: Double
    var activity: String?; var goal_weight: Double?
}
struct Config: Codable {
    var match_kg: Double; var profiles: [Profile]
    var remind_days: Int?; var time_zone: String?; var lang: String?
}
/// English or Turkish, as chosen on the dashboard.
let defaultTZ = TimeZone.current.identifier  // the scale itself stamps UTC; shown in this zone unless time_zone is set

// MARK: - Translations
// English is built in. Other languages are optional files: <data folder>/translations/<code>.json
//   {"_name": "Deutsch", "_locale": "de-DE", "_decimal_comma": true, "strings": {"English text": "translation", ...}}
let translationsDir = dataDir.appendingPathComponent("translations")
func loadTranslations() -> [String: Any] {
    var out: [String: Any] = [:]
    for u in (try? FileManager.default.contentsOfDirectory(at: translationsDir, includingPropertiesForKeys: nil)) ?? []
    where u.pathExtension == "json" {
        if let o = try? JSONSerialization.jsonObject(with: Data(contentsOf: u)) { out[u.deletingPathExtension().lastPathComponent] = o }
    }
    return out
}
/// Translate an English string (with {name} placeholders) into the chosen language, if a file provides it.
func T(_ en: String, _ v: [String: String] = [:]) -> String {
    var s = en
    if let lang = loadConfig().lang, lang != "en",
       let pack = loadTranslations()[lang] as? [String: Any], let strings = pack["strings"] as? [String: String],
       let t = strings[en] { s = t }
    for (k, x) in v { s = s.replacingOccurrences(of: "{\(k)}", with: x) }
    return s
}

func loadConfig() -> Config {
    (try? JSONDecoder().decode(Config.self, from: Data(contentsOf: profilesURL)))
        ?? Config(match_kg: 6, profiles: [])
}
func saveConfig(_ c: Config) {
    let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
    try? e.encode(c).write(to: profilesURL, options: .atomic)
}

// MARK: - Packets

struct Reading {
    var time: String; var weight: Double; var kg: Bool; var impedance: Int?
    var stabilized: Bool; var removed: Bool; var raw: String
}

func decode(_ d: Data) -> Reading? {
    guard d.count == 13 else { return nil }
    let b = [UInt8](d)
    let year = Int(b[2]) | Int(b[3]) << 8
    let time = String(format: "%04d-%02d-%02d %02d:%02d:%02d", year, Int(b[4]), Int(b[5]), Int(b[6]), Int(b[7]), Int(b[8]))
    let imp = Int(b[9]) | Int(b[10]) << 8
    let raw = Double(Int(b[11]) | Int(b[12]) << 8)
    let lbs = b[0] & 0x01 != 0, catty = b[1] & 0x40 != 0
    return Reading(time: time, weight: (lbs || catty) ? raw / 100 : raw / 200, kg: !(lbs || catty),
                   impedance: b[1] & 0x02 != 0 ? imp : nil, stabilized: b[1] & 0x20 != 0,
                   removed: b[1] & 0x80 != 0, raw: b.map { String(format: "%02x", $0) }.joined())
}

let scaleFmt: DateFormatter = {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
}()
func scaleDate(_ s: String) -> Date { scaleFmt.date(from: s.replacingOccurrences(of: "T", with: " ")) ?? .distantPast }

// MARK: - CSV

func readCSV(_ url: URL) -> [[String: String]] {
    guard var text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
    var lines = text.split(whereSeparator: \.isNewline).map(String.init)
    guard !lines.isEmpty else { return [] }
    let head = lines.removeFirst().components(separatedBy: ",")
    return lines.map { line in
        let v = line.components(separatedBy: ",")
        return Dictionary(uniqueKeysWithValues: head.enumerated().map { ($1, $0 < v.count ? v[$0] : "") })
    }
}

/// Rewrites a CSV in its own column order: `f` returns the row to keep (changed or not), or nil to drop it.
func rewriteCSV(_ url: URL, _ f: ([String: String]) -> [String: String]?) {
    guard var text = try? String(contentsOf: url, encoding: .utf8) else { return }
    if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
    guard let head = text.split(whereSeparator: \.isNewline).first.map({ String($0).components(separatedBy: ",") }) else { return }
    let rows = readCSV(url).compactMap(f)
    let out = ([head.joined(separator: ",")] + rows.map { r in head.map { r[$0] ?? "" }.joined(separator: ",") })
        .joined(separator: "\n") + "\n"
    try? out.write(to: url, atomically: true, encoding: .utf8)
}

// MARK: - Weigh-in logger (port of miscale_logger.py)

// Menu bar version of the app icon: the scale seen from above. Template image, so macOS tints it.
// Filled when someone is overdue for a weigh-in.
func menuIcon(filled: Bool) -> NSImage {
    let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
        let plate = NSBezierPath(roundedRect: NSRect(x: 2, y: 2, width: 14, height: 14), xRadius: 3.6, yRadius: 3.6)
        let display = NSBezierPath(roundedRect: NSRect(x: 6.4, y: 10.4, width: 5.2, height: 3.2), xRadius: 1.1, yRadius: 1.1)
        let pads = NSBezierPath()
        for x in [4.0, 12.2] { for y in [4.0, 10.2] {
            pads.append(NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 1.8, height: 3.4), xRadius: 0.9, yRadius: 0.9))
        } }
        NSColor.black.set()
        if filled {
            plate.fill()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            display.fill(); pads.fill()
        } else {
            plate.lineWidth = 1.4; plate.stroke()
            display.fill(); pads.fill()
        }
        return true
    }
    img.isTemplate = true
    img.accessibilityDescription = "Scale Log"
    return img
}

final class Logger {
    var cfg = loadConfig()
    var done = Set<String>()
    var pending: [String: (Reading, Date)] = [:]
    var logged: [(Double, Date)] = []
    var onLog: ((String, [String: String]) -> Void)?

    init() {
        for r in readCSV(logURL) {
            done.insert(r["scale_time"] ?? "")
            logged.append((Double(r["weight"] ?? "") ?? 0, scaleDate(r["scale_time"] ?? "")))
        }
    }

    func handle(_ r: Reading) {
        guard r.kg, r.weight >= 10, !done.contains(r.time) else { return }
        let t = scaleDate(r.time)
        if logged.contains(where: { $0.0 == r.weight && abs(t.timeIntervalSince($0.1)) < 120 }) {
            done.insert(r.time); return
        }
        if r.stabilized, let imp = r.impedance, imp > 0 {
            write(r)
        } else if r.stabilized && !r.removed {
            pending[r.time] = (r, Date())
        } else if r.removed && r.stabilized {
            let same = pending.values.map(\.0).filter {
                $0.weight == r.weight && abs(t.timeIntervalSince(scaleDate($0.time))) < 120 }
            write(same.last ?? r)
            done.insert(r.time)
        }
    }

    func flushStale() {
        for (_, (r, seen)) in pending where Date().timeIntervalSince(seen) > 30 { write(r) }
    }

    func write(_ r: Reading) {
        cfg = loadConfig()  // pick up profile edits made while running
        let w = r.weight
        var row: [String: String] = ["scale_time": r.time, "weight": String(format: "%.2f", w),
                                     "impedance": r.impedance.flatMap { $0 > 0 ? String($0) : nil } ?? "",
                                     "raw": r.raw, "person": "other"]
        let iso = DateFormatter(); iso.locale = Locale(identifier: "en_US_POSIX"); iso.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        row["logged_at"] = iso.string(from: Date())
        if let i = cfg.profiles.indices.min(by: { abs(cfg.profiles[$0].last_weight - w) < abs(cfg.profiles[$1].last_weight - w) }),
           abs(cfg.profiles[i].last_weight - w) <= cfg.match_kg {
            let p = cfg.profiles[i]
            row["person"] = p.name
            cfg.profiles[i].last_weight = w
            saveConfig(cfg)
        }
        let isNew = !FileManager.default.fileExists(atPath: logURL.path)
        let line = FIELDS.map { row[$0] ?? "" }.joined(separator: ",") + "\n"
        let text = (isNew ? FIELDS.joined(separator: ",") + "\n" : "") + line
        if isNew { try? text.write(to: logURL, atomically: true, encoding: .utf8) }
        else if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(text.data(using: .utf8)!); try? h.close()
        }
        done.insert(r.time); pending[r.time] = nil
        logged.append((w, scaleDate(r.time)))
        let summary = "\(row["person"]!): \(String(format: "%.2f", w)) kg"
        onLog?(summary, row)
    }
}

// MARK: - Dashboard data (port of dashboard.py load/build)

func buildDashboard() -> String {
    let cols = ["weight", "impedance", "fat_pct"]  // fat_pct: Zepp's, only to recover impedance for Zepp rows
    var logged: [[String: String]] = []
    for r in readCSV(logURL) where r["person"] != "other" && r["person"] != DELETED {
        var d = r; d["time"] = r["scale_time"]?.replacingOccurrences(of: " ", with: "T"); d["source"] = "logger"
        logged.append(d)
    }
    let hist = readCSV(historyURL).filter { h in
        let t = scaleDate(h["time"] ?? ""), w = Double(h["weight"] ?? "") ?? 0
        return !logged.contains { l in
            l["person"] == h["person"] && abs((Double(l["weight"] ?? "") ?? 0) - w) <= 0.3
                && abs(scaleDate(l["time"] ?? "").timeIntervalSince(t)) <= 300 }
    }
    let rows = (hist + logged).sorted { ($0["time"] ?? "") < ($1["time"] ?? "") }
    let data: [[String: Any]] = rows.map { r in
        var d: [String: Any] = ["t": r["time"] ?? "", "p": r["person"] ?? "", "s": r["source"] ?? ""]
        for c in cols { d[c] = Double(r[c] ?? "") ?? NSNull() }
        return d
    }
    let profiles = loadConfig().profiles
    let people = profiles.map(\.name)
    let cfg = loadConfig()
    let profJS: [[String: Any]] = profiles.map { ["name": $0.name, "height": $0.height, "birth": $0.birth, "male": $0.male,
                                                  "activity": $0.activity ?? NSNull(), "goal_weight": $0.goal_weight ?? NSNull()] }
    let measures: [[String: Any]] = readCSV(measuresURL).map { r in
        var d: [String: Any] = ["date": r["date"] ?? "", "p": r["person"] ?? ""]
        for k in ["waist", "hip", "neck"] { d[k] = Double(r[k] ?? "") ?? NSNull() }
        return d }
    let settings: [String: Any] = ["tz": cfg.time_zone ?? defaultTZ, "remind_days": cfg.remind_days ?? 3, "lang": cfg.lang ?? "en"]
    let js = { (o: Any) in String(data: try! JSONSerialization.data(withJSONObject: o), encoding: .utf8)!
        .replacingOccurrences(of: "</", with: "<\\/") }
    let built = ISO8601DateFormatter()
    let tplURL = Bundle.main.url(forResource: "dashboard_template", withExtension: "html")!
    let html = (try! String(contentsOf: tplURL, encoding: .utf8))
        .replacingOccurrences(of: "__DATA__", with: js(data))
        .replacingOccurrences(of: "__PEOPLE__", with: js(people))
        .replacingOccurrences(of: "__PROFILES__", with: js(profJS))
        .replacingOccurrences(of: "__MEASURES__", with: js(measures))
        .replacingOccurrences(of: "__NOTES__", with: js(loadNotes()))
        .replacingOccurrences(of: "__SETTINGS__", with: js(settings))
        .replacingOccurrences(of: "__TRANSLATIONS__", with: js(loadTranslations()))
        .replacingOccurrences(of: "__BUILT__", with: built.string(from: Date()))
    try? html.write(to: dashURL, atomically: true, encoding: .utf8)
    return html
}

// MARK: - Manual data saved from the page

func loadNotes() -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(contentsOf: notesURL))) as? [String: Any] ?? [:]
}
func num(_ v: Any?) -> String { (v as? NSNumber).map { String(format: "%g", $0.doubleValue) } ?? "" }

/// Messages from the page: window.webkit.messageHandlers.scalelog.postMessage({action, ...})
func applyPageMessage(_ m: [String: Any]) {
    switch m["action"] as? String {
    case "addMeasurement", "deleteMeasurement":
        let date = m["date"] as? String ?? "", person = m["person"] as? String ?? ""
        guard date.count == 10, !person.isEmpty else { return }
        var rows = readCSV(measuresURL).filter { !($0["date"] == date && $0["person"] == person) }
        if m["action"] as? String == "addMeasurement" {
            rows.append(["date": date, "person": person, "waist": num(m["waist"]), "hip": num(m["hip"]), "neck": num(m["neck"])])
        }
        rows.sort { ($0["date"] ?? "", $0["person"] ?? "") < ($1["date"] ?? "", $1["person"] ?? "") }
        let text = ([MFIELDS.joined(separator: ",")] + rows.map { r in MFIELDS.map { r[$0] ?? "" }.joined(separator: ",") })
            .joined(separator: "\n") + "\n"
        try? text.write(to: measuresURL, atomically: true, encoding: .utf8)
    case "setProfile":
        var c = loadConfig()
        guard let i = c.profiles.firstIndex(where: { $0.name == m["name"] as? String }) else { return }
        if m.keys.contains("activity") { c.profiles[i].activity = m["activity"] as? String }
        if m.keys.contains("goal_weight") { c.profiles[i].goal_weight = (m["goal_weight"] as? NSNumber)?.doubleValue }
        saveConfig(c)
    case "setSettings":
        var c = loadConfig()
        if let d = m["remind_days"] as? NSNumber { c.remind_days = max(0, d.intValue) }
        if let l = m["lang"] as? String, l == "en" || loadTranslations()[l] != nil { c.lang = l }
        saveConfig(c)
    case "setPerson":
        guard let name = m["name"] as? String, !name.isEmpty, name != "other", name != DELETED, !name.contains(","),
              let h = (m["height"] as? NSNumber)?.doubleValue, let birth = m["birth"] as? String,
              let male = m["male"] as? Bool, let w = (m["last_weight"] as? NSNumber)?.doubleValue else { return }
        var c = loadConfig()
        if let i = c.profiles.firstIndex(where: { $0.name == name }) {
            c.profiles[i].height = h; c.profiles[i].birth = birth; c.profiles[i].male = male; c.profiles[i].last_weight = w
        } else {
            c.profiles.append(Profile(name: name, height: h, birth: birth, male: male, last_weight: w))
        }
        saveConfig(c)
    case "deletePerson":
        var c = loadConfig()
        c.profiles.removeAll { $0.name == m["name"] as? String }
        saveConfig(c)
    case "deleteWeighin":
        // The log row is kept, marked "deleted", so the logger still knows that reading and won't log it
        // again when the scale rebroadcasts it. A Zepp row in history is removed, with any copy of a
        // logged weigh-in that the dashboard was hiding behind it.
        guard let t = m["t"] as? String, let p = m["p"] as? String, !p.isEmpty else { return }
        let at = scaleDate(t)
        rewriteCSV(logURL) { r in
            var r = r
            if r["person"] == p && r["scale_time"]?.replacingOccurrences(of: " ", with: "T") == t { r["person"] = DELETED }
            return r
        }
        rewriteCSV(historyURL) { r in
            r["person"] == p && abs(scaleDate(r["time"] ?? "").timeIntervalSince(at)) <= 300 ? nil : r
        }
        var notes = loadNotes()
        notes["\(t)|\(p)"] = nil
        if let d = try? JSONSerialization.data(withJSONObject: notes, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: notesURL, options: .atomic)
        }
    case "setNote":
        guard let key = m["key"] as? String else { return }
        var notes = loadNotes()
        if let n = m["note"] as? [String: Any] { notes[key] = n } else { notes[key] = nil }
        if let d = try? JSONSerialization.data(withJSONObject: notes, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: notesURL, options: .atomic)
        }
    default: break
    }
}

/// People who have gone `remind_days` without a weigh-in and are past their usual weigh-in hour.
func overduePeople(now: Date = Date()) -> [(String, Int)] {
    let c = loadConfig(), limit = c.remind_days ?? 3
    guard limit > 0 else { return [] }
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: c.time_zone ?? defaultTZ) ?? .current
    var times: [String: [Date]] = [:]
    for r in readCSV(historyURL) { times[r["person"] ?? "", default: []].append(scaleDate(r["time"] ?? "")) }
    for r in readCSV(logURL) { times[r["person"] ?? "", default: []].append(scaleDate(r["scale_time"] ?? "")) }
    return c.profiles.compactMap { p in
        guard let ts = times[p.name]?.sorted(), let last = ts.last else { return nil }
        let days = Int(now.timeIntervalSince(last) / 86400)
        let hours = ts.suffix(20).map { cal.component(.hour, from: $0) }.sorted()
        let usual = hours[hours.count / 2]
        return days >= limit && cal.component(.hour, from: now) >= usual ? (p.name, days) : nil
    }
}

// MARK: - Zepp import

/// Reads a Zepp data export (the folder containing BODY/*.csv) into history.csv. Zepp tags each
/// weigh-in with the height of the account member it belongs to; that height picks the person.
/// Returns (imported, skipped heights) or nil when no BODY csv is found.
func importZepp(_ folder: URL) -> (Int, [String: Int])? {
    let fm = FileManager.default
    let body = [folder.appendingPathComponent("BODY"), folder].first { d in
        ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).contains { $0.hasSuffix(".csv") && d.lastPathComponent == "BODY" } }
    guard let dir = body, let name = try? fm.contentsOfDirectory(atPath: dir.path).first(where: { $0.hasSuffix(".csv") })
    else { return nil }
    let byHeight = Dictionary(loadConfig().profiles.map { (Int(($0.height).rounded()), $0.name) }, uniquingKeysWith: { a, _ in a })
    let cols = ["time", "person", "source", "weight", "impedance", "fat_pct", "muscle_kg", "water_pct", "bone_kg", "bmr_kcal", "visceral"]
    let src = ["weight": "weight", "fat_pct": "fatRate", "muscle_kg": "muscleRate", "water_pct": "bodyWaterRate",
               "bone_kg": "boneMass", "bmr_kcal": "metabolism", "visceral": "visceralFat"]
    var lines = [cols.joined(separator: ",")], skipped: [String: Int] = [:]
    for r in readCSV(dir.appendingPathComponent(name)) {
        let hs = r["height"] ?? "", h = Int((Double(hs) ?? 0).rounded())
        guard let person = byHeight[h], let t = r["time"], t.count >= 19 else { skipped[hs, default: 0] += 1; continue }
        var row = ["time": String(t.prefix(19)).replacingOccurrences(of: " ", with: "T"), "person": person, "source": "zepp"]
        for (k, z) in src { let v = r[z] ?? ""; row[k] = v == "null" ? "" : v }
        lines.append(cols.map { row[$0] ?? "" }.joined(separator: ","))
    }
    try? (lines.joined(separator: "\n") + "\n").write(to: historyURL, atomically: true, encoding: .utf8)
    return (lines.count - 1, skipped)
}

// MARK: - PDF export

/// Renders the dashboard offscreen at iPhone width (390 pt) in its PDF layout and makes one long page,
/// so it reads like a scrolling web page on a phone.
final class PDFMaker: NSObject, WKNavigationDelegate {
    static let width: CGFloat = 390
    let web: WKWebView, win: NSWindow, done: (Data?) -> Void
    init(params: [String: Any], done: @escaping (Data?) -> Void) {
        let conf = WKWebViewConfiguration()
        let json = String(data: try! JSONSerialization.data(withJSONObject: params), encoding: .utf8)!
        conf.userContentController.addUserScript(WKUserScript(source: "window.PDF=\(json);",
                                                              injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let frame = NSRect(x: 0, y: 0, width: PDFMaker.width, height: 800)
        web = WKWebView(frame: frame, configuration: conf)
        web.appearance = NSAppearance(named: .aqua)  // always the light theme on paper
        win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = web
        self.done = done
        super.init()
        web.navigationDelegate = self
        web.loadHTMLString(buildDashboard(), baseURL: nil)
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        w.evaluateJavaScript("document.documentElement.scrollHeight") { h, _ in
            let height = CGFloat((h as? NSNumber)?.doubleValue ?? 3000)
            self.win.setContentSize(NSSize(width: PDFMaker.width, height: height))
            self.web.frame = NSRect(x: 0, y: 0, width: PDFMaker.width, height: height)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let c = WKPDFConfiguration(); c.rect = NSRect(x: 0, y: 0, width: PDFMaker.width, height: height)
                w.createPDF(configuration: c) { r in self.done(try? r.get()) }
            }
        }
    }
}

// The page asks before deleting with confirm(); a web view without a UI delegate answers Cancel.
extension App: WKUIDelegate {
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = message
        a.addButton(withTitle: T("OK")); a.addButton(withTitle: T("Cancel"))
        guard let win = w.window else { completionHandler(a.runModal() == .alertFirstButtonReturn); return }
        a.beginSheetModal(for: win) { completionHandler($0 == .alertFirstButtonReturn) }
    }
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate, CBCentralManagerDelegate, NSWindowDelegate, WKNavigationDelegate,
                 WKScriptMessageHandler {
    enum Live { case idle, active, done }
    var live = Live.idle
    var pageReady = false
    var jsQueue: [String] = []
    var central: CBCentralManager!
    let logger = Logger()
    var status: NSStatusItem!
    var window: NSWindow?
    var web: WKWebView?
    var lastPacket = Data()
    let lastItem = NSMenuItem(title: "No weigh-in yet", action: nil, keyEquivalent: "")
    let btItem = NSMenuItem(title: "Bluetooth: starting…", action: nil, keyEquivalent: "")
    let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    let remindItem = NSMenuItem(title: "", action: #selector(openDashboard), keyEquivalent: "")
    let openItem = NSMenuItem(title: "", action: #selector(openDashboard), keyEquivalent: "d")
    let folderItem = NSMenuItem(title: "", action: #selector(openFolder), keyEquivalent: "")
    let quitItem = NSMenuItem(title: "", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let importItem = NSMenuItem(title: "", action: #selector(importZeppMenu), keyEquivalent: "")
    var lastText: String?  // "me: 77.25 kg · …" without the "Last:" label

    func refreshMenuText() {
        openItem.title = T("Open Dashboard")
        folderItem.title = T("Open Data Folder")
        loginItem.title = T("Launch at Login")
        quitItem.title = T("Quit Scale Log")
        lastItem.title = lastText.map { T("Last: {s}", ["s": $0]) } ?? T("No weigh-in yet")
        importItem.title = T("Import Zepp Export…")
        switch central?.state {
        case .poweredOn?: btItem.title = T("Listening for the scale")
        case .unauthorized?: btItem.title = T("Bluetooth: not allowed (System Settings → Privacy)")
        case .poweredOff?: btItem.title = T("Bluetooth is off")
        case nil, .unknown?, .resetting?: btItem.title = T("Bluetooth: starting…")
        default: btItem.title = T("Bluetooth unavailable")
        }
        checkReminders()
    }
    let body = CBUUID(string: "181B")

    func applicationDidFinishLaunching(_ n: Notification) {
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = menuIcon(filled: false)
        status.button?.imagePosition = .imageLeading
        let m = NSMenu()
        lastItem.isEnabled = false; btItem.isEnabled = false
        m.addItem(lastItem); m.addItem(btItem); m.addItem(remindItem); m.addItem(.separator())
        remindItem.isHidden = true
        m.addItem(openItem); m.addItem(folderItem); m.addItem(importItem)
        m.addItem(loginItem); m.addItem(.separator())
        m.addItem(quitItem)
        status.menu = m
        refreshMenuText()
        updateLoginItem()
        if let last = readCSV(logURL).last(where: { $0["person"] != "other" && $0["person"] != DELETED }) {
            lastText = "\(last["person"] ?? "") \(last["weight"] ?? "") kg · \(last["scale_time"] ?? "")"
        }
        logger.onLog = { [weak self] s, row in
            guard let self else { return }
            lastText = s
            refreshMenuText()
            _ = buildDashboard()  // keep dashboard.html on disk current
            guard row["person"] != "other" else {   // matches no one: say so, and wait for them to step off
                live = .done; liveEvent(["phase": "nomatch", "weight": Double(row["weight"] ?? "") ?? 0]); return }
            status.button?.title = " " + (row["weight"] ?? "")
            var r: [String: Any] = ["t": (row["scale_time"] ?? "").replacingOccurrences(of: " ", with: "T"),
                                    "p": row["person"] ?? "", "s": "logger", "visceral": NSNull()]
            for k in ["weight", "impedance"] {
                r[k] = Double(row[k] ?? "") ?? NSNull()
            }
            if live != .done { live = .done; liveEvent(["phase": "done", "row": r]) }
        }
        central = CBCentralManager(delegate: self, queue: .main)
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.logger.flushStale() }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in self?.checkReminders() }
        checkReminders()
        openDashboard()
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state == .poweredOn {
            c.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
        refreshMenuText()
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData ad: [String: Any], rssi: NSNumber) {
        guard let sd = ad[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data], let d = sd[body],
              d != lastPacket else { return }
        lastPacket = d
        guard let r = decode(d) else { return }
        logger.handle(r)       // may log the weigh-in -> onLog -> "done"
        guard r.kg else { return }
        let onScale = r.weight >= 10 && !r.removed
        switch (live, onScale) {
        case (.idle, true), (.active, true):
            live = .active
            liveEvent(["phase": r.stabilized ? "measuring" : "weighing", "weight": r.weight,
                       "person": personGuess(r.weight) ?? NSNull()])
        case (.active, false):
            live = .idle
            liveEvent(["phase": "off"])
        case (.done, false):
            live = .idle       // stepped off after results: ready for the next person
        default: break
        }
    }

    func personGuess(_ w: Double) -> String? {
        let c = loadConfig()
        guard let p = c.profiles.min(by: { abs($0.last_weight - w) < abs($1.last_weight - w) }),
              abs(p.last_weight - w) <= c.match_kg else { return nil }
        return p.name
    }

    /// Send a live weigh-in event to the page, opening the window if needed.
    func liveEvent(_ ev: [String: Any]) {
        if window?.isVisible != true { openDashboard() }
        let json = String(data: try! JSONSerialization.data(withJSONObject: ev), encoding: .utf8)!
        js("window.scaleLive && scaleLive(\(json))")
    }

    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let body = m.body as? [String: Any] else { return }
        if body["action"] as? String == "exportPDF" { exportPDF(body); return }
        applyPageMessage(body)
        if ["setPerson", "deletePerson"].contains(body["action"] as? String) { logger.cfg = loadConfig() }
        _ = buildDashboard()
        refreshMenuText()
    }

    var pdfMaker: PDFMaker?

    @objc func importZeppMenu() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = T("Choose the unzipped Zepp export folder (the one that contains a BODY folder).")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let a = NSAlert()
        if let (n, skipped) = importZepp(url) {
            a.messageText = T("Imported {n} weigh-ins from Zepp", ["n": String(n)])
            if !skipped.isEmpty {
                let list = skipped.sorted { $0.value > $1.value }.map { "\($0.key) cm: \($0.value)" }.joined(separator: ", ")
                a.informativeText = T("Skipped weigh-ins whose height matches no person ({list}). Zepp tags each weigh-in with its member's height: add a person with that height and import again.", ["list": list])
            }
            if window?.isVisible == true { openDashboard() }
        } else {
            a.messageText = T("No Zepp body data found")
            a.informativeText = T("Choose the folder that contains a BODY folder with a .csv file.")
        }
        a.runModal()
    }

    func exportPDF(_ m: [String: Any]) {
        guard pdfMaker == nil else { return }
        let person = m["person"] as? String ?? "me"
        let params: [String: Any] = ["person": person, "range": m["range"] ?? "1Y", "when": m["when"] ?? "any", "lang": m["lang"] ?? "en"]
        js("toast(Tr('PDF…'))")
        pdfMaker = PDFMaker(params: params) { [weak self] data in
            guard let self else { return }
            pdfMaker = nil
            guard let data, let win = window else { js("toast('PDF failed')"); return }
            let day = DateFormatter(); day.dateFormat = "yyyy-MM-dd"
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = "Scale Log \(person == "me" ? "" : person + " ")\(day.string(from: Date())).pdf"
            panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            panel.beginSheetModal(for: win) { resp in
                guard resp == .OK, let url = panel.url else { return }
                do { try data.write(to: url); NSWorkspace.shared.activateFileViewerSelecting([url]) }
                catch { NSAlert(error: error).runModal() }
            }
        }
    }

    /// Menu bar line + one notification per person per day when a weigh-in is overdue.
    func checkReminders() {
        let due = overduePeople()
        remindItem.isHidden = due.isEmpty
        remindItem.title = due.map { T("{name}: no weigh-in for {n} days", ["name": $0.0 == "me" ? T("You") : $0.0, "n": String($0.1)]) }
            .joined(separator: " · ")
        status.button?.toolTip = due.isEmpty ? nil : remindItem.title
        status.button?.image = menuIcon(filled: !due.isEmpty)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: loadConfig().time_zone ?? defaultTZ)
        let today = f.string(from: Date())
        for (name, days) in due where UserDefaults.standard.string(forKey: "notified-" + name) != today {
            UserDefaults.standard.set(today, forKey: "notified-" + name)
            let c = UNMutableNotificationContent()
            c.title = name == "me" ? T("Time to weigh in") : T("Time for {name} to weigh in", ["name": name])
            c.body = T("It’s been {n} days since the last weigh-in.", ["n": String(days)])
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "remind-" + name, content: c, trigger: nil))
        }
    }

    func js(_ code: String) {
        if pageReady { web?.evaluateJavaScript(code) } else { jsQueue.append(code) }
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        pageReady = true
        let q = jsQueue; jsQueue = []
        for c in q { w.evaluateJavaScript(c) }
    }

    @objc func openDashboard() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 860),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "Scale Log"; w.isReleasedWhenClosed = false; w.delegate = self
            w.setFrameAutosaveName("ScaleLogDashboard")
            let conf = WKWebViewConfiguration(); conf.userContentController.add(self, name: "scalelog")
            let v = WKWebView(frame: w.contentView!.bounds, configuration: conf); v.autoresizingMask = [.width, .height]
            v.setValue(false, forKey: "drawsBackground")
            v.navigationDelegate = self; v.uiDelegate = self
            w.contentView = v; window = w; web = v
            if w.frame.origin == .zero { w.center() }
        }
        pageReady = false
        web?.loadHTMLString(buildDashboard(), baseURL: nil)
        NSApp.setActivationPolicy(.regular)  // show in Dock / Cmd-Tab while the window is open
        window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ n: Notification) { NSApp.setActivationPolicy(.accessory) }

    @objc func openFolder() { NSWorkspace.shared.open(dataDir) }

    @objc func toggleLogin() {
        let s = SMAppService.mainApp
        do { if s.status == .enabled { try s.unregister() } else { try s.register() } }
        catch { NSAlert(error: error).runModal() }
        updateLoginItem()
    }
    func updateLoginItem() { loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off }
}

// Test mode: ScaleLog --replay packets.txt  (hex packet per line; use with SCALELOG_DIR)
if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--replay" {
    let lg = Logger(); lg.onLog = { s, _ in print("logged", s) }
    for line in (try! String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)).split(separator: "\n") {
        var d = Data(); var s = Substring(line.trimmingCharacters(in: .whitespaces))
        while s.count >= 2 { d.append(UInt8(s.prefix(2), radix: 16)!); s = s.dropFirst(2) }
        if let r = decode(d) { lg.handle(r) }
    }
    for (_, (r, _)) in lg.pending { lg.write(r) }
    exit(0)
}

// Test mode: ScaleLog --apply '{"action":...}'  (applies one page message; use with SCALELOG_DIR)
if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--apply" {
    applyPageMessage(try! JSONSerialization.jsonObject(with: Data(CommandLine.arguments[2].utf8)) as! [String: Any])
    print(overduePeople())
    exit(0)
}

// Test mode: ScaleLog --import-zepp FOLDER  (imports a Zepp export into history.csv; use with SCALELOG_DIR)
if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--import-zepp" {
    print(importZepp(URL(fileURLWithPath: CommandLine.arguments[2])).map { "imported \($0.0), skipped \($0.1)" } ?? "no BODY csv")
    exit(0)
}

// Test mode: ScaleLog --pdf out.pdf PERSON LANG   (writes the phone-width PDF and quits)
var testPDF: PDFMaker?
if CommandLine.arguments.count == 5 && CommandLine.arguments[1] == "--pdf" {
    let a = CommandLine.arguments
    _ = NSApplication.shared
    testPDF = PDFMaker(params: ["person": a[3], "range": "1Y", "when": "any", "lang": a[4]]) { d in
        if let d { try? d.write(to: URL(fileURLWithPath: a[2])); print("wrote", d.count, "bytes") } else { print("failed") }
        exit(d == nil ? 1 : 0)
    }
    NSApplication.shared.run()
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
