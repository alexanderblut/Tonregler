// Das Elgato Wave XLR meldet Drehungen am Knopf nicht an macOS. Deshalb wird die
// Kopfhörer-Lautstärke direkt am Gerät gelesen (nur lesend, USB Audio Class 1).
import AppKit
import IOKit
import IOUSBHost

final class WaveXLRWatcher {
    private let queue = DispatchQueue(label: "tonregler.wavexlr")
    private var timer: DispatchSourceTimer?
    private var previous: Double?
    private var reported: Double?
    private let changed: (Double) -> Void   // Wert in dB, auf dem Hauptthread

    init(changed: @escaping (Double) -> Void) { self.changed = changed }

    func setActive(_ active: Bool) {
        if active, timer == nil {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(200), leeway: .milliseconds(50))
            t.setEventHandler { [weak self] in self?.poll() }
            t.resume()
            timer = t
        } else if !active, let t = timer {
            t.cancel()
            timer = nil
            queue.async { self.previous = nil; self.reported = nil }
        }
    }

    private func poll() {
        // Läuft Wave Link, kümmert es sich selbst um das Gerät.
        let waveLink = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier?.lowercased().contains("wavelink") == true
        }
        guard !waveLink, let db = Self.headphoneDecibels() else { previous = nil; return }
        defer { previous = db }
        // Erst melden, wenn der Knopf kurz stillsteht, sonst arbeitet der Mac gegen das Drehen.
        guard db == previous, db != reported else { return }
        reported = db
        DispatchQueue.main.async { self.changed(db) }
    }

    private static func service() -> io_service_t {
        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        matching["idVendor"] = 0x0fd9    // Elgato
        matching["idProduct"] = 0x007d   // Wave XLR
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iterator) }
        return IOIteratorNext(iterator)
    }

    /// Gerät nur kurz öffnen, damit andere Programme nicht ausgesperrt werden.
    static func headphoneDecibels() -> Double? {
        let s = service()
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        guard let device = try? IOUSBHostDevice(__ioService: s, options: [], queue: nil, interestHandler: nil) else { return nil }
        defer { device.destroy() }
        guard let data = NSMutableData(length: 2) else { return nil }
        var count = 0
        // GET_CUR, Lautstärke, Feature Unit 5 (Kopfhörer), Schnittstelle 0
        let request = IOUSBDeviceRequest(bmRequestType: 0xA1, bRequest: 0x81, wValue: 0x0200, wIndex: 0x0500, wLength: 2)
        guard (try? device.__send(request, data: data, bytesTransferred: &count, completionTimeout: 0.5)) != nil,
              count == 2 else { return nil }
        let bytes = data.bytes.assumingMemoryBound(to: UInt8.self)
        return Double(Int16(bitPattern: UInt16(bytes[0]) | UInt16(bytes[1]) << 8)) / 256
    }
}
