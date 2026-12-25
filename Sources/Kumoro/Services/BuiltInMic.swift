import AVFoundation
import CoreAudio
import CoreMedia

/// The Mac's own microphone, never a Bluetooth headset's. Opening a headset's mic (AirPods, Sony WH-1000XM…)
/// switches it to call mode: transparency comes on and music drops to phone quality. AVAudioEngine can't be pointed
/// at another device while a headset is the default input (its formats go stale and it won't start), so this uses
/// AVCaptureSession and hands out ordinary PCM buffers.
final class BuiltInMic: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// What the buffers are: 48 kHz mono Float32.
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "kumoro.builtin-mic", qos: .userInitiated)
    private var onBuffer: ((AVAudioPCMBuffer) -> Void)?

    /// The built-in microphone, if this Mac has one (a Mac mini, or a MacBook with the lid shut, may not).
    static var device: AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
            .devices.first { $0.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn) }
    }

    /// Starts capturing; `onBuffer` runs on a background queue. False if the mic couldn't be opened.
    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) -> Bool {
        stop()
        guard let device = Self.device, let input = try? AVCaptureDeviceInput(device: device) else { return false }
        self.onBuffer = onBuffer
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                                AVLinearPCMIsNonInterleaved: true, AVNumberOfChannelsKey: 1, AVSampleRateKey: 48_000]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            self.onBuffer = nil
            return false
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
        if !session.isRunning { self.onBuffer = nil }
        return session.isRunning
    }

    func stop() {
        if session.isRunning { session.stopRunning() }
        onBuffer = nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let onBuffer, let buffer = Self.pcm(sample) else { return }
        onBuffer(buffer)
    }

    private static func pcm(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let desc = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(cmAudioFormatDescription: desc), frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr else { return nil }
        return buffer
    }
}

/// Where listening gets its sound. With no device picked in Settings › Voice it's the Mac's own mic, so
/// headphones stay in music mode (falling back to the system default on a Mac without one). A picked device goes
/// through AVAudioEngine as before.
final class MicSource: @unchecked Sendable {
    enum Problem: Error, LocalizedError {
        case noInput
        var errorDescription: String? { "I can't open the microphone." }
    }

    private let engine = AVAudioEngine()
    private let builtIn = BuiltInMic()
    private var useBuiltIn = false
    private var engineRunning = false
    /// A chosen microphone, recorded directly: the engine's input follows the system default and would
    /// switch to Bluetooth headphones as soon as they connect (see KumoroMicCapture).
    private var pinnedUID: String?
    private var capture: KumoroMicCapture?
    static let pinnedFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!

    /// Picks the device and says what format its buffers will be in. Call before `start`.
    func prepare(uid: String?) throws -> AVAudioFormat {
        stop()
        useBuiltIn = uid == nil && BuiltInMic.device != nil
        if useBuiltIn { return BuiltInMic.format }
        pinnedUID = uid.flatMap { $0.isEmpty || AudioDevices.device(uid: $0) == nil ? nil : $0 }
        if pinnedUID != nil { return Self.pinnedFormat }
        AudioDevices.apply(uid: uid, to: engine)
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Problem.noInput }
        return format
    }

    /// Starts sending buffers (on a background thread).
    func start(bufferSize: AVAudioFrameCount = 1024, _ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        if useBuiltIn {
            guard builtIn.start(onBuffer) else { throw Problem.noInput }
            return
        }
        if let uid = pinnedUID {
            guard let mic = KumoroMicCapture(uid: uid, sampleRate: Self.pinnedFormat.sampleRate, onBuffer: onBuffer) else { throw Problem.noInput }
            capture = mic
            mic.start()
            return
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: bufferSize, format: format) { buffer, _ in onBuffer(buffer) }
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); throw error }
        engineRunning = true
    }

    func stop() {
        builtIn.stop()
        capture?.stop()
        capture = nil
        if engineRunning {
            if engine.isRunning { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
            engineRunning = false
        }
    }
}
