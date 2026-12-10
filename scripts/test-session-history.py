#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Exercise history and reconnectable handoffs on a disposable Mac UI runner with an isolated daemon."""
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import socket
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
import uuid


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        body = b'<title>Garden notebooks</title><meta property="og:description" content="Planning a rose garden">'
        if self.path == "/invoices":
            body = (b"<table><thead><tr><th>Invoice</th><th>Month</th><th>Cents</th></tr></thead>"
                    b"<tbody><tr><td>INV-1</td><td>October</td><td>70</td></tr></tbody></table>")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


binary = str(Path(sys.argv[1]).resolve())
profile = "vapor-browser-history-fixture"
client = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def eventually(operation, ready):
    deadline = time.monotonic() + 25
    while True:
        value = operation()
        if ready(value):
            return value
        if time.monotonic() >= deadline:
            raise AssertionError(f"Timed out waiting for fixture: {value!r}")
        time.sleep(0.1)


@contextmanager
def daemon(env):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    base = f"http://127.0.0.1:{port}"
    process = subprocess.Popen([binary, "serve", "--listen", f"127.0.0.1:{port}"], env=env)
    try:
        def health():
            assert process.poll() is None, "Fixture daemon exited before health"
            try:
                with client.open(base + "/health", timeout=2) as response:
                    return response.status
            except OSError:
                return 0

        eventually(health, lambda status: status == 200)

        def cli(*args, reject=False):
            result = subprocess.run([binary, *args, "--url", base], check=False, env=env, text=True,
                                    capture_output=True, timeout=35)
            if reject:
                assert result.returncode != 0, f"Unexpected success for {args[0]}"
                return result.stderr
            assert result.returncode == 0, (args[0], result.stderr)
            return json.loads(result.stdout)

        yield cli
    finally:
        if process.poll() is None:
            process.terminate()
        process.wait(timeout=15)


def check_table_read(cli, origin):
    opened = cli("open", origin + "/invoices", "--profile", profile)
    request = {"function":"table.sum@1", "profile":profile, "origin":origin,
               "pages":[{"session":opened["sessionId"], "path":"/invoices"}],
               "columns":{"id":"Invoice", "filter":"Month", "amount":"Cents"}, "equals":"October"}
    envelope = {"key":uuid.uuid4().hex + uuid.uuid4().hex, "request":request}
    payload = json.dumps(envelope)
    try:
        first = cli("read", "--json", payload)
        assert first["state"] == "ok" and first["result"] == {
            "function":"table.sum@1", "pages":1, "rows":1, "matches":[{"id":"INV-1","amount":70}], "total":70}, first
        cli("eval", opened["tabId"], """(() => {
            const nodes = document.createDocumentFragment();
            for (let i=0; i<16001; i++) nodes.append(document.createElement("span"));
            document.querySelector("td").append(nodes); return true;
        })()""")
        envelope["key"] = uuid.uuid4().hex + uuid.uuid4().hex
        oversized = cli("read", "--json", json.dumps(envelope))
        assert oversized["state"] == "failed" and oversized["reason"] == "contract", oversized
        assert cli("read", "--json", payload) == first
        return payload, first
    finally:
        cli("close", opened["tabId"])


with tempfile.TemporaryDirectory(prefix="vapor-session-history-") as home, ThreadingHTTPServer(("127.0.0.1", 0), Page) as site:
    server = threading.Thread(target=site.serve_forever, daemon=True)
    server.start()
    try:
        env = {k: v for k, v in os.environ.items() if not k.startswith("VAPOR_BROWSER_")}
        home = str(Path(home).resolve())
        env.update(HOME=home, XDG_STATE_HOME=home + "/state")
        url = f"http://127.0.0.1:{site.server_port}/garden?private=discard"
        with daemon(env) as cli:
            opened = cli("open", url, "--profile", profile, "--agent-session", "fixture-job", "--reason", "Find a planting guide")
            tab = opened["tabId"]
            assert opened["profile"] == profile and opened["url"] == url, opened
            def search():
                return cli("history", "search", "notebooks", "--profile", profile)
            try:
                hits = eventually(search, lambda rows: bool(rows and rows[0]["metadata"].get("og:description")))
            except AssertionError:
                # Only this owned fixture database and synthetic page may appear in CI diagnostics.
                db = Path(home) / "Library/Application Support/VaporBrowser/History/history.sqlite"
                print("Synthetic browser tab:", opened, flush=True)
                print("Synthetic document:", cli("eval", tab, "[document.title, document.querySelector('meta[property]')?.content]"), flush=True)
                if db.is_file():
                    with sqlite3.connect(db.as_uri() + "?mode=ro", uri=True) as history:
                        for query in ("SELECT profile,source,reason FROM sessions", "SELECT url,title,substr(meta,1,256) FROM pages", "SELECT count(*) FROM visits"):
                            print("Synthetic history:", history.execute(query).fetchall(), flush=True)
                raise
            assert hits[0]["title"] == "Garden notebooks", hits[0]
            assert hits[0]["url"] == url.split("?")[0] and hits[0]["source"] == "agent"
            assert hits[0]["reason"] == "Find a planting guide" and hits[0]["agentSessionID"] == "fixture-job"
            assert hits[0]["metadata"]["og:description"] == "Planning a rose garden"
            assert cli("history", "search", "notebooks", "--desktop") == []
            read_payload, read_receipt = check_table_read(cli, f"http://127.0.0.1:{site.server_port}")
            if "--capture-only" in sys.argv[2:]:
                print("PASS: headless capture and agent search")
                sys.exit(0)
            cli("handoff", "request", tab, "--message", "https://mail.proton.me/inbox/private", reject=True)
            first = cli("handoff", "request", tab, "--message", "Review the synthetic garden page")
            uuid.UUID(first["id"])
            assert first["status"] == "needsYou"
            assert cli("handoff", "request", tab, "--message", first["message"])["id"] == first["id"]
            cli("handoff", "request", tab, "--message", "Unrelated second task", reject=True)
            cli("show", tab, "--message", "Conflicting legacy instructions", reject=True)
            assert cli("handoff", "status", first["id"])["message"] == first["message"]
            cli("show", tab, "--hide")
            eventually(lambda: cli("handoff", "status", first["id"]), lambda row: row["status"] == "cancelled")
            # The callback URL must stay excluded while later safe History API routes are indexed.
            cli("navigate", tab, f"http://127.0.0.1:{site.server_port}/oauth/callback")
            for slug in ("transplanted", "perennials"):
                cli("eval", tab, f"history.pushState(null, '', '/{slug}'); document.title = '{slug}'; true")
                eventually(lambda: cli("history", "search", slug, "--profile", profile),
                           lambda rows: any(row["url"].endswith("/" + slug) for row in rows))
            assert all("/oauth/callback" not in row["url"] for row in search())
            private = cli("open", "about:blank", "--ephemeral")["tabId"]
            cli("show", private, "--message", "First private instruction")
            cli("show", private, "--message", "Updated private instruction")
            cli("show", private, "--wait", "--message", "Different private task", reject=True)
            cli("show", private, "--hide")
            cli("close", private)
            second = cli("handoff", "request", tab, "--message", "Review the garden again")
            assert second["id"] != first["id"]
        with daemon(env) as cli:
            assert cli("read", "--json", read_payload) == read_receipt
            interrupted = cli("handoff", "status", second["id"])
            assert interrupted["status"] == "interrupted" and interrupted["finishedAt"]
            assert cli("handoff", "status", first["id"])["status"] == "cancelled"
            assert cli("history", "search", "notebooks", "--profile", profile)[0]["sessionID"] == hits[0]["sessionID"]
        print("PASS: real WebKit metadata, scoped search, repeat request, cancellation, restart and durable receipts")
    finally:
        site.shutdown()
        server.join()
