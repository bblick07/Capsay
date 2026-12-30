using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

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
    readonly TextBlock speechState = Theme.Label("", 12, Theme.Muted), cleanupState = Theme.Label("", 12, Theme.Muted), timing = Theme.Label("", 12, Theme.Muted);
    readonly ComboBox askModel = new(), actionModel = new(), ollamaModel = new(), voice = new();
    readonly StackPanel routinesPanel = new();
    List<OllamaModel> models = [];

    public SettingsWindow()
    {
        Title = "Capsay Settings";
        Width = 640;
        Height = 720;
        MinWidth = 520;
        MinHeight = 480;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Background = Theme.Brush(Theme.Surface);
        FontFamily = Theme.Font;
        Resources = Styles();
        try { Icon = System.Windows.Media.Imaging.BitmapFrame.Create(new Uri(Path.Combine(Paths.AppDir, "Capsay.ico"))); } catch { }

        var tabs = new TabControl { Background = Brushes.Transparent, BorderThickness = new Thickness(0), Padding = new Thickness(0) };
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

    void Refresh() => Dispatcher.BeginInvoke(() =>
    {
        speechState.Text = "Speech model: " + AppState.Shared.SpeechStatus;
        cleanupState.Text = "Cleanup model: " + AppState.Shared.CleanupStatus;
        timing.Text = AppState.Shared.LastTiming;
    });

    readonly TextBlock micTest = Theme.Label("", 12, Theme.Muted);
    bool testing;

    ComboBox MicrophonePicker()
    {
        var box = new ComboBox();
        box.Items.Add(new ComboBoxItem { Content = "Windows default", Tag = "" });
        foreach (var name in AudioRecorder.Microphones()) box.Items.Add(new ComboBoxItem { Content = name, Tag = name });
        box.SelectedItem = box.Items.Cast<ComboBoxItem>().FirstOrDefault(i => (string)i.Tag == s.Microphone) ?? box.Items[0];
        box.SelectionChanged += (_, _) => { if (box.SelectedItem is ComboBoxItem { Tag: string name }) s.Microphone = name; };
        return box;
    }

    /// Records three seconds and says whether anything came through.
    async void TestMicrophone()
    {
        if (testing) return;
        testing = true;
        var recorder = new AudioRecorder();
        Exception? failed = null;
        recorder.Start(e => failed = e);
        if (failed != null) { micTest.Text = failed.Message; testing = false; return; }
        micTest.Foreground = Theme.Brush(Theme.Muted);
        var meter = "";
        for (int i = 0; i < 30; i++)
        {
            await Task.Delay(100);
            var bars = (int)Math.Round(recorder.Level * 20);
            meter = new string('|', bars);
            micTest.Text = "Say something... " + meter;
        }
        var samples = await recorder.Stop();
        var why = AudioRecorder.Diagnose(samples, 3);
        micTest.Foreground = Theme.Brush(why == null ? Theme.Good : Theme.Bad);
        micTest.Text = why ?? $"Working: {AudioRecorder.CurrentName} hears you (peak {AudioRecorder.Peak(samples) * 100:0}%).";
        testing = false;
    }

    // Tabs

    UIElement General() => Page(
        Section("Status", speechState, cleanupState, timing,
            Note($"Capsay runs in the system tray. Hold {Hotkeys.Name} anywhere to dictate.")),
        Section("Keys",
            Field("Hold to talk", Combo(Enum.GetValues<TalkKey>().Select(v => (Hotkeys.Title(v), (object)v)), s.TalkKey, v => s.TalkKey = (TalkKey)v)),
            Field("Tap twice for hands-free", Combo(Enum.GetValues<TapKey>().Select(v => (v.ToString(), (object)v)), s.TapKey, v => s.TapKey = (TapKey)v)),
            Note("With Shift, the talk key opens Ask AI; with Ctrl + Shift, it starts hands-free. Tapping twice works while Ask AI is open. Reopen Settings to update the other hints.")),
        Section("Microphone",
            Field("Microphone", MicrophonePicker()),
            Row(Theme.Button("Test", TestMicrophone), micTest),
            Note("Windows has to let desktop apps use the microphone. If the test shows silence, turn on \"Let desktop apps access your microphone\"."),
            Row(Theme.Button("Open Microphone Privacy Settings", () => Open("ms-settings:privacy-microphone")),
                Theme.Button("Sound Settings", () => Open("ms-settings:sound")))),
        Section("Startup",
            Check("Launch Capsay when I sign in", s.LaunchAtLogin, v => { s.LaunchAtLogin = v; Startup.Apply(v); })),
        Section("Files",
            Note($"Models: {Paths.Models}\nSettings and memory: {Paths.Roaming}"),
            Row(Theme.Button("Open Models Folder", () => Open(Paths.Models)), Theme.Button("Open Log", () => Open(Path.Combine(Paths.Local, "capsay.log"))))));

    UIElement Dictation()
    {
        var styling = Combo(Enum.GetValues<S1Styling>().Select(v => (S1Stylings.Title(v), (object)v)), s.S1Styling, v => s.S1Styling = (S1Styling)v);
        var stylingRow = Field("Writing style", styling);
        var ollamaRow = Field("Ollama model", ollamaModel);
        void Visible()
        {
            stylingRow.Visibility = s.CleanupModel == CleanupModel.S1Mini ? Visibility.Visible : Visibility.Collapsed;
            ollamaRow.Visibility = s.CleanupModel == CleanupModel.Ollama ? Visibility.Visible : Visibility.Collapsed;
        }
        var cleanup = Combo(Enum.GetValues<CleanupModel>().Select(v => (CleanupModels.Title(v), (object)v)), s.CleanupModel, v => { s.CleanupModel = (CleanupModel)v; Visible(); });
        Visible();
        ollamaModel.SelectionChanged += (_, _) => { if (ollamaModel.SelectedItem is ComboBoxItem { Tag: string name } && name.Length > 0) s.OllamaModel = name; };
        var vocabulary = new TextBox { Text = s.Vocabulary, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 90, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        vocabulary.LostFocus += (_, _) => s.Vocabulary = vocabulary.Text;
        var snippets = new TextBox { Text = s.Snippets, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 90 };
        snippets.LostFocus += (_, _) => s.Snippets = snippets.Text;
        return Page(
            Section("Models",
                Field("Speech to text", Combo(Enum.GetValues<SttModel>().Select(v => (SttModels.Title(v), (object)v)), s.SttModel, v => s.SttModel = (SttModel)v)),
                Field("Cleanup", cleanup), stylingRow, ollamaRow,
                Check("Skip cleanup (fastest: pastes the raw transcript)", s.BypassCleanup, v => s.BypassCleanup = v),
                Note("Models download once, then everything runs on this PC. Cloud-hosted Ollama models are hidden so dictation never leaves it.")),
            Section("Vocabulary", vocabulary,
                Note("Names, acronyms and terms, separated by commas. Example: MLX, SwiftUI, CSE. " + SttModels.VocabularyNote(s.SttModel))),
            Section("Voice snippets", snippets,
                Note("One per line, as name = text. Example: my email = you@example.com. While dictating, say just the name to type the text. Say \"scratch that\" to remove what was just pasted.")));
    }

    UIElement AskAi()
    {
        var server = new TextBox { Text = s.ServerAddress };
        var serverModel = new TextBox { Text = s.ServerModel };
        var warning = Note("");
        var shareScreen = Check("Allow sending screen text & screenshots to remote endpoint", s.ServerShareScreen, v => s.ServerShareScreen = v);
        var shareMemory = Check("Allow sending saved memories to remote endpoint", s.ServerShareMemory, v => s.ServerShareMemory = v);
        var testStatus = Note("");
        ServerKey.Migrate();
        var key = new PasswordBox();
        void Warn()
        {
            var url = LocalServer.Url(s.ServerAddress);
            var remote = url != null && !LocalServer.IsLocal(url);
            warning.Text = s.ServerAddress.Trim().Length == 0 ? "" : url == null ? "That address can't be used (online servers need https). Capsay is using Ollama." : remote ? LocalServer.Warning : "";
            shareScreen.Visibility = remote ? Visibility.Visible : Visibility.Collapsed;
            shareMemory.Visibility = remote ? Visibility.Visible : Visibility.Collapsed;
            key.Password = url == null ? "" : ServerKey.Get(LocalServer.Account(url));
            testStatus.Text = "";
        }
        key.LostFocus += (_, _) =>
        {
            if (LocalServer.Url(s.ServerAddress) is not { } url || key.Password == ServerKey.Get(LocalServer.Account(url))) return;
            ServerKey.Set(key.Password, LocalServer.Account(url));
        };
        server.LostFocus += (_, _) => { s.ServerAddress = server.Text ?? ""; Warn(); };
        serverModel.LostFocus += (_, _) => s.ServerModel = serverModel.Text ?? "";
        Warn();
        askModel.SelectionChanged += (_, _) => { if (askModel.SelectedItem is ComboBoxItem { Tag: string name }) s.AskModel = name; };
        voice.SelectionChanged += (_, _) => { if (voice.SelectedItem is ComboBoxItem { Tag: string id }) s.VoiceId = id; };
        FillVoices();
        var address = new TextBox { Text = s.AddressAs };
        address.LostFocus += (_, _) => s.AddressAs = address.Text;
        var addressRow = Field("Address me as", address);
        addressRow.Visibility = s.Butler ? Visibility.Visible : Visibility.Collapsed;
        var tierNote = Note(s.ModelTier.About());
        var ollamaRow = Row(Theme.Button("Install Ollama", () => OllamaInstaller.Start()));
        var ollamaNote = Note("");
        void ShowOllama()
        {
            ollamaRow.Visibility = OllamaClient.Executable == null && !OllamaInstaller.Busy ? Visibility.Visible : Visibility.Collapsed;
            ollamaNote.Visibility = OllamaInstaller.Status.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            ollamaNote.Text = OllamaInstaller.Status;
        }
        void GotOllama() { ShowOllama(); _ = LoadModels(); }
        OllamaInstaller.Changed += ShowOllama;
        OllamaInstaller.Installed += GotOllama;
        Closed += (_, _) => { OllamaInstaller.Changed -= ShowOllama; OllamaInstaller.Installed -= GotOllama; };
        ShowOllama();
        return Page(
            Section("Model",
                Field("Model", Combo(Enum.GetValues<ModelTier>().Select(t => (t.Title(), (object)t)), s.ModelTier, v => { s.ModelTier = (ModelTier)v; tierNote.Text = s.ModelTier.About(); _ = LoadModels(); })),
                tierNote,
                Field("Ask AI model", askModel),
                ollamaRow, ollamaNote,
                Note("Ask AI uses Ollama on this PC unless you set another AI server below. \"Automatic\" uses the choice above: one model answers questions, does PC Control and can see the screen. Another model or AI server is used instead.")),
            Section("Other AI server (optional)",
                Field("Address (e.g. localhost:1234)", server), warning,
                Field("API key (only if the server needs one)", key),
                Field("Model (needed online, or if the server has several)", serverModel),
                Check("This model can read pictures", s.ServerSees, v => s.ServerSees = v),
                shareScreen, shareMemory,
                Row(Theme.Button("Test Connection", async () =>
                {
                    testStatus.Text = "Testing...";
                    var (passed, message) = await LocalServer.Test();
                    testStatus.Text = (passed ? "Passed: " : "Failed: ") + message;
                })), testStatus,
                Note("For LM Studio, llama.cpp and other OpenAI-compatible servers, including online services. Leave the address empty to use Ollama. Load the model with at least 8,000 tokens of context. The model choices are then ignored.")),
            Section("Voice",
                Check("Speak AI replies by default", s.SpeakRepliesByDefault, v => s.SpeakRepliesByDefault = v),
                Check("Butler style: prefers a British man's voice and answers calmly, with dry wit", s.Butler, v => { s.Butler = v; addressRow.Visibility = v ? Visibility.Visible : Visibility.Collapsed; FillVoices(); }),
                addressRow,
                Field("Voice", voice),
                Field("Speed", Slider(0.5, 1.8, s.VoiceSpeed, v => s.VoiceSpeed = v)),
                Field("Pitch", Slider(0.75, 1.25, s.VoicePitch, v => s.VoicePitch = v)),
                Row(Theme.Button("Preview", () => preview.Play(s.VoiceId, s.VoiceSpeed, s.VoicePitch, s.Butler)),
                    Theme.Button("Get More Voices...", () => Open("ms-settings:speech")))),
            Section("Panel",
                Field("Background", Slider(0, 1, s.PanelBacking, v => s.PanelBacking = v)),
                Note($"Shift + {Hotkeys.Name} opens or closes the panel. Ctrl + Shift + {Hotkeys.Name} starts hands-free. Esc closes it.")));
    }

    UIElement PcControl()
    {
        actionModel.SelectionChanged += (_, _) => { if (actionModel.SelectedItem is ComboBoxItem { Tag: string name }) s.ActionModel = name; };
        return Page(
            Section("PC Control",
                Check("PC Control: Capsay works out whether you are asking or giving a command. Off means it only answers.", s.PcControl, v => s.PcControl = v),
                Field("Action model", actionModel),
                Note(VoiceShortcuts.ModelAdvice()),
                Note("Automatic uses Speed or Performance, whichever is picked on the Ask AI tab. Pick any model you have in Ollama (\"ollama pull <name>\" adds one); Ask AI follows it unless given its own. A .gguf file can be set on the Models tab."),
                Note("Closing apps, sending, deleting, buying, and anything typed in a terminal ask first. Password fields are never typed into. Capsay can't delete files, run commands or send texts.")),
            Section("Screen tasks",
                Note("Ask for a job that takes many steps (\"go to Amazon and add AA batteries to my cart\", \"fill in this form\", \"take over\") and Capsay works the screen step by step. It reads each window's buttons and text, and looks at a picture only when it needs to."),
                Field("Pointer speed", Combo(Enum.GetValues<PointerSpeed>().Select(v => (v.ToString(), (object)v)), s.PointerSpeed, v => s.PointerSpeed = (PointerSpeed)v)),
                Note($"While a task runs: click, scroll or type to pause it, hold {Hotkeys.Name} to steer it (\"actually make it AAA\"), press Esc twice to stop. It never buys, sends or deletes without asking, and stops for \"I am human\" checks.")));
    }

    UIElement Assistant()
    {
        var name = new TextBox { Text = s.AssistantName };
        name.LostFocus += (_, _) => { if (name.Text.Trim().Length > 0) s.AssistantName = name.Text.Trim(); };
        return Page(
            Section("Wake word",
                Check("Listen for the name, with or without \"Hey\". Say it before each request. Keeps the microphone open; speech is checked on this PC and dropped unless it starts with the name.", s.WakeWord, v => s.WakeWord = v),
                Field("Name", name),
                Check("Interrupt by voice: in hands-free, say \"stop\", \"wait\" or the name while it talks. With headphones, anything you say works.", s.Interrupting, v => s.Interrupting = v),
                Check("Talk during tasks (beta): hands-free keeps listening while a task runs. A change is made right away; another job waits its turn. The volume drops while you speak. It can mistake what it hears, so it's off until you turn it on. Capsay's own models only.", s.TalkDuringTasks, v => s.TalkDuringTasks = v)),
            Section($"Memory",
                Note("Say \"remember that ...\", \"what do you remember?\" or \"forget ...\". Kept in a text file you can edit."),
                Row(Theme.Button("Edit Memory File", () =>
                {
                    if (!File.Exists(MemoryStore.File)) File.WriteAllText(MemoryStore.File, "");
                    Open(MemoryStore.File);
                }))),
            Section("Timers and reminders",
                Note("Timers, alarms and reminders ring while Capsay is running. Calendar, unread mail and calling contacts use classic Outlook if it is installed.")));
    }

    UIElement Routines()
    {
        FillRoutines();
        return Page(Section("Routines",
            Note("One command per line, worded as you would say it. Say the name to run it, or say \"When I say study mode, open Notepad and play music\"."),
            routinesPanel,
            Row(Theme.Button("Add Routine", () =>
            {
                s.Routines.Add(new Routine { Name = "Study mode", Steps = ["open Notepad", "put this on the left"] });
                s.Save();
                FillRoutines();
            }))));
    }

    /// Where each model comes from. Every box is optional: empty uses Capsay's own download.
    UIElement ModelPaths() => Page(
        Section("Speech recognition",
            PathField("Model folder", s.SpeechModelPath, v => s.SpeechModelPath = v, folder: true),
            Note("A folder with a sherpa-onnx Parakeet or Whisper model: encoder, decoder and tokens files (and a joiner for Parakeet). Used instead of the speech model picked on the Dictation tab.")),
        Section("Dictation cleanup",
            PathField("Model file", s.CleanupModelPath, v => s.CleanupModelPath = v, filter: "GGUF models|*.gguf"),
            Note("A .gguf file used instead of the S1-mini or Qwen download. It gets the prompt of whichever cleanup model is picked on the Dictation tab.")),
        Section("AI and screen vision",
            PathField("AI model", s.AiModelPath, v => s.AiModelPath = v, filter: "GGUF models|*.gguf"),
            PathField("Vision file", s.VisionModelPath, v => s.VisionModelPath = v, filter: "GGUF models|*.gguf"),
            Note("Used for Ask AI, PC Control and screen reading. Pick a .gguf file, or type the name of a model already in Ollama (for example qwen3-vl:8b-instruct). A file is copied into Ollama as \"capsay-custom\" the first time; Ollama must be installed."),
            Note("Vision file: the mmproj .gguf that comes with a vision model such as Qwen3-VL, so it can see the screen. Leave it empty for an Ollama name or a text-only model.")),
        Section("Downloads",
            PathField("Models folder", s.ModelsFolder, v => s.ModelsFolder = v, folder: true),
            Note($"Where Capsay saves the models it downloads. Empty means {Paths.DefaultModels}. Models Ollama downloads stay where Ollama keeps them.")));

    /// A text box for a path with a Browse button. Saves when the box loses focus or a file is picked.
    FrameworkElement PathField(string label, string value, Action<string> changed, bool folder = false, string filter = "All files|*.*")
    {
        var box = new TextBox { Text = value, VerticalContentAlignment = VerticalAlignment.Center };
        box.LostFocus += (_, _) => changed(CustomModels.Clean(box.Text));
        var browse = Theme.Button("Browse...", () =>
        {
            var start = CustomModels.Clean(box.Text);
            string? picked = null;
            if (folder)
            {
                var dialog = new Microsoft.Win32.OpenFolderDialog { Title = label };
                if (Directory.Exists(start)) dialog.InitialDirectory = start;
                if (dialog.ShowDialog(this) == true) picked = dialog.FolderName;
            }
            else
            {
                var dialog = new Microsoft.Win32.OpenFileDialog { Title = label, Filter = filter + "|All files|*.*" };
                if (File.Exists(start)) dialog.InitialDirectory = Path.GetDirectoryName(start);
                if (dialog.ShowDialog(this) == true) picked = dialog.FileName;
            }
            if (picked == null) return;
            box.Text = picked;
            changed(picked);
        });
        var clear = Theme.Button("Clear", () => { box.Text = ""; changed(""); });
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
            name.LostFocus += (_, _) => { routine.Name = name.Text.Trim(); s.Save(); };
            var steps = new TextBox { Text = string.Join("\n", routine.Steps), AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 80, Margin = new Thickness(0, 6, 0, 0) };
            steps.LostFocus += (_, _) => { routine.Steps = steps.Text.Split('\n').Select(l => l.Trim()).Where(l => l.Length > 0).ToList(); s.Save(); };
            var top = new DockPanel();
            var delete = Theme.Button("Delete", () => { s.Routines.Remove(routine); s.Save(); FillRoutines(); });
            DockPanel.SetDock(delete, Dock.Right);
            top.Children.Add(delete);
            top.Children.Add(name);
            routinesPanel.Children.Add(new Border
            {
                Padding = new Thickness(12), Margin = new Thickness(0, 0, 0, 10), CornerRadius = new CornerRadius(10), Background = Theme.Brush(Theme.Raised),
                Child = new StackPanel { Children = { top, steps } },
            });
        }
    }

    void FillVoices()
    {
        voice.Items.Clear();
        voice.Items.Add(new ComboBoxItem { Content = "Automatic (best installed)", Tag = "" });
        foreach (var v in Voices.Installed(s.Butler)) voice.Items.Add(new ComboBoxItem { Content = v.Title, Tag = v.Id });
        voice.SelectedItem = voice.Items.Cast<ComboBoxItem>().FirstOrDefault(i => (string)i.Tag == s.VoiceId) ?? voice.Items[0];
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
        box.Items.Clear();
        box.Items.Add(new ComboBoxItem { Content = automatic, Tag = "" });
        foreach (var m in list) box.Items.Add(new ComboBoxItem { Content = $"{m.Name} ({m.SizeLabel})", Tag = m.Name });
        if (chosen.Length > 0 && !list.Any(m => m.Name == chosen)) box.Items.Add(new ComboBoxItem { Content = $"{chosen} (not installed)", Tag = chosen });
        box.SelectedItem = box.Items.Cast<ComboBoxItem>().FirstOrDefault(i => (string)i.Tag == chosen) ?? box.Items[0];
    }

    // Building blocks

    static TabItem Tab(string title, UIElement content) => new() { Header = title, Content = content };

    static UIElement Page(params UIElement[] sections)
    {
        var stack = new StackPanel { Margin = new Thickness(4, 12, 12, 12) };
        foreach (var section in sections) stack.Children.Add(section);
        return new ScrollViewer { Content = stack, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    static UIElement Section(string title, params UIElement[] children)
    {
        var stack = new StackPanel();
        var header = Theme.Label(title, 15, weight: FontWeights.SemiBold);
        header.Margin = new Thickness(0, 0, 0, 10);
        stack.Children.Add(header);
        foreach (var c in children)
        {
            if (c is FrameworkElement f && f.Margin == default) f.Margin = new Thickness(0, 0, 0, 10);
            stack.Children.Add(c);
        }
        return new Border
        {
            Background = Theme.Brush(Theme.Raised, 0.6), CornerRadius = new CornerRadius(12), Padding = new Thickness(16, 14, 16, 6),
            Margin = new Thickness(0, 0, 0, 14), BorderBrush = Theme.Brush(Theme.Line), BorderThickness = new Thickness(1), Child = stack,
        };
    }

    static TextBlock Note(string text) => Theme.Label(text, 12, Theme.Muted);

    static FrameworkElement Field(string label, FrameworkElement control)
    {
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(140) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var text = Theme.Label(label, 13);
        text.VerticalAlignment = VerticalAlignment.Center;
        grid.Children.Add(text);
        Grid.SetColumn(control, 1);
        grid.Children.Add(control);
        return grid;
    }

    static StackPanel Row(params UIElement[] items)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (var i in items) { if (i is FrameworkElement f) f.Margin = new Thickness(0, 0, 8, 0); row.Children.Add(i); }
        return row;
    }

    static CheckBox Check(string text, bool value, Action<bool> changed)
    {
        var box = new CheckBox { Content = Theme.Label(text, 13), IsChecked = value, Foreground = Theme.Brush(Theme.Ink) };
        box.Checked += (_, _) => changed(true);
        box.Unchecked += (_, _) => changed(false);
        return box;
    }

    static ComboBox Combo(IEnumerable<(string title, object value)> options, object current, Action<object> changed)
    {
        var box = new ComboBox();
        foreach (var (title, value) in options) box.Items.Add(new ComboBoxItem { Content = title, Tag = value });
        box.SelectedItem = box.Items.Cast<ComboBoxItem>().FirstOrDefault(i => i.Tag.Equals(current));
        box.SelectionChanged += (_, _) => { if (box.SelectedItem is ComboBoxItem item) changed(item.Tag); };
        return box;
    }

    static Slider Slider(double min, double max, double value, Action<double> changed)
    {
        var slider = new Slider { Minimum = min, Maximum = max, Value = value, VerticalAlignment = VerticalAlignment.Center };
        slider.ValueChanged += (_, e) => changed(Math.Round(e.NewValue, 2));
        return slider;
    }

    static void Open(string target)
    {
        try { Process.Start(new ProcessStartInfo(target) { UseShellExecute = true }); } catch { }
    }

    /// A dark look for the standard controls.
    static ResourceDictionary Styles()
    {
        var r = new ResourceDictionary();
        var text = new Style(typeof(TextBox));
        text.Setters.Add(new Setter(BackgroundProperty, Theme.Brush(Theme.Raised)));
        text.Setters.Add(new Setter(ForegroundProperty, Theme.Brush(Theme.Ink)));
        text.Setters.Add(new Setter(BorderBrushProperty, Theme.Brush(Theme.Line)));
        text.Setters.Add(new Setter(PaddingProperty, new Thickness(6, 4, 6, 4)));
        text.Setters.Add(new Setter(TextBox.CaretBrushProperty, Theme.Brush(Theme.Accent)));
        r.Add(typeof(TextBox), text);
        var tab = new Style(typeof(TabItem));
        tab.Setters.Add(new Setter(FontSizeProperty, 13.0));
        tab.Setters.Add(new Setter(PaddingProperty, new Thickness(12, 6, 12, 6)));
        r.Add(typeof(TabItem), tab);
        var check = new Style(typeof(CheckBox));
        check.Setters.Add(new Setter(MarginProperty, new Thickness(0, 0, 0, 10)));
        r.Add(typeof(CheckBox), check);
        return r;
    }
}

/// Starts Capsay when the user signs in, through the per-user Run key.
static class Startup
{
    const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run";

    public static void Apply(bool on)
    {
        try
        {
            using var key = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(Key, true);
            if (on) key.SetValue("Capsay", $"\"{Environment.ProcessPath}\"");
            else key.DeleteValue("Capsay", false);
        }
        catch (Exception e) { Log.Error("startup: " + e.Message); }
    }
}
