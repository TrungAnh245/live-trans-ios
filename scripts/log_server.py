"""Receive log lines from the app over HTTP and append them to a file.

Usage: python log_server.py <bind-address> <port> <log-file>
POST /log with a text body appends it; GET / answers "ok" (to test from a browser).
"""
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_BODY = 1_000_000


def main() -> None:
    host, port, path = sys.argv[1], int(sys.argv[2]), sys.argv[3]

    class Handler(BaseHTTPRequestHandler):
        def _answer(self, code: int, text: str) -> None:
            body = text.encode()
            self.send_response(code)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self) -> None:
            self._answer(200, "ok\n")

        def do_POST(self) -> None:
            length = int(self.headers.get("Content-Length") or 0)
            if self.path != "/log" or length <= 0 or length > MAX_BODY:
                self._answer(400, "bad request\n")
                return
            data = self.rfile.read(length)
            with open(path, "ab") as f:
                f.write(data if data.endswith(b"\n") else data + b"\n")
            self._answer(200, "ok\n")

        def log_message(self, *args) -> None:
            pass

    ThreadingHTTPServer((host, port), Handler).serve_forever()


if __name__ == "__main__":
    main()
