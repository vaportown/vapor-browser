#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Open an HTTP URL in an isolated packaged app through LaunchServices."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid


requested = threading.Event()


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/desktop-launch":
            self.send_error(404)
            return
        page = b"<!doctype html><title>Desktop launch fixture</title><p>Vapor Browser</p>"
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(page)))
        self.end_headers()
        self.wfile.write(page)
        requested.set()


binary = Path(sys.argv[1]).resolve()
bundle_script = Path(__file__).with_name("bundle-app.sh")


def app_processes(executable):
    # LaunchServices may append the legacy process serial number to the command.
    argv = re.escape(str(executable)) + r"( -psn_[0-9]+_[0-9]+)?"
    matches = subprocess.run(["pgrep", "-fx", argv], capture_output=True, text=True, check=False)
    if matches.returncode not in (0, 1):
        raise RuntimeError(matches.stderr)
    return [int(pid) for pid in matches.stdout.split()]


with tempfile.TemporaryDirectory(prefix="vapor-desktop-launch-") as directory:
    app = Path(directory).resolve() / "VaporBrowser.app"
    subprocess.run([bundle_script, "--binary", binary, "--out", app], check=True)
    executable = app / "Contents/MacOS/vapor-browser"
    info = app / "Contents/Info.plist"
    # Keep LaunchServices registration and default WebKit data isolated from the installed product.
    identifier = f"town.vapor.browser.launch-test.{uuid.uuid4().hex}"
    subprocess.run(["plutil", "-replace", "CFBundleIdentifier", "-string", identifier, info], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        url = f"http://127.0.0.1:{server.server_port}/desktop-launch"
        launch = subprocess.Popen(["open", "-W", "-n", "-a", app, url])
        try:
            if not requested.wait(timeout=25):
                raise RuntimeError(f"Packaged launch did not request {url} (open status {launch.poll()})")
        finally:
            # Stop only this smoke test's executable, which lives at its own temporary path.
            for pid in app_processes(executable):
                try:
                    os.kill(pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
            try:
                launch.wait(timeout=10)
            except subprocess.TimeoutExpired:
                launch.terminate()
                launch.wait(timeout=5)
            server.shutdown()
            thread.join(timeout=5)
            deadline = time.monotonic() + 5
            while app_processes(executable):
                if time.monotonic() >= deadline:
                    raise RuntimeError("The isolated desktop smoke app did not exit after SIGTERM.")
                time.sleep(0.1)

print("Packaged Vapor Browser received and requested the LaunchServices HTTP URL")
