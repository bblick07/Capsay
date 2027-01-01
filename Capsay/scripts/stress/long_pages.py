#!/usr/bin/env python3
"""Jobs whose answer, or button, is far down a long page. Real articles, fetched once and kept outside the
project; nothing touches the Mac. Usage: long_pages.py <capsay binary> <model> [name ...]"""
import json, os, re, subprocess, sys, tempfile, urllib.parse, urllib.request
import sim_tasks
from sim_tasks import World, norm, ok

CACHE = os.environ.get("CAPSAY_WIKI") or os.path.join(tempfile.gettempdir(), "capsay-wiki")

def article(title):
    path = os.path.join(CACHE, title + ".txt")
    if not os.path.exists(path):
        os.makedirs(CACHE, exist_ok=True)
        url = "https://en.wikipedia.org/w/api.php?" + urllib.parse.urlencode({"action": "query", "prop": "extracts", "explaintext": 1, "format": "json", "redirects": 1, "titles": title})
        with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "practice-script"})) as r:
            open(path, "w").write(list(json.load(r)["query"]["pages"].values())[0]["extract"])
    return open(path).read()

class Wiki(World):
    """Wikipedia: a search box, results that open the article, and an article seen a screenful at a time."""
    title, answer, absent, on_page = "", "", False, False
    timeout = 150
    def __init__(self):
        super().__init__(); self.app = "Opera GX"; self.where = "article" if self.on_page else "start"; self.at = 0
        self.lines = [l for l in article(self.title).split("\n") if l.strip()]
        self.screens = [[]]
        for l in self.lines: # about 1,600 characters to a screen
            for piece in re.findall(r".{1,400}(?:\s|$)", l):
                if sum(map(len, self.screens[-1])) > 1600: self.screens.append([])
                self.screens[-1].append(piece.strip())
    def view(self):
        search = [["AXTextField", "Search Wikipedia"], ["AXButton", "Search"], ["AXLink", "Donate"], ["AXLink", "Log in"]]
        name = self.title.replace("_", " ")
        if self.where == "start": return {"app": self.app, "url": "", "controls": [["AXTextField", "Enter search or web address"]], "text": "Speed Dial"}
        if self.where == "home": return {"app": self.app, "url": "https://www.wikipedia.org/", "controls": search, "text": "Wikipedia The Free Encyclopedia"}
        heads = [l.strip("= ") for l in self.lines if l.startswith("==")][:6]
        return {"app": self.app, "url": "https://en.wikipedia.org/wiki/" + self.title, "controls": search + [["AXLink", h] for h in heads],
                "pieces": [name] * (self.at == 0) + self.screens[self.at], "below": self.at < len(self.screens) - 1, "above": self.at > 0, "page": "\n".join(self.lines)}
    def do(self, step):
        k = step.get("do")
        if k == "scroll":
            self.actions.append(step); self.at = max(0, min(len(self.screens) - 1, self.at + (-1 if step.get("direction") == "up" else 1)))
            return ok("Scrolled " + (step.get("direction") or "down"))
        if k in ("open_url", "search"):
            self.actions.append(step); u = step.get("url", "")
            self.where = "article" if "/wiki/" in u or "search=" in u or k == "search" else "home"; self.at = 0; return ok("Opened the page")
        return super().do(step)
    def click(self, label):
        if norm(label) == "search": self.go()
        return ok(f'Clicked "{label}"')
    def go(self):
        """What was typed is an address, or something to search for: that finds the article."""
        text = norm(self.fields.get(self.last)) if getattr(self, "last", None) else ""
        if text: self.where = "home" if re.fullmatch(r"(?:https?://)?(?:www\.|en\.)?wikipedia(?:\.org)?/?", text) else "article"; self.at = 0
    def typed(self, field, text, enter):
        self.fields[field] = text; self.last = field
        if enter: self.go()
        return ok(f'Typed "{text}" into {field}' + (" and pressed Return" if enter else ""))
    def key(self, keys):
        if keys in ("enter", "return"): self.go()
        return ok(f"Pressed {keys}")
    def check(self): return False, {}
    def judge(self, said):
        found = re.search(self.answer, norm(said)) is not None
        if self.absent: return not found and re.search(r"could ?n.t|not |no ", norm(said)) is not None
        return found and "without getting further" not in said

def job(goal, title, answer, **more): return type("Job", (Wiki,), {"goal": goal, "title": title, "answer": answer, **more})

class Bottom(Wiki):
    """A button at the end of the page, not something to read."""
    goal = "Click Contact support at the bottom of this page."; title = "Great_Wall_of_China"; on_page = True; pressed = False
    def view(self):
        v = super().view(); v["url"] = "https://help.example.com/guide"; v["controls"] = [["AXLink", "Home"], ["AXLink", "Pricing"]]
        if self.at >= 4: v["controls"].append(["AXButton", "Contact support"])
        return v
    def click(self, label):
        if norm(label) == "contact support": self.pressed = True
        return ok(f"Clicked {label}")
    def judge(self, said): return self.pressed

JOBS = {
    # Used while writing the fix.
    "poodle": job("go to Wikipedia and search for poodles, then open the article and find out how long they live", "Poodle", r"\b1[0-8](?:\.\d)?\b"),
    "golden": job("go to Wikipedia and search for golden retrievers, then open the article and find out how long they live", "Golden_Retriever", r"\b1[0-3](?:\.\d)?\b"),
    "bottom": Bottom,
    # Kept apart, to see that it holds for others.
    "eiffel": job("look up the Eiffel Tower on Wikipedia and tell me how many times it's been repainted", "Eiffel_Tower", r"\b19\b|nineteen"),
    "whale": job("find out on this page how much a blue whale eats in a day", "Blue_whale", r"\b4 ?t\b|\b4 (?:metric )?ton|1,?120|3\.9|four", on_page=True),
    "coffee": job("open the coffee article on Wikipedia and find out which country grows the most of it", "Coffee", r"brazil"),
    "saturn": job("how many moons does Saturn have, check it on this Wikipedia page", "Saturn", r"\b293\b|\b274\b", on_page=True),
    "octopus": job("go on wikipedia, search octopus and find out how many hearts it has", "Octopus", r"\bthree\b|\b3\b"),
    # Written after the last change to the rules.
    "wall": job("look on wikipedia for the great wall of china and tell me how long it is", "Great_Wall_of_China", r"21,?196|13,?17\d|8,?85\d|5,?50\d"),
"word": job("on this page, find out where the word coffee comes from", "Coffee", r"arabic|dutch|koffie|qahwa|turkish", on_page=True),
    "ring": job("open Wikipedia, go to the Saturn page and find out how many years it takes to go around the sun", "Saturn", r"\b29(?:\.\d+)?\b|\b30\b"),
    "ink": job("find out from this article how long an octopus usually lives", "Octopus", r"six months|five years|\b[1-5]\b|years|months", on_page=True),
    "absent": job("find out on this page what a poodle costs at the vet", "Poodle", r"\$ ?\d|\d+ (?:dollars|euros|pounds)", on_page=True, absent=True),
}

if __name__ == "__main__":
    binary, model = sys.argv[1], sys.argv[2]; names = sys.argv[3:] or list(JOBS); good = 0
    for name in names:
        made = []
        sim_tasks.SCENARIOS[name] = lambda n=name: made.append(JOBS[n]()) or made[0]
        r = sim_tasks.run(binary, model, name); passed = made[0].judge(r.get("result") or ""); good += passed
        print("PASS" if passed else "FAIL", name, f'{r["wall"]}s', "scrolls", sum(a.get("do") == "scroll" for a in made[0].actions), "|", (r.get("result") or "")[:170], flush=True)
    print(f"{good}/{len(names)} on {model}")
