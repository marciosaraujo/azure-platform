"""Run with: python3 app/test_app.py"""
import json
import os
import threading
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import app

blobs = {}


class FakeAzure(BaseHTTPRequestHandler):
    """Stands in for the metadata service and Blob Storage."""

    def do_GET(self):
        if "/instance/" in self.path:
            assert self.headers["Metadata"] == "true"
            self.send({"name": "web_1", "zone": "2", "location": "eastus2"})
        elif "/oauth2/" in self.path:
            assert "client_id=test-id" in self.path
            self.send({"access_token": "t"})
        else:
            assert self.headers["Authorization"] == "Bearer t"
            self.send(blobs[self.path])

    def do_PUT(self):
        assert self.headers["Authorization"] == "Bearer t"
        assert self.headers["x-ms-blob-type"] == "BlockBlob"
        blobs[self.path] = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.send({})

    def send(self, body):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def log_message(self, *args):
        pass


def serve(handler):
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def get(port, path):
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}{path}") as response:
            return response.status, json.load(response)
    except urllib.error.HTTPError as error:
        return error.code, json.load(error)


azure = serve(FakeAzure)
app.IMDS = f"http://127.0.0.1:{azure.server_port}/metadata"
app.BLOB_SCHEME = "http"
os.environ.update(AZURE_CLIENT_ID="test-id", BLOB_HOST=f"127.0.0.1:{azure.server_port}")
app.Handler.me = app.instance()
app.Handler.log_message = lambda *args: None
port = serve(app.Handler).server_port

me = {"instance": "web_1", "zone": "2", "region": "eastus2"}
assert get(port, "/") == (200, me)
assert get(port, "/nope")[0] == 404
assert get(port, "/storage") == (200, {**me, "storage_ip": "127.0.0.1", "last_writer": me})

# Storage down: the app reports it, but the VM stays healthy.
azure.shutdown()
azure.server_close()
assert get(port, "/storage")[0] == 502
assert get(port, "/healthz") == (200, {"status": "ok"})
print("ok")
