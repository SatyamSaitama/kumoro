import AppKit
import AudioToolbox
import AVFoundation
import CoreAudio
import Observation

struct AudioInputDevice: Identifiable, Hashable {
    var id: AudioDeviceID
    var uid: String
    var name: String
}

/// Input device listing/selection, a level-meter mic test, and "is another app using the mic" detection.
enum AudioDevices {
    static func inputs() -> [AudioInputDevice] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard inputChannels(id) > 0, let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName) else { return nil }
            return AudioInputDevice(id: id, uid: uid, name: name)
        }
    }

    static func device(uid: String?) -> AudioInputDevice? {
        guard let uid else { return nil }
        return inputs().first { $0.uid == uid }
    }

    static var defaultInput: AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr ? id : nil
    }

    /// True when some process (e.g. a call) is using the input device. Used for quiet mode.
    static func isInputBusy(_ id: AudioDeviceID? = defaultInput) -> Bool {
        guard let id else { return false }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &running) == noErr && running != 0
    }

    /// Apps other than Kumoro recording from a microphone right now (a WhatsApp or Teams call, a recording), from
    /// macOS's per-process audio list. Empty when none — or when macOS can't say.
    /// Screen and audio recorders: they share the mic happily, and someone recording a demo wants the wake word to work.
    /// Only calls and the like (which clash with a second listener) make Kumoro let go of the mic.
    nonisolated static let recorders = ["obs", "quicktime player", "screen studio", "cap", "loom", "cleanshot x", "kap", "ffmpeg",
                                        "screenflow", "camtasia", "voice memos", "audio hijack", "rode central", "screencapture"]

    nonisolated static func isRecorder(_ name: String?) -> Bool {
        guard let n = name?.lowercased() else { return false }
        return recorders.contains(n) || n.hasPrefix("obs")
    }

    static func otherAppsUsingMic() -> [NSRunningApplication] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        var out: [NSRunningApplication] = []
        for id in ids {
            var running: UInt32 = 0, pid: pid_t = 0
            var s1 = UInt32(MemoryLayout<UInt32>.size), s2 = UInt32(MemoryLayout<pid_t>.size)
            var inAddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var pidAddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(id, &inAddr, 0, nil, &s1, &running) == noErr, running != 0,
                  AudioObjectGetPropertyData(id, &pidAddr, 0, nil, &s2, &pid) == noErr, pid != me else { continue }
            // Apps only (a call or recorder); Kumoro's own helpers don't count.
            if let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier != Bundle.main.bundleIdentifier,
               !isRecorder(app.localizedName) { out.append(app) }
        }
        return out
    }

    /// Points an engine's input node at a specific device. Call before starting the engine.
    @discardableResult
    static func apply(uid: String?, to engine: AVAudioEngine) -> Bool {
        let requested = uid.flatMap { $0.isEmpty ? nil : $0 }
        let selected = requested == nil ? defaultInput : device(uid: requested)?.id
        guard var id = selected, let unit = engine.inputNode.audioUnit else { return false }
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr
    }

    private static func inputChannels(_ id: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                              mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }
}

/// Live input level for the "Test microphone" button. Nothing is recorded or stored.
@MainActor @Observable
final class MicTester {
    private(set) var level: Float = 0
    private(set) var running = false
    private(set) var error: String?
    @ObservationIgnored private var mic: MicSource?
    @ObservationIgnored private var stopTask: Task<Void, Never>?

    func start(uid: String?) {
        stop()
        error = nil
        let source = MicSource()
        guard (try? source.prepare(uid: uid)) != nil else { error = "No input from that device."; return }
        let onBuffer: (AVAudioPCMBuffer) -> Void = { [weak self] buffer in
            guard let data = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += data[i] * data[i] }
            let rms = sqrt(sum / Float(max(n, 1)))
            let db = 20 * log10(max(rms, 0.000_01))
            let norm = max(0, min(1, (db + 55) / 50))
            DispatchQueue.main.async { self?.level = norm }
        }
        do {
            try source.start(bufferSize: 1024, onBuffer)
            mic = source
            running = true
            stopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                self?.stop()
            }
        } catch {
            source.stop()
            self.error = error.localizedDescription
        }
    }

    func stop() {
        stopTask?.cancel()
        mic?.stop()
        mic = nil
        running = false
        level = 0
    }
}
