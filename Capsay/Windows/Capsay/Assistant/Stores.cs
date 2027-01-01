using System.Media;
using System.Windows.Threading;

namespace Capsay;

/// Facts the user asked Capsay to remember, in a plain file they can edit. Nothing is saved
/// unless they say "remember".
static class MemoryStore
{
    public static readonly string File = Path.Combine(Paths.Roaming, "memory.txt");
    const int MaxFacts = 60;

    public static List<string> Facts()
    {
        try
        {
            if (!System.IO.File.Exists(File)) return [];
            return System.IO.File.ReadAllLines(File).Select(l => l.Trim(' ', '-', '•', '\t')).Where(l => l.Length > 0).ToList();
        }
        catch { return []; }
    }

    public static void Add(string fact)
    {
        var clean = Text.Collapse(fact);
        var all = Facts().Where(f => Text.Normalize(f) != Text.Normalize(clean)).ToList();
        all.Add(Text.Capital(clean));
        Write(all.TakeLast(MaxFacts));
    }

    /// Removes the one fact that best matches; null when none clearly does.
    public static string? Remove(string words)
    {
        var want = Text.Normalize(words).Split(' ', StringSplitOptions.RemoveEmptyEntries).ToHashSet();
        want.ExceptWith(["my", "the", "a", "is", "that", "i", "am", "of"]);
        if (want.Count == 0) return null;
        var all = Facts();
        var scored = all.Select(f => (f, n: want.Intersect(Text.Normalize(f).Split(' ')).Count())).OrderByDescending(x => x.n).ToList();
        if (scored.Count == 0 || (double)scored[0].n / want.Count < 0.6 || (scored.Count > 1 && scored[1].n >= scored[0].n)) return null;
        var best = scored[0].f;
        Write(all.Where(f => f != best));
        return best;
    }

    /// For a model's prompt: newest first, within a small budget.
    public static string? Prompt(int limit = 600)
    {
        var output = new List<string>();
        int used = 0;
        foreach (var fact in Enumerable.Reverse(Facts()))
        {
            if (used + fact.Length >= limit) continue;
            output.Insert(0, fact);
            used += fact.Length + 3;
        }
        return output.Count == 0 ? null : string.Join("; ", output);
    }

    static void Write(IEnumerable<string> facts) => System.IO.File.WriteAllText(File, string.Join(Environment.NewLine, facts));
}

static class RoutineStore
{
    static Settings S => Settings.Shared;

    public static Routine? Named(string name) => S.Routines.FirstOrDefault(r => Text.Key(r.Name) == Text.Key(name));

    public static void Put(string name, List<string> steps)
    {
        if (Named(name) is { } existing) existing.Steps = steps;
        else S.Routines.Add(new Routine { Name = name, Steps = steps });
        S.Save();
    }
}

/// Timers, alarms and reminders. They ring while Capsay is running; one missed while it was
/// closed is shown the next time it opens.
sealed class TimerCenter
{
    public static readonly TimerCenter Shared = new();
    /// Told when one goes off, with what to say.
    public Action<string> OnFire = _ => { };
    readonly Dictionary<string, DispatcherTimer> pending = [];
    static Settings S => Settings.Shared;

    public void Start()
    {
        var missed = S.Timers.Where(t => t.End <= DateTime.Now).ToList();
        S.Timers.RemoveAll(t => t.End <= DateTime.Now);
        S.Timers.AddRange(missed.Select(Again).OfType<TimerEntry>());
        S.Save();
        foreach (var entry in S.Timers) Watch(entry);
        foreach (var m in missed.Where(m => m.Alarm || m.Reminder))
            OnFire($"Missed while Capsay was closed: {Announcement(m)} ({Format.Time(m.End)})");
    }

    /// The next time a repeating reminder is due. It keeps its id, so removing it still finds it.
    static TimerEntry? Again(TimerEntry e) => e.Every is not { } every ? null :
        new TimerEntry { Id = e.Id, Label = e.Label, End = When.Following(e.End, every, DateTime.Now), Reminder = e.Reminder, Alarm = e.Alarm, Every = every };

    public void Add(string label, DateTime end, bool alarm, bool reminder = false, string? every = null)
    {
        var entry = new TimerEntry { Label = label, End = end, Alarm = alarm, Reminder = reminder, Every = every };
        S.Timers.Add(entry);
        S.Save();
        Watch(entry);
        Made.Last = new(reminder ? Made.Kind.Reminder : alarm ? Made.Kind.Alarm : Made.Kind.Timer, () =>
        {
            if (pending.Remove(entry.Id, out var timer)) timer.Stop();
            S.Timers.RemoveAll(t => t.Id == entry.Id);
            S.Save();
        });
    }

    public int CancelAll(bool includeReminders = false)
    {
        var live = Active().Where(t => includeReminders || !t.Reminder).ToList();
        foreach (var t in live)
        {
            if (pending.Remove(t.Id, out var timer)) timer.Stop();
            S.Timers.Remove(t);
        }
        S.Save();
        return live.Count;
    }

    public List<TimerEntry> Active() => S.Timers.Where(t => t.End > DateTime.Now).OrderBy(t => t.End).ToList();

    public static string Announcement(TimerEntry e) =>
        e.Reminder ? $"Reminder: {e.Label}" :
        e.Alarm ? (e.Label.Length == 0 ? "Alarm" : e.Label) : (e.Label.Length == 0 ? "Your timer is done" : $"Your {e.Label} timer is done");

    void Watch(TimerEntry entry)
    {
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        timer.Tick += (_, _) =>
        {
            if (DateTime.Now < entry.End) return;
            timer.Stop();
            pending.Remove(entry.Id);
            S.Timers.RemoveAll(t => t.Id == entry.Id);
            if (Again(entry) is { } next) { S.Timers.Add(next); Watch(next); }
            S.Save();
            try
            {
                var sound = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "Media", entry.Alarm ? "Alarm01.wav" : "Alarm02.wav");
                if (System.IO.File.Exists(sound)) new SoundPlayer(sound).Play(); else SystemSounds.Exclamation.Play();
            }
            catch { }
            OnFire(Announcement(entry));
        };
        timer.Start();
        pending[entry.Id] = timer;
    }
}

/// How replies sound. Style only: it never reaches the instructions that decide actions.
static class Manner
{
    public static string? Prompt(bool butler) => butler
        ? "Manner: speak like a composed British butler, calm, precise and courteous, with a touch of dry wit. No emoji, no gushing, no stage directions. "
          + "Always give the actual answer first, correct and complete, in one or two short sentences. The manner must never change the facts."
        : null;

    /// What is said aloud after something was done. The politeness is added here, in code:
    /// asking a small model to add it made it garble answers.
    public static string Done(string text, bool butler, string addressAs, int turn)
    {
        if (!butler) return text;
        var name = new string(addressAs.Trim().Take(24).Where(c => char.IsLetter(c) || c is ' ' or '.' or '\'').ToArray());
        string[] lines = ["Very good", "Done", "As you wish", "Right away"];
        return lines[Math.Abs(turn) % lines.Length] + (name.Length == 0 ? "" : ", " + name) + ". " + text;
    }
}

/// Finds which saved playlist was meant, allowing for a misheard name ("card" for "car").
static class PlaylistMatch
{
    public static string Key(string name) => string.Join(' ', Text.Normalize(name).Split(' ', StringSplitOptions.RemoveEmptyEntries)
        .Select(w => w.Length > 4 && w.EndsWith('s') ? w[..^1] : w).Where(w => w is not ("my" or "the" or "playlist" or "album" or "mix")));

    /// Exact first; otherwise one saved name that sounds alike, with nothing else close.
    public static string? Find(string spoken, IEnumerable<string> saved)
    {
        var want = Key(spoken);
        var names = saved.ToList();
        if (names.Contains(want)) return want;
        var target = HardWords.Sounds(HardWords.Letters(want));
        if (target.Length < 2) return null;
        var scored = names.Select(n =>
        {
            var s = HardWords.Sounds(HardWords.Letters(n));
            var len = (double)Math.Max(Math.Max(s.Length, target.Length), 1);
            return (n, d: (HardWords.Distance(target, s, len) ?? len) / len);
        }).OrderBy(x => x.d).ToList();
        if (scored.Count == 0 || scored[0].d > 0.26 || (scored.Count > 1 && scored[1].d - scored[0].d < 0.06)) return null;
        return scored[0].n;
    }
}

/// Finds "Hey Jarvis" at the start of what was heard and returns what follows.
static class WakePhrase
{
    static readonly HashSet<string> Calls = ["hey", "hi", "hello", "ok", "okay", "yo", "hay", "a"];

    /// Null when it was not called; "" when only the name was said.
    public static string? Match(string heard, string name)
    {
        var wanted = HardWords.Sounds(HardWords.Letters(name));
        if (wanted.Length == 0) return null;
        var words = heard.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        static string Clean(string s) => new(s.ToLowerInvariant().Where(char.IsLetter).ToArray());
        for (int i = 0; i < Math.Min(3, words.Length); i++)
        {
            if (!Alike(HardWords.Sounds(HardWords.Letters(words[i])), wanted)) continue;
            var before = words.Take(i).Select(Clean).ToList();
            // The name opens the sentence on its own, or comes after "hey".
            var called = (before.Count == 1 && Calls.Contains(before[0])) || (before.Count == 2 && before.All(Calls.Contains));
            if (!called && i != 0) continue;
            return string.Join(' ', words.Skip(i + 1)).Trim(' ', ',', '.', '!', '?', '-');
        }
        return null;
    }

    static bool Alike(byte[] a, byte[] b)
    {
        var n = (double)Math.Max(Math.Max(a.Length, b.Length), 1);
        return (HardWords.Distance(a, b, n) ?? n) / n <= 0.2;
    }
}
