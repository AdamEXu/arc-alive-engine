#!/usr/bin/env python3
import http.server
import sys

BODY = b'arc-alive popup download\n' * 8192


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send_body(self, content_type, body, extra=()):
        self.send_response(200)
        self.send_header('Content-Type', content_type)
        self.send_header('Content-Length', str(len(body)))
        for name, value in extra:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.startswith('/redirect/attachment'):
            self.send_response(303)
            self.send_header('Location', '/attachment')
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        if self.path.startswith('/attachment'):
            self.send_body('application/octet-stream', BODY, [
                ('Content-Disposition',
                 'attachment; filename="popup-file.bin"'),
                ('Cache-Control', 'no-store'),
            ])
            return
        if self.path.startswith('/'):
            html = '''<!doctype html><title>Popup Download</title>
<body><button id=open>open</button>
<a id=link target=_blank href="attachment">download link</a>
<script>
document.getElementById('open').addEventListener('click', function() {
  window.open('attachment', '_blank');
});
</script>'''
            self.send_body('text/html', html.encode())
            return
        self.send_error(404)


http.server.ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])),
                                Handler).serve_forever()
