// Ein „Abgriff“ je App: Originalton stummschalten, mit eigener Verstärkung neu ausgeben.
import CoreAudio
import Foundation

/// Werte, die sich Oberfläche und Audio-Thread teilen.
final class GainState {
    var target: Float
    var current: Float
    var peak: Float = 0
    var frames = 0
    init(_ gain: Float) { target = gain; current = gain }
}

/// Weiche Begrenzung, damit Boost über 100 % nicht hart übersteuert.
@inline(__always) private func limit(_ x: Float) -> Float {
    let knee: Float = 0.9
    let a = abs(x)
    if a <= knee { return x }
    let y = knee + (1 - knee) * tanhf((a - knee) / (1 - knee))
    return x < 0 ? -y : y
}

private func render(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>, _ state: GainState) {
    let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    let outs = UnsafeMutableAudioBufferListPointer(output)
    for b in outs { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }

    // Der Abgriff ist immer der letzte Eingang (davor ggf. Mikrofone des Geräts).
    guard let tap = ins.last, let src = tap.mData?.assumingMemoryBound(to: Float32.self), outs.count > 0 else { return }
    let inCh = Int(max(tap.mNumberChannels, 1))
    let inFrames = Int(tap.mDataByteSize) / (4 * inCh)
    let first = outs[0]
    let firstCh = Int(max(first.mNumberChannels, 1))
    guard let dst0 = first.mData?.assumingMemoryBound(to: Float32.self) else { return }
    let outFrames = Int(first.mDataByteSize) / (4 * firstCh)

    var dstR: UnsafeMutablePointer<Float32>? = nil
    var strideR = firstCh
    if firstCh >= 2 {
        dstR = dst0 + 1
    } else if outs.count > 1, let d = outs[1].mData?.assumingMemoryBound(to: Float32.self) {
        dstR = d
        strideR = Int(max(outs[1].mNumberChannels, 1))
    }

    let frames = min(inFrames, outFrames)
    let start = state.current, end = state.target
    var peak: Float = 0
    for f in 0..<frames {
        let g = start + (end - start) * Float(f + 1) / Float(frames)
        let l = src[f * inCh]
        let r = inCh > 1 ? src[f * inCh + 1] : l
        peak = max(peak, abs(l), abs(r))
        if let dr = dstR {
            dst0[f * firstCh] = limit(l * g)
            dr[f * strideR] = limit(r * g)
        } else {
            dst0[f * firstCh] = limit((l + r) * 0.5 * g)
        }
    }
    state.current = end
    state.peak = max(state.peak, peak)
    state.frames &+= frames
}

/// Bei Geräten mit Mikrofon dessen Eingänge abschalten, sonst liefe das Mikrofon mit.
private func useOnlyLastInput(_ device: AudioObjectID, _ proc: AudioDeviceIOProcID, expected: Int) -> Bool {
    // Direkt nach dem Anlegen sind die Eingänge evtl. noch nicht vollständig.
    var count = 0
    for _ in 0..<50 {
        count = readIDs(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).count
        if count >= expected { break }
        usleep(10_000)
    }
    guard count >= expected else { return false }
    guard count > 1 else { return true }
    let size = MemoryLayout<AudioHardwareIOProcStreamUsage>.size + (count - 1) * MemoryLayout<UInt32>.size
    let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
    defer { raw.deallocate() }
    let usage = raw.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
    usage.pointee.mIOProc = unsafeBitCast(proc, to: UnsafeMutableRawPointer.self)
    usage.pointee.mNumberStreams = UInt32(count)
    let flags = raw.advanced(by: MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!)
        .assumingMemoryBound(to: UInt32.self)
    for i in 0..<count { flags[i] = i == count - 1 ? 1 : 0 }
    var a = address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
    return AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(size), raw) == noErr
}

private func outputSubDevices(_ uids: [String]) -> [AudioObjectID] {
    readIDs(systemObject, kAudioHardwarePropertyDevices).filter { uids.contains(readString($0, kAudioDevicePropertyDeviceUID)) }
}

final class AppTap {
    let processes: [AudioObjectID]
    let deviceUID: String
    let state: GainState
    private var tapID = AudioObjectID(0)
    private var deviceID = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?

    init?(name: String, processes: [AudioObjectID], device: OutputDevice, gain: Float) {
        let begin = Date()
        self.processes = processes
        deviceUID = device.uid
        state = GainState(gain)

        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "Tonregler \(name)"
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { log("Abgriff \(name) fehlgeschlagen: \(status)"); return nil }

        // Ein Sammel-/Mehrfachausgabegerät darf nicht verschachtelt werden: dessen Teile nehmen.
        var subUIDs = [device.uid]
        var stacked = false
        if device.transport == kAudioDeviceTransportTypeAggregate {
            let parts = readIDs(device.id, kAudioAggregateDevicePropertyActiveSubDeviceList)
                .map { readString($0, kAudioDevicePropertyDeviceUID) }
            if !parts.isEmpty { subUIDs = parts; stacked = true }
        }

        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Tonregler \(name)",
            kAudioAggregateDeviceUIDKey: "tonregler.\(description.uuid.uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: subUIDs[0],
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: stacked,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: subUIDs.enumerated().map {
                [kAudioSubDeviceUIDKey: $0.element, kAudioSubDeviceDriftCompensationKey: $0.offset > 0] as [String: Any]
            },
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]],
        ]
        status = AudioHardwareCreateAggregateDevice(composition as CFDictionary, &deviceID)
        guard status == noErr else { log("Ausgabe für \(name) fehlgeschlagen: \(status)"); stop(); return nil }

        let state = self.state
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, deviceID, nil) { _, input, _, output, _ in
            render(input, output, state)
        }
        guard status == noErr, let p = proc else { log("IOProc für \(name) fehlgeschlagen: \(status)"); stop(); return nil }
        // Erwartet: Eingänge der Geräte (Mikrofone) plus der Abgriff.
        let devices = outputSubDevices(subUIDs)
        let expected = devices.reduce(1) { $0 + readIDs($1, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).count }
        guard useOnlyLastInput(deviceID, p, expected: expected) else {
            log("Mikrofon bei \(name) nicht abschaltbar, Abbruch"); stop(); return nil
        }
        status = AudioDeviceStart(deviceID, p)
        guard status == noErr else { log("Start für \(name) fehlgeschlagen: \(status)"); stop(); return nil }
        log("Regle \(name) auf \(device.name) mit \(Int(gain * 100)) %, Aufbau \(Int(-begin.timeIntervalSinceNow * 1000)) ms")
    }

    func stop() {
        if let p = proc {
            AudioDeviceStop(deviceID, p)
            AudioDeviceDestroyIOProcID(deviceID, p)
            proc = nil
        }
        if deviceID != 0 { AudioHardwareDestroyAggregateDevice(deviceID); deviceID = 0 }
        if tapID != 0 { AudioHardwareDestroyProcessTap(tapID); tapID = 0 }
    }

    deinit { stop() }
}
