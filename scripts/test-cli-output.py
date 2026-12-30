#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Check operation arguments and CLI output using one loopback daemon and disposable storage."""
import http.server
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import uuid


CAP = 256 * 1024
binary = Path(sys.argv[1]).resolve(strict=True)
if not __debug__:
    raise RuntimeError("Enable Python assertions to verify temporary files before cleanup.")


class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_GET(self):
        if self.path not in self.server.reports:
            return self.send_error(404)
        data = json.dumps(self.server.reports[self.path]).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        command = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/mcp":
            status = {"unavailable": 503, "empty": 204, "ack": 202, 0: 200, None: 202}[command.get("id")]
            data = b'{"jsonrpc":"2.0","id":0,"result":{}}' if status == 200 else b""
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        assert self.path == "/rpc"
        self.server.commands.append(command)
        if getattr(self.server, "drop_reply", False):
            self.close_connection = True
            return
        payload = json.dumps({"ok": True, "data": self.server.data}, ensure_ascii=False).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


def check_updates(server, home):
    # spec[verify update.daemon.pending-shown]
    # Point the CLI at a second installation without registering it with launchd.
    plist = home / "Library/LaunchAgents/town.vapor.browser.plist"
    plist.parent.mkdir(parents=True, exist_ok=True)
    plist.write_bytes(plistlib.dumps({
        "ProgramArguments": [str(home / "other-copy"), "serve", "--listen", f"127.0.0.1:{server.server_port}"],
    }))
    env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home),
           "VAPOR_TELEMETRY_DISABLED": "1"}

    # The installer links the CLI into the app. Neither invocation should offer a second install.
    server.reports = {}
    bundle = home / "VaporBrowser.app/Contents"
    executable = bundle / "MacOS/vapor-browser"
    executable.parent.mkdir(parents=True)
    shutil.copy2(binary, executable)
    executable.with_name("Sparkle.framework").symlink_to(binary.with_name("Sparkle.framework"))
    (bundle / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "town.vapor.browser", "CFBundleExecutable": "vapor-browser",
        "CFBundlePackageType": "APPL", "SUFeedURL": "https://example.test/browser.xml",
        "SUEnableAutomaticChecks": True, "SUAutomaticallyUpdate": True,
    }))
    link = home / "vapor-browser"
    link.symlink_to(executable)
    for command in (executable, link):
        output = subprocess.check_output([command, "check-updates"], cwd=home, env=env, text=True, timeout=15)
        assert "https://example.test/browser.xml" in output and "enabled via Sparkle" in output, output
    disabled = subprocess.check_output([link, "check-updates"], cwd=home,
                                       env={**env, "VAPOR_DISABLE_AUTOUPDATE": "1"}, text=True, timeout=15)
    assert "Automatic updates: off" in disabled and "VAPOR_DISABLE_AUTOUPDATE" in disabled, disabled

    server.commands = []
    for args, reason in [
        (["openrouter"], "personal terminal"),
        (["openrouter", "https://example.invalid"], "Usage"),
        (["different"], "Usage"),
    ]:
        result = subprocess.run(
            [binary, "checkout", *args], cwd=home, env=env, stdin=subprocess.DEVNULL,
            text=True, capture_output=True, timeout=10,
        )
        assert result.returncode == 2 and reason in result.stderr and not result.stdout
        assert not server.commands

    def report(features):
        server.reports = {"/v1/features": features, "/health": {"version": "0.0.1"}}
        return subprocess.run(
            [binary, "check-updates"], env=env, cwd=home, text=True, capture_output=True, timeout=15, check=True,
        ).stdout.splitlines()

    for pending in (None, {"version": "0.0.2"}):
        lines = report({
            "version": "0.0.1", "daemonProtocol": {"min": 1, "max": 1}, "features": ["idle-restart"],
            "liveSessions": 0, "updatePending": pending, "updates": {"mode": "auto" if pending else "off"},
        })
        assert "Running service: v0.0.1" in lines, lines
        expected = ["Service update waiting to install: v0.0.2"] if pending else []
        assert [line for line in lines if line.startswith("Service update waiting")] == expected, lines
        assert not any("restarts into" in line for line in lines), lines
        assert any("reports no pending update" in line for line in lines) == (pending is None), lines

    # Health can succeed even when a current service returns an incomplete feature report.
    lines = report({"version": "0.0.1"})
    assert "Running service: v0.0.1 (update status unavailable)" in lines, lines
    assert not any("pending update" in line or "Service update" in line for line in lines), lines


def check_operations(server, home, url):
    # The stub records RPC commands without opening a tab or acting on a plan.
    server.data = {}
    plan = str(uuid.uuid4())
    key = "a" * 64
    target = ["sample.posts.read@1", "--profile", "work"]

    def run(*args, reject=False, drop_reply=False, uncertain=False):
        server.commands = []
        server.drop_reply = drop_reply
        result = subprocess.run(
            [binary, *args], cwd=home, capture_output=True, timeout=15,
            env={"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home),
                 "VAPOR_BROWSER_URL": url, "VAPOR_TELEMETRY_DISABLED": "1"},
        )
        if drop_reply or uncertain:
            assert result.returncode == 1 and not result.stdout, (args, result)
            assert b"Check the page" in result.stderr, (args, result.stderr)
            assert len(server.commands) == 1, server.commands
            return server.commands[0]
        if reject:
            assert not server.commands and result.returncode == 2, (args, result.returncode, server.commands)
            return
        assert result.returncode == 0 and len(server.commands) == 1, (args, result.stderr)
        if args[0] == "type" and "submission" in server.data:
            assert json.loads(result.stdout) == server.data, result.stdout
        return server.commands[0]

    for flags in [
        [], ["@e1"], ["--xy", "1"], ["--xy", "1", "nan"], ["--xy", "1", "2", "--epoch", "3"],
        ["@e1", "--xy=1,2"], ["@e1", "--epoch=3", "--xy", "1", "2"], ["--xy=1,2", "--xy=3,4"],
        ["@e1", "3", "--epoch", "4"], ["@e1", "--epoch=3", "--epoch=4"], ["@e1", "3", "extra"],
    ]:
        run("click", "tab_1", *flags, reject=True)
    for flags in [["@e1", "3"], ["@e1", "--epoch", "3"], ["--epoch=3", "@e1"]]:
        assert run("click", "tab_1", *flags) == {"click": {"tabId": "tab_1", "ref": "@e1", "epoch": 3}}
    for flags in [["--xy=1,2.5"], ["--xy", "1,2.5"], ["--xy", "1", "2.5"]]:
        assert run("click", "--url", url, "tab_1", *flags) == {"clickXY": {"tabId": "tab_1", "x": 1, "y": 2.5}}

    for flags in [
        ["@e1", "--epoch", "3", "--pointer=true"], ["--xy", "1", "2", "--pointer", "--pointer"],
        ["--pointer", "@e1", "--epoch", "3", "--xy=1,2"], ["--xy", "1", "nan", "--pointer"],
        ["--pointer", "@e1"], ["@e1", "--epoch", "3", "--pointer", "false"],
    ]:
        run("click", "tab_1", *flags, reject=True)
    # If a reply is lost after dispatch, neither resend the click nor try the other mode.
    assert "pointerClick" in run("click", "tab_1", "@e1", "--epoch", "3", "--pointer", drop_reply=True)
    for flags in [["@e1", "--epoch", "3", "--pointer"], ["--pointer", "@e1", "--epoch=3"]]:
        assert run("click", "tab_1", *flags) == {
            "pointerClick": {"tabId": "tab_1", "target": {"element": {"ref": "@e1", "epoch": 3}}}}
    for flags in [["--xy", "1", "2.5", "--pointer"], ["--pointer", "--xy=1,2.5"]]:
        assert run("click", "tab_1", *flags) == {
            "pointerClick": {"tabId": "tab_1", "target": {"point": {"x": 1, "y": 2.5}}}}

    for flags in [
        ["--epoch", "3", "--submit", "false"], ["--epoch", "3", "--submit", "0"],
        ["--submit", "0"], ["3", "--submit=false"], ["--submit=true", "3"],
        ["--epoch=3", "--submit", "--submit"], ["--epoch=3", "4"], ["3", "--epoch=3"],
        ["--epoch", "3", "--epoch", "4"], ["3", "--submt"], ["3", "extra"],
        ["--url", url, "--url", url, "3"], ["--epoch"], ["--epoch", "-1"], ["--submit"],
    ]:
        run("type", "tab_1", "@e1", "draft", *flags, reject=True)
    for flags, text, submit in [
        (["draft", "--epoch", "3"], "draft", False),
        (["draft", "3", "--submit"], "draft", True),
        (["draft", "--epoch=3", "--url", url, "--submit"], "draft", True),
        (["-42", "--submit", "--epoch=3"], "-42", True),
        (["--epoch=3", "--", "--submit"], "--submit", False),
        (["--epoch=3", "--", "--url=literal"], "--url=literal", False),
    ]:
        server.data = {"submission": "submitted"} if submit else {}
        assert run("type", "tab_1", "@e1", *flags) == {
            "type": {"tabId": "tab_1", "ref": "@e1", "text": text, "epoch": 3, "submit": submit}}

    # A transport success without a recognized outcome cannot confirm a send.
    send = ("type", "tab_1", "@e1", "", "3", "--submit")
    expected = {"type": {"tabId": "tab_1", "ref": "@e1", "text": "", "epoch": 3, "submit": True}}
    for outcome in ("submitted", "handled", "blocked", "none"):
        server.data = {"submission": outcome}
        assert run(*send) == expected
    for reply in ({}, {"submission": None}, {"submission": True}, {"submission": "unknown"}):
        server.data = reply
        assert run(*send, uncertain=True) == expected
    server.data = {}
    assert run(*send, drop_reply=True) == expected

    def op(*args, reject=False):
        return run("op", *args, reject=reject)

    op("capture", "tab_1", "--as", target[0], "--out", "scratch", "--dry-run", reject=True)
    op("capture", "tab_1", "--as", target[0], "--out", "scratch", "--dir", "other", reject=True)
    op("inspect", target[0], "extra", reject=True)
    op("list", "--domain", "example", "--domain=another", reject=True)
    op("health", "--profile", "work", "--unknown", reject=True)
    op("restore", target[0], "--base", key, "--dry-run", reject=True)
    for flags in [
        ["--cancel=true", "--no-prompt"], ["--reconcile"], ["--reconcile", "unknown"],
        ["--cancel", "--reconcile=applied"], ["--cancel", "--cancel"], ["--no-prompt", "extra"],
    ]:
        op("confirm", plan, *flags, reject=True)
    for flags in [
        ["--recover=true"], ["--recover"], ["--key"], ["--key", key, "--key=" + key],
        ["--subject", "--recover"], ["--subject="], ["--profile=other"], ["--params", "{}", "--json={}"],
        ["--dry-run"], ["--attach"], ["extra"],
    ]:
        op("run", *target, *flags, reject=True)
    op("prepare", *target, "--recover", reject=True)
    op("prepare", *target, "--max-rung", "warm_fetch", reject=True)
    # An older service would allow a personal install to shadow a bundled ID.
    package = home / "projector"
    package.mkdir()
    manifest = {"id": target[0], "summary": "Read posts.", "safety": "read",
                "allowedOrigins": ["https://example.org"], "rung2DomExtractorJS": "return {}"}
    (package / "manifest.json").write_text(json.dumps(manifest))
    (package / "project.js").write_text("export function transform() { return {ok:true,output:[]}; }")
    (package / "fixtures.json").write_text(json.dumps([
        {"name": "empty", "mode": "project_dom", "rawPayload": {}, "expectedOutput": []},
    ]))
    op("install", "--dir", package, "--dry-run", reject=True)
    op("install", "--dir", package, "--from", package, reject=True)
    assert op("install", "--from", package)["opInstall"]["package"]["manifest"]["id"] == target[0]
    manifest["id"] = "threads.profile.read@1"
    (package / "manifest.json").write_text(json.dumps(manifest))
    op("install", "--dir", package, reject=True)
    cancel = op("confirm", plan, "--cancel")["opConfirm"]["_0"]
    assert not cancel["approve"] and not cancel["promptInWindow"]
    reconcile = op("confirm", plan, "--reconcile=absent")["opConfirm"]["_0"]
    assert reconcile["reconcileReadback"] == "absent" and not reconcile["promptInWindow"]
    lookup = op("run", *target, "--key=" + key, "--recover", "--subject", "@reader")["opRun"]["_0"]
    assert lookup["recover"] and lookup["key"] == key and lookup["expectedSubject"] == "@reader"
    for name in ["first.png", "second.png"]:
        (home / name).write_bytes(b"\x89PNG\r\n\x1a\n" + name.encode())
    for verb, command in [("run", "opRun"), ("prepare", "opPrepare")]:
        request = op(verb, *target, "--attach", "first.png", "--json={}", "--attach=second.png")[command]["_0"]
        assert [a["filename"] for a in request["attachments"]] == ["first.png", "second.png"]


def exercise(server, home):
    assert server.server_port != 7846
    check_updates(server, home)
    url = f"http://127.0.0.1:{server.server_port}"
    check_operations(server, home, url)
    marker = uuid.uuid4().hex

    # A notification needs no reply. An identified call must never leave
    # the client waiting when the HTTP peer sends no response body.
    requests = [{"jsonrpc": "2.0", "method": "notifications/initialized"}]
    requests += [{"jsonrpc": "2.0", "id": key, "method": "ping"} for key in ("unavailable", "empty", "ack", 0)]
    bridge = subprocess.run(
        [binary, "mcp", "--url", url],
        input="\n".join(map(json.dumps, requests)), text=True, capture_output=True, timeout=15, check=True,
        env={"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home),
             "VAPOR_BROWSER_URL": url, "VAPOR_TELEMETRY_DISABLED": "1"}, cwd=home,
    )
    replies = [json.loads(line) for line in bridge.stdout.splitlines()]
    assert [r["id"] for r in replies] == ["unavailable", "empty", "ack", 0], replies
    for reply, status in zip(replies[:3], (503, 204, 202)):
        assert str(status) in reply["error"]["message"], reply
    assert replies[-1]["result"] == {}

    def run(data, command, *flags, fail=False, limit=False):
        server.data = data
        server.commands = []
        argv = [binary, command, "tab_1", *flags, "--url", url]
        if limit:
            # Restrict file writes by this child alone. Never change a shared temp directory.
            argv = [sys.executable, "-c", """
import os, resource, signal, sys
signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
resource.setrlimit(resource.RLIMIT_FSIZE, (4096, 4096))
os.execv(sys.argv[1], sys.argv[1:])
""", *argv]
        proc = subprocess.run(
            argv,
            env={"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home),
                 "VAPOR_BROWSER_URL": url, "VAPOR_TELEMETRY_DISABLED": "1"},
            cwd=home, capture_output=True, timeout=15,
        )
        expected = {"tabId": "tab_1"}
        if command == "logs":
            expected["clear"] = "--clear" in flags
        assert server.commands == [{command: expected}], server.commands
        assert proc.returncode == int(fail), (proc.returncode, proc.stderr[:160])
        assert proc.stdout.endswith(b"\n") and len(proc.stdout) - 1 <= CAP
        return proc.stdout[:-1]

    def read_spill(receipt, expected, label):
        # Foundation can select the per-user temporary directory on macOS despite TMPDIR.
        path = Path(receipt["spillPath"])
        assert path.parent.name == "vapor-browser-output" and path.name.startswith(label + "-")
        assert path.suffix == ".json" and not path.is_symlink() and not path.parent.is_symlink()
        info = path.stat()
        assert info.st_uid == path.parent.stat().st_uid == os.geteuid()
        assert stat.S_ISREG(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o600
        assert stat.S_IMODE(path.parent.stat().st_mode) == 0o700
        saved = path.read_bytes()
        assert marker.encode() in saved and json.loads(saved) == expected
        assert path.lstat().st_ino == info.st_ino and info.st_nlink == 1
        path.unlink()
        return saved

    def snapshot(text):
        return {"tabId": "tab_1", "title": "Fixture", "url": "https://example.invalid/",
                "profile": marker, "epoch": 5, "elements": [], "textPreview": text}

    def logs(text):
        return [{"kind": "networkError", "message": marker + text, "timestampMs": 1}]

    for make, args in [(snapshot, ("snapshot", "--json")), (logs, ("logs",))]:
        # Measure framing separately so the payload reaches the exact byte limit.
        base = run(make(""), *args)
        assert json.loads(base) == make("")
        exact = make("x" * (CAP - len(base)))
        inline = run(exact, *args)
        assert len(inline) == CAP and json.loads(inline) == exact

        for payload in (make("x" * (CAP + 1 - len(base))), make('雪"🚀\n' * 40000)):
            response = run(payload, *args)
            assert b"\n" not in response
            receipt = json.loads(response)
            assert receipt["truncated"] is True
            saved = read_spill(receipt, payload, args[0])
            assert len(saved) == receipt["totalBytes"] > CAP
            preview = receipt["preview"].encode()
            assert 0 < len(preview) <= 16 * 1024 and saved.startswith(preview)

    tree = home / "tree.txt"
    summary = run(snapshot(""), "snapshot", "--out", tree)
    assert summary.startswith(f"Saved snapshot to {tree}\n".encode()) and b"Fixture" in summary
    title = "雪" * 100000
    summary = run({**snapshot(""), "title": title}, "snapshot", "--out", tree)
    assert title in tree.read_text()
    assert summary == f"Saved snapshot to {tree} ({tree.stat().st_size} bytes)".encode()

    large = snapshot("雪" * 90000)
    out = home / 'quoted "path".json'
    receipt = json.loads(run(large, "snapshot", "--json", "--out", out))
    assert receipt == {"path": str(out), "totalBytes": out.stat().st_size}
    assert json.loads(out.read_bytes()) == large
    failure = json.loads(run(large, "snapshot", "--json", "--out", home, fail=True))
    assert failure["error"] and str(home) not in failure["error"]
    fallback = {"tabId": "tab_1", "extra": marker + "x" * CAP}
    read_spill(json.loads(run(fallback, "snapshot")), fallback, "snapshot")
    assert b"Fixture" in run(snapshot(""), "snapshot")
    # Long replies can use a preceding element's field types as hints.
    # Preserve unknown fields, changes of type and exact integers in JSON.
    rows = [{"ref": "@e1", "role": "link", "disabled": True, "extra": 1.25},
            {"ref": "@e2", "role": "button", "disabled": False, "extra": 9007199254740993},
            {"ref": "@e3", "disabled": None, "future": ["a", "b", 1, None], "extra": "new"}]
    page = {**snapshot(""), "elements": rows}
    assert json.loads(run(page, "snapshot", "--json")) == page
    assert json.loads(run(rows, "logs", "--clear")) == rows
    assert json.loads(run(logs("ok"), "logs", "--clear")) == logs("ok")
    entries = [{"kind": "networkError", "timestampMs": i, "message": marker + "家" * 460,
                "url": "https://example.invalid/" + "家" * 460, "status": 500} for i in range(100)]
    receipt = json.loads(run(entries, "logs", "--clear"))
    assert len(read_spill(receipt, entries, "logs")) == receipt["totalBytes"] > CAP

    for flags in (["--out", "--json"], ["--out"], ["--out="], ["--out", ""],
                  ["--out", "first", "--out=second"]):
        server.commands = []
        proc = subprocess.run(
            [binary, "snapshot", "tab_1", "--url", url, *flags],
            env={"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home),
                 "VAPOR_BROWSER_URL": url, "VAPOR_TELEMETRY_DISABLED": "1"},
            cwd=home, capture_output=True, timeout=15,
        )
        assert not server.commands and proc.returncode == 2
        assert not proc.stdout and b"--out" in proc.stderr
        assert not any((home / name).exists() for name in ["--json", "first", "second"])

    assert json.loads(run([], "logs", "--clear", limit=True)) == []
    for data, args in [(large, ("snapshot", "--json")), (logs("x" * CAP), ("logs",)),
                       (logs("x" * CAP), ("logs", "--clear"))]:
        failure = json.loads(run(data, *args, fail=True, limit=True))
        assert failure["truncated"] is True and failure["totalBytes"] > CAP
        assert "spillPath" not in failure and str(home) not in failure["error"]
        assert ("cleared" in failure["error"]) == ("--clear" in args)
        assert 0 < len(failure["preview"].encode()) <= 16 * 1024


with tempfile.TemporaryDirectory() as directory, http.server.HTTPServer(("127.0.0.1", 0), Fixture) as daemon:
    thread = threading.Thread(target=daemon.serve_forever, kwargs={"poll_interval": 0.02})
    thread.start()
    try:
        exercise(daemon, Path(directory).resolve())
    finally:
        daemon.shutdown()
        thread.join(timeout=5)
        assert not thread.is_alive(), "loopback server did not stop"

print("Operation arguments, snapshot and log output, and write failure checks passed.")
