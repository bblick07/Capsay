using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Capsay;

enum SttModel { WhisperSmallEn, WhisperBaseEn, ParakeetV3 }

static class SttModels
{
    public static string Title(SttModel m) => m switch
    {
        SttModel.WhisperSmallEn => "Whisper Small.en (375 MB)",
        SttModel.WhisperBaseEn => "Whisper Base.en (160 MB)",
        _ => "Parakeet TDT 0.6B v3, 8-bit (670 MB)",
    };

    public static bool IsWhisper(SttModel m) => m != SttModel.ParakeetV3;

    public static string VocabularyNote(SttModel m) =>
        "These terms fix spelling and capitalization in the transcript (\"swift ui\" becomes \"SwiftUI\").";
}

enum CleanupModel { S1Mini, Qwen08, Ollama, None }

static class CleanupModels
{
    public static string Title(CleanupModel m) => m switch
    {
        // The model's license requires this exact name wherever it is used.
        CleanupModel.S1Mini => "S1-mini by Superwhisper (484 MB)",
        CleanupModel.Qwen08 => "Qwen 3.5 0.8B, 4-bit (533 MB)",
        CleanupModel.Ollama => "Local Ollama",
        _ => "None / Raw STT",
    };
}

/// S1-mini's trained "Styling" control values.
enum S1Styling { Casual, SemiCasual, SemiFormal, Formal }

static class S1Stylings
{
    public static string Raw(S1Styling s) => s switch
    {
        S1Styling.Casual => "casual",
        S1Styling.SemiCasual => "semi-casual",
        S1Styling.SemiFormal => "semi-formal",
        _ => "formal",
    };

    public static string Title(S1Styling s) => s switch
    {
        S1Styling.Casual => "Casual (all lowercase)",
        S1Styling.SemiCasual => "Semi-casual (closest to your words)",
        S1Styling.SemiFormal => "Semi-formal (standard writing)",
        _ => "Formal (no contractions)",
    };
}

/// Speed or performance. Each is one model that answers, runs commands and works the screen, so
/// nothing is ever swapped in or out.
enum ModelTier { Speed, Performance }

static class ModelTiers
{
    public const string Performance = "qwen3.5:4b-q4_K_M";
    public static string Model(this ModelTier tier) => tier == ModelTier.Performance ? Performance : Speed;
    public static string Title(this ModelTier tier) => tier == ModelTier.Performance ? "Performance (Qwen 3.5 4B)" : "Speed (Qwen3-VL 4B)";
    public static string About(this ModelTier tier) => tier == ModelTier.Performance
        ? "Understands more of what you ask, a little slower. Takes longer to get ready, and about 5 GB of memory while in use. Downloads 3.3 GB the first time."
        : "The quickest. About 4.5 GB of memory while Ask AI is open. Downloads 3.3 GB the first time.";

    public const string Speed = "qwen3-vl:4b-instruct";

    /// Models Capsay itself loads; others in Ollama are left alone.
    public static readonly HashSet<string> CapsayModels = ["gemma3:1b", "capsay-action:4b", "qwen3.5:4b", "gemma4:e4b", Speed, Performance, "capsay-custom:latest"];
}

/// How the pointer moves when Capsay drives it: slow enough to follow, or straight there.
enum PointerSpeed { Slow, Normal, Fast, Instant }

static class PointerSpeeds
{
    /// Pause between moves (ms), travel per move, and the fewest and most moves.
    public static (int Pause, double PerStep, int Least, int Most) Pace(PointerSpeed speed) => speed switch
    {
        PointerSpeed.Slow => (20, 25, 10, 40),
        PointerSpeed.Fast => (6, 90, 3, 10),
        PointerSpeed.Instant => (0, 1, 1, 1),
        _ => (12, 40, 6, 24),
    };
}

class Routine
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public List<string> Steps { get; set; } = [];
}

class TimerEntry
{
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public string Label { get; set; } = "";
    public DateTime End { get; set; }
    public bool Alarm { get; set; }
    public bool Reminder { get; set; }
    /// How often, as `When.Every` has it, for one that repeats.
    public string? Every { get; set; }
}

/// Everything the user can change, saved as JSON in %APPDATA%\Capsay\settings.json.
sealed class Settings : INotifyPropertyChanged
{
    static readonly string File = Path.Combine(Paths.Roaming, "settings.json");
    static readonly JsonSerializerOptions Json = new() { WriteIndented = true, Converters = { new JsonStringEnumConverter() } };
    // After File and Json: static fields are set in this order, and loading needs both.
    public static readonly Settings Shared = Load();

    public event PropertyChangedEventHandler? PropertyChanged;

    SttModel sttModel = SttModel.ParakeetV3;
    CleanupModel cleanupModel = CleanupModel.S1Mini;
    S1Styling s1Styling = S1Styling.SemiFormal;
    bool bypassCleanup;
    string ollamaModel = "", vocabulary = "", askModel = "", voiceId = "", addressAs = "", assistantName = "Jarvis", actionModel = "", snippets = "";
    bool speakRepliesByDefault, butler, wakeWord, interrupting = true, talkDuringTasks, pcControl = true, launchAtLogin;
    double panelBacking = 0.6, voicePitch = 1, voiceSpeed = 1;

    TalkKey talkKey;
    TapKey tapKey;
    public TalkKey TalkKey { get => talkKey; set => Set(ref talkKey, value); }
    public TapKey TapKey { get => tapKey; set => Set(ref tapKey, value); }

    string serverAddress = "", serverModel = "";
    bool serverSees;
    /// An OpenAI-compatible server on this computer or network, used instead of Ollama. Empty means Ollama.
    public string ServerAddress { get => serverAddress; set => Set(ref serverAddress, value); }
    public string ServerModel { get => serverModel; set => Set(ref serverModel, value); }
    string serverKey = "";
    public string ServerKey { get => serverKey; set => Set(ref serverKey, value); }
    bool serverShareScreen, serverShareMemory;
    public bool ServerShareScreen { get => serverShareScreen; set => Set(ref serverShareScreen, value); }
    public bool ServerShareMemory { get => serverShareMemory; set => Set(ref serverShareMemory, value); }
    public bool ServerSees { get => serverSees; set => Set(ref serverSees, value); }

    public SttModel SttModel { get => sttModel; set => Set(ref sttModel, value); }
    public CleanupModel CleanupModel { get => cleanupModel; set => Set(ref cleanupModel, value); }
    public S1Styling S1Styling { get => s1Styling; set => Set(ref s1Styling, value); }
    public bool BypassCleanup { get => bypassCleanup; set => Set(ref bypassCleanup, value); }
    public string OllamaModel { get => ollamaModel; set => Set(ref ollamaModel, value); }
    public string Vocabulary { get => vocabulary; set => Set(ref vocabulary, value); }
    public string Snippets { get => snippets; set => Set(ref snippets, value); }
    /// Empty means automatic: the best small model installed.
    public string AskModel { get => askModel; set => Set(ref askModel, value); }
    public bool SpeakRepliesByDefault { get => speakRepliesByDefault; set => Set(ref speakRepliesByDefault, value); }
    /// 0 leaves the Ask AI panel see-through, 1 gives it a solid backing.
    public double PanelBacking { get => panelBacking; set => Set(ref panelBacking, value); }
    /// Identifier of the reply voice; empty means the best installed.
    public string VoiceId { get => voiceId; set => Set(ref voiceId, value); }
    /// Below 1 is deeper.
    public double VoicePitch { get => voicePitch; set => Set(ref voicePitch, value); }
    /// A composed British butler: voice preference and manner of speaking.
    public bool Butler { get => butler; set => Set(ref butler, value); }
    public string AddressAs { get => addressAs; set => Set(ref addressAs, value); }
    /// 1 is the voice's normal pace.
    public double VoiceSpeed { get => voiceSpeed; set => Set(ref voiceSpeed, value); }
    /// Listens for the assistant's name. Off until switched on: the microphone stays open.
    public bool WakeWord { get => wakeWord; set => Set(ref wakeWord, value); }
    public string AssistantName { get => assistantName; set => Set(ref assistantName, value); }
    /// Beta: hands-free listens while a task runs, sorts what it hears, and turns the PC down while you talk.
    public bool TalkDuringTasks { get => talkDuringTasks; set => Set(ref talkDuringTasks, value); }
    public bool Interrupting { get => interrupting; set => Set(ref interrupting, value); }
    /// Whether spoken commands may act on the PC.
    public bool PcControl { get => pcControl; set => Set(ref pcControl, value); }
    /// Empty means automatic.
    public string ActionModel { get => actionModel; set => Set(ref actionModel, value); }
    ModelTier modelTier = ModelTier.Speed;
    public ModelTier ModelTier { get => modelTier; set => Set(ref modelTier, value); }
    public bool LaunchAtLogin { get => launchAtLogin; set => Set(ref launchAtLogin, value); }
    string microphone = "";
    /// Empty means the one Windows uses by default.
    public string Microphone { get => microphone; set => Set(ref microphone, value); }

    // Model locations. Empty means Capsay's own download.
    string modelsFolder = "", speechModelPath = "", cleanupModelPath = "", aiModelPath = "", visionModelPath = "";
    /// Where Capsay keeps the models it downloads.
    public string ModelsFolder { get => modelsFolder; set => Set(ref modelsFolder, value); }
    /// A folder with a sherpa-onnx Parakeet or Whisper model, used instead of the speech model picked.
    public string SpeechModelPath { get => speechModelPath; set => Set(ref speechModelPath, value); }
    /// A GGUF file used instead of S1-mini or Qwen 0.8B, with the prompt of whichever is picked.
    public string CleanupModelPath { get => cleanupModelPath; set => Set(ref cleanupModelPath, value); }
    /// A GGUF file (imported into Ollama) or an Ollama model name, for Ask AI, PC Control and screen tasks.
    public string AiModelPath { get => aiModelPath; set => Set(ref aiModelPath, value); }
    /// The vision projector (mmproj) GGUF that goes with the AI model file, so it can see the screen.
    public string VisionModelPath { get => visionModelPath; set => Set(ref visionModelPath, value); }

    PointerSpeed pointerSpeed = PointerSpeed.Normal;
    public PointerSpeed PointerSpeed { get => pointerSpeed; set => Set(ref pointerSpeed, value); }

    public List<Routine> Routines { get; set; } = [];
    public Dictionary<string, string> SpotifyLinks { get; set; } = [];
    public List<TimerEntry> Timers { get; set; } = [];

    [JsonIgnore] public List<string> VocabularyTerms => Terms(Vocabulary);

    public static List<string> Terms(string text) =>
        text.Split([',', '\n', ';', '\r']).Select(t => t.Trim()).Where(t => t.Length > 0).ToList();

    void Set<T>(ref T field, T value, [CallerMemberName] string name = "")
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return;
        field = value;
        if (loading) return;
        Save();
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
    }

    /// Calls `action` on the UI thread whenever the named setting changes.
    public void Watch(string name, Action action) =>
        PropertyChanged += (_, e) => { if (e.PropertyName == name) action(); };

    public void Save()
    {
        try
        {
            var temp = File + ".tmp";
            System.IO.File.WriteAllText(temp, JsonSerializer.Serialize(this, Json));
            System.IO.File.Move(temp, File, overwrite: true);
        }
        catch (Exception e) { Log.Error("settings save failed: " + e.Message); }
    }

    static bool loading;

    static Settings Load()
    {
        loading = true;
        try
        {
            if (System.IO.File.Exists(File))
                return JsonSerializer.Deserialize<Settings>(System.IO.File.ReadAllText(File), Json) ?? new Settings();
        }
        catch (Exception e) { Log.Error("settings load failed: " + e.Message); }
        finally { loading = false; }
        return new Settings();
    }
}
