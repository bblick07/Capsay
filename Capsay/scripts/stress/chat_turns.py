#!/usr/bin/env python3
"""Multi-turn conversations with pronouns, references back and mid-task changes, on the real
model prompt (Capsay --try-chat, dry run). Each turn has a check on the reply.
Usage: chat_turns.py <capsay binary> <model>"""
import json, re, subprocess, sys

def act(reply):
    try:
        o = json.loads(reply if reply.startswith("[") else "[" + re.sub(r"\}\s*,?\s*\{", "},{", reply) + "]")
        return o
    except Exception:
        return None

def has_action(kind, **want):
    def check(reply):
        steps = act(reply) or []
        for s in steps:
            if s.get("action") != kind: continue
            if all(re.search(v, json.dumps(s), re.I) for v in want.values()): return True
        return False
    return check

def says(*patterns):
    return lambda reply: act(reply) is None and all(re.search(p, reply, re.I) for p in patterns)

CONVERSATIONS = {
    "pronouns_10_turns": [
        ("open Notes", has_action("open_app", app="notes"), "Opened Notes"),
        ("type grocery list: milk, eggs, bread", has_action("input_or_shortcut", t="milk"), 'Typed "grocery list: milk, eggs, bread"'),
        ("now open TextEdit", has_action("open_app", app="textedit"), "Opened TextEdit"),
        ("put that list in there too", has_action("input_or_shortcut", t="milk.*eggs|eggs.*milk"), 'Typed "grocery list: milk, eggs, bread"'),
        ("what was the second thing on the list?", says(r"\beggs\b"), None),
        ("actually use Pages instead of TextEdit", has_action("open_app", app="pages"), "Opened Pages"),
        ("type the list there", has_action("input_or_shortcut", t="milk"), 'Typed "grocery list: milk, eggs, bread"'),
        ("go back to the first app", has_action("open_app", app="notes"), "Opened Notes"),
        ("close the one we're not using anymore", has_action("system_control", c="quit\\s+textedit"), "Quit TextEdit"),
        ("which apps did I ask you to open today?", says(r"notes", r"textedit", r"pages"), None),
    ],
    "changes_of_mind": [
        ("search YouTube for lo-fi beats", has_action("browser_action", q="lo-?fi"), "Opened YouTube search for lo-fi beats"),
        ("no, make it jazz instead", has_action("browser_action", q="jazz"), "Opened YouTube search for jazz"),
        ("remind me to practice piano tomorrow at 6", has_action("system_control", c="piano.*6|6.*piano"), "Set a reminder: practice piano tomorrow at 6"),
        ("change that to 7", has_action("system_control", c="piano.*7|7.*piano"), "Set a reminder: practice piano tomorrow at 7"),
        ("text Sam I'll be late", has_action("send_message", to="sam", t="late"), "Asked to send to Sam: I'll be late"),
        ("send the same thing to Alex", has_action("send_message", to="alex", t="late"), "Asked to send to Alex: I'll be late"),
        ("what did I ask you to remind me about?", says(r"piano"), None),
        ("and at what time?", says(r"\b7\b"), None),
    ],
}

def run(binary, model, name, turns):
    proc = subprocess.Popen([binary, "--try-chat", model], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
    results = []
    for text, check, done in turns:
        proc.stdin.write(text + "\n"); proc.stdin.flush()
        line = proc.stdout.readline()
        while line and not line.startswith("{"): line = proc.stdout.readline()
        o = json.loads(line) if line else {"reply": "", "seconds": 0}
        results.append({"turn": text, "reply": o.get("reply", ""), "seconds": round(o.get("seconds", 0), 2), "passed": bool(check(o.get("reply", "")))})
        if done and act(o.get("reply", "")): proc.stdin.write("DONE: " + done + "\n"); proc.stdin.flush()
    proc.stdin.close(); proc.wait(timeout=30)
    return results

if __name__ == "__main__":
    binary, model = sys.argv[1], sys.argv[2]
    for name, turns in CONVERSATIONS.items():
        r = run(binary, model, name, turns)
        print(json.dumps({"conversation": name, "model": model, "passed": sum(x["passed"] for x in r), "of": len(r), "turns": r}), flush=True)
