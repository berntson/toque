"""The test page's server: files, and small answers for any other address."""
import http.server, json, os, sys
hits = []
port, root = int(sys.argv[1]), sys.argv[2]
class H(http.server.BaseHTTPRequestHandler):
    def answer(self):
        path = self.path.split("?")[0]
        if path == "/results": open(os.path.join(root, "results.json"), "wb").write(self.rfile.read(int(self.headers["Content-Length"])))
        if path != "/hits": hits.append(self.path)
        name = os.path.join(root, path.strip("/") or "index.html")
        if path == "/hits": body, kind = json.dumps(hits).encode(), "application/json"
        elif os.path.isfile(name): body, kind = open(name, "rb").read(), "application/json" if name.endswith("json") else "text/html; charset=utf-8" if name.endswith("html") else "text/javascript"
        elif path.endswith(".js"): body, kind = b"window.ran = (window.ran || 0) + 1;", "text/javascript"
        else: body, kind = b"ok", "text/plain"
        self.send_response(200); self.send_header("Content-Type", kind); self.send_header("Access-Control-Allow-Origin", "*"); self.send_header("Cache-Control", "no-store"); self.end_headers(); self.wfile.write(body)
    do_GET = do_POST = answer
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
