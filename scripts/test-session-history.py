#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Exercise history and reconnectable handoffs on a disposable Mac UI runner with an isolated daemon."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import base64
import hashlib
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


navigate_picker = threading.Event()


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        body = b'<title>Garden notebooks</title><meta property="og:description" content="Planning a rose garden">'
        if self.path == "/charts":
            body = (b'<button type="button">Export</button><script>'
                    b'fetch("/wait-for-change").then(() => history.pushState(null, "", "/changed"))</script>')
        elif self.path == "/wait-for-change":
            navigate_picker.wait(timeout=30)
            body = b""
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
session = json.loads((Path(__file__).resolve().parents[1] / "Tests/Fixtures/browser-session.json").read_text())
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
def daemon(env, *options):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    base = f"http://127.0.0.1:{port}"
    process = subprocess.Popen([binary, "serve", "--listen", f"127.0.0.1:{port}", *options], env=env)
    try:
        def health():
            assert process.poll() is None, "Fixture daemon exited before health"
            try:
                with client.open(base + "/health", timeout=2) as response:
                    return response.status
            except OSError:
                return 0

        eventually(health, lambda status: status == 200)

        def cli(*args, reject=False, **overrides):
            result = subprocess.run([binary, *args, "--url", base], check=False, env={**env, **overrides}, text=True,
                                    capture_output=True, timeout=35)
            if reject:
                assert result.returncode != 0, f"Unexpected success for {args[0]}"
                return result.stderr
            assert result.returncode == 0, (args[0], result.stderr)
            return json.loads(result.stdout)

        def mcp(tool, fields, invalid=False, **overrides):
            payload = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                       "params": {"name": tool, "arguments": fields}}
            result = subprocess.run([binary, "mcp", "--url", base], input=json.dumps(payload) + "\n",
                                    env={**env, **overrides}, text=True, capture_output=True, timeout=15, check=True)
            reply = json.loads(result.stdout)
            if invalid:
                assert reply.get("error", {}).get("code") == -32602, reply
                return
            return reply["result"]

        def rpc(value, reject=False, headers=None):
            req = urllib.request.Request(base + "/rpc", data=json.dumps(value).encode(),
                                         headers={"Content-Type": "application/json", **(headers or {})})
            with client.open(req, timeout=8) as response:
                envelope = json.load(response)
                assert envelope["ok"] != reject, envelope.get("error")
                return envelope.get("data")

        def pick(tab):
            return subprocess.Popen([binary, "pick", tab, "--message", "Which chart?", "--url", base],
                                    env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)

        cli.rpc = rpc
        cli.mcp = mcp
        cli.pick = pick
        yield cli
    finally:
        if process.poll() is None:
            process.terminate()
        process.wait(timeout=15)


# spec[verify view.browser.profile-isolated+2]
def check_two_profiles(cli, url, linked):
    """Two sessions on the same site. Only their own tab follows each session."""
    other = {**session["other"], "VAPOR_SESSION_ID": "second-wrapper"}
    second = cli("open", url, "--profile", profile + "-other", **other)["tabId"]
    first = linked["tabId"]
    try:
        def marker(tab, value):
            # This page belongs to the loopback fixture. Use a harmless page preference.
            reply = cli.rpc({"eval": {"tabId": tab, "expression":
                f"localStorage.setItem('flower', '{value}'); localStorage.getItem('flower')"}})
            assert reply["value"] == value

        marker(first, "rose")
        marker(second, "violet")
        assert cli.rpc({"eval": {"tabId": first, "expression": "localStorage.getItem('flower')"}})["value"] == "rose"
        left, = cli("context", **session["rotation"])
        right, = cli("context", **other)
        assert left == linked and right["tabId"] == second and left["link"] != right["link"]
        cli("context", right["documentId"], reject=True)
        cli("context", left["documentId"], reject=True, **other)
        cli.rpc({"focusSessionRequest": {"link": right["link"], "requestId": "a" * 64}}, reject=True)
        assert cli.rpc({"sessionNeeds": {}}) == []
    finally:
        cli("close", second, **other)
    assert cli("context", **other) == []
    assert cli("context") == [linked]
    print("PASS: two profiles on one site, separate session destinations, and return after close", flush=True)


def check_replaced_wait(cli, tab):
    """Two clients reuse a tab on the disposable UI runner."""
    def show(message):
        return cli.rpc({"presentWindow": {"tabId": tab, "message": message, "now": True, "claim": False}})["waitToken"]

    def hide():
        cli.rpc({"showWindow": {"tabId": tab, "visible": False}})

    with ThreadPoolExecutor(max_workers=1) as pool:
        waiting = pool.submit(cli.mcp, "browser_show_window", {
            "tabId": tab, "message": "First review", "now": True, "wait": True})
        eventually(lambda: cli.rpc({"listWindows": {}}),
                   lambda rows: any(r["tabId"] == tab and r.get("handoff") == "needsYou" for r in rows))
        first = show("First review")
        hide()
        second = show("Second review")
        assert second != first
        pending = cli.rpc({"awaitHandoff": {"tabId": tab, "timeoutSecs": 0}})
        assert pending["status"] == "needsYou" and pending["waitToken"] == second
        cli.rpc({"eval": {"tabId": tab, "expression": "document.title = 'Replacement page'; true"}})
        hide()
        answer = waiting.result()
        # The first poll can observe its own cancellation before a replacement.
        if answer.get("isError"):
            assert "replaced" in answer["content"][0]["text"], answer
        else:
            assert json.loads(answer["content"][0]["text"])["status"] == "cancelled", answer
        assert "Replacement page" not in str(answer), answer
        assert "replaced" in cli("handoff", "wait", tab, "--token", first, reject=True)
        assert cli("handoff", "wait", tab, "--token", second)["status"] == "cancelled"
        assert cli.mcp("browser_await_handoff", {"tabId": tab, "waitToken": first})["isError"]
    print("PASS: CLI and MCP waits stay with their own handoff on one WebKit tab", flush=True)
    return {"awaitHandoff": {"tabId": tab, "token": second, "timeoutSecs": 0}}


# spec[verify view.browser.expand]
def check_two_requests(cli, url, primary, link, digest):
    """On the disposable UI runner, replace one handoff while the other waits."""
    other = {**session["other"], "VAPOR_SESSION_ID": "second-wrapper"}
    tab = cli("open", url, "--profile", profile + "-other", **other)["tabId"]
    other_link, = [row["link"] for row in cli("context", **other) if row["tabId"] == tab]

    def focus(owner, request, reject=False):
        result = cli.rpc({"focusSessionRequest": {"link": owner, "requestId": request}}, reject=reject)
        if not reject:
            assert result is True

    def request(message):
        handoff = cli("handoff", "request", tab, "--message", message, **other)
        rows = cli.rpc({"sessionNeeds": {}})
        assert len(rows) == 2
        active, = [row for row in rows if row["link"] == other_link]
        return handoff["id"], active["requestId"]

    try:
        first, old = request("Check the second garden")
        focus(link, old, reject=True)
        focus(other_link, digest, reject=True)
        focus(other_link, old)
        cli("show", tab, "--hide", **other)
        eventually(lambda: cli("handoff", "status", first, **other), lambda r: r["status"] == "cancelled")
        _, current = request("Check the second garden again")
        assert old != current
        focus(other_link, old, reject=True)
        focus(other_link, current)
        focus(link, digest)
        assert cli("handoff", "status", primary)["status"] == "needsYou"
    finally:
        cli("show", tab, "--hide", **other)
        cli("close", tab, **other)
    eventually(lambda: cli.rpc({"sessionNeeds": {}}), lambda rows: [r["requestId"] for r in rows] == [digest])
    print("PASS: two pending requests, wrong window declined, replacement and cancellation", flush=True)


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
        env.update(HOME=home, XDG_STATE_HOME=home + "/state", **session["launch"])
        url = f"http://127.0.0.1:{site.server_port}/garden?private=discard"
        # spec[verify view.browser.profile-isolated+2]
        with daemon(env, "--max-tabs", "1") as cli:
            tab = cli("open", "about:blank", "--ephemeral")["tabId"]
            before = cli("tabs")
            assert [row["tabId"] for row in before] == [tab]
            cli.mcp("browser_open", {"ephemereal": True}, invalid=True)
            cli.mcp("browser_open", {"profile": ["work"]}, invalid=True)
            cli.mcp("browser_tabs", {"profile": "bad/name"}, invalid=True)
            cli("tabs", "--profile", "bad/name", reject=True)
            cli("tabs", "--proflie", "work", reject=True)
            cli("open", "--ephemereal", reject=True)
            assert cli("tabs") == before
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
            summary, = cli("history", "sessions", "--profile", profile)
            session_id = summary["session"]["id"]
            assert session_id == hits[0]["sessionID"] and summary["lastVisit"]["url"] == hits[0]["url"]
            assert cli("history", "sessions", "--profile", "other", "--session", session_id) == []
            visits = cli.mcp("browser_sessions", {"profile": profile, "session": session_id})
            assert json.loads(visits["content"][0]["text"])[0]["url"] == hits[0]["url"]
            profiles = json.loads(cli.mcp("browser_profiles", {})["content"][0]["text"])["profiles"]
            assert any(p["profile"] == profile and p["openTabs"] == 1 for p in profiles)
            origin = f"http://127.0.0.1:{site.server_port}"
            read_payload, read_receipt = check_table_read(cli, origin)
            # The history label is independent of the wrapper. Changing the
            # provider preserves the context. A different session gets none.
            linked, = cli("context")
            assert linked["tabId"] == tab and linked["origin"] == origin and linked["canPreview"]
            link = session["link"]
            assert linked["link"] == link
            assert "discard" not in json.dumps(linked)
            assert cli.rpc({"sessionTabs": {}}) == [linked]
            ref = linked["documentId"]
            assert cli("context", ref, **session["rotation"]) == [linked]
            context = cli.mcp("browser_context", {"id": ref}, **session["rotation"])
            assert json.loads(context["content"][0]["text"]) == [linked]
            assert cli.mcp("browser_context", {"id": ref}, VAPOR_SESSION_ID="other")["isError"]
            scoped = base64.b64encode(json.dumps(link).encode()).decode()
            cli.rpc({"sessionTabs": {}}, reject=True, headers={"X-Vapor-Session": scoped})
            cli.rpc({"sessionNeeds": {}}, reject=True, headers={"X-Vapor-Session": scoped})
            assert cli("context", **session["other"]) == []
            check_two_profiles(cli, url, linked)
            cli("context", ref, VAPOR_SESSION_ID="other-wrapper", reject=True)
            cli("context", "bad-id", reject=True)
            action = dict(tabId=tab, documentId=ref, link=link, action="preview")
            preview = cli.rpc({"sessionTabAction": action})
            assert base64.b64decode(preview["preview"])[:2] == bytes([255, 216])
            cli.rpc({"sessionTabAction": dict(action, link=session["unrelated"])}, reject=True)
            cli("eval", tab, "document.body.append(document.createElement('textarea')); true")
            assert not cli.rpc({"sessionTabAction": action}).get("preview")
            cli("navigate", tab, origin + "/garden?new=1")
            cli("context", ref, reject=True)
            cli.rpc({"sessionTabAction": action}, reject=True)
            assert cli.rpc({"sessionNeeds": {}}) == []
            print("PASS: linked tab, provider switch, preview, form exclusion, and navigation", flush=True)
            if "--capture-only" in sys.argv[2:]:
                print("PASS: headless capture and agent search")
                sys.exit(0)
            # This part brings the native picker forward on the disposable UI runner.
            charts = cli("open", origin + "/charts", "--profile", profile)["tabId"]
            cli("pick", charts, "--message", "Which chart?", reject=True, **session["other"])
            picker = cli.pick(charts)
            try:
                need, = eventually(lambda: cli.rpc({"sessionNeeds": {}}), bool)
                assert set(need) == {"link", "requestId", "kind", "shared"}
                assert need["link"] == link and need["kind"] == "pick" and not need["shared"]
                assert len(need["requestId"]) == 64
                waiting, = [t for t in cli.rpc({"sessionTabs": {}}) if t["tabId"] == charts]
                assert waiting["requestId"] == need["requestId"] and not waiting["canPick"]
                assert not waiting["canPreview"] and not waiting.get("selection")
                navigate_picker.set()
                out, err = picker.communicate(timeout=15)
                assert picker.returncode == 0, err
                assert json.loads(out) == {"status": "cancelled", "tabId": charts}, out
                assert cli.rpc({"sessionNeeds": {}}) == []
            finally:
                navigate_picker.set()
                if picker.poll() is None:
                    picker.terminate()
                    picker.wait(timeout=5)
            cli("close", charts)
            print("PASS: agent pick, exclusive control, and cancellation on navigation", flush=True)
            cli("handoff", "request", tab, "--message", "https://mail.proton.me/inbox/private", reject=True)
            first = cli("handoff", "request", tab, "--message", "Review the synthetic garden page")
            uuid.UUID(first["id"])
            assert first["status"] == "needsYou"
            digest = hashlib.sha256(("vapor.browser.request.v1:" + first["id"]).encode()).hexdigest()
            assert cli.rpc({"sessionNeeds": {}}) == [
                {"link": link, "requestId": digest, "kind": "handoff", "shared": False}]
            target, = cli.rpc({"sessionTabs": {}})
            assert target["requestId"] == digest and not target["canPreview"] and not target["canPick"]
            focus = {"action": "focus", "requestId": digest, "link": link, "tabId": tab,
                     "documentId": target["documentId"]}
            cli.rpc({"sessionTabAction": dict(focus, requestId="0" * 64)}, reject=True)
            assert cli.rpc({"sessionTabAction": focus})["tab"]["requestId"] == digest
            assert cli("handoff", "status", first["id"])["status"] == "needsYou"
            assert cli("handoff", "request", tab, "--message", first["message"])["id"] == first["id"]
            cli("handoff", "request", tab, "--message", "Unrelated second task", reject=True)
            cli("show", tab, "--message", "Conflicting legacy instructions", reject=True)
            assert cli("handoff", "status", first["id"])["message"] == first["message"]
            check_two_requests(cli, url, first["id"], link, digest)
            cli("show", tab, "--hide")
            eventually(lambda: cli("handoff", "status", first["id"]), lambda row: row["status"] == "cancelled")
            assert cli.rpc({"sessionNeeds": {}}) == []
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
            closed_wait = check_replaced_wait(cli, private)
            cli("close", private)
            cli.rpc(closed_wait, reject=True)
            second = cli("handoff", "request", tab, "--message", "Review the garden again")
            assert second["id"] != first["id"]
        with daemon(env) as cli:
            cli.rpc(closed_wait, reject=True)
            assert cli("read", "--json", read_payload) == read_receipt
            assert cli("context") == [] and cli.rpc({"sessionNeeds": {}}) == []
            interrupted = cli("handoff", "status", second["id"])
            assert interrupted["status"] == "interrupted" and interrupted["finishedAt"]
            assert cli("handoff", "status", first["id"])["status"] == "cancelled"
            assert cli("history", "search", "notebooks", "--profile", profile)[0]["sessionID"] == hits[0]["sessionID"]
        print("PASS: real WebKit metadata, scoped search, repeat request, cancellation, restart and durable receipts")
    finally:
        site.shutdown()
        server.join()
