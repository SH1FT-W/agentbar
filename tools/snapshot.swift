// Rendert Büro + Dropdown als PNG nach build/ (ohne Menüleiste). Aufruf: ./build.sh snapshot [--live]
import SwiftUI

@main
struct Snap {
    @MainActor static func main() async {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        Prefs.register()
        let now = Date()
        // Aktivität kommt wie in der App aus describeTool – Werkzeugname explizit, damit nichts an der Sprache hängt
        func s(_ id: String, _ cwd: String, _ title: String?, _ st: AgentStatus, _ tool: String, _ input: [String: Any], _ ago: Double, helpers: Int = 0, ctx: Double = 0.2) -> AgentSession {
            AgentSession(id: id, source: .cli, cwd: "/Users/x/\(cwd)", title: title, model: "claude-opus-5-5", permissionMode: "auto",
                         status: st, activity: tool.isEmpty ? "" : describeTool(tool, input), tool: tool,
                         lastText: L("Build ist grün, alle 42 Tests bestanden.", "Build is green, all 42 tests passed."), lastActivity: now.addingTimeInterval(-ago),
                         tokens: ["claude-sonnet-4-5": TokenTally(input: 1200, cacheWrite: 50000, cacheRead: 900000, output: 30000)],
                         subagents: (0..<helpers).map { SubAgent(id: "h\($0)", type: "Explore", description: L("Sucht Dateien", "Finding files"), working: true,
                                                                activity: describeTool("Read", ["file_path": "/x/App.swift"]), lastActivity: now) },
                         hostBundle: "com.apple.Terminal", tty: nil, usesHooks: true,
                         contextUsed: Int(ctx * 1_000_000), contextWindow: 1_000_000)
        }
        // Kontext-Füllstände so gewählt, dass alle Müdigkeitsstufen vorkommen
        var demo = [
            s("1", "weather-app", L("Radar-Ansicht bauen", "Build radar view"), .working, "Edit", ["file_path": "/x/RadarView.swift"], 5, helpers: 3, ctx: 0.22),
            s("2", "api-server", nil, .waiting, "Bash", ["command": "git push"], 20, ctx: 0.62),
            s("3", "portfolio", L("Dunkelmodus", "Dark mode"), .done, "", [:], 30, ctx: 0.35),
            s("4", "photo-sorter", nil, .working, "Bash", ["command": "swift build"], 3, ctx: 0.82),
            s("5", "recipes", nil, .idle, "", [:], 2000, ctx: 0.58),
            s("6", "home-lab", nil, .error, "", [:], 40, ctx: 0.93),
            s("7", "blog", nil, .idle, "", [:], 400, ctx: 0.4),
            s("8", "chess-engine", nil, .working, "WebSearch", [:], 50, ctx: 0.96),
        ]
        // Zwei Sitzungen von einem anderen Mac (Andere Macs)
        for i in [3, 6] { demo[i].device = "iMac" }
        let model = OfficeModel()
        let cal = Calendar.current
        if CommandLine.arguments.contains("--bench") { bench(demo, cached: !CommandLine.arguments.contains("--nocache")); return }
        let backdrop = OfficeBackdrop()
        let forecast = QuotaForecast(percentPerHour: 9, exhaustsAt: cal.date(bySettingHour: 16, minute: 40, second: 0, of: now))
        func render(_ name: String, _ date: Date, _ t: Double, dark: Bool, sessions: [AgentSession], hovered: String? = nil, weather: Weather? = Weather.fake, festive: Festive = .none) {
            let (actors, overflow) = model.actors(for: sessions, now: t)
            let bg = backdrop.images(dark: dark, dayness: OfficeScene.dayness(date: date, dark: dark, daylight: true), scale: 2, now: t, weather: weather, date: date)
            let scene = OfficeScene(time: t, date: date, dark: dark, daylight: true, actors: actors, overflow: overflow,
                                    hovered: hovered, session: 42, weekly: 18, plan: "Max 20×", cpu: 0.3,
                                    vacuum: OfficeScene.lightsOn(date: date, dark: dark, daylight: true) ? .docked : VacuumState(loop: t * 40, spur: 0), working: 3, waiting: 1,
                                    forecast: forecast, todayTokens: 12_400_000, backdrop: bg, weather: weather, festive: festive)
            let view = Canvas { ctx, size in scene.draw(&ctx) }.frame(width: 1000, height: 600)
            let r = ImageRenderer(content: view); r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: name.hasPrefix("weather-") || name.hasPrefix("festive-") || name.hasPrefix("coffee-") || name.hasPrefix("season-") || name.hasPrefix("labels-") ? "build/\(name).png" : "build/office-\(name).png"))
            }
        }
        // ./build.sh snapshot --festive → build/festive-*.png (Advent bis Neujahr)
        if CommandLine.arguments.contains("--festive") {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
            let shots: [(String, String, Bool, String?)] = [
                ("1-advent", "2026-11-30 10:30", false, nil), ("2-nikolaus", "2026-12-06 17:40", false, "cloudy"),
                ("3-advent3", "2026-12-14 21:00", true, nil), ("4-heiligabend", "2026-12-24 19:00", true, "snow"),
                ("4-heiligabend-tag", "2026-12-24 12:00", false, "snow"),
                ("5-silvester", "2026-12-31 23:58", true, "clear,4"), ("6-neujahr", "2027-01-01 10:30", false, "partly"),
                ("7-winter-kalt", "2027-01-20 10:30", false, "snow,-4"), ("8-sommer-heiss", "2027-07-15 13:00", false, "clear,31"),
            ]
            OfficeScene.sunTimes = (8.3, 16.4)     // Mitteleuropa im Dezember
            for (name, ds, dark, wk) in shots {
                let d = f.date(from: ds)!
                var t = d.timeIntervalSinceReferenceDate
                let fest = Festive.compute(d, cal: cal)
                if fest.fireworks >= 1 { t += 1.4 }
                render("festive-\(name)", d, t, dark: dark, sessions: demo, weather: wk.flatMap { Weather.fake($0) }, festive: fest)
                // Vorher = Stand vor diesem Update: Wetter-Optik ja, aber keine Outfits (mildes Wetter, keine Deko)
                var before = wk.flatMap { Weather.fake($0) }
                before?.temperature = 12
                render("festive-\(name)-ohne", d, t, dark: dark, sessions: demo, weather: before)
            }
            print("Festbilder in build/")
            return
        }
        // ./build.sh snapshot --coffee → build/coffee-*.png: zwei werden fertig und holen sich Kaffee (Plausch, Rückweg, Tasse)
        if CommandLine.arguments.contains("--coffee") {
            let date = cal.date(bySettingHour: 8, minute: 30, second: 0, of: now)!       // morgens: fast alle wollen Kaffee
            let t0 = date.timeIntervalSinceReferenceDate
            let m = model
            var work = demo
            for i in work.indices { work[i].status = .working }
            _ = m.actors(for: work, now: t0)
            var fin = work
            fin[0].status = .done; fin[3].status = .done; fin[6].status = .done
            _ = m.actors(for: fin, now: t0 + 1)
            var t = t0 + 1
            var n = 0
            while t < t0 + 60 {
                t += 0.5
                let (acts, _) = m.actors(for: fin, now: t)
                let frame = Int((t - t0) * 2)
                if frame % 6 == 0 && acts.contains(where: { if case .coffee = $0.place { return true }; return $0.cup || $0.mug }) {
                    n += 1
                    render("coffee-\(String(format: "%02d", n))", date, t, dark: false, sessions: fin)
                }
            }
            // Zwei kurz nacheinander fertig → einer brüht, einer wartet (Plausch)
            var two = fin
            for i in two.indices { two[i].status = .working }
            _ = m.actors(for: two, now: t + 1)
            two[1].status = .done; two[4].status = .done; two[7].status = .done
            var u = t + 2
            _ = m.actors(for: two, now: u)
            var chats = 0
            while u < t + 60 && chats < 3 {
                u += 0.5
                let (acts, _) = m.actors(for: two, now: u)
                if acts.filter({ if case .coffee = $0.place, $0.pose == .standing { return true }; return false }).count == 2 {
                    chats += 1; render("coffee-chat\(chats)", date, u + Double(chats) * 2.6, dark: false, sessions: two); u += 2
                }
            }
            render("coffee-night", cal.date(bySettingHour: 22, minute: 0, second: 0, of: now)!, t, dark: true, sessions: fin)
            print("Kaffeebilder in build/ (\(n))")
            return
        }
        // ./build.sh snapshot --labels → build/labels-*.png: name tags of walking figures passing seated ones, and a full sofa
        if CommandLine.arguments.contains("--labels") {
            let date = cal.date(bySettingHour: 11, minute: 0, second: 0, of: now)!
            let t0 = date.timeIntervalSinceReferenceDate
            let m = model
            var work = demo
            for i in work.indices { work[i].status = .working }
            _ = m.actors(for: work, now: t0)
            _ = m.actors(for: work, now: t0 + 30)
            // Three go on a break at once: they walk past the desks to the sofa
            var brk = work
            for i in [1, 3, 7] { brk[i].status = .idle; brk[i].lastActivity = date }
            var t = t0 + 31
            var n = 0
            while t < t0 + 40 && n < 4 {
                t += 0.25
                let (acts, _) = m.actors(for: brk, now: t)
                let walkers = acts.filter { if case .walking = $0.pose { return true }; return false }
                let near = walkers.contains { w in acts.contains { o in
                    if case .walking = o.pose { return false }
                    return o.id != w.id && abs(o.point.x - w.point.x) < 40 && o.point.y < w.point.y && w.point.y - o.point.y < 90 } }
                if near { n += 1; render("labels-walk\(n)", date, t, dark: false, sessions: brk); t += 0.75 }
            }
            render("labels-sofa", date, t0 + 120, dark: false, sessions: brk)
            render("labels-sofa-dark", date, t0 + 121, dark: true, sessions: brk)
            print("Label images in build/ (\(n) walking)")
            return
        }
        // ./build.sh snapshot --seasons → build/season-*.png: Bäume und Wiese übers Jahr, dazu Halloween, Valentinstag, Ostern
        if CommandLine.arguments.contains("--seasons") {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
            let shots: [(String, String, Bool, String?)] = [
                ("01-januar", "2027-01-15 11:00", false, nil), ("02-valentin", "2027-02-14 11:00", false, nil),
                ("02-valentin-abend", "2027-02-14 20:30", true, nil), ("03-maerz", "2027-03-15 11:00", false, nil),
                ("04-ostern-palmsonntag", "2027-03-21 11:00", false, nil), ("04-ostersonntag", "2027-03-28 11:00", false, nil),
                ("05-april", "2027-04-15 11:00", false, nil), ("06-mai", "2027-05-10 11:00", false, nil),
                ("07-juli", "2027-07-10 11:00", false, nil), ("08-september", "2026-09-20 11:00", false, nil),
                ("09-oktober", "2026-10-15 11:00", false, nil), ("10-halloween-woche", "2026-10-27 11:00", false, "cloudy"),
                ("11-halloween-abend", "2026-10-31 20:30", true, nil), ("11-halloween-tag", "2026-10-31 11:00", false, nil),
                ("12-november", "2026-11-12 11:00", false, nil), ("13-dezember-schnee", "2026-12-10 11:00", false, "snow,-2"),
            ]
            for (name, ds, dark, wk) in shots {
                let d = f.date(from: ds)!
                let t = d.timeIntervalSinceReferenceDate
                render("season-\(name)", d, t, dark: dark, sessions: demo, weather: wk.flatMap { Weather.fake($0) }, festive: Festive.compute(d, cal: cal))
            }
            print("Jahreszeitenbilder in build/")
            return
        }
        // ./build.sh snapshot --halloween → build/season-halloween-*.png: costumes on many figures (desk, sofa, standing,
        // coffee, walking) plus the empty office to check where the pumpkins stand
        if CommandLine.arguments.contains("--halloween") {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
            let names = ["notes", "maps", "shop", "music", "garden", "travel", "budget", "fitness", "quiz", "cards", "pixel", "tasks", "lamp", "clock"]
            // Pick session IDs so that every costume shows up (the costume follows from ID and day)
            let evening = f.date(from: "2026-10-31 20:30")!
            let eveDay = cal.ordinality(of: .day, in: .era, for: evening) ?? 0
            let eveFest = Festive.compute(evening, cal: cal)
            let wanted: [Outfit.Costume] = [.witch, .vampire, .skeleton, .pumpkin, .wizard, .mummy, .devil, .cat, .cat, .devil, .vampire, .pumpkin, .mummy, .witch]
            var used = Set<String>()
            func idFor(_ c: Outfit.Costume) -> String {
                for k in 0..<5000 where !used.contains("hw\(k)") {
                    if Outfit.pick(id: "hw\(k)", day: eveDay, festive: eveFest, temperature: nil, walking: false).costume == c { used.insert("hw\(k)"); return "hw\(k)" }
                }
                return "hw-none"
            }
            var crowd: [AgentSession] = []
            for (i, n) in names.enumerated() {
                let st: AgentStatus = i < 8 ? [.working, .working, .waiting, .working, .done, .working, .error, .working][i] : .idle
                crowd.append(s(idFor(wanted[i]), n, nil, st, st == .working ? "Edit" : "", st == .working ? ["file_path": "/x/A.swift"] : [:], st == .idle ? 600 : 20, ctx: 0.3))
            }
            for (name, ds, dark) in [("tag", "2026-10-31 11:00", false), ("abend", "2026-10-31 20:30", true)] {
                let d = f.date(from: ds)!
                let t = d.timeIntervalSinceReferenceDate
                let fest = Festive.compute(d, cal: cal)
                render("season-halloween-leer-\(name)", d, t, dark: dark, sessions: [], weather: nil, festive: fest)
                let m = OfficeModel()
                let (acts, over) = m.actors(for: crowd, now: t)
                _ = (acts, over)
                let backdrop2 = OfficeBackdrop()
                let bg = backdrop2.images(dark: dark, dayness: OfficeScene.dayness(date: d, dark: dark, daylight: true), scale: 2, now: t, weather: nil, date: d)
                let scene = OfficeScene(time: t, date: d, dark: dark, daylight: true, actors: acts, overflow: over, hovered: nil, session: 42, weekly: 18, plan: "Max 20×", cpu: 0.3,
                                        vacuum: OfficeScene.lightsOn(date: d, dark: dark, daylight: true) ? .docked : VacuumState(loop: t * 40, spur: 0), working: 5, waiting: 1,
                                        forecast: forecast, todayTokens: 12_400_000, backdrop: bg, weather: nil, festive: fest)
                let view = Canvas { ctx, size in scene.draw(&ctx) }.frame(width: 1000, height: 600)
                let r = ImageRenderer(content: view); r.scale = 2
                if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/season-halloween-\(name).png"))
                }
                // Walking and coffee: everyone works, then three finish and fetch coffee
                let m2 = OfficeModel()
                var work = Array(crowd.prefix(8))
                for i in work.indices { work[i].status = .working }
                _ = m2.actors(for: work, now: t)
                work[0].status = .done; work[3].status = .done; work[5].status = .done
                var u = t + 1, n = 0
                while u < t + 40 && n < 2 {
                    u += 0.5
                    let (a2, o2) = m2.actors(for: work, now: u)
                    let walking = a2.filter { if case .walking = $0.pose { return true }; return false }.count
                    let coffee = a2.filter { if case .coffee = $0.place { return true }; return false }.count
                    if (n == 0 && walking >= 2) || (n == 1 && coffee >= 1) {
                        n += 1
                        let sc = OfficeScene(time: u, date: d, dark: dark, daylight: true, actors: a2, overflow: o2, hovered: nil, session: 42, weekly: 18, plan: "Max 20×", cpu: 0.3,
                                             vacuum: .docked, working: 5, waiting: 0, forecast: forecast, todayTokens: 12_400_000, backdrop: bg, weather: nil, festive: fest)
                        let v = Canvas { ctx, size in sc.draw(&ctx) }.frame(width: 1000, height: 600)
                        let rr = ImageRenderer(content: v); rr.scale = 2
                        if let img = rr.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                            try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/season-halloween-\(name)-\(n == 1 ? "laufen" : "kaffee").png"))
                        }
                    }
                }
            }
            print("Halloween-Bilder in build/")
            return
        }
        // ./build.sh snapshot --moments → build/season-moment-*.png: Sternschnuppe, Vögel, Regenbogen, Schneemann, Freitags-Pizza
        if CommandLine.arguments.contains("--moments") {
            func find(_ start: Date, _ hit: (Double) -> Bool) -> (Date, Double) {
                var t = start.timeIntervalSinceReferenceDate
                var n = 0
                while !hit(t) && n < 400_000 { t += 0.25; n += 1 }
                return (Date(timeIntervalSinceReferenceDate: t), t)
            }
            let night = cal.date(bySettingHour: 23, minute: 0, second: 0, of: now)!
            let (sd, st) = find(night) { Moments.shootingStar($0).map { $0.t > 0.3 && $0.t < 0.7 } ?? false }
            render("season-moment-sternschnuppe", sd, st, dark: true, sessions: demo, weather: Weather.fake("clear"))
            let day = cal.date(bySettingHour: 11, minute: 0, second: 0, of: now)!
            let (bd, bt) = find(day) { Moments.birds($0).map { $0.t > 0.3 && $0.t < 0.36 } ?? false }
            render("season-moment-voegel", bd, bt, dark: false, sessions: demo, weather: Weather.fake("partly"))
            var rain = day.timeIntervalSinceReferenceDate
            while (UInt64(rain / 3600) &* 0x2545F4914F6CDD1D) >> 60 >= 6 { rain += 3600 }
            render("season-moment-regenbogen", day, rain, dark: false, sessions: demo, weather: Weather.fake("drizzle"))
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
            let jan = f.date(from: "2027-01-20 11:00")!
            render("season-moment-schneemann", jan, jan.timeIntervalSinceReferenceDate, dark: false, sessions: demo, weather: Weather.fake("partly,-3").map { var w = $0; w.snowCover = 1; return w })
            let fri = f.date(from: "2026-10-16 12:30")!
            render("season-moment-pizza", fri, fri.timeIntervalSinceReferenceDate, dark: false, sessions: demo)
            print("Momentbilder in build/")
            return
        }
        // ./build.sh snapshot --weather → build/weather-<art>-<tag|nacht>.png (Vergleichsbilder fürs Wetter)
        if CommandLine.arguments.contains("--weather") {
            for kind in Weather.Kind.allCases {
                for (label, hour, dark) in [("tag", 11, false), ("nacht", 22, true)] {
                    let d = cal.date(bySettingHour: hour, minute: 20, second: 0, of: now)!
                    var t = d.timeIntervalSinceReferenceDate
                    if kind == .thunder { while !OfficeScene.flashActive(time: t) { t += 0.05 } }   // Moment mit Blitz
                    render("weather-\(kind.rawValue)-\(label)", d, t, dark: dark, sessions: demo, weather: Weather.fake(kind.rawValue))
                }
            }
            // Echte Sonnenzeiten im Dezember (Aufgang 8:20, Untergang 16:20): um 16:45 ist es schon Abend
            OfficeScene.sunTimes = (8.33, 16.33)
            let dec = cal.date(bySettingHour: 16, minute: 45, second: 0, of: now)!
            render("weather-dezember-1645", dec, dec.timeIntervalSinceReferenceDate, dark: false, sessions: demo, weather: Weather.fake("snow"))
            OfficeScene.sunTimes = nil
            print("Wetterbilder in build/")
            return
        }
        for (name, hour, dark) in [("day", 11, false), ("dusk", 19, false), ("night", 23, true), ("dawn", 7, false), ("day-dark", 13, true)] {
            let date = cal.date(bySettingHour: hour, minute: 20, second: 0, of: now)!
            render(name, date, date.timeIntervalSinceReferenceDate, dark: dark, sessions: demo)
        }
        // Überfahren + Laufwege
        let date = cal.date(bySettingHour: 15, minute: 5, second: 0, of: now)!
        let t = date.timeIntervalSinceReferenceDate
        render("hover", date, t, dark: false, sessions: demo, hovered: "2")
        // Volle Lounge: 7 von 8 machen Pause, einer geht gerade (vordere Reihe → Kaffee-Ecke/Hocker)
        var lounge = demo
        for i in [0, 1, 2, 4, 5, 6] { lounge[i].status = .idle }
        let settle = t + 100
        _ = model.actors(for: lounge, now: t + 1)
        render("lounge", date, settle, dark: false, sessions: lounge)
        var walk = lounge
        walk[3].status = .idle
        _ = model.actors(for: walk, now: settle)
        for (i, dt) in [0.6, 1.8, 3.2, 4.6].enumerated() { render("walk\(i + 1)", date, settle + dt, dark: false, sessions: walk) }
        render("lounge-full", date, settle + 30, dark: false, sessions: walk)
        // Neue Sitzung kommt hinten rechts herein
        var arrive = Array(demo.prefix(7))
        _ = model.actors(for: arrive, now: settle + 40)
        arrive.append(demo[7])
        _ = model.actors(for: arrive, now: settle + 41)
        for (i, dt) in [0.8, 2.5, 4.5, 6.5].enumerated() { render("arrive\(i + 1)", date, settle + 41 + dt, dark: false, sessions: arrive) }
        // Beendete Sitzung (vordere Reihe) geht zur Tür, eine andere wechselt den Status (kurzer Lichtring)
        var leave = arrive
        leave.remove(at: 3)
        leave[0].status = .waiting
        _ = model.actors(for: leave, now: settle + 60)
        for (i, dt) in [0.3, 2.0, 4.0, 6.5].enumerated() { render("leave\(i + 1)", date, settle + 60 + dt, dark: false, sessions: leave) }
        // Pause gibt den Tisch frei: zwei gehen in die Lounge, zwei neue arbeitende bekommen deren Tische
        let free = OfficeModel()
        var busy = Array(demo.prefix(8))
        for i in busy.indices { busy[i].status = .working }
        _ = free.actors(for: busy, now: settle)
        busy[0].status = .idle; busy[1].status = .idle
        _ = free.actors(for: busy, now: settle + 1)
        var more = busy
        more.append(s("9", "notes", nil, .working, "Read", ["file_path": "/x/a.md"], 1))
        more.append(s("10", "maps", nil, .working, "Grep", [:], 1))
        let (fa, fo) = free.actors(for: more, now: settle + 40)
        print("Tischvergabe: \(fa.count) Figuren, \(fo) im Nebenraum (erwartet 10/0)")
        // Dropdown mit Demo-Daten
        let store = AppStore()
        store.monitor.inject(demo)
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        for (name, dark) in [("light", false), ("dark", true)] {
            shot(AnyView(MenuView(expanded: "1").environmentObject(store).environmentObject(store.monitor).environmentObject(store.quota).environmentObject(store.updater).environmentObject(store.stats)), "build/menu-\(name).png", dark)
        }
    }

    /// Grobe Frame-Zeit: rendert die Szene wiederholt offscreen (1000×600 @2x) und misst die Zeit je Bild.
    @MainActor static func bench(_ demo: [AgentSession], cached: Bool) {
        let model = OfficeModel()
        let cal = Calendar.current
        let backdrop = OfficeBackdrop()
        do {
            let date = cal.date(bySettingHour: 11, minute: 20, second: 0, of: Date())!
            let t = date.timeIntervalSinceReferenceDate
            let (actors, overflow) = OfficeModel().actors(for: demo, now: t)
            func png() -> Data? {
                let scene = OfficeScene(time: t, date: date, dark: false, daylight: true, actors: actors, overflow: overflow, hovered: nil,
                                        session: 42, weekly: 18, plan: nil, cpu: 0.3, vacuum: .docked, working: 3, waiting: 1)
                let r = ImageRenderer(content: Canvas { ctx, _ in scene.draw(&ctx) }.frame(width: 1000, height: 600)); r.scale = 2
                return r.nsImage?.tiffRepresentation
            }
            let a = png(), b = png(); print("Namensschild-Cache über Bilder hinweg identisch: \(a != nil && a == b) (\(a?.count ?? 0) Bytes)")
            // Cached wall display must look like the directly drawn one
            let bg = backdrop.images(dark: false, dayness: 1, scale: 2, now: t, date: date)
            let scene = OfficeScene(time: t, date: date, dark: false, daylight: true, actors: actors, overflow: overflow, hovered: nil,
                                    session: 42, weekly: 18, plan: nil, cpu: 0.3, vacuum: .docked, working: 3, waiting: 1, backdrop: bg, fixedDayness: 1)
            func pixels(_ s: OfficeScene) -> [UInt8] {
                let r = ImageRenderer(content: Canvas { ctx, _ in s.draw(&ctx) }.frame(width: 1000, height: 600)); r.scale = 2
                guard let cg = r.cgImage, let data = cg.dataProvider?.data else { return [] }
                return Array(UnsafeBufferPointer(start: CFDataGetBytePtr(data), count: CFDataGetLength(data)))
            }
            let direct = pixels(scene), viaCache = pixels(backdrop.withDisplay(scene))
            let diffs = zip(direct, viaCache).map { abs(Int($0) - Int($1)) }
            print("Display-Cache gegen direkt: \(direct.count == viaCache.count ? "gleich groß" : "GRÖSSE ANDERS"), max. Abweichung \(diffs.max() ?? -1), Bytes > 8 daneben: \(diffs.filter { $0 > 8 }.count)")
        }
        for (name, hour, dark) in [("day", 11, false), ("night", 23, true)] {
            let date = cal.date(bySettingHour: hour, minute: 20, second: 0, of: Date())!
            let t0 = date.timeIntervalSinceReferenceDate
            _ = model.actors(for: demo, now: t0)
            let n = 120
            var start = Date()
            for i in 0..<n + 5 {
                if i == 5 { start = Date() }   // Aufwärmen (Caches)
                let t = t0 + Double(i) / 30
                let (actors, overflow) = model.actors(for: demo, now: t)
                let bg = cached ? backdrop.images(dark: dark, dayness: OfficeScene.dayness(date: date, dark: dark, daylight: true), scale: 2, now: t, weather: Weather.fake) : nil
                let scene = OfficeScene(time: t, date: date.addingTimeInterval(Double(i) / 30), dark: dark, daylight: true, actors: actors, overflow: overflow,
                                        hovered: nil, session: 42, weekly: 18, plan: "Max 20×", cpu: 0.3,
                                        vacuum: VacuumState(loop: t * 40, spur: 0), working: 3, waiting: 1, backdrop: bg, weather: Weather.fake)
                let shown = cached ? backdrop.withDisplay(scene) : scene
                let r = ImageRenderer(content: Canvas { ctx, size in shown.draw(&ctx) }.frame(width: 1000, height: 600)); r.scale = 2
                _ = r.cgImage
            }
            print("\(name): \(String(format: "%.1f", Date().timeIntervalSince(start) / Double(n) * 1000)) ms/Bild")
        }
    }

    @MainActor static func shot(_ view: AnyView, _ path: String, _ dark: Bool) {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        let win = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
        win.contentView = host
        win.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        win.close()
    }
}
