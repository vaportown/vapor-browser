#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Hardening checks against a private daemon on a free port with a temporary HOME.

Covers page-initiated navigation to non-http(s) URLs, leaked tabs after a failed open,
server-side screenshot writes, HTTP body framing, the connection cap, and MCP edge cases.
Never touches the daemon on 7846 and only opens ephemeral, hidden tabs.
"""
import argparse
import http.server
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

from ports import free_port

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("binary", type=Path)
parser.add_argument("--group", choices=("transport", "pages", "enter", "buttons", "editing", "requests"))
args = parser.parse_args()
binary = args.binary.resolve()
assert binary.is_file(), f"Missing vapor-browser executable: {binary}"


port = free_port()
base = f"http://127.0.0.1:{port}"
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def request(method, path, body=None, headers=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(f"{base}{path}", data=data, method=method, headers=headers or {})
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with opener.open(req, timeout=40) as response:
            return response.status, response.headers, response.read()
    except urllib.error.HTTPError as error:
        return error.code, error.headers, error.read()


def rpc(command):
    status, _, raw = request("POST", "/rpc", command)
    assert status == 200, (status, raw)
    return json.loads(raw)


def check_conditional_route(tab):
    """Keep the sign-in request made on the new route, then cancel it on departure."""
    def evaluate(expression):
        reply = rpc({"eval": {"tabId": tab, "expression": expression}})
        assert reply["ok"], reply
        return reply["data"]["value"]

    def wait_for(field):
        deadline = time.monotonic() + 10
        while True:
            result = evaluate("JSON.stringify(window.routeTest)")
            state = json.loads(result)
            if state.get(field):
                return state
            assert time.monotonic() < deadline, state
            time.sleep(0.05)

    # The site replaces a sign-in form with another step in the same JavaScript turn.
    # Each capability check is a round trip through the native bridge.
    assert evaluate("""(() => {
      const state = window.routeTest = {};
      const request = signal => navigator.credentials.get({
        mediation: 'conditional', publicKey: { challenge: new Uint8Array([1, 2, 3]) }, signal
      }).then(() => 'resolved', e => e.name);
      (async () => {
        const controller = new AbortController();
        const old = request(controller.signal);
        await PublicKeyCredential.isConditionalMediationAvailable();
        controller.abort();
        history.replaceState(null, '', '/sign-in?step=2');
        request().then(name => state.current = name);
        state.old = await old;
        state.ready = await PublicKeyCredential.isConditionalMediationAvailable();
      })();
      return true;
    })()""")
    ready = wait_for("ready")
    assert ready == {"old": "AbortError", "ready": True}, ready
    # Returning to the same address cannot revive a request from the preceding visit.
    assert evaluate("""history.pushState(null, '', '/done');
        history.replaceState(null, '', '/sign-in?step=2'); true""")
    left = wait_for("current")
    assert left == {**ready, "current": "AbortError"}, left


# spec[verify identity.local.not-needed]
def run_page_group(group):
    return args.group in (None, "pages", group)


def check_type_submit(tab):
    """Count page sends in the hidden tab. Route native sends to an isolated frame."""
    def evaluate(expression):
        reply = rpc({"eval": {"tabId": tab, "expression": expression}})
        assert reply["ok"], reply
        return reply["data"]["value"]

    def install(control='<input name="q">', handler="", *, in_form=True, native=False):
        html = f"<form>{control}</form>" if in_form else control
        assert evaluate("""(() => {
          document.body.innerHTML = """ + json.dumps(html) + """;
          const field = window.field = document.querySelector('input,select,textarea,[contenteditable]');
          const form = field.isContentEditable ? field.closest('form') : field.form;
          window.sends = [];
          window.edits = [];
          window.keys = [];
          if (form) form.addEventListener('submit', event => {
            if (""" + json.dumps(native) + """) {
              sends.push(event.submitter?.value);
              return;
            }
            event.preventDefault();
            sends.push(new FormData(form).get('q'));
          });
          for (const name of ['input', 'change']) field.addEventListener(name, () => edits.push(name));
          for (const name of ['keydown', 'keypress', 'keyup']) field.addEventListener(name, e => keys.push(e.key));
        """ + handler + ";return true;})()")
        snapshot = rpc({"snapshot": {"tabId": tab}})
        assert snapshot["ok"], snapshot
        data = snapshot["data"]
        return {"tabId": tab, "ref": data["elements"][0]["ref"], "epoch": data["epoch"]}

    def sent():
        return json.loads(evaluate("JSON.stringify(sends)"))

    def type_into(target, text="sample", submit=True):
        return rpc({"type": {**target, "text": text, "submit": submit}})

    on_enter = "field.onkeydown = e => { e.preventDefault(); form.requestSubmit(); }"
    number = '<input type="number" name="q" value="12">'
    button = '<input name="q"><button>Send</button>'

    if run_page_group("enter"):
        check_enter(tab, evaluate, install, sent, type_into, on_enter, button)
        print("PASS: Enter respects page handlers and sends at most once")
    if run_page_group("buttons"):
        check_buttons(evaluate, install, sent, type_into, button)
        print("PASS: typing respects the original submit button")
    if run_page_group("editing"):
        check_editing(evaluate, install, sent, type_into, on_enter, number)
        print("PASS: typing preserves rejected values")
    if run_page_group("requests"):
        check_requests(tab, evaluate, install, sent, type_into, on_enter, number)
        print("PASS: native form requests preserve the intended value and destination")


def check_enter(tab, evaluate, install, sent, type_into, on_enter, button):
    # Both public callers must report the observed outcome, including a canceled Enter.
    target = install(handler=on_enter)
    cli = subprocess.run(
        [str(binary), "type", tab, target["ref"], "sample", "--epoch", str(target["epoch"]), "--submit", "--url", base],
        env=environment, capture_output=True, text=True, timeout=15, check=True,
    )
    assert sent() == ["sample"], cli.stdout
    assert json.loads(cli.stdout)["submission"] == "submitted", cli.stdout

    target = install(handler="field.onkeydown = e => e.preventDefault()")
    status, _, raw = request("POST", "/mcp", {
        "jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": {
            "name": "browser_type", "arguments": {**target, "text": "sample", "submit": True}},
    })
    assert status == 200 and sent() == [], raw
    result = json.loads(raw)["result"]
    assert not result.get("isError") and "handled" in result["content"][0]["text"], result

    # A canceled keydown suppresses keypress and the fallback. Keyup can send on its own.
    cancel = "field.onkeydown = e => e.preventDefault();"
    reply = type_into(install(handler=cancel + """
      field.onkeypress = () => sends.push('unexpected keypress');
      field.onkeyup = () => form.requestSubmit();
    """))
    assert sent() == ["sample"] and reply["data"]["submission"] == "submitted", reply
    assert evaluate("keys.length === 2")
    reply = type_into(install(handler=on_enter + ";field.onkeyup = () => sends.push('again')"))
    assert sent() == ["sample"] and evaluate("keys.length === 1"), reply

    # A handler can use the typed text and then clear or replace the field without submitting a form.
    for change in ["field.value = ''", "field.remove()", "field.replaceWith(field.cloneNode(true))"]:
        target = install(handler="field.onkeydown = () => { sends.push(field.value); " + change + "; }")
        reply = type_into(target)
        assert not reply["ok"] and "Sent Enter" in str(reply) and "retry" in str(reply), reply
        assert sent() == ["sample"] and evaluate("keys.length === 1"), reply
    reply = type_into(install(handler=cancel + """
      field.addEventListener('keydown', () => field.remove());
      field.onkeyup = () => sends.push('wrong field');
    """))
    assert not sent() and evaluate("keys.length === 1"), reply

    # A rich editor has no native form owner. The page can submit its enclosing form
    # on keydown with or without clearing the editor. Neither case needs a second send.
    rich = '<div contenteditable="true">edit</div><input type="hidden" name="q">'
    for change in ["", "field.textContent = ''"]:
        reply = type_into(install(rich, f"""
          field.onkeydown = e => {{
            e.preventDefault();
            form.elements.q.value = field.textContent;
            form.requestSubmit();
            {change}
          }};
          field.onkeyup = () => form.requestSubmit();
        """))
        assert sent() == ["sample"] and evaluate("keys.length === 1"), reply
        assert reply["data"]["submission"] == "submitted", reply
    reply = type_into(install(rich))
    assert reply["data"]["submission"] == "none" and not sent(), reply

    # An input handler can restore the previous draft before the first Enter.
    for client in ("cli", "mcp"):
        for text, restore in [("", True), ("sample", True), ("", False), ("sample", False)]:
            target = install(rich, """
              field.onkeydown = e => { e.preventDefault(); sends.push(field.textContent); };
            """ + ("field.oninput = () => { field.textContent = 'edit'; }" if restore else ""))
            if client == "cli":
                typed = subprocess.run(
                    [str(binary), "type", tab, target["ref"], text, "--epoch", str(target["epoch"]),
                     "--submit", "--url", base],
                    env=environment, capture_output=True, text=True, timeout=15,
                )
                ok = typed.returncode == 0
            else:
                status, _, raw = request("POST", "/mcp", {
                    "jsonrpc": "2.0", "id": 12, "method": "tools/call", "params": {
                        "name": "browser_type", "arguments": {**target, "text": text, "submit": True}},
                })
                assert status == 200, raw
                result = json.loads(raw)["result"]
                ok = not result.get("isError", False)
            if restore:
                assert not ok and not sent() and evaluate("keys.length === 0"), (client, text, sent())
                assert evaluate("field.textContent === 'edit'")
            else:
                assert ok and sent() == [text] and evaluate("keys.length === 2"), (client, text, sent())

    # Line breaks in a rich editor can disappear from textContent. Check what a
    # key handler reads, even when an input handler only changed the markup.
    for text, markup, expected in [
        ("100", "1<br>00", None), ("1\n00", "1<br>00", "1\n00"),
        ("ab", "<div>a</div><div>b</div>", None), ("a\nb", "<div>a</div><div>b</div>", "a\nb"),
        ("ab", "a<span hidden>x</span>b", None), ("", "<br>", ""),
        ("a\n\nb", None, "a\n\nb"),
    ]:
        target = install(rich, """
          field.onkeydown = e => {
            e.preventDefault();
            sends.push(field.innerHTML === '<br>' ? '' : field.innerText);
          };
        """ + (f"field.oninput = () => {{ field.innerHTML = {json.dumps(markup)}; }}" if markup else ""))
        reply = type_into(target, text)
        if expected is None:
            assert not reply["ok"] and not sent() and evaluate("keys.length === 0"), (text, markup, reply)
        else:
            assert reply["ok"] and sent() == [expected], (text, markup, reply, sent())
    reply = type_into(install(rich, """
      field.onkeydown = () => { field.innerHTML = '1<br>00'; };
      field.onkeyup = () => sends.push(field.innerText);
    """), "100")
    assert not reply["ok"] and not sent() and evaluate("keys.length === 1"), reply

    # Message editors can put the submit button and the message in separate controls.
    for control in (rich, '<input name="q">'):
        reply = type_into(install(control, """
          const other = document.createElement('form');
          document.body.append(other);
          other.onsubmit = e => { e.preventDefault(); sends.push(field.value || field.textContent); };
          field.onkeydown = e => { e.preventDefault(); other.requestSubmit(); };
          field.onkeyup = () => other.requestSubmit();
        """, in_form=False))
        assert not reply["ok"] and "another form" in str(reply) and sent() == ["sample"], reply
        assert evaluate("keys.length === 1")
    reply = type_into(install(handler="""
      const other = document.createElement('form');
      document.body.append(other);
      field.onkeydown = () => new FormData(other);
    """))
    assert not reply["ok"] and "another form" in str(reply) and not sent(), reply
    assert evaluate("keys.length === 1")
    for cancel_key in ["", "e.preventDefault()"]:
        reply = type_into(install(handler=f"""
          const next = document.createElement('input');
          document.body.append(next);
          field.onkeydown = e => {{ {cancel_key}; next.focus(); }};
          field.onkeyup = () => sends.push('wrong field');
        """))
        assert not sent() and evaluate("keys.length === 1 && document.activeElement !== field"), reply
    for change in [
        "button.disabled = true", "button.remove()", "button.replaceWith(button.cloneNode(true))",
        "button.type = 'button'", "button.before(button.cloneNode(true))",
    ]:
        for cancel_key in ["", "e.preventDefault()"]:
            reply = type_into(install(button, f"""
              const button = form.querySelector('button');
              field.onkeydown = e => {{ {cancel_key}; sends.push(field.value); {change}; }};
              field.onkeyup = () => form.requestSubmit();
            """))
            assert sent() == ["sample"] and evaluate("keys.length === 1"), reply
            assert not reply["ok"] and "retry" in str(reply), reply
    reply = type_into(install(button, cancel + "field.onkeyup = () => form.requestSubmit()"))
    assert sent() == ["sample"] and reply["data"]["submission"] == "submitted", reply
    for control, expected in [('<input name="q">', 1), (button, 2)]:
        reply = type_into(install(control, """
          field.onkeydown = e => { e.preventDefault(); form.append(document.createElement('button')); };
          field.onkeyup = () => form.requestSubmit();
        """))
        assert evaluate("keys.length") == expected, reply
        assert sent() == ([] if expected == 1 else ["sample"]), reply
    reply = type_into(install(handler="""
      window.addEventListener('submit', e => {
        e.stopImmediatePropagation();
        e.preventDefault();
        sends.push(field.value);
      }, {capture: true, once: true});
    """))
    assert not reply["ok"] and "retry" in str(reply) and sent() == ["sample"], reply
    for change in ["field.textContent = ''", "field.contentEditable = 'false'", "document.body.append(field)"]:
        reply = type_into(install(rich, "field.onkeydown = () => { " + change + "; }"))
        assert not reply["ok"] and "Sent Enter" in str(reply) and evaluate("keys.length === 1"), reply

    # Count native requests separately from the JS sends. A direct submit skips submit
    # listeners. During fallback a page can also hide submit or send from invalid.
    for phase, handler in [
        ("input", "field.oninput = () => form.submit()"),
        ("keydown", "field.onkeydown = () => form.submit()"),
        ("capture", "window.addEventListener('submit', e => e.stopImmediatePropagation(), {capture:true, once:true})"),
        ("invalid", "field.pattern = '[0-9]+'; field.oninvalid = () => queueMicrotask(() => form.submit())"),
        ("separate", "form.before(field); form.append(field.cloneNode()); field.onkeydown = e => { e.preventDefault(); form.elements.q.value = field.value; form.submit(); }; field.onkeyup = () => sends.push('again')"),
    ]:
        target = install(handler=f"""
          const frame = document.createElement('iframe');
          frame.hidden = true;
          frame.name = 'sink';
          document.body.appendChild(frame);
          form.target = frame.name;
          form.action = '{fixture_root}/direct-{phase}';
          {handler};
        """)
        reply = type_into(target)
        assert direct_seen[phase].wait(5), reply
        assert direct_requests.count("/direct-" + phase + "?q=sample") == 1, direct_requests
        assert not reply["ok"] and "may have sent" in str(reply) and not sent(), reply
        assert evaluate("keys.length") == {"input": 0, "keydown": 1, "separate": 1}.get(phase, 3), reply

    # Reading the form is indistinguishable from a direct send. The reply must not confirm either.
    reply = type_into(install(handler="field.onkeydown = () => new FormData(form)"))
    assert not reply["ok"] and "may have sent" in str(reply) and not sent(), reply
    reply = type_into(install(handler="""
      const other = document.body.appendChild(document.createElement('form'));
      window.readCount = 0;
      field.oninput = () => { new FormData(other); ++readCount; };
    """), submit=False)
    assert reply["ok"] and "submission" not in reply["data"] and not sent(), reply
    assert evaluate("readCount === 1 && !keys.length && edits.join() === 'input,change'")

    # The second form can send without a submit event or a canceled key.
    for phase, key_count in [
        ("input", 0), ("change", 0), ("keydown", 1), ("keypress", 2), ("keyup", 3), ("click", 3), ("hidden", 3),
    ]:
        target = install(button, f"""
          const other = document.body.appendChild(document.createElement('form'));
          other.innerHTML = '<input type="hidden" name="q">';
          const sink = document.createElement('iframe');
          sink.hidden = true;
          other.target = sink.name = 'otherSink';
          document.body.append(sink);
          other.action = '{fixture_root}/direct-other-{phase}';
          const send = () => {{ other.elements.q.value = field.value; other.submit(); }};
          if ('{phase}' === 'hidden') {{
            form.onclick = e => {{ e.stopImmediatePropagation(); queueMicrotask(send); }};
          }} else {{
            const trigger = '{phase}' === 'click' ? form.querySelector('button') : field;
            trigger.on{phase} = send;
          }}
        """)
        reply = type_into(target)
        assert direct_seen["other-" + phase].wait(5), reply
        assert direct_requests.count(f"/direct-other-{phase}?q=sample") == 1, direct_requests
        assert not reply["ok"] and "another form" in str(reply) and not sent(), (phase, reply)
        assert evaluate("keys.length") == key_count, (phase, reply)

    # Route a native submission through the first associated button, including its name and value.
    for route, element in [("preview", "<button>Preview</button>"), ("named", '<input type="submit">'),
                           ("outside", "<button>Preview</button>")]:
        target = install(handler=f"""
          const sink = document.createElement('iframe');
          sink.hidden = true;
          form.target = sink.name = 'previewSink';
          document.body.append(sink);
          form.action = '{fixture_root}/direct-{"named" if route == "named" else "commit"}';
          form.id = 'draft';
          form.insertAdjacentHTML('beforeend', '{element}');
          const button = form.lastElementChild;
          button.name = 'mode';
          button.value = 'preview';
          if ('{route}' !== 'named') button.formAction = '{fixture_root}/direct-{route}';
          if ('{route}' === 'outside') {{
            button.setAttribute('form', form.id);
            form.after(button);
          }}
          form.insertAdjacentHTML('afterend', '<button form="draft" type="button">Edit</button>');
          window.clicks = 0;
          button.onclick = () => ++clicks;
        """, native=True)
        reply = type_into(target)
        assert sent() == ["preview"] and evaluate("clicks === 1"), (route, reply)
        assert reply["data"]["submission"] == "submitted" and direct_seen[route].wait(5), (route, reply)
        assert direct_requests.count(f"/direct-{route}?q=sample&mode=preview") == 1, direct_requests
        assert not any(path.startswith("/direct-commit?") for path in direct_requests), direct_requests


def preview_button():
    preview = '<button name="mode" value="preview" formaction="/preview">Preview</button>'
    setup = f"""
      const base = document.body.appendChild(document.createElement('base'));
      base.href = '{fixture_root}/draft/';
      form.setAttribute('action', '/commit');
      const button = form.querySelector('button,input[type=submit]');
    """
    return preview, preview.replace('<button ', '<button disabled '), setup


def check_buttons(evaluate, install, sent, type_into, button):
    # The same button can switch from preview to commit while a handler runs.
    preview, disabled, setup = preview_button()
    names = ("action", "target", "method", "enctype", "noValidate", "requestSubmit", "getAttribute")
    fields = '<input name="q">' + ''.join(f'<input type="hidden" name="{name}">' for name in names)
    for control, phase, change, keys in [
        (preview, "click", "queueMicrotask(() => button.removeAttribute('formaction'))", 3),
        (preview, "click", "e.stopImmediatePropagation(); button.formAction = '/commit'", 3),
        (preview, "input", "button.name = 'publish'", 0),
        (preview, "change", "button.value = 'commit'", 0),
        (preview, "keydown", "button.formMethod = 'post'", 1),
        (preview, "keypress", "button.formEnctype = 'text/plain'", 2),
        (preview, "keyup", "button.formNoValidate = true", 3),
        (preview, "click", "button.formTarget = '_blank'", 3),
        ('<input type="submit" name="mode">', "keyup", "button.type = 'image'", 3),
        ('<button disabled>Preview</button>', "focus", "button.disabled = false", 0),
        ('<button disabled>Preview</button>', "keydown", "button.disabled = false", 1),
        (preview, "input", "button.disabled = true", 0),
        (preview, "input", "button.replaceWith(button.cloneNode(true))", 0),
        (preview.replace('button ', 'button disabled '), "input",
         "button.disabled = false; button.removeAttribute('formaction')", 0),
        (preview.replace('/preview', 'preview'), "click", "base.href = '/other/'", 3),
        ("", "focus", "form.setAttribute('action', '/other')", 0),
        ("", "input", "form.setAttribute('method', 'post')", 0),
        ("", "change", "form.setAttribute('enctype', 'text/plain')", 0),
        ("", "keydown", "form.setAttribute('target', '_blank')", 1),
        ("", "keypress", "form.setAttribute('novalidate', '')", 2),
        ("", "keyup", "base.target = '_blank'", 3),
    ]:
        trigger = "button" if phase == "click" else "field"
        reply = type_into(install(fields + control, setup + f"{trigger}.on{phase} = e => {{ {change}; }}"))
        assert not reply["ok"] and not sent(), (phase, change, reply)
        assert evaluate("keys.length") == keys, (phase, change, reply)
        if phase == "focus":
            assert evaluate("!edits.length && field.value === ''")

    # A form can enable Send when text arrives. Keep the original submitter.
    for control, handler in [
        (disabled, "field.oninput = () => { button.disabled = !field.value; }"),
        (disabled, "field.oninput = () => queueMicrotask(() => { button.disabled = false; })"),
        (disabled, "field.onchange = () => { button.disabled = false; }"),
        ('<fieldset disabled>' + preview + '</fieldset>',
         "field.oninput = () => { button.parentElement.disabled = false; }"),
    ]:
        reply = type_into(install(fields + control, setup + handler + '''
          ;form.addEventListener('submit', e => sends.push(e.submitter === button && e.submitter.value));
        '''))
        assert sent() == ["sample", "preview"] and reply["data"]["submission"] == "submitted", reply
    reply = type_into(install(fields + disabled, setup + '''
      field.oninput = () => { button.disabled = false; };
      field.onchange = () => { button.disabled = true; };
    '''))
    assert not reply["ok"] and not sent() and evaluate("keys.length") == 0, reply

    # A listener installed before typing can send once and hide the submit event.
    # Neither another key nor the default action may send a second copy.
    for phase, expected, keys in [
        ("focus", "before", 0), ("input", "sample", 0), ("change", "sample", 0),
        ("keydown", "sample", 1), ("click", "sample", 3),
    ]:
        control = disabled if phase in ("input", "change") else preview
        reply = type_into(install('<input name="q" value="before">' + control, setup + f"""
          window.addEventListener('submit', event => {{
            event.preventDefault();
            event.stopImmediatePropagation();
            sends.push(field.value);
          }}, {{ capture: true, once: true }});
          {'button' if phase == 'click' else 'field'}.on{phase} = () => {{
            button.disabled = false;
            form.requestSubmit(button);
          }};
        """))
        assert not reply["ok"] and "may have sent" in str(reply) and "retry" in str(reply), (phase, reply)
        assert sent() == [expected] and evaluate("keys.length") == keys, (phase, sent())
    reply = type_into(install(fields + disabled, setup + """
      window.addEventListener('formdata', e => e.stopImmediatePropagation(), { capture: true, once: true });
      field.oninput = () => { button.disabled = false; new FormData(form); };
    """))
    assert not reply["ok"] and "may have sent" in str(reply) and not sent() and evaluate("!keys.length"), reply

    # Equivalent absolute and relative destinations keep the same submission.
    reply = type_into(install(fields + preview, setup + """
      field.oninput = () => form.setAttribute('method', 'GET');
      button.onclick = () => { button.formAction = new URL('/preview', base.href).href; };
    """))
    assert sent() == ["sample"] and reply["data"]["submission"] == "submitted", reply

    # A delegate can stop the click and queue a send, or add a later veto at the window.
    for action, expected in [
        ("e.stopPropagation()", ["sample"]),
        ("e.stopPropagation(); queueMicrotask(() => form.requestSubmit())", ["sample"]),
        ("window.addEventListener('click', event => event.preventDefault(), {once: true})", []),
        ("e.stopImmediatePropagation()", []),
        ("e.stopImmediatePropagation(); e.preventDefault()", []),
        ("e.stopImmediatePropagation(); queueMicrotask(() => form.requestSubmit())", ["sample"]),
        ("e.stopImmediatePropagation(); queueMicrotask(() => { e.target.value = 'commit'; })", []),
    ]:
        reply = type_into(install(button, f"form.onclick = e => {{ {action}; }}"))
        assert sent() == expected, (action, reply, sent())
        if expected:
            assert reply["data"]["submission"] == "submitted", (action, reply)
        else:
            assert not reply["ok"] and "retry" in str(reply), reply

    # An explicit submission inside the handler must reach the page before the click returns.
    reply = type_into(install(button, """
      form.onclick = e => {
        e.stopImmediatePropagation();
        form.requestSubmit(e.target);
        window.sentDuringClick = sends.length;
      };
    """))
    assert sent() == ["sample"] and evaluate("sentDuringClick === 1"), reply
    assert reply["data"]["submission"] == "submitted", reply

    for action in ["e.preventDefault()", "field.remove()", "field.value = ''", "queueMicrotask(() => field.remove())",
                   "e.stopPropagation(); queueMicrotask(() => field.remove())",
                   "e.stopImmediatePropagation(); field.remove()", "button.disabled = true"]:
        reply = type_into(install(button, f"""
          const button = form.querySelector('button');
          window.clicks = 0;
          button.onclick = e => {{ ++clicks; {action}; }};
        """))
        assert not reply["ok"] and "retry" in str(reply) and not sent(), (action, reply)
        assert evaluate("clicks === 1")
    reply = type_into(install(button, """
      const button = form.querySelector('button');
      button.disabled = true;
      button.onclick = () => sends.push('disabled');
    """))
    assert not reply["ok"] and "disabled" in str(reply) and not sent(), reply
    for action in ["form.requestSubmit()", "queueMicrotask(() => form.requestSubmit())"]:
        reply = type_into(install(button, f"form.querySelector('button').onclick = () => {{ {action}; }}"))
        assert sent() == ["sample"] and reply["data"]["submission"] == "submitted", (action, reply)
    reply = type_into(install(button, """
      window.invalidCount = 0;
      field.pattern = '[0-9]+';
      field.oninvalid = () => ++invalidCount;
      form.querySelector('button').onclick = () => form.requestSubmit();
    """))
    assert not sent() and reply["data"]["submission"] == "blocked" and evaluate("invalidCount === 1"), reply

    for handler in [
        "",
        "field.onkeydown = () => form.requestSubmit()",
        "field.onkeypress = e => { e.preventDefault(); form.requestSubmit(); }",
        "field.onkeyup = () => queueMicrotask(() => form.requestSubmit())",
        "field.onkeyup = () => queueMicrotask(() => queueMicrotask(() => form.requestSubmit()))",
        "field.oninput = () => form.requestSubmit()",
        "field.oninput = () => queueMicrotask(() => form.requestSubmit()); field.onchange = () => form.requestSubmit()",
        "field.onchange = () => form.requestSubmit()",
    ]:
        reply = type_into(install(handler=handler))
        assert sent() == ["sample"] and reply["data"]["submission"] == "submitted", (handler, reply)

    # The page can submit its old value on focus. Never claim to have typed in that case.
    reply = type_into(install('<input name="q" value="before">', """
      field.onfocus = () => queueMicrotask(() => form.requestSubmit());
      field.oninput = () => form.requestSubmit();
    """))
    assert not reply["ok"] and sent() == ["before"] and evaluate("!edits.length && !keys.length"), reply


def check_editing(evaluate, install, sent, type_into, on_enter, number):
    preview, disabled, setup = preview_button()
    slider = '<input type="range" name="q" min="0" max="10" value="2">'
    color = '<input type="color" name="q" value="#123456">'
    select = '<select name="q"><option value="L">London</option><option value="T">Tokyo</option></select>'
    for control, text, original in [
        (number, "1,000", "12"), (number.replace("input", "input required"), "1,000", "12"),
        (slider, "bad", "2"), (slider, "11", "2"), (slider, "-1", "2"), (slider, "", "2"),
        (color, "invalid", "#123456"), (color, "", "#123456"),
        (select, "Tokyo", "L"), (select.replace('value="T"', 'value="T" disabled'), "T", "L"),
        ('<input type="checkbox" name="q" value="old">', "sample", "old"),
        ('<input type="radio" name="q" value="old">', "sample", "old"),
        ('<input type="submit" name="q" value="old">', "sample", "old"),
        ('<input readonly name="q" value="old">', "sample", "old"),
    ]:
        for submit in (False, True):
            reply = type_into(install(control), text, submit)
            state = json.loads(evaluate("JSON.stringify([field.value, edits, keys, sends])"))
            assert not reply["ok"] and state == [original, [], [], []], (control, reply, state)

    for control, text in [
        (number, "1000"), (select, "T"), (number, ""), ('<textarea name="q"></textarea>', "a\nb"),
        (slider, "0"), (color, "#000000"),
    ]:
        reply = type_into(install(control), text)
        assert sent() == [text] and reply["data"]["submission"] == "submitted", (control, reply)

    # Equivalent numeric and color spellings must survive native normalization.
    reply = type_into(install(slider.replace("min", 'step="0.1" min')), "2.50")
    assert reply["ok"] and list(map(float, sent())) == [2.5], reply
    reply = type_into(install(color), "#ABCDEF")
    assert reply["ok"] and sent() == ["#abcdef"], reply
    reply = type_into(install(slider, "field.onfocus = () => { field.max = '3'; }"), "4")
    assert not reply["ok"] and not sent() and evaluate("field.value === '2' && !edits.length && !keys.length"), reply

    # An input handler can clamp or replace the value before Browser sends change.
    for control, text, edit in [
        (slider, "4", "field.max = '3'; field.value = field.value"),
        (number, "4", "field.value = '3'"), (color, "#abcdef", "field.value = '#000000'"),
        (number, "9007199254740992", "field.value = '9007199254740993'"),
        (number.replace("input", 'input step="any"'), "0.1", "field.value = '0.10000000000000001'"),
    ]:
        for submitter in [preview, disabled]:
            reply = type_into(install(control + submitter, setup + f"""
              field.oninput = () => {{ button.disabled = false; {edit}; }};
            """), text)
            assert not reply["ok"] and not sent() and evaluate("!keys.length && edits.length === 1"), (control, reply)
    for equivalent in ["2.50", "25e-1", ".25E1"]:
        reply = type_into(install(number.replace("type", 'step="0.1" type'), """
          field.oninput = () => { field.value = '2.5'; };
        """), equivalent)
        assert reply["ok"] and sent() == ["2.5"], reply

    # A page can handle Enter itself even if a native submission would omit this field.
    unnamed = '<input value="old">'
    reply = type_into(install(unnamed))
    assert not reply["ok"] and not sent() and evaluate("keys.includes('Enter')"), reply
    reply = type_into(install(unnamed, "field.onkeydown = e => e.preventDefault()"))
    assert not sent() and reply["data"]["submission"] == "handled", reply
    reply = type_into(install(unnamed, on_enter))
    assert sent() == [None] and reply["data"]["submission"] == "submitted", reply

    reply = type_into(install(handler=on_enter), submit=False)
    assert reply["ok"] and "submission" not in reply["data"], reply
    assert evaluate("field.value === 'sample' && !keys.length && !sends.length")
    reply = type_into(install(handler="field.onkeypress = e => e.preventDefault()"))
    assert sent() == [] and reply["data"]["submission"] == "handled", reply
    reply = type_into(install('<input type="email" name="q">'), "abc")
    assert sent() == [] and reply["data"]["submission"] == "blocked", reply
    reply = type_into(install(in_form=False))
    assert evaluate("keys.includes('Enter')") and reply["data"]["submission"] == "none", reply

    # A rerender can copy the ref to a different field between snapshot and type.
    for replace in [
        "field.replaceWith(field.cloneNode(true))",
        "field.form.appendChild(field.cloneNode(true))",
        """document.body.innerHTML = document.body.innerHTML;
           document.querySelector('form').onsubmit = e => { e.preventDefault(); sends.push('replacement'); }""",
    ]:
        target = install('<input name="q" value="old">')
        assert evaluate(replace + "; true")
        reply = type_into(target)
        assert not reply["ok"] and sent() == [] and evaluate("document.querySelector('input').value === 'old'"), reply

    # An edit or replacement during the action must not authorize a different submission.
    for handler in [
        "field.oninput = () => { field.value = ''; }",
        "field.oninput = () => field.remove()",
        "field.onchange = () => queueMicrotask(() => field.replaceWith(field.cloneNode(true)))",
        "field.onchange = () => { field.value = 'later edit'; }",
        "field.onchange = () => queueMicrotask(() => { field.value = 'later edit'; })",
        "field.onkeyup = () => queueMicrotask(() => queueMicrotask(() => { field.value = 'later edit'; }))",
        "field.onkeydown = () => { field.value = 'later edit'; }",
    ]:
        reply = type_into(install(handler=handler))
        assert not reply["ok"] and sent() == [], (handler, reply)
    assert evaluate("field.value === 'later edit'")
    reply = type_into(install(handler="field.oninput = () => { field.value = field.value.toUpperCase(); }"))
    assert reply["ok"] and sent() == ["SAMPLE"], reply


def check_requests(tab, evaluate, install, sent, type_into, on_enter, number):
    # Use the fixture's origin for a direct fetch from a page handler.
    opened = rpc({"navigate": {"tabId": tab, "url": f"{fixture_root}/index.html"}})
    assert opened["ok"], opened
    # A buttonless form with two text controls has no implicit Enter submission.
    # Page code can send on keydown without a submit event or a canceled key.
    two = '<input name="q"><input name="r" value="B">'
    for controls, prepare in [
        (two, ""),
        ('<input name="q">', """
          form.id = 'owner';
          form.insertAdjacentHTML('afterend','<input name="elements" form="owner">');
        """),
        ('<input name="q">', "field.onkeyup = () => form.append(document.createElement('input'));"),
        (two, "field.oninput = () => form.lastElementChild.remove();"),
    ]:
        reply = type_into(install(controls, prepare))
        assert not reply["ok"] and "may have sent" in str(reply) and not sent(), (controls, prepare, reply)
        assert evaluate("keys.length === 3"), reply
    for controls in [two + '<button>Send</button>', '<input name="q"><input type="hidden" name="r">']:
        reply = type_into(install(controls))
        assert reply["data"]["submission"] == "submitted" and sent() == ["sample"], reply
    reply = type_into(install(two, on_enter))
    assert reply["data"]["submission"] == "submitted" and sent() == ["sample"], reply
    reply = type_into(install(two, """
      field.onkeydown = () => fetch('/direct-fetch?q=' + encodeURIComponent(field.value) + '&r=B');
    """))
    assert direct_seen["fetch"].wait(5) and direct_requests.count("/direct-fetch?q=sample&r=B") == 1, direct_requests
    assert not reply["ok"] and "may have sent" in str(reply) and not sent(), reply

    # A single-line setter strips newlines. Reject before touching the original.
    for text in ["A\nB", "A\rB", "A\r\nB"]:
        reply = type_into(install('<input name="q" value="before">'), text)
        assert not reply["ok"] and not sent() and evaluate("field.value === 'before' && !edits.length && !keys.length"), reply
    reply = type_into(install('<textarea name="q"></textarea>'), "A\r\nB")
    assert sent() == ["A\nB"] and reply["data"]["submission"] == "submitted", reply
    for replacement in ["abc", "zyxw", "abXYd"]:
        reply = type_into(install(handler=f"field.oninput = () => field.value = '{replacement}'"), "abcd")
        assert not reply["ok"] and not sent() and evaluate("edits.join() === 'input' && !keys.length"), reply
    for kind, text in [("url", "https://example.test/CaseId"), ("email", "Name@example.test"), ("password", "MixedCase")]:
        edit = "field.oninput = () => field.value = field.value.toLowerCase()"
        reply = type_into(install(f'<input name="q" type="{kind}">', edit), text)
        assert not reply["ok"] and not sent() and evaluate("!keys.length"), (kind, reply)

    # An edit without --submit must still deliver the page's change event.
    reply = type_into(install(number, "field.oninput = () => field.value = '3'"), "4", submit=False)
    assert reply["ok"] and not sent() and evaluate("field.value === '3' && edits.join() === 'input,change' && !keys.length")

    # Count network requests separately from submit events. A late change can happen
    # in a noncancelable formdata listener. Only a deliberate correction may send it.
    sibling = """
        document.body.insertAdjacentHTML('beforeend', '<iframe hidden name="second"></iframe>' +
          '<form target="sink"><input name=q value=edited><input name=k value=kept>' +
          '<button formtarget="second">Send</button></form>');
        const other = document.forms[1];
        other.method = form.method;
        other.action = form.action;
        form.addEventListener('submit', () => other.requestSubmit(other.lastElementChild), {once:true});
        form.addEventListener('formdata', e => e.formData.set('q','edited'), {once:true});
    """
    expected = {}
    for method in ("get", "post"):
        for phase, handler in [
            ("omit", """
                form.addEventListener('submit', () => field.disabled = true, {once:true});
                form.onformdata = () => field.disabled = false;
            """),
            ("empty", "form.addEventListener('submit', () => field.value = '', {once:true})"),
            ("rewrite", "form.addEventListener('formdata', e => e.formData.set('q','edited'), {once:true})"),
            ("duplicate", """
                form.addEventListener('formdata', e => {
                  e.formData.set('q','other');
                  e.formData.append('q','sample');
                }, {once:true});
            """),
            ("appended", "form.addEventListener('formdata', e => e.formData.append('q','other'), {once:true})"),
            ("sibling", sibling),
            ("renamed-sibling", sibling + """
                const [a, b] = document.querySelectorAll('iframe');
                a.contentWindow.name = 'second';
                b.contentWindow.name = 'sink';
            """),
            ("sending", """
                form.addEventListener('submit', e => {
                  e.submitter.value = 'Sending';
                  field.value = '';
                }, {once:true});
            """),
            ("implicit", """
                form.removeAttribute('target');
                form.addEventListener('formdata', e => e.formData.delete('q'), {once:true});
            """),
            ("loaded", """
                document.querySelector('iframe').src = '/second.html';
                form.addEventListener('formdata', e => e.formData.delete('q'), {once:true});
            """),
            ("read", """
                form.addEventListener('formdata', e => {
                  e.formData.delete('q');
                  queueMicrotask(() => new FormData(form));
                }, {once:true});
            """),
            ("empty-read", """
                form.addEventListener('submit', () => {
                  field.value = '';
                  queueMicrotask(() => new FormData(form));
                }, {once:true});
            """),
            ("inline-empty-read", """
                form.addEventListener('submit', () => {
                  field.value = '';
                  new FormData(form);
                }, {once:true});
            """),
            ("inline-read-first", """
                form.addEventListener('submit', () => {
                  new FormData(form);
                  field.value = '';
                }, {once:true});
            """),
            ("inline-restored", """
                form.addEventListener('submit', () => {
                  field.value = '';
                  new FormData(form);
                  field.value = 'sample';
                }, {once:true});
            """),
            ("top-empty-read", """
                form.removeAttribute('target');
                form.addEventListener('submit', () => {
                  field.value = '';
                  queueMicrotask(() => new FormData(form));
                }, {once:true});
            """),
            ("top-read", """
                form.removeAttribute('target');
                form.addEventListener('formdata', e => {
                  e.formData.delete('q');
                  queueMicrotask(() => new FormData(form));
                }, {once:true});
            """),
            ("top", """
                form.removeAttribute('target');
                form.addEventListener('formdata', e => e.formData.set('q','changed'), {once:true});
            """),
            ("canceled", """
                form.addEventListener('submit', e => { e.preventDefault(); new FormData(form); }, {once:true});
                form.addEventListener('formdata', e => {
                  e.formData.delete('q');
                  queueMicrotask(() => e.formData.set('q','sample'));
                }, {once:true});
            """),
            ("repeated", "form.insertAdjacentHTML('beforeend','<input type=hidden name=q value=other>')"),
            ("intact", ""),
        ]:
            path = f"/guard-{method}-{phase}"
            rows = expected[path] = []
            controls = '<input name="q"><input type="hidden" name="k" value="kept">'
            named = phase.startswith("inline-")
            button_value = "&intent=send" if named else ""
            if phase != "implicit":
                controls += '<button name="intent" value="send">Send</button>' if named else '<button>Send</button>'
            target = install(controls, f"""
              document.body.insertAdjacentHTML('beforeend','<iframe hidden name="sink"></iframe>');
              form.target = 'sink';
              form.method = '{method}';
              form.action = '{path}';
              {handler};
            """, native=True)
            if phase == "loaded":
                loaded = "document.querySelector('iframe').contentDocument?.title === 'Second'"
                for _ in range(100):
                    if evaluate(loaded):
                        break
                    time.sleep(.02)
                assert evaluate(loaded), path
            started = time.monotonic()
            reply = type_into(target)
            elapsed_ms = round((time.monotonic() - started) * 1000)
            assert len(sent()) == 1 and evaluate("!field.disabled"), (path, reply)
            if phase in ("intact", "repeated"):
                assert reply["data"]["submission"] == "submitted", (path, reply)
                rows.append("q=sample&k=kept" + ("&q=other" if phase == "repeated" else ""))
            else:
                if phase.endswith("sibling"):
                    # Same method, route and bytes as the vetoed send, but a different destination frame.
                    rows.append("q=edited&k=kept")
                if phase == "inline-restored":
                    rows.append("q=sample&k=kept" + button_value)
                reason = "may have sent" if phase in ("canceled", "inline-restored") else "stopped the form submission"
                if reply["ok"] or reason not in str(reply):
                    with guard_changed:
                        guard_changed.wait_for(lambda: len(guard_rows.get(path, [])) > len(rows), 2)
                        received = len(guard_rows.get(path, []))
                    raise AssertionError((path, reply, "expected", reason, "elapsed_ms", elapsed_ms,
                                          "expected requests", len(rows), "received", received))
                with guard_changed:
                    assert guard_changed.wait_for(lambda: len(guard_rows.get(path, [])) >= len(rows), 5)
                    assert guard_rows.get(path, []) == rows, (path, guard_rows)
                    if phase.endswith("sibling"):
                        assert guard_changed.wait_for(lambda: path in guard_frames, 5), path
                        assert guard_frames[path] == ["second"], guard_frames
                snapshot = rpc({"snapshot": {"tabId": tab}})["data"]
                target.update(ref=snapshot["elements"][0]["ref"], epoch=snapshot["epoch"])
                correction = type_into(target, "corrected")
                assert correction["data"]["submission"] == "submitted" and len(sent()) == 2, (path, correction)
                rows.append("q=corrected&k=kept" + button_value)
            with guard_changed:
                assert guard_changed.wait_for(lambda: len(guard_rows.get(path, [])) >= len(rows), 5), path
                assert guard_rows == expected, (path, guard_rows)
                assert all(frames == ["second"] for frames in guard_frames.values()), guard_frames

    # A second native POST can replace the pending navigation without
    # another submit event. Leave the page's corrected request alone.
    for phase, value, query in [
        ("same", "corrected", ""), ("restored", "sample", ""), ("query", "corrected", "?next=1")
    ]:
        path = f"/guard-post-replacement-{phase}"
        target = install('<input name="q"><input type="hidden" name="k" value="kept">', f"""
          form.method = 'post';
          form.action = '{path}';
          form.addEventListener('formdata', e => {{
            e.formData.delete('q');
            queueMicrotask(() => {{
              field.value = '{value}';
              form.action += '{query}';
              form.submit();
            }});
          }}, {{once:true}});
        """, native=True)
        reply = type_into(target)
        assert not reply["ok"] and "may have sent" in str(reply) and len(sent()) == 1, (path, reply)
        expected[path + query] = [f"q={value}&k=kept"]
        with guard_changed:
            assert guard_changed.wait_for(lambda: path + query in guard_rows, 5), path
            assert guard_rows == expected, (path, guard_rows)

    # Let the daemon finish, then withhold the reply. A second POST would
    # repeat a submission the page already received.
    forwarded = []
    failures = []

    class CheckedServer(http.server.HTTPServer):
        def handle_error(self, request_socket, address):
            failures.append(repr(sys.exc_info()[1]))

    class LostReply(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            assert self.path in ("/rpc", "/mcp")
            data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            forwarded.append(self.path)
            status, _, raw = request("POST", self.path, data)
            result = json.loads(raw)
            assert status == 200 and (result.get("ok") if self.path == "/rpc" else "result" in result), result
            if incomplete:
                body = {"ok": True} if self.path == "/rpc" else {"jsonrpc": "2.0", "id": 43, "result": {}}
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps(body).encode())
            else:
                self.send_response(204)
                self.end_headers()

    with CheckedServer(("127.0.0.1", free_port()), LostReply) as bridge:
        address = "http://127.0.0.1:" + str(bridge.server_port)
        thread = threading.Thread(target=bridge.serve_forever, args=(0.05,), daemon=True)
        thread.start()
        try:
            for submit, incomplete in [(True, False), (True, True), (False, False)]:
                for path in ("/rpc", "/mcp"):
                    target = install()
                    forwarded.clear()
                    if path == "/rpc":
                        args = ["type", tab, target["ref"], "sample", "--epoch", str(target["epoch"])]
                        if submit:
                            args.append("--submit")
                        stdin = ""
                    else:
                        args = ["mcp"]
                        stdin = json.dumps({"jsonrpc": "2.0", "id": 43, "method": "tools/call", "params": {
                            "name": "browser_type", "arguments": {**target, "text": "sample", "submit": submit}}}) + "\n"
                    proc = subprocess.run([str(binary), *args, "--url", address], input=stdin,
                                          env=environment, capture_output=True, text=True, timeout=20)
                    assert not failures, failures
                    assert forwarded == [path] and sent() == (["sample"] if submit else []), (proc, sent(), forwarded)
                    if path == "/rpc":
                        assert proc.returncode != 0, proc
                        message = proc.stderr
                    else:
                        response = json.loads(proc.stdout)
                        assert response["id"] == 43, response
                        message = response["error"]["message"]
                    assert ("may have sent" in message) == submit, (path, message)
        finally:
            bridge.shutdown()
            thread.join(timeout=2)
            assert not thread.is_alive()

    # A new document can reuse the same ref. The previous snapshot cannot authorize the new field.
    stale = install()
    moved = rpc({"navigate": {"tabId": tab, "url": "data:text/html,<title>Replacement</title><body></body>"}})
    assert moved["ok"], moved
    current = install('<input name="q" value="old">')
    assert current["ref"] == stale["ref"] and current["epoch"] != stale["epoch"]
    reply = type_into(stale)
    assert not reply["ok"] and sent() == [] and evaluate("field.value === 'old' && !edits.length && !keys.length"), reply


def check_pointer_click(tab):
    """A custom chart needs movement before a click. Every event stays in this hidden page."""
    def evaluate(expression):
        reply = rpc({"eval": {"tabId": tab, "expression": expression}})
        assert reply["ok"], reply
        return reply["data"]["value"]

    def chart(extra=""):
        assert evaluate("""(() => {
          document.body.innerHTML = '<div role="button" id="chart" style="position:fixed;left:10px;top:20px;width:100px;height:60px">Chart</div>';
          window.seen = [];
          window.chosen = 0;
          const chart = document.getElementById('chart');
          for (const name of ['pointerover','pointerenter','pointermove','mousemove','pointerdown','pointerup','click']) {
            chart.addEventListener(name, e => seen.push([e.type, e.clientX, e.clientY, e.isTrusted]));
          }
          chart.addEventListener('click', () => {
            if (seen.some(([name]) => name === 'pointermove')) ++chosen;
          });
        """ + extra + ";return true;})()")
        snapshot = rpc({"snapshot": {"tabId": tab}})
        assert snapshot["ok"], snapshot
        return {"tabId": tab, "ref": snapshot["data"]["elements"][0]["ref"], "epoch": snapshot["data"]["epoch"]}

    def pointer(target):
        return rpc({"pointerClick": {"tabId": tab, "target": {"element": {
            "ref": target["ref"], "epoch": target["epoch"]}}}})

    def names():
        return json.loads(evaluate("JSON.stringify(seen.map(e => e[0]))"))

    # spec[verify identity.local.not-needed]
    target = chart()
    assert evaluate("typeof window.__vaporSnapshotRefs === 'undefined'")
    assert rpc({"click": target})["ok"]
    assert evaluate("chosen") == 0 and names() == ["click"]
    fresh = chart()
    assert not pointer(target)["ok"] and names() == []
    result = pointer(fresh)
    assert result["ok"], result
    assert names() == ["pointerover", "pointerenter", "pointermove", "mousemove", "pointerdown", "pointerup", "click"]
    assert evaluate("chosen === 1 && seen.every(e => !e[3]) && seen.at(-1)[1] === 60 && seen.at(-1)[2] === 50")

    nested = chart("chart.innerHTML = '<span style=display:block;height:100%>Point</span>'")
    assert pointer(nested)["ok"] and names().count("pointerenter") == 1 and evaluate("chosen === 1")

    chart()
    listing = {"jsonrpc": "2.0", "id": 9, "method": "tools/list"}
    status, _, raw = request("POST", "/mcp", listing)
    assert status == 200
    tools = json.loads(raw)["result"]["tools"]
    bridge = subprocess.run(
        [str(binary), "mcp", "--url", base], input=json.dumps(listing) + "\n",
        env=environment, capture_output=True, text=True, timeout=60, check=True,
    )
    assert json.loads(bridge.stdout.strip().splitlines()[-1])["result"]["tools"] == tools
    clicks = [tool for tool in tools if tool["name"] == "browser_click"]
    assert len(clicks) == 1 and clicks[0]["inputSchema"]["properties"]["pointer"]["type"] == "boolean"
    status, _, raw = request("POST", "/mcp", {
        "jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": {"name": "browser_click",
            "arguments": {"tabId": tab, "x": 28, "y": 36, "pointer": True}},
    })
    assert status == 200 and not json.loads(raw)["result"].get("isError"), raw
    assert evaluate("chosen === 1 && seen.at(-1)[1] === 28 && seen.at(-1)[2] === 36")
    for x, y in [(-1, 30), (30, 1e7)]:
        failed = rpc({"pointerClick": {"tabId": tab, "target": {"point": {"x": x, "y": y}}}})
        assert not failed["ok"] and evaluate("chosen === 1")

    # Exercise the CLI on a canvas without snapshot refs or a live mouse.
    assert evaluate("""(() => {
      document.body.innerHTML = '<canvas style="position:fixed;inset:0"></canvas>';
      const canvas = document.querySelector("canvas");
      window.picks = [];
      let point;
      canvas.addEventListener("pointermove", e => { point = [e.clientX, e.clientY]; });
      canvas.addEventListener("click", () => picks.push(point));
      return true;
    })()""")
    cli = subprocess.run(
        [str(binary), "click", tab, "--xy", "42", "26", "--pointer", "--url", base],
        env=environment, capture_output=True, text=True, timeout=15,
    )
    assert cli.returncode == 0 and evaluate("JSON.stringify(picks)") == "[[42,26]]", cli

    for change in [
        "chart.setAttribute('aria-disabled', 'true')",
        "chart.style.opacity = '0'",
        "chart.after(chart.cloneNode(true))",
        "chart.outerHTML = '<input type=password>'",
        "chart.insertAdjacentHTML('afterend', '<div style=\"position:fixed;inset:0\"></div>')",
        "chart.replaceWith(chart.cloneNode(true))",
    ]:
        target = chart()
        assert evaluate("(() => {const chart = document.getElementById('chart');" + change + ";return true;})()")
        assert not pointer(target)["ok"] and names() == [], change
    for interrupt in [
        "chart.addEventListener('pointermove', () => chart.replaceWith(chart.cloneNode(true)))",
        "chart.addEventListener('pointermove', () => chart.style.left = '300px')",
        "chart.addEventListener('pointermove', () => queueMicrotask(() => chart.remove()))",
        "chart.addEventListener('pointerdown', e => e.preventDefault())",
    ]:
        target = chart(interrupt)
        failed = pointer(target)
        assert not failed["ok"] and "click" not in names() and evaluate("chosen === 0"), (failed, names())
        assert names().count("pointermove") == 1

    # Some widgets turn a release into a click themselves. A lost outcome cannot authorize a second click.
    releases = []
    for event, handler in [
        ("pointerup", "chart.click()"),
        ("mouseup", "chart.click()"),
        ("mouseup", "queueMicrotask(() => chart.click())"),
    ]:
        target = chart(f"chart.addEventListener('{event}', () => {handler})")
        reply = pointer(target)
        releases.append((reply["ok"], "outcome is unknown" in str(reply), names().count("click"), evaluate("chosen")))
    assert releases == [(False, True, 1, 1)] * 3, releases
    assert pointer(chart())["ok"] and names().count("click") == 1

    for control in ["<input type=password>", "<form><button>Submit</button></form>", "<a href=#><svg></svg></a>"]:
        assert evaluate("document.body.innerHTML = " + json.dumps(control) + "; true")
        assert evaluate("""(() => {
          window.touched = false;
          const node = document.querySelector('input,button,svg');
          node.style.cssText = 'position:fixed;left:0;top:0;width:60px;height:60px';
          node.addEventListener('pointerover', () => window.touched = true);
          return true;
        })()""")
        failed = rpc({"pointerClick": {"tabId": tab, "target": {"point": {"x": 30, "y": 30}}}})
        assert not failed["ok"] and not evaluate("window.touched"), control


def check_hidden_capture(tab):
    """A hidden page can leave animation callbacks pending indefinitely."""
    def evaluate(expression):
        reply = rpc({"eval": {"tabId": tab, "expression": expression}})
        assert reply["ok"], reply
        return reply["data"]["value"]

    def capture(annotate):
        reply = rpc({"screenshot": {"tabId": tab, "annotate": annotate}})
        assert reply["ok"] and reply["data"]["base64Data"]
        return reply["data"]["base64Data"]

    assert evaluate("""
        document.body.innerHTML = '<button style="margin:40px">Open</button>';
        window.requestedFrames = 0;
        window.requestAnimationFrame = () => ++window.requestedFrames;
        true
    """)
    snapshot = rpc({"snapshot": {"tabId": tab}})
    assert snapshot["ok"] and snapshot["data"]["elements"]
    plain = capture(False)
    assert capture(True) != plain, "Badges missing from the annotated capture"
    assert evaluate("window.requestedFrames") == 0, "Capture waited for the page's animation clock"
    assert evaluate("document.getElementById('__vapor_annotate_overlay__') === null")
    assert capture(False) == plain, "Badges left on the page"


def raw_exchange(payload, timeout=10):
    with socket.create_connection(("127.0.0.1", port), timeout=timeout) as sock:
        sock.sendall(payload)
        chunks = []
        while True:
            try:
                chunk = sock.recv(65536)
            except ConnectionResetError:
                break
            if not chunk:
                break
            chunks.append(chunk)
    return b"".join(chunks)


def status_of(response):
    return int(response.split(b" ", 2)[1]) if response.startswith(b"HTTP/1.1 ") else None


# --- Fixture site: an http page that tries to send its tab to file:, data: and javascript: URLs.
fixture_port = free_port()
fixture_root = f"http://127.0.0.1:{fixture_port}"
direct_seen = {phase: threading.Event() for phase in (
    "fetch",
    "input", "keydown", "capture", "invalid", "separate", "preview", "named", "outside", "commit",
    "other-input", "other-change", "other-keydown", "other-keypress", "other-keyup", "other-click", "other-hidden",
)}
direct_requests = []
guard_changed = threading.Condition()
guard_rows = {}
guard_frames = {}
with tempfile.TemporaryDirectory(prefix="vapor-browser-hardening-") as home:
    secret = Path(home) / "secret.txt"
    secret.write_text("VAPOR-SECRET-FILE-CONTENTS\n")
    pages = {
        "/index.html": f"""<html><head><title>A-page</title></head><body>
<button id="jsopen" onclick="window.open('javascript:document.title=\\'JSURL-RAN\\';void 0')">jsopen</button>
<button id="fileopen" onclick="window.open('file://{secret}')">fileopen</button>
<button id="dataopen" onclick="window.open('data:text/html,<title>DATA-POPUP</title>')">dataopen</button>
<button id="httpopen" onclick="window.open('{fixture_root}/second.html')">httpopen</button>
<a id="filelink" href="file://{secret}">file link</a>
<a id="redirfile" href="/redirect-file">redirect to file</a>
<a id="redirdata" href="/redirect-data">redirect to data</a>
</body></html>""",
        "/second.html": "<html><head><title>Second</title></head><body>second</body></html>",
        "/slow-subresource.html": "<html><head><title>Committed</title></head><body>committed<img src=\"/hang\"></body></html>",
    }

    class Fixture(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def record_form(self, path, data):
            with guard_changed:
                guard_rows.setdefault(path, []).append(data)
                guard_changed.notify_all()
            if path.endswith("-sibling") and data == "q=edited&k=kept":
                # Prove which frame received the otherwise indistinguishable request.
                body = b"<script>fetch('/received' + location.pathname + '?' + window.name)</script>"
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            self.send_response(204)
            self.end_headers()

        def do_POST(self):
            length = int(self.headers.get("Content-Length", "0"))
            if not self.path.startswith("/guard-post-") or not 0 <= length <= 4096:
                self.send_error(400)
                return
            self.record_form(self.path, self.rfile.read(length).decode("ascii"))

        def do_GET(self):
            if self.path.startswith("/received/guard-"):
                path, _, frame = self.path.removeprefix("/received").partition("?")
                with guard_changed:
                    guard_frames.setdefault(path, []).append(frame)
                    guard_changed.notify_all()
                self.send_response(204)
                self.end_headers()
                return
            if self.path.startswith("/guard-get-"):
                path, _, query = self.path.partition("?")
                self.record_form(path, query)
                return
            for phase, seen in direct_seen.items():
                if self.path.startswith("/direct-" + phase + "?"):
                    direct_requests.append(self.path)
                    seen.set()
                    self.send_response(204)
                    self.end_headers()
                    return
            redirects = {
                "/redirect-file": f"file://{secret}",
                "/redirect-data": "data:text/html,<title>REDIRECT-DATA</title>VAPOR-SECRET-REDIRECT",
            }
            if self.path in ("/hang", "/hang-document"):
                # Never answer within the daemon's 20 s load timeout.
                time.sleep(26)
                return
            if self.path in redirects:
                self.send_response(302)
                self.send_header("Location", redirects[self.path])
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            body = pages.get(self.path)
            if body is None:
                self.send_response(404)
                self.end_headers()
                return
            payload = body.encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

    fixture = http.server.ThreadingHTTPServer(("127.0.0.1", fixture_port), Fixture)
    threading.Thread(target=fixture.serve_forever, daemon=True).start()

    environment = dict(os.environ, HOME=home, XDG_STATE_HOME=f"{home}/state")
    for key in ("VAPOR_BROWSER_URL", "VAPOR_BROWSER_SERVE_TOKEN", "VAPOR_BROWSER_TOKEN"):
        environment.pop(key, None)

    def check_transport():
        # --- MCP: GET /mcp is 405, parse errors carry "id": null.
        status, headers, _ = request("GET", "/mcp")
        assert status == 405 and headers.get("Allow") == "POST", (status, dict(headers))
        reply = raw_exchange(
            f"POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nContent-Type: application/json\r\n"
            f"Content-Length: 9\r\nConnection: close\r\n\r\n{{not json".encode()
        )
        body = json.loads(reply.split(b"\r\n\r\n", 1)[1])
        assert "id" in body and body["id"] is None and body["error"]["code"] == -32700, body
        print("PASS: GET /mcp is 405 with Allow: POST; parse errors carry id null")

        # --- HTTP framing.
        health = json.dumps({"health": {}}).encode()
        chunked = b"".join(b"%x\r\n%s\r\n" % (1, health[i:i + 1]) for i in range(len(health))) + b"0\r\n\r\n"
        head = f"POST /rpc HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nContent-Type: application/json\r\nConnection: close\r\n"
        reply = raw_exchange((head + "Transfer-Encoding: chunked\r\n\r\n").encode() + chunked)
        assert status_of(reply) == 200 and b'"ok":true' in reply, reply[:300]
        reply = raw_exchange((head + "Transfer-Encoding: gzip, chunked\r\n\r\n").encode() + chunked)
        assert status_of(reply) == 501, reply[:300]
        reply = raw_exchange((head + "Transfer-Encoding: chunked\r\nContent-Length: 5\r\n\r\n").encode() + chunked)
        assert status_of(reply) == 400, reply[:300]
        bad = b"%x\r\n%sXX0\r\n\r\n" % (len(health), health)
        reply = raw_exchange((head + "Transfer-Encoding: chunked\r\n\r\n").encode() + bad)
        assert status_of(reply) == 400 and b"CRLF" in reply, reply[:300]
        # More than 32 receives even at the 64 KiB maximum. The command is in the
        # last packet and only valid if the server keeps the opening brace too.
        large = b"{" + b" " * (2 << 20) + health[1:]
        for framing, wire in (
            (f"Content-Length: {len(large)}", large),
            ("Transfer-Encoding: chunked", b"%x\r\n%s\r\n0\r\n\r\n" % (len(large), large)),
        ):
            reply = raw_exchange((head + framing + "\r\n\r\n").encode() + wire)
            assert status_of(reply) == 200 and b'"ok":true' in reply, reply[:300]
        # A large body in many small chunks finishes promptly (decoding is incremental).
        filler = json.dumps({"listTabs": {"profile": "x" * 200_000}}).encode()
        many = b"".join(b"%x\r\n%s\r\n" % (len(filler[i:i + 16]), filler[i:i + 16]) for i in range(0, len(filler), 16))
        started = time.monotonic()
        reply = raw_exchange((head + "Transfer-Encoding: chunked\r\n\r\n").encode() + many + b"0\r\n\r\n", timeout=30)
        assert status_of(reply) == 200, reply[:300]
        assert time.monotonic() - started < 10, time.monotonic() - started
        print("PASS: chunked bodies decode incrementally; other transfer codings, CL+TE and missing CRLF are refused")

        # --- A client that trickles its headers is cut off after about 5 seconds with a 408.
        with socket.create_connection(("127.0.0.1", port), timeout=15) as slow:
            started = time.monotonic()
            slow.sendall(f"GET /health HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n".encode())
            reply = slow.recv(65536)
            elapsed = time.monotonic() - started
        assert status_of(reply) == 408, reply[:200]
        assert 3 < elapsed < 10, elapsed
        print("PASS: an incomplete request head gets 408 after about 5 seconds")

        # --- Connection cap: 64 idle connections, the next one gets 503, then capacity returns.
        idle = [socket.create_connection(("127.0.0.1", port), timeout=10) for _ in range(64)]
        try:
            time.sleep(0.5)
            reply = raw_exchange(f"GET /health HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n\r\n".encode())
            assert status_of(reply) == 503, reply[:200]
        finally:
            for sock in idle:
                sock.close()
        deadline = time.monotonic() + 10
        while True:
            reply = raw_exchange(f"GET /health HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n\r\n".encode())
            if status_of(reply) == 200:
                break
            assert time.monotonic() < deadline, f"capacity never returned: {reply[:200]}"
            time.sleep(0.2)
        print("PASS: the 65th concurrent connection gets 503 and capacity returns when connections close")

        # --- A failed open leaves no tab behind (both restricted port :1 and closed TCP port).
        closed_port = free_port()
        for bad_url in ("http://127.0.0.1:1/", f"http://127.0.0.1:{closed_port}/"):
            result = rpc({"openTab": {"url": bad_url, "ephemeral": True}})
            assert not result["ok"], (bad_url, result)
            tabs = rpc({"listTabs": {}})
            assert tabs["ok"] and tabs["data"] == [], (bad_url, tabs)
        print("PASS: a failed open closes its tab")

        # A page that committed but is still loading a subresource at the timeout is kept, with a
        # warning; a document that never arrives is closed.
        kept = rpc({"openTab": {"url": f"{fixture_root}/slow-subresource.html", "ephemeral": True}})
        assert kept["ok"] and "timed out" in (kept["data"].get("warning") or ""), kept
        assert [t["tabId"] for t in rpc({"listTabs": {}})["data"]] == [kept["data"]["tabId"]]
        rpc({"closeTab": {"tabId": kept["data"]["tabId"]}})
        lost = rpc({"openTab": {"url": f"{fixture_root}/hang-document", "ephemeral": True}})
        assert not lost["ok"] and "timed out" in lost["error"], lost
        assert rpc({"listTabs": {}})["data"] == []
        print("PASS: a timeout after the page committed keeps the tab with a warning; before commit it closes it")

    def check_pages():
        # --- Pages cannot send the agent's tab to file:, data: or javascript: URLs.
        opened = rpc({"openTab": {"url": f"{fixture_root}/index.html", "ephemeral": True}})
        assert opened["ok"], opened
        tab = opened["data"]["tabId"]

        if run_page_group("editing"):
            check_navigation(tab)
        check_type_submit(tab)
        if run_page_group("buttons"):
            check_pointer_click(tab)
            print("PASS: hidden custom controls receive one page-local pointer click and stop on interruption")
            check_hidden_capture(tab)
            print("PASS: a hidden tab shows annotations for one capture without requesting animation frames")
        rpc({"closeTab": {"tabId": tab}})

    def check_navigation(tab):
        # Exercise the shipping CLI and RPC on the private daemon. An ephemeral tab
        # may discover capabilities but cannot persist a demonstration or start a replay.
        discover = subprocess.run([str(binary), "capabilities", tab, "--url", base],
                                  env=environment, capture_output=True, text=True, timeout=10)
        assert discover.returncode == 0 and json.loads(discover.stdout) == [], discover.stderr
        for operation in ({"teachWorkflow": {"tabId": tab, "name": "demo"}},
                          {"runWorkflow": {"tabId": tab, "name": "demo", "inputs": {}}}):
            denied = rpc(operation)
            assert not denied["ok"] and "persistent profile" in denied["error"], denied
        print("PASS: real CLI discovery and ephemeral workflow isolation")

        def tab_state():
            value = rpc({"eval": {"tabId": tab, "expression": "JSON.stringify([location.href, document.title, document.body ? document.body.innerText : ''])"}})
            assert value["ok"], value
            return json.loads(value["data"]["value"])

        for button in ("fileopen", "dataopen", "jsopen"):
            clicked = rpc({"eval": {"tabId": tab, "expression": f"document.getElementById('{button}').click(); true"}})
            assert clicked["ok"], clicked
            time.sleep(1.0)
            href, title, text = tab_state()
            assert href == f"{fixture_root}/index.html", (button, href)
            assert title == "A-page", (button, title)
            assert "VAPOR-SECRET" not in text, (button, text)
        moved = rpc({"eval": {"tabId": tab, "expression": "location.href = 'data:text/html,<title>DATA-NAV</title>'; true"}})
        assert moved["ok"], moved
        clicked = rpc({"eval": {"tabId": tab, "expression": "document.getElementById('filelink').click(); true"}})
        assert clicked["ok"], clicked
        time.sleep(1.0)
        href, title, text = tab_state()
        assert href == f"{fixture_root}/index.html" and title == "A-page", (href, title)
        # A page link that the server redirects to file: or data: does not leave the http page.
        for link in ("redirfile", "redirdata"):
            clicked = rpc({"eval": {"tabId": tab, "expression": f"document.getElementById('{link}').click(); true"}})
            assert clicked["ok"], clicked
            time.sleep(1.0)
            href, title, text = tab_state()
            assert href.startswith("http://"), (link, href)
            # A cancelled data: redirect can leave the tab on the (empty) http redirect response.
            if href != f"{fixture_root}/index.html":
                assert rpc({"navigate": {"tabId": tab, "url": f"{fixture_root}/index.html"}})["ok"]
            assert "VAPOR-SECRET" not in text and title not in ("REDIRECT-DATA",), (link, title, text)
        logs = rpc({"logs": {"tabId": tab, "clear": False}})
        blocked = [entry for entry in logs["data"] if "Blocked page" in entry["message"]]
        assert len(blocked) >= 4, logs

        # Positive control: an http(s) popup still loads into the same tab.
        clicked = rpc({"eval": {"tabId": tab, "expression": "document.getElementById('httpopen').click(); true"}})
        assert clicked["ok"], clicked
        deadline = time.monotonic() + 10
        while tab_state()[0] != f"{fixture_root}/second.html":
            assert time.monotonic() < deadline, tab_state()
            time.sleep(0.2)
        # The agent itself may still navigate to a data: URL.
        navigated = rpc({"navigate": {"tabId": tab, "url": "data:text/html,<title>AGENT-DATA</title>"}})
        assert navigated["ok"], navigated
        assert tab_state()[1] == "AGENT-DATA", tab_state()
        # ...and open a file: URL written with a single slash, which WebKit rewrites to file:///.
        agent_file = Path(home) / "agent file.html"
        agent_file.write_text("<html><head><title>AGENT-FILE</title></head><body>agent file</body></html>")
        single_slash = "file:" + str(agent_file).replace(" ", "%20")
        assert single_slash.startswith("file:/") and not single_slash.startswith("file://"), single_slash
        file_tab = rpc({"openTab": {"url": single_slash, "ephemeral": True}})
        assert file_tab["ok"], file_tab
        title = rpc({"eval": {"tabId": file_tab["data"]["tabId"], "expression": "document.title"}})
        assert title["ok"] and title["data"]["value"] == "AGENT-FILE", (single_slash, title)
        rpc({"closeTab": {"tabId": file_tab["data"]["tabId"]}})
        # An agent `open` of an http URL that redirects to file: or data: never lands there either:
        # the exemption covers only the exact URL the agent asked for.
        for path in ("/redirect-file", "/redirect-data"):
            result = rpc({"openTab": {"url": f"{fixture_root}{path}", "ephemeral": True}})
            if result["ok"]:
                other = result["data"]["tabId"]
                value = rpc({"eval": {"tabId": other, "expression": "JSON.stringify([location.href, document.body ? document.body.innerText : ''])"}})
                if value["ok"]:
                    other_href, other_text = json.loads(value["data"]["value"])
                    assert not other_href.startswith(("file:", "data:")), (path, other_href)
                    assert "VAPOR-SECRET" not in other_text, (path, other_text)
                rpc({"closeTab": {"tabId": other}})
            listed = [entry["tabId"] for entry in rpc({"listTabs": {}})["data"]]
            assert listed == [tab], (path, listed)
        print("PASS: pages cannot navigate, pop up or redirect to file:, data: or javascript:; http popups and agent data:/file: loads still work")

        # Read the entire two-part HTTP response, including a marker at the end.
        large = rpc({"eval": {"tabId": tab, "expression": "'row/'.repeat(65536) + 'end'"}})
        assert large["ok"] and large["data"]["value"] == "row/" * 65536 + "end"

        # --- Screenshots: the daemon never writes a file, whatever path it is given.
        target = Path(home) / "written-by-daemon.png"
        shot = rpc({"screenshot": {"tabId": tab, "path": str(target), "annotate": False}})
        assert shot["ok"] and shot["data"]["base64Data"], shot
        assert shot["data"].get("savedPath") is None, shot["data"].get("savedPath")
        status, _, raw = request("POST", "/mcp", {
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": {"name": "browser_screenshot", "arguments": {"tabId": tab, "path": str(target)}},
        })
        assert status == 200, raw
        content = json.loads(raw)["result"]["content"]
        assert content[0]["type"] == "image" and content[-1]["text"].startswith("Not saved to"), content
        time.sleep(0.2)
        assert not target.exists(), "the daemon wrote a screenshot to a caller-chosen path"

        # The CLI's --out still writes locally.
        out = Path(home) / "cli-out.png"
        cli = subprocess.run(
            [str(binary), "screenshot", tab, "--out", str(out), "--url", base],
            env=environment, capture_output=True, text=True, timeout=60,
        )
        assert cli.returncode == 0 and out.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n", (cli.returncode, cli.stderr)
        # Vapor Browser answers WebAuthn itself. A hidden ephemeral tab (memory-only passkeys, no
        # keychain) on http://localhost, a secure context: saving needs a person, so it fails
        # at once with NotAllowedError, and a passkey the tab lacks is logged as webauthn_blocked.
        local = rpc({"openTab": {"url": f"http://localhost:{fixture_port}/second.html", "ephemeral": True}})
        assert local["ok"], local
        local_tab = local["data"]["tabId"]
        ceremony = """(() => { window.__passkeys = null; (async () => { const r = {};
          r.locked = Object.getOwnPropertyDescriptor(CredentialsContainer.prototype, 'create').configurable === false;
          try { await navigator.credentials.create({ publicKey: { rp: { name: 'x' }, user: { id: new Uint8Array([1]), name: 'a', displayName: 'a' },
            challenge: new Uint8Array(16), pubKeyCredParams: [{ type: 'public-key', alg: -7 }] } }); r.create = 'resolved'; } catch (e) { r.create = e.name; }
          try { await navigator.credentials.get({ publicKey: { challenge: new Uint8Array(16) } }); r.get = 'resolved'; } catch (e) { r.get = e.name; }
          window.__passkeys = JSON.stringify(r); })(); return 'started'; })()"""
        assert rpc({"eval": {"tabId": local_tab, "expression": ceremony}})["ok"]
        deadline = time.monotonic() + 10
        while True:
            value = rpc({"eval": {"tabId": local_tab, "expression": "window.__passkeys"}})["data"]["value"]
            if value:
                break
            assert time.monotonic() < deadline, "passkey calls never settled"
            time.sleep(0.1)
        assert json.loads(value) == {"locked": True, "create": "NotAllowedError", "get": "NotAllowedError"}, value
        logged = rpc({"logs": {"tabId": local_tab, "clear": False}})["data"]
        assert [entry["message"] for entry in logged if entry["kind"] == "webauthn_blocked"] == [
            "Passkey request not served: needsPerson", "Passkey request not served: noSavedPasskey"], logged
        check_conditional_route(local_tab)
        print("PASS: a new passkey request survives a route change and stops when the page leaves that step")
        rpc({"closeTab": {"tabId": local_tab}})
        print("PASS: a hidden tab cannot save a passkey without a person, and a missing passkey is logged")

        # The stdio MCP bridge saves `path` on the agent's side.
        bridged = Path(home) / "bridge" / "shot.png"
        call = {"jsonrpc": "2.0", "id": 9, "method": "tools/call",
                "params": {"name": "browser_screenshot", "arguments": {"tabId": tab, "path": str(bridged)}}}
        bridge = subprocess.run(
            [str(binary), "mcp", "--url", base], input=json.dumps(call) + "\n",
            env=environment, capture_output=True, text=True, timeout=60,
        )
        reply = json.loads(bridge.stdout.strip().splitlines()[-1])
        texts = [block.get("text", "") for block in reply["result"]["content"]]
        assert texts[-1] == f"Saved screenshot to {bridged}", texts
        assert not any(text.startswith("Not saved to") for text in texts), texts
        assert bridged.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n"
        print("PASS: the daemon never writes screenshot paths; the CLI --out and the MCP bridge save locally")

    log_path = Path(home) / "daemon.log"
    log = log_path.open("w")
    daemon = subprocess.Popen(
        [str(binary), "serve", "--listen", f"127.0.0.1:{port}", "--idle-ttl", "0"],
        env=environment, stdout=log, stderr=subprocess.STDOUT,
    )
    try:
        deadline = time.monotonic() + 20
        while True:
            assert daemon.poll() is None, f"daemon exited early ({daemon.returncode}): {log_path.read_text()}"
            try:
                status, _, _ = request("GET", "/health")
                if status == 200:
                    break
            except OSError:
                pass
            assert time.monotonic() < deadline, "daemon never answered /health"
            time.sleep(0.2)

        if args.group in (None, "transport"):
            check_transport()
        if args.group != "transport":
            check_pages()
    except BaseException:
        log.flush()
        sys.stderr.write("\n--- vapor-browser daemon.log tail ---\n")
        sys.stderr.write(log_path.read_text(errors="replace")[-4000:])
        sys.stderr.write("\n--- end daemon.log ---\n")
        raise
    finally:
        fixture.shutdown()
        daemon.terminate()
        try:
            code = daemon.wait(timeout=15)
        except subprocess.TimeoutExpired:
            daemon.kill()
            daemon.wait()
            raise AssertionError("SIGTERM did not stop the daemon (termination must not be cancelled)")
        log.close()
    assert code == 0, f"daemon exited {code} after SIGTERM: {log_path.read_text()[-2000:]}"
    print("PASS: SIGTERM still stops the daemon cleanly")
