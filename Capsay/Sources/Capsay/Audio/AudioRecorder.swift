import AVFoundation
import os

/// Records the default input and returns 16 kHz mono Float32 PCM.
///
/// Uses a sink node rather than `installTap`: taps deliver ~100 ms blocks on
/// macOS, so the last syllable would be lost when the key is released.
final class AudioRecorder: @unchecked Sendable { // mutable state lives on `queue`
    static let sampleRate = 16_000.0
    private static let maxSeconds = 300.0

    /// Called if the microphone is lost mid-recording and no other one can be opened.
    var onInterruption: (@MainActor () -> Void)?

    /// Audio from before a device change, already at 16 kHz.
    private var earlier: [Float] = []

    private var engine: AVAudioEngine?
    private let live = OSAllocatedUnfairLock<CaptureBuffer?>(initialState: nil) // read by the HUD on main
    private var capture: CaptureBuffer? {
        get { live.withLock { $0 } }
        set { live.withLock { $0 = newValue } }
    }
    private var format: AVAudioFormat?
    private var observer: NSObjectProtocol?
    private let queue = DispatchQueue(label: "capsay.audio", qos: .userInteractive)

    enum Failure: LocalizedError {
        case noInput
        var errorDescription: String? { "No microphone is available." }
    }

    /// Opens the microphone off the main thread. `completion` runs on the main actor.
    func start(completion: @escaping @MainActor (Error?) -> Void) {
        queue.async {
            let began = ContinuousClock.now
            var failure: Error?
            self.earlier = []
            do { try self.open() } catch { failure = error; self.close() }
            Log.audio.info("mic open \((ContinuousClock.now - began).milliseconds, format: .fixed(precision: 0)) ms")
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(failure) } }
        }
    }

    /// Runs after any pending `start`, so a quick tap cannot leave the mic open.
    func stop() async -> [Float] {
        await withCheckedContinuation { continuation in
            queue.async {
                self.bank()
                continuation.resume(returning: self.earlier)
                self.earlier = []
            }
        }
    }

    /// Peak of the last ~30 ms, for the waveform.
    var level: Float { capture?.level ?? 0 }

    /// What has been captured so far, at 16 kHz, without stopping.
    func snapshot() async -> [Float] {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let capture = self.capture, let format = self.format else { return continuation.resume(returning: []) }
                continuation.resume(returning: Self.resample(capture.drain(), from: format.sampleRate))
            }
        }
    }

    /// Takes what has been captured and carries on recording, so nothing said meanwhile is lost.
    func take() async -> [Float] {
        await withCheckedContinuation { continuation in
            queue.async {
                var samples = self.earlier
                self.earlier = []
                if let capture = self.capture, let format = self.format { samples += Self.resample(capture.takeAll(), from: format.sampleRate) }
                continuation.resume(returning: samples)
            }
        }
    }

    /// Loudness since the last call; nil until the microphone has delivered audio.
    func takeLoudness() -> Double? { capture?.takeRMS() }

    /// Drops everything but the last moments, so waiting in silence does not pile up audio.
    func keepLast(seconds: Double) {
        queue.async {
            self.earlier = []
            if let capture = self.capture, let format = self.format { capture.keepLast(Int(format.sampleRate * seconds)) }
        }
    }

    private func open() throws {
        let engine = AVAudioEngine() // a fresh engine always follows the current default device
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.noInput }

        let capture = CaptureBuffer(capacity: Int(format.sampleRate * Self.maxSeconds))
        let sink = AVAudioSinkNode { _, frames, list in
            capture.append(list, frames: Int(frames))
            return noErr
        }
        engine.attach(sink)
        engine.connect(input, to: sink, format: format)
        engine.prepare()
        self.engine = engine
        self.capture = capture
        self.format = format
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in self?.queue.async { self?.reopen(after: engine) } }
        try engine.start()
    }

    /// Closes the microphone, keeping what it captured.
    private func bank() {
        if let capture, let format { earlier += Self.resample(capture.drain(), from: format.sampleRate) }
        close()
    }

    /// AirPods change sample rate when their mic opens, and devices get unplugged; carry on recording.
    private func reopen(after old: AVAudioEngine) {
        guard engine === old, !old.isRunning else { return }
        bank()
        do { try open() } catch {
            Log.audio.error("mic lost: \(error.localizedDescription)")
            close()
            DispatchQueue.main.async { MainActor.assumeIsolated { self.onInterruption?() } }
        }
    }

    private func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.stop()
        engine = nil
        capture = nil
        format = nil
    }

    static func resample(_ samples: [Float], from rate: Double) -> [Float] {
        guard !samples.isEmpty, rate != sampleRate,
              let source = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = AVAudioPCMBuffer(
                pcmFormat: target,
                frameCapacity: AVAudioFrameCount(Double(samples.count) * sampleRate / rate) + 1024)
        else { return samples }
        input.frameLength = input.frameCapacity
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied { status.pointee = .endOfStream; return nil }
            supplied = true
            status.pointee = .haveData
            return input
        }
        if let error { Log.audio.error("resample failed: \(error.localizedDescription)") }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }

    static func load(file url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let mono = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        return resample(mono, from: file.processingFormat.sampleRate)
    }
}

/// Preallocated mono buffer. The realtime thread only copies into it; the
/// lock is held for microseconds and never across an allocation.
private final class CaptureBuffer: @unchecked Sendable {
    private let storage: UnsafeMutablePointer<Float>
    private let capacity: Int
    private var count = 0
    private var peak: Float = 0
    private var energy = 0.0, energyCount = 0
    private let lock = OSAllocatedUnfairLock()

    init(capacity: Int) {
        self.capacity = capacity
        storage = .allocate(capacity: capacity)
    }
    deinit { storage.deallocate() }

    func append(_ list: UnsafePointer<AudioBufferList>, frames: Int) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        lock.lock()
        defer { lock.unlock() }
        let n = min(frames, capacity - count)
        guard n > 0, buffers.count > 0 else { return }
        var blockPeak: Float = 0
        var blockEnergy = 0.0
        let scale = 1 / Float(buffers.count)
        for i in 0..<n {
            var sum: Float = 0
            for buffer in buffers {
                guard let data = buffer.mData else { continue }
                let stride = Int(max(1, buffer.mNumberChannels))
                sum += data.assumingMemoryBound(to: Float.self)[i * stride]
            }
            let value = sum * scale
            storage[count + i] = value
            blockPeak = max(blockPeak, abs(value))
            blockEnergy += Double(value * value)
        }
        energy += blockEnergy
        energyCount += n
        count += n
        peak = max(blockPeak, peak * 0.8)
    }

    var level: Float { lock.withLock { peak } }

    func takeRMS() -> Double? {
        lock.withLock {
            guard energyCount > 0 else { return nil }
            defer { energy = 0; energyCount = 0 }
            return (energy / Double(energyCount)).squareRoot()
        }
    }

    func keepLast(_ n: Int) {
        lock.withLock {
            guard count > n else { return }
            storage.update(from: storage + (count - n), count: n) // forward copy; the regions may overlap
            count = n
        }
    }
    func takeAll() -> [Float] {
        lock.withLock {
            defer { count = 0 }
            return Array(UnsafeBufferPointer(start: storage, count: count))
        }
    }
    func drain() -> [Float] { lock.withLock { Array(UnsafeBufferPointer(start: storage, count: count)) } }
}

extension Duration {
    var milliseconds: Double {
        let c = components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }
}
