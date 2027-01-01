"""Changes said in the middle of a job, on the pretend Desmos: redirects.py <binary> <model>. Never touches the real screen."""
import sys, os, re
sys.path.insert(0, os.path.dirname(__file__))
import sim_tasks as S
A = "graph y equals x squared in Desmos, then graph its derivative, then take a screenshot and send it to Jordan"
# (job, steps done, said, what must have happened by the end, in order; a last send is the one that counts)
CASES = [
    (A, 1, "actually send it to Jake", ["graph x^2", "derivative", "screenshot", "send jake"]),
    (A, 3, "no, send it to Priya instead", ["graph x^2", "derivative", "screenshot", "send priya"]),
    (A, 1, "wait, make it x cubed", ["graph x^2", "graph x^3", "derivative", "screenshot", "send jordan"]),
    (A, 2, "don't send it to anyone", ["graph x^2", "derivative", "screenshot"]),
    # Written before the first run, not tuned on.
    (A, 1, "skip the derivative", ["graph x^2", "screenshot", "send jordan"]),
    ("graph y equals 2x plus 1 in Desmos and take a screenshot and text it to Mom", 1, "text it to Dad", ["graph 2x+1", "screenshot", "send dad"]),
    ("graph y equals 2x plus 1 in Desmos and take a screenshot and text it to Mom", 1, "I meant 3x plus 1", ["graph 2x+1", "graph 3x+1", "screenshot", "send mom"]),
    (A, 1, "they get pools", ["graph x^2", "derivative", "screenshot", "send jordan"]), # misheard: nothing changes
    ("take a screenshot and send it to Leo", 1, "send it to Nina too", ["screenshot", "send leo", "send nina"]),
]
class Case(S.GraphAndSend):
    def __init__(self, c): super().__init__(); self.goal, _, _, self.want = c
    def check(self):
        def name(a):
            k = a.get("do")
            if k == "send": return "send " + S.norm(a.get("to"))
            f = re.sub(r"[\s{}*]|\\cdot|^y=", "", a.get("formula", ""))
            f = re.sub(r"^y=", "", f)
            return "derivative" if k == "derivative" or "dx" in f or "deriv" in f else "graph " + f if k == "graph" else k
        got = [name(a) for a in self.actions if a.get("do") in ("graph", "derivative", "screenshot", "send")]
        return got == self.want, got
passed = 0
for c in CASES:
    os.environ["CAPSAY_LAST"] = ""; os.environ["CAPSAY_EARLIER"] = ""; os.environ["CAPSAY_TURN"] = f"{c[1]}|{c[2]}"
    S.SCENARIOS["turn"] = lambda: Case(c)
    r = S.run(sys.argv[1], sys.argv[2], "turn"); passed += r["passed"]
    print("PASS" if r["passed"] else "FAIL", f"{r['wall']}s", c[2], "|", r.get("goal"), "|", r["check"], "|", r.get("result"), flush=True)
    if not r["passed"]: print("    wanted", c[3], "\n    " + "\n    ".join(x[:200] for x in r.get("steps", [])), flush=True)
print(f"{passed}/{len(CASES)} on {sys.argv[2]}")
