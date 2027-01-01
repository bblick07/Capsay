#!/usr/bin/env python3
"""A pretend Ollama that breaks the way the real one does after a graphics error: every reply is empty until the
model is unloaded. Capsay must reload it and answer anyway. Usage: broken_ollama.py <capsay binary>"""
import http.server, json, os, subprocess, sys, tempfile, threading
NAME = "qwen3-vl:4b-instruct"
class Fake(http.server.BaseHTTPRequestHandler):
    broken, style, chats, unloads = True, "empty", 0, 0
    def log_message(self, *a): pass
    def send(self, *lines, code=200):
        body = "".join(json.dumps(l) + "\n" for l in lines).encode()
        self.send_response(code); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self): self.send({"models": [{"name": NAME, "model": NAME, "size": 3300000000, "details": {"family": "qwen3vl", "parameter_size": "4.4B"}}]})
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])) or b"{}")
        if self.path == "/api/show": return self.send({"capabilities": ["completion", "vision"], "details": {}, "model_info": {}})
        if self.path == "/api/generate":
            if body.get("keep_alive") == 0: Fake.unloads += 1; Fake.broken = Fake.style == "forever"
            return self.send({"done": True})
        # The warm-up call before the question: one plain reply, not part of the test.
        if body.get("stream") is False: return self.send({"message": {"role": "assistant", "content": "ok"}, "done": True, "eval_count": 1, "prompt_eval_count": 9})
        Fake.chats += 1
        if Fake.broken:
            if Fake.style == "error": return self.send({"error": "Compute error."})
            return self.send(*([] if Fake.style == "nothing" else [{"message": {"role": "assistant", "content": ""}, "done": True}]))
        self.send({"message": {"role": "assistant", "content": "Canberra."}, "done": False}, {"message": {"role": "assistant", "content": ""}, "done": True, "eval_count": 3, "prompt_eval_count": 9})
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fake)
threading.Thread(target=server.serve_forever, daemon=True).start()
cases = tempfile.NamedTemporaryFile("w", suffix=".json", delete=False); json.dump(["what's the capital of Australia"], cases); cases.close()
good = 0; kinds = ["healthy", "empty", "nothing", "error", "forever"]
for style in kinds:
    Fake.style, Fake.broken, Fake.chats, Fake.unloads = style, style != "healthy", 0, 0
    out = subprocess.run([sys.argv[1], "--plan", NAME, cases.name], env={**os.environ, "CAPSAY_OLLAMA_PORT": str(server.server_port)}, capture_output=True, text=True, timeout=60).stdout.strip()
    ok = ("stopped answering" in out and Fake.chats == 2) if style == "forever" else "Canberra" in out and Fake.unloads == (style != "healthy")
    good += ok; print("PASS" if ok else "FAIL", style, "| asked", Fake.chats, "reloaded", Fake.unloads, "|", out.replace("\n", " ")[:160])
os.unlink(cases.name); print(f"{good}/{len(kinds)}")
