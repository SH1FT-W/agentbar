import Foundation
import SwiftUI

// MARK: - Status

enum AgentStatus: Int, Comparable {
    case waiting    // braucht dich (Freigabe/Frage)
    case error
    case working
    case done       // Antwort fertig, wartet auf deine nächste Eingabe
    case idle       // länger nichts passiert

    static func < (a: AgentStatus, b: AgentStatus) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .waiting: return L("Braucht dich", "Needs you")
        case .error: return L("Fehler", "Error")
        case .working: return L("Arbeitet", "Working")
        case .done: return L("Fertig", "Done")
        case .idle: return L("Pause", "Idle")
        }
    }

    var symbol: String {
        switch self {
        case .waiting: return "hand.raised.fill"
        case .error: return "exclamationmark"
        case .working: return "ellipsis"
        case .done: return "checkmark"
        case .idle: return "moon.zzz.fill"
        }
    }

    var color: Color {
        switch self {
        case .waiting: return Color(nsColor: .systemOrange)
        case .error: return Color(nsColor: .systemRed)
        case .working: return .accentColor
        case .done: return Color(nsColor: .systemGreen)
        case .idle: return Color.primary.opacity(0.12)
        }
    }

    var glyph: Color { self == .idle ? .primary : .white }
}

enum SessionSource: String {
    case cli, desktop, cowork, xcode

    var label: String {
        switch self {
        case .cli: return "Terminal"
        case .desktop: return L("Claude-App", "Claude app")
        case .cowork: return "Cowork"
        case .xcode: return "Xcode"
        }
    }
}

// MARK: - Tokens & Kosten

struct TokenTally: Equatable {
    var input = 0, cacheWrite = 0, cacheRead = 0, output = 0
    /// Part of `cacheWrite` that went to the 1-hour cache (costs more than the 5-minute one)
    var cacheWrite1h = 0
    var total: Int { input + cacheWrite + cacheRead + output }

    init(input: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0, output: Int = 0, cacheWrite1h: Int = 0) {
        self.input = input; self.cacheWrite = cacheWrite; self.cacheRead = cacheRead; self.output = output
        self.cacheWrite1h = cacheWrite1h
    }

    /// From the `usage` object of a session log line.
    init(usage u: [String: Any]) {
        self.init(input: u["input_tokens"] as? Int ?? 0, cacheWrite: u["cache_creation_input_tokens"] as? Int ?? 0,
                  cacheRead: u["cache_read_input_tokens"] as? Int ?? 0, output: u["output_tokens"] as? Int ?? 0,
                  cacheWrite1h: (u["cache_creation"] as? [String: Any])?["ephemeral_1h_input_tokens"] as? Int ?? 0)
    }

    /// Tokens sent with one request (input plus everything read from or written to the cache).
    var prompt: Int { input + cacheWrite + cacheRead }

    static func - (a: TokenTally, b: TokenTally) -> TokenTally {
        TokenTally(input: a.input - b.input, cacheWrite: a.cacheWrite - b.cacheWrite,
                   cacheRead: a.cacheRead - b.cacheRead, output: a.output - b.output, cacheWrite1h: a.cacheWrite1h - b.cacheWrite1h)
    }
    static func + (a: TokenTally, b: TokenTally) -> TokenTally {
        TokenTally(input: a.input + b.input, cacheWrite: a.cacheWrite + b.cacheWrite,
                   cacheRead: a.cacheRead + b.cacheRead, output: a.output + b.output, cacheWrite1h: a.cacheWrite1h + b.cacheWrite1h)
    }
}

/// API list prices (USD per million tokens, platform.claude.com/docs/en/about-claude/pricing, December 2026).
/// Known models only; unknown ones show no cost instead of a guess. Cache writes cost 125 % of the input price
/// (200 % in the 1-hour cache, which Claude Code uses a lot), cache reads 10 %, 5 % or 2.5 % depending on the model.
/// Cache reads are by far the largest share of the tokens, so their rate decides the total.
enum Pricing {
    /// First match wins: exact versions before their family.
    private static let table: [(match: String, input: Double, output: Double, cacheRead: Double)] = [
        ("fable-5-2", 8, 40, 0.025), ("mythos-5-2", 8, 40, 0.025),
        ("fable-5-1", 10, 50, 0.025), ("mythos-5-1", 10, 50, 0.025),
        ("fable", 10, 50, 0.1), ("mythos", 10, 50, 0.1),
        ("opus-5-6", 4, 20, 0.05), ("opus-5-5", 4, 20, 0.05), ("opus-5", 5, 25, 0.1),
        ("opus-4-0", 15, 75, 0.1), ("opus-4-1", 15, 75, 0.1), ("claude-opus-4-2", 15, 75, 0.1),
        ("opus-4", 5, 25, 0.1),              // Opus 4.5 and newer
        ("sonnet-5-6", 2, 10, 0.05), ("sonnet-5-5", 2, 10, 0.05), ("sonnet-5", 2, 10, 0.1),
        ("sonnet", 3, 15, 0.1),
        ("haiku-5-5" + longPrompt, 0.5, 2.5, 0.1), ("haiku-5-5", 0.1, 0.5, 0.1),
        ("haiku-4", 1, 5, 0.1), ("haiku", 0.8, 4, 0.1),
    ]
    private static let longPrompt = "-long"

    /// Key under which a request's tokens are summed up for its price. Haiku 5.5 charges five times as much for
    /// requests with a prompt over 100,000 tokens, so those are kept apart; every other model has one price.
    static func priceKey(model: String, prompt: Int) -> String {
        prompt > 100_000 && model.lowercased().contains("haiku-5-5") ? model + longPrompt : model
    }

    static func cost(model: String, _ t: TokenTally) -> Double? {
        // A date suffix would separate version and marker ("haiku-5-5-20261007-long")
        var m = model.lowercased()
        if m.hasSuffix(longPrompt) { m = m.contains("haiku-5-5") ? "haiku-5-5" + longPrompt : String(m.dropLast(longPrompt.count)) }
        guard let p = table.first(where: { m.contains($0.match) }) else { return nil }
        let i = p.input / 1_000_000, o = p.output / 1_000_000
        return Double(t.input) * i + Double(t.cacheWrite - t.cacheWrite1h) * i * 1.25 + Double(t.cacheWrite1h) * i * 2
            + Double(t.cacheRead) * i * p.cacheRead + Double(t.output) * o
    }
}

func shortModel(_ model: String) -> String {
    let m = model.lowercased()
    for name in ["fable", "mythos", "opus", "sonnet", "haiku"] where m.contains(name) {
        // "claude-opus-5-5" → "Opus 5.5"
        let parts = m.components(separatedBy: "-").filter { Int($0) != nil && $0.count <= 2 }
        let version = parts.prefix(2).joined(separator: ".")
        return name.capitalized + (version.isEmpty ? "" : " \(version)")
    }
    return model.isEmpty ? "" : model
}

func modeLabel(_ mode: String) -> String? {
    switch mode {
    case "auto": return "Auto"
    case "acceptEdits": return "Edits OK"
    case "plan": return "Plan"
    case "bypassPermissions": return L("Ohne Rückfrage", "No prompts")
    default: return nil
    }
}

// MARK: - Sitzung (für die Oberfläche)

struct SubAgent: Identifiable, Equatable {
    let id: String
    var type: String
    var description: String
    var working: Bool
    var activity: String
    var lastActivity: Date
}

struct AgentSession: Identifiable, Equatable {
    let id: String
    var source: SessionSource
    var cwd: String
    var title: String?
    var model: String
    var permissionMode: String
    var status: AgentStatus
    var activity: String          // "Bearbeitet App.swift", "Denkt nach …"
    var tool: String              // Werkzeugname des laufenden Schritts ("Bash", "Edit", …) – für das Symbol im Büro
    var lastText: String          // letzte Antwort (Vorschau)
    var lastActivity: Date
    var tokens: [String: TokenTally]
    var subagents: [SubAgent]
    var hostBundle: String?       // App, in der die Sitzung läuft (aus den Hooks)
    var tty: String?
    var usesHooks: Bool
    var contextUsed = 0           // Token im Kontext (letzte Antwort der Hauptkette)
    var contextWindow = 0         // 200k oder 1M (abgeleitet), 0 = unbekannt
    var device: String?           // Name des anderen Macs, nil = läuft auf diesem Mac
    var deviceIsLaptop = false
    var question: String? = nil   // Fragetext, solange die Sitzung auf eine Antwort (AskUserQuestion) wartet
    var remoteControl = false     // per Remote Control mit claude.ai/der Claude-App auf dem Handy verbunden
    /// Terminal app found in the process tree when no hook reported one
    var terminalBundle: String? = nil
    /// Folder the Claude process started in (registration or hook) – what a terminal reports as its directory
    var launchDir: String? = nil
    /// The registered Claude process runs on this Mac (pid alive with the registered start time). Proof without hooks
    /// that a session in a shared ~/.claude is ours and not another Mac's mirror.
    var verifiedLocal = false

    /// App that shows this session: the hook's report, else the process tree
    var terminalApp: String? { hostBundle ?? terminalBundle }

    var deviceSymbol: String { deviceIsLaptop ? "laptopcomputer" : "desktopcomputer" }

    var contextWindowText: String { contextWindow >= 1_000_000 ? L("1 Mio.", "1M") : "\(contextWindow / 1000)k" }

    /// Kontext-Füllstand 0…1, nil ohne Daten.
    var contextFill: Double? {
        guard contextWindow > 0 else { return nil }   // 0 % direkt nach dem Zusammenfassen
        return min(1, Double(contextUsed) / Double(contextWindow))
    }

    var project: String {
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return name == NSUserName() ? "Home" : name
    }
    /// Kurzname fürs Büro: Projektordner, ohne Projekt (nur im Home-Ordner) der gekürzte Sitzungstitel.
    var label: String {
        guard project == "Home", let t = title?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return project }
        var out = ""
        for w in t.split(separator: " ") {
            let next = out.isEmpty ? String(w) : out + " " + w
            if next.count > 20 { break }
            out = next
        }
        if out.isEmpty { return String(t.prefix(19)) + "…" }
        return out.count < t.count ? out + "…" : out
    }
    var displayName: String {
        if let t = title, !t.isEmpty { return t }
        return project
    }
    var totalTokens: Int { tokens.values.reduce(0) { $0 + $1.total } }
    var cost: Double? {
        let c = tokens.compactMap { Pricing.cost(model: $0.key, $0.value) }
        return c.isEmpty ? nil : c.reduce(0, +)
    }
    var workingHelpers: Int { subagents.filter(\.working).count }
    /// Kontext fast voll (≥ 85 %) – Warnung in Zeile, Büro und Mitteilung.
    var contextWarning: Bool { (contextFill ?? 0) >= 0.85 }

    /// Fertiger Text, worauf eine wartende Sitzung wartet – ohne weiteres Präfix anzeigen.
    /// „Frage: <Text>“ bei AskUserQuestion, „Plan prüfen“ bei ExitPlanMode, sonst „Freigabe: <Tätigkeit>“. nil, wenn nicht wartend.
    var waitingReason: String? {
        guard status == .waiting else { return nil }
        if let q = question, !q.isEmpty { return L("Frage", "Question") + ": " + q }
        switch tool {
        case "AskUserQuestion": return L("Hat eine Frage", "Has a question")
        case "ExitPlanMode": return L("Plan prüfen", "Review the plan")
        default:
            let what = activity.isEmpty ? tool : activity
            return what.isEmpty ? L("Wartet auf deine Freigabe", "Waiting for your approval") : L("Freigabe", "Approve") + " · " + what
        }
    }

    /// Waits for a permission prompt (not a question or plan review): notifies sooner than other waiting states.
    var waitsForApproval: Bool {
        status == .waiting && (question ?? "").isEmpty && tool != "AskUserQuestion" && tool != "ExitPlanMode"
    }

    /// Runs on this Mac: a hook reported it here (hooks.log is local, not in the shared ~/.claude), or its
    /// registered process was found here.
    var runsHere: Bool { device == nil && (hostBundle != nil || verifiedLocal) }
}

// MARK: - Statistik & Prognose (2.0)

/// Verbrauch eines Kalendertags (lokale Zeit), aus den Usage-Zeilen aller Sitzungen dieses Macs.
struct DayStats: Codable, Equatable, Identifiable {
    var day: String                       // "yyyy-MM-dd"
    var tokens = TokenCount()
    var cost: Double = 0                  // API-Gegenwert in USD (nur bekannte Modelle)
    var byProject: [String: Int] = [:]    // Projektname → Tokens
    var byModel: [String: Int] = [:]      // shortModel → Tokens
    var sessions = 0
    var id: String { day }
}

struct TokenCount: Codable, Equatable {
    var input = 0, cacheWrite = 0, cacheRead = 0, output = 0
    var total: Int { input + cacheWrite + cacheRead + output }
}

/// Wird von SessionMonitor gefüllt (Paket A), von Menü/Büro nur gelesen.
@MainActor
final class StatsStore: ObservableObject {
    /// Letzte 30 Tage, ältester zuerst, Tage ohne Verbrauch fehlen.
    @Published var days: [DayStats] = []
    var today: DayStats? { days.last { $0.day == StatsStore.key(Date()) } }
    func last(_ n: Int) -> [DayStats] {
        (0..<n).reversed().map { off in
            let k = StatsStore.key(Calendar.current.date(byAdding: .day, value: -off, to: Date())!)
            return days.first { $0.day == k } ?? DayStats(day: k)
        }
    }
    static func key(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
}

/// Hochrechnung für das 5-Stunden-Fenster aus den letzten Kontingent-Abrufen.
struct QuotaForecast: Equatable {
    var percentPerHour: Double
    var exhaustsAt: Date?                 // nil = reicht bis zum Reset
}

// MARK: - Einstellungen

enum KeepAwakeMode: String, CaseIterable, Identifiable {
    case off, auto, always
    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return L("Aus", "Off")
        case .auto: return L("Wenn Agenten arbeiten", "While agents work")
        case .always: return L("Immer", "Always")
        }
    }
}

enum Prefs {
    static let notifyWaiting = "notifyWaiting"
    static let notifyDone = "notifyDone"
    static let notifyError = "notifyError"
    static let notifyQuota = "notifyQuota"
    static let notifyUpdate = "notifyUpdate"
    static let quotaThreshold = "quotaThreshold"
    static let quotaThreshold2 = "quotaThreshold2"   // second, higher usage warning (both apply to 5 h and 7 days)
    static let quotaAlerts = "quotaAlerts"           // thresholds already reported per usage window
    static let notifyDelay = "notifyDelay"           // seconds a session has to wait before "needs you"/"done" notifies
    static let notifyWhenFrontmost = "notifyWhenFrontmost"
    static let showCount = "menuShowCount"
    static let showQuota = "menuShowQuota"
    static let visibleHours = "visibleHours"
    static let officeFloating = "officeFloating"
    static let officeOpacity = "officeOpacity"
    static let officeDaylight = "officeDaylight"
    static let keepAwake = "keepAwake"
    static let quotaEnabled = "quotaEnabled"
    static let peersEnabled = "peersEnabled"
    static let peerCode = "peerCode"
    static let notifyContext = "notifyContext"
    static let notifyStalled = "notifyStalled"     // „hängt?“ – working ohne Ereignis > 10 Min.
    static let quietHours = "quietHours"           // Ruhezeiten an/aus
    static let quietFrom = "quietFrom"             // hour 0…23 (kept as is, so settings saved before minutes existed still apply)
    static let quietTo = "quietTo"
    static let quietFromMinute = "quietFromMinute" // minute 0…59 added to quietFrom; missing = full hour
    static let quietToMinute = "quietToMinute"
    static let updateSkipped = "updateSkipped"         // „Diese Version überspringen“ im Update-Fenster
    static let hookHintDismissed = "hookHintDismissed" // Karte „Präzise Erkennung“ im Menü weggeklickt
    static let notifyPeers = "notifyPeers"         // Mitteilungen auch für andere Macs
    static let weatherEnabled = "weatherEnabled"   // echtes Wetter hinter dem Glas (erst mit Ort)
    static let weatherPlace = "weatherPlace"       // Anzeigename des Orts
    static let weatherLat = "weatherLat"
    static let weatherLon = "weatherLon"
    static let officeFestive = "officeFestive"     // Deko zu Feiertagen und Jahreszeiten
    static let weatherCache = "weatherCache"       // letztes Wetter (JSON), damit es nach dem Start sofort da ist

    static func register() {
        UserDefaults.standard.register(defaults: [
            notifyWaiting: true, notifyDone: true, notifyError: true, notifyQuota: true, notifyUpdate: true,
            quotaThreshold: 80.0, quotaThreshold2: 95.0, notifyDelay: 20.0, notifyWhenFrontmost: false,
            showCount: true, showQuota: false, visibleHours: 2.0,
            officeFloating: true, officeOpacity: 1.0, officeDaylight: true,
            keepAwake: KeepAwakeMode.off.rawValue, quotaEnabled: true, peersEnabled: false,
            notifyContext: true, notifyStalled: false, quietHours: false, quietFrom: 22, quietTo: 7, quietFromMinute: 0, quietToMinute: 0, notifyPeers: false,
            weatherEnabled: false, officeFestive: true,
        ])
    }
}

// MARK: - Hilfen

enum Paths {
    static let home = URL(fileURLWithPath: NSHomeDirectory())
    /// ~/.claude kann ein Symlink sein (z. B. nach iCloud Drive) – FSEvents braucht den echten Pfad.
    static var claudeProjects: URL { home.appendingPathComponent(".claude/projects").resolvingSymlinksInPath() }
    static var claudeSessions: URL { home.appendingPathComponent(".claude/sessions").resolvingSymlinksInPath() }
    static var claudeSettings: URL { home.appendingPathComponent(".claude/settings.json").resolvingSymlinksInPath() }
    static let xcodeProjects = home.appendingPathComponent("Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig/projects")
    static let desktopMeta = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    static let coworkRoot = home.appendingPathComponent("Library/Application Support/Claude/local-agent-mode-sessions")
    static let support = home.appendingPathComponent("Library/Application Support/AgentBar")
    static let hookLog = support.appendingPathComponent("hooks.log")
}

func ago(_ date: Date?) -> String {
    guard let date, date > .distantPast else { return "–" }
    let s = Int(Date().timeIntervalSince(date))
    if s < 10 { return L("gerade eben", "just now") }
    if s < 60 { return L("vor \(s) Sek.", "\(s)s ago") }
    if s < 3600 { return L("vor \(s / 60) Min.", "\(s / 60)m ago") }
    if s < 86400 { return L("vor \(s / 3600) Std.", "\(s / 3600)h ago") }
    return L("vor \(s / 86400) T.", "\(s / 86400)d ago")
}

func formatTokens(_ n: Int) -> String {
    if n >= 1_000_000 {
        let v = String(format: "%.1f", Double(n) / 1_000_000)
        return L(v.replacingOccurrences(of: ".", with: ",") + " Mio.", v + "M")
    }
    if n >= 1000 { return L("\(n / 1000) Tsd.", "\(n / 1000)k") }
    return "\(n)"
}

func formatMoney(_ v: Double) -> String {
    let f = NumberFormatter()
    f.numberStyle = .currency; f.currencyCode = "USD"; f.locale = Lang.locale
    f.maximumFractionDigits = v < 10 ? 2 : 0
    return f.string(from: NSNumber(value: v)) ?? "$\(v)"
}
