"""供 client 測試用的 HTTP 伺服器：chunked、重新導向、無 Content-Length、慢回應、大回應、回聲。
用法：python3 tests/chunked_server.py <port>"""
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def _chunked(self, body):
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Transfer-Encoding", "chunked")
        self.send_header("Connection", "close")
        self.end_headers()
        for i in range(0, len(body), 5):
            part = body[i:i + 5]
            self.wfile.write(b"%x\r\n%s\r\n" % (len(part), part))
        self.wfile.write(b"0\r\n\r\n")

    def _plain(self, status, body, extra=()):
        self.send_response(status)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        for k, v in extra:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        p = self.path
        if p == "/chunked":
            self._chunked(b"hello chunked world")
        elif p == "/redir":
            self._plain(302, b"", [("Location", "/chunked")])
        elif p == "/redir-rel":
            self._plain(301, b"", [("Location", "chunked")])
        elif p == "/loop":
            self._plain(302, b"", [("Location", "/loop")])
        elif p == "/noclen":
            self.send_response(200)
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(b"no length here")
            self.close_connection = True
        elif p == "/slow":
            time.sleep(3)
            self._plain(200, b"late")
        elif p == "/big":
            self._plain(200, b"x" * 1_000_000)
        else:
            self._plain(404, b"not found")

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(n)
        self._plain(200, body)


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
