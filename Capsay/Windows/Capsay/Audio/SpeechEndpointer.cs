namespace Capsay;

/// Notices when someone starts and stops talking, from loudness alone.
/// The threshold follows the room's background noise.
sealed class SpeechEndpointer
{
    public enum State { Waiting, Speaking, Ended }

    /// Pause that ends a turn. Shorter cuts people off mid-thought.
    public const double EndSilence = 1.1;
    /// Enough after a one-word answer.
    public const double EndSilenceForAnswer = 0.7;
    const double StartVoice = 0.15, MinimumVoice = 0.25, Longest = 90.0;

    public double Floor { get; private set; } = 0.003;
    readonly bool knowsRoom;
    readonly double pause;
    double elapsed, voice, silence, total, loudness;
    public State Current { get; private set; } = State.Waiting;

    /// `floor` is the background level from the last turn: without it, the first moments go to
    /// learning the room, and someone who answers at once is taken for noise.
    public SpeechEndpointer(double? floor = null, bool answering = false)
    {
        knowsRoom = floor != null;
        pause = answering ? EndSilenceForAnswer : EndSilence;
        if (floor is double f) Floor = f;
    }

    public State Update(double rms, double dt)
    {
        elapsed += dt;
        switch (Current)
        {
            case State.Ended: break;
            case State.Waiting:
                // Fall quickly to a quieter room, rise slowly so speech is not learned as noise.
                Floor += (rms - Floor) * (rms < Floor ? 0.4 : !knowsRoom && elapsed < 0.3 ? 0.15 : 0.02);
                Floor = Math.Min(Math.Max(Floor, 0.0005), 0.02);
                if ((knowsRoom || elapsed > 0.2) && rms > Math.Max(0.006, Floor * 3)) voice += dt; else voice = Math.Max(0, voice - dt * 0.7);
                if (voice >= StartVoice) { Current = State.Speaking; silence = 0; total = 0; loudness = rms; }
                break;
            case State.Speaking:
                total += dt;
                loudness = Math.Max(rms, loudness * 0.995);
                // Quiet relative to the room or to this speaker's own voice both count as silence.
                if (rms > Math.Max(Math.Max(0.004, Floor * 2), loudness * 0.04)) { voice += dt; silence = 0; } else silence += dt;
                if (silence >= pause || total >= Longest)
                {
                    if (voice >= MinimumVoice) Current = State.Ended; else { Current = State.Waiting; voice = 0; } // a click or cough
                }
                break;
        }
        return Current;
    }
}
