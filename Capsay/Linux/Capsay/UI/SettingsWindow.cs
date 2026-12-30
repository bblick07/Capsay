using System.Diagnostics;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;

namespace Capsay;

/// What Capsay shows about itself in Settings: the state of each model.
sealed class AppState
{
    public static readonly AppState Shared = new();
    public event Action? Changed;
    string speech = "Not loaded", cleanup = "Not loaded", timing = "", status = "Starting";
    public string SpeechStatus { get => speech; set { speech = value; Changed?.Invoke(); } }
    public string CleanupStatus { get => cleanup; set { cleanup = value; Changed?.Invoke(); } }
    public string LastTiming { get => timing; set { timing = value; Changed?.Invoke(); } }
    public string Status { get => status; set { status = value; Changed?.Invoke(); } }
}

/// The Settings window, built in code. Every control writes straight to Settings, which saves itself.
sealed class SettingsWindow : Window
{
    readonly Settings s = Settings.Shared;
    readonly VoicePreview preview = new();
    readonly TextBlock speechState = Note(""), cleanupState = Note(""), timing = Note(""), keyboard = Note(""), micTest = Note("");
    readonly ComboBox askModel = new(), actionModel = new(), ollamaModel = new(), voice = new();
    readonly StackPanel routinesPanel = new();
    List<OllamaModel> models = [];
    bool testing;

    sealed record Choice(string Title, object Value)
    {
        public override string ToString() => Title;
    }

    public SettingsWindow()
    {
        Title = "Capsay Settings";
        Width = 680;
        Height = 740;
        MinWidth = 540;
        MinHeight = 480;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Background = Capsay.Theme.Brush(Capsay.Theme.Surface);
        FontFamily = Capsay.Theme.Font;
        try { Icon = new WindowIcon(Path.Combine(Paths.AppDir, "capsay.png")); } catch { }

        var tabs = new TabControl { Padding = new Thickness(0) };
        tabs.Items.Add(Tab("General", General()));
        tabs.Items.Add(Tab("Dictation", Dictation()));
        tabs.Items.Add(Tab("Ask AI", AskAi()));
        tabs.Items.Add(Tab("PC Control", PcControl()));
        tabs.Items.Add(Tab("Assistant", Assistant()));
        tabs.Items.Add(Tab("Routines", Routines()));
        tabs.Items.Add(Tab("Models", ModelPaths()));
        Content = new Border { Padding = new Thickness(16, 12, 16, 16), Child = tabs };

        AppState.Shared.Changed += Refresh;
        Closed += (_, _) => AppState.Shared.Changed -= Refresh;
        Refresh();
        _ = LoadModels();
    }

    void Refresh() => Avalonia.Threading.Dispatcher.UIThread.Post(() =>
    {
        speechState.Text = "Speech model: " + AppState.Shared.SpeechStatus;
        cleanupState.Text = "Cleanup model: " + AppState.Shared.CleanupStatus;
        timing.Text = AppState.Shared.LastTiming;
        var problems = new[] { KeyboardProblem(), ClipboardTool.Problem, AtSpi.Problem }.Where(p => p != null).ToList();
        keyboard.Text = problems.Count == 0 ? "Keyboard, clipboard and app controls: working." : string.Join("\n", problems);
        keyboard.Foreground = Capsay.Theme.Brush(problems.Count == 0 ? Capsay.Theme.Good : Capsay.Theme.Bad);
    });

    static string? KeyboardProblem() => KeyMonitor.VirtualKeyboard < 0 ? "Capsay can't read the keyboard yet. Run install.sh in the Capsay folder, then log out and back in." : null;

    ComboBox MicrophonePicker()
    {
        var options = new List<Choice> { new("System default", "") };
        options.AddRange(AudioRecorder.Microphones().Select(n => new Choice(n, n)));
        var box = new ComboBox { ItemsSource = options, SelectedItem = options.FirstOrDefault(o => (string)o.Value == s.Microphone) ?? options[0], HorizontalAlignment = HorizontalAlignment.Stretch };
        box.SelectionChanged += (_, _) => { if (box.SelectedItem is Choice c) s.Microphone = (string)c.Value; };
        return box;
    }

    async void TestMicrophone()
    {
        if (testing) return;
        testing = true;
        var recorder = new AudioRecorder();
        Exception? failed = null;
        recorder.Start(e => failed = e);
        if (failed != null) { micTest.Text = failed.Message; testing = false; return; }
        micTest.Foreground = Capsay.Theme.Brush(Capsay.Theme.Muted);
        for (int i = 0; i < 30; i++)
        {
            await Task.Delay(100);
            micTest.Text = "Say something... " + new string('|', (int)Math.Round(recorder.Level * 20));
        }
        var samples = await recorder.Stop();
        var why = AudioRecorder.Diagnose(samples, 3);
        micTest.Foreground = Capsay.Theme.Brush(why == null ? Capsay.Theme.Good : Capsay.Theme.Bad);
        micTest.Text = why ?? $"Working: {AudioRecorder.CurrentName} hears you (peak {AudioRecorder.Peak(samples) * 100:0}%).";
        testing = false;
    }

    // Tabs

    Control General() => Page(
        Section("Status", speechState, cleanupState, timing, keyboard,
            Note($"Capsay runs in the top bar. Hold {Hotkeys.Name} anywhere to dictate.")),
            Section("Keys",
                Field("Hold to talk", Combo(Enum.GetValues<TalkKey>().Select(v => new Choice(Hotkeys.Title(v), v)), s.TalkKey, v => s.TalkKey = (TalkKey)v)),
                Field("Tap twice for hands-free", Combo(Enum.GetValues<TapKey>().Select(v => new Choice(v.ToString(), v)), s.TapKey, v => s.TapKey = (TapKey)v)),
                Note("With Shift, the talk key opens Ask AI; with Ctrl + Shift, it starts hands-free. Tapping twice works while Ask AI is open. Reopen Settings to update the other hints.")),
        Section("Microphone",
            Field("Microphone", MicrophonePicker()),
            Row(Capsay.Theme.Button("Test", TestMicrophone), micTest),
            Row(Capsay.Theme.Button("Sound Settings", OpenSoundSettings))),
        Section("Startup",
            Check("Launch Capsay when I sign in", s.LaunchAtLogin, v => { s.LaunchAtLogin = v; Startup.Apply(v); })),
        Section("Files",
            Note($"Models: {Paths.Models}\nSettings and memory: {Paths.Roaming}"),
            Row(Capsay.Theme.Button("Open Models Folder", () => Open(Paths.Models)), Capsay.Theme.Button("Open Log", () => Open(Path.Combine(Paths.Local, "capsay.log"))))));

    static void OpenSoundSettings()
    {
        if (!Sh.Launch("gnome-control-center", "sound") && !Sh.Launch("systemsettings", "kcm_pulseaudio")) Sh.Launch("pavucontrol");
    }

    Control Dictation()
    {
        var stylingRow = Field("Writing style", Combo(Enum.GetValues<S1Styling>().Select(v => new Choice(S1Stylings.Title(v), v)), s.S1Styling, v => s.S1Styling = (S1Styling)v));
        var ollamaRow = Field("Ollama model", ollamaModel);
        void Visible()
        {
            stylingRow.IsVisible = s.CleanupModel == CleanupModel.S1Mini;
            ollamaRow.IsVisible = s.CleanupModel == CleanupModel.Ollama;
        }
        var cleanup = Combo(Enum.GetValues<CleanupModel>().Select(v => new Choice(CleanupModels.Title(v), v)), s.CleanupModel, v => { s.CleanupModel = (CleanupModel)v; Visible(); });
        Visible();
        ollamaModel.SelectionChanged += (_, _) => { if (ollamaModel.SelectedItem is Choice { Value: string name } && name.Length > 0) s.OllamaModel = name; };
        var vocabulary = new TextBox { Text = s.Vocabulary, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 90 };
        vocabulary.LostFocus += (_, _) => s.Vocabulary = vocabulary.Text ?? "";
        var snippets = new TextBox { Text = s.Snippets, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 90 };
        snippets.LostFocus += (_, _) => s.Snippets = snippets.Text ?? "";
        return Page(
            Section("Models",
                Field("Speech to text", Combo(Enum.GetValues<SttModel>().Select(v => new Choice(SttModels.Title(v), v)), s.SttModel, v => s.SttModel = (SttModel)v)),
                Field("Cleanup", cleanup), stylingRow, ollamaRow,
                Check("Skip cleanup (fastest: pastes the raw transcript)", s.BypassCleanup, v => s.BypassCleanup = v),
                Note("Models download once, then everything runs on this computer. Cloud-hosted Ollama models are hidden so dictation never leaves it.")),
            Section("Vocabulary", vocabulary,
                Note("Names, acronyms and terms, separated by commas. Example: MLX, SwiftUI, CSE. " + SttModels.VocabularyNote(s.SttModel))),
            Section("Voice snippets", snippets,
                Note("One per line, as name = text. Example: my email = you@example.com. While dictating, say just the name to type the text. Say \"scratch that\" to remove what was just pasted.")));
    }

    Control AskAi()
    {
        var server = new TextBox { Text = s.ServerAddress };
        var serverModel = new TextBox { Text = s.ServerModel };
        var warning = Note("");
        var shareScreen = Check("Allow sending screen text & screenshots to remote endpoint", s.ServerShareScreen, v => s.ServerShareScreen = v);
        var shareMemory = Check("Allow sending saved memories to remote endpoint", s.ServerShareMemory, v => s.ServerShareMemory = v);
        var testStatus = Note("");
        ServerKey.Migrate();
        var key = new TextBox { PasswordChar = '•' };
        var storePlain = Row(Capsay.Theme.Button("Store the key unencrypted anyway", () =>
        {
            if (LocalServer.Url(s.ServerAddress) is { } address && ServerKey.Set(key.Text ?? "", LocalServer.Account(address), allowPlain: true))
                testStatus.Text = "Key stored in a file only your account can read. It is not encrypted.";
        }));
        storePlain.IsVisible = false;
        void Warn()
        {
            var url = LocalServer.Url(s.ServerAddress);
            var remote = url != null && !LocalServer.IsLocal(url);
            warning.Text = s.ServerAddress.Trim().Length == 0 ? "" : url == null ? "That address can't be used (online servers need https). Capsay is using Ollama." : remote ? LocalServer.Warning : "";
            shareScreen.IsVisible = remote;
            shareMemory.IsVisible = remote;
            key.Text = url == null ? "" : ServerKey.Get(LocalServer.Account(url));
            testStatus.Text = "";
        }
        key.LostFocus += (_, _) =>
        {
            if (LocalServer.Url(s.ServerAddress) is not { } url || (key.Text ?? "") == ServerKey.Get(LocalServer.Account(url))) return;
            var saved = ServerKey.Set(key.Text ?? "", LocalServer.Account(url));
            testStatus.Text = saved ? "" : "This system has no working keyring, so the key can't be encrypted. It is kept until Capsay quits.";
            storePlain.IsVisible = !saved;
        };
        server.LostFocus += (_, _) => { s.ServerAddress = server.Text ?? ""; Warn(); };
        serverModel.LostFocus += (_, _) => s.ServerModel = serverModel.Text ?? "";
        Warn();
        askModel.SelectionChanged += (_, _) => { if (askModel.SelectedItem is Choice { Value: string name }) s.AskModel = name; };
        voice.SelectionChanged += (_, _) => { if (voice.SelectedItem is Choice { Value: string id }) s.VoiceId = id; };
        FillVoices();
        var address = new TextBox { Text = s.AddressAs };
        address.LostFocus += (_, _) => s.AddressAs = address.Text ?? "";
        var addressRow = Field("Address me as", address);
        addressRow.IsVisible = s.Butler;
        var tierNote = Note(s.ModelTier.About());
        var ollamaRow = Row(Capsay.Theme.Button("Install Ollama", () => OllamaInstaller.Start()));
        var ollamaNote = Note("");
        void ShowOllama()
        {
            ollamaRow.IsVisible = OllamaClient.Executable == null && !OllamaInstaller.Busy;
            ollamaNote.IsVisible = OllamaInstaller.Status.Length > 0;
            ollamaNote.Text = OllamaInstaller.Status;
        }
        void GotOllama() { ShowOllama(); _ = LoadModels(); }
        OllamaInstaller.Changed += ShowOllama;
        OllamaInstaller.Installed += GotOllama;
        Closed += (_, _) => { OllamaInstaller.Changed -= ShowOllama; OllamaInstaller.Installed -= GotOllama; };
        ShowOllama();
        return Page(
            Section("Model",
                Field("Model", Combo(Enum.GetValues<ModelTier>().Select(t => new Choice(t.Title(), t)), s.ModelTier, v => { s.ModelTier = (ModelTier)v; tierNote.Text = s.ModelTier.About(); _ = LoadModels(); })),
                tierNote,
                Field("Ask AI model", askModel),
                ollamaRow, ollamaNote,
                Note("Ask AI uses Ollama on this computer (install.sh installs it) unless you set another AI server below. \"Automatic\" uses the choice above: one model answers questions, does PC Control and can see the screen. Another model or AI server is used instead.")),
            Section("Other AI server (optional)",
                Field("Address (e.g. localhost:1234)", server), warning,
                Field("API key (only if the server needs one)", key),
                storePlain,
                Field("Model (needed online, or if the server has several)", serverModel),
                Check("This model can read pictures", s.ServerSees, v => s.ServerSees = v),
                shareScreen, shareMemory,
                Row(Capsay.Theme.Button("Test Connection", async () =>
                {
                    testStatus.Text = "Testing...";
                    var (passed, message) = await LocalServer.Test();
                    testStatus.Text = (passed ? "Passed: " : "Failed: ") + message;
                })), testStatus,
                Note("For LM Studio, llama.cpp and other OpenAI-compatible servers, including online services. Leave the address empty to use Ollama. Load the model with at least 8,000 tokens of context. The model choices are then ignored.")),
            Section("Voice",
                Check("Speak AI replies by default", s.SpeakRepliesByDefault, v => s.SpeakRepliesByDefault = v),
                Check("Butler style: prefers a British man's voice and answers calmly, with dry wit", s.Butler, v => { s.Butler = v; addressRow.IsVisible = v; FillVoices(); }),
                addressRow,
                Field("Voice", voice),
                Field("Speed", Slider(0.5, 1.8, s.VoiceSpeed, v => s.VoiceSpeed = v)),
                Field("Pitch", Slider(0.75, 1.25, s.VoicePitch, v => s.VoicePitch = v)),
                Row(Capsay.Theme.Button("Preview", () => preview.Play(s.VoiceId, s.VoiceSpeed, s.VoicePitch, s.Butler))),
                Note("Voices come from speech-dispatcher. More voices: install espeak-ng voices or another speech-dispatcher module.")),
            Section("Panel",
                Field("Background", Slider(0, 1, s.PanelBacking, v => s.PanelBacking = v)),
                Note($"Shift + {Hotkeys.Name} opens or closes the chat. Ctrl + Shift + {Hotkeys.Name} starts hands-free. Esc closes it.")));
    }

    Control PcControl()
    {
        actionModel.SelectionChanged += (_, _) => { if (actionModel.SelectedItem is Choice { Value: string name }) s.ActionModel = name; };
        var session = Sh.IsWayland
            ? "You're on a Wayland session: Capsay presses buttons through accessibility, but can't click at a spot or look at the screen. For those, choose \"Ubuntu on Xorg\" (or your desktop's X11 session) at the login screen."
            : "You're on an X11 session: everything works.";
        return Page(
            Section("PC Control",
                Check("PC Control: Capsay works out whether you are asking or giving a command. Off means it only answers.", s.PcControl, v => s.PcControl = v),
                Field("Action model", actionModel),
                Note(VoiceShortcuts.ModelAdvice()),
                Note("Automatic uses Speed or Performance, whichever is picked on the Ask AI tab. Pick any model you have in Ollama (\"ollama pull <name>\" adds one); Ask AI follows it unless given its own. A .gguf file can be set on the Models tab."),
                Note("Closing apps, sending, deleting, buying, and anything typed in a terminal ask first. Password fields are never typed into. Capsay can't delete files, run commands or send texts.")),
            Section("Screen tasks",
                Note("Ask for a job that takes many steps (\"go to Amazon and add AA batteries to my cart\", \"fill in this form\", \"take over\") and Capsay works the screen step by step. It reads each window's buttons and text through accessibility, and looks at a picture only when it needs to."),
                Note(session),
                Field("Pointer speed", Combo(Enum.GetValues<PointerSpeed>().Select(v => new Choice(v.ToString(), v)), s.PointerSpeed, v => s.PointerSpeed = (PointerSpeed)v)),
                Note($"While a task runs: click, scroll or type to pause it, hold {Hotkeys.Name} to steer it (\"actually make it AAA\"), press Esc twice to stop. It never buys, sends or deletes without asking, and stops for \"I am human\" checks.")));
    }

    Control Assistant()
    {
        var name = new TextBox { Text = s.AssistantName };
        name.LostFocus += (_, _) => { if ((name.Text ?? "").Trim().Length > 0) s.AssistantName = name.Text!.Trim(); };
        return Page(
            Section("Wake word",
                Check("Listen for \"Hey\" plus the name. Keeps the microphone open; speech is checked on this computer and dropped unless it starts with the name.", s.WakeWord, v => s.WakeWord = v),
                Field("Name", name),
                Check("Interrupt by voice: in hands-free, say \"stop\", \"wait\" or the name while it talks. With headphones, anything you say works.", s.Interrupting, v => s.Interrupting = v),
                Check("Talk during tasks (beta): hands-free keeps listening while a task runs. A change is made right away; another job waits its turn. The volume drops while you speak. It can mistake what it hears, so it's off until you turn it on. Capsay's own models only.", s.TalkDuringTasks, v => s.TalkDuringTasks = v)),
            Section("Memory",
                Note("Say \"remember that ...\", \"what do you remember?\" or \"forget ...\". Kept in a text file you can edit."),
                Row(Capsay.Theme.Button("Edit Memory File", () =>
                {
                    if (!File.Exists(MemoryStore.File)) File.WriteAllText(MemoryStore.File, "");
                    Open(MemoryStore.File);
                }))),
            Section("Timers and reminders",
                Note("Timers, alarms and reminders ring while Capsay is running. Calendar, mail and calling aren't available on Linux yet.")));
    }

    Control Routines()
    {
        FillRoutines();
        return Page(Section("Routines",
            Note("One command per line, worded as you would say it. Say the name to run it, or say \"When I say study mode, open Text Editor and play music\"."),
            routinesPanel,
            Row(Capsay.Theme.Button("Add Routine", () =>
            {
                s.Routines.Add(new Routine { Name = "Study mode", Steps = ["open Text Editor", "put this on the left"] });
                s.Save();
                FillRoutines();
            }))));
    }

    Control ModelPaths() => Page(
        Section("Speech recognition",
            PathField("Model folder", s.SpeechModelPath, v => s.SpeechModelPath = v, folder: true),
            Note("A folder with a sherpa-onnx Parakeet or Whisper model: encoder, decoder and tokens files (and a joiner for Parakeet). Used instead of the speech model picked on the Dictation tab.")),
        Section("Dictation cleanup",
            PathField("Model file", s.CleanupModelPath, v => s.CleanupModelPath = v),
            Note("A .gguf file used instead of the S1-mini or Qwen download. It gets the prompt of whichever cleanup model is picked on the Dictation tab.")),
        Section("AI and screen vision",
            PathField("AI model", s.AiModelPath, v => s.AiModelPath = v),
            PathField("Vision file", s.VisionModelPath, v => s.VisionModelPath = v),
            Note("Used for Ask AI, PC Control and screen reading. Pick a .gguf file, or type the name of a model already in Ollama (for example qwen3-vl:8b-instruct). A file is copied into Ollama as \"capsay-custom\" the first time."),
            Note("Vision file: the mmproj .gguf that comes with a vision model such as Qwen3-VL, so it can see the screen. Leave it empty for an Ollama name or a text-only model.")),
        Section("Downloads",
            PathField("Models folder", s.ModelsFolder, v => s.ModelsFolder = v, folder: true),
            Note($"Where Capsay saves the models it downloads. Empty means {Paths.DefaultModels}. Models Ollama downloads stay where Ollama keeps them.")));

    /// A text box for a path with a Browse button. Saves when the box loses focus or a file is picked.
    Control PathField(string label, string value, Action<string> changed, bool folder = false)
    {
        var box = new TextBox { Text = value, VerticalContentAlignment = VerticalAlignment.Center };
        box.LostFocus += (_, _) => changed(CustomModels.Clean(box.Text ?? ""));
        var browse = Capsay.Theme.Button("Browse...", async () =>
        {
            string? picked;
            if (folder)
            {
                var found = await StorageProvider.OpenFolderPickerAsync(new FolderPickerOpenOptions { Title = label });
                picked = found.FirstOrDefault()?.TryGetLocalPath();
            }
            else
            {
                var found = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
                {
                    Title = label, FileTypeFilter = [new FilePickerFileType("GGUF models") { Patterns = ["*.gguf"] }, FilePickerFileTypes.All],
                });
                picked = found.FirstOrDefault()?.TryGetLocalPath();
            }
            if (picked == null) return;
            box.Text = picked;
            changed(picked);
        });
        var clear = Capsay.Theme.Button("Clear", () => { box.Text = ""; changed(""); });
        browse.Margin = new Thickness(8, 0, 0, 0);
        clear.Margin = new Thickness(8, 0, 0, 0);
        var dock = new DockPanel();
        DockPanel.SetDock(clear, Dock.Right);
        DockPanel.SetDock(browse, Dock.Right);
        dock.Children.Add(clear);
        dock.Children.Add(browse);
        dock.Children.Add(box);
        return Field(label, dock);
    }

    void FillRoutines()
    {
        routinesPanel.Children.Clear();
        foreach (var routine in s.Routines.ToList())
        {
            var name = new TextBox { Text = routine.Name, Margin = new Thickness(0, 0, 8, 0) };
            name.LostFocus += (_, _) => { routine.Name = (name.Text ?? "").Trim(); s.Save(); };
            var steps = new TextBox { Text = string.Join("\n", routine.Steps), AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 80, Margin = new Thickness(0, 6, 0, 0) };
            steps.LostFocus += (_, _) => { routine.Steps = (steps.Text ?? "").Split('\n').Select(l => l.Trim()).Where(l => l.Length > 0).ToList(); s.Save(); };
            var top = new DockPanel();
            var delete = Capsay.Theme.Button("Delete", () => { s.Routines.Remove(routine); s.Save(); FillRoutines(); });
            DockPanel.SetDock(delete, Dock.Right);
            top.Children.Add(delete);
            top.Children.Add(name);
            routinesPanel.Children.Add(new Border
            {
                Padding = new Thickness(12), Margin = new Thickness(0, 0, 0, 10), CornerRadius = new CornerRadius(10), Background = Capsay.Theme.Brush(Capsay.Theme.Raised),
                Child = new StackPanel { Children = { top, steps } },
            });
        }
    }

    void FillVoices()
    {
        var options = new List<Choice> { new("Automatic (best installed)", "") };
        options.AddRange(Voices.Installed(s.Butler).Select(v => new Choice(v.Title, v.Id)));
        voice.ItemsSource = options;
        voice.SelectedItem = options.FirstOrDefault(o => (string)o.Value == s.VoiceId) ?? options[0];
    }

    async Task LoadModels()
    {
        try { models = await OllamaClient.LocalModels(); } catch { models = []; }
        var chat = models.Where(m => m.CanChat).ToList();
        Fill(askModel, $"Automatic ({ConversationEngine.Automatic(models)?.Name ?? ConversationEngine.DefaultModel})", chat, s.AskModel);
        Fill(actionModel, $"Automatic ({ActionEngine.Automatic(models)?.Name ?? ActionEngine.Fallback})", chat, s.ActionModel);
        Fill(ollamaModel, models.Count == 0 ? "No local Ollama models found" : "Choose...", models, s.OllamaModel);
    }

    static void Fill(ComboBox box, string automatic, List<OllamaModel> list, string chosen)
    {
        var options = new List<Choice> { new(automatic, "") };
        options.AddRange(list.Select(m => new Choice($"{m.Name} ({m.SizeLabel})", m.Name)));
        if (chosen.Length > 0 && !list.Any(m => m.Name == chosen)) options.Add(new Choice($"{chosen} (not installed)", chosen));
        box.ItemsSource = options;
        box.SelectedItem = options.FirstOrDefault(o => (string)o.Value == chosen) ?? options[0];
        box.HorizontalAlignment = HorizontalAlignment.Stretch;
    }

    // Building blocks

    static TabItem Tab(string title, Control content) => new() { Header = title, Content = content, FontSize = 13 };

    static Control Page(params Control[] sections)
    {
        var stack = new StackPanel { Margin = new Thickness(4, 12, 12, 12) };
        foreach (var section in sections) stack.Children.Add(section);
        return new ScrollViewer { Content = stack, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    static Control Section(string title, params Control[] children)
    {
        var stack = new StackPanel();
        var header = Capsay.Theme.Label(title, 15, weight: FontWeight.SemiBold);
        header.Margin = new Thickness(0, 0, 0, 10);
        stack.Children.Add(header);
        foreach (var c in children)
        {
            if (c.Margin == default) c.Margin = new Thickness(0, 0, 0, 10);
            stack.Children.Add(c);
        }
        return new Border
        {
            Background = Capsay.Theme.Brush(Capsay.Theme.Raised, 0.6), CornerRadius = new CornerRadius(12), Padding = new Thickness(16, 14, 16, 6),
            Margin = new Thickness(0, 0, 0, 14), BorderBrush = Capsay.Theme.Brush(Capsay.Theme.Line), BorderThickness = new Thickness(1), Child = stack,
        };
    }

    static TextBlock Note(string text) => Capsay.Theme.Label(text, 12, Capsay.Theme.Muted);

    static Control Field(string label, Control control)
    {
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("140,*") };
        var text = Capsay.Theme.Label(label, 13);
        text.VerticalAlignment = VerticalAlignment.Center;
        grid.Children.Add(text);
        Grid.SetColumn(control, 1);
        grid.Children.Add(control);
        return grid;
    }

    static StackPanel Row(params Control[] items)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        foreach (var i in items) { i.VerticalAlignment = VerticalAlignment.Center; row.Children.Add(i); }
        return row;
    }

    static CheckBox Check(string text, bool value, Action<bool> changed)
    {
        var box = new CheckBox { Content = Capsay.Theme.Label(text, 13), IsChecked = value };
        box.IsCheckedChanged += (_, _) => changed(box.IsChecked == true);
        return box;
    }

    static ComboBox Combo(IEnumerable<Choice> options, object current, Action<object> changed)
    {
        var list = options.ToList();
        var box = new ComboBox { ItemsSource = list, SelectedItem = list.FirstOrDefault(o => o.Value.Equals(current)), HorizontalAlignment = HorizontalAlignment.Stretch };
        box.SelectionChanged += (_, _) => { if (box.SelectedItem is Choice c) changed(c.Value); };
        return box;
    }

    static Slider Slider(double min, double max, double value, Action<double> changed)
    {
        var slider = new Slider { Minimum = min, Maximum = max, Value = value, VerticalAlignment = VerticalAlignment.Center };
        slider.ValueChanged += (_, e) => changed(Math.Round(e.NewValue, 2));
        return slider;
    }

    static void Open(string target) => Sh.Launch("xdg-open", target);
}

/// Starts Capsay when the person signs in, through an autostart entry.
static class Startup
{
    static string Entry => Path.Combine(Environment.GetEnvironmentVariable("XDG_CONFIG_HOME") ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".config"), "autostart", "capsay.desktop");

    public static void Apply(bool on)
    {
        try
        {
            if (!on) { File.Delete(Entry); return; }
            Directory.CreateDirectory(Path.GetDirectoryName(Entry)!);
            File.WriteAllText(Entry, $"[Desktop Entry]\nType=Application\nName=Capsay\nExec=\"{Environment.ProcessPath}\"\nIcon={Path.Combine(Paths.AppDir, "capsay.png")}\nX-GNOME-Autostart-enabled=true\nNoDisplay=false\n");
        }
        catch (Exception e) { Log.Error("startup: " + e.Message); }
    }
}
