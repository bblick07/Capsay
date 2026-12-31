# Capsay for Windows

A port of the Mac app to Windows 10 and 11: hold Caps Lock, talk, release; Ask AI; hands-free; "Hey Jarvis"; PC Control. Same models where Windows can run them, same safety rules, same prompts.

## Build

From the `Windows` folder, on a Mac or Linux with the .NET 9 SDK:

```bash
./build-windows.sh
```

This makes `build/Capsay-Windows.zip`. It holds a single `Capsay.exe` (self-contained, no .NET install needed), llama.cpp's server in `llama/`, the word list, `vc_redist.x64.exe`, the Read Me and licenses. Models download on first use.

## How the Mac pieces map

| Mac | Windows |
|---|---|
| CGEvent tap, Caps Lock remapped to F18 | Low-level keyboard hook; Caps Lock is swallowed before Windows toggles it; a tap under 0.25 s toggles the real lock (Alt + Caps Lock also passes through) |
| AVAudioEngine | NAudio, 16 kHz mono |
| Parakeet / Whisper on CoreML (FluidAudio, WhisperKit) | Parakeet TDT 0.6B v3 int8 and Whisper base.en / small.en on ONNX Runtime (sherpa-onnx). Bark 3.0 has no Windows build. |
| llama.cpp in-process on Metal | llama.cpp's `llama-server.exe` (Vulkan, falls back to CPU) on 127.0.0.1, tied to Capsay with a job object |
| NSSpellChecker + /usr/share/dict/words | Windows Spell Checking API + the same web2 list in `Resources/words.txt` |
| Accessibility (AXUIElement) | UI Automation |
| AppleScript (volume, dark mode, media, Notes, Reminders) | Core Audio, registry + WM_SETTINGCHANGE, Windows media controls, a notes file, Capsay's own reminders |
| AVSpeechSynthesizer | Windows.Media.SpeechSynthesis |
| EventKit, Mail, Contacts | Classic Outlook through COM |
| Messages | Not available |
| Siri | Not available; brightness, Bluetooth, Wi-Fi, coin and dice are handled directly |
| UserNotifications timers | In-app timers with tray notifications |
| Menu bar | System tray |
| Screen tasks: AX snapshot, ScreenCaptureKit, Vision text recognition | UI Automation snapshot, GDI capture (Capsay's windows excluded with SetWindowDisplayAffinity), Windows.Media.Ocr |
| Task overlay (NSPanel) | Two topmost WPF windows: a click-through glow and a no-activate bar |
| Global event monitor for takeover | The same low-level keyboard and mouse hooks Capsay already uses |

Ask AI, PC Control and screen reading use one model: Qwen3-VL 4B (Speed, the default) or Qwen 3.5 4B (Performance), picked in Settings > Ask AI. Settings > Models takes a path for each model: a speech model folder, a cleanup GGUF, an AI GGUF or Ollama name, and a vision projector GGUF.

Settings live in `%APPDATA%\Capsay\settings.json`, memory in `%APPDATA%\Capsay\memory.txt`, models in `%LOCALAPPDATA%\Capsay\Models`, the log in `%LOCALAPPDATA%\Capsay\capsay.log`.

## Matches the Mac version, except

- Calendar and mail use classic Outlook; Siri, Messages and Siri Suggestions events have no Windows equivalent.

## Not tested on Windows yet

This was written and cross-compiled on a Mac. Every part builds, but none of it has run on a Windows PC yet.

## Updates

The tray menu's **Check for updates** reads this repository's releases, downloads the newest `windows-v*` zip, checks GitHub's SHA-256 for it, and swaps the files in place. Capsay also checks at startup and once a day, and asks before installing. Releases must be tagged `windows-vX.Y.Z` and attach `Capsay-Windows.zip`.
