// Kleine Selbsttests ohne Xcode: ./build.sh test
// Mostly plain logic (versions, code, decoration calendar, hook parser, tool texts, prices, timestamps); the office is
// rendered offscreen only to count SF Symbol variants (#1).
import Foundation
import Combine
import SwiftUI

/// Tiny lock-protected box for the watcher thread in the file test.
final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock(); private var v: T
    init(_ v: T) { self.v = v }
    var value: T { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
}

@main
struct SelfTest {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ ok: Bool, _ what: String, line: Int = #line) {
        if ok { print("  ✓ \(what)") } else { failures += 1; print("  ✗ \(what) (Zeile \(line))") }
    }

    /// Fester Kalender, damit die Deko-Tests nicht von Zeitzone oder Systemkalender abhängen.
    static let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }()

    static func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    static func festive(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Festive {
        Festive.compute(date(y, m, d, h, min), cal: cal)
    }

    /// Runs in a child process with an empty home folder: AgentBar starts before Claude Code was ever used.
    /// Exit code 0 when the first session shows up, and later changes to it arrive, without a relaunch.
    @MainActor static func firstRun() {
        Prefs.register()
        guard NSHomeDirectory() == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] else { exit(3) }
        let monitor = SessionMonitor()
        func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if done() { return true }; RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            return done()
        }
        _ = wait(1.5) { false }
        let dir = Paths.home.appendingPathComponent(".claude/projects/-demo")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("first.jsonl")
        func line(_ text: String, _ role: String) -> String {
            #"{"type":"\#(role)","timestamp":"\#(Date().ISO8601Format())","cwd":"/demo","message":{"role":"\#(role)","content":[{"type":"text","text":"\#(text)"}]}}"# + "\n"
        }
        try? line("hi", "user").write(to: file, atomically: false, encoding: .utf8)
        guard wait(12, { monitor.sessions.first?.status == .working }) else { exit(1) }
        // While a session works, full scans only run every 60 s: this change has to come from the event stream
        if let h = try? FileHandle(forWritingTo: file) { h.seekToEndOfFile(); h.write(Data(line("done", "assistant").utf8)); try? h.close() }
        exit(wait(8) { monitor.sessions.first?.status == .done } ? 0 : 2)
    }

    @MainActor static func main() {
        if CommandLine.arguments.contains("--first-run") { firstRun() }
        print("Versionen")
        expect(UpdateCore.isNewer("2.0", than: "1.7"), "2.0 > 1.7")
        expect(UpdateCore.isNewer("1.10", than: "1.9"), "1.10 > 1.9")
        expect(!UpdateCore.isNewer("1.7", than: "1.7.0"), "1.7 = 1.7.0")
        expect(!UpdateCore.isNewer("1.6.9", than: "1.7"), "1.6.9 < 1.7")
        expect(UpdateCore.isNewer("26.10.11", than: "2.3.1"), "Kalender-Version 26.10.11 > 2.3.1")
        expect(UpdateCore.isNewer("26.10.10", than: "26.10.9"), "26.10.10 > 26.10.9")
        expect(!UpdateCore.isNewer("26.10.9", than: "26.10.10"), "26.10.9 < 26.10.10")
        expect(UpdateCore.isNewer("26.11.1", than: "26.10.12"), "26.11.1 > 26.10.12")
        expect(UpdateCore.isNewer("27.1.1", than: "26.12.30"), "27.1.1 > 26.12.30")
        expect(!UpdateCore.isNewer("26.10.11", than: "26.10.11"), "gleiche Version ist nicht neuer")
        // Tags are the bare version since 26.11; older releases carry "v". Both must be read the same way.
        expect((try? GitHubRelease(json: ["tag_name": "26.11.1"]))?.version == "26.11.1", "Tag ohne v → 26.11.1")
        expect((try? GitHubRelease(json: ["tag_name": "v26.10.14"]))?.version == "26.10.14", "alter Tag mit v → 26.10.14")
        expect((try? GitHubRelease(json: ["tag_name": "26.11.1"])).map { UpdateCore.isNewer($0.version, than: "26.10.14") } == true,
               "Tag ohne v ist neuer als installierte 26.10.14")

        print("Kopplungscode")
        expect(PeerCode.normalize("abcd-efgh-jkmn") == "ABCD-EFGH-JKMN", "Kleinbuchstaben und Bindestriche")
        expect(PeerCode.normalize(" abcd efgh jkmn ") == "ABCD-EFGH-JKMN", "Leerzeichen")
        expect(PeerCode.normalize("ABCDEFGHJKMN") == "ABCD-EFGH-JKMN", "ohne Trenner → gruppiert")
        expect(PeerCode.normalize("ABCD-EFGH-JKMI") == nil, "I ist nicht im Alphabet")
        expect(PeerCode.normalize("ABCD-EFGH-JKM0") == nil, "0 ist nicht im Alphabet")
        expect(PeerCode.normalize("ABCD-EFGH-JKM") == nil, "11 Zeichen → ungültig")
        expect(PeerCode.normalize("ABCD-EFGH-JKMNP") == nil, "13 Zeichen → ungültig")
        expect(PeerCode.normalize("") == nil, "leer → ungültig")
        let code = PeerCode.generate()
        expect(code.count == 14 && PeerCode.normalize(code) == code, "generate() liefert gültigen Code (\(code))")
        expect(PeerCode.generate() != code, "zwei Codes sind verschieden")

        print("Release-Notizen")
        let rn = String(ReleaseNotes.markdown("## What's new\n- **Calmer** notes\n\nInstall: `x`").characters)
        expect(rn == "What's new\n•  Calmer notes\n\nInstall: x", "Überschrift, Liste, fett und Code ohne Markdown-Zeichen (\(rn.debugDescription))")

        print("Andere Macs: Wiedereinspielen")
        var rg = ReplayGuard()
        expect(rg.accept(from: "A", sent: 1000), "erste Nachricht")
        expect(!rg.accept(from: "A", sent: 1000) && !rg.accept(from: "A", sent: 990), "gleiche oder ältere Nachricht → abgelehnt")
        expect(rg.accept(from: "B", sent: 990), "anderer Mac zählt getrennt")
        // Peer was quiet for 35 s and got dropped from the list: a recorded frame must still be old
        rg.prune(now: 1040)
        expect(!rg.accept(from: "A", sent: 995), "nach Verstummen bleibt die Marke (innerhalb 2 Min.)")
        rg.prune(now: 1200)
        expect(rg.newest.isEmpty, "Marken nach Ablauf des Frische-Fensters aufgeräumt")

        print("Deko-Kalender: Advent und Weihnachten")
        expect(cal.component(.day, from: Festive.firstAdvent(year: 2026, cal: cal)) == 29
               && cal.component(.month, from: Festive.firstAdvent(year: 2026, cal: cal)) == 11, "1. Advent 2026 = 29.11.")
        expect(cal.component(.day, from: Festive.firstAdvent(year: 2027, cal: cal)) == 28, "1. Advent 2027 = 28.11.")
        expect(cal.component(.day, from: Festive.firstAdvent(year: 2022, cal: cal)) == 27, "1. Advent 2022 = 27.11. (Weihnachten am Sonntag)")
        expect(festive(2026, 11, 28) == Festive.none, "Tag vor dem 1. Advent: keine Deko")
        var f = festive(2026, 11, 29)
        expect(f.wreath && f.candles == 1 && f.stars && !f.lights && !f.tree && f.gifts == 0, "1. Advent: Kranz, 1 Kerze, Sterne")
        expect(f.outfitTheme == .christmas && f.outfitChance == 0.25, "1. Advent: wenige Weihnachtsoutfits")
        f = festive(2026, 12, 6)
        expect(f.candles == 2 && f.lights && !f.tree && f.boots, "2. Advent am 6.12.: 2 Kerzen, Lichterkette, Stiefel")
        expect(!festive(2026, 12, 5).boots && !festive(2026, 12, 7).boots, "Stiefel nur am 6.12.")
        f = festive(2026, 12, 13)
        expect(f.candles == 3 && f.tree && f.gifts == 0, "3. Advent: Baum, noch keine Geschenke")
        f = festive(2026, 12, 20)
        expect(f.candles == 4 && f.gifts == 2, "4. Advent: 4 Kerzen, erste Geschenke")
        f = festive(2026, 12, 24)
        expect(f.gifts == 6 && f.wreath && f.vacuumHat && f.outfitChance == 0.85, "Heiligabend: alle Geschenke, Mütze auf dem Sauger")
        f = festive(2026, 12, 27)
        expect(!f.wreath && f.candles == 0 && f.tree && f.lights && f.gifts == 0 && f.outfitChance == 0.3, "27.12.: Kranz weg, Baum bleibt")
        f = festive(2027, 1, 6)
        expect(f.stars && f.tree && f.lights && !f.wreath, "Heilige Drei Könige: letzter Tag mit Baum")
        expect(festive(2027, 1, 7) == Festive.none, "7.1.: alles abgebaut")

        print("Deko-Kalender: Silvester und Neujahr")
        f = festive(2026, 12, 31, 17)
        expect(f.bunting && f.fireworks == 0 && f.outfitTheme == .newYear && f.outfitChance == 0.45, "Silvester nachmittags: Wimpel, kein Feuerwerk")
        expect(festive(2026, 12, 31, 18).fireworks == 0.15, "Silvester ab 18 Uhr: vereinzelt Feuerwerk")
        expect(festive(2026, 12, 31, 23, 50).fireworks == 1, "Silvester 23:50: Feuerwerk")
        f = festive(2027, 1, 1, 0, 30)
        expect(f.fireworks == 1 && f.confetti && f.bunting, "Neujahr 0:30: Feuerwerk, Konfetti, Wimpel")
        expect(festive(2027, 1, 1, 1, 30).fireworks == 0.3, "Neujahr 1:30: Feuerwerk klingt ab")
        f = festive(2027, 1, 1, 13)
        expect(!f.bunting && f.confetti && f.fireworks == 0 && f.outfitTheme == .none, "Neujahr 13 Uhr: nur noch Konfetti")
        expect(!festive(2027, 1, 1, 16).confetti, "Neujahr 16 Uhr: aufgeräumt")
        expect(!festive(2026, 12, 30).bunting, "30.12.: noch keine Wimpel")

        print("Deko-Kalender: Ostern, Halloween, Valentinstag")
        expect(cal.dateComponents([.month, .day], from: Festive.easterSunday(year: 2026, cal: cal)) == DateComponents(month: 4, day: 5), "Ostersonntag 2026 = 5.4.")
        expect(cal.dateComponents([.month, .day], from: Festive.easterSunday(year: 2027, cal: cal)) == DateComponents(month: 3, day: 28), "Ostersonntag 2027 = 28.3.")
        expect(cal.dateComponents([.month, .day], from: Festive.easterSunday(year: 2024, cal: cal)) == DateComponents(month: 3, day: 31), "Ostersonntag 2024 = 31.3.")
        expect(festive(2026, 3, 28).easter == 0, "Samstag vor Palmsonntag: nichts")
        expect(festive(2026, 3, 29).easter == 1 && !festive(2026, 3, 29).vacuumEars, "Palmsonntag: Osterstrauch")
        expect(festive(2026, 4, 4).easter == 1, "Karsamstag: Osterstrauch")
        f = festive(2026, 4, 5)
        expect(f.easter == 2 && f.vacuumEars && f.outfitTheme == .easter, "Ostersonntag: Eier, Hasenohren")
        expect(festive(2026, 4, 6).easter == 2, "Ostermontag: Eier")
        expect(festive(2026, 4, 7).easter == 0, "Dienstag nach Ostern: nichts")
        expect(festive(2026, 10, 23).halloween == 0, "23.10.: noch kein Halloween")
        f = festive(2026, 10, 24)
        expect(f.halloween == 1 && !f.vacuumGhost && f.outfitTheme == .none, "24.10.: Kürbis und Fledermäuse")
        f = festive(2026, 10, 31, 20)
        expect(f.halloween == 2 && f.vacuumGhost && f.outfitTheme == .halloween && f.outfitChance == 0.95, "31.10. abends: alles")
        expect(festive(2026, 10, 31, 10).outfitChance == 0.8, "31.10. morgens: etwas weniger Kostüme")
        do {
            let day = cal.ordinality(of: .day, in: .era, for: date(2026, 10, 31, 20)) ?? 0
            let picks = (0..<200).map { Outfit.pick(id: "s\($0)", day: day, festive: festive(2026, 10, 31, 20), temperature: nil, walking: false) }
            let kinds = Set(picks.compactMap(\.costume))
            expect(kinds.count == Outfit.Costume.allCases.count, "31.10.: alle Kostüme kommen vor")
            expect(picks.allSatisfy { $0.costume == nil || $0.hat == $0.costume!.headwear }, "Kostüm bringt seine Kopfbedeckung mit")
            let week = (0..<50).map { Outfit.pick(id: "s\($0)", day: day - 3, festive: festive(2026, 10, 28, 20), temperature: nil, walking: false) }
            expect(week.allSatisfy { $0.costume == nil && $0.hat == .none }, "Woche davor: noch keine Kostüme")
        }
        expect(festive(2026, 11, 1, 5).halloween == 2 && festive(2026, 11, 1, 7).halloween == 0, "Allerheiligen: bis 6 Uhr")
        f = festive(2026, 2, 14)
        expect(f.valentine && f.outfitTheme == .valentine, "Valentinstag")
        expect(!festive(2026, 2, 13).valentine, "13.2.: kein Valentinstag")

        print("Hook-Notfallparser")
        let cut = #"{"session_id":"abc","hook_event_name":"PreToolUse","tool_name":"Bash","description":"Build \"x\"\nTests","command":"swift bui"#
        let j = Hooks.looseFields(cut)
        expect(j["session_id"] as? String == "abc" && j["hook_event_name"] as? String == "PreToolUse" && j["tool_name"] as? String == "Bash", "Kopffelder")
        let input = j["tool_input"] as? [String: Any]
        expect(input?["description"] as? String == "Build \"x\" Tests", "Beschreibung mit Anführungszeichen und Zeilenumbruch")
        expect(input?["command"] == nil, "abgeschnittenes Feld fehlt statt halb")
        expect(Hooks.looseFields("kein json").isEmpty, "ohne Felder → leer")
        expect(Hooks.looseFields(#"{"session_id":"s","hook_event_name":"Stop"}"#)["tool_input"] == nil, "ohne Werkzeugfelder kein tool_input")

        print("Werkzeugtexte")
        expect(describeTool("Bash", ["description": "Baut die App", "command": "swift build"]) == "Baut die App", "Bash mit Beschreibung")
        expect(describeTool("Bash", ["command": "git status\ngit log"]) == "Terminal: git status", "Bash ohne Beschreibung: erste Zeile")
        expect(describeTool("Bash", [:]) == "Terminal", "Bash ohne alles")
        expect(describeTool("Edit", ["file_path": "/x/y/App.swift"]) == L("Bearbeitet App.swift", "Editing App.swift"), "Edit zeigt Dateinamen")
        expect(describeTool("NotebookEdit", ["notebook_path": "/x/a.ipynb"]) == L("Bearbeitet a.ipynb", "Editing a.ipynb"), "NotebookEdit")
        expect(describeTool("Agent", ["subagent_type": "Explore"]) == L("Delegiert an Explore", "Delegating to Explore"), "Agent mit Typ")
        expect(describeTool("Task", [:]) == L("Delegiert an Helfer", "Delegating to a helper"), "Task ohne Typ")
        expect(describeTool("mcp__homeassistant__ha_get_state", [:]) == L("Nutzt homeassistant", "Using homeassistant"), "MCP-Server")
        expect(describeTool("mcp__claude_ai_Claude_Docs__read", [:]) == L("Nutzt Claude_Docs", "Using Claude_Docs"), "MCP ohne claude_ai_-Präfix")
        expect(describeTool("Skill", ["skill": "run"]) == L("Lädt Skill", "Loading skill") + " run", "Skill")
        expect(describeTool("SomethingNew", [:]) == "SomethingNew", "unbekanntes Werkzeug: Name")

        print("Preise und Modellnamen")
        let mio = 1_000_000
        expect(Pricing.cost(model: "claude-opus-5-5", TokenTally(input: mio, cacheWrite: 0, cacheRead: 0, output: 0)) == 4, "Opus 5.5 Eingabe 4 $/Mio.")
        expect(Pricing.cost(model: "claude-opus-5-5", TokenTally(input: 0, cacheWrite: 0, cacheRead: 0, output: mio)) == 20, "Opus 5.5 Ausgabe 20 $/Mio.")
        expect(Pricing.cost(model: "claude-opus-5-5", TokenTally(input: 0, cacheWrite: mio, cacheRead: 0, output: 0)) == 5, "Cache schreiben 125 %")
        expect(Pricing.cost(model: "claude-opus-5-5", TokenTally(input: 0, cacheWrite: 0, cacheRead: mio, output: 0)).map { abs($0 - 0.2) < 1e-9 } == true, "Opus 5.5: Cache lesen 5 %")
        func price(_ m: String, _ t: TokenTally) -> Double { ((Pricing.cost(model: m, t) ?? -1) * 1e6).rounded() / 1e6 }
        // Input, output and cache read per million tokens as on the pricing page (December 2026)
        for (m, i, o, r) in [("claude-opus-5-6", 4.0, 20.0, 0.2), ("claude-opus-5", 5, 25, 0.5), ("claude-opus-4-8", 5, 25, 0.5),
                             ("claude-sonnet-5-6", 2, 10, 0.1), ("claude-sonnet-5-5", 2, 10, 0.1), ("claude-sonnet-5", 2, 10, 0.2),
                             ("claude-fable-5-2", 8, 40, 0.2), ("claude-fable-5-1", 10, 50, 0.25), ("claude-fable-5", 10, 50, 1),
                             ("claude-haiku-5-5", 0.1, 0.5, 0.01), ("claude-haiku-4-5-20251001", 1, 5, 0.1)] {
            expect(price(m, TokenTally(input: mio)) == i && price(m, TokenTally(output: mio)) == o && price(m, TokenTally(cacheRead: mio)) == r,
                   "Preise \(m)")
        }
        let logged = TokenTally(usage: ["input_tokens": 1, "output_tokens": 2, "cache_read_input_tokens": 3, "cache_creation_input_tokens": mio,
                                        "cache_creation": ["ephemeral_1h_input_tokens": mio, "ephemeral_5m_input_tokens": 0]])
        expect(logged.total == mio + 6 && logged.cacheWrite1h == mio, "1-Stunden-Cache aus dem Protokoll, nicht doppelt gezählt")
        expect(price("claude-opus-5-6", TokenTally(cacheWrite: mio, cacheWrite1h: mio)) == 8, "1-Stunden-Cache schreiben 200 %")
        expect(Pricing.priceKey(model: "claude-opus-5-6", prompt: 900_000) == "claude-opus-5-6", "ein Preis für jede Länge")
        let long = Pricing.priceKey(model: "claude-haiku-5-5", prompt: 100_001)
        expect(price(long, TokenTally(input: mio)) == 0.5 && Pricing.priceKey(model: "claude-haiku-5-5", prompt: 100_000) == "claude-haiku-5-5",
               "Haiku 5.5: über 100.000 Tokens teurer")
        expect(price(Pricing.priceKey(model: "claude-haiku-5-5-20261007", prompt: 200_000), TokenTally(output: mio)) == 2.5, "auch mit Datum im Namen")
        expect(Pricing.cost(model: "claude-sonnet-4-5-20250929", TokenTally(input: mio, cacheWrite: 0, cacheRead: 0, output: 0)) == 3, "Sonnet 4.5 Eingabe 3 $/Mio.")
        expect(Pricing.cost(model: "claude-fable-5-1", TokenTally(input: mio, cacheWrite: 0, cacheRead: 0, output: 0)) == 10, "Fable Eingabe 10 $/Mio.")
        expect(Pricing.cost(model: "gpt-5", TokenTally(input: mio, cacheWrite: 0, cacheRead: 0, output: 0)) == nil, "unbekanntes Modell → keine Kosten")
        expect(Pricing.cost(model: "claude-opus-4-1", TokenTally(input: mio, cacheWrite: 0, cacheRead: 0, output: 0)) == 15, "Opus 4.1 vor Opus 4 (Reihenfolge der Tabelle)")
        expect(shortModel("claude-opus-5-5") == "Opus 5.5", "Opus 5.5")
        expect(shortModel("claude-sonnet-4-5-20250929") == "Sonnet 4.5", "Datum fällt weg")
        expect(shortModel("claude-fable-5-1") == "Fable 5.1", "Fable 5.1")
        expect(shortModel("claude-haiku-4") == "Haiku 4", "einstellige Version")
        expect(shortModel("") == "" && shortModel("gpt-5") == "gpt-5", "leer bleibt leer, Fremdes bleibt wie es ist")

        print("Zeitstempel")
        let plain = parseISO8601("2026-10-17T10:00:00Z")
        expect(plain == Date(timeIntervalSince1970: 1_792_231_200), "ohne Bruchteile")
        let frac = parseISO8601("2026-10-17T10:00:00.250Z")
        expect(frac.map { abs($0.timeIntervalSince1970 - 1_792_231_200.25) < 0.001 } == true, "mit Bruchteilen")
        expect(parseISO8601("2026-10-17T12:00:00+02:00") == plain, "Zeitzonen-Offset")
        expect(parseISO8601("gestern") == nil && parseISO8601("") == nil, "Unsinn → nil")
        expect(parseISO8601("2026-11-14T15:00:00.123456+00:00").map { abs($0.timeIntervalSince1970 - 1794668400.123456) < 0.001 } == true,
               "Mikrosekunden mit Offset (Kontingent-Antwort)")
        // Runs on every JSONL line: ISO8601DateFormatter needed ~1 ms per call, which cost about a fifth of the CPU
        let parseStart = Date()
        for _ in 0..<5000 { _ = parseISO8601("2026-10-17T10:00:00.250Z"); _ = parseISO8601("2026-10-17T10:00:00Z") }
        expect(Date().timeIntervalSince(parseStart) < 0.5, "10 000 Zeitstempel in unter 0,5 s")

        print("Wach halten")
        var applied: [(KeepAwakeMode, Bool)] = []
        let follower = KeepAwakeFollower { applied.append(($0, $1)) }
        let busy = CurrentValueSubject<Bool, Never>(false)
        var subscriptions = 0
        let busyPub = busy.handleEvents(receiveSubscription: { _ in subscriptions += 1 }).eraseToAnyPublisher()
        follower.update(mode: .off, busyNow: false, busy: busyPub)
        expect(!follower.following && subscriptions == 0, "Aus: nichts läuft im Hintergrund")
        follower.update(mode: .always, busyNow: false, busy: busyPub)
        expect(!follower.following && subscriptions == 0 && applied.last?.0 == .always, "Immer: einmal setzen, nichts beobachten")
        follower.update(mode: .auto, busyNow: false, busy: busyPub)
        expect(follower.following && subscriptions == 1, "Wenn Agenten arbeiten: folgt den Agenten")
        busy.send(true)
        expect(applied.last.map { $0.0 == .auto && $0.1 } == true, "Agent arbeitet → wach halten")
        follower.update(mode: .auto, busyNow: true, busy: busyPub)
        expect(subscriptions == 1, "kein zweites Abo bei gleichem Modus")
        follower.update(mode: .off, busyNow: true, busy: busyPub)
        let count = applied.count
        busy.send(false)
        expect(!follower.following && applied.count == count, "wieder Aus: Abo beendet")

        print("Mitteilung: Agent wartet")
        do {
            typealias O = WaitGate.Observation
            let t0 = Date(timeIntervalSince1970: 1_800_000_000)
            func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
            var g = WaitGate(delay: 20)
            expect(g.update([O(id: "a", kind: .waiting, key: "q1")], now: at(0)).isEmpty, "schon wartend beim ersten Blick → keine Mitteilung")
            expect(g.update([O(id: "a", kind: .waiting, key: "q1")], now: at(60)).isEmpty, "bleibt wartend → nichts")
            g = WaitGate(delay: 20)
            _ = g.update([O(id: "a", kind: nil)], now: at(0))
            expect(g.update([O(id: "a", kind: .waiting, key: "Freigabe")], now: at(1)).isEmpty, "wartet seit 0 s → noch nichts")
            expect(g.nextDeadline == at(21), "Frist = Beginn + Verzögerung")
            expect(g.update([O(id: "a", kind: .waiting, key: "Freigabe")], now: at(15)).isEmpty, "15 s → noch nichts")
            expect(g.update([O(id: "a", kind: .waiting, key: "Freigabe")], now: at(21)) == ["a"], "20 s gewartet → Mitteilung")
            expect(g.update([O(id: "a", kind: .waiting, key: "Freigabe")], now: at(80)).isEmpty, "derselbe Wartezustand → keine Wiederholung")
            expect(g.nextDeadline == nil, "nichts mehr offen")
            // Short pause: waits 5 s, works on → never a notification
            g = WaitGate(delay: 20)
            _ = g.update([O(id: "b", kind: nil)], now: at(0))
            _ = g.update([O(id: "b", kind: .waiting, key: "x")], now: at(1))
            _ = g.update([O(id: "b", kind: nil)], now: at(6))
            expect(g.update([O(id: "b", kind: nil)], now: at(40)).isEmpty && g.nextDeadline == nil, "Sekunden-Pause → keine Mitteilung")
            // Flicker: reported, briefly working, same state again → no second notification
            _ = g.update([O(id: "b", kind: .done, key: "Antwort 1")], now: at(50))
            expect(g.update([O(id: "b", kind: .done, key: "Antwort 1")], now: at(71)) == ["b"], "fertig nach 20 s → Mitteilung")
            _ = g.update([O(id: "b", kind: nil)], now: at(72))
            _ = g.update([O(id: "b", kind: .done, key: "Antwort 1")], now: at(74))
            expect(g.update([O(id: "b", kind: .done, key: "Antwort 1")], now: at(120)).isEmpty, "gleicher Zustand nach kurzem Flattern → nicht nochmal")
            // A real new round: worked for a while, new answer → notifies again
            _ = g.update([O(id: "b", kind: nil)], now: at(130))
            _ = g.update([O(id: "b", kind: .done, key: "Antwort 2")], now: at(200))
            expect(g.update([O(id: "b", kind: .done, key: "Antwort 2")], now: at(221)) == ["b"], "neue Antwort nach Arbeit → neue Mitteilung")
            _ = g.update([O(id: "b", kind: nil)], now: at(230))
            _ = g.update([O(id: "b", kind: .done, key: "Antwort 2")], now: at(260))
            expect(g.update([O(id: "b", kind: .done, key: "Antwort 2")], now: at(281)) == ["b"], "gleicher Text nach langer Arbeit → neue Runde, meldet")
            // Done right after waiting (denied/interrupted) stays quiet, an error does not
            g = WaitGate(delay: 20)
            _ = g.update([O(id: "c", kind: nil)], now: at(0))
            _ = g.update([O(id: "c", kind: .waiting, key: "p")], now: at(1))
            _ = g.update([O(id: "c", kind: .done, key: "")], now: at(5))
            expect(g.update([O(id: "c", kind: .done, key: "")], now: at(60)).isEmpty, "fertig nach Warten → still")
            _ = g.update([O(id: "c", kind: .error, key: "error")], now: at(61))
            expect(g.update([O(id: "c", kind: .error, key: "error")], now: at(81)) == ["c"], "Fehler → Mitteilung")
            // Idle neither ends nor starts a waiting state
            g = WaitGate(delay: 20)
            _ = g.update([O(id: "d", kind: nil)], now: at(0))
            _ = g.update([O(id: "d", kind: .done, key: "k")], now: at(1))
            expect(g.update([O(id: "d", kind: .done, key: "k")], now: at(21)) == ["d"], "fertig → Mitteilung")
            _ = g.update([O(id: "d", kind: nil, neutral: true)], now: at(400))
            expect(g.update([O(id: "d", kind: .done, key: "k")], now: at(500)).isEmpty, "Pause und zurück → keine Wiederholung")
            // Delay 0 = immediately; vanished sessions are forgotten
            g = WaitGate(delay: 0)
            _ = g.update([O(id: "e", kind: nil)], now: at(0))
            expect(g.update([O(id: "e", kind: .waiting, key: "z")], now: at(1)) == ["e"], "Verzögerung 0 → sofort")
            _ = g.update([], now: at(2))
            expect(g.update([O(id: "e", kind: .waiting, key: "z2")], now: at(3)).isEmpty, "nach Verschwinden: wie neu gesehen, still")
            // Several sessions independently
            g = WaitGate(delay: 20)
            _ = g.update([O(id: "x", kind: nil), O(id: "y", kind: nil)], now: at(0))
            _ = g.update([O(id: "x", kind: .waiting, key: "1"), O(id: "y", kind: nil)], now: at(1))
            _ = g.update([O(id: "x", kind: .waiting, key: "1"), O(id: "y", kind: .done, key: "2")], now: at(10))
            expect(g.update([O(id: "x", kind: .waiting, key: "1"), O(id: "y", kind: .done, key: "2")], now: at(21)) == ["x"], "nur die fällige Sitzung")
            expect(g.update([O(id: "x", kind: .waiting, key: "1"), O(id: "y", kind: .done, key: "2")], now: at(30)) == ["y"], "die zweite 20 s nach ihrem Beginn")
            // Same kind, new content without a visible working phase (second permission, new answer)
            g = WaitGate(delay: 20)
            _ = g.update([O(id: "f", kind: nil)], now: at(0))
            _ = g.update([O(id: "f", kind: .waiting, key: "A")], now: at(1))
            expect(g.update([O(id: "f", kind: .waiting, key: "A")], now: at(21)) == ["f"], "Freigabe A → Mitteilung")
            expect(g.update([O(id: "f", kind: .waiting, key: "B")], now: at(30)).isEmpty, "Freigabe B ohne Arbeitsphase → noch nichts")
            expect(g.update([O(id: "f", kind: .waiting, key: "B")], now: at(50)) == ["f"], "Freigabe B nach 20 s → neue Mitteilung")
            g = WaitGate(delay: 20)
            _ = g.update([O(id: "f", kind: nil)], now: at(0))
            _ = g.update([O(id: "f", kind: .waiting, key: "A")], now: at(1))
            _ = g.update([O(id: "f", kind: .waiting, key: "B")], now: at(10))
            expect(g.update([O(id: "f", kind: .waiting, key: "B")], now: at(21)) == ["f"], "Inhalt wechselt vor der Frist → eine Mitteilung zur alten Frist")
            _ = g.update([O(id: "f", kind: .waiting, key: "A")], now: at(22))
            expect(g.update([O(id: "f", kind: .waiting, key: "B")], now: at(60)).isEmpty, "Flattern A/B nach der Meldung → nicht nochmal B")
            // Duplicate ids (same session reported by two Macs): one notification, first report wins
            g = WaitGate(delay: 20)
            _ = g.update([O(id: "g", kind: nil), O(id: "g", kind: nil)], now: at(0))
            _ = g.update([O(id: "g", kind: .waiting, key: "q"), O(id: "g", kind: nil)], now: at(1))
            expect(g.update([O(id: "g", kind: .waiting, key: "q"), O(id: "g", kind: .waiting, key: "q")], now: at(21)) == ["g"], "doppelte Sitzung → genau eine Mitteilung")
            // A pending notification that runs into idle (e.g. after sleep) is dropped, and the timer has nothing left
            g = WaitGate(delay: 20)
            _ = g.update([O(id: "h", kind: nil)], now: at(0))
            _ = g.update([O(id: "h", kind: .done, key: "x")], now: at(1))
            expect(g.update([O(id: "h", kind: nil, neutral: true)], now: at(400)).isEmpty && g.nextDeadline == nil, "veraltete Meldung bei Pause verworfen, kein Timer")
            // Permission prompts notify after 10 s, questions and "done" keep the set delay
            g = WaitGate(delay: 20)
            _ = g.update([O(id: "p", kind: nil), O(id: "q", kind: nil)], now: at(0))
            _ = g.update([O(id: "p", kind: .waiting, key: "Bash", approval: true), O(id: "q", kind: .waiting, key: "Frage")], now: at(1))
            expect(g.nextDeadline == at(11), "Freigabe: Frist = Beginn + 10 s")
            expect(g.update([O(id: "p", kind: .waiting, key: "Bash", approval: true), O(id: "q", kind: .waiting, key: "Frage")], now: at(11)) == ["p"],
                   "Freigabe nach 10 s → Mitteilung, Frage noch nicht")
            expect(g.update([O(id: "p", kind: .waiting, key: "Bash", approval: true), O(id: "q", kind: .waiting, key: "Frage")], now: at(21)) == ["q"],
                   "Frage erst nach 20 s")
            g = WaitGate(delay: 20)
            _ = g.update([O(id: "p", kind: nil)], now: at(0))
            _ = g.update([O(id: "p", kind: .waiting, key: "Bash", approval: true)], now: at(1))
            _ = g.update([O(id: "p", kind: nil)], now: at(8))
            expect(g.update([O(id: "p", kind: nil)], now: at(30)).isEmpty && g.nextDeadline == nil, "langsames Werkzeug unter 10 s → keine Freigabe-Mitteilung")
            g = WaitGate(delay: 0)
            _ = g.update([O(id: "p", kind: nil)], now: at(0))
            expect(g.update([O(id: "p", kind: .waiting, key: "Bash", approval: true)], now: at(1)) == ["p"], "Verzögerung 0 gilt auch für Freigaben")
            g = WaitGate(delay: 20)
            _ = g.update([O(id: "p", kind: nil)], now: at(0))
            _ = g.update([O(id: "p", kind: .done, key: "fertig", approval: true)], now: at(1))
            expect(g.update([O(id: "p", kind: .done, key: "fertig", approval: true)], now: at(11)).isEmpty, "Freigabe-Frist nur beim Warten, nicht bei fertig")
        }

        print("Kontingent-Warnung")
        do {
            let r1 = Date(timeIntervalSince1970: 1_800_000_000), th = [80.0, 95.0]
            var q = QuotaAlerts()
            expect(q.check(.fiveHour, percent: 50, resetsAt: r1, thresholds: th) == nil, "50 % → nichts")
            expect(q.check(.fiveHour, percent: 81, resetsAt: r1, thresholds: th)?.threshold == 80, "über 80 % → Warnung 80")
            expect(q.check(.fiveHour, percent: 85, resetsAt: r1.addingTimeInterval(0.4), thresholds: th) == nil, "80 % nur einmal je Fenster (Reset-Zeit zittert)")
            expect(q.check(.fiveHour, percent: 96, resetsAt: r1, thresholds: th)?.threshold == 95, "über 95 % → zweite Warnung")
            expect(q.check(.fiveHour, percent: 99, resetsAt: r1, thresholds: th) == nil, "95 % nur einmal")
            expect(q.check(.sevenDay, percent: 82, resetsAt: r1.addingTimeInterval(86400 * 3), thresholds: th)?.window == .sevenDay, "Woche zählt getrennt")
            let r2 = r1.addingTimeInterval(5 * 3600)
            expect(q.check(.fiveHour, percent: 10, resetsAt: r2, thresholds: th) == nil, "neues Fenster, 10 % → nichts")
            expect(q.check(.fiveHour, percent: 80, resetsAt: r2, thresholds: th)?.threshold == 80, "neues Fenster → wieder scharf")
            var j = QuotaAlerts()
            expect(j.check(.fiveHour, percent: 97, resetsAt: r1, thresholds: th)?.threshold == 95, "Sprung 70 → 97: eine Warnung (95)")
            expect(j.check(.fiveHour, percent: 98, resetsAt: r1, thresholds: th) == nil, "… und die 80 kommt nicht hinterher")
            expect(j.check(.fiveHour, percent: 97, resetsAt: nil, thresholds: th) == nil, "ohne Reset-Zeit → nichts")
            var restored = QuotaAlerts(stored: j.stored)
            expect(restored.check(.fiveHour, percent: 99, resetsAt: r1, thresholds: th) == nil, "über Neustart gemerkt")
            expect(restored.check(.fiveHour, percent: 99, resetsAt: r1, thresholds: [80, 95, 99])?.threshold == 99, "neue Schwelle meldet")
        }

        print("Terminal einer Sitzung")
        expect(TerminalProcess.appBundlePath(fromExecutable: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")
               == "/System/Applications/Utilities/Terminal.app", "Terminal.app aus dem Programmpfad")
        expect(TerminalProcess.appBundlePath(fromExecutable: "/Applications/X Editor.app/Contents/Frameworks/X Helper.app/Contents/MacOS/X Helper")
               == "/Applications/X Editor.app", "Helfer in einer App → die äußere App")
        expect(TerminalProcess.appBundlePath(fromExecutable: "/usr/bin/login") == nil, "kein App-Pfad → nil")
        expect(TerminalProcess.ttyPath(-1) == nil && TerminalProcess.ttyPath(0) == nil, "kein Terminal (NODEV) → nil")
        if isatty(0) == 1, let name = ttyname(0) {
            var st = stat()
            fstat(0, &st)
            let own = String(cString: name)
            expect(TerminalProcess.ttyPath(st.st_rdev) == own, "eigenes tty über devname (\(own))")
        }
        expect(TerminalScripts.cleanTTY("ttys003") == "/dev/ttys003" && TerminalScripts.cleanTTY("/dev/ttys12") == "/dev/ttys12", "tty-Namen")
        expect(TerminalScripts.cleanTTY("/dev/ttys1\" & do shell script \"x") == nil && TerminalScripts.cleanTTY("console") == nil, "unsichere tty → nil")
        let ts = TerminalScripts.focus(bundle: TerminalScripts.terminal, tty: "ttys004", cwd: "/x")
        expect(ts?.contains(#"tty of t is "/dev/ttys004""#) == true, "Terminal.app: Abgleich per tty")
        expect(TerminalScripts.focus(bundle: TerminalScripts.iTerm, tty: "ttys004", cwd: "/x")?.contains(#"tty of s is "/dev/ttys004""#) == true, "iTerm2: Abgleich per tty")
        expect(TerminalScripts.focus(bundle: TerminalScripts.terminal, tty: nil, cwd: "/x") == nil, "ohne tty kein Terminal-Skript")
        let gh = TerminalScripts.focus(bundle: TerminalScripts.ghostty, tty: nil, cwd: #"/Users/a/Pro "jekt"\x"#)
        expect(gh?.contains(#"working directory is "/Users/a/Pro \"jekt\"\\x""#) == true, "Ghostty: Ordner sicher gequotet")
        expect(gh?.contains("is not 1 then return false") == true, "Ghostty: nur bei genau einem Treffer")
        expect(TerminalScripts.focus(bundle: TerminalScripts.ghostty, tty: nil, cwd: "/a\nb") == nil, "Steuerzeichen im Ordner → kein Skript")
        expect(TerminalScripts.focus(bundle: "com.example.other", tty: "ttys1", cwd: "/x") == nil, "unbekanntes Terminal → nur aktivieren")
        expect(TerminalProcess.parent(of: getpid()) == getppid(), "Elternprozess per sysctl")
        expect(TerminalProcess.tty(of: -5) == nil && TerminalProcess.hostApp(of: 0) == nil, "ungültige PID → nil")

        print("Geteiltes ~/.claude: eigene Sitzung bleibt eigene")
        func sess(_ id: String, bundle: String? = nil, verified: Bool = false, device: String? = nil) -> AgentSession {
            var x = AgentSession(id: id, source: .cli, cwd: "/x", title: nil, model: "m", permissionMode: "", status: .working,
                                 activity: "", tool: "", lastText: "", lastActivity: Date(), tokens: [:], subagents: [],
                                 hostBundle: bundle, tty: nil, usesHooks: false, verifiedLocal: verified)
            x.device = device
            return x
        }
        // Other Mac (no hooks) mirrors our session and reports it back as its own
        let mirror = sess("a", device: "Mac B")
        expect(sess("a", verified: true).runsHere, "lokal nachgewiesener Prozess → läuft hier (ohne Hooks)")
        expect(!sess("a").runsHere, "ohne Hook und ohne Prozess → nicht nachgewiesen")
        expect(SessionMonitor.statsExclusions(local: [sess("a", verified: true)], remote: [mirror]).isEmpty,
               "eigene Sitzung wird trotz Spiegel des anderen Macs gezählt")
        expect(SessionMonitor.statsExclusions(local: [sess("a")], remote: [mirror]) == ["a"],
               "fremde Sitzung (nur Spiegel hier) zählt der andere Mac")
        expect(SessionMonitor.statsExclusions(local: [sess("a", bundle: "com.apple.Terminal")], remote: [mirror]).isEmpty,
               "Hook-Meldung hier → eigene Sitzung")

        print("settings.json privat schreiben")
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-selftest-\(getpid())")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let target = dir.appendingPathComponent("settings.json")
            // Watch the folder while writing: no file may ever be readable by group or others
            let wide = Locked(false), stop = Locked(false)
            let watcher = Thread {
                while !stop.value {
                    for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                        var st = stat()
                        if stat(dir.appendingPathComponent(name).path, &st) == 0, st.st_mode & 0o077 != 0 { wide.value = true }
                    }
                }
            }
            watcher.start()
            let big = Data(count: 20_000_000)
            for _ in 0..<5 { try Hooks.writePrivately(big, to: target, perms: 0o600) }
            stop.value = true
            Thread.sleep(forTimeInterval: 0.05)
            expect(!wide.value, "Datei ist nie für andere lesbar, auch nicht beim Schreiben")
            try Hooks.writePrivately(Data("{}".utf8), to: target, perms: 0o600)
            let mode = (try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)?.intValue
            expect(mode == 0o600 && (try? String(contentsOf: target, encoding: .utf8)) == "{}", "Inhalt und Rechte 600")
            expect((try FileManager.default.contentsOfDirectory(atPath: dir.path)) == ["settings.json"], "keine Hilfsdatei übrig")
        } catch { expect(false, "writePrivately: \(error)") }

        print("Büro: SF-Symbole in festen Varianten (#1)")
        do {
            // SwiftUI caches every (symbol, size, weight) variant for good. A size that changes per frame (the pulsing
            // "waiting" bubble) added one glyph per frame and grew the app by hundreds of MB over days.
            _ = NSApplication.shared
            let now = Date()
            func fig(_ id: String, _ st: AgentStatus, _ tool: String = "", device: String? = nil, ctx: Double = 0.2) -> AgentSession {
                var x = AgentSession(id: id, source: .cli, cwd: "/x/p\(id)", title: nil, model: "m", permissionMode: "", status: st,
                                     activity: "", tool: tool, lastText: "", lastActivity: now.addingTimeInterval(-20), tokens: [:], subagents: [],
                                     hostBundle: nil, tty: nil, usesHooks: true, contextUsed: Int(ctx * 1_000_000), contextWindow: 1_000_000)
                x.device = device
                return x
            }
            let figs = [fig("1", .waiting, "Bash"), fig("2", .working, "Edit"), fig("3", .error), fig("4", .done, device: "iMac"),
                        fig("5", .idle, ctx: 0.95), fig("6", .waiting)]
            let model = OfficeModel()
            let t0 = now.timeIntervalSinceReferenceDate
            _ = model.actors(for: figs, now: t0)
            func render(_ i: Int) {
                let t = t0 + 30 + Double(i) / 30
                let (actors, overflow) = model.actors(for: figs, now: t)
                let scene = OfficeScene(time: t, date: now, dark: false, daylight: true, actors: actors, overflow: overflow, hovered: i % 50 < 10 ? "2" : nil,
                                        session: 42, weekly: 18, plan: nil, cpu: 0.3, vacuum: .docked, working: 1, waiting: 2)
                let r = ImageRenderer(content: Canvas { c, _ in scene.draw(&c) }.frame(width: 1000, height: 600))
                _ = r.cgImage
            }
            for i in 0..<30 { render(i) }
            let before = OfficeScene.symbolVariants.count
            for i in 30..<330 { autoreleasepool { render(i) } }
            let after = OfficeScene.symbolVariants.count
            expect(before > 0, "Symbole werden gezählt (\(before) Varianten)")
            expect(after == before, "300 weitere Bilder → keine neuen Symbol-Varianten (\(before) → \(after))")

            // The wall display resolved, measured and drew all its texts on every frame (about 60 % of the scene's
            // drawing time, ~30 % CPU with the office open). Its content changes at most once a minute.
            print("Büro: Wand-Display nur bei Änderung neu gezeichnet (#1)")
            let date = Calendar.current.date(bySettingHour: 11, minute: 20, second: 0, of: now)!
            let td = date.timeIntervalSinceReferenceDate
            let cache = OfficeBackdrop()
            let bg = cache.images(dark: false, dayness: 1, scale: 2, now: td)
            func frame(_ i: Int, session: Double = 42) {
                let t = td + Double(i) / 30
                let (actors, overflow) = model.actors(for: figs, now: t)
                let scene = cache.withDisplay(OfficeScene(time: t, date: date.addingTimeInterval(Double(i) / 30), dark: false, daylight: true, actors: actors,
                                        overflow: overflow, hovered: nil, session: session, weekly: 18, plan: nil, cpu: 0.3, vacuum: .docked,
                                        working: 1, waiting: 2, backdrop: bg, fixedDayness: 1))
                _ = ImageRenderer(content: Canvas { c, _ in scene.draw(&c) }.frame(width: 1000, height: 600)).cgImage
            }
            frame(0)
            let d0 = OfficeScene.displayFaceDraws
            for i in 1..<300 { autoreleasepool { frame(i) } }
            let d1 = OfficeScene.displayFaceDraws
            expect(d1 == d0, "300 Bilder in derselben Minute → Display nicht neu gezeichnet (\(d1 - d0)×)")
            frame(300, session: 43)
            expect(OfficeScene.displayFaceDraws == d1 + 1, "Kontingent ändert sich → Display einmal neu gezeichnet")
        }

        print("Büro-Fenster: zeigt das Büro schon beim ersten Öffnen")
        do {
            // A new NSWindow already has an empty contentView; the office view was only installed when it was nil,
            // so the first open after launch showed an empty black window until it was closed and opened again.
            _ = NSApplication.shared
            let store = AppStore()
            let office = store.office
            office.show()
            expect(office.showsOfficeView, "erstes Öffnen → Büro-Ansicht im Fenster")
            office.close()
            office.show()
            expect(office.showsOfficeView, "erneutes Öffnen → Büro-Ansicht im Fenster")
            office.close()
            expect(!office.showsOfficeView, "geschlossen → Ansicht freigegeben")
        }

        print("Kontingent: letzte Minute vor dem Reset")
        do {
            let soon = Date().addingTimeInterval(30)
            expect(!resetText(soon).contains(" 0 "), "30 Sek. vor dem Reset → nicht „in 0 Min.“ (\(resetText(soon)))")
            expect(!freshWindowText(soon).contains(" 0 "), "Mitteilung 30 Sek. vorher → nicht „in 0 Min.“ (\(freshWindowText(soon)))")
            expect(resetText(Date().addingTimeInterval(150)).contains(" 2 "), "2½ Min. vorher → „in 2 Min.“")
        }

        print("Ruhezeiten mit Minuten")
        do {
            let suite = "agentbar.selftest.quiet"
            let d = UserDefaults(suiteName: suite)!
            defer { d.removePersistentDomain(forName: suite) }
            d.removePersistentDomain(forName: suite)
            func quiet(_ h: Int, _ m: Int) -> Bool { Notifier.quietNow(date(2026, 12, 20, h, m), calendar: cal, defaults: d) }
            // Settings saved before minutes existed: only the hour keys are stored
            d.set(true, forKey: Prefs.quietHours); d.set(22, forKey: Prefs.quietFrom); d.set(7, forKey: Prefs.quietTo)
            expect(!quiet(21, 59) && quiet(22, 0) && quiet(3, 0) && quiet(6, 59) && !quiet(7, 0),
                   "alte Einstellung 22 → 7 ohne Minuten gilt weiter (22:00 bis 6:59)")
            d.set(30, forKey: Prefs.quietFromMinute); d.set(6, forKey: Prefs.quietTo); d.set(45, forKey: Prefs.quietToMinute)
            expect(!quiet(22, 29) && quiet(22, 30) && quiet(6, 44) && !quiet(6, 45), "22:30 → 6:45 über Mitternacht")
            d.set(12, forKey: Prefs.quietFrom); d.set(15, forKey: Prefs.quietFromMinute); d.set(13, forKey: Prefs.quietTo); d.set(0, forKey: Prefs.quietToMinute)
            expect(!quiet(12, 14) && quiet(12, 15) && quiet(12, 59) && !quiet(13, 0), "12:15 → 13:00 am Tag")
            d.set(12, forKey: Prefs.quietTo); d.set(15, forKey: Prefs.quietToMinute)
            expect(!quiet(12, 15) && !quiet(0, 0), "gleiche Uhrzeit mit Minuten → aus")
            d.set(45, forKey: Prefs.quietToMinute)
            expect(quiet(12, 30) && !quiet(12, 45), "gleiche Stunde, andere Minuten → 12:15 bis 12:44")
            d.set(99, forKey: Prefs.quietFromMinute); d.set(30, forKey: Prefs.quietFrom)
            expect(Notifier.quietMinuteOfDay(d, Prefs.quietFrom, Prefs.quietFromMinute) == 23 * 60 + 59, "ungültige Werte → auf 23:59 begrenzt")
            d.set(false, forKey: Prefs.quietHours)
            expect(!quiet(12, 30), "ausgeschaltet → nie ruhig")
            let t = QuietTime.date(hour: 6, minute: 45, calendar: cal)
            expect(QuietTime.parts(t, calendar: cal) == (6, 45), "Zeitfeld: 6:45 hin und zurück")
        }

        print("Einstellungen mit eingeschalteten Ruhezeiten (Snapshot)")
        do {
            _ = NSApplication.shared
            Prefs.register()
            let store = AppStore()
            func render(quiet: Bool) -> NSBitmapImageRep? {
                // Registration domain only: nothing is written to the test's preferences
                UserDefaults.standard.register(defaults: [Prefs.quietHours: quiet, Prefs.quietFrom: 22, Prefs.quietFromMinute: 30,
                                                          Prefs.quietTo: 6, Prefs.quietToMinute: 45])
                let host = NSHostingView(rootView: SettingsView(height: 2600).environmentObject(store))
                let win = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 500, height: 2600), styleMask: .borderless, backing: .buffered, defer: false)
                win.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                defer { win.close() }
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
                host.cacheDisplay(in: host.bounds, to: rep)
                if let dir = ProcessInfo.processInfo.environment["AGENTBAR_SNAPSHOT_DIR"] {
                    try? rep.representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: dir).appendingPathComponent("settings-quiet-\(quiet ? "on" : "off").png"))
                }
                return rep
            }
            let off = render(quiet: false), on = render(quiet: true)
            expect(on != nil && on!.pixelsWide >= 500 && on!.pixelsHigh >= 2600, "Einstellungen mit Ruhezeiten werden gezeichnet")
            expect(on?.tiffRepresentation != off?.tiffRepresentation, "eingeschaltete Ruhezeiten zeigen zusätzlich die Uhrzeiten")
            UserDefaults.standard.register(defaults: [Prefs.quietHours: false, Prefs.quietFrom: 22, Prefs.quietFromMinute: 0,
                                                      Prefs.quietTo: 7, Prefs.quietToMinute: 0])
        }

        print("Einstellungen zeigen Hinweise wie das Menü (z. B. Hooks-Fehler)")
        do {
            let store = AppStore()
            func render() -> Data? {
                let host = NSHostingView(rootView: SettingsView(height: 2600).environmentObject(store))
                let win = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 500, height: 2600), styleMask: .borderless, backing: .buffered, defer: false)
                win.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                defer { win.close() }
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
                host.cacheDisplay(in: host.bounds, to: rep)
                if store.message != nil, let dir = ProcessInfo.processInfo.environment["AGENTBAR_SNAPSHOT_DIR"] {
                    try? rep.representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: dir).appendingPathComponent("settings-message.png"))
                }
                return rep.tiffRepresentation
            }
            store.message = nil
            let without = render()
            store.message = "settings.json: " + L("settings.json ist kein JSON-Objekt", "settings.json is not a JSON object")
            let with = render()
            store.message = nil
            expect(without != nil && with != without, "Fehler beim Einrichten der Hooks steht auch in den Einstellungen")
        }

        print("Erster Start ohne Claude Code")
        do {
            let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("agentbar-firstrun-\(getpid())")
            try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: home) }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            p.arguments = ["--first-run"]
            p.environment = ProcessInfo.processInfo.environment.merging(["CFFIXED_USER_HOME": home.path, "HOME": home.path]) { $1 }
            try? p.run(); p.waitUntilExit()
            expect(p.terminationStatus == 0, "erste Sitzung und ihre Änderungen erscheinen ohne Neustart (Code \(p.terminationStatus))")
        }

        print("Sprache: \(Lang.isGerman ? "Deutsch" : "Englisch")")
        print(failures == 0 ? "\nAlle Tests bestanden." : "\n\(failures) Test(s) fehlgeschlagen.")
        exit(failures == 0 ? 0 : 1)
    }
}
