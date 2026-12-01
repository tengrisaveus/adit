import AVFoundation
import ScreenCaptureKit

/// Keeps the last 30 seconds of the Mac's sound output in memory, so a
/// lookup on a video (usually paused right after the line) can attach the
/// sentence that was just spoken. Nothing is written to disk until a lookup
/// finds speech, and the file is deleted once the card is added.
///
/// Runs only while "sentence audio from video" is on; macOS shows its
/// screen-recording indicator meanwhile (ScreenCaptureKit captures the audio).
final class SystemAudio: NSObject, SCStreamOutput, SCStreamDelegate {
    static let shared = SystemAudio()
    static let seconds = 30.0

    private var stream: SCStream?
    private var starting = false
    private let queue = DispatchQueue(label: "system-audio")
    // Ring buffer of mono samples, only touched on `queue`.
    private var ring: [Float] = []
    private var next = 0
    private var filled = 0
    private var rate = 48000.0

    var isRunning: Bool { stream != nil }

    func start() {
        guard stream == nil, !starting, CGPreflightScreenCaptureAccess() else { return }
        starting = true
        Task { @MainActor in
            defer { self.starting = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first else { return }
                let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
                let config = SCStreamConfiguration()
                config.capturesAudio = true
                config.excludesCurrentProcessAudio = true
                config.sampleRate = 48000
                config.channelCount = 1
                // Audio is what we want; keep the video side as small as it goes.
                config.width = 2
                config.height = 2
                config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                try await stream.startCapture()
                self.stream = stream
                log("system audio: recording")
            } catch {
                log("system audio: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        guard let stream else { return }
        self.stream = nil
        stream.stopCapture { _ in }
        queue.async { self.ring = []; self.next = 0; self.filled = 0 }
        log("system audio: stopped")
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("system audio stopped: \(error.localizedDescription)")
        DispatchQueue.main.async { if self.stream === stream { self.stream = nil } }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, buffer.isValid,
              let format = buffer.formatDescription?.audioStreamBasicDescription,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return }
        let channels = max(1, Int(format.mChannelsPerFrame))
        let interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        if ring.isEmpty || format.mSampleRate != rate {
            rate = format.mSampleRate
            ring = [Float](repeating: 0, count: Int(Self.seconds * rate))
            next = 0
            filled = 0
        }
        try? buffer.withAudioBufferList { list, _ in
            let frames = buffer.numSamples
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels {
                    if interleaved {
                        guard let data = list[0].mData?.assumingMemoryBound(to: Float.self) else { return }
                        sum += data[frame * channels + channel]
                    } else if channel < list.count, let data = list[channel].mData?.assumingMemoryBound(to: Float.self) {
                        sum += data[frame]
                    }
                }
                ring[next] = sum / Float(channels)
                next = (next + 1) % ring.count
            }
            filled = min(ring.count, filled + frames)
        }
    }

    /// The buffered audio, oldest first.
    func snapshot() -> (samples: [Float], rate: Double)? {
        queue.sync {
            guard filled > 0, !ring.isEmpty else { return nil }
            let start = (next - filled + ring.count) % ring.count
            let firstPart = min(filled, ring.count - start)
            var out = Array(ring[start..<(start + firstPart)])
            if firstPart < filled { out += ring[0..<(filled - firstPart)] }
            return (out, rate)
        }
    }

    // MARK: finding the sentence

    /// The last stretch of speech: from the last sound back to a pause of
    /// 0.7 s (the line before it), at most 10 s, with a little room on both
    /// sides. Nil when nothing above the noise floor was heard.
    static func sentence(in samples: [Float], rate: Double) -> [Float]? {
        let frame = max(1, Int(rate * 0.02))  // 20 ms
        let count = samples.count / frame
        guard count > 25 else { return nil }
        var energy = [Float](repeating: 0, count: count)
        samples.withUnsafeBufferPointer { s in
            for i in 0..<count {
                var sum: Float = 0
                for j in (i * frame)..<((i + 1) * frame) { sum += s[j] * s[j] }
                energy[i] = (sum / Float(frame)).squareRoot()
            }
        }
        let floor = energy.sorted()[count / 10]
        let threshold = max(floor * 3.2, 0.006)  // about -44 dBFS at least
        let loud = energy.map { $0 > threshold }
        // The last place with at least 60 ms of sound: a lone click is not speech.
        guard let last = (2..<count).reversed().first(where: { loud[$0] && loud[$0 - 1] && loud[$0 - 2] }) else { return nil }
        let pause = Int(0.7 / 0.02), longest = Int(10 / 0.02)
        var first = last, quiet = 0, i = last
        while i > 0, last - i < longest {
            i -= 1
            if loud[i] { first = i; quiet = 0 } else { quiet += 1; if quiet >= pause { break } }
        }
        let start = max(0, first * frame - Int(rate * 0.25))
        let end = min(samples.count, (last + 1) * frame + Int(rate * 0.35))
        guard end - start > Int(rate * 0.5) else { return nil }
        return Array(samples[start..<end])
    }

    /// Mono AAC in an .m4a (Anki plays it on Mac and iPhone), peak-normalised
    /// and faded in and out over 10 ms so it does not click.
    static func writeM4A(_ input: [Float], rate: Double, to url: URL) -> Bool {
        var samples = input
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        if peak > 0, peak < 0.9 { let gain = 0.9 / peak; for i in samples.indices { samples[i] *= gain } }
        let fade = min(samples.count / 2, Int(rate * 0.01))
        for i in 0..<fade {
            let g = Float(i) / Float(fade)
            samples[i] *= g
            samples[samples.count - 1 - i] *= g
        }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return false }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000]
        try? FileManager.default.removeItem(at: url)
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        } catch {
            log("audio clip: \(error.localizedDescription)")
            return false
        }
        return FileManager.default.fileExists(atPath: url.path)
    }
}
