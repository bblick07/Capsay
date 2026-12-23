import Combine
import Foundation

enum AppStatus: Equatable {
    case needsPermission
    case loading(String)
    case ready      // just finished a dictation
    case idle
    case listening
    case processing
    case failed(String)

    var title: String {
        switch self {
        case .needsPermission: return "Needs permission"
        case .loading(let what): return what
        case .ready: return "Ready, pasted"
        case .idle: return "Idle, hold \(TalkKey.name) to talk"
        case .listening: return "Listening"
        case .processing: return "Processing"
        case .failed(let why): return why
        }
    }

    var symbol: String {
        switch self {
        case .needsPermission, .failed: return "exclamationmark.triangle"
        case .loading: return "arrow.down.circle"
        case .ready: return "checkmark.circle"
        case .idle: return "capslock"
        case .listening: return "waveform"
        case .processing: return "ellipsis.circle"
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    @Published var status: AppStatus = .idle
    @Published var speechStatus = "Not loaded"
    @Published var cleanupStatus = "Not loaded"
    @Published var lastTiming = ""
}
