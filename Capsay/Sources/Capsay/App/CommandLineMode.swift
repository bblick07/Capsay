import Foundation

/// Headless entry points used by the setup script and for measuring latency:
///   Capsay --download [stt] [cleanup]
///   Capsay --transcribe file.wav [--stt id] [--cleanup id] [--vocab "A, B"] [--runs n]
///   Capsay --restore-capslock
enum CommandLineMode {
    static func run(_ arguments: [String]) async -> Int32 {
        func value(_ name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        let stt = STTModel(rawValue: value("--stt") ?? "") ?? .parakeetV3
        let cleanup = CleanupModel(rawValue: value("--cleanup") ?? "") ?? .s1Mini
        do {
            if arguments.contains("--restore-capslock") {
                return CapsLockRemap.restore() ? 0 : 1
            }
            let pipeline = TranscriptionPipeline()
            let clock = ContinuousClock()
            var began = clock.now
            print("Loading \(stt.title)"); fflush(stdout)
            try await pipeline.loadSpeech(stt, progress: { _ in })
            print(String(format: "  ready in %.1f s", (clock.now - began).milliseconds / 1000))
            began = clock.now
            print("Loading \(cleanup.title)"); fflush(stdout)
            let styling = S1Styling(rawValue: value("--styling") ?? "") ?? .semiFormal
            try await pipeline.loadCleanup(cleanup, styling: styling, ollamaModel: value("--ollama") ?? "", progress: { _ in })
            print(String(format: "  ready in %.1f s", (clock.now - began).milliseconds / 1000))

            let files = arguments.enumerated().filter { $0.element == "--transcribe" && $0.offset + 1 < arguments.count }
                .map { arguments[$0.offset + 1] }
            for path in files {
                let samples = try AudioRecorder.load(file: URL(fileURLWithPath: path))
                for run in 1...(Int(value("--runs") ?? "1") ?? 1) {
                    let r = try await pipeline.process(
                        samples, vocabulary: Settings.terms(in: value("--vocab") ?? ""), bypassCleanup: false, namesMayChange: { _ in arguments.contains("--ask") })
                    print(String(format: "[%@ run %d] %.1f s audio | stt %.0f ms | cleanup %.0f ms | total %.0f ms",
                                 (path as NSString).lastPathComponent, run,
                                 Double(samples.count) / 16_000, r.sttMs, r.cleanupMs, r.totalMs))
                    if run == 1 {
                        print("  raw:   \(r.raw)\n  final: \(r.text)")
                        if let f = r.fallback { print("  fallback: \(f)") }
                    }
                }
            }
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            if status == KERN_SUCCESS { print("Memory footprint: \(info.phys_footprint / 1_000_000) MB, resident \(info.resident_size / 1_000_000) MB") }
            return 0
        } catch {
            FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }
}
