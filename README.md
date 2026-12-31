<p align="center">
  <img src=".github/assets/banner.jpg" width="100%" alt="Capsay">
</p>

<p align="center">
  <b>Hold Caps Lock, talk, release.</b><br>
  Voice typing and a voice assistant that run on your own computer.<br>
  Offline by default. Add your own AI when you want more power.
</p>

<p align="center">
  <img src=".github/assets/demo.webp" width="90%" alt="Capsay demo: dictation, a voice command, graphing a spoken formula and summarizing an article"><br>
  <a href="https://github.com/bblick07/Capsay/raw/main/.github/assets/capsay-demo.mp4">Download the demo with sound</a>
</p>

<p align="center">
  <img alt="macOS 15+ on Apple Silicon" src="https://img.shields.io/badge/macOS-15%2B%20·%20Apple%20Silicon-000000?logo=apple&logoColor=white">
  <img alt="Windows 10 and 11" src="https://img.shields.io/badge/Windows-10%20·%2011-0078D4?logo=windows&logoColor=white">
  <img alt="Linux x86-64" src="https://img.shields.io/badge/Linux-Ubuntu%20·%20Fedora%20·%20Arch-E95420?logo=linux&logoColor=white">
  <img alt="Offline by default" src="https://img.shields.io/badge/offline-by%20default-2ea44f">
  <img alt="No account or subscription" src="https://img.shields.io/badge/no%20account-no%20subscription-f5a623">
</p>

<p align="center">
  <a href="https://github.com/bblick07/Capsay/releases"><b>Download</b></a> ·
  <a href="#features">Features</a> ·
  <a href="#install-on-mac">Mac</a> ·
  <a href="#install-on-windows">Windows</a> ·
  <a href="#install-on-linux">Linux</a> ·
  <a href="#project-layout">Code</a> ·
  <a href="#credits">Credits</a> ·
  <a href="#license-and-disclaimer">License</a>
</p>

---

Capsay turns Caps Lock into a voice key for your whole computer. Hold it and speak, and your words are typed, cleaned up, wherever your cursor is. Add Shift and you're talking to an AI that answers questions, runs commands, and works through multi-step jobs on screen while you watch. By default, your voice, your screen and your text stay on your computer.

## Features

**Offline by default, your own AI if you want it:** Capsay runs on your computer. If you want a different or stronger model, open **Settings** and, under **Other AI server**, enter the address, model and API key of an OpenAI-compatible server: one on your computer or home network (such as LM Studio or llama.cpp), or an online service you have a key for. It replaces Ollama for Ask AI, commands and tasks; voice typing stays on your computer.

**Change the keys:** in Settings, under **Keys**, pick another key to hold instead of Caps Lock (Right Command, Right Option or Right Control on a Mac; Right Ctrl, Right Alt, F8 or F9 on Windows and Linux), and which key you tap twice for hands-free.

- 🎙️ **Dictation in any app.** Speech is turned into text, punctuated, stripped of "um"s and self-corrections ("Tuesday, no, Wednesday" becomes "Wednesday"), and typed in about a quarter of a second.
- ↩️ **"Scratch that".** Say it to remove what you just dictated, as long as you haven't typed or clicked since.
- 📋 **Voice snippets.** Save your email or address in Settings, then say "my email" to type it.
- 💬 **Ask AI.** A floating chat you talk to. It answers questions, looks up live facts in your browser, and can read your screen. Your words show up while you're still talking.
- 🧩 **Your choice of model.** Pick any model you've downloaded in Ollama, with a suggestion for your computer's memory or graphics card.
- 🖥️ **Voice commands.** "Open Spotify", "turn the volume down", "set a timer for 10 minutes", "dark mode on".
- ✏️ **Rewrite what you wrote.** Select text and say "fix the grammar", "make this sound more professional", "make that shorter" or "translate this to Spanish". Undo brings the original back.
- 🤖 **Screen tasks.** "Go to Amazon and add AA batteries to my cart", "fill in this form with my name". Capsay works the screen step by step, with a glowing edge and a bar showing the task and which step it's on. Move the mouse to pause it, hold Caps Lock to steer it, and press Esc twice to stop it.
- 📁 **Find files (Performance model).** "Open the last file I downloaded", "find the essay I worked on yesterday". Searches by name, type, folder or day.
- 🗣️ **Hands-free mode** and an optional **"Hey Jarvis"** wake word. Your music app is turned down while it listens.
- 💬 **Follow-ups.** "Set a timer for 5 minutes", then just "make it 10". Works after any request.
- 🧪 **Talk during tasks (beta).** Turn it on in Settings, and in hands-free you can change a running job or line up the next one just by talking. The volume drops while you speak.
- 🔒 **Safety built into the code.** Capsay always asks before sending, buying, deleting or quitting anything, and you can answer out loud. It ignores instructions written on web pages and never types into password fields.
- 🧭 **Guided tour.** A short walkthrough of every feature opens on first launch, and any time from the menu.
- ⌨️ **Caps Lock still works.** A quick tap toggles capitals as usual.

## Download

| Platform | Version | File | Needs |
|---|---|---|---|
| **Mac** | 6.4.0 | [`Capsay.dmg`](https://github.com/bblick07/Capsay/releases/tag/mac-v6.4.0) (≈200 MB) | Apple Silicon (M1 or newer), macOS 15+ |
| **Windows** | 6.4.0 | [`Capsay-Windows.zip`](https://github.com/bblick07/Capsay/releases/tag/windows-v6.4.0) (≈145 MB) | Windows 10 (2004+) or 11, 64-bit |
| **Linux** | 6.4.0 | [`Capsay-Linux.tar.gz`](https://github.com/bblick07/Capsay/releases/tag/linux-v6.4.0) (≈80 MB) | 64-bit Linux desktop (Ubuntu 22.04+, Fedora, Debian, Arch) |

16 GB of memory is best for the AI features; 8 GB works, more slowly. The AI models download the first time they're needed (about 1 GB for dictation, plus 3.3 GB for the AI). After that, everything runs offline.

## Install on Mac

1. Download **Capsay.dmg** from [Releases](https://github.com/bblick07/Capsay/releases/tag/mac-v6.4.0) and open it.
2. Drag **Capsay** and **Ollama** into **Applications**. Ollama runs the AI models, so skip it if you only want voice typing.
3. Open Capsay. macOS will say it can't verify the app, so click **Done**. This happens because the app isn't signed with a paid Apple developer account.
4. Go to **System Settings → Privacy & Security**, scroll down, click **Open Anyway** next to Capsay, then open it again.
5. Click **Grant Access** for Microphone and Accessibility.
6. Wait until Settings shows **Ready** (about 820 MB downloads the first time).

Capsay checks GitHub for a new version when it starts and once a day, and asks before installing it.

**Updating:** from version 2.4.0, click the menu bar icon and choose **Check for Updates**. Your settings and models stay.

Screen tasks also need **Screen Recording** permission. Capsay asks the first time a feature needs it.

## Install on Windows

1. Download **Capsay-Windows.zip** from [Releases](https://github.com/bblick07/Capsay/releases/tag/windows-v6.4.0).
2. Right-click the zip and choose **Extract All**. Move the `Capsay` folder somewhere permanent, like Documents, and keep everything in it together.
3. Double-click `Capsay.exe`. If Windows says it "protected your PC", click **More info**, then **Run anyway**. This appears because the app isn't signed with a paid certificate.
4. Look for the keycap icon in the system tray (click **^** next to the clock). Settings opens the first time and shows download progress.
5. Wait until Settings shows **"Speech model: Ready"** (about 1.2 GB downloads the first time).
6. If Settings asks for the Visual C++ runtime, run `vc_redist.x64.exe` from the Capsay folder, then quit and reopen Capsay.
7. For the AI chat, open it and press **Install Ollama** (free, about 2 GB). Capsay downloads Ollama's own installer, checks it and opens it. The first chat then downloads a 3.3 GB model.

**Updating:** from version 2.1.0, right-click the tray icon and choose **Check for updates**. Your settings and models stay.

If dictation says the microphone is blocked, go to Windows **Settings → Privacy & security → Microphone** and turn on **"Let desktop apps access your microphone"**.

## Install on Linux

1. Download **Capsay-Linux.tar.gz** from [Releases](https://github.com/bblick07/Capsay/releases/tag/linux-v6.4.0) and extract it somewhere permanent, such as your home folder:
   ```bash
   tar -xzf Capsay-Linux.tar.gz
   ```
2. Run the installer once. It asks for your password, installs the few packages Capsay uses, lets it read the keyboard, turns on accessibility, offers to install Ollama, and adds Capsay to your apps:
   ```bash
   cd Capsay && ./install.sh
   ```
3. Log out and back in once, so the keyboard permission applies.
4. Open **Capsay** from your apps. Its keycap icon appears in the top bar, and Settings opens the first time to show download progress.

Everything works on X11. On a Wayland session, Capsay presses buttons through accessibility, but clicking at a spot and showing the AI a picture of the screen need X11 (choose **Ubuntu on Xorg** at the login screen). Updates: **Check for Updates** in the tray menu.

## Controls

| Do this | Mac | Windows and Linux |
|---|---|---|
| Type with your voice | Hold **Caps Lock**, talk, release | Hold **Caps Lock**, talk, release |
| Open the AI chat | **Shift + Caps Lock** | **Shift + Caps Lock** |
| Hands-free dictation (types as you talk) | Double-tap **Caps Lock** | Double-tap **Caps Lock** |
| Hands-free (keeps listening) | **Cmd + Shift + Caps Lock** | **Ctrl + Shift + Caps Lock** |
| Toggle hands-free (chat open) | Double-tap **Cmd** | Double-tap **Ctrl** |
| Close the chat / cancel | **Esc** | **Esc** |
| Stop a screen task | **Esc** twice | **Esc** twice |
| Normal Caps Lock | Tap **Caps Lock** quickly | Tap **Caps Lock** quickly |

Each download includes a `Read Me First.txt` with the full guide.

## Privacy

- **Offline by default.** After the first model download, the AI runs through Ollama on your own computer. Live questions (weather, scores) are looked up in *your* browser. The other exceptions are the check for a new version on GitHub (at startup and daily), feedback you choose to send, the Ollama download if you press **Install Ollama** on Windows, and an AI server you choose to add.
- **If you add an online AI service,** what you ask, the chat so far and app names are sent to it. Screen text, screenshots (including calendar, reminder, mail and file answers) and saved memories are sent only if you turn each on; both are off by default. Your API key is kept in your system's keychain (on Linux without one, in an unencrypted file, only if you agree).
- **Nothing stored without asking.** Conversations stay in memory until you quit or clear them. Pictures the AI looks at are never saved; a screenshot is saved only when you ask for one. Capsay writes to its memory only when you say "remember".
- **No account, no telemetry, no subscription.**

## Speed or Performance

Capsay has two models to choose from: **Settings → AI Power** on the Mac, **Settings → Ask AI** on Windows and Linux. Speed is the default.

| Test | Speed (Qwen3-VL 4B) | Performance (Qwen 3.5 4B) |
|---|---|---|
| **Fresh requests**, not used for tuning | 29 of 40 | **36 of 40** |
| Everyday requests | 18 of 50 | **40 of 50** |
| Simple voice requests | 35 of 46 | **39 of 46** |
| More everyday requests | 22 of 30 | **29 of 30** |
| Questions about the screen | 12 of 12 | 12 of 12 |
| Multi-step tasks (simulated apps) | 7 of 7 | 7 of 7 |
| Conversation turns | 14 of 18 | **15 of 18** |
| Typical time per request | **0.7 s** | 1.3–1.7 s |
| Getting ready after a break | about 6 s | about 15 s, sometimes longer |
| Model memory while in use | **about 4 GB** | about 5 GB |

Our own tests of the Mac version, on an M4 MacBook Air with 16 GB. The Windows and Linux versions haven't been tested on real PCs yet. A pass means the model answered correctly or picked the right action, not that every job was finished in a real app: 34 of Performance's passes hand the job to the screen agent, which works well in some apps and gets stuck in others. All but the fresh requests helped tune Performance. [See every test and answer](Capsay/Docs/Model-Tests.md).

These scores are from version 6.0.0. Since 6.2.0, Speed also gets the screen-task fixes that Performance had. The table hasn't been scored again, but in a check of 166 requests, Speed's answers changed on three, all for the better, and it was just as fast.

## Speed

Measured on an M4 MacBook Air with 16 GB, using the Speed model:

| What | Typical |
|---|---|
| Dictation (6 s of speech) | 0.26 s |
| Ask AI, first words | 0.18 s |
| One-step command | 0.5–1 s |
| Screen task, per action | about 0.7–2.5 s |

## Project layout

The source is here to read. See [License and disclaimer](#license-and-disclaimer) for what you can and can't do with it.

| Path | What's there |
|---|---|
| [`Capsay/Sources`](Capsay/Sources) | The Mac app (Swift) |
| [`Capsay/Windows`](Capsay/Windows) | The Windows port (C# / .NET 9, WPF) |
| [`Capsay/Linux`](Capsay/Linux) | The Linux port (shares the Windows code; Avalonia, AT-SPI, evdev) |
| [`Capsay/scripts`](Capsay/scripts) | Build, packaging and test scripts |
| [`Capsay/Docs`](Capsay/Docs) | [Full product overview](Capsay/Docs/Capsay-Product-Overview.md) and update notes |
| [`Capsay/Resources/Licenses`](Capsay/Resources/Licenses) | License texts and model credits |

## Credits

Capsay runs these models on your computer. None of them are included in this repository; each downloads from its publisher on first use and stays under its own license.

| Model | Job | By | License |
|---|---|---|---|
| Parakeet TDT 0.6B v3 | Speech to text | NVIDIA (Core ML conversion: FluidInference) | CC BY 4.0 |
| Whisper (optional) | Speech to text | OpenAI (Core ML conversion: Argmax) | MIT |
| S1-mini | Dictation cleanup | Superwhisper | Apache 2.0 + naming term |
| Qwen3-VL 4B Instruct | AI chat, commands, screen tasks (Speed) | Qwen team, Alibaba Cloud | Apache 2.0 |
| Qwen 3.5 4B | AI chat, commands, screen tasks (Performance) | Qwen team, Alibaba Cloud | Apache 2.0 |

Built with [llama.cpp](https://github.com/ggml-org/llama.cpp), [Ollama](https://ollama.com), [Avalonia](https://avaloniaui.net), [SkiaSharp](https://github.com/mono/SkiaSharp), [FluidAudio](https://github.com/FluidInference/FluidAudio), [WhisperKit](https://github.com/argmaxinc/WhisperKit), [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), [ONNX Runtime](https://onnxruntime.ai) and [NAudio](https://github.com/naudio/NAudio). Full license texts are in [`Capsay/Resources/Licenses`](Capsay/Resources/Licenses) and [`Capsay/Windows/Licenses`](Capsay/Windows/Licenses).

## Reporting problems

Choose **Send Feedback** in the Capsay menu. No account is needed, you can attach screenshots or a video (up to 15 MB), and only the developer sees it. It is sent over the internet, through Google, only when you press Send.

The Windows and Linux versions are new and haven't been widely tested yet. If something goes wrong, [open an issue](https://github.com/bblick07/Capsay/issues) with what you were doing. On Windows, attach the log at `%LOCALAPPDATA%\Capsay\capsay.log`.

## Contributors

- [@eeliasi](https://github.com/eeliasi): Windows tester. Their feedback shaped Windows 2.1.0.

## License and disclaimer

**All rights reserved.** The code is public so you can read it, but no license is granted: you may not copy, change, redistribute or reuse it without permission. You may download the released apps and use them on your own computers.

**Use at your own risk.** Capsay can control your computer: it types, clicks, opens apps, changes settings and acts on websites for you, and AI can mishear, misunderstand or take the wrong action. Check what it does and read every confirmation. Capsay is provided "as is", without warranty of any kind, and the author is not liable for any damage, loss or other problem that comes from using it.

Full terms: [LICENSE.md](LICENSE.md).
