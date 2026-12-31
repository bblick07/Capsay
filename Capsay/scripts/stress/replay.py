"""Requests as people say them, on the pretend Desmos: replay.py <binary> <model> [set]. Never touches the real screen."""
import sys, os, json, re
sys.path.insert(0, os.path.dirname(__file__))
import sim_tasks as S
Q = "y = 3x^2 - 8x + 2"
# (set, request, formula graphed before, said before, graphs wanted: f / d, takes a picture, sent to)
CASES = [
    ("real", "graph y equals 3x squared minus 8x plus 2 in Desmos. also graph its derivative. then take a screenshot and send it to Jordandelanie", "", "", "fd", True, "jordandelanie"),
    ("real", "graph, its derivative", Q, "", "d", False, ""),
    ("real", "send that screenshot to Jordan Delanie", Q, "", "", False, "jordan delanie"),
    ("new", "yo can you put y equals 3x squared minus 8x plus 2 on a desmos graph with the derivative too and then text Jake a screenshot", "", "", "fd", True, "jake"),
    ("new", "now graph the derivative of that and send a screenshot to my brother Leo", Q, "", "d", True, "leo"),
    ("new", "take a screenshot and send it to him", Q, "text Jordan I finished the homework", "", True, "jordan"),
    ("new", "ok take a screenshot of the graph and share it with Priya and Marcus", Q, "", "", True, "priya marcus"),
    ("new", "graph 3x squared minus 8x plus 2 and also x cubed on desmos", "", "", "f3", False, ""),
    ("new", "add the derivative please and grab a screenshot", Q, "", "d", True, ""),
    # Written before the second round of fixes was run, and not tuned on.
    ("fresh", "hey can you graph 3x squared minus 8x plus 2 for me and its derivative and send a pic of the screen to Jake", "", "", "fd", True, "jake"),
    ("fresh", "open up desmos, plot y equals 3x squared minus 8x plus 2, show the derivative, take a screenshot and text it to my friend Omar", "", "", "fd", True, "omar"),
    ("fresh", "text that screenshot to Dana Whitfield please", Q, "", "", False, "dana whitfield"),
    ("fresh", "I need you to take a screenshot and message it to Theo and Rosa", "", "", "", True, "rosa theo"),
    ("fresh", "could you graph the derivative of 3x squared minus 8x plus 2 in desmos and screenshot it", "", "", "d", True, ""),
    ("fresh", "plot the derivative of it then take a screenshot and share it with her", Q, "call Nina", "d", True, "nina"),
    # A third set, written before the third round.
    ("third", "Graph 3 x squared minus 8 x plus 2, then graph x cubed, then take a screenshot and send it to Mom", "", "", "f3", True, "mom"),
    ("third", "okay now add its derivative and text them the screenshot", Q, "text Lucas I'll send the graph soon", "d", False, "lucas"),
    ("third", "take a picture of my screen and text it to Ben Carter", "", "", "", True, "ben carter"),
    ("third", "Plot y equals 3x squared minus 8x plus 2, and its derivative, on Desmos. Then screenshot that and send it to Ava", "", "", "fd", True, "ava"),
    ("third", "send Coach Rivera a screenshot of this", "", "", "", True, "coach rivera"),
    ("new", "plot 3x squared minus 8x plus 2, plot its derivative, screenshot it", "", "", "fd", True, ""),
]
class Case(S.GraphAndSend):
    def __init__(self, c):
        super().__init__(); _, self.goal, self.last, self.said, self.want, self.pic, self.to = c
        if self.last: self.url = "https://www.desmos.com/calculator"
        if not self.pic: self.shot = ("Opera GX", 0)
    def check(self):
        g = [re.sub(r"[\s{}*]", "", S.norm(x)).replace("\\cdot", "").replace("^2", "^2") for x in self.graphs]
        def right(x, k):
            if k == "3": return x in ("y=x^3", "x^3", "x^3")
            return all(p in x for p in ("3x^2", "8x")) and (("deriv" in x or "dx" in x) == (k == "d"))
        graphs = len(g) == len(self.want) and all(right(x, k) for x, k in zip(g, self.want))
        took = sum(a.get("do") == "screenshot" for a in self.actions)
        sent = sorted(S.norm(s[0]) for s in self.sent)
        return graphs and took == int(self.pic) and " ".join(sent) == " ".join(sorted(self.to.split() if self.to in ("priya marcus", "rosa theo") else [self.to] if self.to else [])), {"graphs": self.graphs, "shots": took, "sent": self.sent}
passed = n = 0
for c in CASES:
    if len(sys.argv) > 3 and c[0] != sys.argv[3]: continue
    os.environ["CAPSAY_LAST"], os.environ["CAPSAY_EARLIER"] = c[2], c[3]
    S.SCENARIOS["replay"] = lambda: Case(c)
    r = S.run(sys.argv[1], sys.argv[2], "replay"); n += 1; passed += r["passed"]
    print("PASS" if r["passed"] else "FAIL", f"{r['wall']}s", c[0], "|", c[1][:70], "|", r["check"], "|", r.get("result"), flush=True)
    if not r["passed"]: print("    parts", r.get("parts"), "\n    " + "\n    ".join(x[:220] for x in r.get("steps", [])), flush=True)
print(f"{passed}/{n} on {sys.argv[2]}")
