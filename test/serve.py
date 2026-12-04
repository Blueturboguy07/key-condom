#!/usr/bin/env python3
"""A local test dashboard with a fake token. It records only the length in the target field and if it matches."""
import http.server, json, sys, urllib.parse
from pathlib import Path
HERE, OUT = Path(__file__).resolve().parent, Path(sys.argv[2] if len(sys.argv) > 2 else "result.json")
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        if u.path == "/result":
            q = urllib.parse.parse_qs(u.query)
            OUT.write_text(json.dumps({"len": int(q["len"][0]), "match": q["match"][0] == "1"}))
            body = b"ok"
        else:
            body = (HERE / "page.html").read_bytes()
        self.send_response(200); self.send_header("content-type", "text/html; charset=utf-8"); self.end_headers(); self.wfile.write(body)
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1]) if len(sys.argv) > 1 else 8765), H).serve_forever()
