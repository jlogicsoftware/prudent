"""Local stand-ins for the application's `GET /auth/confirm`, shared by the tests of the scripts that probe it.

`Landing` answers as jZen's `AuthConfirmResource` does for the probe in `scripts/check_auth_confirm.py`
(the body and headers are those of the class, jZenDev/jZen#154; `server/src/test/java/prudent/auth/
AuthConfirmRouteTest.java` holds the real one to the same text). The other handlers are the ways a
service can answer wrongly, one each, so a probe that stopped telling them apart goes red.
"""
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CONTINUE = ('<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Continue</title></head><body><main>'
            '<h1>Continue</h1><p>Continue to finish signing in.</p>'
            '<a class="continue" href="prudent://auth-callback?token_hash=probe&amp;type=signup">Continue</a>'
            '</main></body></html>')


class Landing(BaseHTTPRequestHandler):
    """A service that holds the route and the native return address."""

    status, body, reply_headers = 200, CONTINUE, {"Referrer-Policy": "no-referrer", "Content-Type": "text/html; charset=UTF-8"}
    hits = None  # a list, when a test wants to count the requests
    posts = None  # a list of (path, Origin, body), when a test wants to see the confirmation
    confirm_status, confirm_body = 401, '{"code":"invalid_or_expired","message":"This email link is invalid."}'

    def do_GET(self):  # noqa: N802 - http.server's naming
        if type(self).hits is not None:
            type(self).hits.append(self.path)
        if self.path.startswith("/auth/confirm"):
            payload = self.body.encode()
            self.send_response(self.status)
            for k, v in self.reply_headers.items():
                self.send_header(k, v)
        else:
            payload = b"<html>shell</html>"
            self.send_response(200)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_POST(self):  # noqa: N802
        sent = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        if type(self).posts is not None:
            type(self).posts.append((self.path, self.headers.get("Origin"), sent))
        payload = self.confirm_body.encode()
        self.send_response(self.confirm_status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, *args):
        pass


class NoRoute(Landing):
    """The route is not deployed: the web shell's 404."""
    status, body, reply_headers = 404, "not found", {}


class Shell(Landing):
    """A web shell that answers 200 for any path, as an SPA fallback does."""
    status, body, reply_headers = 200, "<html>shell</html>", {"Content-Type": "text/html"}


class RefusesNativeReturn(Landing):
    """The route is there, but AUTH_REDIRECT_URIS lacks prudent://auth-callback."""
    status = 400
    body = "<html><body><h1>Continue</h1><p>This return address is not available.</p></body></html>"
    reply_headers = {"Referrer-Policy": "no-referrer", "Content-Type": "text/html"}


class NoReferrerPolicy(Landing):
    status, body, reply_headers = 200, CONTINUE, {"Content-Type": "text/html"}


class Redirects(Landing):
    """Sends the probe to another host."""
    status, body, reply_headers = 302, "", {"Location": "https://elsewhere.example/auth/confirm"}


class RefusesBrowser(Landing):
    """The page opens and its button does not: a server behind a proxy without its proxy settings."""
    confirm_status, confirm_body = 403, '{"code":"csrf_failed"}'


class Server:
    def __init__(self, handler):
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self.origin = f"http://127.0.0.1:{self.httpd.server_address[1]}"

    def __enter__(self):
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        return self

    def __exit__(self, *exc):
        self.httpd.shutdown()
        self.httpd.server_close()
