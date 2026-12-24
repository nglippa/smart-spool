#!/usr/bin/env python3
"""A stand-in for PrusaLink on 127.0.0.1, for the UI tests. It controls no hardware.

/api/...            what SmartSpool reads (API key "test-key"); request methods are recorded
/control/reset      back to printing
/control/finish     the print finishes (status FINISHED, job endpoint 204)
/control/methods    the HTTP methods seen on /api
"""
import http.server
import json
import sys

printing = True
methods = set()


class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, status, body=None):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def handle_request(self):
        global printing
        if self.path.startswith("/control/"):
            if self.path == "/control/reset":
                printing = True
                methods.clear()
            elif self.path == "/control/finish":
                printing = False
            return self.reply(200, sorted(methods))
        methods.add(self.command)
        if self.command != "GET":
            return self.reply(405)
        if self.headers.get("X-Api-Key") != "test-key":
            return self.reply(401)
        if self.path == "/api/version":
            return self.reply(200, {"api": "2.0.0", "text": "PrusaLink", "firmware": "6.2.0"})
        if self.path == "/api/v1/info":
            return self.reply(200, {"serial": "MOCK", "hostname": "mock"})
        if self.path == "/api/v1/status":
            if printing:
                job = {"id": 7, "progress": 40, "time_remaining": 600, "time_printing": 400}
                return self.reply(200, {"printer": {"state": "PRINTING"}, "job": job})
            return self.reply(200, {"printer": {"state": "FINISHED"}})
        if self.path == "/api/v1/job":
            if printing:
                file = {"name": "BENCHY~1.GCO", "display_name": "benchy.gcode"}
                return self.reply(200, {"id": 7, "state": "PRINTING", "file": file})
            return self.reply(204)
        return self.reply(404)

    do_GET = do_POST = do_PUT = do_DELETE = handle_request

    def log_message(self, *args):
        pass


# Port 0 asks the system for a free one. The chosen port is written to the file named in argv[1].
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(sys.argv[1], "w") as port_file:
    port_file.write(str(server.server_address[1]))
server.serve_forever()
