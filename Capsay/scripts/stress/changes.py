"""Things said about the last graph: changes.py <binary> <model>. Never touches the screen."""
import sys, json, subprocess, time
C2 = ("x^2+y^2=4", '{"a":"circle","at":[0,0],"radius":2}')
C13 = ("(x-1)^2+(y-3)^2=25", '{"a":"circle","at":[1,3],"radius":5}')
PD = ("y=-(x-2)^2+5", '{"a":"parabola","at":[2,5],"opens":"down"}')
L = ("y=2x+1", '{"a":"line","point":[0,1],"slope":2}')
F = ("y=x^2", ""); Q = ("y=3x^2-8x+2", ""); S = ("y=sin(x)", "")
NOT = ("not about it", "other")
CASES = [
    (C2, "make it radius 4", "change x^2+y^2=16"), # said for real, 30 December, after "actually"
    (C2, "make it bigger", "change x^2+y^2=16"),
    (C2, "move it up 3", "change x^2+(y-3)^2=4"),
    (C2, "add another one with radius 5", "add x^2+y^2=25"),
    (L, "make the slope 5", "change y=5x+1"),
    (PD, "flip it so it opens up", "change y=(x-2)^2+5"),
    (F, "move it up 3", "change y=x^2+3"),
    (C2, "open Spotify", NOT), (C2, "make a new note", NOT), (C2, "graph y equals 3x", NOT), (C2, "graph a circle with radius 9 in desmos", NOT),
    (C2, "make it radius 3 and take a screenshot", "change x^2+y^2=9 | take a screenshot"),
    # Written before the first run, not tuned on.
    (C13, "change the radius to 2", "change (x-1)^2+(y-3)^2=4"),
    (C13, "can you move the center to the origin", "change x^2+y^2=25"),
    (C13, "move it left 4", "change (x+3)^2+(y-3)^2=25"),
    (C2, "graph it with radius 10 instead", "change x^2+y^2=100"),
    (PD, "put the vertex at 0 0", "change y=-x^2"),
    (L, "make it go through 0 7 with the same slope", "change y=2x+7"),
    (Q, "change the 8 to a 5", "change y=3x^2-5x+2"),
    (S, "make it cosine instead", "change y=cos(x)"),
    (F, "add one that opens down too", "add y=-x^2"),
    (C2, "make it quieter", NOT), (C2, "make it dark mode", NOT), (C2, "put it on the left half of the screen", NOT), (C2, "text Mom that I'm on my way", NOT),
    # A second set, written before the next round.
    (C13, "shift it down 2 please", "change (x-1)^2+(y-1)^2=25"),
    (C2, "now make the circle half the size", "change x^2+y^2=1"),
    (L, "make it steeper, like slope 8", "change y=8x+1"),
    (("x^2/9+y^2/4=1", '{"a":"ellipse","at":[0,0],"height":4,"width":6}'), "make it 10 wide", ("change x^2/25+y^2/4=1", "change (x^2)/(25)+(y^2)/(4)=1")),
    (F, "move it right 3", "change y=(x-3)^2"),
    (C2, "add another circle centered at 5 0", "add (x-5)^2+y^2=4"),
    (F, "make it bigger", NOT), (C2, "scroll down", NOT), (C2, "close this tab", NOT), (C2, "turn it up", NOT),
]
start = time.time()
from sim_tasks import only; only(sys.argv[2])
out = subprocess.run([sys.argv[1], "--try-change", sys.argv[2], json.dumps([[c[0][0], c[0][1], c[1]] for c in CASES])], capture_output=True, text=True).stdout.strip().split("\n")
import re
norm = lambda s: re.sub(r"\(([xy](?:\^2)?|\([xy][-+]\d+\)\^2|\d+)\)/\((\d+)\)", r"\1/\2", s.replace("(x^2)", "x^2"))
good = 0
for (last, words, want), got in zip(CASES, out):
    ok = got in want if isinstance(want, tuple) else norm(got) == want
    good += ok
    print("PASS" if ok else "FAIL", last[0], "+", words, "->", got, "" if ok else f"(wanted {want})")
print(f"{good}/{len(CASES)} on {sys.argv[2]} in {time.time() - start:.0f}s")
