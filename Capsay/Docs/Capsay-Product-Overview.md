# Capsay: full product overview

**Version 6.6.0** (build 147), January 2027 · macOS menu-bar app · Swift · offline by default

> **Hold Caps Lock, talk, release.** Your words are typed where your cursor is. Hold Shift too and you're talking to an AI that answers, controls your Mac, and works through multi-step jobs on screen while you watch. Nothing is sent to the cloud.

---

## 1. What it is

Capsay is a voice layer for the whole Mac, with four parts:

1. **Dictation:** voice typing into any app, cleaned up (punctuation, filler words, self-corrections) and pasted in about a quarter of a second.
2. **Ask AI:** a floating chat panel you talk to. It answers questions, looks up live facts and reads your screen.
3. **Mac Control:** spoken commands such as "open Spotify", "turn the volume down", "text Mom I'm on my way" or "click Compose".
4. **Screen tasks:** longer jobs like "add AA batteries to my Amazon cart", "fill in this form" or "find the dentist time in my notes and text it to Mom". Capsay works through them step by step while you watch, and you can pause, steer or stop.

**What makes it different:**
- **Private and offline by default:** no account, no subscription. Voice, screen and text stay on the Mac unless you add an online AI of your own.
- **One key:** Caps Lock does everything, and a quick tap is still a normal Caps Lock.
- **Safety in code, not left to the AI:** risky actions always ask first.

## 2. Requirements and install

- **Mac:** Apple Silicon (M1 or newer), macOS 15 or later.
- **Memory:** 16 GB is recommended. 8 GB works for dictation and Speed, more slowly.
- **Disk:** about 1 GB for dictation, plus 3.3 GB for the AI.
- **Download:** `Capsay.dmg`, about 200 MB, containing Capsay, Ollama (which runs the AI models), a Read Me and the license texts. Models download on first use.
- **Install steps:**
  1. Drag Capsay and Ollama to Applications.
  2. Open Capsay, click **Open Anyway** in Privacy & Security (the app isn't signed with a paid Apple developer account).
  3. Grant Microphone and Accessibility.
  4. Optionally grant Screen Recording (so tasks can look at the screen), Contacts (texting), Calendars/Reminders and Automation. Capsay asks the first time each feature needs one.

## 3. Controls

| Do this | What happens |
|---|---|
| **Tap** Caps Lock | Normal Caps Lock: capitals on or off |
| **Hold** Caps Lock, talk, release | Dictation: text typed at the cursor |
| **Tap Caps Lock twice** | Hands-free dictation on or off: just talk, and it types each sentence. No AI chat, no commands |
| **Shift + Caps Lock** | Opens or closes the Ask AI panel; then hold Caps Lock to talk to it |
| **Cmd + Shift + Caps Lock** | Hands-free: it keeps listening between turns |
| **Double-tap Command** (panel open) | Hands-free on or off |
| **Esc** (panel open) | Closes the panel. During a task, **Esc twice** stops the task. |
| **Move the mouse or type** (during a task) | Pauses the task; click **Resume** on the bar at the bottom |
| **Hold Caps Lock** (during a task) | Steer it ("actually make it AAA"); it keeps its progress |
| **Just talk** (during a task, hands-free, beta) | With **Talk during tasks** on: change the job, line up the next one, or say "stop" |
| **Return** (a confirmation is showing) | Confirms it, same as clicking Confirm |
| Say **"actually …"** or **"no, …"** at a confirmation or after an answer | Cancels what was waiting and does the new request instead ("no, Thursday December 17" re-asks for that day) |
| Say **"Jarvis"** or **"Hey Jarvis"** (optional) | One request. Say the name again before each follow-up; the name can be changed |

## 4. Features in detail

### Dictation
- **Speech to text:** Parakeet TDT 0.6B v3 (NVIDIA), running on the Neural Engine. Whisper Base and Small are optional alternatives.
- **Cleanup:** S1-mini by Superwhisper, running on the GPU. It adds punctuation, removes "um" and "uh", and handles self-corrections ("Tuesday, no, Wednesday" becomes "Wednesday"). If its output looks wrong, the raw transcript is pasted instead, so you never lose words.
- **Smart spacing:** adds a space when you dictate right after existing text.
- **Long dictations** (up to about 5 minutes) are cleaned up a few sentences at a time. A 4.4-minute dictation takes 4.3 s.
- **Vocabulary:** add names and terms in Settings (for example "SwiftUI, Laina, PostgreSQL"), and they're spelled your way.
- **Rare-word repair:** fixes rare words spelled by ear, using the spell checker and sound-alike matching.
- **Symbols and versions:** "dash dash save" becomes `--save`, and "version 3.14.2" stays 3.14.2.
- **Clipboard:** your clipboard is saved and restored around each paste, and dictations stay out of clipboard-history apps.
- **Speed:** about 120–340 ms from release to text for normal sentences.
- **Non-speech:** silence, noise, clipping and background chatter produce no text.

### Ask AI
- A floating "Liquid Glass" panel that doesn't take focus away from your app. Its background goes from clear to frosted.
- Replies stream in and can be **spoken aloud** with the best installed Apple voice. You can set the voice, speed and pitch, and preview it.
- **Live facts** (weather, scores, prices, news) are looked up on Google in your browser and answered from the results. The search tab is then closed and you're switched back to your app.
- **Reads your screen:** "what does this page say?", "what did my dad send me?" (it opens Dad's chat in Messages first), "who is pinned?", and "what's in this picture?" (with Screen Recording on).
- **Remembers the conversation:** the last 12 messages, plus the apps it opened in order ("go back to the first app").
- **Memory on request:** "remember that my locker is 214", "what do you remember?", "forget …". It's saved only when you ask.
- **Hands-free mode:** it keeps listening between turns and switches off after 2 quiet minutes or when the Mac sleeps. You can interrupt it mid-sentence by talking (with headphones, any speech counts) or by holding Caps Lock.
- **Talk during tasks (beta, off until you turn it on in Settings):** in hands-free, Capsay keeps listening while a task runs. The AI model decides whether what you said changes the running job ("no, mountains instead"), is another job for afterwards ("then open Calculator", shown as "Next" on the bar) or isn't for Capsay. If it can't tell, it asks "Now, or after this?" The volume drops while you speak and then goes back. It can mistake what it hears. It works with Capsay's own Speed and Performance models.
- **Butler style** (optional): a calm British voice, with "Very good, sir" (or any form of address you choose).

### Mac Control
- **Apps and websites:** "open Spotify", "open Netflix" (in your default browser), "search YouTube for lo-fi".
- **Clicking and typing by name:** "click Compose", "click the first video", "type good morning", "press Command-T", "select all".
- **System:** volume, mute, dark mode, play/pause/next, tile windows left or right, quit apps, battery, storage, Wi-Fi.
- **Messages:** "text Sam I'm on my way". It finds the contact, drafts the message, and sends only after you confirm.
- **Calendar, reminders, timers and alarms:** timers fire even if Capsay quits. Reminders and events take dates. "What is on Thursday?" and "what's happening December 17?" read your calendars; an empty day says which calendars were checked. Flights and bookings that Calendar found in Mail (Siri Suggestions) are included.
- **Misheard app names** are matched by sound to installed or open apps ("close bodify" quits Spotify). "Close this down" closes the window. "Go to my first tab" (… last tab) switches tabs, and "go to my Gemini tab" finds a tab by its title or web address (Opera GX, Chrome, Edge, Brave, Arc, Vivaldi, Safari).
- **Shortcuts, file search (Spotlight), unread Mail, calls, directions.**
- **Videos:** "play a Minecraft video" or "put on a video about black holes" searches YouTube and plays the first result.
- **Desmos:** "graph 1 over x", "plot y equals x squared plus 3x", "graph sine of x": opens the calculator and enters the formula as maths. Works inside longer jobs too: "graph y equals x squared plus three x plus six in Desmos, also graph its derivative, then take a screenshot and send it to Jordan". On a Mac, Capsay asks before texting the screenshot; Windows and Linux save it and say it is yours to send.
- **Spotify:** "play Stick Season", "shuffle my Classics playlist". Saved playlists: copy a playlist link, then say "save this playlist as gym".
- **Video:** "pause the video" checks the page's own button first.
- **Siri hand-off** for smart home, Focus, Bluetooth, brightness and Find My. Unlocking, doors and deleting ask you first.
- **Routines:** named lists of commands, like "study mode" = open Notes + play focus music + Do Not Disturb.
- Everyday commands run without any AI, in about 0.3 ms to decide. Everything else goes to the model: about 0.3 s to its first words, and about 0.5–1 s for a one-step command.

### Screen tasks (new in 2.x)
- **The loop:** read the window through Accessibility → the model picks the next step → act → check → repeat.
- **Starts in the right place:**
  - A task that names a website ("on Amazon", "ebay.com") opens it directly first, and the model is given only the rest of the job. A shopping job ("add AA batteries to my Amazon cart") goes straight to the item's search results.
  - Each part of a multi-app job starts in the app it names ("In Messages, …").
- **Planning:** a job across apps or pages is split into parts, and results carry over from one part to the next.
- **Batches:** obvious runs of steps (fill a form, search a site) happen in one model call, with a check that the expected result appeared.
- **Reading the screen:** one fast Accessibility pass of what's visible (about 0.1–0.3 s), never the browser's tabs. The model sees the controls and text that match your request first, so products and prices beat a site's menus. It's told when there's more of the page to scroll to.
- **Acting:** buttons are pressed directly through Accessibility. Fields are focused without moving the pointer; native fields get their value set in one go, and web fields are typed into. Off-screen targets are scrolled into view first.
- **One conversation per task:** each step only adds the new screen to the model's conversation, so it reuses everything it already read. About 0.3 s to read instead of 2.5 s.
- **No AI pictures on normal steps:** a picture costs 6–10 s, so the model gets one only if it asks. Windows with little to read (games, canvases) use Apple's text recognition instead, about 0.3 s.
- **Waiting for pages:** Capsay watches the window's structure and moves on once it holds still: at most 0.25 s after a click and 0.6 s after a page loads. Browser pages get up to 2 s to appear after opening.
- **The panel steps aside:** the Ask AI panel hides while a task runs, so it can't cover buttons. It comes back for a question and when the task ends.
- **What you see:**
  - a glowing border around the screen
  - a target ring with crosshairs
  - the pointer gliding to each target, at a speed you set (Slow, Normal, Fast, Instant)
  - a bar at the bottom with captions and Pause, Resume and Stop
- **Built-in guards:**
  - Each action has a 3-second limit. A slow one is reported as "may or may not have happened", so the model checks the screen before repeating it.
  - A button that isn't found yet gets retried (it may still be loading); after three failures the model must find another way.
  - It can't claim success right after a failure, say "done" while still mid-job, or stop before doing anything you asked for.
  - It stops before checkout unless you asked to buy.
  - An "Add to cart" button is pressed only if it belongs to the item you asked for (not an ad or a recent search).
  - An "add to cart" task is only reported as done once Add to Cart was actually pressed (or the page says it was added).
  - **Bot checks** ("I am human", CAPTCHAs) are never clicked for you: the task pauses, brings the page to the front and says "Quick check, this one needs you". Once you have done it, the task carries on by itself (Resume is there as a backup).
  - **Asks first only for:** spending money, deleting, signing out, and sending or posting when your request didn't say to. Ordinary clicks, searches and "Add to cart" don't ask.
- **Starts automatically** for requests like "add … to my cart", "fill in …", "sign me up for …", "find the cheapest …", "control my screen", "finish this puzzle", "take over" and "do it for me".

## 5. Settings

| Section | What's there |
|---|---|
| Speech to text | Parakeet v3 (default) · Whisper Base · Whisper Small |
| Cleanup | S1-mini (default), or skip cleanup |
| **AI Power** | Speed (Qwen3-VL 4B, about 4.4 GB, the default) or Performance (Qwen 3.5 4B, about 5 GB; understands more, about 1.3–1.7 s per request) |
| Ask AI | Speak replies, voice, speed, pitch, Butler style and form of address, panel background |
| Mac Control | On or off, action model override, pointer speed |
| Assistant | "Hey Jarvis" wake word and its name, interrupting |
| Routines, Vocabulary | Your routines and your words |

## 6. Privacy and safety

- **Offline by default:** after the first model download, the AI runs through Ollama on your own Mac. Live facts are looked up in *your* browser. Siri hand-offs go to Apple, as Siri always does. The exceptions are the check for a new version on GitHub (at startup and daily), feedback you choose to send, and an AI server you choose to add. With an online one, requests, chat history and app names are sent; screen contents (including calendar, reminder, mail and file answers) and memories only if you allow each.
- **Nothing stored without asking:** conversations stay in memory until you quit or clear them. Pictures the AI looks at are never saved; a screenshot is saved only when you ask for one. Memory is written only when you say "remember".
- **Always asks first:** sending messages or email, deleting, quitting apps, buying or paying, anything in System Settings or password managers, typing in terminals, and pressing Return or several lines in chat apps.
- **Refuses:** password fields, macOS permission and login prompts, controlling Capsay itself, and non-web links.
- **Instructions on a page are ignored:** text Capsay reads from a page can't trigger actions.
- **The AI can't override safety:** safety rules live in code (`ActionPolicy`) and are checked against the app actually in front.

## 7. Performance (M4 MacBook Air, 16 GB, Speed)

| What | Typical | Slow end |
|---|---|---|
| Dictation (6 s of speech) | 0.26 s | 0.34 s |
| Ask AI, first words | 0.18 s | 1.1 s (first question after loading) |
| One-step command | 0.5–1 s | |
| Task action (simulated tests) | 0.7 s | 1.0 s |
| Task action (real Amazon, estimated from a recorded run) | about 2.5 s | |
| First step of a task (full prompt read) | about 3 s | |
| Task step with an AI picture (only when the model asks) | 6 s | |
| 3-app, 15-step task (simulated) | 12 s | |

**Memory:**
- Capsay itself uses about 300 MB.
- The AI model takes another 4.4 GB while Ask AI is in use, and is freed after 5 idle minutes. Performance takes about 5 GB, needs about 15 s to get ready, and is freed after 15. [Test results](Model-Tests.md).

## 8. How it's built

| Layer | Technology |
|---|---|
| Keys | A system-wide keyboard listener; Caps Lock remapped to F18 with `hidutil` (no admin rights; restored on quit) |
| Audio | AVAudioEngine, 16 kHz mono |
| Speech | FluidAudio (Parakeet, Core ML) · WhisperKit |
| Cleanup | llama.cpp running inside Capsay on Metal (S1-mini GGUF) |
| AI | Ollama on localhost: Qwen3-VL 4B Instruct (Speed) or Qwen 3.5 4B Q4_K_M with Ollama's tool calling (Performance) |
| Screen | Accessibility (AXUIElement) for reading and clicking · ScreenCaptureKit for pictures and change detection |
| Voice | AVSpeechSynthesizer (Apple voices) |
| Apps | EventKit, Contacts, AppleScript, Shortcuts, UserNotifications |
| UI | SwiftUI: Liquid Glass panel, listening pill, task overlay, Settings |

**Main folders:**
- `Input/`: keys, Caps Lock, paste, spacing
- `Audio/`
- `Pipeline/`: speech, cleanup, models, Ollama
- `Conversation/`: Ask AI
- `MacControl/`: actions, safety policy, Accessibility, screen tasks
- `Assistant/`: Siri, Spotify, timers, wake word, routines, memory
- `UI/`

**Testing:**
- 25 automated tests (`swift test`).
- A stress suite in `scripts/stress/`: simulated apps with injected failures, multi-turn conversations, barge-in, mixed load and dictation edge cases.
- Hidden developer commands: `--try-ai`, `--try-route`, `--try-task`, `--sim-task`, `--try-chat`, `--stress-barge`, `--stress-thrash`, `--transcribe`.

## 9. Distribution

- **Packaging:**
  - `scripts/build-app.sh` builds and signs the app; each build bumps the build number.
  - `scripts/make-dmg.sh` makes the 200 MB DMG with Ollama included.
- **Signing:** with a local certificate, so permissions survive rebuilds. Selling it would need an Apple Developer account ($99 a year) and notarization, so people don't have to click "Open Anyway". Apps that control the Mac this way can't go in the Mac App Store.
- **Windows:** a separate port exists in `Windows/` for Windows 10 and 11: Caps Lock dictation, Ask AI, hands-free, wake word and PC Control. It uses ONNX speech, llama.cpp and UI Automation. From 3.0.0 all three apps share one version number. Windows matches the Mac: screen tasks with the overlay, takeover and steering; screen questions with pictures; tap Caps Lock for capitals; look-ups that close their tab; 12-message memory and app order; chunked cleanup of long dictations; corrections ("actually…"); Enter confirms. It uses Qwen3-VL 4B only, and Settings > Models takes a path for each model (speech folder, cleanup GGUF, AI GGUF or Ollama name, vision projector, downloads folder). **Windows 2.1.0** follows tester feedback: the chat is a thin column of bubbles with round icon buttons (no card, scroll bar or bottom bar); tasks draw their own cursor and a softer glow with round Pause and Stop buttons top right; moving your mouse no longer pauses a task; Capsay can't click its own windows; and **Check for updates** in the tray menu installs new versions (only when asked).
- **Linux:** **Linux** in `Linux/` matches Windows on 64-bit Linux desktops (Ubuntu 22.04+, Fedora, Debian, Arch). It shares the Windows code file for file; the Linux parts read keyboards through evdev and type through a uinput virtual keyboard (so Caps Lock works on X11 and Wayland), read and press controls through AT-SPI, draw its windows with Avalonia, and record through PipeWire or PulseAudio. Clicking at a point and screen pictures need an X11 session. `install.sh` sets up packages, keyboard access and accessibility. It hasn't run on a Linux PC yet.

## 10. Licenses

| Part | License | Notes |
|---|---|---|
| S1-mini (Superwhisper) | Apache 2.0 + naming clause | Must be called "S1-mini by Superwhisper"; commercial use OK |
| Qwen3-VL 4B (Alibaba Qwen) | Apache 2.0 | Commercial use OK |
| Qwen 3.5 4B (Alibaba Qwen) | Apache 2.0 | Commercial use OK |
| Parakeet TDT 0.6B v3 (NVIDIA) | CC BY 4.0 | Credit required (in `AI-Model-Credits.txt`) |
| Whisper (OpenAI) | MIT | |
| Ollama, llama.cpp, FluidAudio, WhisperKit | MIT / Apache 2.0 | License texts in the download |
| ~~Underdog Bark 3.0~~ | CC BY-NC 4.0 | Removed: non-commercial only |

## 11. Known limits

- **Pictures:** looking at the screen costs 6–10 s per picture, so tasks work from the page's text unless the model asks.
- **Live sites:** Amazon-style tasks are still being tuned on real pages; the simulated tests pass, and real runs are logged step by step.
- **Long exact reasoning:** a 4B model can't reliably do puzzles like Sudoku, or very long logic.
- **Vague references:** something like "close the one we're not using anymore" can be misread.
- **Misheard words:** rare names and dotted product versions ("Node 20.11.0") may need Vocabulary entries.
- **The real world:** pop-ups, sign-in walls and lazy-loading pages haven't been stress-tested yet. The "Boss Fight" tests in `scripts/stress/REPORT.md` cover these.

## 12. Version history (short)

| Version | What changed |
|---|---|
| 1.0 | Caps Lock dictation → Ask AI → Mac Control → hands-free → assistant features (Spotify, timers, Messages, Siri, routines, memory, wake word) → one-file download → AI Power sizes → natural voice (added, later removed) |
| 2.0 | Screen tasks; Qwen3-VL with Speed and Skills; Caps Lock tap for capitals; stress-tested and hardened |
| 2.0.1 | "Card" heard instead of "cart", and "to cart" requests start tasks |
| 2.0.2 / 2.1.0 | Look-ups close their tab; "control my screen" and puzzle requests start tasks; version numbers in dictation |
| 2.1.2 | Tasks scroll to off-screen targets and know when there's more page; Accessibility waits capped at 1 s; bot checks pause for you |
| 2.1.3 – 2.1.4 | Panel hides during tasks; far fewer permission questions; browser tabs ignored; each part starts in its app |
| 2.1.5 – 2.1.6 | One conversation per task (prompt read 2.5 s → 0.3 s); relevant controls and text first; retries for late-loading buttons; honest when it can't confirm success |
| 2.1.7 | Site tasks give the model only the rest of the job ("go to Amazon and add…" no longer stops after opening Amazon) |
| 2.1.8 | A "done" that hands the job back to you is rejected; no second Search/Go click after pressing Return |
| 2.1.9 | Bot checks are spotted reliably and announced on the task bar; "add to cart" tasks only count as done once Add to Cart was pressed |
| 2.1.10 | Shopping tasks open the item's search results directly; Add to Cart is only pressed for the item asked for |
| 2.1.11 | Optional recording of model requests for diagnosing speed (off unless switched on) |
| 2.1.12 | Each task step sends the model a much smaller screen (about 330 tokens instead of 825), cutting a step on Amazon from about 4 s to about 2.5 s |
| 2.1.13 | After a failed step the model sees the full screen again, so it retries buttons that load late |
| 2.2.0 | Return confirms; "actually…"/"no, …" corrections; calendar sees newly synced events and day-only questions; dates like "Thursday, December 17" read correctly; sound-alike app names; "close this down" |
| 2.2.1 | Calendar answers include Siri Suggestions events found in Mail (flights, bookings), which macOS hides from other apps; "tomorrow" also names the day |
| 2.2.2 | "Go to my first tab" switches tabs (also when heard as "step"); "go to YouTube on Opera GX" opens the site; a stray word can no longer make it redo the last action; a lone "actually" waits for the rest |
| 2.3.0 | "Go to my Gemini tab": picks the tab from the browser's real open tabs by title, address or sound; asks when two fit |
| 2.3.1 | "Close the Canvas logout tab" and "switch to the syllabus" use the real open tabs; "go back to Messages" opens it instead of quitting it |
| 2.3.2 | A question is answered, not acted on: "what clothes should I wear?" no longer turns on Dark mode |
| 2.3.3 | Plain questions go to the answering model, which sees what was just looked up: "what should I wear?" after the weather uses that weather |
| 2.3.4 | After "text Jordan" with no message, the next thing you say (within a minute) becomes the message, confirmed before sending |
| Windows 2.1.0 | Side-column chat bubbles, own task cursor, softer glow, no self-clicks, Check for updates |
| 2.4.0 | **Check for Updates** in the menu: downloads the new version from GitHub and restarts, only when asked |
| 2.4.1 | No pile of new tabs: "go to YouTube" switches to the YouTube tab you have, and searching a site you're on uses the same tab |
| 2.4.2 | A click that names a place goes there first: "click a Minecraft video on YouTube" works from any app, and picks a video about that |
| Windows 2.1.1 | Reuses the tab already on a site; clicks that name a site or browser go there first |
| 2.5.0 | "Play a ___ video" searches YouTube and plays the first result; "search ... and click the first video" does both steps |
| Windows 2.2.0 | "Play a ___ video", and "search ... and click the first video" does both steps |
| **2.5.1** | "Watch ... on YouTube" plays it instead of only searching; a long "click ... on YouTube" that matches no title searches and plays the first result |

Versioning rule: new feature +0.1.0, bug fix +0.0.1, big overhaul +1.0.0.
| Linux 1.0.0 | First Linux port, matching Windows 2.2.0: evdev keys, AT-SPI controls, Avalonia windows, install.sh, Check for Updates |
| 3.0.0 | One version number for all three: Mac, Windows and Linux are each 3.0.0 and match feature for feature (bar what each system allows) |
| 3.0.1 | Mac, Windows and Linux: "watch ... on YouTube" plays it; a long "click ... on YouTube" that matches no title searches and plays the first result |
| 3.1.0 | "Jarvis" works with or without "hey"; each call takes one request, so it no longer keeps listening afterwards |
| **3.2.0** | The 8B "Skills" choice is gone: every Mac uses Qwen3-VL 4B, as Windows and Linux do |
| Windows 3.2.1 | Updating closes Capsay, replaces its files and reopens it, so files in use no longer stop an update |
| 3.3.0 | "Graph 1 over x in Desmos" graphs it as maths; "Listening" shows as soon as the name is heard (Windows also keeps only the last five messages on screen) |
| **3.3.1** | In Desmos, "that" and "it" mean the last graph ("graph the absolute value of that", "... derivative of it") |
| Windows and Linux 3.3.2 | Saved settings load at startup; before, every restart reset them. Includes the 3.3.1 "that" graphing |
| 3.3.3 | "Pause the YouTube video" (and stop, resume) works, also from another app |
| 3.3.4 | "Go back", "go forward" and "hit the back arrow" work on all three; "clay a video" is read as "play a video", and "play a YouTube video" plays one |
| 3.3.5 | "Closed tab" closes the tab instead of asking to quit the browser |
| **3.3.6** | Polish: about 60 more everyday wordings work without the AI guessing ("open up", "take me back", "scroll to the top", "louder", "skip the ad", "go to the next tab") |
| **3.3.7** | Screen questions work when the screen is named last ("what are the definitions I need for the exam, based on my screen?"), PDFs are read from what is visible, and asking for definitions or explanations of things on screen gets a full answer. |
| **3.4.0** | Live words: while you talk to the AI, what you are saying appears in the chat as a faded bubble, updating about every second, instead of only at the end. |
| **3.5.0** | Choose your own Ollama models: the Mac has an "Ask AI model" picker next to "Action model" (Windows and Linux already had both). Left on Automatic, Ask AI uses the model picked for actions. |
| **3.5.1** | Windows and Linux: commands work with a Gemma model, whose steps Ollama returns as tool calls (the Mac already handled this). |
| **3.5.2** | Code check: Linux now really shows live words (3.4.0 missed it) and keeps the last five messages; live words can no longer cut off the next recording; the first-run download names the right model; on Windows and Linux a lone "actually" or "um" no longer reaches the AI, a corrected command answers past an open question in hands-free, and the model is warmed for commands. |
| **3.5.3** | Dictation: a correction with a hesitation before it ("three, uh, actually two") now keeps only the correction. |
| **4.0.0** | "Scratch that" removes what was just pasted (only if nothing was typed or clicked since); voice snippets ("my email" types your saved text); Settings suggests a model that fits your computer's memory or graphics card. |
| **4.0.1** | Faster, with no new features: simple questions about a long page start answering in about half the time (the parts that match are read first, and the whole page if the answer isn't there); about 125 MB less memory on Mac; shorter waits after opening apps and pages; faster word repair; screen reading in one pass on Windows and Linux; the second "Ask AI model" picker in Mac Settings is gone. |
| **4.0.2** | Fixed: a screen task could still click or type after you paused or stopped it, if the step was already under way. |
| **4.0.3** | Mac: during screen tasks the pointer goes back to where you left it after each click or scroll, as Windows and Linux already did. |
| **4.0.4** | Fixes found by running real requests: "open Gmail" opens Gmail, not Mail; "open my downloads folder" works; "skip the ad" no longer presses "Skip navigation"; "open YouTube and search for ..." searches; Mac screen tasks ignore the browser's own Back and address buttons. |
| **4.1.0** | A guided tour of every feature, with a box to practise dictation: it opens once on first launch and any time from the menu (Show Tour). |
| **4.2.0** | Send Feedback in the menu opens a form on GitHub, with optional screenshots or video. |
| **4.3.0** | Send Feedback is a window inside Capsay, with optional screenshots or video; it goes privately to the developer by email, only when Send is pressed. |
| **4.4.0** | Capsay says when a new update is available (checks at startup and daily) and installs it only if you agree. |
| **4.5.0** | Hotkeys can be changed in Settings: the key held to talk, and the key tapped twice for hands-free. |
| **4.6.0** | Can use an OpenAI-compatible AI server (LM Studio, llama.cpp) on this computer or home network instead of Ollama. |
| **5.0.0** | Milestone release bringing together feedback inside Capsay, new-update notices, remappable keys and local AI servers. |
| **5.0.1** | Settings on Mac is split into General, Dictation, Ask AI and Control tabs. |
| **5.1.0** | Offline by default; you can add your own AI, including an online service with your API key. Screen contents and memories stay private unless allowed; the key is kept in the system keychain; Test Connection button. Fixes copy and paste in Mac Settings. |
| **5.1.1** | Wording in the app and guides now matches offline by default with an optional online AI. |
| **5.1.2** | The Mac tour explains each permission before asking for it. |
| **5.1.3** | "Summarize the article" covers the whole page, not only what is on screen. |
| **5.1.4** | Shift + Caps Lock works when the two are pressed up to half a second apart; Desmos graphing understands mishearings of "Desmos". |
| **5.1.5** | After graphing, the chat shows the formula as readable math. |
| **5.1.6** | Adding to a cart presses the matching Add to cart button instead of getting stuck on a recent search. |
| **5.1.7** | Desmos graphs integrals, and understands "the original function". |
| **5.2.0** | Rewrite selected text by voice (grammar, tone, length, translation), translate pages, days until a date, and Save as PDF. |
| **5.2.1** | Other AI server fixes: errors and thinking-only replies are explained, tool calls work, local servers warm up, and Capsay asks which model to use when several are listed. |
| **6.0.0** | Mac: choose Speed (Qwen3-VL 4B, the default, unchanged) or Performance (Qwen 3.5 4B) in Settings. Performance picks the right action more often, uses Ollama's tool calling, never deletes files, doesn't type details nobody gave it, and finds and opens files by name, type, folder or day. The bar shown during a screen task names the task and the step. |
| **6.1.0** | Performance comes to Windows and Linux, with file finding and the task and step in the bar. With Performance, screen tasks get stuck less: they open the app the job names, stop repeating clicks that do nothing, clear Calculator before a new sum, and don't report a number the screen never showed. Mac: "make the screen brighter" and "brightness 60%" work without Siri, and quitting no longer crashes. Both models skip YouTube's ads when picking a video. |
| **6.1.1** | Windows and Linux: Performance's answers are closer to the Mac's. "Read this to me" looks at the screen, "open my downloads folder" opens the folder, and questions counted from today's date are looked up. |
| **6.2.0** | The screen-task fixes made for Performance now help Speed too: it starts in the app you named, finishes both parts of a request, types whole sums and presses Return to search. Capsay always asks before pressing Get or Install in an app store. New beta: talk during tasks to change the job or line up the next one, with the volume lowered while you speak. |
| **6.3.0** | Windows and Linux: an Install Ollama button when the AI chat needs it. On Windows, Capsay downloads Ollama's own installer, checks its checksum and signature, and opens it. On Linux, the button opens Ollama's page with the install command. The Mac download already includes Ollama. |
| **6.4.0** | Tap Caps Lock twice for hands-free dictation: just talk, and each sentence is typed where the cursor is, with no AI chat and no commands. Tap it twice again to stop; it also stops after 2 quiet minutes. Jobs on screen can graph formulas and their derivatives in Desmos and take a screenshot when asked (Mac: saved to the Desktop, and it can be texted to a person you name, always asking first; Windows and Linux: saved in Pictures, under Screenshots). A job no longer stops because a website was mistaken for an app. Follow-ups work after any request: "make it 10", "no, Kendrick" or "what about New York" is understood as the whole request it stands for, and a changed timer, reminder or event replaces the old one. The last graph can be changed the same way ("make it radius 4", "move it up 3"). Holding the talk key during a job now changes the job itself, keeping the finished steps that still apply. While hands-free listens through the speakers, the music app is turned down (Mac: Spotify and Apple Music), and it goes back up afterwards. |
| **6.4.1** | Jobs that look something up on a long web page now work: Capsay searches the whole page for the answer instead of reading a little of each screenful, and scrolling twice no longer counts as being stuck. On Speed, a job it can't do ends with "I can't do that one on Speed" and suggests Performance, and before it says a job is done, Capsay checks that it really happened. |
| **6.4.2** | Fewer wrong guesses. "Open my messages with Sam" opens that chat instead of searching your files. When Capsay has no ready-made command for something, it now does the job on the screen instead of picking the nearest one (asking to rename a file used to save a note). Misheard words no longer change a running job. Reminders can repeat ("every Monday at 8"). Calendar questions understand weekends, next week and "when is my dentist appointment". Holidays and time sums are worked out, not guessed. Speed can find your files. Both modes check that a job really happened before saying it is done. If Ollama stops answering, Capsay reloads the model by itself. Say "stop listening" to turn hands-free off. Looking things up got better: Capsay opens the site you name, uses that site's own search on ones it knows, waits for the page before reading it, and answers questions like "how much does a blue whale weigh? look it up". It no longer presses Save, Like or Follow buttons while looking something up unless you ask. It types plain sums into Calculator whole, looks words up in the dictionary before explaining them, and leaves macOS notices alone. |
| **6.5.0** | Safety rules now cover every model, including your own: nothing made up is typed into a form, no unasked Save, Follow or Subscribe is clicked without asking ("Allow once"), no number the screen doesn't show is reported as checked, a file's or folder's name is never typed over, and the browser's own settings are left alone. When a page doesn't have what you asked for, Capsay says so instead of scrolling on or wandering off to other sites. Each part of a job can read the page, and a hand-opened Messages or Desmos goes to Capsay's own send or graph step. |
| **6.6.0** | "I am human" checks are a quick handoff: Capsay pauses, brings the page forward, and carries on once you have done the check. Likes, follows, subscriptions and votes are never pressed in a browser unless you ask. Questions like "on Wikipedia, how many..." get an answer instead of "the page is open", counts are found more reliably, and Capsay no longer says "the page doesn't say" after one scroll. Named sites such as IMDb and Allrecipes use their own search. On the Mac, fixed a crash when nothing on the screen could be clicked, and a list typed into a Save window no longer saves a file by itself. |
| **6.4.3** | Capsay no longer types stand-in words like "YOUR EMAIL HERE" into a form when it is missing a detail. It tells you what is missing instead. |
