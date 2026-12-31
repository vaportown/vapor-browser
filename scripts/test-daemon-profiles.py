#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Check a fresh profile list, the installed MCP launcher, and changes to saved logins."""
import hashlib
import json
import os
import plistlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request

from ports import free_port

binary = Path(sys.argv[1]).resolve()
assert binary.is_file(), f"Missing vapor-browser executable: {binary}"

port = free_port()
base = f"http://127.0.0.1:{port}"


def get(path):
    with urllib.request.urlopen(f"{base}{path}", timeout=10) as response:
        return response.status, json.loads(response.read())


def check_system_profiles(home, cli, tool):
    """Remove and restore a login while the same daemon serves open tabs."""
    pool = home / ".config/vapor/pool.json"
    pool.parent.mkdir(parents=True, exist_ok=True)
    name = "claude:sample-2"

    def save(*names):
        staged = pool.with_suffix(".tmp")
        staged.write_text(json.dumps({"accounts": [{"id": key} for key in names]}))
        staged.replace(pool)

    def command(*args):
        answer = cli(*args)
        assert answer.returncode == 0, (args, answer.stderr)
        return json.loads(answer.stdout)

    def profiles():
        result = command("profiles")["profiles"]
        assert result == tool("browser_profiles", {})["profiles"]
        return {entry["profile"]: entry for entry in result}

    save(name, "codex:unused")
    assert set(profiles()) == {"default"}
    first, second = [command("open", "about:blank", "--profile", name)["tabId"] for _ in range(2)]
    saved = profiles()[name]
    assert saved["openTabs"] == 2
    save("claude:sample")
    command("close", first)
    assert profiles()[name]["openTabs"] == 1
    command("close", second)
    assert set(profiles()) == {"default"}
    save(name)
    restored = profiles()[name]
    assert restored["openTabs"] == 0 and restored["storeId"] == saved["storeId"]
    save()
    assert set(profiles()) == {"default"}
    pool.write_text("{")
    assert profiles()[name]["storeId"] == saved["storeId"]
    print("PASS: system profiles follow saved logins and keep open tabs and their original stores")


def check_mcp_launcher(home):
    # Serve a pinned archive from disk. The bundle points to the same build as the private daemon.
    bundle = home / "VaporBrowser.app"
    executable = bundle / "Contents/MacOS/vapor-browser"
    executable.parent.mkdir(parents=True)
    executable.symlink_to(binary)
    (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "town.vapor.browser"}))
    archive = home / "VaporBrowser-1.2.3-macos.zip"
    subprocess.run(["ditto", "-ck", "--keepParent", bundle, archive], check=True)
    (home / "SHA256SUMS").write_text(f"{hashlib.sha256(archive.read_bytes()).hexdigest()}  {archive.name}\n")
    curl = home / "curl"
    curl.write_text('#!/bin/sh\ncp "$HOME/${2##*/}" "$4"\n')
    curl.chmod(0o755)

    prefix = home / "custom prefix"
    env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home),
           "PATH": f"{home}:{prefix}:/usr/bin:/bin", "VAPOR_BROWSER_URL": base,
           "VAPOR_TELEMETRY_DISABLED": "1", "VAPOR_DISABLE_UPDATES": "1"}
    install = ["sh", Path(__file__).with_name("install.sh").resolve(),
               "--version", "1.2.3", "--prefix", prefix, "--no-agent-rules"]
    subprocess.run(install, env=env, cwd=home, check=True, capture_output=True, timeout=15)
    launcher = prefix / "vapor-browser-mcp"
    assert os.access(launcher, os.X_OK), launcher
    # A different installation earlier on PATH must not take the connection.
    (home / "vapor-browser").symlink_to("/usr/bin/false")
    request = {"jsonrpc": "2.0", "method": "initialize", "id": 1,
               "params": {"protocolVersion": "2024-11-05", "capabilities": {},
                          "clientInfo": {"name": "fixture", "version": "1"}}}
    # spec[verify identity.local.not-needed]
    result = subprocess.run(["vapor-browser-mcp"], env=env, cwd=home, check=True, timeout=15,
                            input=json.dumps(request) + "\n", capture_output=True, text=True)
    reply = json.loads(result.stdout)
    assert reply["id"] == 1 and reply["result"]["serverInfo"]["name"] == "vapor-browser", reply

    subprocess.run(install, env=env, cwd=home, check=True, capture_output=True, timeout=15)
    marker = home / "Applications/VaporBrowser.app/keep"
    marker.touch()

    # Extraction succeeds, but copying to the destination volume runs out of space.
    ditto = home / "ditto"
    ditto.write_text('#!/bin/sh\nif [ "$1" = -xk ]; then exec /usr/bin/ditto "$@"; fi\nexit 1\n')
    ditto.chmod(0o755)
    interrupted = subprocess.run(install, env=env, cwd=home, timeout=15, capture_output=True)
    assert interrupted.returncode != 0 and marker.exists(), "failed copy removed the working app"
    assert list(marker.parent.parent.iterdir()) == [marker.parent]
    ditto.unlink()

    def check_conflict(path):
        conflict = subprocess.run(install, env=env, cwd=home, timeout=15, capture_output=True, text=True)
        assert conflict.returncode != 0 and str(path) in conflict.stderr, conflict
        assert marker.exists(), "conflict replaced the installed app"

    # Interrupt between the renames. The previous app comes back with the same contents.
    move = home / "mv"
    move.write_text('#!/bin/sh\ncase "$1" in */.vapor-browser.*/VaporBrowser.app) exit 1 ;; esac\nexec /bin/mv "$@"\n')
    move.chmod(0o755)
    # The temporary download volume can fail too. Restore before cleaning it.
    remove = home / "rm"
    remove.write_text('#!/bin/sh\ncase "$2" in */.vapor-browser.*) exec /bin/rm "$@" ;; esac\nexit 1\n')
    remove.chmod(0o755)
    failed = subprocess.run(install, env=env, cwd=home, timeout=15, capture_output=True)
    assert failed.returncode != 0 and marker.exists() and b"Restored" in failed.stderr, failed
    move.unlink()
    remove.unlink()
    info = marker.parent / "Contents/Info.plist"
    original = info.read_bytes()
    info.write_bytes(plistlib.dumps({"CFBundleIdentifier": "example.other"}))
    check_conflict(marker.parent)
    info.write_bytes(original)

    launcher.unlink()
    launcher.write_text("private command")
    check_conflict(launcher)
    assert launcher.read_text() == "private command"
    launcher.unlink()
    launcher.symlink_to(curl)
    before = curl.read_bytes()
    check_conflict(launcher)
    assert launcher.is_symlink() and curl.read_bytes() == before

    launcher.unlink()
    cli = prefix / "vapor-browser"
    cli.unlink()
    for other in [curl, home / "missing"]:
        cli.symlink_to(other)
        check_conflict(cli)
        assert cli.is_symlink() and cli.readlink() == other
        cli.unlink()
    cli.write_text("keep")
    check_conflict(cli)
    assert cli.read_text() == "keep"
    cli.unlink()
    cli.mkdir()
    check_conflict(cli)
    assert not any(cli.iterdir())


with tempfile.TemporaryDirectory(prefix="vapor-browser-profiles-") as home:
    # Start through the same CLI link the installer creates. This build has a
    # feed, but the opt-out must win without any contact with the feed.
    app = Path(home) / "Service.app/Contents"
    executable = app / "MacOS/vapor-browser"
    executable.parent.mkdir(parents=True)
    shutil.copy2(binary, executable)
    executable.with_name("Sparkle.framework").symlink_to(binary.with_name("Sparkle.framework"))
    (app / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "town.vapor.browser.fixture", "CFBundleExecutable": "vapor-browser",
        "CFBundlePackageType": "APPL", "SUFeedURL": "https://example.test/browser.xml",
        "SUEnableAutomaticChecks": True, "SUAutomaticallyUpdate": True,
    }))
    link = Path(home) / "service-link"
    link.symlink_to(executable)
    environment = dict(os.environ, HOME=home, CFFIXED_USER_HOME=home, XDG_STATE_HOME=f"{home}/state",
                       VAPOR_DISABLE_UPDATES="1", VAPOR_TELEMETRY_DISABLED="1")
    environment.pop("VAPOR_BROWSER_URL", None)
    daemon = subprocess.Popen(
        [str(link), "serve", "--listen", f"127.0.0.1:{port}"],
        env=environment, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    try:
        deadline = time.monotonic() + 20
        while True:
            assert daemon.poll() is None, f"daemon exited early ({daemon.returncode}): {daemon.stdout.read()}"
            try:
                status, health = get("/health")
                break
            except OSError:
                assert time.monotonic() < deadline, "daemon never answered /health"
                time.sleep(0.2)
        assert status == 200 and health["status"] == "ok", health

        status, features = get("/v1/features")
        assert status == 200 and features["updates"]["mode"] == "off", features
        assert "VAPOR_DISABLE_UPDATES" in features["updates"]["reason"], features

        status, body = get("/profiles")
        assert status == 200 and body["ok"], body
        profiles = body["data"]["profiles"]
        assert [entry["profile"] for entry in profiles] == ["default"], profiles
        assert profiles[0]["openTabs"] == 0, profiles

        # Passkey commands that are refused before any keychain lookup: this check never reads a keychain.
        def cli(*args):
            return subprocess.run([str(binary), *args, "--url", base], env=environment,
                                  capture_output=True, text=True, timeout=30)
        def tool(name, arguments):
            body = {"jsonrpc": "2.0", "id": 2, "method": "tools/call",
                    "params": {"name": name, "arguments": arguments}}
            request = urllib.request.Request(base + "/mcp", data=json.dumps(body).encode(),
                                             headers={"Content-Type": "application/json"})
            with urllib.request.urlopen(request, timeout=15) as response:
                reply = json.load(response)["result"]
                assert not reply.get("isError"), reply
                return json.loads(reply["content"][0]["text"])

        catalog = tool("browser_profiles", {})
        assert catalog["profiles"] == profiles and "chart" in catalog["icons"]
        assert cli("profile-icon", "default", "chart").returncode == 0
        assert tool("browser_profiles", {})["profiles"][0]["icon"] == "chart"
        assert cli("profile-icon", "default", "favicon:https://bad.example/key").returncode != 0
        assert cli("profile-icon", "default", "unknown").returncode != 0
        assert cli("profile-icon", "default", "work", "--other", "key").returncode == 2
        assert tool("browser_profiles", {})["profiles"][0]["icon"] == "chart"
        assert tool("browser_profile_icon", {"profile": "default", "icon": "auto"})["icon"] == "auto"
        assert tool("browser_profiles", {})["profiles"][0]["icon"] == "auto"
        assert tool("browser_sessions", {"profile": "default"}) == []
        sessions = cli("history", "sessions", "--profile", "default")
        assert sessions.returncode == 0 and json.loads(sessions.stdout) == [], sessions
        bad_id = cli("history", "sessions", "--profile", "default", "--session", "not-an-id")
        assert bad_id.returncode == 2 and "session ID" in bad_id.stderr, bad_id
        usage = cli("passkeys")
        assert usage.returncode == 2 and "Usage" in usage.stderr, usage
        ephemeral = cli("passkeys", "ephemeral:tab_1")
        assert ephemeral.returncode == 1 and "Ephemeral tabs keep passkeys in memory" in ephemeral.stderr, ephemeral
        invalid = cli("passkeys", "delete", "work", "not+base64url")
        assert invalid.returncode == 1 and "credential ID" in invalid.stderr, invalid

        check_mcp_launcher(Path(home).resolve())
        check_system_profiles(Path(home), cli, tool)
        time.sleep(1)
        assert daemon.poll() is None, f"daemon crashed after /profiles ({daemon.returncode})"
        status, health = get("/health")
        assert status == 200 and health["status"] == "ok", health
        print("PASS: a fresh daemon lists profiles, initializes MCP through the launcher, and stays up")
    finally:
        daemon.terminate()
        try:
            daemon.wait(timeout=10)
        except subprocess.TimeoutExpired:
            daemon.kill()
            daemon.wait()
