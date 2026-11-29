#!/usr/bin/env python3
"""Local page and ad server for the bundled_ubo host group.
Usage: ad_server.py <port> <request log>

/page.html?n=<nonce> loads an image from ib.adnxs.com (on EasyList and Peter
Lowe's list) and one from cdn.arcalive.test, both mapped to this server by
--host-resolver-rules. Every request is appended to the log as
"<host> <path>", so a request uBlock Origin blocked never shows up there.
"""
import http.server
import sys
import threading

PORT = int(sys.argv[1])
LOG = sys.argv[2]
GIF = (b"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9\x04"
       b"\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;")
PAGE = """<!doctype html><html><head><title>ad test</title></head><body>
<p>ad test page</p>
<img id="ad" width="1" height="1">
<img id="ok" width="1" height="1">
<script>
const nonce = new URLSearchParams(location.search).get('n') || '';
window.arcNonce = nonce;
window.arcResult = {};
const done = () => { window.arcDone = 'ad' in arcResult && 'ok' in arcResult; };
for (const [id, url] of [
    ['ad', 'http://ib.adnxs.com:%(port)d/arc-alive-ad.gif?n=' + nonce],
    ['ok', 'http://cdn.arcalive.test:%(port)d/arc-alive-ok.gif?n=' + nonce]]) {
  const img = document.getElementById(id);
  img.onload = () => { arcResult[id] = 'load'; done(); };
  img.onerror = () => { arcResult[id] = 'error'; done(); };
  img.src = url;
}
</script></body></html>
""" % {"port": PORT}
lock = threading.Lock()


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with lock, open(LOG, "a") as f:
            f.write("%s %s\n" % (self.headers.get("Host", "").split(":")[0], self.path))
        if self.path.startswith("/page.html"):
            body, kind = PAGE.encode(), "text/html"
        elif self.path.endswith(".gif") or ".gif?" in self.path:
            body, kind = GIF, "image/gif"
        else:
            body, kind = b"<!doctype html><title>blank</title>", "text/html"
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
