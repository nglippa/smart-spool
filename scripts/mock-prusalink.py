#!/usr/bin/env python3
"""A stand-in for PrusaLink and for a Flashforge Adventurer 5M on 127.0.0.1, for the UI tests.
It controls no hardware.

/api/...            what SmartSpool reads (API key "test-key"); request methods are recorded
/control/reset      back to printing
/control/finish     the print finishes (status FINISHED, job endpoint 204)
/control/methods    the HTTP methods seen on /api
/detail             Flashforge status (POST, serial "SNMOCK0001", check code "12345678")
/control/ff-reset   the Flashforge is printing again
/control/ff-finish  the Flashforge print completes
"""
import http.server
import json
import sys

printing = True
methods = set()
flashforge_printing = True


class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, status, body=None):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def flashforge(self):
        length = int(self.headers.get("Content-Length", 0))
        try:
            login = json.loads(self.rfile.read(length))
        except ValueError:
            return self.reply(200, {"code": -1, "message": "bad request"})
        if login != {"serialNumber": "SNMOCK0001", "checkCode": "12345678"}:
            return self.reply(200, {"code": 1, "message": "Access code is different"})
        detail = {
            "status": "printing" if flashforge_printing else "completed",
            "printFileName": "bracket.gcode",
            "printProgress": 0.4 if flashforge_printing else 1,
            "printDuration": 400 if flashforge_printing else 1000,
            "estimatedTime": 600,
            "estimatedRightWeight": 12.4,
            "firmwareVersion": "3.1.5",
        }
        return self.reply(200, {"code": 0, "message": "Success", "detail": detail})

    def handle_request(self):
        global printing, flashforge_printing
        if self.path == "/detail" and self.command == "POST":
            return self.flashforge()
        if self.path.startswith("/control/"):
            if self.path == "/control/reset":
                printing = True
                methods.clear()
            elif self.path == "/control/finish":
                printing = False
            elif self.path == "/control/ff-reset":
                flashforge_printing = True
            elif self.path == "/control/ff-finish":
                flashforge_printing = False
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
