// Kleine Helfer rund um Core Audio (Geräte, Prozesse, Lautstärke, Berechtigung).
import AppKit
import CoreAudio
import AudioToolbox

let systemObject = AudioObjectID(kAudioObjectSystemObject)

func address(_ selector: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func read<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T {
    var a = address(selector, scope), size = UInt32(MemoryLayout<T>.size), value = initial
    let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0) }
    return status == noErr ? value : initial
}

func readString(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
    var a = address(selector), size = UInt32(MemoryLayout<CFString?>.size)
    var value: Unmanaged<CFString>?
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr, let v = value else { return "" }
    return v.takeRetainedValue() as String
}

func readIDs(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
    var a = address(selector, scope), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &ids) == noErr else { return [] }
    return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
}

// MARK: - Ausgabegeräte

struct OutputDevice: Identifiable, Equatable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32

    var symbol: String {
        let n = name.lowercased()
        if n.contains("astro") || n.contains("airpods") || n.contains("kopfh") || n.contains("headphone") { return "headphones" }
        if transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort { return "display" }
        if transport == kAudioDeviceTransportTypeBuiltIn { return "laptopcomputer" }
        return "hifispeaker.fill"
    }
}

func outputDevices() -> [OutputDevice] {
    readIDs(systemObject, kAudioHardwarePropertyDevices).compactMap { id in
        guard !readIDs(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).isEmpty,
              read(id, kAudioDevicePropertyIsHidden, UInt32(0)) == 0 else { return nil }
        let uid = readString(id, kAudioDevicePropertyDeviceUID)
        let name = readString(id, kAudioObjectPropertyName)
        // eigene (private) Sammelgeräte nicht anzeigen
        if uid.hasPrefix("tonregler.") { return nil }
        return OutputDevice(id: id, uid: uid, name: name, transport: read(id, kAudioDevicePropertyTransportType, UInt32(0)))
    }
}

func defaultOutputID() -> AudioObjectID {
    read(systemObject, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))
}

func setDefaultOutput(_ id: AudioObjectID) {
    var a = address(kAudioHardwarePropertyDefaultOutputDevice), value = id
    AudioObjectSetPropertyData(systemObject, &a, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &value)
}

/// Lautstärke des Geräts (0...1) oder nil, wenn macOS sie nicht regeln kann (z. B. HDMI).
func hardwareVolume(_ id: AudioObjectID) -> Float? {
    var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)
    guard AudioObjectHasProperty(id, &a) else { return nil }
    var settable: DarwinBoolean = false
    guard AudioObjectIsPropertySettable(id, &a, &settable) == noErr, settable.boolValue else { return nil }
    var value: Float32 = 0, size = UInt32(MemoryLayout<Float32>.size)
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr else { return nil }
    return value
}

func setHardwareVolume(_ id: AudioObjectID, _ volume: Float) {
    var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)
    var value = Float32(max(0, min(1, volume)))
    AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
}

func outputDecibels(_ id: AudioObjectID) -> Double? {
    let value = read(id, kAudioDevicePropertyVolumeDecibels, Float32.nan, kAudioObjectPropertyScopeOutput)
    return value.isNaN ? nil : Double(value)
}

func setOutputDecibels(_ id: AudioObjectID, _ db: Double) {
    var a = address(kAudioDevicePropertyVolumeDecibels, kAudioObjectPropertyScopeOutput)
    var value = Float32(db)
    AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
}

// MARK: - Prozesse, die Ton ausgeben

struct AudioProcess {
    let object: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let playing: Bool
}

func audioProcesses() -> [AudioProcess] {
    readIDs(systemObject, kAudioHardwarePropertyProcessObjectList).map { o in
        AudioProcess(object: o,
                     pid: read(o, kAudioProcessPropertyPID, pid_t(-1)),
                     bundleID: readString(o, kAudioProcessPropertyBundleID),
                     playing: read(o, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0)
    }
}

/// Helferprozesse (Browser, Discord …) der eigentlichen App zuordnen.
private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
private let responsiblePID: ResponsibleFn? = {
    guard let s = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(s, to: ResponsibleFn.self)
}()

private func executablePath(_ pid: pid_t) -> String {
    var buffer = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
    return String(cString: buffer)
}

/// Pfad der äußersten .app, zu der ein Prozess gehört.
func owningApp(_ pid: pid_t) -> String? {
    for candidate in [responsiblePID?(pid) ?? pid, pid] where candidate > 0 {
        let path = executablePath(candidate)
        if let r = path.range(of: ".app/") { return String(path[..<r.lowerBound]) + ".app" }
    }
    return nil
}

// MARK: - Berechtigung „Systemton aufnehmen“

enum CapturePermission {
    case granted, denied, unknown

    private static let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture" as CFString

    static var current: CapturePermission {
        typealias Fn = @convention(c) (CFString, CFDictionary?) -> Int
        guard let s = dlsym(handle, "TCCAccessPreflight") else { return .unknown }
        switch unsafeBitCast(s, to: Fn.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    static func request(_ done: @escaping () -> Void) {
        typealias Fn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
        guard let s = dlsym(handle, "TCCAccessRequest") else { return }
        unsafeBitCast(s, to: Fn.self)(service, nil) { _ in DispatchQueue.main.async(execute: done) }
    }
}

// MARK: - Protokoll

private let logQueue = DispatchQueue(label: "tonregler.protokoll")

func log(_ message: String) {
    logQueue.sync { write(message) }
}

private func write(_ message: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Tonregler.log")
    if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 200_000 {
        try? FileManager.default.removeItem(at: url)
    }
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
    } else {
        try? line.write(to: url, atomically: true, encoding: .utf8)
    }
}
