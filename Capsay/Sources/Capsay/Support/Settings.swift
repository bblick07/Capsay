import Combine
import Foundation

enum STTModel: String, CaseIterable, Identifiable {
    case whisperSmallEn, whisperBaseEn, parakeetV3
    var id: String { rawValue }

    var title: String {
        switch self {
        case .whisperSmallEn: return "Whisper Small.en (487 MB)"
        case .whisperBaseEn: return "Whisper Base.en (147 MB)"
        case .parakeetV3: return "Parakeet TDT 0.6B v3, 4-bit (336 MB)"
        }
    }

    /// Folder name in argmaxinc/whisperkit-coreml.
    var whisperVariant: String? {
        switch self {
        case .whisperSmallEn: return "openai_whisper-small.en"
        case .whisperBaseEn: return "openai_whisper-base.en"
        default: return nil
        }
    }

    var vocabularyNote: String {
        whisperVariant != nil
            ? "Passed to Whisper as a prompt hint, then used to fix spelling and capitalization in the result."
            : "Parakeet models take no prompt, so these terms fix spelling and capitalization in the transcript instead."
    }
}

enum CleanupModel: String, CaseIterable, Identifiable {
    case s1Mini, qwen08, ollama, none
    var id: String { rawValue }

    var title: String {
        switch self {
        // The model's license requires this exact name wherever it is used.
        case .s1Mini: return "S1-mini by Superwhisper (484 MB)"
        case .qwen08: return "Qwen 3.5 0.8B, 4-bit (533 MB)"
        case .ollama: return "Local Ollama"
        case .none: return "None / Raw STT"
        }
    }
}

/// S1-mini's trained "Styling" control values.
enum S1Styling: String, CaseIterable, Identifiable {
    case casual, semiCasual = "semi-casual", semiFormal = "semi-formal", formal
    var id: String { rawValue }
    var title: String {
        switch self {
        case .casual: return "Casual (all lowercase)"
        case .semiCasual: return "Semi-casual (closest to your words)"
        case .semiFormal: return "Semi-formal (standard writing)"
        case .formal: return "Formal (no contractions)"
        }
    }
}

@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var talkKey: TalkKey { didSet { d.set(talkKey.rawValue, forKey: "talkKey") } }
    @Published var tapKey: TapKey { didSet { d.set(tapKey.rawValue, forKey: "tapKey") } }
    @Published var sttModel: STTModel { didSet { d.set(sttModel.rawValue, forKey: "sttModel") } }
    @Published var cleanupModel: CleanupModel { didSet { d.set(cleanupModel.rawValue, forKey: "cleanupModel") } }
    @Published var s1Styling: S1Styling { didSet { d.set(s1Styling.rawValue, forKey: "s1Styling") } }
    @Published var bypassCleanup: Bool { didSet { d.set(bypassCleanup, forKey: "bypassCleanup") } }
    @Published var ollamaModel: String { didSet { d.set(ollamaModel, forKey: "ollamaModel") } }
    @Published var vocabulary: String { didSet { d.set(vocabulary, forKey: "vocabulary") } }
    @Published var snippets: String { didSet { d.set(snippets, forKey: "snippets") } }

    /// Empty means automatic: the best small model installed.
    @Published var askModel: String { didSet { d.set(askModel, forKey: "askModel") } }
    @Published var speakRepliesByDefault: Bool { didSet { d.set(speakRepliesByDefault, forKey: "speakRepliesByDefault") } }

    /// 0 leaves the Ask AI panel fully see-through, 1 gives it a full glass backing.
    @Published var panelBacking: Double { didSet { d.set(panelBacking, forKey: "panelBacking") } }
    /// Whether spoken commands may act on the Mac. Capsay decides for each sentence whether it is one.
    /// Identifier of the reply voice; empty means the best installed.
    @Published var voiceID: String { didSet { d.set(voiceID, forKey: "voiceID") } }
    /// Below 1 is deeper.
    @Published var voicePitch: Double { didSet { d.set(voicePitch, forKey: "voicePitch") } }
    /// A composed British butler: voice preference and manner of speaking.
    @Published var butler: Bool { didSet { d.set(butler, forKey: "butler") } }
    @Published var addressAs: String { didSet { d.set(addressAs, forKey: "addressAs") } }
    /// 1 is the voice's normal pace.
    @Published var voiceSpeed: Double { didSet { d.set(voiceSpeed, forKey: "voiceSpeed") } }
    /// Listens for the assistant's name. Off until switched on: the microphone stays open.
    @Published var wakeWord: Bool { didSet { d.set(wakeWord, forKey: "wakeWord") } }
    @Published var assistantName: String { didSet { d.set(assistantName, forKey: "assistantName") } }
    @Published var interrupting: Bool { didSet { d.set(interrupting, forKey: "interrupting") } }
    /// Beta: hands-free listens while a task runs, sorts what it hears, and turns the Mac down while you talk.
    @Published var talkDuringTasks: Bool { didSet { d.set(talkDuringTasks, forKey: "talkDuringTasks") } }
    @Published var macControl: Bool { didSet { d.set(macControl, forKey: "macControlAllowed") } }
    /// Empty means automatic.
    @Published var actionModel: String { didSet { d.set(actionModel, forKey: "actionModel") } }
    @Published var modelTier: ModelTier { didSet { d.set(modelTier.rawValue, forKey: "modelTier") } }
    /// How Capsay moves the pointer during tasks and clicks.
    @Published var pointerSpeed: String { didSet { d.set(pointerSpeed, forKey: "pointerSpeed") } }

    private init() {
        talkKey = .current
        tapKey = .current
        sttModel = STTModel(rawValue: d.string(forKey: "sttModel") ?? "") ?? .parakeetV3
        cleanupModel = CleanupModel(rawValue: d.string(forKey: "cleanupModel") ?? "") ?? .s1Mini
        s1Styling = S1Styling(rawValue: d.string(forKey: "s1Styling") ?? "") ?? .semiFormal
        bypassCleanup = d.bool(forKey: "bypassCleanup")
        ollamaModel = d.string(forKey: "ollamaModel") ?? ""
        vocabulary = d.string(forKey: "vocabulary") ?? ""
        snippets = d.string(forKey: "snippets") ?? ""
        askModel = d.string(forKey: "askModel") ?? ""
        voiceID = d.string(forKey: "voiceID") ?? ""
        voicePitch = d.object(forKey: "voicePitch") as? Double ?? 1
        butler = d.bool(forKey: "butler")
        addressAs = d.string(forKey: "addressAs") ?? ""
        voiceSpeed = d.object(forKey: "voiceSpeed") as? Double ?? 1
        wakeWord = d.bool(forKey: "wakeWord")
        assistantName = d.string(forKey: "assistantName") ?? "Jarvis"
        interrupting = d.object(forKey: "interrupting") as? Bool ?? true
        talkDuringTasks = d.bool(forKey: "talkDuringTasks")
        panelBacking = d.object(forKey: "panelBacking") as? Double ?? 0.6
        macControl = d.object(forKey: "macControlAllowed") as? Bool ?? true
        actionModel = d.string(forKey: "actionModel") ?? ""
        modelTier = .current
        pointerSpeed = d.string(forKey: "pointerSpeed") ?? PointerSpeed.normal.rawValue
        speakRepliesByDefault = d.bool(forKey: "speakRepliesByDefault")
    }

    var vocabularyTerms: [String] { Self.terms(in: vocabulary) }

    nonisolated static func terms(in text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",\n;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

/// Speed or performance. Each is one model that answers, runs commands and works the screen,
/// so nothing is ever swapped in or out.
enum ModelTier: String, CaseIterable, Identifiable, Sendable {
    case speed, performance
    var id: String { rawValue }

    var title: String { self == .speed ? "Speed (Qwen3-VL 4B)" : "Performance (Qwen 3.5 4B)" }
    var model: String { self == .speed ? "qwen3-vl:4b-instruct" : "qwen3.5:4b-q4_K_M" }

    /// Every choice now uses one model for questions and commands.
    var oneModel: Bool { true }
    /// Both models can look at the screen.
    var seesScreen: Bool { true }

    /// Models Capsay itself loads (or once did); others in Ollama are left alone.
    static let capsayModels: Set<String> = ["gemma3:1b", "capsay-action:4b", "qwen3.5:4b", "qwen3.5:4b-q4_K_M", "gemma4:e4b", "qwen3-vl:4b-instruct", "qwen3-vl:8b-instruct"]

    /// Choices from older versions ("skills", "max") count as speed.
    static func stored(_ raw: String?) -> ModelTier { raw.flatMap(ModelTier.init) ?? .speed }
    static var current: ModelTier { stored(UserDefaults.standard.string(forKey: "modelTier")) }
}
