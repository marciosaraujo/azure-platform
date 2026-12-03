"""Tiny web app for the lab. Standard library only, so VMs install nothing at boot."""
import json
import os
import socket
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

IMDS = "http://169.254.169.254/metadata"
BLOB_SCHEME = "https"


def call(url, data=None, method=None, headers=None):
    request = urllib.request.Request(url, data=data, method=method, headers=headers or {})
    with urllib.request.urlopen(request, timeout=5) as response:
        return response.read()


def instance():
    compute = json.loads(call(f"{IMDS}/instance/compute?api-version=2021-02-01", headers={"Metadata": "true"}))
    return {"instance": compute["name"], "zone": compute["zone"], "region": compute["location"]}


def storage_roundtrip(me):
    """Write and read a blob with the VM's managed identity, over the private endpoint."""
    query = urllib.parse.urlencode({
        "api-version": "2018-02-01",
        "resource": "https://storage.azure.com/",
        "client_id": os.environ["AZURE_CLIENT_ID"],
    })
    token = json.loads(call(f"{IMDS}/identity/oauth2/token?{query}", headers={"Metadata": "true"}))["access_token"]
    host = os.environ["BLOB_HOST"]
    url = f"{BLOB_SCHEME}://{host}/state/last-writer.json"
    headers = {"Authorization": f"Bearer {token}", "x-ms-version": "2021-12-02"}
    call(url, json.dumps(me).encode(), "PUT",
         {**headers, "x-ms-blob-type": "BlockBlob", "Content-Type": "application/json"})
    return {
        "storage_ip": socket.gethostbyname(host.split(":")[0]),
        "last_writer": json.loads(call(url, headers=headers)),
    }


class Handler(BaseHTTPRequestHandler):
    me = {}
    timeout = 10  # drop idle clients instead of holding a thread

    def do_GET(self):
        try:
            if self.path == "/healthz":
                # Does not check storage: a storage outage must not make Azure replace healthy VMs.
                self.reply(200, {"status": "ok"})
            elif self.path == "/":
                self.reply(200, self.me)
            elif self.path == "/storage":
                self.reply(200, {**self.me, **storage_roundtrip(self.me)})
            else:
                self.reply(404, {"error": "not found"})
        except (OSError, KeyError, ValueError) as error:
            self.log_error("request failed: %r", error)
            self.reply(502, {"error": "dependency failed"})

    def reply(self, status, body):
        payload = json.dumps(body).encode() + b"\n"
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


if __name__ == "__main__":
    Handler.me = instance()  # if this fails, systemd restarts the service
    ThreadingHTTPServer(("", 8080), Handler).serve_forever()
