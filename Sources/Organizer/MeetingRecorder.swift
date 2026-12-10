import AVFoundation
import CoreAudio
import ScreenCaptureKit

/// Input devices the meeting recorder can listen to.
enum Microphones {
    struct Device: Identifiable, Hashable {
        /// Core Audio UID, stable across launches.
        let id: String
        let name: String
    }

    /// Chosen microphone (UID); empty = the system's default input.
    static var selected: String {
        get { UserDefaults.standard.string(forKey: "meeting.microphone") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "meeting.microphone") }
    }

    static func all() -> [Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static var defaultName: String? { AVCaptureDevice.default(for: .audio)?.localizedName }

    static func deviceID(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), uidPointer, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }
}

/// Writes one audio track as a 16 kHz mono WAV (small, crash-safe, ideal for speech recognition).
/// Accepts buffers in any format and pads silence so that the file stays aligned on the wall clock.
final class TrackWriter: @unchecked Sendable {
    static let rate = 16_000.0

    private let lock = NSLock()
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: TrackWriter.rate, channels: 1, interleaved: false)!
    private var frames: Int64 = 0
    private var currentLevel: Float = 0
    private var heardSomething = false

    init(url: URL) throws {
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: TrackWriter.rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    /// 0…1, for the level meters.
    var level: Float { lock.withLock { currentLevel } }
    /// False when the whole track is digital silence (nothing worth transcribing).
    var hasSound: Bool { lock.withLock { heardSomething } }
    var duration: Double { lock.withLock { Double(frames) / TrackWriter.rate } }

    /// - Parameter time: seconds since the start of the recording at which this buffer begins.
    func append(_ buffer: AVAudioPCMBuffer, at time: Double) {
        guard buffer.frameLength > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        guard let file else { return }
        if inputFormat != buffer.format {
            inputFormat = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * TrackWriter.rate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0 else { return }

        // The source stopped for a while (device change, no sound delivered): keep the timeline aligned.
        let gap = Int64(time * TrackWriter.rate) - frames
        if gap > Int64(TrackWriter.rate / 2) { writeSilence(gap, to: file) }

        if let samples = out.floatChannelData?[0] {
            var sum: Float = 0
            for i in 0..<Int(out.frameLength) { sum += samples[i] * samples[i] }
            let rms = (sum / Float(out.frameLength)).squareRoot()
            if rms > 0.0005 { heardSomething = true }
            // Rough dB scale mapped on 0…1 (-50 dB → 0, 0 dB → 1), with a little decay.
            let db = 20 * log10(max(rms, 0.000_01))
            currentLevel = max(min(max((db + 50) / 50, 0), 1), currentLevel * 0.7)
        }
        try? file.write(from: out)
        frames += Int64(out.frameLength)
    }

    private func writeSilence(_ count: Int64, to file: AVAudioFile) {
        var left = count
        let chunk = AVAudioFrameCount(TrackWriter.rate * 5)
        guard let silence = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: chunk) else { return }
        while left > 0 {
            silence.frameLength = AVAudioFrameCount(min(Int64(chunk), left))
            if let data = silence.floatChannelData?[0] { for i in 0..<Int(silence.frameLength) { data[i] = 0 } }
            try? file.write(from: silence)
            left -= Int64(silence.frameLength)
            frames += Int64(silence.frameLength)
        }
    }

    func close() {
        lock.withLock { file = nil; converter = nil }
    }
}

/// Records a meeting happening on this Mac as two tracks:
/// the microphone (me) and everything the computer plays (the others).
final class MeetingRecorder: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let micURL: URL
    let systemURL: URL

    private var session: AVCaptureSession?
    private var micDevice: String?
    private let micQueue = DispatchQueue(label: "organizer.meeting.microphone")
    private var stopped = false
    private var stream: SCStream?
    private var mic: TrackWriter?
    private var system: TrackWriter?
    private var startUptime: TimeInterval = 0
    private let queue = DispatchQueue(label: "organizer.meeting.audio")
    private var configObserver: NSObjectProtocol?
    private let lock = NSLock()
    private var systemFailure: String?

    /// UID of the microphone to use; nil = the system's default input.
    private let microphone: String?
    /// The chosen microphone is unplugged: the default input is used instead.
    private(set) var microphoneFallback = false

    init(micURL: URL, systemURL: URL, microphone: String? = nil) {
        self.micURL = micURL
        self.systemURL = systemURL
        self.microphone = microphone.flatMap { $0.isEmpty ? nil : $0 }
    }

    var micLevel: Float { mic?.level ?? 0 }
    var systemLevel: Float { system?.level ?? 0 }
    var micHasSound: Bool { mic?.hasSound ?? false }
    var systemHasSound: Bool { system?.hasSound ?? false }
    /// Set when the computer's sound could not be captured (permission refused…): the microphone still records.
    var systemWarning: String? { lock.withLock { systemFailure } }

    private var elapsed: Double { ProcessInfo.processInfo.systemUptime - startUptime }

    func start() async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw APIError(403, "Micro refusé : autorise Organizer dans Réglages Système › Confidentialité et sécurité › Micro.")
        }
        mic = try TrackWriter(url: micURL)
        startUptime = ProcessInfo.processInfo.systemUptime
        try startMicrophone()
        configObserver = NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { [weak self] note in
            // The microphone in use was unplugged (headset switched off…): carry on with the default input.
            guard let self, let gone = (note.object as? AVCaptureDevice)?.uniqueID else { return }
            self.micQueue.async {
                guard !self.stopped, gone == self.micDevice else { return }
                self.session?.stopRunning()
                self.session = nil
                try? self.startMicrophone(preferred: nil)
            }
        }
        do {
            system = try TrackWriter(url: systemURL)
            try await startSystemAudio()
        } catch {
            system?.close()
            system = nil
            try? FileManager.default.removeItem(at: systemURL)
            let denied = (error as NSError).domain == SCStreamErrorDomain && (error as NSError).code == SCStreamError.userDeclined.rawValue
            lock.withLock {
                systemFailure = denied
                    ? "Son de l'ordinateur non capté : autorise Organizer dans Réglages Système › Confidentialité et sécurité › Enregistrement de l'écran et de l'audio système, puis relance l'app."
                    : "Son de l'ordinateur non capté : \(error.localizedDescription)"
            }
        }
    }

    private func startMicrophone() throws { try startMicrophone(preferred: microphone) }

    /// Listens to the chosen microphone (or the system's default input) through a capture session.
    private func startMicrophone(preferred: String?) throws {
        let chosen = preferred.flatMap { AVCaptureDevice(uniqueID: $0) }
        microphoneFallback = microphone != nil && chosen == nil
        guard let device = chosen ?? AVCaptureDevice.default(for: .audio) else { throw APIError(500, "Aucun micro disponible.") }
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw APIError(500, "Micro inutilisable : \(device.localizedName)") }
        session.addInput(input)
        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: micQueue)
        guard session.canAddOutput(output) else { throw APIError(500, "Micro inutilisable : \(device.localizedName)") }
        session.addOutput(output)
        session.startRunning()
        self.session = session
        micDevice = device.uniqueID
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = Self.pcmBuffer(from: sampleBuffer) else { return }
        let length = Double(buffer.frameLength) / buffer.format.sampleRate
        mic?.append(buffer, at: elapsed - length)
    }

    private static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard sampleBuffer.isValid, sampleBuffer.numSamples > 0,
              let description = sampleBuffer.formatDescription,
              var asbd = description.audioStreamBasicDescription,
              let format = AVAudioFormat(streamDescription: &asbd),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleBuffer.numSamples)) else { return nil }
        buffer.frameLength = buffer.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(sampleBuffer.numSamples),
                                                           into: buffer.mutableAudioBufferList) == noErr else { return nil }
        return buffer
    }

    private func startSystemAudio() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw APIError(500, "Aucun écran disponible pour capter le son.") }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        // Only the sound matters: the picture is as small and as slow as allowed.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, let buffer = Self.pcmBuffer(from: sampleBuffer) else { return }
        let length = Double(buffer.frameLength) / buffer.format.sampleRate
        system?.append(buffer, at: elapsed - length)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock { systemFailure = "La capture du son de l'ordinateur s'est arrêtée : \(error.localizedDescription)" }
    }

    /// Stops both tracks and returns the length of the recording in seconds.
    @discardableResult
    func stop() async -> Double {
        let length = elapsed
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        let running = micQueue.sync { () -> AVCaptureSession? in
            stopped = true
            defer { session = nil }
            return session
        }
        running?.stopRunning()
        micQueue.sync {}
        if let stream { try? await stream.stopCapture() }
        stream = nil
        queue.sync {}
        mic?.close()
        system?.close()
        return length
    }
}
