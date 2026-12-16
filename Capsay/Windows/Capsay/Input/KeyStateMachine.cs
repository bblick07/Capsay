namespace Capsay;

/// Decides what each Caps Lock and Esc event means.
///
/// A press is classified once, on key-down, and keeps that meaning until its
/// key-up. Adding or letting go of Shift in the middle therefore never turns a
/// toggle into a dictation or the other way round.
sealed class KeyStateMachine
{
    public enum Key { Trigger, Escape }
    public enum Action { Press, Release, ToggleConversation, ToggleHandsFree, Escape }
    public readonly record struct Outcome(Action? Action, bool Consume);

    enum Hold { None, Talk, Chord }
    Hold hold = Hold.None;
    bool escapeHeld; // swallowed its key-down, so swallow its key-up

    public Outcome Handle(Key key, bool down, bool isRepeat, bool shift, bool control, bool otherModifiers, bool conversationOpen)
    {
        switch (key, down)
        {
            case (Key.Trigger, true):
                if (isRepeat || hold != Hold.None) return new(null, true);
                hold = shift ? Hold.Chord : Hold.Talk;
                return new(shift ? (control ? Action.ToggleHandsFree : Action.ToggleConversation) : Action.Press, true);

            case (Key.Trigger, false):
                var ended = hold;
                hold = Hold.None;
                return new(ended == Hold.Talk ? Action.Release : null, true);

            case (Key.Escape, true):
                if (escapeHeld) return new(null, true); // repeat after closing
                if (!conversationOpen || isRepeat || shift || otherModifiers) return new(null, false);
                escapeHeld = true;
                return new(Action.Escape, true);

            default: // escape up
                var consumed = escapeHeld;
                escapeHeld = false;
                return new(null, consumed);
        }
    }

    /// For sleep, user switch or shutdown, where the key-up will never arrive.
    public Action? Reset()
    {
        var was = hold;
        hold = Hold.None;
        escapeHeld = false;
        return was == Hold.Talk ? Action.Release : null;
    }
}

/// Recognizes Ctrl tapped twice on its own. Any other key, modifier or click in between
/// means it was part of a shortcut.
sealed class DoubleTap
{
    const double LongestPress = 0.28, LongestGap = 0.35;
    double? downAt, firstTapEnded;

    /// `alone` is true when Ctrl is the only modifier now held. `clickedAt` is the last mouse click.
    public bool Control(bool down, bool alone, double now, double clickedAt)
    {
        if (down)
        {
            if (!alone) { Reset(); return false; }
            if (firstTapEnded is double end && (now - end > LongestGap || clickedAt >= end)) firstTapEnded = null;
            downAt = now;
            return false;
        }
        if (downAt is not double start || now - start > LongestPress || clickedAt >= start) { Reset(); return false; }
        downAt = null;
        if (firstTapEnded != null) { firstTapEnded = null; return true; }
        firstTapEnded = now;
        return false;
    }

    /// Another key or modifier was used.
    public void Reset() { downAt = null; firstTapEnded = null; }
}
