#!/usr/bin/env python3
"""HTTPS services on this Mac for scripts/test-network.sh. Fake keys and fixed texts only.

Five listeners share one log: a trusted certificate, a second trusted one on another port
(the target of redirects), an expired one, one for another host name, one from an unknown
issuer, and plain HTTP. The trusted listener returns the log at /log. Every connection is
logged, also when the TLS handshake fails, so a test can see that nothing was received.
"""
import http.server, json, ssl, sys, threading, time

directory = sys.argv[1]
lock = threading.Lock()
log = []
ports = {}


def event(value):
    return ("data: " + (value if isinstance(value, str) else json.dumps(value, ensure_ascii=False)) + "\n\n").encode()


def delta(text):
    return event({"choices": [{"index": 0, "delta": {"content": text}, "finish_reason": None}]})


STOP = event({"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]})


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def record(self, body=b""):
        with lock:
            log.append({
                "listener": self.server.name, "method": self.command, "path": self.path,
                "headers": {k.lower(): v for k, v in self.headers.items()}, "body": body.decode("utf-8", "replace"),
            })

    def do_GET(self):
        if self.path != "/log":
            self.record()
            return self.reply(404, b"{}")
        with lock:
            data = json.dumps(log).encode()
            log.clear()
        self.reply(200, data)

    def reply(self, status, body, headers=()):
        self.send_response(status)
        for name, value in (("Content-Type", "application/json"), *headers):
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        self.record(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        parts = self.path.strip("/").split("/")
        if parts[0] == "redirect":
            port = ports["trusted"]
            target = {
                "host": f"https://127.0.0.1:{port}/v1/chat/completions",
                "port": f"https://localhost:{ports['other']}/v1/chat/completions",
                "path": f"https://localhost:{port}/v2/chat/completions",
                "http": f"http://localhost:{ports['plain']}/v1/chat/completions",
            }[parts[2]]
            return self.reply(int(parts[1]), b"{}", [("Location", target)])
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Set-Cookie", "session=1")
        self.send_header("Cache-Control", "max-age=3600")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        if parts[0] == "slow":
            self.stream([b": keep-alive\n\n", delta("One "), delta("two "), delta("three.")], 0.25)
        else:
            self.stream([delta("Hello, "), delta("world."), STOP, event("[DONE]")], 0.02)

    def stream(self, pieces, pause):
        for piece in pieces:
            self.wfile.write(piece)
            self.wfile.flush()
            time.sleep(pause)
        if pause > 0.1:
            # Stays open until the client goes away.
            try:
                while True:
                    self.wfile.write(b": keep-alive\n\n")
                    self.wfile.flush()
                    time.sleep(0.05)
            except OSError:
                with lock:
                    log.append({"listener": self.server.name, "disconnected": True})


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, name, certificate=None):
        super().__init__(("127.0.0.1", 0), Handler)
        self.name = name
        self.context = None
        if certificate:
            self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            self.context.load_cert_chain(f"{directory}/{certificate}.pem", f"{directory}/{certificate}.key")

    def finish_request(self, request, client_address):
        if self.context:
            try:
                request.settimeout(5)
                request = self.context.wrap_socket(request, server_side=True)
                request.settimeout(None)
            except OSError as error:
                with lock:
                    log.append({"listener": self.name, "handshake": f"{type(error).__name__}: {error}"})
                return
        super().finish_request(request, client_address)

    def handle_error(self, request, client_address):
        pass


for name, certificate in [("trusted", "good"), ("other", "good"), ("expired", "expired"),
                          ("wrongHost", "wronghost"), ("unknownIssuer", "unknown"), ("plain", None)]:
    server = Server(name, certificate)
    ports[name] = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()

print(json.dumps(ports), flush=True)
sys.stdin.read()
