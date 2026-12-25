import AVFoundation
import CoreMedia

/// Records one specific microphone, whatever the Mac's default input is.
/// AVAudioEngine's input follows the system default here: with the built-in mic chosen in settings, connecting
/// Bluetooth headphones (made the default) switched the engine to the headset mic within milliseconds, every
/// time it was set back. The headset mic then failed to start and Kumoro heard nothing (22 Dec, WH-1000XM6).
/// A capture session bound to the device keeps the chosen microphone, and leaves the headphones in music mode.
final class KumoroMicCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "dev.kumoro.kumoro.mic", qos: .userInitiated)
    private let onBuffer: (AVAudioPCMBuffer) -> Void

    /// Nil when no microphone has this Core Audio UID (it was unplugged) or it can't be opened.
    /// - sampleRate: a fixed rate for callers that must know the format up front; nil keeps the device's own.
    init?(uid: String, sampleRate: Double? = nil, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) {
        guard let device = AVCaptureDevice(uniqueID: uid), device.hasMediaType(.audio),
              let input = try? AVCaptureDeviceInput(device: device) else { return nil }
        self.onBuffer = onBuffer
        super.init()
        let output = AVCaptureAudioDataOutput()
        // Float samples at the device's own rate: the same kind of buffer an engine tap delivers.
        var settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: true, AVNumberOfChannelsKey: 1]
        if let sampleRate { settings[AVSampleRateKey] = sampleRate }
        output.audioSettings = settings
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else { session.commitConfiguration(); return nil }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        output.setSampleBufferDelegate(self, queue: queue)
    }

    func start() { queue.async { [session] in session.startRunning() } }
    func stop() { queue.async { [session] in session.stopRunning() } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        if let buffer = Self.pcm(sample) { onBuffer(buffer) }
    }

    static func pcm(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: asbd) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}
