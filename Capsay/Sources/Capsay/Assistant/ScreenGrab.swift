import AppKit
import ScreenCaptureKit
import Vision

/// A picture of the screen for a model that can see. Taken only when asked about the screen,
/// sent only to Ollama on this Mac, and never saved. `png` is the exception: a screenshot the person asked for.
enum ScreenGrab {
    enum Failure: LocalizedError {
        case noDisplay, encode
        var errorDescription: String? { "I couldn't take a picture of the screen." }
    }

    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows macOS's prompt the first time; after that it opens System Settings.
    static func ask() {
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }

    /// The display under the pointer, without Capsay's own panel, as JPEG at most 768 pixels wide.
    /// On an M4 the 9B model took 3.7 s to answer about a 768-pixel picture, 6 s at 1024 and 44 s
    /// at 1280 (where it also misread the text). The window's own text goes along, so small print isn't lost.
    static func jpeg() async throws -> String { try await jpeg(showing: nil, marks: []) }

    /// The display showing `area` (else the one under the pointer). Each mark is drawn as a
    /// numbered box, so a model can point at a control by its number. Rects are in screen points,
    /// top-left origin, as Accessibility gives them.
    static func jpeg(showing area: CGRect?, marks: [(number: Int, box: CGRect)], width: Double = 768) async throws -> String {
        let (image, _) = try await picture(showing: area, marks: marks, width: width)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.75])
        else { throw Failure.encode }
        return data.base64EncodedString()
    }

    /// The whole display at full sharpness, without Capsay's own windows.
    static func png(showing area: CGRect?) async throws -> Data {
        let (image, _) = try await picture(showing: area, marks: [], width: nil)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw Failure.encode }
        return data
    }

    private static func picture(showing area: CGRect?, marks: [(number: Int, box: CGRect)], width: Double?) async throws -> (CGImage, SCDisplay) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display: SCDisplay
        if let area, let found = content.displays.first(where: { $0.frame.contains(CGPoint(x: area.midX, y: area.midY)) }) {
            display = found
        } else {
            let mouse = NSEvent.mouseLocation
            let screenID = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }?
                .deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
            guard let match = content.displays.first(where: { $0.displayID == screenID }) ?? content.displays.first else { throw Failure.noDisplay }
            display = match
        }
        let mine = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scale = width.map { min(1, $0 / Double(display.width)) } ?? Double(filter.pointPixelScale)
        config.width = Int(Double(display.width) * scale)
        config.height = Int(Double(display.height) * scale)
        config.showsCursor = false
        var image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        if !marks.isEmpty { image = draw(marks, on: image, origin: display.frame.origin, scale: Double(config.width) / display.frame.width) ?? image }
        return (image, display)
    }

    /// A coarse grey grid of `area` (screen points, top-left origin), for telling whether the
    /// screen is still changing. Tiny, so each look costs a few milliseconds. Nil without permission.
    static func grid(of area: CGRect, columns: Int = 48, rows: Int = 30) async -> [UInt8]? {
        guard allowed, area.width > 4, area.height > 4 else { return nil }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.frame.intersects(area) }) else { return nil }
        let mine = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let local = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY).intersection(CGRect(origin: .zero, size: display.frame.size))
        guard local.width > 4, local.height > 4 else { return nil }
        config.sourceRect = local
        config.width = columns * 2
        config.height = rows * 2
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        var pixels = [UInt8](repeating: 0, count: columns * rows)
        guard let context = CGContext(data: &pixels, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        return pixels
    }

    /// Words on screen with where they are, read by macOS's own text recognition (no AI model,
    /// about a third of a second). For windows that show little through Accessibility: games,
    /// canvases, remote screens. Boxes are in screen points, top-left origin.
    static func recognizeText(in area: CGRect) async -> [(text: String, box: CGRect)] {
        guard allowed, area.width > 4, area.height > 4,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.frame.intersects(area) }) else { return [] }
        let mine = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
        let local = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY).intersection(CGRect(origin: .zero, size: display.frame.size))
        guard local.width > 4 else { return [] }
        let config = SCStreamConfiguration()
        config.sourceRect = local
        let scale = min(2, 2400 / local.width)
        config.width = Int(local.width * scale)
        config.height = Int(local.height * scale)
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return [] }
        return await Task.detached {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: image).perform([request])
            let origin = CGPoint(x: display.frame.minX + local.minX, y: display.frame.minY + local.minY)
            return (request.results ?? []).compactMap { observation -> (String, CGRect)? in
                guard let text = observation.topCandidates(1).first?.string, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                let b = observation.boundingBox // normalized, bottom-left origin
                let box = CGRect(x: origin.x + b.minX * local.width, y: origin.y + (1 - b.maxY) * local.height,
                                 width: b.width * local.width, height: b.height * local.height)
                return (text, box)
            }
        }.value
    }

    /// Share of grid cells that changed noticeably between two looks.
    static func change(_ a: [UInt8], _ b: [UInt8], threshold: Int = 14) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        var changed = 0
        for i in a.indices where abs(Int(a[i]) - Int(b[i])) > threshold { changed += 1 }
        return Double(changed) / Double(a.count)
    }

    private static func draw(_ marks: [(number: Int, box: CGRect)], on image: CGImage, origin: CGPoint, scale: Double) -> CGImage? {
        let w = image.width, h = image.height
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Flip so drawing uses the top-left origin the marks are in.
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: 1, y: -1)
        let graphics = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let font = NSFont.systemFont(ofSize: 10, weight: .bold)
        for mark in marks {
            let r = CGRect(x: (mark.box.minX - origin.x) * scale, y: (mark.box.minY - origin.y) * scale,
                           width: mark.box.width * scale, height: mark.box.height * scale)
            context.setStrokeColor(NSColor.systemYellow.cgColor)
            context.setLineWidth(1.5)
            context.stroke(r)
            let label = NSAttributedString(string: "\(mark.number)", attributes: [.font: font, .foregroundColor: NSColor.black])
            let size = label.size()
            let tag = CGRect(x: r.minX, y: max(0, r.minY - size.height), width: size.width + 4, height: size.height)
            context.setFillColor(NSColor.systemYellow.cgColor)
            context.fill(tag)
            label.draw(at: CGPoint(x: tag.minX + 2, y: tag.minY))
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}
