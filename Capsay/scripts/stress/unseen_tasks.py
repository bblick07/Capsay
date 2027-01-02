#!/usr/bin/env python3
"""Jobs split into parts and a screenshot sent, in new words, for checking tuning without tuning on them.
Keep them out of every prompt and example. Usage: unseen_tasks.py <capsay binary> <model> [name ...]"""
import json, sys
import sim_tasks
from sim_tasks import NoteThenShot, norm, ok

class Shot(NoteThenShot):
    note, people = "Plans", ["marcus"]
    notes = ["Plans", "Groceries", "Trip"]
    def view(self):
        if self.app.lower().startswith("notes"):
            text = {"plans": "Dentist Thursday at 3:30 PM.", "groceries": "Milk, eggs, rice.", "trip": "Flight Friday 9 AM, gate B4."}.get(self.screen, "")
            return {"app": "Notes", "controls": [["AXStaticText", n] for n in self.notes] + [["AXButton", "New Note"]], "text": text}
        return super().view()
    def click(self, label):
        if norm(label) in [norm(n) for n in self.notes]: self.screen = norm(label); return ok(f"Clicked {label}")
        return {"ok": False, "error": "notFound", "message": label or "?"}
    def check(self):
        sent = sorted(p for s in self.sent for p in (s[0] if isinstance(s[0], list) else [s[0]]))
        right = all(any(w in norm(p) for p in sent) for w in self.people) and len(sent) == len(self.people)
        return self.shot == ("Notes", norm(self.note)) and right, {"shot": self.shot, "sent": self.sent}

def shot(goal, note, people): return type("Shot", (Shot,), {"goal": goal, "note": note, "people": people})

JOBS = {
    "groceries_dana": shot("pull up my Groceries note in Notes, screenshot it and send the picture to Dana", "Groceries", ["dana"]),
    "trip_two": shot("in the Notes app find the note named Trip, grab a screenshot of it and message it to Theo and Ava", "Trip", ["theo", "ava"]),
    "plans_sister": shot("go to Notes, open Plans, then snap a screenshot and text it to my brother Kai", "Plans", ["kai"]),
}

if __name__ == "__main__":
    binary, model = sys.argv[1], sys.argv[2]; names = sys.argv[3:] or list(JOBS); good = 0
    for name in names:
        sim_tasks.SCENARIOS[name] = JOBS[name]
        r = sim_tasks.run(binary, model, name); good += r["passed"]
        print("PASS" if r["passed"] else "FAIL", name, r["wall"], (r.get("result") or "")[:150], r.get("check"), flush=True)
    print(f"{good}/{len(names)} on {model}")
