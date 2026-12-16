import CryptoKit
import FluidAudio
import Foundation
import WhisperKit

typealias ProgressFn = @Sendable (Double) -> Void

struct GGUFModel {
    let repo: String
    let revision: String // pinned, so the bytes can never change under us
    let file: String
    let size: Int64
    let sha256: String

    static let s1Mini = GGUFModel(
        repo: "superwhisper/s1-mini-GGUF", revision: "34add00a48a2e5d24e5a4ee5405a99620a3a240c",
        file: "s1-mini-q4_k_m.gguf", size: 484_219_808,
        sha256: "3b41ebe2502cbd03e811d5d16b022f5ab551eda58d62597d152f89535003c634")
    static let qwen08 = GGUFModel(
        repo: "unsloth/Qwen3.5-0.8B-GGUF", revision: "6ab461498e2023f6e3c1baea90a8f0fe38ab64d0",
        file: "Qwen3.5-0.8B-Q4_K_M.gguf", size: 532_517_120,
        sha256: "bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517")

    var url: URL { URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(file)")! }
    var local: URL { ModelStore.root.appendingPathComponent("gguf/\(file)") }
}

/// Downloads weights once into Application Support; everything after that is offline.
enum ModelStore {
    static let root: URL = {
        let url = URL.applicationSupportDirectory.appendingPathComponent("Capsay/Models")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    enum Failure: LocalizedError {
        case badStatus(Int, String), checksum(String)
        var errorDescription: String? {
            switch self {
            case .badStatus(let code, let file): return "Downloading \(file) failed (HTTP \(code))."
            case .checksum(let file): return "\(file) did not match its expected checksum and was discarded."
            }
        }
    }

    // MARK: Whisper

    static func whisper(_ variant: String, progress: @escaping ProgressFn) async throws -> URL {
        let base = root.appendingPathComponent("whisper")
        let folder = base.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(variant)")
        let marker = folder.appendingPathComponent(".complete")
        if FileManager.default.fileExists(atPath: marker.path) { return folder }
        let downloaded = try await WhisperKit.download(variant: variant, downloadBase: base) {
            progress($0.fractionCompleted)
        }
        try Data().write(to: marker)
        return downloaded
    }

    // MARK: Parakeet family

    static func parakeet(_ model: STTModel, progress: @escaping ProgressFn) async throws -> AsrModels {
        // FluidAudio uses the parent of `to:` and picks its own folder name inside it.
        let directory = root.appendingPathComponent("parakeet/x")
        return try await AsrModels.downloadAndLoad(
            to: directory,
            version: .v3,
            encoderPrecision: .int4,
            progressHandler: { progress($0.fractionCompleted) })
    }

    // MARK: GGUF

    static func gguf(_ model: GGUFModel, progress: @escaping ProgressFn) async throws -> URL {
        let fm = FileManager.default
        if let size = try? fm.attributesOfItem(atPath: model.local.path)[.size] as? Int64, size == model.size {
            return model.local
        }
        try fm.createDirectory(at: model.local.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = model.local.appendingPathExtension("part")
        try await FileDownload(progress: progress).run(from: model.url, to: part, name: model.file)
        guard try sha256(of: part) == model.sha256 else {
            try? fm.removeItem(at: part)
            throw Failure.checksum(model.file)
        }
        try? fm.removeItem(at: model.local)
        try fm.moveItem(at: part, to: model.local)
        return model.local
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty else { return false }
            hash.update(data: chunk)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: ProgressFn
    private var continuation: CheckedContinuation<Void, Error>?
    private var destination: URL!
    private var name = ""
    private var result: Result<Void, Error> = .success(())

    init(progress: @escaping ProgressFn) { self.progress = progress }

    func run(from url: URL, to destination: URL, name: String) async throws {
        self.destination = destination
        self.name = name
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation { c in
            continuation = c
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { result = .failure(ModelStore.Failure.badStatus(status, name)); return }
        result = Result {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        continuation?.resume(with: error.map { .failure($0) } ?? result)
        continuation = nil
    }
}
