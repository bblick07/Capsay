"""Shapes asked for in words, on the pretend Desmos: shapes.py <binary> <model>. Never touches the real screen."""
import sys, os
sys.path.insert(0, os.path.dirname(__file__))
import sim_tasks as S
CASES = [
    ("open Desmos and graph a circle with radius 2", ["x^2+y^2=4"]),
    ("graph a circle centered at 1, 3 with radius 5 in desmos", ["(x-1)^2+(y-3)^2=25"]),
    ("graph an ellipse in desmos 6 wide and 4 tall", ["x^2/9+y^2/4=1"]),
    ("graph a parabola that opens down with its vertex at 2, 5 on desmos", ["y=-(x-2)^2+5"]),
    ("plot a sideways parabola in desmos", ["x=y^2"]),
    ("graph a line through 0 1 and 2 5 in desmos", ["y=2x+1"]),
    ("graph a heart in desmos", ["(x^2+y^2-1)^3=x^2*y^3"]),
    ("graph a vertical line at 3 in desmos", ["x=3"]),
    # Written before the first run, not tuned on.
    ("can you draw me a circle on desmos thats 10 across", ["x^2+y^2=25"]),
    ("plot a circle with a diameter of 6 centered at negative 2, 4 in desmos", ["(x+2)^2+(y-4)^2=9"]),
    ("graph a line with slope negative 3 and y intercept 7 on desmos", ["y=-3x+7"]),
    ("in desmos graph a circle with radius 4 and a line through the origin with slope 2", ["x^2+y^2=16", "y=2x"]),
    ("graph a parabola in desmos", ["y=x^2"]),
    ("graph the circle x squared plus y squared equals 9 in desmos", ["x^2+y^2=9", "x^{2}+y^{2}=9"]),
    ("graph y is less than 2x plus 1 in desmos and take a screenshot", ["y<2x+1"]),
    # A second set, written before the letters replaced the example numbers.
    ("draw a circle in desmos, radius 7, center at 3 0", ["(x-3)^2+y^2=49"]),
    ("graph a sideways parabola with its vertex at 1, 1 in desmos", ["x=(y-1)^2+1"]),
    ("put a horizontal line at negative 4 on desmos, graph it", ["y=-4"]),
    ("graph an oval in desmos that is 10 wide and 2 tall centered at 1, 1", ["(x-1)^2/25+(y-1)^2/1=1"]),
    ("plot a circle with radius 1 and another circle with radius 3 in desmos", ["x^2+y^2=1", "x^2+y^2=9"]),
    ("graph a circle with radius 2.5 on desmos then take a screenshot", ["x^2+y^2=6.25"]),
]
passed = 0
for goal, want in CASES:
    class W(S.GraphAndSend): timeout = 60
    W.goal = goal
    S.SCENARIOS["shape"] = W
    r = S.run(sys.argv[1], sys.argv[2], "shape")
    got = [g.replace(" ", "") for g in r["check"]["graphs"]]
    ok = got == want or (len(got) == 1 and "x^{" in want[-1] and got[0] in want); passed += ok
    print("PASS" if ok else "FAIL", f"{r['wall']}s", goal, "->", got, "" if ok else r.get("result"), flush=True)
print(f"{passed}/{len(CASES)} on {sys.argv[2]}")
