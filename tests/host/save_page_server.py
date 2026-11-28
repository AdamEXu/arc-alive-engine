#!/usr/bin/env python3
import functools
import http.server
import sys


root = sys.argv[3]
log_path = sys.argv[2]


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def end_headers(self):
        self.send_header('Cache-Control', 'no-store')
        super().end_headers()

    def log_request(self, code='-', size='-'):
        entry = '\t'.join([
            self.command,
            self.path,
            self.headers.get('Range', '-'),
            self.headers.get('User-Agent', '-'),
        ])
        with open(log_path, 'a', encoding='utf-8') as log:
            log.write(entry + '\n')


handler = functools.partial(Handler, directory=root)
http.server.ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])),
                                handler).serve_forever()
