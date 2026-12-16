using System.Windows;
using System.Windows.Interop;

namespace Capsay;

/// Every window Capsay has open, made click-through while it clicks or scrolls.
static class OwnWindows
{
    const int GWL_EXSTYLE = -20;
    const long WS_EX_TRANSPARENT = 0x20, WS_EX_LAYERED = 0x80000;

    public static IDisposable PassThrough()
    {
        var changed = new List<(IntPtr Handle, long Style)>();
        Application.Current?.Dispatcher.Invoke(() =>
        {
            foreach (Window w in Application.Current.Windows)
            {
                var handle = new WindowInteropHelper(w).Handle;
                if (handle == IntPtr.Zero || !w.IsVisible) continue;
                long style = Native.GetWindowLong(handle, GWL_EXSTYLE);
                if ((style & WS_EX_TRANSPARENT) != 0) continue;
                changed.Add((handle, style));
                Native.SetWindowLong(handle, GWL_EXSTYLE, (int)(style | WS_EX_TRANSPARENT | WS_EX_LAYERED));
            }
        });
        return new Restore(changed);
    }

    sealed class Restore(List<(IntPtr Handle, long Style)> changed) : IDisposable
    {
        public void Dispose() => Application.Current?.Dispatcher.Invoke(() =>
        {
            foreach (var (handle, style) in changed) Native.SetWindowLong(handle, GWL_EXSTYLE, (int)style);
        });
    }
}
