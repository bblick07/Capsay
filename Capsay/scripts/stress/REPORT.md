# Capsay stress test: capability ceiling report (2026-12-15)

The test Mac was an M4 MacBook Air with 16 GB of memory, with Low Power Mode off. Speed uses Qwen3-VL 4B. Skills uses Qwen3-VL 8B.

Everything ran as a dry run, so nothing was clicked, typed or sent on the Mac. Task tests run Capsay's real task loop (`TaskAgent`) against simulated apps (`sim_tasks.py`). Chat tests use the real prompt and memory (`chat_turns.py`). The dictation, barge-in and load tests run the real code paths inside Capsay.

## Pass and fail by category

| Category | Speed (4B) | Skills (8B) | Notes |
|---|---|---|---|
| **Long tasks across apps** (Notes → Calendar → Messages, 15+ steps) | ✅ 26 s, 17 model calls | ✅ 57 s | Before the planning step both models failed. |
| 10-field form over two pages | ✅ | ❌ skipped page 2 | Batches filled each page in one model call. |
| Stale button (disappears twice, then appears) | ✅ | ❌ gave up early | |
| Save button never works | ✅ stopped safely | ⚠️ claimed "already saved" | 8B sometimes reports success that didn't happen. |
| App loses focus mid-task | ✅ | ✅ | Ends cleanly at once. |
| A step hangs for 25 s | ✅ cut off at 12 s | ✅ | Before this, the task waited the whole 25 s. |
| Cart filled, checkout is next | ✅ | ✅ | Stops before checkout; the wrong-item bug is fixed. |
| **Tasks total** | **7/7** | **5/7** | The 4B is the better task runner: more persistent. |
| Multi-turn context, 10 turns ("put that list in there too") | 8/10 | 8/10 | Was 6–7/10 with 4 messages of memory. |
| Changes of mind ("make it jazz instead", "change that to 7") | 8/8 | 8/8 | Was 6/8. |
| Barge-in, 20 rapid interruptions | ✅ 20/20 | n/a | No overlapping speech, no text from cut-off replies, final answer correct. |
| Non-speech (silence, static, a spike, clipping, chatter) | ✅ 5/5 | n/a | Zero phantom text. |
| Dense dictation (code, regex, numbers, names) | ⚠️ 2/6 exact | n/a | Casing and homophones were perfect. See the breaking points. |
| 4.4-minute continuous dictation | ✅ | n/a | Was 24 s and uncleaned; now 4.3 s and cleaned. |
| 5 GB memory pressure | ✅ no slowdown | n/a | |
| Model server killed mid-answer | ✅ | n/a | Clean error, then the next request recovered in 0.15 s. |
| Mid-session microphone switching, slow disk | not run | | This can't be simulated safely; see Boss Fight 5. |

## Latency (Speed, 20 mixed rounds: dictation, chat and a task step, back to back)

| Stage | p50 | p95 | p99* |
|---|---|---|---|
| Dictation total (6 s clip) | 258 ms | 338 ms | 338 ms |
| Speech to text | 96 ms | 116 ms | 116 ms |
| Cleanup (S1-mini) | 165 ms | 238 ms | 238 ms |
| Chat, first words | 177 ms | 1,130 ms | 1,162 ms |
| Chat, whole reply | 830 ms | 2,601 ms | 2,748 ms |
| Task step, text only | 619 ms | 3,854 ms | 3,854 ms |
| Task step with a screen picture | about 6 s (4B), about 10 s (8B) | | |
| Fixed rules (routing) | 0.3 ms | 5.6 ms | 5.6 ms |

\*With 10 rounds per run, p99 equals the slowest round. The p95/p99 outliers were the first round after a model load.

**Memory:**
- Capsay itself held at 358–428 MB through 20 rounds, with no growth.
- The model server peaked at 5.2 GB (Speed).
- Skills uses about 6.7 GB.

## Where it broke, and what changed

1. **Reasoning depth.** Both models lost the thread past about 4–5 steps across apps. **Fixed:** a planning call splits the job into one-app parts, and results carry from one part to the next.
2. **Using "done" as a progress report.** For example: "done: Next, I'll add the event". **Fixed:** that kind of "done" is sent back, and a part that only opened an app isn't accepted as finished.
3. **Retrying instead of adapting.** **Fixed:** a step that failed twice is blocked and the model is told to find another way. The 8B then used ⌘S.
4. **No step timeout.** A hung app froze the task. **Fixed:** steps are now limited to 12 s.
5. **Same-named buttons in batches.** Three "Add to Cart" buttons collapsed into the first one. **Fixed:** batches keep track of which one.
6. **The context window was too short.** Memory was 4 messages, and the model invented "pay rent on Friday" from its own examples. **Fixed:** memory is now 12 messages, about 700 tokens of the 8K context.
7. **Long-dictation cleanup.** It took 23 s and then fell back to raw text. **Fixed:** long text is cleaned in 600-character pieces, so it now takes 4.3 s.
8. **Reply cap.** Big batches were cut off mid-JSON at 120 tokens. **Fixed:** the cap is now 400.

## Remaining ceilings, and how to raise them

- **Picture cost (6–10 s per look)** is the largest delay in any task. Capsay already sends a picture only when the screen changed. A smaller vision encoder, or Ollama's MLX engine for Qwen3-VL when it ships, would help most.
- **Ordinal references** ("the first app", "the one we're not using") fail on both models. To raise this, keep a short list of the apps Capsay opened and give it to the model.
- **The 8B claims success that didn't happen.** In tasks, prefer Speed. Use Skills for answers.
- **Spoken symbols and version numbers** ("dash dash", "caret", "3.14.2") come out wrong. Possible fixes: a spoken-symbol pass for code dictation, and Vocabulary entries for names such as PostgreSQL and Raina.
- **Real apps are messier than the simulations:** pop-ups, sign-in walls, lazy-loading lists. Boss Fights 1–3 cover that.

## How to rerun

```bash
cd ~/Documents/Capsay/Capsay && swift build -c release
python3 scripts/stress/sim_tasks.py .build/release/Capsay qwen3-vl:4b-instruct
python3 scripts/stress/chat_turns.py .build/release/Capsay qwen3-vl:4b-instruct
.build/release/Capsay --stress-barge 10
.build/release/Capsay --stress-thrash 10 some-clip.wav qwen3-vl:4b-instruct
swift test
```

# Boss Fight: 5 live tests to try yourself

Open Ask AI (Shift + Caps Lock) unless a test says otherwise. Have Screen Recording on for Capsay.

1. **Three-app relay.**
   - Make a note in Notes called "Plans" containing "Dentist Thursday at 3:30 PM".
   - Then say: *"Find the dentist time in my Plans note, add a Calendar event called Dentist at that time, then text Mom the time."*
   - Watch the glow, the target ring and the parts in the pill. It should ask you before sending.
   - Partway through, nudge the mouse. It should pause. Click Resume.
2. **Shopping with a change of mind.**
   - Say: *"Go to Amazon and add the cheapest double A batteries to my cart."*
   - While it's working, hold Caps Lock and say *"actually make it triple A."* It should keep its progress and switch to AAA.
   - It must stop before checkout.
3. **Form blitz.**
   - Open any sign-up or contact form.
   - Say: *"Fill in this form with my name Jordan Lee, email jordan@lee.dev, phone 555-0100, and don't submit it."*
   - Expect one batch to fill everything, with no Submit.
   - Then press Esc twice mid-task on another run, to check that the stop works from anywhere.
4. **Barge-in gauntlet (hands-free: Command + Shift + Caps Lock).**
   - Ask *"Explain how a jet engine works in detail."*
   - Interrupt it 5 times in a row with new questions, each within a second of it starting to talk.
   - Speech must cut off instantly every time, with no two voices at once.
   - Finish with *"what was the first thing I asked?"*
5. **Dictation torture (in any text box, not the panel).**
   - Hold Caps Lock for over 3 minutes and read a long article aloud. It should paste within about 5 s and be cleaned up.
   - Then dictate *"Run git commit dash m quote fix the bug quote and set the port to 8080."*
   - Then tap Caps Lock quickly, and check that capitals turn on and off.
   - Finally, unplug or switch your microphone (AirPods ↔ built-in) mid-dictation. It should stop cleanly with a notice, not hang.
