# A test server for scripts/jar-check.sh: /set/WHO sets WHO_session (no expiry) and
# WHO_persistent (an hour); every page says which cookie names the request carried.
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.send_header("Content-Type", "text/html")
        if self.path.startswith("/set/"):
            who = self.path[5:]
            self.send_header("Set-Cookie", f"{who}_session=x; Path=/")
            self.send_header("Set-Cookie", f"{who}_persistent=x; Path=/; Max-Age=3600")
        self.end_headers()
        names = sorted(c.split("=")[0].strip() for c in (self.headers.get("Cookie") or "").split(";") if "=" in c)
        self.wfile.write(f"<title>cookies</title><p id=got>server got: {' '.join(names) or 'none'}</p>".encode())
    def log_message(self, *a): pass
# Threads: a browser may open a spare connection and leave it idle, which would hold up everyone else.
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
