#!/usr/bin/env python3
"""HTTP server for the app_services host scenario: /secret needs Basic auth
(user / pass), /doc.pdf is a one-page PDF, /page a plain page. Usage: auth_server.py <port>"""
import base64
import http.server
import sys

EXPECTED = 'Basic ' + base64.b64encode(b'user:pass').decode()


def make_pdf():
    stream = b'BT /F1 24 Tf 72 720 Td (Hello arc-alive PDF) Tj ET'
    objects = [
        b'<< /Type /Catalog /Pages 2 0 R >>',
        b'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
        b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        b'/Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
        b'<< /Length %d >>\nstream\n' % len(stream) + stream + b'\nendstream',
        b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    ]
    out = bytearray(b'%PDF-1.4\n')
    offsets = []
    for number, body in enumerate(objects, 1):
        offsets.append(len(out))
        out += b'%d 0 obj\n' % number + body + b'\nendobj\n'
    xref = len(out)
    out += b'xref\n0 %d\n0000000000 65535 f \n' % (len(objects) + 1)
    for offset in offsets:
        out += b'%010d 00000 n \n' % offset
    out += b'trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n' % (
        len(objects) + 1, xref)
    return bytes(out)


PDF = make_pdf()


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send_body(self, code, content_type, body, extra=()):
        self.send_response(code)
        self.send_header('Content-Type', content_type)
        self.send_header('Content-Length', str(len(body)))
        for name, value in extra:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.startswith('/secret'):
            if self.headers.get('Authorization') == EXPECTED:
                self.send_body(200, 'text/html',
                               b'<title>authorized</title><p>welcome</p>')
            else:
                self.send_body(401, 'text/html', b'<title>denied</title>',
                               [('WWW-Authenticate',
                                 'Basic realm="arc-alive"')])
        elif self.path.startswith('/page'):
            self.send_body(200, 'text/html',
                           b'<title>plain</title><body style="height:2000px">'
                           b'<p>plain page</p></body>')
        elif self.path.startswith('/doc.pdf'):
            self.send_body(200, 'application/pdf', PDF)
        else:
            self.send_body(404, 'text/plain', b'not found')


http.server.ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])),
                                Handler).serve_forever()
