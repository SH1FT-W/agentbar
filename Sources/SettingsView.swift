import SwiftUI
import UserNotifications

enum SettingsWindow {
    private static var window: NSWindow?

    @MainActor static func show(_ store: AppStore) {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView().environmentObject(store))
            // Nur Mindestgröße vom Inhalt – die Höhe ist frei veränderbar, das Formular scrollt
            host.sizingOptions = [.minSize]
            let w = NSWindow(contentViewController: host)
            w.title = L("AgentBar-Einstellungen", "AgentBar Settings")
            w.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
            w.setContentSize(NSSize(width: 500, height: 680))
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Aufbau wie die Systemeinstellungen in macOS 26/27: kompakter Kopf, darunter gruppierte Abschnitte,
/// jede Zeile mit farbigem Symbol-Plättchen. Das Fenster ist in der Höhe veränderbar, das Formular scrollt.
struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @AppStorage(Prefs.notifyWaiting) private var notifyWaiting = true
    @AppStorage(Prefs.notifyDone) private var notifyDone = true
    @AppStorage(Prefs.notifyError) private var notifyError = true
    @AppStorage(Prefs.notifyQuota) private var notifyQuota = true
    @AppStorage(Prefs.notifyUpdate) private var notifyUpdate = true
    @AppStorage(Prefs.notifyContext) private var notifyContext = true
    @AppStorage(Prefs.notifyStalled) private var notifyStalled = false
    @AppStorage(Prefs.quietHours) private var quietHours = false
    @AppStorage(Prefs.quietFrom) private var quietFrom = 22
    @AppStorage(Prefs.quietTo) private var quietTo = 7
    @AppStorage(Prefs.quietFromMinute) private var quietFromMinute = 0
    @AppStorage(Prefs.quietToMinute) private var quietToMinute = 0
    @AppStorage(Prefs.notifyPeers) private var notifyPeers = false
    @AppStorage(Prefs.quotaThreshold) private var threshold = 80.0
    @AppStorage(Prefs.quotaThreshold2) private var threshold2 = 95.0
    @AppStorage(Prefs.notifyDelay) private var notifyDelay = 20.0
    @AppStorage(Prefs.notifyWhenFrontmost) private var whenFront = false
    @AppStorage(Prefs.showCount) private var showCount = true
    @AppStorage(Prefs.showQuota) private var showQuota = false
    @AppStorage(Prefs.visibleHours) private var hours = 2.0
    @AppStorage(Prefs.officeFloating) private var floating = true
    @AppStorage(Prefs.officeOpacity) private var opacity = 1.0
    @AppStorage(Prefs.officeDaylight) private var daylight = true
    @AppStorage(Prefs.weatherEnabled) private var weatherEnabled = false
    @AppStorage(Prefs.officeFestive) private var festive = true
    @AppStorage(Prefs.weatherPlace) private var weatherPlace = ""
    @State private var placeInput = ""
    @State private var placeSearching = false
    @State private var placeProblem: String?     // Hinweis unter „Wetter-Ort“: nicht gefunden oder offline
    @AppStorage(Prefs.quotaEnabled) private var quotaEnabled = true
    @AppStorage(Prefs.peersEnabled) private var peersEnabled = false
    @AppStorage(Prefs.peerCode) private var peerCode = ""
    @AppStorage(Prefs.keepAwake) private var keepAwake = KeepAwakeMode.off.rawValue
    @State private var codeInput = ""
    @State private var codeInvalid = false
    @State private var notificationsDenied = false
    @State private var copied = false
    @State private var codeCopied = false
    @State private var confirmNewCode = false
    /// Feste Höhe nur für Snapshots (ganzes Formular auf einem Bild); nil = Fenster bestimmt die Höhe.
    var height: CGFloat? = nil

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    // Own tile instead of the app icon, like the header icons in System Settings: Clawd from the menu bar
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.gradient)
                        Image(nsImage: MenuBarIcon.make(waiting: false, working: true))
                            .renderingMode(.template).resizable().interpolation(.high)
                            .frame(width: 24, height: 24).foregroundStyle(.white)
                    }
                    .frame(width: 34, height: 34)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("AgentBar").font(.system(size: 13, weight: .semibold))
                        Text(L("Deine Claude-Agenten im Blick – direkt in der Menüleiste.", "Keep an eye on your Claude agents – right in the menu bar."))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }

            // Results of actions started here (hooks, login item) also show here, not only in the menu
            if let msg = store.message {
                Section {
                    Notice(text: msg) { store.message = nil }
                }
            }

            Section(L("Allgemein", "General")) {
                Toggle(isOn: Binding(get: { store.loginItemEnabled }, set: { store.setLoginItem($0) })) {
                    SettingLabel(L("Beim Anmelden starten", "Launch at login"), "power", .gray)
                }
                Picker(selection: $keepAwake) {
                    ForEach(KeepAwakeMode.allCases) { Text($0.label).tag($0.rawValue) }
                } label: {
                    SettingLabel(L("Wach bleiben", "Keep awake"), "cup.and.saucer.fill", .brown,
                                 note: L("Verhindert den Ruhezustand des Macs.", "Keeps your Mac from sleeping."))
                }
                .onChange(of: keepAwake) { store.updateKeepAwake() }
                LabeledContent {
                    if let problem = store.hotKeyProblem {
                        Text(problem).font(.caption).foregroundStyle(.orange).lineLimit(2).multilineTextAlignment(.trailing)
                    }
                    KeyCap(text: "⌃⌥A")
                } label: {
                    SettingLabel(L("Büro ein- und ausblenden", "Show or hide Office"), "keyboard", .gray,
                                 note: L("Tastenkürzel, fest eingestellt.", "Keyboard shortcut, fixed."))
                }
            }

            Section(L("Mitteilungen", "Notifications")) {
                if notificationsDenied {
                    LabeledContent {
                        Button(L("Öffnen …", "Open…")) { openSettings("com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")") }
                    } label: {
                        SettingLabel(L("In macOS ausgeschaltet", "Turned off in macOS"), "bell.slash.fill", .orange,
                                     note: L("AgentBar darf keine Mitteilungen zeigen – in den Systemeinstellungen erlauben.", "AgentBar isn’t allowed to show notifications – allow it in System Settings."))
                    }
                }
                Toggle(isOn: $notifyWaiting) { SettingLabel(L("Wenn ein Agent dich braucht", "When an agent needs you"), "hand.raised.fill", .orange) }
                Toggle(isOn: $notifyDone) { SettingLabel(L("Wenn ein Agent fertig ist", "When an agent is done"), "checkmark", .green) }
                Toggle(isOn: $notifyError) { SettingLabel(L("Bei Fehlern", "On errors"), "exclamationmark", .red) }
                if notifyWaiting || notifyDone || notifyError {
                    Picker(selection: $notifyDelay) {
                        ForEach([0.0, 10, 20, 30, 60, 120], id: \.self) { Text(delayText($0)).tag($0) }
                    } label: {
                        SettingLabel(L("Erst melden nach", "Notify after"), "timer", .gray,
                                     note: L("Freigaben spätestens nach 10 Sek. Kurze Pausen bleiben still, jeder Wartezustand meldet sich nur einmal.",
                                             "Permission prompts after 10 s at most. Short pauses stay quiet; each waiting state notifies only once."))
                    }
                }
                Toggle(isOn: $notifyContext) {
                    SettingLabel(L("Kontext fast voll", "Context almost full"), "text.line.last.and.arrowtriangle.forward", .orange,
                                 note: L("Ab 85 % des Kontextfensters.", "At 85% of the context window."))
                }
                Toggle(isOn: $notifyStalled) {
                    SettingLabel(L("Agent hängt vielleicht", "Agent may be stuck"), "hourglass", .yellow,
                                 note: L("Arbeitet seit 10 Minuten ohne neues Lebenszeichen.", "Working for 10 minutes without any new activity."))
                }
                Toggle(isOn: $notifyQuota) {
                    SettingLabel(L("Kontingent wird knapp", "Usage running low"), "gauge.with.needle.fill", .pink,
                                 note: quotaEnabled ? nil : L("Braucht „Kontingent abrufen“.", "Needs “Fetch usage”."))
                }
                    .disabled(!quotaEnabled)
                if notifyQuota, quotaEnabled {
                    // The second warning always lies above the first
                    thresholdRow(L("Warnen ab", "Warn at"), $threshold, range: 50...95, note: L("Für das 5-Stunden- und das 7-Tage-Fenster, je einmal.",
                                                                               "For the 5-hour and the 7-day window, once each."))
                    thresholdRow(L("Nochmal ab", "Again at"), $threshold2, range: (threshold + 5)...100)
                        .onChange(of: threshold) { _, t in if threshold2 <= t { threshold2 = min(100, t + 5) } }
                }
                Toggle(isOn: $notifyUpdate) { SettingLabel(L("Neue AgentBar-Version", "New AgentBar version"), "arrow.down.app.fill", .blue) }
                Toggle(isOn: $whenFront) {
                    SettingLabel(L("Auch wenn die Sitzung vorne ist", "Even when the session is in front"), "macwindow", .gray,
                                 note: L("Sonst bleibt es still, solange ihr Terminal im Vordergrund ist.", "Otherwise it stays quiet while its terminal is in front."))
                }
                Toggle(isOn: $quietHours) {
                    SettingLabel(L("Ruhezeiten", "Quiet hours"), "moon.fill", .indigo,
                                 note: L("In dieser Zeit keine Mitteilungen.", "No notifications during this time."))
                }
                if quietHours {
                    LabeledContent {
                        HStack(spacing: 6) {
                            timePicker(hour: $quietFrom, minute: $quietFromMinute, label: L("Ruhezeit von", "Quiet hours from"))
                            Text(L("bis", "to")).foregroundStyle(.secondary)
                            timePicker(hour: $quietTo, minute: $quietToMinute, label: L("Ruhezeit bis", "Quiet hours to"))
                        }
                    } label: {
                        SettingLabel(L("Von", "From"), nil, .clear,
                                     note: quietFrom * 60 + quietFromMinute == quietTo * 60 + quietToMinute
                                        ? L("Gleiche Uhrzeit: Ruhezeiten wirken so nicht.", "Same time: quiet hours have no effect.") : nil)
                    }
                }
            }

            Section(L("Menüleiste", "Menu Bar")) {
                Toggle(isOn: $showCount) { SettingLabel(L("Anzahl aktiver Agenten", "Number of active agents"), "number", .blue) }
                Toggle(isOn: $showQuota) {
                    SettingLabel(L("5-Stunden-Kontingent", "5-hour usage"), "percent", .blue,
                                 note: quotaEnabled ? nil : L("Braucht „Kontingent abrufen“.", "Needs “Fetch usage”."))
                }
                    .disabled(!quotaEnabled)
            }

            Section(L("Kontingent", "Usage")) {
                Toggle(isOn: $quotaEnabled) {
                    SettingLabel(L("Kontingent abrufen", "Fetch usage"), "chart.pie.fill", .pink,
                                 note: L("Liest dein Nutzungs-Kontingent bei Anthropic. Dafür nutzt AgentBar die Anmeldung von Claude Code aus dem Schlüsselbund; macOS fragt beim ersten Mal nach.",
                                         "Reads your usage limits from Anthropic, using Claude Code’s sign-in from the keychain; macOS asks the first time."))
                }
                .onChange(of: quotaEnabled) { _, on in if on { Task { await store.quota.refresh() } } }
            }

            Section {
                Picker(selection: $hours) {
                    Text(L("30 Minuten", "30 minutes")).tag(0.5)
                    Text(L("2 Stunden", "2 hours")).tag(2.0)
                    Text(L("8 Stunden", "8 hours")).tag(8.0)
                    Text(L("24 Stunden", "24 hours")).tag(24.0)
                } label: {
                    SettingLabel(L("Ruhende Sitzungen zeigen für", "Show idle sessions for"), "clock", .indigo)
                }
                .onChange(of: hours) { store.monitor.rescan() }
                LabeledContent {
                    Button(store.hooksInstalled ? L("Entfernen", "Remove") : L("Einrichten", "Set Up")) { store.setHooks(!store.hooksInstalled) }
                } label: {
                    SettingLabel(L("Präzise Erkennung", "Precise detection"), "scope", .accentColor,
                                 note: store.hooksInstalled ? L("Aktiv – Claude Code meldet sich über Hooks.", "On – Claude Code reports via hooks.")
                                                             : L("Aus – AgentBar schätzt den Status.", "Off – AgentBar estimates the status."))
                }
            } header: {
                Text(L("Sitzungen", "Sessions"))
            } footer: {
                Text(L("Die Hooks stehen in ~/.claude/settings.json (Sicherung liegt daneben) und schreiben nur eine Zeile nach ~/Library/Application Support/AgentBar/hooks.log – kein Netzwerk.", "The hooks live in ~/.claude/settings.json (a backup sits next to it) and only write one line to ~/Library/Application Support/AgentBar/hooks.log – no network."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Toggle(isOn: $peersEnabled) {
                    SettingLabel(L("Andere Macs zeigen", "Show other Macs"), "laptopcomputer", .teal,
                                 note: L("Sitzungen deiner anderen Macs im selben Netzwerk.", "Sessions from your other Macs on the same network."))
                }
                .onChange(of: peersEnabled) { _, on in
                    if on, PeerCode.normalize(peerCode) == nil { peerCode = PeerCode.generate() }
                    store.peers.configure()
                }
                if peersEnabled {
                    Toggle(isOn: $notifyPeers) {
                        SettingLabel(L("Mitteilungen anderer Macs", "Notifications from other Macs"), "bell.badge.fill", .red,
                                     note: L("Auch melden, wenn dort ein Agent dich braucht oder fertig ist.", "Also notify when an agent there needs you or is done."))
                    }
                    LabeledContent {
                        HStack(spacing: 8) {
                            Text(peerCode).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            Button {
                                copy(peerCode)
                                codeCopied = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { codeCopied = false }
                            } label: { Image(systemName: codeCopied ? "checkmark" : "doc.on.doc").foregroundStyle(codeCopied ? Color.green : Color.primary) }
                                .help(L("Kopieren", "Copy")).accessibilityLabel(codeCopied ? L("Kopiert", "Copied") : L("Kopieren", "Copy"))
                            Button { confirmNewCode = true } label: { Image(systemName: "arrow.clockwise") }
                                .help(L("Neuen Code erzeugen – alle anderen Macs brauchen ihn dann auch", "New code – all other Macs need it too"))
                                .accessibilityLabel(L("Neuen Code erzeugen", "New code"))
                                .confirmationDialog(L("Neuen Kopplungscode erzeugen?", "Create a new pairing code?"), isPresented: $confirmNewCode) {
                                    Button(L("Neuer Code", "New Code"), role: .destructive) { peerCode = PeerCode.generate(); store.peers.configure() }
                                } message: {
                                    Text(L("Deine anderen Macs verlieren die Verbindung, bis du dort den neuen Code eingibst.",
                                           "Your other Macs lose the connection until you enter the new code there."))
                                }
                        }
                        .buttonStyle(.borderless)
                    } label: {
                        SettingLabel(L("Kopplungscode", "Pairing code"), "key.fill", .gray)
                    }
                    LabeledContent {
                        HStack(spacing: 8) {
                            TextField("", text: $codeInput, prompt: Text("XXXX-XXXX-XXXX")).labelsHidden()
                                .textFieldStyle(.roundedBorder).frame(width: 150)
                                .font(.system(size: 12, design: .monospaced))
                                .onSubmit(applyCode)
                                .accessibilityLabel(L("Kopplungscode eingeben", "Enter pairing code"))
                            Button(L("Übernehmen", "Use"), action: applyCode).disabled(codeInput.isEmpty)
                        }
                    } label: {
                        SettingLabel(L("Code eingeben", "Enter code"), "keyboard", .gray,
                                     note: codeInvalid ? L("Ungültiger Code – 12 Zeichen, z. B. ABCD-EFGH-JKLM.", "Invalid code – 12 characters, e.g. ABCD-EFGH-JKLM.") : nil)
                    }
                    LabeledContent {
                        PeerStatus(hub: store.peers)
                    } label: {
                        SettingLabel(L("Status", "Status"), "wifi", .green)
                    }
                }
            } header: {
                Text(L("Andere Macs", "Other Macs"))
            } footer: {
                Text(L("Auf allen Macs denselben Code verwenden. Die Verbindung bleibt im lokalen Netzwerk und ist mit dem Code verschlüsselt. Übertragen werden nur Status, Projekt, Titel und Tätigkeit der Sitzungen.",
                       "Use the same code on all your Macs. The connection stays on your local network and is encrypted with the code. Only the status, project, title and activity of sessions are shared."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Toggle(isOn: $floating) { SettingLabel(L("Immer im Vordergrund", "Always on top"), "pin.fill", .orange) }
                    .onChange(of: floating) { store.office.applyPrefs() }
                LabeledContent {
                    HStack(spacing: 10) {
                        Slider(value: $opacity, in: 0.4...1).frame(width: 150)
                            .onChange(of: opacity) { store.office.applyPrefs() }
                            .accessibilityLabel(L("Deckkraft", "Opacity"))
                        Text(percentText(Int((opacity * 100).rounded()))).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                } label: {
                    SettingLabel(L("Deckkraft", "Opacity"), "circle.lefthalf.filled", .gray)
                }
                Toggle(isOn: $daylight) { SettingLabel(L("Himmel folgt der Tageszeit", "Sky follows time of day"), "sun.horizon.fill", .cyan) }
                Toggle(isOn: $festive) {
                    SettingLabel(L("Feiertags-Deko", "Holiday decorations"), "gift.fill", .red,
                                 note: L("Valentinstag, Ostern, Halloween, Advent bis Silvester: das Büro schmückt sich selbst",
                                         "Valentine’s Day, Easter, Halloween, Advent to New Year’s Eve: the office decorates itself"))
                }
                LabeledContent {
                    HStack(spacing: 8) {
                        if weatherPlace.isEmpty {
                            TextField("", text: $placeInput, prompt: Text(L("z. B. Hamburg", "e.g. Seattle")))
                                .textFieldStyle(.roundedBorder).frame(width: 150)
                                .onSubmit(searchPlace)
                                .accessibilityLabel(L("Wetter-Ort", "Weather location"))
                                .onChange(of: placeInput) { placeProblem = nil }
                            if placeSearching { ProgressView().controlSize(.small) }
                            else { Button(L("Suchen", "Search"), action: searchPlace).disabled(placeInput.trimmingCharacters(in: .whitespaces).isEmpty) }
                        } else {
                            Text(weatherPlace).foregroundStyle(.secondary).lineLimit(1)
                            Button(L("Ändern", "Change")) { store.office.weather.clearPlace(); placeInput = "" }
                        }
                    }
                } label: {
                    SettingLabel(L("Wetter-Ort", "Weather location"), "location.fill", .blue,
                                 note: placeProblem)
                }
                Toggle(isOn: $weatherEnabled) {
                    SettingLabel(L("Echtes Wetter hinter dem Glas", "Real weather behind the glass"), "cloud.sun.rain.fill", .indigo,
                                 note: weatherPlace.isEmpty ? L("Braucht einen Wetter-Ort.", "Needs a weather location.")
                                                    : L("Regen, Schnee, Nebel, Gewitter und echte Sonnenzeiten", "Rain, snow, fog, storms and real sunrise and sunset"))
                }
                .disabled(weatherPlace.isEmpty)
                .onChange(of: weatherEnabled) { if weatherEnabled { store.office.weather.refreshIfNeeded() } }
            } header: {
                Text(L("Büro", "Office"))
            } footer: {
                Text(L("Das Wetter kommt von Open-Meteo. Übertragen wird nur der Ort, auf etwa 1 km gerundet.",
                       "Weather comes from Open-Meteo. Only the location is sent, rounded to about 1 km."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                VersionRow(updater: store.updater)
                LabeledContent {
                    Button(copied ? L("Kopiert", "Copied") : L("Diagnose kopieren", "Copy Diagnostics")) {
                        copy(store.diagnostics())
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    }
                } label: {
                    SettingLabel(L("Diagnose", "Diagnostics"), "stethoscope", .gray,
                                 note: L("Für Fehlerberichte – enthält Projektnamen und letzte Tätigkeit.", "For bug reports – includes project names and the latest activity."))
                }
            }
        }
        .formStyle(.grouped)
        .task {
            #if !SNAPSHOT
            // Bei jedem Öffnen nachsehen – wer Mitteilungen in macOS abgelehnt hat, erfährt sonst nie, warum nichts kommt
            let s = await UNUserNotificationCenter.current().notificationSettings()
            notificationsDenied = s.authorizationStatus == .denied
            #endif
        }
        .frame(width: 500)
        .frame(minHeight: height ?? 420, idealHeight: height ?? 680, maxHeight: height ?? .infinity)
    }

    /// Hour and minute of the quiet hours, stored in two keys so hour-only settings from older versions keep working.
    private func timePicker(hour: Binding<Int>, minute: Binding<Int>, label: String) -> some View {
        let time = Binding<Date>(
            get: { QuietTime.date(hour: hour.wrappedValue, minute: minute.wrappedValue) },
            set: { let (h, m) = QuietTime.parts($0); hour.wrappedValue = h; minute.wrappedValue = m })
        return DatePicker(label, selection: time, displayedComponents: .hourAndMinute)
            .labelsHidden().fixedSize()
            .environment(\.locale, Lang.locale)
            .accessibilityLabel(label)   // labelsHidden alone left VoiceOver with two unnamed fields
    }
}

/// Converts the stored quiet hours time (hour + minute) to the Date a DatePicker edits and back.
enum QuietTime {
    static func date(hour: Int, minute: Int, calendar: Calendar = .current, day: Date = Date()) -> Date {
        calendar.date(bySettingHour: min(max(hour, 0), 23), minute: min(max(minute, 0), 59), second: 0, of: day) ?? day
    }

    static func parts(_ date: Date, calendar: Calendar = .current) -> (hour: Int, minute: Int) {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0, c.minute ?? 0)
    }
}

/// Bereich der Systemeinstellungen öffnen (z. B. "com.apple.preference.security?Privacy_LocalNetwork").
func openSettings(_ pane: String) {
    if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
}

extension SettingsView {
    private func searchPlace() {
        guard !placeSearching else { return }
        placeSearching = true
        Task {
            let result = await store.office.weather.setPlace(placeInput)
            placeSearching = false
            switch result {
            case .found: placeProblem = nil
            case .notFound: placeProblem = L("Ort nicht gefunden", "Location not found")
            case .offline: placeProblem = L("Ortssuche nicht erreichbar, später nochmal", "Location service unreachable, try again later")
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func applyCode() {
        guard let c = PeerCode.normalize(codeInput) else { codeInvalid = true; return }
        codeInvalid = false
        codeInput = ""
        peerCode = c
        store.peers.configure()
    }
}

/// Wer gerade verbunden ist (beobachtet den PeerHub direkt, damit die Zeile live bleibt).
private struct PeerStatus: View {
    @ObservedObject var hub: PeerHub

    var body: some View {
        let names = hub.peers.values.map(\.name).sorted()
        if let p = hub.problem {
            VStack(alignment: .trailing, spacing: 4) {
                Text(p).foregroundStyle(.orange).multilineTextAlignment(.trailing)
                Button(L("Lokales Netzwerk erlauben …", "Allow Local Network…")) { openSettings("com.apple.preference.security?Privacy_LocalNetwork") }
            }
        } else {
            Text(names.isEmpty ? L("Nicht verbunden – suche …", "Not connected – searching…")
                               : L("Verbunden mit ", "Connected to ") + names.joined(separator: ", "))
                .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }
}

extension SettingsView {
    func delayText(_ seconds: Double) -> String {
        if seconds == 0 { return L("Sofort", "Immediately") }
        if seconds < 60 { return L("\(Int(seconds)) Sek.", "\(Int(seconds)) s") }
        return L("\(Int(seconds) / 60) Min.", "\(Int(seconds) / 60) min")
    }

    func thresholdRow(_ title: String, _ value: Binding<Double>, range: ClosedRange<Double>, note: String? = nil) -> some View {
        LabeledContent {
            HStack(spacing: 10) {
                Slider(value: value, in: range, step: 5).frame(width: 150)
                    .accessibilityLabel(title)
                    .accessibilityValue(percentText(Int(value.wrappedValue)))   // not the position within the range
                Text(percentText(Int(value.wrappedValue))).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
        } label: {
            SettingLabel(title, nil, .clear, note: note)
        }
    }
}

/// Zeilen-Beschriftung wie in den Systemeinstellungen: farbiges Plättchen mit weißem Symbol, Titel, optional Erklärung.
struct SettingLabel: View {
    let title: String
    let icon: String?
    let tint: Color
    var note: String? = nil

    init(_ title: String, _ icon: String?, _ tint: Color, note: String? = nil) {
        self.title = title; self.icon = icon; self.tint = tint; self.note = note
    }

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                if let icon {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(tint.gradient)
                    Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let note { Text(note).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
        }
    }
}

/// Version mit „Nach Updates suchen“; bei einem Update aufklappbare Neuerungen.
private struct VersionRow: View {
    @ObservedObject var updater: Updater
    @State private var showNotes = false

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                status
                action
            }
        } label: {
            SettingLabel("Version \(AppInfo.version)", "info", .gray)
        }
        if case .available(_, let notes) = updater.state, !notes.isEmpty {
            DisclosureGroup(L("Was ist neu?", "What’s New?"), isExpanded: $showNotes) {
                Text(ReleaseNotes.markdown(notes)).font(.system(size: 12)).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch updater.state {
        case .checking:
            ProgressView().controlSize(.small)
        case .upToDate:
            Text(L("Aktuell", "Up to date")).foregroundStyle(.secondary)
        case .installing(let text):
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
        case .failed(let msg):
            Text(msg).foregroundStyle(.orange).lineLimit(2).multilineTextAlignment(.trailing)
        case .available, .idle:
            EmptyView()
        }
    }

    @ViewBuilder private var action: some View {
        switch updater.state {
        case .available(let v, _):
            Button(L("Auf \(v) aktualisieren", "Update to \(v)")) { Task { await updater.install() } }
                .glassProminentButton()
        case .installing, .checking:
            EmptyView()
        default:
            Button(L("Nach Updates suchen", "Check for Updates")) { Task { await updater.check() } }
        }
    }
}

/// Tastenkürzel als Tastenkappe (nur Anzeige).
private struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12, weight: .medium)).monospaced()
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
            .accessibilityLabel(L("Control-Wahl-A", "Control-Option-A"))
    }
}
