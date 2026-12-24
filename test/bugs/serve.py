"""Pages for scripts/bugs-check.sh: files beside it, and a few answers a file server can't give."""
import http.server, os, sys, time
os.chdir(sys.argv[2])
class H(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        p = self.path.split("?")[0]
        head, body = {}, None
        if p == "/csp.html":
            head, body = {"Content-Security-Policy": "style-src 'none'"}, "<title>Strict</title><h1>Strict</h1>"
        elif p in ("/read.html", "/bank.html"):
            word = "marzipan" if p == "/read.html" else "sultana"
            head = {"Cache-Control": "no-store"} if p == "/bank.html" else {}
            body = "<title>Reading</title><nav>menu</nav><main><p>%s</p></main>" % ("Some words about %s cake and how to bake it. " % word * 8)
        elif p.startswith("/release."):
            head, body = {"Content-Type": "application/json"}, '{"tag_name": "%s"}' % {"new": "v99.10", "small": "v" + ".".join(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../VERSION")).read().strip().split(".")[:2]) + ".999", "old": "v0.0.9"}.get(p[9:], "v9<b>")
        elif p == "/attach":
            head, body = {"Content-Disposition": "attachment; filename=framed.txt"}, "framed"
        elif p == "/long":
            head, body = {"Content-Disposition": "attachment; filename=" + "a" * 300 + ".txt"}, "long"
        elif p == "/slow.js":
            time.sleep(4); body = "var slowMarker = 1"
        elif p == "/slow.html":
            body = "<title>Slow</title><h1>Slow</h1><script async src='http://127.0.0.1:%s/slow.js'></script>" % sys.argv[1]
        elif p == "/frames.html":
            body = "<title>Frames</title><h1>Frames</h1><iframe src='/attach'></iframe>"
        elif p == "/file.bin":
            head, body = {"Content-Type": "application/octet-stream"}, "x" * 100
        if body is None: return super().do_GET()
        self.send_response(200)
        self.send_header("Content-Type", head.pop("Content-Type", "text/html; charset=utf-8"))
        for k, v in head.items(): self.send_header(k, v)
        self.send_header("Content-Length", str(len(body))); self.end_headers()
        try: self.wfile.write(body.encode())
        except OSError: pass
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
