import AppKit

/// Makes a text-only copy of a Qwen model (`capsay-action:4b` from qwen3.5:4b).
/// Mac Control never uses image weights, and they cost about 1 GB of memory. Weights
/// that hold them are copied byte for byte without them (as scripts/make-action-model.py does);
/// a download that keeps them in a separate file just leaves that file out.
enum ActionModelMaker {
    enum Failure: LocalizedError {
        case noTool, badFile(String), tool(String), noImageWeights
        var errorDescription: String? {
            switch self {
            case .noTool: return "Couldn't find Ollama's command-line tool."
            case .badFile(let why): return "Couldn't read the model: \(why)."
            case .tool(let message): return "Ollama couldn't create the model: \(message)"
            case .noImageWeights: return "The model has no image weights."
            }
        }
    }

    static func make(from source: String, as target: String, progress: @escaping ProgressFn) async throws {
        await OllamaClient.ensureRunning()
        let installed = try await OllamaClient.localModels().map(\.name)
        if installed.contains(target) { return }
        guard let tool = ollamaTool() else { throw Failure.noTool }
        let pulled = !installed.contains(source)
        if pulled { try await OllamaClient.pull(source, progress: progress) }

        let modelfile = try await OllamaClient.modelfile(source)
        let lines = modelfile.components(separatedBy: "\n")
        // The language weights are the largest file; an image projector may sit in another.
        func size(_ path: String) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0 }
        let files = lines.filter { $0.hasPrefix("FROM /") }.map { String($0.dropFirst(5)) }
        // Ollama on Apple Silicon may download MLX weights (many tensor files, no GGUF). Those
        // can't be copied this way, so the download itself is used.
        guard let weights = files.max(by: { size($0) < size($1) }) else {
            Log.app.info("\(source, privacy: .public) has no GGUF file; using it as is")
            return
        }
        let rest = lines.filter { !$0.hasPrefix("#") && !$0.hasPrefix("FROM ") }.joined(separator: "\n")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("capsay-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let gguf = dir.appendingPathComponent("text.gguf"), recipe = dir.appendingPathComponent("Modelfile")
        var from = gguf.path
        do {
            try await Task.detached(priority: .userInitiated) { try strip(URL(fileURLWithPath: weights), to: gguf) }.value
        } catch Failure.noImageWeights {
            from = weights // already text only: point at it, nothing is copied
        }
        try ("FROM \(from)\n" + rest).write(to: recipe, atomically: true, encoding: .utf8)
        try await run(tool, ["create", target, "-f", recipe.path])
        Log.app.info("Created \(target, privacy: .public)")
        // Only the copy is used; drop the original if Capsay downloaded it just for this.
        // Weights the copy shares stay on disk.
        if pulled { try? await run(tool, ["rm", source]) }
    }

    static func ollamaTool() -> URL? {
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: OllamaClient.appID)?
            .appendingPathComponent("Contents/Resources/ollama")
        let paths = [app?.path, "/usr/local/bin/ollama", "/opt/homebrew/bin/ollama"].compactMap { $0 }
        return paths.first(where: FileManager.default.isExecutableFile).map(URL.init(fileURLWithPath:))
    }

    private static func run(_ tool: URL, _ arguments: [String]) async throws {
        try await Task.detached {
            let process = Process(), errors = Pipe()
            process.executableURL = tool
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errors
            try process.run()
            let output = errors.fileHandleForReading.readDataToEndOfFile() // read before waiting, or a full pipe blocks it
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw Failure.tool(String(String(decoding: output, as: UTF8.self).suffix(300)))
            }
        }.value
    }

    // MARK: GGUF

    /// Writes `source` without its vision tensors and settings. Also run by `Capsay --strip-gguf`.
    static func strip(_ source: URL, to destination: URL) throws {
        let data = try Data(contentsOf: source, options: .alwaysMapped)
        var at = 0
        func take(_ count: Int) throws -> Data {
            guard count >= 0, at + count <= data.count else { throw Failure.badFile("file is cut short") }
            defer { at += count }
            return data.subdata(in: at..<(at + count))
        }
        func u32() throws -> UInt32 { try take(4).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) } }
        func u64() throws -> UInt64 { try take(8).withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) } }
        func string() throws -> Data { try take(Int(try u64())) }
        let scalar: [UInt32: Int] = [0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8]
        func skip(_ kind: UInt32) throws {
            if kind == 8 {
                at += Int(try u64())
            } else if kind == 9 {
                let inner = try u32(), count = Int(try u64())
                if let size = scalar[inner] { at += size * count } else { for _ in 0..<count { try skip(inner) } }
            } else if let size = scalar[kind] {
                at += size
            } else {
                throw Failure.badFile("unknown value type \(kind)")
            }
            guard at <= data.count else { throw Failure.badFile("file is cut short") }
        }

        guard try take(4) == Data("GGUF".utf8) else { throw Failure.badFile("not a GGUF file") }
        let version = try u32(), tensorCount = try u64(), settingCount = try u64()
        var align = 32, settings: [Range<Int>] = []
        for _ in 0..<settingCount {
            let start = at
            let key = try string(), kind = try u32()
            if key == Data("general.alignment".utf8) { align = Int(try u32()) } else { try skip(kind) }
            if key.range(of: Data(".vision.".utf8)) == nil { settings.append(start..<at) }
        }

        struct Tensor { let name: Data, dims: [UInt64], kind: UInt32, offset: Int; var length = 0 }
        var tensors: [Tensor] = []
        for _ in 0..<tensorCount {
            let name = try string()
            let dims = try (0..<Int(try u32())).map { _ in try u64() }
            tensors.append(Tensor(name: name, dims: dims, kind: try u32(), offset: Int(try u64())))
        }
        func pad(_ n: Int) -> Int { (align - n % align) % align }
        let base = at + pad(at)
        tensors.sort { $0.offset < $1.offset }
        for i in tensors.indices { // includes padding up to the next tensor
            tensors[i].length = (i + 1 < tensors.count ? tensors[i + 1].offset : data.count - base) - tensors[i].offset
        }
        let keep = tensors.filter { !$0.name.starts(with: Data("v.".utf8)) && !$0.name.starts(with: Data("mm.".utf8)) }
        guard keep.count < tensors.count else { throw Failure.noImageWeights }

        var header = Data("GGUF".utf8)
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) } }
        put(version); put(UInt64(keep.count)); put(UInt64(settings.count))
        for range in settings { header.append(data.subdata(in: range)) }
        var offset = 0
        for tensor in keep {
            put(UInt64(tensor.name.count)); header.append(tensor.name)
            put(UInt32(tensor.dims.count)); tensor.dims.forEach { put($0) }
            put(tensor.kind); put(UInt64(offset))
            offset += tensor.length + pad(tensor.length)
        }
        header.append(Data(count: pad(header.count)))

        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw Failure.badFile("can't write the copy") }
        let out = try FileHandle(forWritingTo: destination)
        defer { try? out.close() }
        try out.write(contentsOf: header)
        for tensor in keep {
            var start = base + tensor.offset
            let end = start + tensor.length
            guard end <= data.count else { throw Failure.badFile("file is cut short") }
            while start < end {
                let stop = min(end, start + (16 << 20))
                try out.write(contentsOf: data[start..<stop])
                start = stop
            }
            try out.write(contentsOf: Data(count: pad(tensor.length)))
        }
    }
}
