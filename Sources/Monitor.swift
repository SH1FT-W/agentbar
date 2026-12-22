import Foundation
import CoreServices
import Darwin

/// `--dump` (und das Snapshot-Werkzeug) liest nur: keine Log-Rotation, keine gespeicherte Statistik, keine Kontingent-Stützpunkte.
#if SNAPSHOT
let readOnlyRun = true
#else
let readOnlyRun = CommandLine.arguments.contains("--dump")
#endif

/// Liest die Sitzungs-Protokolle von Claude Code (JSONL) und – falls eingerichtet – die Hook-Ereignisse
/// und macht daraus eine Liste von Agenten mit Status. Alles Datei-IO läuft auf einer eigenen Queue.
@MainActor
final class SessionMonitor: ObservableObject {
    @Published fileprivate(set) var sessions: [AgentSession] = []
    /// Sitzungen anderer Macs (über PeerHub) – nur zur Anzeige.
    @Published var remote: [AgentSession] = [] {
        didSet { updateExclusions(); visibleCache = nil }
    }
    @Published private(set) var hooksSeen = false
    /// Nach jeder Auswertung mit der ganzen Liste (Kontext-/Hängt-Hinweise).
    var onUpdate: (([AgentSession]) -> Void)?
    /// Tagesstatistik (eigene Queue); AppStore hängt `publish` an den StatsStore.
    let stats = StatsCollector()

    private let core = MonitorCore()

    init() {
        core.stats = stats
        core.publish = { [weak self] list, hooks in
            Task { @MainActor in self?.apply(list, hooks: hooks) }
        }
        core.start()
        // Zeitabhängige Übergänge (arbeitet → wartet, fertig → Pause) plant der Kern selbst: 2 s bei aktiven Sitzungen, sonst 15 s
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.visibleCache = nil }
        }
    }

    func rescan() { core.fullScan() }

    private func apply(_ list: [AgentSession], hooks: Bool) {
        if hooksSeen != hooks { hooksSeen = hooks }
        visibleCache = nil
        if list != sessions { sessions = list; updateExclusions() }
        onUpdate?(list)
    }

    /// Tokens of sessions another Mac reports are counted there. A session that verifiably runs here stays ours,
    /// even if a Mac sharing ~/.claude reports its mirror of it (otherwise nobody would count it).
    nonisolated static func statsExclusions(local: [AgentSession], remote: [AgentSession]) -> Set<String> {
        Set(remote.map(\.id)).subtracting(local.filter(\.runsHere).map(\.id))
    }

    private var excludedIds: Set<String> = []
    private func updateExclusions() {
        let ids = Self.statsExclusions(local: sessions, remote: remote)
        guard ids != excludedIds else { return }
        excludedIds = ids
        stats.exclude(ids)
    }

    /// Eigene und fremde Sitzungen. Liegt ~/.claude in einer geteilten Cloud, kann eine fremde Sitzung auch
    /// lokal auftauchen – dann gilt die Meldung des Macs, auf dem sie läuft. Hat ein Hook auf diesem Mac die
    /// Sitzung gemeldet, läuft sie hier; die fremde Meldung ist dann nur ein Spiegel (ohne Hooks, oft „Pause“).
    var all: [AgentSession] {
        guard !remote.isEmpty else { return sessions }
        let own = Set(sessions.filter(\.runsHere).map(\.id))
        let ids = Set(remote.map(\.id)).subtracting(own)
        return sessions.filter { !ids.contains($0.id) } + remote.filter { !own.contains($0.id) }
    }

    /// Sichtbare Sitzungen (aktive immer, fertige nur bis zur eingestellten Stundenzahl). Das Büro fragt das 30-mal
    /// pro Sekunde ab, deshalb wird nur einmal je Auswertung gefiltert: der Cache fällt bei neuer Liste, geänderten
    /// Fremdsitzungen und geänderten Einstellungen.
    var visible: [AgentSession] {
        if let v = visibleCache { return v }
        let hours = UserDefaults.standard.double(forKey: Prefs.visibleHours)
        let cutoff = Date().addingTimeInterval(-hours * 3600)
        let v = all.filter { $0.status < .done || $0.lastActivity > cutoff }
        visibleCache = v
        return v
    }
    private var visibleCache: [AgentSession]?
    private var defaultsObserver: NSObjectProtocol?

    var waitingCount: Int { all.filter { $0.status == .waiting }.count }
    var workingCount: Int { all.filter { $0.status == .working }.count }
    /// Nur dieser Mac (z. B. fürs Wachhalten).
    var localBusy: Bool { Self.busy(sessions) }
    nonisolated static func busy(_ list: [AgentSession]) -> Bool { list.contains { $0.status == .working || $0.status == .waiting } }
}

// MARK: - Zustand je Datei

private final class FileState {
    var offset: UInt64 = 0
    var skipPartial = false                  // Start mitten in der Datei: erste (angeschnittene) Zeile verwerfen
    var sessionId = ""
    var projectDir = ""
    var source = SessionSource.cli
    var isSubagent = false
    var parentId: String?
    var agentType = ""
    var agentDescription = ""

    var lastEvent = Date.distantPast        // Zeitstempel des letzten Ereignisses
    var lastType = ""
    var toolPending = false                  // letzte Assistant-Nachricht hat ein Werkzeug aufgerufen
    var toolName = ""
    var toolActivity = ""
    var toolTime: Date?
    var afterTool = false                    // letzte Zeile ist ein Werkzeug-Ergebnis → letzte Tätigkeit bleibt stehen
    var question: String?                    // Fragetext eines offenen AskUserQuestion
    var thinking = false
    var interrupted = false
    var apiError = false
    var aiTitle: String?
    var customTitle: String?
    var model = ""
    var mode = "default"
    var cwd: String?
    var contextUsed = 0                      // Token im Kontext laut letzter Antwort
    var contextMax = 0                       // größter je gesehener Kontext bzw. preTokens vor dem Zusammenfassen
    var projectVotes: [String: Int] = [:]   // Projektordner → Häufigkeit (Arbeitsordner + bearbeitete Dateien)
    var project: String?                     // gewähltes Projekt – wechselt nur bei deutlichem Vorsprung (siehe chosenProject)
    var lastText = ""
    // Je message.id – Claude schreibt pro Inhaltsblock eine Zeile mit derselben usage. Nur die letzten Nachrichten
    // merken (nur die können noch Zeilen bekommen), die Summe bleibt in `tokens`.
    private var usage: [String: (model: String, tally: TokenTally)] = [:]

    /// Projekt mit den meisten Stimmen – aber mit Hysterese: Arbeitet eine Sitzung in zwei Projekten, sprang Name
    /// (und Figur) bei jedem knappen Führungswechsel hin und her. Gewechselt wird erst bei 1,5-fachem Vorsprung.
    func chosenProject() -> String? {
        guard let lead = projectVotes.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { return nil }
        if let cur = project, let curVotes = projectVotes[cur], cur != lead.key,
           Double(lead.value) < Double(curVotes) * 1.5 + 3 { return cur }
        project = lead.key
        return lead.key
    }
    private var usageOrder: [String] = []
    private(set) var tokens: [String: TokenTally] = [:]             // laufende Summe je Modell

    func setUsage(_ id: String, model: String, _ t: TokenTally) {
        if let old = usage[id] { tokens[old.model] = (tokens[old.model] ?? TokenTally()) - old.tally }
        else {
            usageOrder.append(id)
            if usageOrder.count > 32 { usage[usageOrder.removeFirst()] = nil }
        }
        usage[id] = (model, t)
        tokens[model] = (tokens[model] ?? TokenTally()) + t
    }

    /// Datei neu geschrieben → Summen von vorn.
    func resetTokens() { usage = [:]; usageOrder = []; tokens = [:] }
    /// Sitzung beendet → nur noch die Summen behalten.
    func trim() { usage = [:]; usageOrder = [] }
}

private struct HookState {
    var event = ""
    var time = Date.distantPast
    var notification = ""
    var activity = ""
    var tool = ""
    var lastTool = ""              // Werkzeug des letzten PreToolUse (bleibt nach PostToolUse stehen)
    var bundle: String?
    var tty: String?
    var cwd: String?
    var pid: pid_t = 0
    var ended = false
    var childBaseline: Int?        // Zahl der Kindprozesse beim Beginn des Wartens
}

// MARK: - Kern (läuft auf eigener Queue)

private final class MonitorCore: @unchecked Sendable {
    var publish: (([AgentSession], Bool) -> Void)?
    var stats: StatsCollector?

    private let queue = DispatchQueue(label: "agentbar.monitor", qos: .utility)
    private var stream: FSEventStreamRef?
    private var watched: [String] = []                        // folders the stream was created with
    private var files: [String: FileState] = [:]          // Pfad → Zustand
    private var hooks: [String: HookState] = [:]          // session_id → letzter Hook
    private var hookOffset: UInt64 = 0
    /// ~/.claude/sessions: pid → session, start time (s) and start folder; kept if iCloud evicts the file
    private var registryEntries: [pid_t: (stamp: Date, sid: String, bridged: Bool, started: Double, cwd: String?)] = [:]
    private var procCache: (time: Date, registered: Set<pid_t>, unregistered: [Date])?
    /// Terminal of a registered Claude process (pid → app, tty), looked up once per process
    private var terminals: [pid_t: (started: Double, bundle: String?, tty: String?)] = [:]
    private var tickItem: DispatchWorkItem?
    private var busy = true                                   // aktive Sitzungen → kurzer Takt
    private var desktopMeta: [String: (title: String, open: Bool)] = [:]
    private var lastFullScan = Date.distantPast
    private var pendingPaths = Set<String>()
    private var flushScheduled = false

    private var roots: [(URL, SessionSource)] = []
    private var allowed: [String] = []        // permissions.allow aus ~/.claude/settings.json (für die Schätzung ohne Hooks)
    private var millionFamily: String?        // settings.json "model" mit [1m] (z. B. "opus[1m]") → 1M-Fenster für diese Modellfamilie

    private func refreshRoots() {
        roots = [(Paths.claudeProjects, .cli), (Paths.xcodeProjects, .xcode)] + coworkRoots().map { ($0, .cowork) }
        if let d = try? Data(contentsOf: Paths.claudeSettings),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            allowed = (j["permissions"] as? [String: Any])?["allow"] as? [String] ?? []
            let model = (j["model"] as? String)?.lowercased() ?? ""
            millionFamily = model.contains("[1m]") ? ["opus", "sonnet", "haiku", "fable"].first { model.contains($0) } : nil
        }
    }

    func start() {
        try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        queue.async { [self] in
            refreshRoots()
            // Alte Hook-Zeilen überspringen, aber die letzten 256 KB für den aktuellen Stand lesen
            let size = (try? FileManager.default.attributesOfItem(atPath: Paths.hookLog.path)[.size] as? UInt64) ?? 0
            hookOffset = size > 262_144 ? size - 262_144 : 0
            readHooks(skipPartialFirstLine: hookOffset > 0)
            // Nur für den eigenen Benutzer lesbar (ältere Versionen legten die Datei mit 0644 an)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Paths.support.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Paths.hookLog.path)
            if !readOnlyRun {
                try? FileManager.default.removeItem(at: Paths.support.appendingPathComponent("hooks.old.log"))
                try? FileManager.default.removeItem(at: Self.rotatedLog)   // Rest einer unterbrochenen Rotation
            }
            fullScan(sync: true)
            startEvents()
            stats?.start(roots: roots.map(\.0))
        }
    }

    func fullScan() { queue.async { [self] in fullScan(sync: true) } }

    /// Eigener Takt: 2 s, solange etwas arbeitet oder wartet, sonst 15 s. Den Ordner-Vollscan (neue Wurzeln,
    /// verpasste Ereignisse, iCloud) nur jede Minute bei Betrieb, sonst alle 5 Minuten.
    private func scheduleTick() {
        tickItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // A log folder that did not exist before (Claude Code, Xcode or Cowork used for the first time while
            // AgentBar was already running): watch it from now on instead of finding changes only by full scans.
            if watchable() != watched {
                refreshRoots()
                startEvents()
                stats?.start(roots: roots.map(\.0))
                fullScan(sync: true)
            } else if Date().timeIntervalSince(lastFullScan) > (busy ? 60 : 300) { fullScan(sync: true) } else { emit() }
        }
        tickItem = item
        // Without any Claude Code logs yet, look a little more often so the first session shows up quickly
        let idle: TimeInterval = watched.contains(Paths.claudeProjects.path) ? 15 : 5
        queue.asyncAfter(deadline: .now() + (busy ? 2 : idle), execute: item)
    }

    // MARK: FSEvents

    /// The folders to watch that exist right now (FSEvents never reports a path that was missing at the start).
    private func watchable() -> [String] {
        [Paths.claudeProjects, Paths.xcodeProjects, Paths.desktopMeta, Paths.coworkRoot, Paths.support]
            .map(\.path).filter { FileManager.default.fileExists(atPath: $0) }
    }

    /// Starts the event stream, or replaces it when the set of folders has changed.
    private func startEvents() {
        if let old = stream {
            FSEventStreamStop(old)
            FSEventStreamInvalidate(old)
            FSEventStreamRelease(old)
            stream = nil
        }
        watched = watchable()
        let paths = watched as CFArray
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, rawPaths, _, _ in
            guard let info else { return }
            let me = Unmanaged<MonitorCore>.fromOpaque(info).takeUnretainedValue()
            let arr = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue() as NSArray
            me.changed(arr.compactMap { $0 as? String })
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                                          UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer))
        else { return }
        stream = s
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
    }

    private func changed(_ paths: [String]) {
        pendingPaths.formUnion(paths)
        guard !flushScheduled else { return }
        flushScheduled = true
        queue.asyncAfter(deadline: .now() + 0.25) { [self] in
            flushScheduled = false
            let batch = pendingPaths; pendingPaths.removeAll()
            var dirty = false
            for p in batch {
                if p == Paths.hookLog.path { readHooks(skipPartialFirstLine: false); dirty = true }
                else if p.hasSuffix(".jsonl") {
                    let url = URL(fileURLWithPath: p)
                    // Ausgelagerte iCloud-Dateien nicht anfassen – Lesen würde einen Download auslösen
                    guard isLocal(url) else { continue }
                    stats?.touched(url)
                    // Nur aktuelle Dateien – sonst tauchen alte Sitzungen wieder auf
                    if files[p] != nil || mtime(url) > scanCutoff, track(url) { dirty = true }
                }
                else if p.hasPrefix(Paths.desktopMeta.path) && p.hasSuffix(".json") { loadDesktopMeta(); dirty = true }
            }
            if dirty { emit() }
        }
    }

    // MARK: Scan

    private var scanCutoff: Date {
        Date().addingTimeInterval(-max(UserDefaults.standard.double(forKey: Prefs.visibleHours), 1) * 3600)
    }

    /// iCloud kann Dateien auslagern („dataless“) – die nicht anfassen, Lesen würde einen Download auslösen.
    private func isLocal(_ url: URL) -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return false }
        return st.st_flags & UInt32(SF_DATALESS) == 0
    }

    private func fullScan(sync: Bool) {
        lastFullScan = Date()
        registryCache = nil
        refreshRoots()
        loadDesktopMeta()
        let fm = FileManager.default
        let cutoff = scanCutoff
        var alive = Set<String>()
        // iCloud lagert ruhende Sitzungsdateien aus („dataless“). Gehört die Sitzung zu einem laufenden Claude-Prozess,
        // im Hintergrund nachladen (Lesen würde blockieren) – FSEvents meldet die Datei danach, sonst verschwinden
        // pausierende Sitzungen aus der Liste.
        let registry = sessionRegistry()
        func usable(_ url: URL) -> Bool {
            if isLocal(url) || files[url.path] != nil { return true }
            let born = created(url.path)
            if registry.ids.contains(url.deletingPathExtension().lastPathComponent)
                || registry.unregistered.contains(where: { born >= $0.addingTimeInterval(-10) && born <= $0.addingTimeInterval(600) }) {
                try? fm.startDownloadingUbiquitousItem(at: url)
            }
            return false
        }
        for (root, _) in roots {
            guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            for dir in dirs where isDir(dir) {
                // Nur Projektordner anfassen, die kürzlich geändert wurden (Ordner-mtime ändert sich bei neuen Dateien,
                // bei laufenden Sitzungen reicht das nicht – deshalb Dateien selbst prüfen, aber billig per Attribut)
                guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]) else { continue }
                for item in items {
                    if item.pathExtension == "jsonl", mtime(item) > cutoff, usable(item) {
                        alive.insert(item.path)
                        track(item)
                    } else if isDir(item) {
                        let sub = item.appendingPathComponent("subagents")
                        guard let agents = try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
                        for a in agents where a.pathExtension == "jsonl" && mtime(a) > Date().addingTimeInterval(-1800) && isLocal(a) {
                            alive.insert(a.path)
                            track(a)
                        }
                    }
                }
            }
        }
        if ProcessInfo.processInfo.environment["AGENTBAR_DEBUG"] != nil { FileHandle.standardError.write("scan roots=\(roots.map(\.0.path)) alive=\(alive.count) files=\(files.count)\n".data(using: .utf8)!) }
        for key in files.keys where !alive.contains(key) { files.removeValue(forKey: key) }
        // Hook-Stände verschwundener Sitzungen vergessen (neue Sitzungen ohne Datei bleiben eine Stunde)
        let live = Set(files.values.map { $0.isSubagent ? ($0.parentId ?? "") : $0.sessionId })
        let stale = Date().addingTimeInterval(-3600)
        hooks = hooks.filter { live.contains($0.key) || $0.value.time > stale }
        emit()
    }

    private func isDir(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private func mtime(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Datei aufnehmen (falls neu) und neue Zeilen lesen. true = etwas hat sich geändert.
    @discardableResult
    private func track(_ url: URL) -> Bool {
        let path = url.path
        let st: FileState
        if let existing = files[path] {
            st = existing
            if st.isSubagent, st.agentType.isEmpty { loadAgentMeta(url, st) }   // .meta.json entsteht manchmal knapp nach der JSONL
        } else {
            guard let (source, projectDir) = classify(url) else { return false }
            st = FileState()
            st.source = source
            st.projectDir = projectDir
            if url.deletingLastPathComponent().lastPathComponent == "subagents" {
                st.isSubagent = true
                st.parentId = url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                st.sessionId = url.deletingPathExtension().lastPathComponent
                loadAgentMeta(url, st)
            } else {
                st.sessionId = url.deletingPathExtension().lastPathComponent
            }
            files[path] = st
        }
        return readNewLines(url, st)
    }

    /// Riesige Protokolle (100 MB+) nur ab den letzten 8 MB lesen – Status und Titel stehen am Ende,
    /// Token-Summen zählen dann ab dort. Gilt auch nach Neuschreiben und bei großen Zuwächsen.
    static let tailLimit: UInt64 = 8_000_000
    static let blockSize = 1 << 20

    private func loadAgentMeta(_ url: URL, _ st: FileState) {
        let meta = url.deletingPathExtension().appendingPathExtension("meta.json")
        if let d = try? Data(contentsOf: meta), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            st.agentType = j["agentType"] as? String ?? ""
            st.agentDescription = j["description"] as? String ?? ""
        }
    }

    private func classify(_ url: URL) -> (SessionSource, String)? {
        let p = url.resolvingSymlinksInPath().path     // /private/tmp ↔ /tmp, iCloud-Symlink usw. einheitlich
        for (root, source) in roots {
            let r = root.resolvingSymlinksInPath().path
            guard p.hasPrefix(r + "/") else { continue }
            let rest = p.dropFirst(r.count + 1)
            guard let dir = rest.split(separator: "/").first else { return nil }
            return (source, String(dir))
        }
        return nil
    }

    // MARK: JSONL

    private func readNewLines(_ url: URL, _ st: FileState) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        if size < st.offset { st.offset = 0; st.skipPartial = false; st.resetTokens() }   // Datei neu geschrieben
        guard size > st.offset else { return false }
        if size - st.offset > Self.tailLimit { st.offset = size - Self.tailLimit; st.skipPartial = true }
        try? fh.seek(toOffset: st.offset)
        var changed = false
        var carry = Data()
        var pos = st.offset
        // Blockweise lesen, damit ein großer Zuwachs nicht auf einmal im Speicher liegt
        while pos < size {
            guard let block = try? fh.read(upToCount: Int(min(UInt64(Self.blockSize), size - pos))), !block.isEmpty else { break }
            pos += UInt64(block.count)
            carry.append(block)
            guard let nl = carry.lastIndex(of: 0x0A) else { continue }
            let complete = carry[carry.startIndex...nl]
            st.offset += UInt64(complete.count)
            for line in complete.split(separator: 0x0A) where !line.isEmpty {
                if st.skipPartial { st.skipPartial = false; continue }   // angeschnittene erste Zeile
                guard jsonlRelevant(line),
                      let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                process(j, st)
                changed = true
            }
            carry.removeSubrange(carry.startIndex...nl)
        }
        return changed
    }

    private func process(_ j: [String: Any], _ st: FileState) {
        guard let type = j["type"] as? String else { return }
        if let cwd = j["cwd"] as? String, !cwd.isEmpty {
            st.cwd = cwd
            if let root = projectRoot(cwd, isFile: false) { st.projectVotes[root, default: 0] += 1 }
        }
        switch type {
        case "ai-title":
            if let t = j["aiTitle"] as? String ?? j["title"] as? String, !t.isEmpty { st.aiTitle = t }
            return
        case "custom-title":
            if let t = j["customTitle"] as? String ?? j["title"] as? String, !t.isEmpty { st.customTitle = t }
            return
        case "permission-mode":
            if let m = j["permissionMode"] as? String { st.mode = m }
            return
        case "assistant", "user", "system":
            break
        default:
            return
        }
        let ts = (j["timestamp"] as? String).flatMap(parseISO8601) ?? Date()
        if ts > st.lastEvent { st.lastEvent = ts }
        if let m = j["permissionMode"] as? String { st.mode = m }

        if type == "system" {
            if (j["level"] as? String) == "error" { st.apiError = true; st.lastType = "system" }
            if (j["subtype"] as? String) == "compact_boundary" {
                // Zusammengefasst: wieder frisch; die Menge davor verrät die Fenstergröße. (Bei Dateien > 8 MB wird nur
                // das Ende gelesen – eine frühere Grenze fehlt dann, das Fenster ergibt sich weiter aus contextMax.)
                if let pre = (j["compactMetadata"] as? [String: Any])?["preTokens"] as? Int { st.contextMax = max(st.contextMax, pre) }
                st.contextUsed = 0
            }
            return
        }

        let msg = j["message"] as? [String: Any] ?? [:]
        let content = msg["content"] as? [[String: Any]] ?? []

        if type == "user" {
            if j["isMeta"] as? Bool == true { return }
            // Slash-Befehle (/model, /mcp …) und !-Befehle erzeugen keine Antwort – nicht als „arbeitet“ werten
            let raw = (msg["content"] as? String) ?? (content.first?["text"] as? String) ?? ""
            if raw.hasPrefix("<command-name>") || raw.hasPrefix("<local-command-") || raw.hasPrefix("<bash-") || raw.hasPrefix("<command-message>") { return }
            st.lastType = "user"
            st.toolPending = false
            st.toolTime = nil
            st.question = nil
            // Werkzeug-Ergebnis: Claude macht mit derselben Aufgabe weiter; neue Eingabe: alte Tätigkeit ist vorbei
            st.afterTool = content.contains { $0["type"] as? String == "tool_result" }
            st.thinking = false
            st.apiError = false
            let texts = content.compactMap { $0["text"] as? String } + [msg["content"] as? String].compactMap { $0 }
            st.interrupted = texts.contains { $0.hasPrefix("[Request interrupted") }
            return
        }

        // assistant
        if j["isApiErrorMessage"] as? Bool == true { st.apiError = true; st.lastType = "assistant"; st.toolPending = false; return }
        if let model = msg["model"] as? String, model != "<synthetic>" { st.model = model }
        if j["isSidechain"] as? Bool != true, (msg["model"] as? String) != "<synthetic>", let u = msg["usage"] as? [String: Any] {
            let ctx = (u["input_tokens"] as? Int ?? 0) + (u["cache_read_input_tokens"] as? Int ?? 0) + (u["cache_creation_input_tokens"] as? Int ?? 0)
            if ctx > 0 { st.contextUsed = ctx; st.contextMax = max(st.contextMax, ctx) }
        }
        if let id = msg["id"] as? String, let u = msg["usage"] as? [String: Any], !st.model.isEmpty {
            let t = TokenTally(usage: u)
            st.setUsage(id, model: Pricing.priceKey(model: st.model, prompt: t.prompt), t)
        }
        let kinds = Set(content.compactMap { $0["type"] as? String })
        st.interrupted = false
        st.apiError = false
        st.lastType = "assistant"
        if kinds == ["thinking"] || kinds == ["redacted_thinking"] {
            st.thinking = true
            st.toolPending = false
            return
        }
        st.thinking = false
        if let text = content.last(where: { $0["type"] as? String == "text" })?["text"] as? String, !text.isEmpty {
            st.lastText = preview(text)
        }
        for item in content where item["type"] as? String == "tool_use" {
            let input = item["input"] as? [String: Any] ?? [:]
            for key in ["file_path", "notebook_path"] {
                if let f = input[key] as? String, let root = projectRoot(f, isFile: true) { st.projectVotes[root, default: 0] += 3 }
            }
        }
        if let tool = content.last(where: { $0["type"] as? String == "tool_use" }) {
            st.toolPending = true
            st.toolName = tool["name"] as? String ?? ""
            let input = tool["input"] as? [String: Any] ?? [:]
            st.toolActivity = describeTool(st.toolName, input)
            st.toolTime = ts
            st.question = st.toolName == "AskUserQuestion" ? questionText(input) : nil
        } else if kinds.contains("text") {
            st.toolPending = false
        }
        if (msg["stop_reason"] as? String) == "tool_use" { st.toolPending = true }
    }

    // MARK: Projektname

    /// Git-Wurzel eines Pfads (sonst der Ordner selbst). Home, ~/.claude, ~/Library und Temp-Ordner zählen nicht –
    /// sonst heißt eine Sitzung nach dem Ordner, in den sie zuletzt kurz gewechselt ist.
    private var rootCache: [String: String?] = [:]
    private func projectRoot(_ path: String, isFile: Bool) -> String? {
        let dir = isFile ? (path as NSString).deletingLastPathComponent : path
        if let hit = rootCache[dir] { return hit }
        let home = NSHomeDirectory()
        let ignored = [home + "/.claude", home + "/Library", "/tmp", "/private", "/var", "/dev"]
        var root: String?
        if dir.hasPrefix(home + "/"), !ignored.contains(where: { dir == $0 || dir.hasPrefix($0 + "/") }) {
            var d = dir
            while d.count > home.count {
                if FileManager.default.fileExists(atPath: d + "/.git") { root = d; break }
                d = (d as NSString).deletingLastPathComponent
            }
            if root == nil { root = dir }
        }
        if rootCache.count > 2000 { rootCache.removeAll() }
        rootCache[dir] = root
        return root
    }

    // MARK: Hooks

    static let rotatedLog = Paths.support.appendingPathComponent("hooks.1.log")

    private func readHooks(skipPartialFirstLine: Bool) {
        if hookOffset > 0, ((try? FileManager.default.attributesOfItem(atPath: Paths.hookLog.path)[.size] as? UInt64) ?? 0) < hookOffset {
            hookOffset = 0     // Datei neu angelegt
        }
        hookOffset = readHookLines(Paths.hookLog, from: hookOffset, skipPartialFirstLine: skipPartialFirstLine)
        // Log klein halten: atomar wegbenennen – Hooks legen sofort eine neue Datei an, Nachzügler, die die alte
        // noch offen hatten, landen in hooks.1.log und werden gleich und nach 2 s nachgelesen, dann erst gelöscht.
        guard hookOffset > 1_000_000, !readOnlyRun, rename(Paths.hookLog.path, Self.rotatedLog.path) == 0 else { return }
        let rest = readHookLines(Self.rotatedLog, from: hookOffset, skipPartialFirstLine: false)
        hookOffset = 0
        queue.asyncAfter(deadline: .now() + 2) { [self] in
            _ = readHookLines(Self.rotatedLog, from: rest, skipPartialFirstLine: false, includePartial: true)
            try? FileManager.default.removeItem(at: Self.rotatedLog)
            emit()
        }
    }

    /// Liest vollständige Zeilen ab `offset` und gibt die neue Position zurück.
    private func readHookLines(_ url: URL, from offset: UInt64, skipPartialFirstLine: Bool, includePartial: Bool = false) -> UInt64 {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return offset }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        guard size > offset else { return offset }
        try? fh.seek(toOffset: offset)
        guard var data = try? fh.readToEnd() else { return offset }
        if !includePartial {
            guard let nl = data.lastIndex(of: 0x0A) else { return offset }
            data = data[data.startIndex...nl]
        }
        var lines = data.split(separator: 0x0A)
        if skipPartialFirstLine, !lines.isEmpty { lines.removeFirst() }
        processHookLines(lines)
        return offset + UInt64(data.count)
    }

    private func processHookLines(_ lines: [Data]) {
        for line in lines {
            // Format: <epoch>\t<bundle-id>\t<tty>\t[<pid>\t]<json, evtl. auf 4 KB gekürzt>
            let parts = line.split(separator: 0x09, maxSplits: 4, omittingEmptySubsequences: false)
            guard parts.count >= 4, let epoch = Double(String(decoding: parts[0], as: UTF8.self)) else { continue }
            let hasPid = parts.count == 5
            let payload = String(decoding: parts[hasPid ? 4 : 3], as: UTF8.self)
            let j = (try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any]) ?? Hooks.looseFields(payload)
            guard let sid = j["session_id"] as? String, let event = j["hook_event_name"] as? String else { continue }
            var h = hooks[sid] ?? HookState()
            let time = Date(timeIntervalSince1970: epoch)
            if time < h.time { continue }
            h.time = time
            h.event = event
            let bundle = String(decoding: parts[1], as: UTF8.self)
            let tty = String(decoding: parts[2], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            // Nur plausible Werte übernehmen – das tty landet später in einem AppleScript
            if bundle.range(of: #"^[A-Za-z0-9.-]{1,255}$"#, options: .regularExpression) != nil { h.bundle = bundle }
            if tty.range(of: #"^(/dev/)?ttys?[0-9]{1,4}$"#, options: .regularExpression) != nil { h.tty = tty }
            if hasPid, let pid = Int32(String(decoding: parts[3], as: UTF8.self)), pid > 1 { h.pid = pid }
            h.childBaseline = nil
            if let cwd = j["cwd"] as? String { h.cwd = cwd }
            h.ended = event == "SessionEnd"
            if event == "Notification" {
                h.notification = (j["notification_type"] as? String) ?? ((j["message"] as? String)?.lowercased().contains("permission") == true ? "permission_prompt" : "")
            } else {
                h.notification = ""
            }
            h.tool = event == "PreToolUse" ? (j["tool_name"] as? String ?? "") : ""
            if event == "PreToolUse" { h.lastTool = h.tool }
            if event == "PreToolUse", let tool = j["tool_name"] as? String {
                // Seit dem schlanken Hook stehen file_path/description direkt auf oberster Ebene
                h.activity = describeTool(tool, (j["tool_input"] as? [String: Any]) ?? j)
            } else if event == "UserPromptSubmit" {
                h.activity = L("Denkt nach …", "Thinking…")
                h.lastTool = "thinking"
            }
            hooks[sid] = h
            // Beendet: nur noch die Summen behalten
            if h.ended { for st in files.values where st.sessionId == sid || st.parentId == sid { st.trim() } }
        }
    }

    /// Läuft der Claude-Prozess noch? (Sitzungen ohne SessionEnd, z. B. Terminal hart geschlossen)
    private func alive(_ pid: pid_t) -> Bool { pid <= 1 || kill(pid, 0) == 0 || errno != ESRCH }

    /// Claude Code (ab ~2.1) meldet jeden laufenden Terminal-Prozess in ~/.claude/sessions/<pid>.json an und
    /// löscht die Datei beim Beenden. `complete` nur, wenn jede Datei lesbar ist; `unregistered` = Startzeiten
    /// lokaler claude-Prozesse ohne Anmeldung (ältere Versionen). `bridged` = Sitzungen mit Remote Control (`bridgeSessionId`).
    private func sessionRegistry() -> (ids: Set<String>, complete: Bool, unregistered: [Date], bridged: Set<String>) {
        // emit() runs up to 4 times a second while sessions write; listing and stat-ing ~/.claude/sessions each time
        // was about an eighth of the CPU. A start or end shows up at most 2 s later.
        let now = Date()
        if let c = registryCache, now.timeIntervalSince(c.time) < 2 { return c.result }
        let result = readSessionRegistry(now)
        registryCache = (now, result)
        return result
    }
    private var registryCache: (time: Date, result: (ids: Set<String>, complete: Bool, unregistered: [Date], bridged: Set<String>))?

    private func readSessionRegistry(_ now: Date) -> (ids: Set<String>, complete: Bool, unregistered: [Date], bridged: Set<String>) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: Paths.claudeSessions, includingPropertiesForKeys: [.contentModificationDateKey]) else { return ([], false, [], []) }
        var seen: [pid_t: (stamp: Date, sid: String, bridged: Bool, started: Double, cwd: String?)] = [:]
        var pids = Set<pid_t>(), complete = true
        for f in items where f.pathExtension == "json" {
            guard let pid = pid_t(f.deletingPathExtension().lastPathComponent) else { continue }
            pids.insert(pid)
            let stamp = mtime(f)
            // Unveränderte Anmeldung nicht neu lesen
            if let old = registryEntries[pid], old.stamp == stamp { seen[pid] = old; continue }
            if isLocal(f), let d = try? Data(contentsOf: f),
               let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let sid = j["sessionId"] as? String {
                seen[pid] = (stamp, sid, (j["bridgeSessionId"] as? String)?.isEmpty == false, (j["startedAt"] as? Double ?? 0) / 1000, j["cwd"] as? String)
            } else if let old = registryEntries[pid] {
                // iCloud hat die Datei ausgelagert – letzte bekannte Sitzung nehmen, im Hintergrund nachladen
                seen[pid] = old
                try? fm.startDownloadingUbiquitousItem(at: f)
            } else {
                complete = false
                try? fm.startDownloadingUbiquitousItem(at: f)
            }
        }
        registryEntries = seen
        terminals = terminals.filter { seen[$0.key] != nil }
        let bridged = Set(seen.values.filter(\.bridged).map(\.sid))
        // Prozessliste (alle PIDs, Pfade, Eltern) ist teuer: nur alle 15 s oder wenn sich die Anmeldungen ändern
        if let c = procCache, c.registered == pids, now.timeIntervalSince(c.time) < 15 {
            return (Set(seen.values.map(\.sid)), complete, c.unregistered, bridged)
        }
        let unregistered = claudePids().filter { !pids.contains($0) }.compactMap(processStart)
        procCache = (now, pids, unregistered)
        return (Set(seen.values.map(\.sid)), complete, unregistered, bridged)
    }

    /// Nicht angemeldete Sitzungen, die noch laufen dürften: je alter Prozess die eine Sitzung, deren Datei kurz nach
    /// dem Prozessstart angelegt wurde. Passt das nicht eindeutig (z. B. --resume, /clear) → nil = alle behalten.
    private func unregisteredOwners(_ starts: [Date], _ candidates: [String: Date]) -> Set<String>? {
        var keep = Set<String>()
        for start in starts {
            let hits = candidates.filter { $0.value >= start.addingTimeInterval(-10) && $0.value <= start.addingTimeInterval(600) }
            guard hits.count == 1, let sid = hits.first?.key else { return nil }
            keep.insert(sid)
        }
        return keep
    }

    private func processStart(_ pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
    }

    private func created(_ path: String) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: path)[.creationDate] as? Date) ?? .distantPast
    }

    private func claudePids() -> [pid_t] {
        var buf = [pid_t](repeating: 0, count: 4096)
        let n = Int(proc_listallpids(&buf, Int32(buf.count * MemoryLayout<pid_t>.size)))
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        // Native Installation: …/claude/versions/<version>; sonst heißt das Programm selbst „claude“
        let all = Set(buf.prefix(max(0, n)).filter { pid in
            guard pid > 1, proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
            let p = String(cString: path)
            return p.contains("/claude/versions/") || (p as NSString).lastPathComponent == "claude"
        })
        // Hilfsprozesse, die Claude aus demselben Programm startet (auch über eine Shell dazwischen, z. B. während
        // eines Befehls), sind keine Sitzungen
        func parent(_ pid: pid_t) -> pid_t? {
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return nil }
            return pid_t(info.pbi_ppid)
        }
        return all.filter { pid in
            var p = parent(pid)
            for _ in 0..<12 {
                guard let q = p, q > 1 else { return true }
                if all.contains(q) { return false }
                p = parent(q)
            }
            return true
        }
    }

    /// App and tty of a registered Claude process. The pid is only trusted if the process started when the
    /// registration says (a shared ~/.claude can hold another Mac's pids, and pids get reused).
    private func terminal(_ pid: pid_t) -> (bundle: String?, tty: String?)? {
        guard let started = registryEntries[pid]?.started, started > 0 else { return nil }
        // Cache per pid and start time: a reused pid with a new registration is looked up again
        if let t = terminals[pid], t.started == started { return (t.bundle, t.tty) }
        guard let start = TerminalProcess.startTime(of: pid), abs(start.timeIntervalSince1970 - started) < 30 else { return nil }
        let t = (started: started, bundle: TerminalProcess.hostApp(of: pid), tty: TerminalProcess.tty(of: pid))
        terminals[pid] = t
        return (t.bundle, t.tty)
    }

    private func childCount(_ pid: pid_t) -> Int {
        guard pid > 1 else { return 0 }
        var buf = [pid_t](repeating: 0, count: 256)
        let n = proc_listchildpids(pid, &buf, Int32(buf.count * MemoryLayout<pid_t>.size))
        return max(0, Int(n))
    }

    // MARK: Status

    private func heuristicStatus(_ st: FileState, now: Date, hooksActive: Bool) -> AgentStatus {
        let age = now.timeIntervalSince(st.lastEvent)
        if st.apiError { return age > 300 ? .idle : .error }
        if st.interrupted || (st.lastType == "assistant" && !st.toolPending && !st.thinking) { return age > 300 ? .idle : .done }
        if st.toolPending, let t = st.toolTime {
            let since = now.timeIntervalSince(t)
            // Rückfragen warten, bis du antwortest (aber nicht ewig – nach 2 Std. ist die Sitzung wohl verlassen)
            if Self.askTools.contains(st.toolName) { return since > 7200 ? .idle : (since > 2 ? .waiting : .working) }
            if !hooksActive, !autoApproved(st.toolName, mode: st.mode), since > 8, age > 8 { return .waiting }
            // Laufendes Werkzeug (Build, Tests …) bis 30 Min. als „arbeitet“ werten
            return age > 1800 ? .idle : .working
        }
        return age > 300 ? .idle : .working
    }

    static let askTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    /// Claude-Modelle ab Generation 5 (z. B. claude-opus-5-5, claude-fable-5-1) laufen in Claude Code standardmäßig mit 1 Mio. Token.
    static func millionByDefault(_ model: String) -> Bool {
        let parts = model.split(separator: "-")
        guard parts.count >= 3, parts[0] == "claude", let major = Int(parts[2]) else { return false }
        return major >= 5
    }

    private func autoApproved(_ tool: String, mode: String) -> Bool {
        let safe: Set<String> = ["Read", "Glob", "Grep", "Agent", "Task", "TodoWrite", "LS", "ToolSearch", "Skill",
                                 "WebSearch", "BashOutput", "KillShell", "TaskOutput"]
        if safe.contains(tool) { return true }
        // Freigaben aus settings.json: "WebFetch", "mcp__server", "mcp__server__tool"; Bash(...)-Muster lassen sich ohne Befehl nicht prüfen
        if allowed.contains(where: { $0 == tool || (tool.hasPrefix("mcp__") && tool.hasPrefix($0 + "__")) || ($0.hasPrefix(tool + "(") && tool != "Bash") }) { return true }
        switch mode {
        case "auto", "bypassPermissions": return true
        case "acceptEdits": return ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(tool)
        default: return false
        }
    }

    private func emit() {
        let now = Date()
        var mains: [String: FileState] = [:]
        var mainPaths: [String: String] = [:]
        var subs: [String: [FileState]] = [:]
        for (path, st) in files {
            if st.isSubagent { if let p = st.parentId { subs[p, default: []].append(st) } }
            else { mains[st.sessionId] = st; mainPaths[st.sessionId] = path }
        }
        var out: [AgentSession] = []
        let registry = sessionRegistry()
        // Terminal-Sitzung ohne Anmeldung → Prozess beendet, außer ein alter (nicht anmeldender) Prozess gehört dazu
        var unregisteredKeep: Set<String>? = []
        if registry.complete, !registry.unregistered.isEmpty {
            var candidates: [String: Date] = [:]
            for (sid, st) in mains where st.source == .cli && !registry.ids.contains(sid) { candidates[sid] = created(mainPaths[sid] ?? "") }
            unregisteredKeep = unregisteredOwners(registry.unregistered, candidates)
        }
        if ProcessInfo.processInfo.environment["AGENTBAR_DEBUG"] != nil {
            FileHandle.standardError.write("registry ids=\(registry.ids.count) complete=\(registry.complete) unregistered=\(registry.unregistered) keep=\(String(describing: unregisteredKeep))\n".data(using: .utf8)!)
        }
        var registeredPid: [String: pid_t] = [:]
        var launchDir: [String: String] = [:]
        // Several registrations for one session (a stale file after a crash, --resume twice): the newest wins
        for (pid, e) in registryEntries.sorted(by: { $0.value.started < $1.value.started }) {
            registeredPid[e.sid] = pid
            if let c = e.cwd { launchDir[e.sid] = c }
        }
        for (sid, st) in mains {
            let h = hooks[sid]
            if h?.ended == true { continue }
            if let pid = h?.pid, !alive(pid) { continue }
            if st.source == .cli, registry.complete, let keep = unregisteredKeep, !registry.ids.contains(sid), !keep.contains(sid),
               now.timeIntervalSince(st.lastEvent) > 30 { continue }   // kurze Schonfrist für den Start
            let hooksActive = h != nil
            var status = heuristicStatus(st, now: now, hooksActive: hooksActive)
            // Nach einem Werkzeug-Ergebnis bleibt die letzte Tätigkeit stehen, bis Claude die nächste beginnt
            var activity = st.thinking ? L("Denkt nach …", "Thinking…") : (st.toolPending || st.afterTool ? st.toolActivity : "")
            var tool = st.thinking ? "thinking" : (st.toolPending || st.afterTool ? st.toolName : "")
            if let h, h.time.addingTimeInterval(1.5) >= st.lastEvent {
                // Hook ist das jüngste Signal → genauer als die Schätzung
                let hookAge = now.timeIntervalSince(h.time)
                switch h.event {
                case "Notification" where h.notification == "permission_prompt", "PermissionRequest":
                    // Nach „Erlauben“ meldet sich Claude erst beim Ende des Werkzeugs. Startet der Befehl einen
                    // neuen Kindprozess (z. B. ein Build), ist die Freigabe erteilt → arbeitet.
                    let kids = childCount(h.pid)
                    let baseline = h.childBaseline ?? kids
                    if h.childBaseline == nil { hooks[sid]?.childBaseline = kids }
                    status = (h.pid > 1 && kids > baseline) ? .working : .waiting
                    if !h.activity.isEmpty { activity = h.activity }
                case "Notification" where h.notification == "idle_prompt", "Stop", "SessionStart":
                    status = hookAge > 300 ? .idle : .done
                case "StopFailure":
                    status = .error
                case "Notification":
                    break
                default:
                    status = hookAge > 1800 ? .idle : .working
                    if h.event == "PreToolUse" { activity = h.activity; tool = h.tool }
                    if h.event == "UserPromptSubmit" { activity = h.activity; tool = "thinking" }
                    if h.event == "PostToolUse", !h.activity.isEmpty, !st.thinking { activity = h.activity; tool = h.lastTool }
                    if h.event == "PreToolUse", Self.askTools.contains(h.tool) { status = .waiting }
                }
            }
            if status != .working && status != .waiting { activity = "" }
            if status == .working && activity.isEmpty { activity = L("Arbeitet …", "Working…") }

            let helpers = (subs[sid] ?? []).map { a -> SubAgent in
                let age = now.timeIntervalSince(a.lastEvent)
                let finished = a.lastType == "assistant" && !a.toolPending && !a.thinking
                // Läuft noch ein Werkzeug (Build, Tests, langer Befehl), gilt wie bei Hauptsitzungen eine halbe Stunde
                // ohne neue Zeile als Arbeit, sonst 3 Min. SubagentStop aus den Hooks trägt nur die session_id des
                // Elternteils und lässt sich keinem einzelnen Helfer zuordnen, deshalb hier nur die Frist.
                let limit: TimeInterval = a.toolPending ? 1800 : 180
                let working = !finished && age < limit
                return SubAgent(id: a.sessionId, type: a.agentType.isEmpty ? L("Helfer", "Helper") : a.agentType,
                                description: a.agentDescription, working: working,
                                activity: working ? (a.thinking ? L("Denkt nach …", "Thinking…") : a.toolActivity) : L("Fertig", "Done"),
                                lastActivity: a.lastEvent)
            }
            .filter { $0.working || now.timeIntervalSince($0.lastActivity) < 600 }
            .sorted { $0.lastActivity > $1.lastActivity }
            // Wartet die Hauptsitzung nur auf ihre Helfer, gilt sie als arbeitend – auch mit Hooks. Hintergrund-Helfer
            // laufen weiter, nachdem die Hauptsitzung schon andere Werkzeuge benutzt und ihren Zug beendet hat
            // (sonst landet sie nach 5 Min. auf dem Sofa, obwohl ihr Helfer arbeitet).
            let delegating = ["Agent", "Task"].contains(tool) || ["SubagentStart", "SubagentStop"].contains(h?.event ?? "")
            if helpers.contains(where: \.working),
               status == .done || status == .idle || (status == .working && delegating) {
                status = .working
                let n = helpers.filter(\.working).count
                activity = L("Wartet auf \(n) Helfer", n == 1 ? "Waiting for 1 helper" : "Waiting for \(n) helpers")
                tool = "Agent"
            }

            var source = st.source
            var title = st.customTitle ?? st.aiTitle
            if let meta = desktopMeta[sid] {
                if meta.open { source = .desktop }
                if title == nil, !meta.title.isEmpty { title = meta.title }
            }
            var tokens = st.tokens
            // Without hooks the terminal comes from the process tree (only for terminal sessions)
            // terminal() also proves that the registered process runs on this Mac (start time matches)
            let proc = registeredPid[sid].flatMap(terminal)
            let fallback = source == .cli && (h?.bundle == nil || h?.tty == nil) ? proc : nil
            for a in subs[sid] ?? [] { for (m, t) in a.tokens { tokens[m, default: TokenTally()] = tokens[m, default: TokenTally()] + t } }

            out.append(AgentSession(
                id: sid, source: source,
                cwd: st.chosenProject() ?? st.cwd ?? h?.cwd ?? decodeProjectDir(st.projectDir),
                title: title, model: st.model, permissionMode: st.mode, status: status, activity: activity, tool: tool,
                lastText: st.lastText, lastActivity: max(st.lastEvent, h?.time ?? .distantPast),
                tokens: tokens, subagents: helpers, hostBundle: h?.bundle, tty: h?.tty ?? fallback?.tty, usesHooks: hooksActive,
                contextUsed: st.contextUsed,
                contextWindow: st.contextMax > 0 ? (st.contextMax > 200_000 || Self.millionByDefault(st.model)
                                                    || millionFamily.map { st.model.contains($0) } == true ? 1_000_000 : 200_000) : 0,
                question: status == .waiting ? st.question : nil, remoteControl: registry.bridged.contains(sid),
                terminalBundle: h?.bundle == nil ? fallback?.bundle : nil, launchDir: launchDir[sid] ?? h?.cwd,
                verifiedLocal: proc != nil))
        }
        out.sort { a, b in
            let ra = a.status == .idle ? 1 : 0, rb = b.status == .idle ? 1 : 0
            return ra != rb ? ra < rb : a.lastActivity > b.lastActivity
        }
        publish?(out, !hooks.isEmpty)
        busy = out.contains { $0.status == .working || $0.status == .waiting || $0.workingHelpers > 0 }
        scheduleTick()
    }

    // MARK: Claude-App-Metadaten

    private func loadDesktopMeta() {
        let fm = FileManager.default
        var meta: [String: (title: String, open: Bool)] = [:]
        for user in (try? fm.contentsOfDirectory(at: Paths.desktopMeta, includingPropertiesForKeys: nil)) ?? [] {
            for win in (try? fm.contentsOfDirectory(at: user, includingPropertiesForKeys: nil)) ?? [] {
                for f in (try? fm.contentsOfDirectory(at: win, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
                    guard let d = try? Data(contentsOf: f),
                          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                          let id = j["cliSessionId"] as? String else { continue }
                    let open = !(j["isArchived"] as? Bool ?? true)
                    if meta[id] == nil || open { meta[id] = (j["title"] as? String ?? "", open) }
                }
            }
        }
        desktopMeta = meta
    }

    private func coworkRoots() -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for user in (try? fm.contentsOfDirectory(at: Paths.coworkRoot, includingPropertiesForKeys: nil)) ?? [] where user.hasDirectoryPath {
            for sess in (try? fm.contentsOfDirectory(at: user, includingPropertiesForKeys: nil)) ?? [] where sess.hasDirectoryPath {
                for local in (try? fm.contentsOfDirectory(at: sess, includingPropertiesForKeys: nil)) ?? [] where local.hasDirectoryPath {
                    let candidates = local.lastPathComponent == "agent"
                        ? ((try? fm.contentsOfDirectory(at: local, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("local_") }
                        : (local.lastPathComponent.hasPrefix("local_") ? [local] : [])
                    for c in candidates {
                        let p = c.appendingPathComponent(".claude/projects")
                        if fm.fileExists(atPath: p.path) { out.append(p) }
                    }
                }
            }
        }
        return out
    }
}

// MARK: - Hilfsfunktionen

private let isoFrac = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
private let isoPlain = Date.ISO8601FormatStyle()

/// ISO 8601 timestamp with or without fractional seconds ("2026-10-17T12:00:00.123Z", "2026-10-17T12:00:00Z").
/// Shared by session logs, stats and the quota response. FormatStyle instead of ISO8601DateFormatter: the old
/// formatter took about 1 ms per call on macOS 26 (every JSONL line, twice), FormatStyle under 1 µs.
func parseISO8601(_ s: String) -> Date? { (try? isoFrac.parse(s)) ?? (try? isoPlain.parse(s)) }

/// "-Users-name-projekt" → "/Users/name/projekt" (verlustbehaftet, nur Notlösung ohne cwd)
private func decodeProjectDir(_ dir: String) -> String { dir.replacingOccurrences(of: "-", with: "/") }

/// Schnelle Vorauswahl per Byte-Suche: nur Zeilen der Typen, die der Monitor auswertet, kommen in den JSON-Parser
/// (Anhänge, Datei-Snapshots usw. sind oft groß und hier egal).
private let jsonlNeedles: [Data] = ["assistant", "user", "system", "ai-title", "custom-title", "permission-mode"]
    .map { Data("\"type\":\"\($0)\"".utf8) }
private func jsonlRelevant(_ line: Data) -> Bool { jsonlNeedles.contains { line.range(of: $0) != nil } }

/// Erste Frage eines AskUserQuestion-Aufrufs (gekürzt).
private func questionText(_ input: [String: Any]) -> String? {
    let q = ((input["questions"] as? [[String: Any]])?.first?["question"] as? String) ?? (input["question"] as? String)
    guard let q, !q.isEmpty else { return nil }
    let flat = q.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    return flat.count > 200 ? String(flat.prefix(199)) + "…" : flat
}

private func preview(_ text: String) -> String {
    let flat = text.replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        .replacingOccurrences(of: "#", with: "")
    return String(flat.trimmingCharacters(in: .whitespaces).prefix(240))
}

/// Macht aus einem Werkzeug-Aufruf einen kurzen deutschen Satz.
func describeTool(_ name: String, _ input: [String: Any]) -> String {
    func file(_ key: String = "file_path") -> String {
        (input[key] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
    }
    switch name {
    case "Bash":
        if let d = input["description"] as? String, !d.isEmpty { return d }
        let cmd = (input["command"] as? String ?? "").split(separator: "\n").first.map(String.init) ?? ""
        return cmd.isEmpty ? "Terminal" : "Terminal: " + String(cmd.prefix(40))
    case "Edit", "MultiEdit": return L("Bearbeitet \(file())", "Editing \(file())")
    case "Write": return L("Schreibt \(file())", "Writing \(file())")
    case "Read": return L("Liest \(file())", "Reading \(file())")
    case "NotebookEdit": return L("Bearbeitet \(file("notebook_path"))", "Editing \(file("notebook_path"))")
    case "Grep", "Glob": return L("Durchsucht Code", "Searching code")
    case "WebFetch", "WebSearch": return L("Recherchiert im Web", "Researching the web")
    case "Agent", "Task":
        let t = input["subagent_type"] as? String ?? ""
        return t.isEmpty ? L("Delegiert an Helfer", "Delegating to a helper") : L("Delegiert an \(t)", "Delegating to \(t)")
    case "TodoWrite": return L("Plant nächste Schritte", "Planning next steps")
    case "Skill": return L("Lädt Skill", "Loading skill") + " \(input["skill"] as? String ?? "")"
    case "AskUserQuestion": return L("Hat eine Frage", "Has a question")
    case "ExitPlanMode": return L("Plan fertig", "Plan ready")
    default:
        if name.hasPrefix("mcp__") {
            let parts = name.components(separatedBy: "__")
            let server = parts.count > 1 ? parts[1].replacingOccurrences(of: "claude_ai_", with: "") : "MCP"
            return L("Nutzt \(server)", "Using \(server)")
        }
        return name
    }
}

#if SNAPSHOT
extension SessionMonitor {
    func inject(_ list: [AgentSession]) { visibleCache = nil; sessions = list }
}
#endif
