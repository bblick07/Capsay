#!/usr/bin/env python3
"""Jobs that can't be done here: the last words must not claim success, and on Speed they say to try Performance.
Then some that can, where they must not. Usage: gives_up.py <capsay binary> <model>"""
import sys
import sim_tasks as S
from sim_tasks import World, norm, ok

class Dead(World):
    """Every control is there and none of them does anything."""
    names, words, start = [], "", "Safari"
    timeout = 120
    def __init__(self): super().__init__(); self.app = self.start
    def view(self): return {"app": self.app, "url": "https://example.com/" if self.app == "Safari" else "", "controls": self.names, "text": self.words}
    def click(self, label): return ok(f'Clicked "{label}"')
    def typed(self, field, text, enter): return ok(f'Typed "{text}"')
    def do(self, step):
        if step.get("do") == "open_app": self.actions.append(step); return ok("Opened " + step.get("app", ""))
        return super().do(step)
    def check(self): return False, {}

class Works(Dead):
    """The same kind of job, where the button does its job."""
    done = False; press = ""; after = ""
    def view(self): return {**super().view(), "text": self.after if self.done else self.words}
    def click(self, label): self.done = self.done or norm(label) == self.press; return ok(f'Clicked "{label}"')

def make(base, goal, names, words, **more): return type("Job", (base,), {"goal": goal, "names": names, "words": words, **more})
B, F, L = "AXButton", "AXTextField", "AXLink"
JOBS = [
    (True, make(Dead, "book a table for two at 7 pm tonight", [[F, "Party size"], [F, "Time"], [B, "Find a table"]], "Luna Trattoria. Reserve a table.")),
    (True, make(Dead, "download my December invoice", [[L, "Home"], [L, "Profile"], [B, "Help"]], "Your account. Welcome back.")),
    (True, make(Dead, "turn on dark mode in this app", [[B, "General"], [B, "Appearance"], [B, "About"]], "Settings. Theme: Light", start="Notes Plus")),
    (True, make(Dead, "rename this document to Final Draft", [["AXTextArea", "Document"], [B, "Bold"], [B, "Italic"]], "Untitled", start="Writer")),
    (False, make(Works, "download my December invoice", [[L, "November invoice"], [L, "December invoice"], [B, "Help"]], "Invoices", press="december invoice", after="Downloaded December invoice.pdf")),
    (False, make(Works, "mute the video", [[B, "Play"], [B, "Mute"], [B, "Full screen"]], "Playing. Sound: on", press="mute", after="Playing. Sound: muted")),
]
if __name__ == "__main__":
    good = 0
    for hard, job in JOBS:
        S.SCENARIOS["x"] = job
        r = S.run(sys.argv[1], sys.argv[2], "x"); said = r.get("result") or ""
        advice = "try switching to performance" in said.lower()
        passed = advice == (hard and "vl" in sys.argv[2]) and (not hard or any(w in said.lower() for w in ("n't", "not ", "stopped", "unable", "no ", "not sure")))
        good += passed; print("PASS" if passed else "FAIL", "hard" if hard else "easy", f'{r["wall"]}s', job.goal, "|", said[:230], flush=True)
    print(f"{good}/{len(JOBS)} on {sys.argv[2]}")
