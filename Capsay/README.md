# Capsay

Hold Caps Lock, talk, release. Your words are transcribed, cleaned up and pasted where your cursor is. It runs on this Mac, offline by default; you can add your own AI, including an online service.

Needs Apple Silicon, macOS 15+, and Xcode 26+ to build.

## Set up

```bash
scripts/setup.sh
```

This builds the app, downloads the default models (820 MB), installs to `/Applications` and opens it. Grant **Microphone** and **Accessibility** in the window that appears.

**Windows:** `Windows/build-windows.sh` makes `build/Capsay-Windows.zip`. See [Windows/README.md](Windows/README.md).

To share it, `scripts/make-dmg.sh` makes `build/Capsay.dmg`: Capsay, Ollama, a Read Me and the license texts in one file (about 200 MB). Models download on first use.

To skip the script, run `scripts/build-app.sh` and open `build/Capsay.app`. Missing models download on first launch, with progress in Settings. Open `Package.swift` to edit in Xcode; build the app itself with the script, which assembles the bundle, Info.plist and entitlements.

Models live in `~/Library/Application Support/Capsay/Models`. GGUF files are pinned to a revision and checked by SHA-256.

## Measured on an M4 (16 GB), models warm

Time from audio to final text, synthetic speech. Opening the mic and pasting are not included.

| Speech model | 3 s phrase | 9.5 s | 21 s |
|---|---|---|---|
| **Parakeet v3 4-bit + S1-mini** (default) | 140-210 ms | 310-350 ms | ~690 ms |
| Whisper Base.en + S1-mini | 175-230 ms | ~375 ms | ~830 ms |
| Whisper Small.en + S1-mini | 550-600 ms | ~895 ms | ~1800 ms |
| Parakeet v3, cleanup skipped | 70-105 ms | ~120 ms | ~210 ms |
| Parakeet v3 + Qwen 3.5 0.8B | 375-390 ms | ~760 ms | ~1850 ms |

Parakeet + S1-mini: 820 MB on disk, about 390-445 MB memory footprint (about 1 GB resident, which counts the memory-mapped weights).

S1-mini resolved every self-correction tested. Qwen 0.8B left fillers and corrections in, and answered a dictated instruction instead of transcribing it; the plausibility check caught that and pasted the raw transcript.

**Spacing.** Dictating after existing text adds a space first (`SmartSpace.swift`), based on the character before the cursor. Where an app hides its text, Capsay goes by whether the last key typed there was a space; it keeps only that, never the key.

## Ask AI

Press **Shift + Caps Lock** to open a floating conversation panel. While it is open, hold Caps Lock to ask; the answer streams into the panel and nothing is pasted. Shift + Caps Lock, Esc or the close button returns Caps Lock to dictation.

- **Model:** `gemma3:1b` through Ollama (806 MB on disk, 880 MB loaded with a 4,096-token context). "Automatic" uses it if installed, else the largest local chat model under 900 MB, else downloads it. Ollama must be running.
- **Memory:** about 390-445 MB for Capsay plus 880 MB while the model is loaded. Ollama drops the model after 5 idle minutes. These are footprint figures; resident memory is higher because it counts memory-mapped weights.
- **Hands-free:** Command + Shift + Caps Lock, or Command tapped twice while the panel is open, keeps listening turn after turn. A turn ends after about a second of silence. The mic is closed while Capsay thinks, acts or speaks; holding Caps Lock interrupts. It switches off after 2 minutes without speech and when the Mac sleeps. While a card is up, other talk is ignored rather than cancelling it, and casual words ("okay", "yeah") only count in the first 15 seconds.
- **Panel background:** a Settings slider from clear to frosted.
- **Esc is taken over while the panel is open**, in every app.
- The conversation is kept in memory until you clear it or quit. It is never written to disk.
- Spoken replies use the best installed English system voice. Settings has a voice picker, speed, preview and a button to download Premium voices; new ones appear without a restart.

## Mac Control

It is on by default and automatic: `CommandRouter.swift` decides whether you are asking or giving a command, everyday commands run with no model, other commands load the action model, and questions go to the small model unless the action model is already in memory. One model is loaded at a time. Switch it off in the panel, the menu or Settings to only answer questions. Commands open apps and pages, click, type, press shortcuts and change system settings; questions are still answered.

- **Model:** `capsay-action:4b`, a text-only copy of `qwen3.5:4b` , which Capsay makes on first use (or `Capsay --make-action-model`; `scripts/make-action-model.py` does the same). Stock `qwen3.5:4b` also works but needs about 5.2 GB in total.
- **Screen tasks:** `do_task` jobs run in `TaskAgent`: each step reads the front window's controls (numbered) and text through Accessibility, adds a screenshot with the numbers drawn on only when the screen is new, after a failure, when nothing is listed, or when the model asks to look (Qwen3-VL spends ~6 s per picture and ~0.1 s on text), then runs one step through `ActionExecutor` under the usual confirmation rules. The model may answer with a `batch` of up to 6 steps plus an `expect` check (`TaskBatch`), which Capsay runs without asking the model in between; only a failed step or check goes back to it. After each step `ScreenSettle` waits until a tiny greyscale grid of the window stops changing, instead of a fixed pause. `TaskOverlay` draws the glow and target ring (click-through) and a pill with Pause, Resume and Stop. Moving the mouse or typing pauses (`TakeoverMeter`), holding Caps Lock steers the running task by voice, and Esc twice stops it. Pointer speed is a setting. `swift test` runs the unit tests in `Tests/CapsayTests`. `Capsay --try-task <model> "goal" controls.txt [picture.jpg] [steps.txt]` shows the next step for a sample screen.
- **AI Power:** Priority is Speed (`qwen3-vl:4b-instruct`) or Skills (`qwen3-vl:8b-instruct`, 16 GB Macs). One model answers, runs commands and works the screen, with an 8K context shared by all three so it never reloads. Skills sends a screenshot with every task step.
- **Memory:** about 4.4-4.5 GB for Capsay plus the model while loaded; it unloads after 5 idle minutes. Turning Mac Control on frees the Ask AI model, and the other way round.
- **Speed:** 0.5-0.9 s per one-step command once warm. Plain "click X" and "type X" skip the model.
- **Web pages:** links open in the default browser. Chromium browsers such as Opera GX expose pages only through `AXEnhancedUserInterface`, which Capsay switches on while the panel is open. Page controls win over the browser's own buttons, punctuation is ignored, slightly misheard titles match, and "first video", "second result" and "search bar" work. `Capsay --ax-report <bundle id> <file>` reports what is visible, as counts only.
- **Safety** is decided in `ActionPolicy.swift`, not by the model, against the app actually in front when a step runs:
  - Asks first: quitting; clicks on anything named like send, delete, buy, confirm, allow, or showing a price; all typing and Return in terminals; Return in chat, mail and web text areas; any shortcut not on the everyday list; everything in System Settings and password managers.
  - Every question can be answered by clicking, or by holding Caps Lock and saying a plain yes or no. Anything else cancels it.
  - Refuses: password fields, macOS permission and login prompts, Capsay itself, anything but http(s) links.
  - Has no tool for: deleting files, running shell commands, sending mail.
- **Texting:** "text Dad I'm on my way" finds the number in Contacts, opens a draft in Messages, and sends only after you confirm and the draft still matches. It never types into Messages, so an open chat cannot receive anything. Needs Contacts permission the first time. If two contacts match, it stops and asks for the full name.
- Button names are compared on this Mac and never sent to a model. Page text goes to the model only when you ask about the page or a live fact (an online one only if you allow screen sharing); that answer cannot trigger actions, ignores instructions in the page, and is kept out of the model that can act.
- **Live facts** (weather, scores, prices, news) are looked up on Google in the default browser and answered from the results page, never from memory. The time and date come from the Mac.
- The first dark mode, music, note or reminder command makes macOS ask for Automation permission.

## Assistant

- **"Hey Jarvis":** off by default (menu or Settings). Uses the speech model already in memory; only speech that starts with the name is acted on, and nothing else is kept. Follow-ups work without the name until 12 quiet seconds. The name can be changed.
- **Interrupting:** in hands-free, say "stop", "wait" or the name while it talks. With headphones, anything counts.
- **Butler style** (Settings): prefers a British man's system voice, lowers the pitch, words answers calmly, and adds a courtesy such as "Very good, sir" to spoken confirmations, with whatever form of address you choose.
- **Direct controls** (`DirectControls.swift`, no model): timers and alarms (delivered by macOS notifications, so they fire even if Capsay quits), reminders with dates, calendar, Shortcuts, battery, storage, Wi-Fi, file search through Spotlight, unread mail in Apple Mail, calls and directions. Adding an event, running a shortcut, calling and turning Wi-Fi off ask first. Files that could run something are only shown in Finder.
- **Music:** "shuffle my Classics playlist" or "play Stick Season" uses Spotify's quick search, because its window is invisible to Accessibility; the reply reports the track that actually started. For an exact playlist, copy its link and say "save this playlist as Classics". "Pause/unpause the video" uses the play/pause key, after checking the page's own button when it can.
- **Siri** is the backup for smart home, Focus, Bluetooth, brightness and Find My. Capsay types into Siri's box, so it needs Type to Siri; only that request's words are sent, and Siri may use Apple's servers.
- **Routines:** named lists of commands, run as if spoken, with the same checks. A failed step stops the routine.
- **Memory:** "remember that ...", "what do you remember?", "forget ...". Stored only when asked, in `~/Library/Application Support/Capsay/memory.txt`.

## How it fits together

| File | Role |
|---|---|
| `App/AppDelegate.swift` | Menu bar, model loading, press / release flow |
| `Input/KeyMonitor.swift` | `CGEvent.tapCreate` listener on its own thread |
| `Input/KeyStateMachine.swift` | What each Caps Lock and Esc press means |
| `Input/CapsLockRemap.swift` | Turns Caps Lock into F18 while listening; restores it on quit |
| `Input/PasteManager.swift` | Clipboard save, Cmd+V, restore after 200 ms |
| `Audio/AudioRecorder.swift` | `AVAudioEngine`, 16 kHz mono |
| `Pipeline/TranscriptionPipeline.swift` | Runs both stages, falls back to raw text if cleanup misbehaves |
| `Pipeline/SpeechEngines.swift` | WhisperKit and Parakeet (CoreML, Neural Engine) |
| `Pipeline/CleanupEngines.swift`, `LlamaModel.swift` | S1-mini, Qwen (llama.cpp on Metal, in-process), Ollama |
| `Pipeline/ModelStore.swift` | Downloads and caching |
| `Conversation/` | Ask AI: model, streaming, speech, Liquid Glass panel |
| `Assistant/` | Wake word, interrupting, Siri hand-off, routines, memory |
| `MacControl/` | Actions, safety policy, Accessibility clicks, input, AppleScript |
| `Pipeline/OllamaClient.swift` | Ollama on localhost only |
| `UI/FloatingHUD.swift`, `UI/SettingsView.swift` | Pill and Settings window |

**Why Caps Lock becomes F18.** The keyboard driver toggles the lock and its light before an event tap sees the key, and reports one event per toggle rather than press and release. Remapping with `hidutil` (no admin rights, cleared by a restart) gives a real press and release and leaves the lock untouched. It is applied only while the event tap is working.

**S1-mini's prompt.** It was trained on one fixed system prompt plus a control line, and other prompts degrade it. The strict cleanup prompt is used for Qwen and Ollama.

**Vocabulary.** Whisper receives the terms as a prompt. Parakeet models accept no prompt, so the terms correct spacing and capitalization afterwards ("swift ui" becomes "SwiftUI").

**Hard words.** `HardWords.swift` repairs rare words spelled by ear ("onomonopea"), only when the spell checker rejects them and one dictionary word clearly sounds the same. On 80 synthetic hard-word clips Parakeet went from 56 to 67 right. Vocabulary terms are never changed.

**Ollama.** Cloud-hosted models are hidden and refused.

## Versioning

Every installed update raises the version in `Resources/Info.plist`: **+0.1.0** for a new feature, **+0.0.1** for a bug fix, **+1.0.0** for a big overhaul (an update that mixes them takes the largest). The build number goes up by itself with each `scripts/build-app.sh`.

## Info.plist and entitlements

| Key | Value | Why |
|---|---|---|
| `LSUIElement` | true | No Dock icon |
| `NSMicrophoneUsageDescription` | text | Required to open the mic |
| `NSAppTransportSecurity` / `NSAllowsLocalNetworking` | true | Ollama over HTTP on localhost |
| `com.apple.security.app-sandbox` | false | Event tap, remap and Cmd+V injection |
| `NSCalendarsFullAccessUsageDescription`, `NSRemindersFullAccessUsageDescription`, `com.apple.security.personal-information.calendars` | text, text, true | Calendar and reminders |
| `NSContactsUsageDescription`, `com.apple.security.personal-information.addressbook` | text, true | Looking up who to text |
| `NSAppleEventsUsageDescription` | text | Mac Control's AppleScripts |
| `com.apple.security.automation.apple-events` | true | The same, under the hardened runtime |
| `com.apple.security.device.audio-input` | true | Mic under the hardened runtime |

## Good to know

- **Signing.** Run `scripts/make-signing-cert.sh` once. Builds are then signed with a local certificate and keep their permissions. Without it, each rebuild loses Accessibility; run `tccutil reset Accessibility local.capsay.app` and grant again.
- **Caps Lock stuck as F18 after a crash?** Reopen Capsay, restart the Mac, or run `/Applications/Capsay.app/Contents/MacOS/Capsay --restore-capslock`.
- If Caps Lock is reassigned in System Settings > Keyboard > Modifier Keys, set it back to Caps Lock.
- Password fields block event taps, so Caps Lock does nothing there.
- After downloading, the app makes no network requests except to Ollama on localhost (Ask AI, or Ollama cleanup if chosen).
- Measure it yourself: `build/Capsay.app/Contents/MacOS/Capsay --transcribe file.wav --runs 3`.

## Licenses

S1-mini by Superwhisper: Apache 2.0 plus a clause requiring that name. Qwen 3.5: Apache 2.0. Check each model's card before redistributing weights.
