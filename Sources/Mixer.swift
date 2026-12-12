// Zustand der App: Geräte, Apps, Lautstärken und die laufenden Abgriffe.
import AppKit
import CoreAudio
import Combine

struct AppEntry: Identifiable, Equatable {
    let id: String          // App-Pfad bzw. "system"
    let name: String
    var percent: Double
}

final class Mixer: ObservableObject {
    @Published var devices: [OutputDevice] = []
    @Published var currentDevice: AudioObjectID = 0
    @Published var master: Double = 100
    @Published var apps: [AppEntry] = []
    @Published var permission = CapturePermission.current
    @Published var outputsExpanded = false
    @Published var panelShown = false

    private static let systemKey = "system"
    private static let otherKey = "other"
    private let defaults = UserDefaults.standard
    private var volumes: [String: Double]          // Prozent je App, nur Abweichungen von 100
    private var masterByDevice: [String: Double]   // Software-Lautstärke bzw. Boost je Gerät
    private var taps: [String: AppTap] = [:]
    private var groups: [String: [AudioProcess]] = [:]
    private var lastPlayed: [String: Date] = [:]
    private var seen: Set<String> = []
    private var watched: Set<AudioObjectID> = []
    private var timer: Timer?
    private var pending = false
    private var requested = false
    private var dragging = false
    private var hasHardware = false        // gemerkt, damit beim Ziehen nicht ständig das Gerät gefragt wird
    private let writer = DispatchQueue(label: "tonregler.geraet", qos: .userInteractive)
    private var pendingLevel: (id: AudioObjectID, ring: Bool, level: Double)?
    private var writing = false
    // Abgriffe werden nacheinander im Hintergrund auf- und abgebaut.
    private let builder = DispatchQueue(label: "tonregler.abgriffe", qos: .userInitiated)
    private var building: Set<String> = []
    // Messung: wie lange steht die Oberfläche beim Ziehen?
    private var watchdog: DispatchSourceTimer?
    private var steps = 0
    private var longestStep = 0.0
    private var longestStall = 0.0
    private lazy var waveXLR = WaveXLRWatcher { [weak self] db in self?.followKnob(db) }
    private var failures: [String: Date] = [:]
    private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleRefresh() }

    init() {
        volumes = defaults.dictionary(forKey: "volumes") as? [String: Double] ?? [:]
        masterByDevice = defaults.dictionary(forKey: "master") as? [String: Double] ?? [:]
        for (key, value) in volumes where key.hasPrefix("/") && storeKey(key) != key {
            volumes[storeKey(key)] = value
            volumes[key] = nil
        }
    }

    private func storeKey(_ key: String) -> String {
        key.hasPrefix("/") ? Bundle(path: key)?.bundleIdentifier ?? key : key
    }

    func start() {
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyProcessObjectList] {
            var a = address(selector)
            AudioObjectAddPropertyListenerBlock(systemObject, &a, .main, listener)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    func stopAll() {
        builder.sync { taps.values.forEach { $0.stop() } }
        taps.removeAll()
    }

    private func remove(_ tap: AppTap) {
        builder.async { tap.stop() }
    }

    private func gain(_ key: String, on uid: String) -> Float {
        Float((volumes[storeKey(key)] ?? 100) / 100 * (uid == device?.uid ? softwareMaster : 1))
    }

    private func build(_ key: String, processes: [AudioObjectID], output: OutputDevice, gain first: Float, attempt: String) {
        building.insert(key)
        let old = taps.removeValue(forKey: key)
        let name = (key as NSString).lastPathComponent
        builder.async { [weak self] in
            old?.stop()
            let tap = AppTap(name: name, processes: processes, device: output, gain: first)
            DispatchQueue.main.async {
                guard let self else { tap?.stop(); return }
                self.building.remove(key)
                self.failures[attempt] = tap == nil ? Date() : nil
                guard let tap else { return }
                tap.state.target = self.gain(key, on: output.uid)   // inzwischen evtl. weitergezogen
                self.taps[key] = tap
                self.scheduleRefresh()
            }
        }
    }

    private func scheduleRefresh() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.pending = false
            self?.refresh()
        }
    }

    private var device: OutputDevice? { devices.first { $0.id == currentDevice } }

    private var usesHardwareMaster: Bool { hasHardware }

    /// Beim Wave XLR zählt der Regler wie der LED-Ring am Gerät (−60 … 0 dB gleichmäßig).
    private var usesRingScale: Bool { device?.name.contains("Wave XLR") == true }

    private func deviceLevel() -> Float? {
        guard let level = hardwareVolume(currentDevice) else { return nil }
        guard usesRingScale, let db = outputDecibels(currentDevice) else { return level }
        return Float(max(0, min(1, (db + 60) / 60)))
    }

    private func setDeviceLevel(_ level: Double) {
        pendingLevel = (currentDevice, usesRingScale, level)
        if !writing { writeNext() }
    }

    private func writeNext() {
        guard let next = pendingLevel else { writing = false; scheduleRefresh(); return }
        pendingLevel = nil
        writing = true
        writer.async { [weak self] in
            if next.ring {
                setOutputDecibels(next.id, next.level * 60 - 60)
            } else {
                setHardwareVolume(next.id, Float(next.level))
            }
            DispatchQueue.main.async { self?.writeNext() }
        }
    }

    /// Faktor, der zusätzlich per Software auf alle Apps wirkt.
    private var softwareMaster: Double {
        guard let d = device else { return 1 }
        let saved = masterByDevice[d.uid] ?? 100
        return (usesHardwareMaster ? max(saved, 100) : saved) / 100
    }

    func refresh() {
        if dragging || writing { return }
        let list = outputDevices()
        if list != devices { devices = list }
        let current = defaultOutputID()
        if current != currentDevice { currentDevice = current }
        hasHardware = hardwareVolume(currentDevice) != nil
        permission = CapturePermission.current
        waveXLR.setActive(device?.name.contains("Wave XLR") == true)

        // Gesamtregler anzeigen
        let boost = softwareMaster
        var shown = boost * 100
        if let hw = deviceLevel() {
            // Boost gilt nur, solange das Gerät selbst voll aufgedreht ist.
            if boost > 1, hw < 0.995, let d = device { masterByDevice[d.uid] = nil; save() }
            shown = softwareMaster > 1 ? softwareMaster * 100 : Double(hw) * 100
        }
        if abs(shown - master) > 0.5 {
            master = shown
            log("Gesamtregler zeigt \(Int(shown.rounded())) %")
        }

        collectProcesses()
        applyTaps()
    }

    private func collectProcesses() {
        var found: [String: [AudioProcess]] = [:]
        let own = getpid()
        for p in audioProcesses() where p.pid != own && p.pid > 0 {
            watch(p.object)
            let key: String
            if p.bundleID.lowercased().contains("systemsound") {
                key = Self.systemKey
            } else if let path = owningApp(p.pid), !path.hasPrefix("/System/Library/") {
                key = path
            } else {
                key = Self.otherKey
            }
            found[key, default: []].append(p)
        }
        groups = found

        let now = Date()
        // Neu aufgetauchte Apps gleich erfassen, damit die ersten Töne nicht ungeregelt sind.
        for key in found.keys where lastPlayed[key] == nil { lastPlayed[key] = now }
        for key in Array(lastPlayed.keys) where found[key] == nil { lastPlayed[key] = nil }
        for (key, procs) in found where procs.contains(where: \.playing) {
            lastPlayed[key] = now
            seen.insert(key)
        }

        // Offene Apps mit Dock-Symbol bleiben stehen, auch wenn sie gerade still sind.
        let openApps = Set(NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier))

        var entries: [AppEntry] = []
        for key in found.keys where key != Self.otherKey {
            guard seen.contains(key) || volumes[storeKey(key)] != nil || key == Self.systemKey
                    || openApps.contains(storeKey(key)) else { continue }
            let name = key == Self.systemKey ? "Systemtöne"
                : FileManager.default.displayName(atPath: key).replacingOccurrences(of: ".app", with: "")
            entries.append(AppEntry(id: key, name: name, percent: volumes[storeKey(key)] ?? 100))
        }
        entries.sort {
            if ($0.id == Self.systemKey) != ($1.id == Self.systemKey) { return $1.id == Self.systemKey }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        if entries.map(\.id) != apps.map(\.id) { log("Liste: \(entries.map(\.name).joined(separator: ", "))") }
        if entries != apps { apps = entries }
    }

    private func watch(_ object: AudioObjectID) {
        guard !watched.contains(object) else { return }
        watched.insert(object)
        var a = address(kAudioProcessPropertyIsRunningOutput)
        AudioObjectAddPropertyListenerBlock(object, &a, .main, listener)
        var d = address(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput)
        AudioObjectAddPropertyListenerBlock(object, &d, .main, listener)
    }

    /// Gerät, auf dem die App wirklich spielt (manche wählen ein anderes als den Standard).
    private func target(for key: String, standard: OutputDevice) -> OutputDevice {
        for p in groups[key] ?? [] where p.playing {
            let used = readIDs(p.object, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput)
            if used.contains(standard.id) { return standard }
            if let other = devices.first(where: { used.contains($0.id) }) { return other }
        }
        return standard
    }

    /// Nur Apps abgreifen, deren Lautstärke von „normal“ abweicht – alles andere bleibt unberührt.
    private func applyTaps() {
        guard let standard = device else { stopAll(); return }
        var wanted: [String: (gain: Float, device: OutputDevice)] = [:]
        let now = Date()
        for key in groups.keys {
            let output = target(for: key, standard: standard)
            // Der Gesamtregler gehört zum Standardgerät.
            let gain = (volumes[storeKey(key)] ?? 100) / 100 * (output.id == standard.id ? softwareMaster : 1)
            guard abs(gain - 1) > 0.001 else { continue }
            // Nach 10 Minuten Stille loslassen, damit der Mac schlafen kann.
            guard let last = lastPlayed[key], now.timeIntervalSince(last) < 600 else { continue }
            wanted[key] = (Float(gain), output)
        }

        // Ohne Erlaubnis würde ein Abgriff die App nur stumm schalten.
        if !wanted.isEmpty && permission != .granted {
            if permission == .unknown && !requested {
                requested = true   // nur einmal pro Start fragen
                CapturePermission.request { [weak self] in self?.refresh() }
            }
            wanted.removeAll()
        }

        for (key, tap) in taps where wanted[key] == nil {
            if dragging { tap.state.target = 1; continue }
            remove(tap)
            taps[key] = nil
        }
        for (key, want) in wanted {
            let objects = (groups[key] ?? []).map(\.object).sorted()
            if let tap = taps[key], tap.processes == objects, tap.deviceUID == want.device.uid {
                tap.state.target = want.gain
                continue
            }
            if building.contains(key) { continue }
            // Nach einem Fehlschlag 30 s Pause, sonst Dauerschleife über die Geräte-Meldungen.
            let attempt = "\(key)|\(want.device.uid)|\(objects)"
            if let failed = failures[attempt], now.timeIntervalSince(failed) < 30 { continue }
            build(key, processes: objects, output: want.device, gain: want.gain, attempt: attempt)
        }
    }

    /// Der Knopf am Wave XLR wurde gedreht: den Wert in macOS nachziehen.
    private func followKnob(_ db: Double) {
        guard !dragging, let d = device, d.name.contains("Wave XLR"),
              let known = outputDecibels(d.id), abs(known - db) > 0.5 else { return }
        setOutputDecibels(d.id, db)
        log("Knopf am Wave XLR: \(String(format: "%.1f", db)) dB übernommen")
        scheduleRefresh()
    }

    // MARK: - Aktionen aus der Oberfläche

    func setVolume(_ id: String, _ percent: Double) {
        let value = snap(percent)
        volumes[storeKey(id)] = value == 100 ? nil : value
        if let i = apps.firstIndex(where: { $0.id == id }) { apps[i].percent = value }
        lastPlayed[id] = Date()
        beginDrag()
        measure { updateGains() }
    }

    func setMaster(_ percent: Double) {
        guard let d = device else { return }
        let value = snap(percent)
        master = value
        if usesHardwareMaster {
            setDeviceLevel(min(value, 100) / 100)
            masterByDevice[d.uid] = value > 100 ? value : nil
        } else {
            masterByDevice[d.uid] = value == 100 ? nil : value
        }
        beginDrag()
        measure { updateGains() }
    }

    private func beginDrag() {
        guard !dragging else { return }
        dragging = true
        waveXLR.setActive(false)     // Geräteabfrage pausiert, solange gezogen wird
        steps = 0; longestStep = 0; longestStall = 0
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            let sent = DispatchTime.now()
            DispatchQueue.main.async {
                let delay = Double(DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1_000_000
                self?.longestStall = max(self?.longestStall ?? 0, delay)
            }
        }
        timer.resume()
        watchdog = timer
    }

    private func measure(_ work: () -> Void) {
        let begin = DispatchTime.now()
        work()
        steps += 1
        longestStep = max(longestStep, Double(DispatchTime.now().uptimeNanoseconds - begin.uptimeNanoseconds) / 1_000_000)
    }

    /// Nach dem Loslassen: speichern und nicht mehr gebrauchte Abgriffe entfernen.
    func endDrag() {
        watchdog?.cancel()
        watchdog = nil
        if dragging {
            log("Ziehen: \(steps) Schritte, längster Schritt \(Int(longestStep)) ms, längster Hänger \(Int(longestStall)) ms")
        }
        dragging = false
        save()
        refresh()
    }

    /// Billig beim Ziehen: laufende Abgriffe direkt nachstellen, nur fehlende neu aufbauen.
    private func updateGains() {
        guard let d = device else { return }
        let master = softwareMaster
        var missing = false
        for key in groups.keys {
            let volume = (volumes[storeKey(key)] ?? 100) / 100
            if let tap = taps[key] {
                tap.state.target = Float(volume * (tap.deviceUID == d.uid ? master : 1))
            } else if !building.contains(key), abs(volume * master - 1) > 0.001, lastPlayed[key] != nil {
                missing = true
            }
        }
        if missing { applyTaps() }
    }

    func select(_ d: OutputDevice) {
        setDefaultOutput(d.id)
        outputsExpanded = false
        scheduleRefresh()
    }

    /// Bei 50, 100 und 150 % leicht einrasten.
    private func snap(_ p: Double) -> Double {
        let v = max(0, min(200, p.rounded()))
        return [50.0, 100, 150].first { abs(v - $0) <= 2 } ?? v
    }

    private func save() {
        defaults.set(volumes, forKey: "volumes")
        defaults.set(masterByDevice, forKey: "master")
    }

    /// Für das Protokoll: kommt wirklich Ton durch die Abgriffe?
    func logLevels() {
        for (key, tap) in taps {
            log("Pegel \((key as NSString).lastPathComponent): \(String(format: "%.3f", tap.state.peak)), \(tap.state.frames) Frames")
            tap.state.peak = 0
        }
    }

    /// Erfundene Beispieldaten für Bildschirmfotos (zeigt nichts vom eigenen Mac).
    func loadExample() {
        devices = [
            OutputDevice(id: 1, uid: "a", name: "MacBook Air-Lautsprecher", transport: kAudioDeviceTransportTypeBuiltIn),
            OutputDevice(id: 2, uid: "b", name: "AirPods Pro", transport: kAudioDeviceTransportTypeBluetooth),
            OutputDevice(id: 3, uid: "c", name: "HDMI-Monitor", transport: kAudioDeviceTransportTypeHDMI),
            OutputDevice(id: 4, uid: "d", name: "USB-Lautsprecher", transport: kAudioDeviceTransportTypeUSB),
        ]
        currentDevice = 2
        master = 60
        permission = .granted
        apps = [AppEntry(id: "/System/Cryptexes/App/System/Applications/Safari.app", name: "Safari", percent: 100),
                AppEntry(id: "/System/Applications/Music.app", name: "Musik", percent: 40),
                AppEntry(id: "/System/Applications/FaceTime.app", name: "FaceTime", percent: 150),
                AppEntry(id: "system", name: "Systemtöne", percent: 100)]
    }
}
