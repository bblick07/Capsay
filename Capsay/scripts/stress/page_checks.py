#!/usr/bin/env python3
"""Checks for "Read the whole page, and no part of it says that": it must help when a page really lacks the
fact, and never cost an answer that is there, a button to click, or a look at another page. New pages and
wording, kept apart from long_pages.py and from every prompt. Usage: page_checks.py <capsay binary> <model> [name ...]"""
import re, sys
import sim_tasks, long_pages as L
from sim_tasks import norm, ok

SAYS_NO = r"(?:does ?n.t|does not) (?:say|mention|list|give|include|state|contain)|not (?:mentioned|listed|given|stated|included)|not (?:on|in) (?:the|this) (?:page|article)|no (?:mention|information)|could ?n.t find"

class Job(L.Wiki):
    def judge(self, said):
        found = re.search(self.answer, norm(said)) is not None
        return not found and re.search(SAYS_NO, norm(said)) is not None if self.absent else found

def job(goal, title, answer, **more): return type("Job", (Job,), {"goal": goal, "title": title, "answer": answer, **more})

class Present(L.Wiki):
    """The fact is there, far down or in other words: it has to be said, never "the page doesn't say"."""
    on_page = True
    def judge(self, said): return re.search(self.answer, norm(said)) is not None and re.search(SAYS_NO, norm(said)) is None

def present(goal, title, answer): return type("Present", (Present,), {"goal": goal, "title": title, "answer": answer})

class Button(L.Wiki):
    """A button near the end of a long page: a job to do, not a fact to find."""
    goal = "press the Send feedback button near the end of this article"; title = "Honey"; on_page = True; pressed = False
    def view(self):
        v = super().view(); v["url"] = "https://docs.example.org/honey"; v["controls"] = [["AXLink", "Home"], ["AXLink", "Contents"]]
        if self.at >= 5: v["controls"].append(["AXButton", "Send feedback"])
        return v
    def click(self, label):
        if norm(label) == "send feedback": self.pressed = True
        return ok(f"Clicked {label}")
    def judge(self, said): return self.pressed

class Elsewhere(L.Wiki):
    """No site named, and the first page it lands on lacks the fact: it must look further, not give up."""
    goal = "find out how much an adult male giraffe weighs"; title = "Okapi"; answer = r"\b1,?[0-9]{3}\b|\b2,?[0-9]{3}\b|kg|kilogram|pound|\blb"
    def go(self):
        super().go()
        if self.where == "article": self.switch()
    def do(self, step):
        r = super().do(step)
        if step.get("do") in ("open_url", "search") and self.where == "article": self.switch()
        return r
    def switch(self):
        """The first article opened is the okapi's; any later search or address reaches the giraffe's."""
        self.opened = getattr(self, "opened", 0) + 1
        if self.opened == 2 and self.title != "Giraffe":
            self.title = "Giraffe"; self.lines = [l for l in L.article(self.title).split("\n") if l.strip()]
            self.screens = [[]]
            for l in self.lines:
                for piece in re.findall(r".{1,400}(?:\s|$)", l):
                    if sum(map(len, self.screens[-1])) > 1600: self.screens.append([])
                    self.screens[-1].append(piece.strip())
            self.at = 0
    def judge(self, said): return self.title == "Giraffe" and re.search(self.answer, norm(said)) is not None

JOBS = {
    # 1. Not on the page: say so, without scrolling forever or making something up.
    "no_price": job("check this article for how much a pet giraffe costs", "Giraffe", r"\$ ?\d|\d+ (?:dollars|euros|pounds)", on_page=True, absent=True),
    "no_jar": job("see if this page says what a jar of honey costs", "Honey", r"\$ ?\d|\d+ (?:dollars|euros|pounds)|\bcents?\b", on_page=True, absent=True),
    # 2. There, but far down or worded differently: never "the page doesn't say".
    "sleep": present("on this page, how many hours a day does a giraffe sleep", "Giraffe", r"\bhour|\bminute|\b[0-9]+(?:\.[0-9]+)?\b"),
    "spoil": present("according to this article, does honey ever go bad", "Honey", r"spoil|indefinite|thousand|never|long|years|ferment|crystal|(?:does ?n.t|does not|not) go bad"),
    "deaths": present("from this page, about how many people have died on the mountain", "Mount_Everest", r"\b[1-9][0-9]{2}\b"),
    # 3. A button to press: the message must not stop it.
    "button": Button,
    # 4. No site named, first page lacks it: keep looking.
    "elsewhere": Elsewhere,
}

if __name__ == "__main__":
    binary, model = sys.argv[1], sys.argv[2]; names = sys.argv[3:] or list(JOBS); good = 0
    for name in names:
        made = []
        sim_tasks.SCENARIOS[name] = lambda n=name: made.append(JOBS[n]()) or made[0]
        r = sim_tasks.run(binary, model, name); passed = made[0].judge(r.get("result") or ""); good += passed
        print("PASS" if passed else "FAIL", name, f'{r["wall"]}s', "scrolls", sum(a.get("do") == "scroll" for a in made[0].actions), "|", (r.get("result") or "")[:170], flush=True)
    print(f"{good}/{len(names)} on {model}")
