# Capsay for Linux

A port of Capsay to Linux desktops (x86-64): hold Caps Lock, talk, release; Ask AI; hands-free; "Hey Jarvis"; PC Control and screen tasks. Same models, safety rules and prompts as Windows: everything that isn't tied to Windows is shared with `../Windows/Capsay` file for file, and the few differences are `#if LINUX` branches there.

## Build

From this folder, on a Mac or Linux with the .NET 9 SDK:

```bash
./build-linux.sh
```

This makes `../build/Capsay-Linux.tar.gz`: the `capsay` program (self-contained, no .NET install needed), llama.cpp's server in `llama/`, the accessibility helper, `install.sh`, the Read Me and licenses. Models download on first use.

## How the Windows pieces map

| Windows | Linux |
|---|---|
| Low-level keyboard hook | evdev: keyboards are read directly and grabbed, and their keys re-sent through a uinput virtual keyboard with Caps Lock held back. Works on X11 and Wayland. Needs the `input` group (install.sh). |
| SendInput (keys) | The same virtual keyboard |
| SendInput (pointer) | XTest on X11; not possible on Wayland |
| Clipboard + Ctrl+V | wl-clipboard or xclip, Ctrl+V (Ctrl+Shift+V in terminals) |
| UI Automation | AT-SPI, through `capsay-atspi.py` (PyGObject), one JSON request per line |
| GDI capture | XGetImage on X11 (hidden from Capsay's own windows by fading them for a frame); not on Wayland |
| Windows.Media.Ocr | Tesseract, if installed |
| NAudio | pw-record (PipeWire) or pacat (PulseAudio) |
| Windows.Media.SpeechSynthesis | speech-dispatcher (`spd-say`) |
| Core Audio volume | pactl or wpctl |
| Registry dark mode | gsettings `color-scheme` (GNOME), plasma-apply-colorscheme (KDE) |
| System media controls | MPRIS through playerctl, else media keys |
| Start menu app list | `.desktop` files, including Flatpak and Snap |
| WPF windows | Avalonia (drawn through XWayland on Wayland); click-through with the XShape input region |
| System tray | StatusNotifierItem (Avalonia TrayIcon) |
| Job object | ProcessExit plus a watcher that stops llama-server if Capsay vanishes |
| Run key | `~/.config/autostart/capsay.desktop` |
| Session switch events | systemd-logind and GNOME ScreenSaver signals (gdbus) |

Settings live in `~/.config/Capsay/settings.json`, memory in `~/.config/Capsay/memory.txt`, models in `~/.local/share/Capsay/Models`, the log in `~/.local/share/Capsay/capsay.log`.

## Matches Windows 2.1.0, except

- Clicking at a point and screen pictures need an X11 session. On Wayland, controls are pressed through AT-SPI instead.
- Texting, calling, calendar and mail aren't available.
- Spoken replies use speech-dispatcher voices.

## Not tested on Linux yet

This was written and cross-compiled on a Mac. Every part builds, but none of it has run on a Linux PC yet.
