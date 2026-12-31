namespace Capsay;

/// Decides what each Caps Lock and Esc event means.
///
/// Shift and Caps Lock make a chord in either order, up to half a second apart. After that a
/// press keeps its meaning until its key-up: Shift added late never turns a dictation into a toggle.
sealed class KeyStateMachine
{
    public enum Key { Trigger, Escape }
    public enum Action { Press, Release, Cancel, ToggleConversation, ToggleHandsFree, DoubleTap, Escape }
    public readonly record struct Outcome(Action? Action, bool Consume);

    enum Hold { None, Talk, Chord }
    Hold hold = Hold.None;
    bool escapeHeld; // swallowed its key-down, so swallow its key-up

    const double ChordWindow = 0.5;
    double? shiftAt; // Shift pressed, and nothing typed since
    double? talkAt, talkUpAt; // the last dictation press

    /// A quick tap, and a second one straight after it.
    const double LongestTap = 0.25, LongestGap = 0.35;
    double? tapEndedAt;

    /// Another key was typed: that Shift was for it, and a tap before it stands alone.
    public void Typed() => shiftAt = tapEndedAt = null;

    /// Shift went down by itself. Just after a dictation press (or a quick tap), that was a chord.
    public Action[] ShiftDown(bool control, double now)
    {
        var quick = talkAt is double down && now - down <= ChordWindow && (talkUpAt is double up ? up - down < 0.3 : hold == Hold.Talk);
        if (!quick) { shiftAt = now; return []; }
        talkAt = null;
        if (hold == Hold.Talk) hold = Hold.Chord;
        return [Action.Cancel, control ? Action.ToggleHandsFree : Action.ToggleConversation];
    }

    public Outcome Handle(Key key, bool down, bool isRepeat, bool shift, bool control, bool otherModifiers, bool conversationOpen, double now = 0)
    {
        switch (key, down)
        {
            case (Key.Trigger, true):
                if (isRepeat || hold != Hold.None) return new(null, true);
                var chord = shift || (shiftAt is double at && now - at <= ChordWindow);
                shiftAt = talkUpAt = null;
                if (chord || now - (tapEndedAt ?? -1) > LongestGap) tapEndedAt = null;
                talkAt = chord ? null : now;
                hold = chord ? Hold.Chord : Hold.Talk;
                return new(chord ? (control ? Action.ToggleHandsFree : Action.ToggleConversation) : Action.Press, true);

            case (Key.Trigger, false):
                var ended = hold;
                talkUpAt = now;
                hold = Hold.None;
                if (ended != Hold.Talk) return new(null, true);
                var second = tapEndedAt != null;
                tapEndedAt = null;
                if (talkAt is double began && now - began < LongestTap)
                {
                    if (second) return new(Action.DoubleTap, true);
                    tapEndedAt = now;
                }
                return new(Action.Release, true);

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
        tapEndedAt = null;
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
