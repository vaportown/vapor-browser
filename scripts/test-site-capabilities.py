#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""End-to-end WebKit verification for offscreen scroll, passive NetworkTap, 4-rung bailout, and write fencing."""
from concurrent.futures import ThreadPoolExecutor
import copy
import hashlib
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
import urllib.parse
import urllib.request

from ports import free_port

binary = Path(sys.argv[1]).resolve()
assert binary.is_file(), f"Missing vapor-browser executable: {binary}"

site_port = free_port()
api_port = free_port()
sso_port = free_port()
daemon_port = free_port()
site_origin = f"http://127.0.0.1:{site_port}"
api_origin = f"http://127.0.0.1:{api_port}"
sso_origin = f"http://127.0.0.1:{sso_port}"
daemon_base = f"http://127.0.0.1:{daemon_port}"

published_posts: list[str] = []
provider_calls: list[str] = []
paged_requests: list[int] = []
force_indeterminate_readback = False
stalled_write_closed = threading.Event()


class LoopbackSiteHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _send(self, status: int, content_type: str, payload: bytes, extra_headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        parsed = urllib.parse.urlsplit(self.path)
        query = urllib.parse.parse_qs(parsed.query)

        if parsed.path == "/limited" and "older" in query:
            self._send(200, "application/json", b'{"items":[{"id":"old","title":"Old result"}]}')
            return

        if parsed.path in ("/limited", "/unexpected", "/overloaded"):
            provider_calls.append(parsed.path)
            if "slow" in query:
                # Outlast the inter-action spacing. The next click must wait for this response.
                time.sleep(0.9)
            status = {"/limited": 429, "/unexpected": 200, "/overloaded": 503}[parsed.path]
            self._send(status, "text/html", b"<html>Wait before continuing.</html>", {"Retry-After": "90"})
            return

        if parsed.path == "/swapped":
            provider_calls.append(parsed.path)
            self._send(200, "text/html", b"""<div style="height:6400px"></div>
                <script>addEventListener('scroll', () => fetch('/unexpected'));</script>""")
            return

        if parsed.path in ("/scroll-step", "/ready"):
            provider_calls.append(parsed.path)
            self._send(200, "application/json", b'{}')
            return

        if parsed.path == "/delayed":
            provider_calls.append(parsed.path)
            if "stall" in query:
                # Longer than the request deadline, shorter than the bounded CLI timeout.
                time.sleep(8)
            else:
                time.sleep(0.9)
                provider_calls.append("response")
            try:
                self._send(200, "application/json", b'{"ok":true}')
            except (BrokenPipeError, ConnectionResetError):
                pass
            return

        if parsed.path == "/api-pause":
            provider_calls.append(parsed.path)
            if "slow" in query:
                time.sleep(0.9)
            self._send(429 if "burst" in query else 200, "application/json",
                       b'{"errors":[{"extensions":{"code":"RATE_LIMITED"}}]}',
                       {"Retry-After": "105"})
            return

        if parsed.path == "/viewer":
            case = query.get("case", ["single"])[0]
            viewer = "t2_x/path/@t2_ada" if case == "malformed" else "t2_ada"
            html = f'<shreddit-app logged-in-user-id="{viewer}">App</shreddit-app>'
            if case == "multiple":
                html += '<shreddit-app logged-in-user-id="t2_other">App</shreddit-app>'
            html += '<a href="/user/ada_builder/dashboard/">Dashboard</a>'
            self._send(200, "text/html", html.encode())
            return

        if parsed.path == "/company/77/admin/analytics/followers/":
            html = """<!doctype html>
            <div class="org-view-page-followers-modal org-invite-to-follow-picker__modal">
              <li class="artdeco-list__item"><input id="invitee-picker-connection-item-1"></li>
              <button>Show more results</button>
            </div>
            <script>
            const button = document.querySelector('button');
            button.addEventListener('click', () => {
              const prior = Number(button.dataset.last);
              const now = performance.now();
              button.dataset.last = now;
              if (now - prior < 490) button.dataset.tooFast = '1';
              const n = document.querySelectorAll('input').length + 1;
              button.insertAdjacentHTML('beforebegin',
                  '<li class="artdeco-list__item"><input id="invitee-picker-connection-item-' + n + '"></li>');
              if (location.search) fetch(n === 2 ? '/limited' : '/unexpected');
            });
            </script>"""
            self._send(200, "text/html", html.encode())
            return

        if parsed.path == "/redirect-action":
            html = f"""<!doctype html>
            <button id="first" onclick="setTimeout(() => location.href='{api_origin}/wrong-page', 225)">First</button>
            <button id="second">Second</button>
            """
            self._send(200, "text/html", html.encode())
            return

        if parsed.path == "/pace":
            html = """<!doctype html>
            <button id="first" onclick="fetch('/limited')">First</button>
            <button id="second" onclick="fetch('/unexpected')">Second</button>
            """
            if "slow" in query:
                send = {
                    "fetch": "fetch('/limited?slow=1')",
                    "xhr": "const r=new XMLHttpRequest(); r.open('GET','/limited?slow=1'); r.send()",
                    "ok": "fetch('/delayed')",
                    "stall": "fetch('/delayed?stall=1')",
                }[query["slow"][0]]
                html = html.replace("fetch('/limited')", send)
            if "api" in query:
                kind = query["api"][0]
                ready = "const r=new XMLHttpRequest(); r.open('GET','/ready',false); r.send()"
                send = {
                    "1": "fetch('/api-pause')",
                    "loadfetch": "fetch('/api-pause?slow=1')",
                    "loadxhr": "const r=new XMLHttpRequest(); r.open('GET','/api-pause?slow=1'); r.send()",
                    "loadlate": "const r=new XMLHttpRequest(); r.open('GET','/api-pause',false); r.send()",
                    "loadfast": ready,
                    # Fill the sample ring before native code can check the invalidated scroll.
                    "loadburst": """
                      const pause = new XMLHttpRequest();
                      pause.open('GET', '/api-pause?burst=1', false);
                      pause.send();
                      for (let i = 0; i < 32; ++i) { %s; }
                    """ % ready,
                    "loadswap": ready + "; location.replace('/swapped')",
                    "loadbusy": ready,
                    "loadok": "fetch('/delayed')",
                    "loadrace": "fetch('/delayed')",
                    "loadrefusal": "fetch('/api-pause?slow=1')",
                    "loadstall": "fetch('/delayed?stall=1')",
                }[kind]
                if kind in ("loadlate", "loadrace", "loadrefusal", "loadfast", "loadburst", "loadswap", "loadbusy"):
                    # Start a request after approval, before moving the page.
                    # A synchronous XHR can finish in this same interval.
                    send = """
                      const root = document.scrollingElement;
                      Object.defineProperty(document, 'scrollingElement', {configurable:true, get() {
                        %s
                        %s;
                        return root;
                      }});
                    """ % ("" if kind == "loadbusy" else "delete document.scrollingElement;", send)
                html += """<div style="height:6400px"></div><script>
                  const move = window.scrollBy.bind(window);
                  window.scrollBy = (...args) => { fetch('/scroll-step'); move(...args); };
                  addEventListener('scroll', () => fetch('/unexpected'));
                """ + send + ";</script>"
            if "tap" in query:
                html += """<script>
                  fetch('/limited?older=1').then(r => r.json()).then(() => fetch('/limited'))
                    .then(r => r.text()).then(() => document.body.id = 'loaded');
                </script>"""
            self._send(200, "text/html", html.encode())
            return

        if parsed.path == "/feed":
            drift = "1" if query.get("drift") == ["1"] else "0"
            html = f"""<!doctype html>
<html>
<head><meta charset="utf-8"><title>Loopback Feed</title></head>
<body style="margin:0;padding:0">
  <header><span id="viewer-handle">@builder_a</span></header>
  <main id="feed-list"></main>
  <div id="spacer" style="height:6400px"></div>
  <script>
    const list = document.getElementById('feed-list');
    let mounted = 0;
    function mountUpTo(target) {{
      while (mounted < target && mounted < 40) {{
        mounted += 1;
        const row = document.createElement('article');
        row.className = 'feed-row';
        row.setAttribute('data-id', 'dom-' + mounted);
        row.style.height = '110px';
        row.textContent = 'DOM item ' + mounted;
        list.appendChild(row);
      }}
    }}
    mountUpTo(10);
    window.addEventListener('scroll', () => {{
      window.requestAnimationFrame(() => {{
        const extra = Math.floor(window.scrollY / 300) * 8;
        mountUpTo(10 + extra);
      }});
    }});
    fetch('/api/feed.json?drift={drift}', {{ credentials: 'same-origin' }}).catch(() => null);
  </script>
</body>
</html>"""
            headers = {"Set-Cookie": "viewer_sid=sub_alpha_1; Path=/; HttpOnly"}
            self._send(200, "text/html; charset=utf-8", html.encode("utf-8"), headers)
            return

        if parsed.path == "/paged-list":
            # A list that loads five rows a page, only while the page is visible,
            # inside a scrolling box within the named list. Each page also brings
            # a burst of unrelated responses on a matching path.
            html = """<!doctype html>
<html><body>
  <span id="viewer-handle">@pager</span>
  <nav role="navigation" aria-label="Thread list" style="display:block">
    <div id="box" style="height:200px;overflow-y:auto"><div id="rows"></div></div>
  </nav>
  <script>
    let page = 0, loading = false, done = false;
    const box = document.getElementById('box'), rows = document.getElementById('rows');
    function load() {
      loading = true;
      fetch('/api/paged?page=' + page).then((r) => r.json()).then((j) => {
        for (const item of j.pagedMailbox.items) {
          const row = document.createElement('div');
          row.className = 'paged-row';
          row.style.height = '60px';
          row.textContent = item.id;
          rows.appendChild(row);
        }
        done = !j.pagedMailbox.hasNext;
        page += 1;
        loading = false;
        for (let i = 0; i < 12; i += 1) fetch('/api/paged-noise?n=' + page + '-' + i);
      });
    }
    load();
    box.addEventListener('scroll', () => {
      if (document.visibilityState !== 'visible' || loading || done) return;
      if (box.scrollTop + box.clientHeight >= box.scrollHeight - 120) load();
    });
  </script>
</body></html>"""
            headers = {"Set-Cookie": "viewer_sid=sub_pager; Path=/; HttpOnly"}
            self._send(200, "text/html; charset=utf-8", html.encode("utf-8"), headers)
            return

        if parsed.path == "/api/paged":
            number = int(query.get("page", ["0"])[0])
            paged_requests.append(number)
            items = [{"id": f"row-{number * 5 + k}"} for k in range(5)]
            body = json.dumps({"pagedMailbox": {"items": items, "hasNext": number < 7}}).encode("utf-8")
            self._send(200, "application/json; charset=utf-8", body)
            return

        if parsed.path == "/api/paged-noise":
            self._send(200, "application/json; charset=utf-8", json.dumps({"noise": "x" * 200}).encode("utf-8"))
            return

        if parsed.path == "/api/feed.json":
            if query.get("drift") == ["1"]:
                body = json.dumps({"schemaChanged": True, "unexpected": []}).encode("utf-8")
            else:
                items = [
                    {"id": "net-1", "title": "First network item"},
                    {"id": "net-2", "title": "Second network item"},
                    {"id": "net-3", "title": "Third network item"},
                ]
                body = json.dumps({"feed": {"entries": items}}).encode("utf-8")
            self._send(200, "application/json; charset=utf-8", body)
            return

        if parsed.path == "/compose":
            posts_json = json.dumps(published_posts)
            indeterminate_flag = "true" if force_indeterminate_readback else "false"
            html = f"""<!doctype html>
<html>
<head><meta charset="utf-8"><title>Loopback Compose</title></head>
<body>
  <span id="viewer-handle">@writer</span>
  <textarea id="post-input" data-testid="postInput"></textarea>
  <input id="media-input" data-testid="fileInput" type="file" accept="image/png,image/jpeg" multiple />
  <div id="media-preview-slot"></div>
  <button id="publish-btn" data-testid="publishBtn" type="button">Publish</button>
  <div id="publish-status" data-indeterminate="{indeterminate_flag}"></div>
  <script>
    const existing = {posts_json};
    let uploadedFiles = [];
    document.getElementById('media-input').addEventListener('change', (ev) => {{
      const files = Array.from(ev.target.files || []);
      uploadedFiles = files.map((f) => ({{ name: f.name, type: f.type, size: f.size }}));
      const slot = document.getElementById('media-preview-slot');
      slot.innerHTML = '';
      if (uploadedFiles.length > 0) {{
        const box = document.createElement('div');
        box.setAttribute('data-testid', 'attachments');
        box.textContent = uploadedFiles.map((f) => f.name + ':' + f.type + ':' + f.size).join(',');
        // A preview can appear before the upload is ready for submission.
        const progress = document.createElement('span');
        progress.setAttribute('role', 'progressbar');
        progress.textContent = 'Uploading';
        slot.appendChild(progress);
        const publish = document.getElementById('publish-btn');
        publish.disabled = true;
        slot.appendChild(box);
        setTimeout(() => {{
          progress.remove();
          publish.disabled = false;
        }}, 40);
      }}
    }});
    document.getElementById('publish-btn').addEventListener('click', async () => {{
      const val = document.getElementById('post-input').value;
      const resp = await fetch('/api/publish', {{
        method: 'POST',
        headers: {{ 'Content-Type': 'application/json' }},
        body: JSON.stringify({{ text: val, files: uploadedFiles }})
      }});
      const out = await resp.json();
      const statusEl = document.getElementById('publish-status');
      if (statusEl.getAttribute('data-indeterminate') !== 'true') {{
        statusEl.setAttribute('data-created-id', out.id || '');
        statusEl.setAttribute('data-files', JSON.stringify(uploadedFiles));
        statusEl.textContent = val;
      }}
    }});
  </script>
</body>
</html>"""
            if "media" in query:
                html = html.replace("@writer", "@media")
            sid = "sub_media" if "media" in query else "sub_writer"
            headers = {"Set-Cookie": f"viewer_sid={sid}; Path=/; HttpOnly"}
            self._send(200, "text/html; charset=utf-8", html.encode("utf-8"), headers)
            return

        if parsed.path == "/sibling-feed":
            mode = query.get("mode", ["tap"])[0]
            html = f"""<!doctype html>
<html>
<head><meta charset="utf-8"><title>Sibling API Feed</title></head>
<body>
  <span id="viewer-handle">@builder_a</span>
  <main id="sibling-list"><div class="sibling-row">DOM fallback</div></main>
  <script>
    if ({json.dumps(mode)} === 'tap') {{
      setTimeout(() => {{
        fetch('{api_origin}/v2/items.json', {{ credentials: 'include' }}).catch(() => null);
        fetch('{sso_origin}/unlisted.json', {{ credentials: 'omit' }}).catch(() => null);
      }}, 250);
    }}
  </script>
</body>
</html>"""
            headers = {"Set-Cookie": "viewer_sid=sub_alpha_1; Path=/; HttpOnly"}
            self._send(200, "text/html; charset=utf-8", html.encode("utf-8"), headers)
            return

        if parsed.path == "/protected":
            self.send_response(302)
            self.send_header("Location", f"{sso_origin}/signin")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        if parsed.path == "/capture-page":
            html = """<!doctype html>
<html>
<head><meta charset="utf-8"><title>Catalog Capture</title></head>
<body>
  <span id="viewer-handle">@builder_a</span>
  <main id="catalog-list">
    <article class="catalog-card">Widget Alpha</article>
    <article class="catalog-card">Widget Beta</article>
  </main>
  <script>
    fetch('/api/catalog.json?api_key=super_secret_query_val', { credentials: 'same-origin' }).catch(() => null);
  </script>
</body>
</html>"""
            headers = {"Set-Cookie": "viewer_sid=sub_alpha_1; Path=/; HttpOnly"}
            self._send(200, "text/html; charset=utf-8", html.encode("utf-8"), headers)
            return

        if parsed.path == "/api/catalog.json":
            body = json.dumps(
                {
                    "data": {
                        "access_token": "tok_must_be_scrubbed_12345",
                        "authorization": "Bearer bearer_must_be_scrubbed_67890",
                        "items": [
                            {"id": "cat-1", "title": "Widget Alpha", "price": 19},
                            {"id": "cat-2", "title": "Widget Beta", "price": 29},
                        ],
                    }
                }
            ).encode("utf-8")
            self._send(200, "application/json; charset=utf-8", body)
            return

        if parsed.path == "/quoted-csrf":
            html = """<!doctype html>
<html>
<head><meta charset="utf-8"><title>Quoted CSRF Test</title></head>
<body>
  <a id="self-profile" href="https://127.0.0.1/in/ada-lovelace/">Ada Lovelace</a>
  <main>Ready</main>
</body>
</html>"""
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(html.encode("utf-8"))))
            self.send_header("Set-Cookie", 'JSESSIONID="ajax:quoted_token_99"; Path=/')
            self.send_header("Set-Cookie", "li_at=opaque_session_val; Path=/; HttpOnly")
            self.end_headers()
            self.wfile.write(html.encode("utf-8"))
            return

        if parsed.path == "/api/quoted-csrf-check":
            csrf_hdr = self.headers.get("csrf-token", "")
            if csrf_hdr == "ajax:quoted_token_99":
                body = json.dumps({"items": [{"id": "csrf-ok", "header": csrf_hdr}]}).encode("utf-8")
                self._send(200, "application/json; charset=utf-8", body)
            else:
                body = json.dumps({"error": "bad_csrf", "got": csrf_hdr}).encode("utf-8")
                self._send(403, "application/json; charset=utf-8", body)
            return

        if parsed.path == "/modal-composer":
            html = """<!doctype html>
<html>
<head><meta charset="utf-8"><title>Modal Composer Test</title></head>
<body>
  <a id="self-profile" href="https://127.0.0.1/in/ada-lovelace/">Ada Lovelace</a>
  <button id="open-composer" type="button">Start a post</button>
  <dialog data-testid="dialog" id="closed-dialog">
    <div role="textbox" contenteditable="true" id="decoy-editor"></div>
    <button id="decoy-unsave" type="button">Unsave</button>
    <button id="decoy-save" type="button">Save</button>
    <button id="decoy-post" type="button">Post</button>
  </dialog>
  <dialog data-testid="dialog" id="active-dialog">
    <div role="textbox" contenteditable="true" id="real-editor" aria-label="Text editor for creating content"></div>
    <div id="active-previews"></div>
    <button id="unsave-btn" type="button">Unsave</button>
    <button id="save-btn" type="button">Save</button>
    <button id="add-media-btn" type="button" aria-label="Add media">Add media</button>
    <button id="post-btn" type="button">Post</button>
  </dialog>
  <dialog data-testid="dialog" id="media-dialog">
    <button id="upload-computer-btn" type="button">Upload from computer</button>
    <div id="media-previews"></div>
    <button id="media-next-btn" type="button" disabled>Next</button>
  </dialog>
  <div id="modal-result" data-submitted="false"></div>
  <script>
    const state = {
      saveClicked: false,
      unsaveClicked: false,
      decoyTouched: false,
      mediaOpened: false,
      files: []
    };
    const closedDlg = document.getElementById('closed-dialog');
    const activeDlg = document.getElementById('active-dialog');
    const mediaDlg = document.getElementById('media-dialog');
    const realEditor = document.getElementById('real-editor');
    const mediaNextBtn = document.getElementById('media-next-btn');

    document.getElementById('decoy-save').addEventListener('click', () => { state.decoyTouched = true; });
    document.getElementById('decoy-unsave').addEventListener('click', () => { state.decoyTouched = true; });
    document.getElementById('decoy-post').addEventListener('click', () => { state.decoyTouched = true; });
    document.getElementById('decoy-editor').addEventListener('input', () => { state.decoyTouched = true; });

    document.getElementById('open-composer').addEventListener('click', () => {
      activeDlg.setAttribute('open', '');
    });
    document.getElementById('unsave-btn').addEventListener('click', () => { state.unsaveClicked = true; });
    document.getElementById('save-btn').addEventListener('click', () => { state.saveClicked = true; });
    document.getElementById('add-media-btn').addEventListener('click', () => {
      state.mediaOpened = true;
      mediaDlg.setAttribute('open', '');
    });
    document.getElementById('upload-computer-btn').addEventListener('click', () => {
      // Simulate LinkedIn creating a detached <input type="file"> on click.
      const detached = document.createElement('input');
      detached.type = 'file';
      detached.multiple = true;
      detached.addEventListener('change', () => {
        const list = Array.from(detached.files || []);
        state.files = list.map((f) => ({ name: f.name, type: f.type, size: f.size }));
        const previews = document.getElementById('media-previews');
        previews.innerHTML = '';
        for (const f of list) {
          const img = document.createElement('img');
          img.src = URL.createObjectURL(f);
          img.width = 24;
          img.height = 24;
          previews.appendChild(img);
        }
        if (list.length > 0) {
          mediaNextBtn.disabled = false;
        }
      });
      detached.click();
    });
    mediaNextBtn.addEventListener('click', () => {
      mediaDlg.removeAttribute('open');
      const activePreviews = document.getElementById('active-previews');
      activePreviews.innerHTML = '';
      for (const f of state.files) {
        const span = document.createElement('span');
        span.textContent = f.name;
        activePreviews.appendChild(span);
      }
    });
    document.getElementById('post-btn').addEventListener('click', () => {
      const result = document.getElementById('modal-result');
      const protoNative = Function.prototype.toString.call(HTMLInputElement.prototype.click).includes('[native code]');
      const payload = {
        submitted: true,
        text: realEditor.innerText || '',
        innerHTML: realEditor.innerHTML || '',
        saveClicked: state.saveClicked,
        unsaveClicked: state.unsaveClicked,
        decoyTouched: state.decoyTouched,
        mediaOpened: state.mediaOpened,
        files: state.files,
        prototypeRestored: protoNative && typeof window.__vaporRestoreFilePicker !== 'function'
      };
      result.setAttribute('data-submitted', 'true');
      result.setAttribute('data-payload', JSON.stringify(payload));
      activeDlg.removeAttribute('open');
    });
  </script>
</body>
</html>"""
            headers = {"Set-Cookie": "viewer_sid=sub_alpha_1; Path=/; HttpOnly"}
            self._send(200, "text/html; charset=utf-8", html.encode("utf-8"), headers)
            return

        if parsed.path == "/shadow-chat":
            qs = urllib.parse.parse_qs(parsed.query)
            mode = (qs.get("mode") or ["enter"])[0]
            btn_html = '<button id="shadow-send-btn" type="button" data-testid="dm-composer-send-button">Send</button>' if mode == "button" else ""
            html = f"""<!doctype html>
<html>
<head><meta charset="utf-8"><title>Shadow Chat Test</title></head>
<body>
  <a id="self-profile" href="https://127.0.0.1/in/ada-lovelace/">Ada Lovelace</a>
  <div data-testid="shadowChatHost" style="width:400px;height:300px;"></div>
  <div id="shadow-result" data-payload="{{}}"></div>
  <script>
    const host = document.querySelector('[data-testid="shadowChatHost"]');
    const sr = host.attachShadow({{ mode: 'open' }});
    sr.innerHTML = `
      <div data-testid="dm-message-list"><img src="blob:history-media" width="24" height="24" /></div>
      <div data-testid="dm-composer-container">
        <div id="preview-slot"></div>
        <input type="file" multiple data-testid="dm-composer-file-input" />
        <textarea data-testid="dm-composer-textarea"></textarea>
        {btn_html}
      </div>
    `;
    const ta = sr.querySelector('[data-testid="dm-composer-textarea"]');
    const fi = sr.querySelector('[data-testid="dm-composer-file-input"]');
    const list = sr.querySelector('[data-testid="dm-message-list"]');
    const previewSlot = sr.querySelector('#preview-slot');
    const sendBtn = sr.querySelector('[data-testid="dm-composer-send-button"]');
    const state = {{ files: [], via: '', inputEvents: 0, sentCount: 0 }};

    ta.addEventListener('input', () => {{ state.inputEvents += 1; }});
    fi.addEventListener('change', () => {{
      const files = Array.from(fi.files || []);
      state.files = files.map((f) => ({{ name: f.name, type: f.type, size: f.size }}));
      previewSlot.innerHTML = '';
      for (const f of files) {{
        const img = document.createElement('img');
        img.src = URL.createObjectURL(f);
        img.width = 24;
        img.height = 24;
        previewSlot.appendChild(img);
      }}
    }});

    const doSend = (via) => {{
      const txt = (ta.value || '').trim();
      if (!txt) return;
      state.via = via;
      state.sentCount += 1;
      const bubble = document.createElement('div');
      bubble.setAttribute('data-testid', 'message-text-shadow-1');
      bubble.textContent = txt;
      list.appendChild(bubble);
      ta.value = '';
      if (sendBtn) sendBtn.disabled = true;
      document.getElementById('shadow-result').setAttribute('data-payload', JSON.stringify({{
        sent: true,
        via: state.via,
        sentCount: state.sentCount,
        inputEvents: state.inputEvents,
        text: txt,
        files: state.files
      }}));
    }};

    ta.addEventListener('keydown', (e) => {{
      if (e.key === 'Enter') {{
        e.preventDefault();
        doSend('enter');
      }}
    }});
    if (sendBtn) {{
      sendBtn.addEventListener('click', () => doSend('button'));
    }}
  </script>
</body>
</html>"""
            headers = {"Set-Cookie": "viewer_sid=sub_alpha_1; Path=/; HttpOnly"}
            self._send(200, "text/html; charset=utf-8", html.encode("utf-8"), headers)
            return

        if parsed.path == "/graphql-multi":
            html = """<!doctype html>
<html>
<head><meta charset="utf-8"><title>GraphQL Tap and Multi-Click Test</title></head>
<body>
  <a id="self-profile" href="https://127.0.0.1/in/invite-manager/">Ada Lovelace</a>
  <div id="invite-modal">
    <ul>
      <li><input type="checkbox" id="invitee-item-alpha_1-checkbox" /> Alpha</li>
      <li><input type="checkbox" id="invitee-item-beta_2-checkbox" /> Beta</li>
      <li><input type="checkbox" id="invitee-item-gamma_3-checkbox" disabled /> Gamma</li>
    </ul>
    <button id="invite-submit" type="button">Invite</button>
  </div>
  <div id="invite-result" data-payload="{}"></div>
  <script>
    fetch('/api/graphql-inbox', { credentials: 'include' }).then((r) => r.text()).catch(() => {});
    document.getElementById('invite-submit').addEventListener('click', () => {
      const checked = Array.from(document.querySelectorAll('#invite-modal input[type="checkbox"]:checked')).map((el) => el.id);
      document.getElementById('invite-result').setAttribute('data-payload', JSON.stringify({
        submitted: true,
        checked
      }));
    });
  </script>
</body>
</html>"""
            headers = {"Set-Cookie": "viewer_sid=sub_inviter; Path=/; HttpOnly"}
            self._send(200, "text/html; charset=utf-8", html.encode("utf-8"), headers)
            return

        if parsed.path == "/api/graphql-inbox":
            body = json.dumps({
                "data": {
                    "messengerConversationsBySyncToken": {
                        "elements": [{"id": "gql-thread-1", "title": "GraphQL MIME Thread"}]
                    }
                }
            }).encode("utf-8")
            self._send(200, "application/graphql; charset=UTF-8", body)
            return

        if parsed.path == "/thread-repeat":
            html = """<!doctype html>
<html>
<head><meta charset="utf-8"><title>Repeat Group Thread Composer</title></head>
<body>
  <a id="self-profile" href="https://127.0.0.1/in/ada-lovelace/">Ada Lovelace</a>
  <div id="thread-composer">
    <div id="slots">
      <textarea data-testid="slot-0" placeholder="Post 1"></textarea>
    </div>
    <button type="button" data-testid="add-slot-btn">Add post</button>
    <button type="button" data-testid="publish-thread-btn">Post all</button>
  </div>
  <div id="thread-published" data-payload="{}"></div>
  <script>
    let slotCount = 1;
    document.querySelector('[data-testid="add-slot-btn"]').addEventListener('click', () => {
      window.requestAnimationFrame(() => {
        const ta = document.createElement('textarea');
        ta.setAttribute('data-testid', 'slot-' + slotCount);
        ta.placeholder = 'Post ' + (slotCount + 1);
        document.getElementById('slots').appendChild(ta);
        slotCount += 1;
      });
    });
    document.querySelector('[data-testid="publish-thread-btn"]').addEventListener('click', () => {
      const values = Array.from(document.querySelectorAll('#slots textarea')).map((el) => el.value);
      document.getElementById('thread-published').setAttribute('data-payload', JSON.stringify({ posted: values }));
    });
  </script>
</body>
</html>"""
            headers = {"Set-Cookie": "viewer_sid=sub_alpha_1; Path=/; HttpOnly"}
            self._send(200, "text/html; charset=utf-8", html.encode("utf-8"), headers)
            return

        if parsed.path == "/profile/ada.bsky.social/post/3ktest001":
            html = """<!doctype html>
<html>
<head><meta charset="utf-8"><title>Bluesky Primitives Mock</title></head>
<body>
  <a aria-label="Profile" href="/profile/ada.bsky.social">Profile</a>
  <div data-testid="postThreadScreen">
    <div data-testid="postThreadItem-by-ada.bsky.social" role="link" tabindex="0">
      <button type="button" data-testid="likeBtn" id="parent-decoy-like">Parent decoy</button>
    </div>
    <div data-testid="postThreadItem-by-ada.bsky.social">
      <button type="button" data-testid="likeBtn" id="anchor-like">Anchor post</button>
    </div>
    <div data-testid="postThreadItem-by-ada.bsky.social" role="link" tabindex="0">
      <button type="button" data-testid="likeBtn" id="reply-decoy-like">Reply decoy</button>
    </div>
  </div>
  <div data-testid="composePostView">
    <div id="pm-slots">
      <div class="ProseMirror" contenteditable="true"></div>
    </div>
    <button type="button" aria-label="Add another post to thread" id="add-pm-btn">Add</button>
    <button type="button" data-testid="composerPublishBtn" id="pub-pm-btn">Publish</button>
  </div>
  <div id="bsky-mock-result" data-payload="{}"></div>
  <script>
    const state = { anchorClicked: false, decoyClicked: false, posted: [] };
    document.getElementById('parent-decoy-like').addEventListener('click', () => { state.decoyClicked = true; });
    document.getElementById('reply-decoy-like').addEventListener('click', () => { state.decoyClicked = true; });
    document.getElementById('anchor-like').addEventListener('click', () => { state.anchorClicked = true; });
    document.getElementById('add-pm-btn').addEventListener('click', () => {
      const ed = document.createElement('div');
      ed.className = 'ProseMirror';
      ed.setAttribute('contenteditable', 'true');
      document.getElementById('pm-slots').appendChild(ed);
    });
    document.getElementById('pub-pm-btn').addEventListener('click', () => {
      state.posted = Array.from(document.querySelectorAll('#pm-slots .ProseMirror')).map((el) => (el.innerText || el.textContent || '').trim());
      document.getElementById('bsky-mock-result').setAttribute('data-payload', JSON.stringify(state));
    });
  </script>
</body>
</html>"""
            headers = {"Set-Cookie": "viewer_sid=sub_alpha_1; Path=/; HttpOnly"}
            self._send(200, "text/html; charset=utf-8", html.encode("utf-8"), headers)
            return

        self._send(404, "application/json; charset=utf-8", b'{"error":"not_found"}')

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length > 0 else b"{}"
        if self.path in ("/api/publish", "/api/publish-and-stall"):
            payload = json.loads(raw.decode("utf-8"))
            published_posts.append(payload.get("text", ""))
            if self.path == "/api/publish-and-stall":
                # Accept the write but never finish the JSON reply. Wait for WebKit to cancel it.
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(b'{"ok":')
                self.connection.settimeout(22)
                try:
                    if self.connection.recv(1) == b"":
                        stalled_write_closed.set()
                except ConnectionResetError:
                    stalled_write_closed.set()
                except socket.timeout:
                    pass
                return
            out = json.dumps({"ok": True, "id": f"post-{len(published_posts)}"}).encode("utf-8")
            self._send(200, "application/json; charset=utf-8", out)
            return

        self._send(404, "application/json; charset=utf-8", b'{"error":"not_found"}')


class SiblingApiHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _cors_headers(self):
        return {
            "Access-Control-Allow-Origin": site_origin,
            "Access-Control-Allow-Credentials": "true",
            "Vary": "Origin",
        }

    def do_GET(self):
        parsed = urllib.parse.urlsplit(self.path)
        if parsed.path in ("/wrong-page", "/wrong-click"):
            provider_calls.append(parsed.path)
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.end_headers()
            self.wfile.write(b"""<button id="second" onclick="fetch('/wrong-click')">Second</button>""")
            return
        if parsed.path in ("/v2/items.json", "/v2/warm.json"):
            payload = json.dumps(
                {
                    "items": [
                        {"id": "sib-1", "title": f"Sibling {parsed.path}"},
                        {"id": "sib-2", "title": "Second sibling item"},
                    ]
                }
            ).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(payload)))
            for k, v in self._cors_headers().items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(payload)
            return
        self.send_response(404)
        self.end_headers()


class SsoHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def do_GET(self):
        parsed = urllib.parse.urlsplit(self.path)
        if parsed.path == "/signin":
            payload = b"<!doctype html><html><head><title>SSO Sign In</title></head><body><h1>Sign in</h1></body></html>"
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return
        if parsed.path == "/unlisted.json":
            payload = b'{"items":[{"id":"unlisted-1","title":"Should be dropped"}]}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Access-Control-Allow-Origin", site_origin)
            self.end_headers()
            self.wfile.write(payload)
            return
        self.send_response(404)
        self.end_headers()


server = http.server.ThreadingHTTPServer(("127.0.0.1", site_port), LoopbackSiteHandler)
server_thread = threading.Thread(target=server.serve_forever, daemon=True)
server_thread.start()

api_server = http.server.ThreadingHTTPServer(("127.0.0.1", api_port), SiblingApiHandler)
api_thread = threading.Thread(target=api_server.serve_forever, daemon=True)
api_thread.start()

sso_server = http.server.ThreadingHTTPServer(("127.0.0.1", sso_port), SsoHandler)
sso_thread = threading.Thread(target=sso_server.serve_forever, daemon=True)
sso_thread.start()


def make_key(seed: str) -> str:
    return hashlib.sha256(seed.encode("utf-8")).hexdigest()


with tempfile.TemporaryDirectory(prefix="vapor-browser-site-caps-") as home:
    environment = dict(os.environ, HOME=home, XDG_STATE_HOME=f"{home}/state")
    environment.pop("VAPOR_BROWSER_URL", None)

    # 1. Offline grading of all starter packages requires no running daemon.
    offline_grade = subprocess.run(
        [str(binary), "op", "test"],
        env=environment,
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert offline_grade.returncode == 0, f"offline op test failed: {offline_grade.stderr}\n{offline_grade.stdout}"
    reports = json.loads(offline_grade.stdout)
    assert isinstance(reports, list) and len(reports) >= 6, reports
    assert all(r["passed"] for r in reports), reports

    daemon = subprocess.Popen(
        [str(binary), "serve", "--listen", f"127.0.0.1:{daemon_port}"],
        env=environment,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    # Each background check owns a separate browser profile. Join all
    # checks before shutting down WebKit or the loopback servers.
    workers = ThreadPoolExecutor(max_workers=2)
    stopping = threading.Event()
    try:
        deadline = time.monotonic() + 20
        while True:
            assert daemon.poll() is None, f"daemon exited early: {daemon.stdout.read()}"
            try:
                with urllib.request.urlopen(f"{daemon_base}/health", timeout=3) as resp:
                    if resp.status == 200:
                        break
            except OSError:
                assert time.monotonic() < deadline, "daemon never answered /health"
                time.sleep(0.2)

        def cli(*args: str, expect_ok: bool = True):
            proc = subprocess.run(
                [str(binary), *args, "--url", daemon_base],
                env=environment,
                capture_output=True,
                text=True,
                timeout=30,
            )
            if expect_ok:
                assert proc.returncode == 0, f"command {args} failed ({proc.returncode}): {proc.stderr}\n{proc.stdout}"
            return proc

        # 2. Verify built-in capabilities listing.
        listed = json.loads(cli("op", "list").stdout)
        listed_ids = {item["id"] for item in listed}
        for expected_id in [
            "x.timeline.read@1",
            "x.thread.read@1",
            "x.bookmarks.read@1",
            "x.search.read@1",
            "x.profile.read@1",
            "x.notifications.read@1",
            "x.post.create@1",
            "x.reply.create@1",
            "x.post.quote@1",
            "x.post.engage@1",
            "x.post.delete@1",
            "x.dm.inbox.read@1",
            "x.dm.thread.read@1",
            "x.dm.send@1",
            "x.profile.relations.read@1",
            "x.user.follow@1",
            "x.user.moderate@1",
            "x.thread.create@1",
            "x.analytics.read@1",
            "x.lists.read@1",
            "x.list.timeline.read@1",
            "x.dm.request.respond@1",
            "linkedin.feed.read@1",
            "linkedin.post.read@1",
            "linkedin.profile.read@1",
            "linkedin.search.read@1",
            "linkedin.notifications.read@1",
            "linkedin.post.create@1",
            "linkedin.comment.create@1",
            "linkedin.post.repost@1",
            "linkedin.post.engage@1",
            "linkedin.post.delete@1",
            "linkedin.dm.inbox.read@1",
            "linkedin.dm.thread.read@1",
            "linkedin.dm.send@1",
            "linkedin.company.list@1",
            "linkedin.company.followers.read@1",
            "linkedin.company.invitable.read@1",
            "linkedin.company.invite_followers@1",
            "linkedin.company.post.create@1",
            "linkedin.network.connections.read@1",
            "linkedin.network.invitations.read@1",
            "linkedin.network.connect@1",
            "linkedin.network.invitation.respond@1",
            "linkedin.analytics.read@1",
            "linkedin.company.posts.read@1",
            "linkedin.saved.read@1",
            "bluesky.feed.read@1",
            "bluesky.post.read@1",
            "bluesky.profile.read@1",
            "bluesky.search.read@1",
            "bluesky.notifications.read@1",
            "bluesky.post.create@1",
            "bluesky.thread.create@1",
            "bluesky.post.engage@1",
            "bluesky.user.follow@1",
            "bluesky.post.delete@1",
            "reddit.feed.read@1",
            "reddit.post.read@1",
            "reddit.profile.read@1",
            "reddit.search.read@1",
            "reddit.notifications.read@1",
            "reddit.saved.read@1",
            "reddit.post.create@1",
            "reddit.comment.create@1",
            "reddit.post.engage@1",
            "reddit.user.follow@1",
            "substack.feed.read@1",
            "substack.saved.read@1",
            "substack.post.read@1",
            "substack.profile.read@1",
            "substack.search.read@1",
            "substack.notifications.read@1",
            "substack.notifications.unread@1",
            "substack.subscriptions.read@1",
            "substack.note.create@1",
            "substack.note.engage@1",
            "instagram.feed.read@1",
            "instagram.post.read@1",
            "instagram.profile.read@1",
            "threads.feed.read@1",
            "threads.post.read@1",
            "threads.profile.read@1",
            "instagram.post.engage@1",
            "instagram.comment.create@1",
            "instagram.user.follow@1",
            "instagram.notifications.read@1",
            "instagram.saved.read@1",
            "instagram.search.read@1",
            "threads.post.create@1",
            "threads.comment.create@1",
            "threads.post.engage@1",
            "threads.user.follow@1",
            "threads.search.read@1",
            "threads.notifications.read@1",
            "ahrefs.keywords.overview@1",
            "gsc.performance.queries@1",
            "tiktok.feed.read@1",
            "tiktok.post.read@1",
            "tiktok.profile.read@1",
            "tiktok.search.read@1",
            "tiktok.notifications.read@1",
        ]:
            assert expected_id in listed_ids, listed_ids

        # Export the daemon's active projector, repair one changed field, and roll back.
        # This never navigates to a provider or permits a module to change its network scope.
        repair_id = "threads.profile.read@1"
        edit = Path(home) / "thread-profile"
        exported = json.loads(cli("op", "export", repair_id, "--out", str(edit)).stdout)
        base = exported["revisionDigest"]
        assert base == next(item["revisionDigest"] for item in listed if item["id"] == repair_id)
        assert edit.stat().st_mode & 0o777 == 0o700
        assert all(path.stat().st_mode & 0o777 == 0o600 for path in edit.iterdir())
        assert cli("op", "export", repair_id, "--out", str(edit), expect_ok=False).returncode != 0
        rejected = cli("op", "install", "--dir", str(edit), expect_ok=False)
        assert rejected.returncode != 0 and "choose a personal ID" in rejected.stderr, rejected.stderr
        cases_file = edit / "fixtures.json"
        cases = json.loads(cases_file.read_text())
        extra = copy.deepcopy(next(case for case in cases if case["name"] == "profile"))
        extra["name"] = "biography field"
        extra["rawPayload"]["bio"] = extra["rawPayload"].pop("description")
        cases_file.write_text(json.dumps(cases + [extra]))
        assert cli("op", "test", "--dir", str(edit), expect_ok=False).returncode == 1
        assert cli("op", "repair", str(edit), "--base", base, expect_ok=False).returncode != 0
        projector = edit / "project.js"
        projector.write_text(projector.read_text().replace("clean(page.description)", "clean(page.description ?? page.bio)"))
        assert json.loads(cli("op", "test", "--dir", str(edit)).stdout)["passed"]
        assert cli("op", "repair", str(edit), "--base", base, "--dry-run", expect_ok=False).returncode != 0
        active = json.loads(cli("op", "repair", str(edit), "--base", base).stdout)
        assert active["revisionDigest"] != base and active["id"] == repair_id
        assert json.loads(cli("op", "inspect", repair_id).stdout)["revisionDigest"] == active["revisionDigest"]
        assert cli("op", "restore", repair_id, "--base", base, expect_ok=False).returncode != 0
        bundled = json.loads(cli("op", "export", repair_id, "--bundled", "--out", str(Path(home) / "original")).stdout)
        assert bundled["revisionDigest"] == base
        restored = json.loads(cli("op", "restore", repair_id, "--base", active["revisionDigest"]).stdout)
        assert restored["revisionDigest"] == base
        assert json.loads(cli("op", "health", "--profile", "ops").stdout) == []
        assert cli("op", "health", expect_ok=False).returncode == 2
        print("PASS: offline failure, local repair, stale-base refusal, and restore", flush=True)

        # Round-trip both exact file limits through the CLI, RPC, verified store, and compiler.
        # Indentation must never make an exported operation too large to reopen.
        large = Path(home) / "original"
        manifest = json.loads((large / "manifest.json").read_text())
        manifest.update(id="local.large.read@1", allowedOrigins=[site_origin], rung2DomExtractorJS="return {}; // ")
        large_cases = [copy.deepcopy(next(c for c in cases if c["name"] == "profile")) for _ in range(2)]
        large_cases[1]["name"] = "second"
        for case in large_cases:
            case["rawPayload"]["padding"] = ""

        def compact(value):
            return json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()

        manifest_size, cases_size = 2 * 1024 * 1024, 4 * 1024 * 1024
        manifest["rung2DomExtractorJS"] += "x" * (manifest_size - len(compact(manifest)))
        padding = cases_size - len(compact(large_cases))
        for case, length in zip(large_cases, (padding // 2, padding - padding // 2)):
            case["rawPayload"]["padding"] = "x" * length
        (large / "manifest.json").write_bytes(compact(manifest))
        (large / "fixtures.json").write_bytes(compact(large_cases))
        installed = json.loads(cli("op", "install", "--dir", str(large)).stdout)
        roundtrip = Path(home) / "large-export"
        copied = json.loads(cli("op", "export", manifest["id"], "--out", str(roundtrip)).stdout)
        assert installed["revisionDigest"] == copied["revisionDigest"]
        for filename, value, size in (("manifest.json", manifest, manifest_size),
                                      ("fixtures.json", large_cases, cases_size)):
            raw = (roundtrip / filename).read_bytes()
            assert len(raw) == size and json.loads(raw) == value, (filename, len(raw))
        assert json.loads(cli("op", "test", "--dir", str(roundtrip)).stdout)["passed"]
        print("PASS: package round trip at both file limits", flush=True)

        # Refusals can arrive while loading, tapping, scrolling, or reading a page.
        # Each case has its own synthetic viewer. Do not wait out a live cooldown in this suite.
        def check_stop(kind):
            package = Path(home) / f"limit-{kind}"
            package.mkdir()
            cap_id = f"local.{kind}.read@1"
            manifest = {
                "schemaVersion": 1, "id": cap_id, "summary": "Stop on provider refusal.",
                "allowedOrigins": [site_origin], "entryPathTemplate": "/pace",
                "safety": "read", "parameters": [], "rung2DomExtractorJS": "return {ok:true};",
            }
            if kind == "page":
                manifest["entryPathTemplate"] = "/overloaded"
            if kind == "tap":
                manifest["entryPathTemplate"] = "/pace?tap=1"
                manifest["rung1"] = {"tapUrlSubstrings": ["/limited"], "tapWaitMs": 1000}
            if kind == "api":
                manifest["entryPathTemplate"] = "/pace?api=1"
                manifest["rung1"] = {"tapUrlSubstrings": ["/api-pause"], "tapWaitMs": 1000, "tapScrollPages": 1}
            if kind.startswith("load"):
                # No optional wait for a matching sample. The first request
                # still needs to finish before the first scroll or fallback.
                manifest["entryPathTemplate"] = f"/pace?api={kind}"
                path = "/delayed" if kind in ("loadok", "loadrace", "loadstall") else "/api-pause"
                if kind in ("loadfast", "loadswap", "loadbusy"):
                    path = "/ready"
                manifest["rung1"] = {"tapUrlSubstrings": [path], "tapWaitMs": 0, "tapScrollPages": 1}
                if kind == "loadbusy":
                    # The rendered-page path must also report the pending request.
                    del manifest["rung1"]
                    manifest["rung2Steps"] = [{"kind": "scroll", "count": 1}]
                manifest["rung2DomExtractorJS"] = "await fetch('/unexpected'); return {ok:true};"
            if kind == "warm":
                manifest["rung1"] = {"warmFetchEnabled": True}
            if kind in ("inline", "inlineapi"):
                # Even an extractor which catches the first rejection cannot submit the second request.
                manifest["rung2DomExtractorJS"] = """
                    try { await Promise.all([fetch('/limited'), fetch('/unexpected')]); } catch (_) {}
                    return {ok:true};
                """
                if kind == "inlineapi":
                    manifest["rung2DomExtractorJS"] = manifest["rung2DomExtractorJS"].replace("/limited", "/api-pause")
            if kind in ("followers", "invitable", "paced"):
                # Exercise the actual bundled pagination loops against a fast, synthetic list.
                source = Path(home) / f"collector-{kind}"
                view = "followers" if kind == "paced" else kind
                cli("op", "export", f"linkedin.company.{view}.read@1", "--bundled", "--out", str(source))
                collector = json.loads((source / "manifest.json").read_text())["rung2DomExtractorJS"]
                manifest["entryPathTemplate"] = "/company/77/admin/analytics/followers/" + (
                    "" if kind == "paced" else "?stop=1"
                )
                manifest["rung2DomExtractorJS"] = "const collect = async params => {\n" + collector + """
                    };
                    await collect({companyId:"77", loadMoreClicks:3});
                    if (document.querySelector('button').dataset.tooFast || document.querySelectorAll('input').length !== 4)
                      throw new Error('The list did not load three paced pages.');
                    return {ok:true};
                """
            if kind == "redirect":
                manifest["entryPathTemplate"] = "/redirect-action"
            if kind.startswith("slow"):
                manifest["entryPathTemplate"] = "/pace?slow=" + kind.removeprefix("slow")
            if kind in ("buttons", "redirect") or kind.startswith("slow"):
                manifest["rung2Steps"] = [
                    {"kind": "click", "locator": {"cssSelector": selector}, "settleMs": 0}
                    for selector in ["#first", "#second"]
                ]
            module = """
            export function transform(input) {
              if (input.mode === 'build_fetch') return {path: '/limited', method: 'GET'};
              return {ok: true, inspectedCount: 1, output: {ok: true}};
            }
            """
            fixtures = [{"name": "sample", "mode": "project_dom", "rawPayload": {"ok": True},
                         "expectedOutput": {"ok": True}, "expectedInspectedCount": 1}]
            (package / "manifest.json").write_text(json.dumps(manifest))
            (package / "project.js").write_text(module)
            (package / "fixtures.json").write_text(json.dumps(fixtures))
            cli("op", "install", "--dir", str(package))
            profile = f"stopped-{kind}"
            provider_calls.clear()
            cmd = ["op", "run", cap_id, "--profile", profile, "--key", make_key(kind)]
            if kind == "tap":
                held = json.loads(cli("open", site_origin + "/pace?tap=1", "--profile", profile).stdout)["tabId"]
                cli("wait", held, "--selector", "#loaded")
                cmd += ["--tab", held]
            refusal = json.loads(cli(*cmd).stdout)
            if kind in ("loadok", "loadrace", "loadfast"):
                assert refusal["state"] == "ok" and refusal["rungUsed"] == "network_tap", refusal
                first = ["/ready"] if kind == "loadfast" else ["/delayed", "response"]
                assert provider_calls[:len(first)] == first, provider_calls
                assert set(provider_calls[len(first):]) == {"/scroll-step", "/unexpected"}, provider_calls
                assert provider_calls.count("/scroll-step") == 1, provider_calls
                calls = provider_calls.copy()
                assert json.loads(cli(*cmd, "--recover").stdout) == refusal
                assert provider_calls == calls, provider_calls
                print(f"PASS: {kind} scrolled after the pending page request succeeded", flush=True)
                return
            if kind in ("loadstall", "loadswap", "loadbusy"):
                assert refusal["state"] == "failed" and refusal["reason"] == "pending_site_request", refusal
                if kind == "loadbusy":
                    assert len(provider_calls) > 1 and set(provider_calls) == {"/ready"}, provider_calls
                else:
                    expected = ["/ready", "/swapped"] if kind == "loadswap" else ["/delayed"]
                    assert provider_calls == expected, provider_calls
                assert json.loads(cli(*cmd, "--recover").stdout) == refusal
                print(f"PASS: {kind} stopped before scrolling or fallback", flush=True)
                return
            if kind == "slowok":
                assert refusal["state"] == "ok", refusal
                assert provider_calls == ["/delayed", "response", "/unexpected"], provider_calls
                print("PASS: continued after a delayed successful response", flush=True)
                return
            if kind == "slowstall":
                assert refusal["state"] == "failed" and provider_calls == ["/delayed"], (refusal, provider_calls)
                print("PASS: stopped before the second click on a stalled request", flush=True)
                return
            if kind == "paced":
                assert refusal["state"] == "ok" and not provider_calls, (refusal, provider_calls)
                print("PASS: paginated list clicks stay spaced apart", flush=True)
                return
            if kind == "redirect":
                assert refusal["state"] == "failed", refusal
                assert provider_calls == ["/wrong-page"], provider_calls
                print("PASS: redirect during pacing blocked the second action", flush=True)
                return
            if kind in ("followers", "invitable"):
                assert provider_calls == ["/limited"], (kind, provider_calls)
            expected = "service_error" if kind == "page" else "rate_limited"
            assert refusal["state"] == "failed" and refusal["reason"] == expected, (kind, refusal)
            api_pause = kind in ("api", "inlineapi", "loadfetch", "loadxhr", "loadlate", "loadrefusal", "loadburst")
            delay = 105_000 if api_pause else 90_000
            assert refusal.get("retryAfterMs") == delay, refusal
            assert refusal.get("output") is None
            assert json.loads(cli(*cmd, "--recover").stdout) == refusal
            health = json.loads(cli("op", "health", "--profile", profile).stdout)
            assert len(health) == 1 and health[0]["observations"] == 1 and health[0]["successRate"] == 0
            assert health[0]["lastOutcome"] == expected and delay - 30_000 < health[0]["retryAfterMs"] <= delay
            assert cli("op", "run", cap_id, "--profile", profile, expect_ok=False).returncode != 0
            if kind == "tap":
                # A passive capture inspects the same ring as the next read without making a request.
                # The earlier success must not become usable again after consuming the refusal.
                out = Path(home) / "paused-capture"
                stale = cli("op", "capture", held, "--as", cap_id, "--out", str(out),
                            "--scroll-pages", "0", "--wait-ms", "0", expect_ok=False)
                assert "No JSON API responses" in stale.stderr and not out.exists(), stale
                result = cli("op", "capture", held, "--as", cap_id, "--out", str(out),
                             "--scroll-pages", "1", "--wait-ms", "0", expect_ok=False)
                assert "paused" in result.stderr and not out.exists(), result
                cli("close", held)
            expected_path = "/api-pause" if api_pause else "/overloaded" if kind == "page" else "/limited"
            expected_calls = [expected_path] + (["/ready"] * 32 if kind == "loadburst" else [])
            assert provider_calls == expected_calls, (kind, provider_calls)
            print(f"PASS: {kind} refusal and cooldown", flush=True)

        # Keep the refusal cases and MCP checks in order because they share
        # provider_calls. Their profiles are separate from the feed and writer.
        def check_refusals_and_viewers():
            for kind in ["page", "tap", "api", "loadfetch", "loadxhr", "loadlate", "loadok", "loadrace",
                         "loadrefusal", "loadfast", "loadburst", "loadswap", "loadbusy", "loadstall", "warm",
                         "inline", "inlineapi", "buttons", "slowfetch", "slowxhr",
                         "slowok", "slowstall", "redirect", "paced", "followers", "invitable"]:
                if stopping.is_set():
                    return
                check_stop(kind)

            # Verify both viewer identifiers on a synthetic dashboard.
            source = Path(home) / "saved-source"
            cli("op", "export", "reddit.saved.read@1", "--bundled", "--out", str(source))
            probe = json.loads((source / "manifest.json").read_text())["subjectProbe"]
            package = Path(home) / "viewer-probe"
            package.mkdir()
            (package / "manifest.json").write_text(json.dumps({
                "schemaVersion": 1, "id": "local.viewer.read@1", "summary": "Verify a signed-in viewer.",
                "allowedOrigins": [site_origin], "entryPathTemplate": "/viewer",
                "safety": "read", "subjectProbe": probe, "parameters": [], "rung2DomExtractorJS": "return {};",
            }))
            (package / "project.js").write_text(
                "export function transform(input) {return {ok:true,inspectedCount:1,output:{ok:true}};}"
            )
            (package / "fixtures.json").write_text(json.dumps([{
                "name": "one", "mode": "project_dom", "rawPayload": {}, "expectedOutput": {"ok": True},
                "expectedInspectedCount": 1,
            }]))
            cli("op", "install", "--dir", str(package))
            for case in ("single", "multiple", "malformed"):
                profile = f"viewer-{case}"
                held = json.loads(cli("open", site_origin + "/viewer?case=" + case, "--profile", profile).stdout)["tabId"]
                result = json.loads(cli("op", "run", "local.viewer.read@1", "--profile", profile,
                                        "--tab", held, "--subject", "@t2_ada", "--key", make_key(profile)).stdout)
                if case == "single":
                    assert result["state"] == "ok" and result["subject"] == "@t2_ada", result
                    assert result["handle"] == "@ada_builder", result
                else:
                    assert result["state"] == "failed" and result["reason"] == "subject_mismatch", result
                    assert not result.get("subject"), result
                cli("close", held)
            print("PASS: observed viewer ID and dashboard handle", flush=True)

            # Health is read-only on both MCP transports. Listing or checking it must not open a tab.
            def mcp(message):
                req = urllib.request.Request(daemon_base + "/mcp", data=json.dumps(message).encode(),
                                             headers={"Content-Type": "application/json"})
                with urllib.request.urlopen(req, timeout=10) as response:
                    http_result = json.load(response)["result"]
                bridge = subprocess.run(
                    [str(binary), "mcp", "--url", daemon_base], input=json.dumps(message) + "\n",
                    env=environment, capture_output=True, text=True, timeout=20, check=True,
                )
                return http_result, json.loads(bridge.stdout.strip().splitlines()[-1])["result"]

            catalogs = mcp({"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
            assert catalogs[0] == catalogs[1]
            names = {tool["name"] for tool in catalogs[0]["tools"]}
            assert len(names) == 36 and {
                "browser_op_health", "browser_presence", "browser_windows", "browser_await_handoff",
                "browser_profiles", "browser_sessions", "browser_profile_icon",
            } <= names, names
            assert names.isdisjoint({"browser_op_repair", "browser_op_install", "browser_op_restore"})
            before = list(provider_calls)
            for report in mcp({"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {
                    "name": "browser_op_health", "arguments": {"profile": "stopped-tap"}}}):
                assert not report.get("isError"), report
                rows = json.loads(report["content"][0]["text"])
                assert len(rows) == 1 and rows[0]["observations"] == 1
                assert rows[0]["lastOutcome"] == "rate_limited" and rows[0]["successRate"] == 0
            assert before == provider_calls
            print("PASS: MCP catalogs and health over HTTP and stdio", flush=True)

        profile_checks = workers.submit(check_refusals_and_viewers)

        # 3. Verify offscreen WKWebView scroll pumps requestAnimationFrame for virtualized rows.
        opened = json.loads(cli("open", f"{site_origin}/feed", "--profile", "ops").stdout)
        tab_id = opened["tabId"]
        scrolled = json.loads(
            cli(
                "scroll",
                tab_id,
                "--count",
                "4",
                "--pages",
                "1.2",
                "--settle-ms",
                "120",
                "--count-selector",
                ".feed-row",
            ).stdout
        )
        assert scrolled["scrollY"] > 0, scrolled
        assert scrolled["mountedCount"] > 10, f"offscreen rAF virtualized rows did not mount: {scrolled}"

        # 4. Install user-defined read and write capability packages from local package directories.
        read_pkg_dir = Path(home) / "pkg-read"
        read_pkg_dir.mkdir(parents=True, exist_ok=True)
        (read_pkg_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.feed.read@1",
                    "summary": "Read feed items via passive JSON tap with DOM fallback.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/feed",
                    "safety": "read",
                    "subjectProbe": {
                        "cookieName": "viewer_sid",
                        "handleSelector": "#viewer-handle",
                    },
                    "parameters": [],
                    "rung1": {
                        "tapUrlSubstrings": ["/api/feed.json"],
                        "warmFetchEnabled": False,
                        "tapScrollPages": 0,
                    },
                    "rung2Steps": [
                        {
                            "kind": "wait_for",
                            "locator": {"cssSelector": ".feed-row"},
                            "timeoutMs": 4000,
                        }
                    ],
                    "rung2DomExtractorJS": """
                        const rows = Array.from(document.querySelectorAll('.feed-row')).slice(0, 5);
                        return {
                          inspectedCount: rows.length,
                          items: rows.map((el) => ({
                            id: el.getAttribute('data-id') || '',
                            title: (el.textContent || '').trim()
                          }))
                        };
                    """,
                }
            ),
            encoding="utf-8",
        )
        (read_pkg_dir / "project.js").write_text(
            """
            export function transform(envelope) {
              if (envelope.mode === 'project_network') {
                const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
                for (let i = exchanges.length - 1; i >= 0; i -= 1) {
                  const entries = exchanges[i] && exchanges[i].body && exchanges[i].body.feed && exchanges[i].body.feed.entries;
                  if (Array.isArray(entries)) {
                    return {
                      ok: true,
                      inspectedCount: entries.length,
                      output: { items: entries.map((e) => ({ id: String(e.id), title: String(e.title) })) }
                    };
                  }
                }
                return { ok: false, reason: 'missing_feed_entries' };
              }
              if (envelope.mode === 'project_dom') {
                const items = envelope.payload && Array.isArray(envelope.payload.items) ? envelope.payload.items : null;
                if (!items) return { ok: false, reason: 'missing_dom_items' };
                return {
                  ok: true,
                  inspectedCount: items.length,
                  output: { items }
                };
              }
              return { ok: false, reason: 'unsupported_mode' };
            }
            """,
            encoding="utf-8",
        )
        (read_pkg_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "network_ok",
                        "mode": "project_network",
                        "params": {},
                        "rawPayload": [
                            {
                                "url": f"{site_origin}/api/feed.json",
                                "method": "GET",
                                "status": 200,
                                "body": {"feed": {"entries": [{"id": "net-1", "title": "First network item"}]}},
                            }
                        ],
                        "expectedInspectedCount": 1,
                        "expectedOutput": {"items": [{"id": "net-1", "title": "First network item"}]},
                    },
                    {
                        "name": "dom_ok",
                        "mode": "project_dom",
                        "params": {},
                        "rawPayload": {"inspectedCount": 1, "items": [{"id": "dom-1", "title": "DOM item 1"}]},
                        "expectedInspectedCount": 1,
                        "expectedOutput": {"items": [{"id": "dom-1", "title": "DOM item 1"}]},
                    },
                ]
            ),
            encoding="utf-8",
        )

        installed_read = json.loads(cli("op", "install", "--dir", str(read_pkg_dir)).stdout)
        assert installed_read["id"] == "local.feed.read@1", installed_read

        # 5. Rung 1a passive NetworkTap execution + idempotent receipt replay.
        key_r1 = make_key("r1-feed")
        receipt_r1 = json.loads(
            cli(
                "op",
                "run",
                "local.feed.read@1",
                "--profile",
                "ops",
                "--tab",
                tab_id,
                "--key",
                key_r1,
                "--subject",
                "@builder_a",
            ).stdout
        )
        assert receipt_r1["state"] == "ok", receipt_r1
        assert receipt_r1["rungUsed"] == "network_tap", receipt_r1
        assert receipt_r1["degradedFrom"] == [], receipt_r1
        assert receipt_r1["output"]["items"][0]["id"] == "net-1", receipt_r1

        ambiguous = cli("op", "run", "local.feed.read@1", "--profile", "ops",
                        "--key", make_key("invalid-recovery"), "--recover=true", expect_ok=False)
        assert ambiguous.returncode != 0
        recovered_r1 = json.loads(
            cli(
                "op",
                "run",
                "local.feed.read@1",
                "--profile",
                "ops",
                "--key",
                key_r1,
                "--subject",
                "@builder_a",
                "--recover",
            ).stdout
        )
        assert recovered_r1 == receipt_r1, (recovered_r1, receipt_r1)
        history = json.loads(cli("op", "health", "--profile", "ops").stdout)
        assert len(history) == 1 and history[0]["observations"] == history[0]["successes"] == 1, history
        assert history[0]["successRate"] == 1 and history[0]["revision"] == receipt_r1["revisionDigest"]
        assert not any(term in json.dumps(history) for term in ["builder_a", "sub_alpha", key_r1, "net-1"])

        # 6. ViewerSubjectParity fails closed on subject mismatch.
        mismatch = json.loads(
            cli(
                "op",
                "run",
                "local.feed.read@1",
                "--profile",
                "ops",
                "--tab",
                tab_id,
                "--key",
                make_key("mismatch"),
                "--subject",
                "@different_person",
            ).stdout
        )
        assert mismatch["state"] == "failed" and mismatch["reason"] == "subject_mismatch", mismatch

        # 7. Monotonic ReadOnlyBailout degrades from Rung 1a to Rung 2 DOM slice on schema drift.
        cli("close", tab_id)
        drift_tab = json.loads(cli("open", f"{site_origin}/feed?drift=1", "--profile", "ops").stdout)["tabId"]
        receipt_r2 = json.loads(
            cli(
                "op",
                "run",
                "local.feed.read@1",
                "--profile",
                "ops",
                "--tab",
                drift_tab,
                "--key",
                make_key("r2-fallback"),
            ).stdout
        )
        assert receipt_r2["state"] == "ok", receipt_r2
        assert receipt_r2["rungUsed"] == "ui_macro", receipt_r2
        assert "network_tap" in receipt_r2["degradedFrom"], receipt_r2
        assert receipt_r2["output"]["items"][0]["id"] == "dom-1", receipt_r2
        cli("close", drift_tab)

        # 8. ConfirmedWriteSafety + AtMostOnceSubjectFence on write_confirmed capability.
        write_pkg_dir = Path(home) / "pkg-write"
        write_pkg_dir.mkdir(parents=True, exist_ok=True)
        (write_pkg_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.post.create@1",
                    "summary": "Publish a short note after two-phase confirmation.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/compose",
                    "safety": "write_confirmed",
                    "subjectProbe": {
                        "cookieName": "viewer_sid",
                        "handleSelector": "#viewer-handle",
                    },
                    "parameters": [
                        {"name": "text", "type": "string", "required": True, "summary": "Note body."}
                    ],
                    "rung1": {"warmFetchEnabled": True},
                    "rung2Steps": [
                        {"kind": "wait_for", "locator": {"testId": "postInput"}, "timeoutMs": 4000},
                        {"kind": "fill", "locator": {"testId": "postInput"}, "paramName": "text"},
                        {"kind": "click", "locator": {"testId": "publishBtn"}},
                    ],
                    "writeReadbackDomJS": """
                        await new Promise((r) => setTimeout(r, 120));
                        const el = document.getElementById('publish-status');
                        return {
                          createdId: el ? (el.getAttribute('data-created-id') || '') : '',
                          echoedText: el ? (el.textContent || '').trim() : ''
                        };
                    """,
                }
            ),
            encoding="utf-8",
        )
        (write_pkg_dir / "project.js").write_text(
            """
            export function transform(envelope) {
              if (envelope.mode === 'build_fetch' && envelope.params.text === 'Interrupted response') {
                return { method: 'POST', path: '/api/publish-and-stall', body: envelope.params };
              }
              if (envelope.mode === 'verify_readback') {
                const dom = envelope.payload && envelope.payload.domReadback ? envelope.payload.domReadback : {};
                if (dom.createdId && dom.echoedText === envelope.params.text) {
                  return { status: 'applied', output: { id: dom.createdId, text: dom.echoedText } };
                }
                return { status: 'unknown', reason: 'readback_inconclusive' };
              }
              return { ok: false, reason: 'unsupported_mode' };
            }
            """,
            encoding="utf-8",
        )
        (write_pkg_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "verify_ok",
                        "mode": "verify_readback",
                        "params": {"text": "Ship release"},
                        "rawPayload": {
                            "dispatchResponse": None,
                            "domReadback": {"createdId": "post-1", "echoedText": "Ship release"},
                        },
                        "expectedOutput": {
                            "status": "applied",
                            "output": {"id": "post-1", "text": "Ship release"},
                        },
                    }
                ]
            ),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(write_pkg_dir))

        compose_tab = json.loads(cli("open", f"{site_origin}/compose", "--profile", "writes").stdout)["tabId"]

        # Calling `op run` on a write capability prepares a plan without dispatching any side effect.
        prepared = json.loads(
            cli(
                "op",
                "run",
                "local.post.create@1",
                "--profile",
                "writes",
                "--tab",
                compose_tab,
                "--key",
                make_key("write-1"),
                "--params",
                json.dumps({"text": "Hello from verified write"}),
            ).stdout
        )
        assert prepared["state"] == "confirm_required" and prepared.get("planId"), prepared
        assert published_posts == [], f"unconfirmed write must never dispatch: {published_posts}"
        for invalid in [["--cancel=true", "--no-prompt"], ["--reconcile"], ["--cancel", "--reconcile", "applied"]]:
            refused = cli("op", "confirm", prepared["planId"], *invalid, expect_ok=False)
            assert refused.returncode != 0, (invalid, refused.stdout)
        assert published_posts == []

        confirmed = json.loads(
            cli(
                "op",
                "confirm",
                prepared["planId"],
                "--tab",
                compose_tab,
                "--no-prompt",
            ).stdout
        )
        assert confirmed["state"] == "ok", confirmed
        assert published_posts == ["Hello from verified write"], published_posts

        # Force indeterminate readback and verify AtMostOnceSubjectFence blocks a second write until reconciled.
        force_indeterminate_readback = True
        cli("navigate", compose_tab, f"{site_origin}/compose")
        plan_2 = json.loads(
            cli(
                "op",
                "prepare",
                "local.post.create@1",
                "--profile",
                "writes",
                "--tab",
                compose_tab,
                "--key",
                make_key("write-2"),
                "--params",
                json.dumps({"text": "Indeterminate note"}),
            ).stdout
        )
        assert plan_2["state"] == "confirm_required", plan_2
        plan_3 = json.loads(
            cli(
                "op",
                "prepare",
                "local.post.create@1",
                "--profile",
                "writes",
                "--tab",
                compose_tab,
                "--key",
                make_key("write-3"),
                "--params",
                json.dumps({"text": "Blocked while fenced"}),
            ).stdout
        )
        indeterminate = json.loads(
            cli("op", "confirm", plan_2["planId"], "--tab", compose_tab, "--no-prompt").stdout
        )
        assert indeterminate["state"] == "unknown", indeterminate

        blocked = cli("op", "confirm", plan_3["planId"], "--tab", compose_tab, "--no-prompt", expect_ok=False)
        assert blocked.returncode != 0, f"expected unsettled write fence to reject second dispatch: {blocked.stdout}"
        assert len(published_posts) == 2, published_posts

        assert "Unsettled write fence" in blocked.stderr, blocked.stderr
        def cooldown(profile):
            report = json.loads(cli("op", "health", "--profile", profile).stdout)
            return max(item["retryAfterMs"] for item in report)
        assert cooldown("writes") > 0
        paused = cli("op", "run", "local.feed.read@1", "--profile", "writes", "--key", make_key("paused"), expect_ok=False)
        assert paused.returncode != 0 and "paused" in paused.stderr, paused.stderr
        print("PASS: profile cooldown, unchanged write fence, and read replay", flush=True)

        profile_checks.result()

        # 9. Cross-origin SSO redirect escalates to Rung 3 handoff when declared in signedOutOrigins,
        # and fails closed with origin_mismatch when undeclared.
        sso_pkg_dir = Path(home) / "pkg-sso"
        sso_pkg_dir.mkdir(parents=True, exist_ok=True)
        (sso_pkg_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.sso.read@1",
                    "summary": "Read protected route with SSO sign-in escalation.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/protected",
                    "safety": "read",
                    "subjectProbe": {
                        "cookieName": "viewer_sid",
                        "signedOutOrigins": [sso_origin],
                    },
                    "parameters": [],
                    "rung1": {"tapUrlSubstrings": ["/api/never.json"]},
                }
            ),
            encoding="utf-8",
        )
        (sso_pkg_dir / "project.js").write_text(
            "export function transform() { return { ok: true, inspectedCount: 0, output: { items: [] } }; }",
            encoding="utf-8",
        )
        (sso_pkg_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "empty_ok",
                        "mode": "project_network",
                        "params": {},
                        "rawPayload": [],
                        "expectedInspectedCount": 0,
                        "expectedOutput": {"items": []},
                    }
                ]
            ),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(sso_pkg_dir))

        sso_handoff = json.loads(
            cli(
                "op",
                "run",
                "local.sso.read@1",
                "--profile",
                "sso",
                "--key",
                make_key("sso-handoff"),
            ).stdout
        )
        assert sso_handoff["state"] == "handoff_required", sso_handoff
        assert sso_handoff["rungUsed"] == "handoff", sso_handoff
        assert sso_handoff["reason"] == "signed_out", sso_handoff

        undeclared_sso_dir = Path(home) / "pkg-sso-undeclared"
        undeclared_sso_dir.mkdir(parents=True, exist_ok=True)
        (undeclared_sso_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.sso.undeclared@1",
                    "summary": "Reject undeclared cross-origin redirect.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/protected",
                    "safety": "read",
                    "subjectProbe": {"cookieName": "viewer_sid"},
                    "parameters": [],
                    "rung1": {"tapUrlSubstrings": ["/api/never.json"]},
                }
            ),
            encoding="utf-8",
        )
        (undeclared_sso_dir / "project.js").write_text(
            "export function transform() { return { ok: true, inspectedCount: 0, output: { items: [] } }; }",
            encoding="utf-8",
        )
        (undeclared_sso_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "empty_ok",
                        "mode": "project_network",
                        "params": {},
                        "rawPayload": [],
                        "expectedInspectedCount": 0,
                        "expectedOutput": {"items": []},
                    }
                ]
            ),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(undeclared_sso_dir))

        undeclared_res = json.loads(
            cli(
                "op",
                "run",
                "local.sso.undeclared@1",
                "--profile",
                "no-sso",
                "--key",
                make_key("sso-undeclared"),
            ).stdout
        )
        assert undeclared_res["state"] == "failed", undeclared_res
        assert undeclared_res["reason"] == "origin_mismatch", undeclared_res

        print("PASS: cross-origin refusal", flush=True)

        # 10. Sibling loopback API origin works in Rung 1a network_tap and Rung 1b warm_fetch,
        # while unallowlisted cross-origin responses are dropped.
        sibling_pkg_dir = Path(home) / "pkg-sibling"
        sibling_pkg_dir.mkdir(parents=True, exist_ok=True)
        (sibling_pkg_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.sibling.read@1",
                    "summary": "Read sibling API origin across Rung 1a tap and Rung 1b warm fetch.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/sibling-feed",
                    "safety": "read",
                    "subjectProbe": {
                        "cookieName": "viewer_sid",
                        "handleSelector": "#viewer-handle",
                    },
                    "parameters": [],
                    "rung1": {
                        "allowedApiOrigins": [api_origin],
                        "tapUrlSubstrings": ["/v2/items.json", "/unlisted.json"],
                        "tapWaitMs": 1000,
                        "warmFetchEnabled": True,
                    },
                }
            ),
            encoding="utf-8",
        )
        (sibling_pkg_dir / "project.js").write_text(
            """
            export function transform(envelope) {
              if (envelope.mode === 'build_fetch') {
                const origins = envelope.payload && Array.isArray(envelope.payload.allowedApiOrigins)
                  ? envelope.payload.allowedApiOrigins
                  : [];
                return {
                  origin: origins[0] || undefined,
                  method: 'GET',
                  path: '/v2/warm.json'
                };
              }
              if (envelope.mode === 'project_network') {
                const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
                for (const ex of exchanges) {
                  if (ex && ex.url && ex.url.includes('/unlisted.json')) {
                    return { ok: false, reason: 'unallowlisted_origin_leaked' };
                  }
                }
                for (let i = exchanges.length - 1; i >= 0; i -= 1) {
                  const body = exchanges[i] && exchanges[i].body;
                  if (body && Array.isArray(body.items) && body.items.length > 0) {
                    return { ok: true, inspectedCount: body.items.length, output: { items: body.items } };
                  }
                }
                return { ok: false, reason: 'missing_sibling_items' };
              }
              return { ok: false, reason: 'unsupported_mode' };
            }
            """,
            encoding="utf-8",
        )
        (sibling_pkg_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "sibling_ok",
                        "mode": "project_network",
                        "params": {},
                        "rawPayload": [
                            {
                                "url": f"{api_origin}/v2/items.json",
                                "method": "GET",
                                "status": 200,
                                "body": {"items": [{"id": "sib-1", "title": "Sibling /v2/items.json"}]},
                            }
                        ],
                        "expectedInspectedCount": 1,
                        "expectedOutput": {"items": [{"id": "sib-1", "title": "Sibling /v2/items.json"}]},
                    }
                ]
            ),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(sibling_pkg_dir))

        sibling_tap_tab = json.loads(
            cli("open", f"{site_origin}/sibling-feed?mode=tap", "--profile", "ops").stdout
        )["tabId"]
        sibling_r1a = json.loads(
            cli(
                "op",
                "run",
                "local.sibling.read@1",
                "--profile",
                "ops",
                "--tab",
                sibling_tap_tab,
                "--key",
                make_key("sibling-r1a"),
            ).stdout
        )
        assert sibling_r1a["state"] == "ok", sibling_r1a
        assert sibling_r1a["rungUsed"] == "network_tap", sibling_r1a
        assert sibling_r1a["output"]["items"][0]["id"] == "sib-1", sibling_r1a
        cli("close", sibling_tap_tab)

        sibling_warm_tab = json.loads(
            cli("open", f"{site_origin}/sibling-feed?mode=warm", "--profile", "ops").stdout
        )["tabId"]
        sibling_r1b = json.loads(
            cli(
                "op",
                "run",
                "local.sibling.read@1",
                "--profile",
                "ops",
                "--tab",
                sibling_warm_tab,
                "--key",
                make_key("sibling-r1b"),
            ).stdout
        )
        assert sibling_r1b["state"] == "ok", sibling_r1b
        assert sibling_r1b["rungUsed"] == "warm_fetch", sibling_r1b
        assert sibling_r1b["output"]["items"][0]["title"] == "Sibling /v2/warm.json", sibling_r1b
        cli("close", sibling_warm_tab)

        # 11. Phase 3 network-capture compiler: op capture and teach --capture-network scaffold
        # scrubbed, offline-graded packages that install and run at Rung 1a.
        capture_tab = json.loads(
            cli("open", f"{site_origin}/capture-page", "--profile", "ops").stdout
        )["tabId"]
        time.sleep(0.4)
        captured_dir = Path(home) / "pkg-captured"
        capture_out = json.loads(
            cli(
                "op",
                "capture",
                capture_tab,
                "--as",
                "local.catalog.read@1",
                "--out",
                str(captured_dir),
                "--scroll-pages", "1",
            ).stdout
        )
        assert capture_out["status"] == "scaffolded", capture_out
        assert any(item["phase"] == "capture" and item["lastOutcome"] == "success"
                   for item in json.loads(cli("op", "health", "--profile", "ops").stdout))
        assert capture_out["fixturesTotal"] >= 2, capture_out
        assert capture_out["fixturesPassed"] == capture_out["fixturesTotal"], capture_out

        combined_written = "\n".join(
            (captured_dir / name).read_text(encoding="utf-8")
            for name in ("manifest.json", "project.js", "fixtures.json")
        )
        for forbidden_secret in (
            "super_secret_query_val",
            "tok_must_be_scrubbed_12345",
            "bearer_must_be_scrubbed_67890",
        ):
            assert forbidden_secret not in combined_written, f"secret leaked into scaffold: {forbidden_secret}"

        graded_cap = json.loads(cli("op", "test", "--dir", str(captured_dir)).stdout)
        assert graded_cap["passed"] is True, graded_cap

        cli("op", "install", "--dir", str(captured_dir))
        cap_run = json.loads(
            cli(
                "op",
                "run",
                "local.catalog.read@1",
                "--profile",
                "ops",
                "--tab",
                capture_tab,
                "--key",
                make_key("captured-run"),
            ).stdout
        )
        assert cap_run["state"] == "ok", cap_run
        assert cap_run["rungUsed"] == "network_tap", cap_run
        assert len(cap_run["output"]["items"]) == 2, cap_run

        # Verify `teach --capture-network` routes through the capture CLI validator.
        teach_usage = cli(
            "teach",
            capture_tab,
            "--as",
            "local.catalog.teach@1",
            "--capture-network",
            expect_ok=False,
        )
        assert teach_usage.returncode == 2 and "--capture-network --out" in teach_usage.stderr, (
            teach_usage.returncode,
            teach_usage.stderr,
        )
        cli("close", capture_tab)

        # 12. Local media attachment (--attach) on a write_confirmed capability attaches real File
        # objects into WKWebView's <input type="file"> without the daemon opening caller paths.
        force_indeterminate_readback = False
        media_pkg_dir = Path(home) / "pkg-media-write"
        media_pkg_dir.mkdir(parents=True, exist_ok=True)
        (media_pkg_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.media.create@1",
                    "summary": "Compose with local PNG media attachment inside WebKit.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/compose?media=1",
                    "safety": "write_confirmed",
                    "allowsAttachments": True,
                    "subjectProbe": {
                        "cookieName": "viewer_sid",
                        "handleSelector": "#viewer-handle",
                    },
                    "parameters": [
                        {"name": "text", "type": "string", "required": True, "summary": "Body text"},
                    ],
                    "rung2Steps": [
                        {"kind": "wait_for", "locator": {"testId": "postInput"}, "timeoutMs": 4000},
                        {"kind": "fill", "locator": {"testId": "postInput"}, "paramName": "text", "settleMs": 80},
                        {
                            "kind": "attach_files",
                            "locator": {"testId": "fileInput"},
                            "value": "[data-testid='attachments']",
                            "timeoutMs": 5000,
                            "settleMs": 0,
                        },
                        {"kind": "click", "locator": {"testId": "publishBtn"}, "settleMs": 300},
                    ],
                    "writeReadbackDomJS": """
                        const el = document.getElementById('publish-status');
                        const filesRaw = el ? (el.getAttribute('data-files') || '[]') : '[]';
                        return {
                          createdId: el ? (el.getAttribute('data-created-id') || '') : '',
                          text: el ? (el.textContent || '') : '',
                          files: JSON.parse(filesRaw)
                        };
                    """,
                }
            ),
            encoding="utf-8",
        )
        (media_pkg_dir / "project.js").write_text(
            """
            export function transform(envelope) {
              if (envelope.mode === 'verify_readback') {
                const dom = (envelope.payload && envelope.payload.domReadback) || envelope.payload || {};
                const files = Array.isArray(dom.files) ? dom.files : [];
                if (dom.createdId && files.length === 1 && files[0].name === 'sample.png' && files[0].type === 'image/png') {
                  return { status: 'applied', output: { id: dom.createdId, text: dom.text, files } };
                }
                return { status: 'unknown', output: null, reason: 'missing_media_readback' };
              }
              return { ok: false, reason: 'unsupported' };
            }
            """,
            encoding="utf-8",
        )
        (media_pkg_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "media_applied",
                        "mode": "verify_readback",
                        "params": {"text": "With photo"},
                        "rawPayload": {
                            "domReadback": {
                                "createdId": "post-9",
                                "text": "With photo",
                                "files": [{"name": "sample.png", "type": "image/png", "size": 68}],
                            }
                        },
                        "expectedOutput": {
                            "status": "applied",
                            "output": {
                                "id": "post-9",
                                "text": "With photo",
                                "files": [{"name": "sample.png", "type": "image/png", "size": 68}],
                            },
                        },
                    }
                ]
            ),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(media_pkg_dir))

        import base64
        sample_png = Path(home) / "sample.png"
        sample_png_bytes = base64.b64decode(
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        )
        sample_png.write_bytes(sample_png_bytes)

        media_prep = json.loads(
            cli(
                "op",
                "prepare",
                "local.media.create@1",
                "--profile",
                "ops",
                "--key",
                make_key("media-attach-1"),
                "--params",
                json.dumps({"text": "Hello with PNG"}),
                "--attach",
                str(sample_png),
            ).stdout
        )
        assert media_prep["state"] == "confirm_required", media_prep
        assert len(media_prep.get("attachments", [])) == 1, media_prep
        assert media_prep["attachments"][0]["filename"] == "sample.png", media_prep
        assert media_prep["attachments"][0]["mimeType"] == "image/png", media_prep
        assert media_prep["attachments"][0]["byteLength"] == len(sample_png_bytes), media_prep

        media_confirm = json.loads(
            cli(
                "op",
                "confirm",
                media_prep["planId"],
                "--no-prompt",
            ).stdout
        )
        assert media_confirm["state"] == "ok", media_confirm
        assert media_confirm["output"]["files"][0]["name"] == "sample.png", media_confirm
        assert media_confirm["output"]["files"][0]["size"] == len(sample_png_bytes), media_confirm

        # The media fixture was the last other writer to published_posts.
        # Wait out the full cooldown and stalled POST alongside unrelated tabs.
        def check_interrupted_write():
            # Only reconciliation goes to the provider. Never repeat the unknown write.
            remaining = cooldown("writes")
            assert remaining <= 60_000
            if stopping.wait(remaining / 1000):
                return
            reconciled = json.loads(
                cli("op", "confirm", plan_2["planId"], "--tab", compose_tab, "--reconcile", "applied").stdout
            )
            assert reconciled["state"] == "ok", reconciled

            # A timeout after dispatch must not retry the POST or fall back to the Publish button.
            before_timeout = list(published_posts)
            interrupted = [
                "local.post.create@1", "--profile", "writes", "--tab", compose_tab,
                "--key", make_key("write-timeout"), "--params", json.dumps({"text": "Interrupted response"}),
            ]
            plan = json.loads(cli("op", "prepare", *interrupted).stdout)
            confirm = ["op", "confirm", plan["planId"], "--tab", compose_tab, "--no-prompt"]
            uncertain = json.loads(cli(*confirm).stdout)
            assert stalled_write_closed.wait(2), "WebKit left the partial response open"
            assert uncertain["state"] == "unknown" and uncertain["rungUsed"] == "warm_fetch", uncertain
            assert uncertain["degradedFrom"] == [] and uncertain["reason"] == "indeterminate_readback", uncertain
            assert cli(*confirm, expect_ok=False).returncode != 0
            assert json.loads(cli("op", "run", *interrupted, "--recover").stdout) == uncertain
            assert published_posts == [*before_timeout, "Interrupted response"]
            cli("close", compose_tab)

        interrupted_write = workers.submit(check_interrupted_write)

        # 13. Verify RFC 6265 quoted CSRF cookie mirror (stripQuotes) and /in/<slug> handle normalization.
        csrf_pkg_dir = Path(home) / "pkg-quoted-csrf"
        csrf_pkg_dir.mkdir(parents=True, exist_ok=True)
        (csrf_pkg_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.quoted.read@1",
                    "summary": "Verify stripQuotes cookie mirroring and /in/ handle normalization.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/quoted-csrf",
                    "safety": "read",
                    "subjectProbe": {
                        "cookieName": "li_at",
                        "handleSelector": "#self-profile",
                        "handleAttribute": "href",
                    },
                    "parameters": [],
                    "rung1": {
                        "warmFetchEnabled": True,
                        "cookieMirrors": [
                            {"cookieName": "JSESSIONID", "headerName": "csrf-token", "stripQuotes": True}
                        ],
                    },
                }
            ),
            encoding="utf-8",
        )
        (csrf_pkg_dir / "project.js").write_text(
            """
            export function transform(envelope) {
              if (envelope.mode === 'build_fetch') {
                return { ok: true, path: '/api/quoted-csrf-check', method: 'GET', headers: {} };
              }
              if (envelope.mode === 'project_network') {
                const ex = Array.isArray(envelope.payload) ? envelope.payload[0] : null;
                const items = ex && ex.body && Array.isArray(ex.body.items) ? ex.body.items : [];
                return { ok: items.length > 0, inspectedCount: items.length, output: { items } };
              }
              return { ok: false, reason: 'unsupported' };
            }
            """,
            encoding="utf-8",
        )
        (csrf_pkg_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "quoted_ok",
                        "mode": "project_network",
                        "params": {},
                        "rawPayload": [{"url": f"{site_origin}/api/quoted-csrf-check", "status": 200, "body": {"items": [{"id": "csrf-ok"}]}}],
                        "expectedInspectedCount": 1,
                        "expectedOutput": {"items": [{"id": "csrf-ok"}]},
                    }
                ]
            ),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(csrf_pkg_dir))
        quoted_receipt = json.loads(
            cli(
                "op",
                "run",
                "local.quoted.read@1",
                "--profile",
                "ops",
                "--key",
                make_key("quoted-csrf-1"),
            ).stdout
        )
        assert quoted_receipt["state"] == "ok", quoted_receipt
        assert quoted_receipt["rungUsed"] == "warm_fetch", quoted_receipt
        assert quoted_receipt["handle"] == "@ada-lovelace", quoted_receipt
        assert quoted_receipt["output"]["items"][0]["header"] == "ajax:quoted_token_99", quoted_receipt

        print("PASS: sibling reads, capture, media, and quoted request headers", flush=True)

        # 14. Verify modal dialog primitives: scopeSelector skips hidden/closed dialogs,
        # word-boundary label matching avoids matching "Unsave" for "Save", multi-line +
        # consecutive-space contenteditable fill avoids destructive textContent fallback,
        # onlyWhenAttachmentsPresent skips media steps when no files are attached, and
        # suppressFilePicker captures a detached <input type="file"> and restores prototype.
        modal_pkg_dir = Path(home) / "pkg-modal-composer"
        modal_pkg_dir.mkdir(parents=True, exist_ok=True)
        (modal_pkg_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.modal.create@1",
                    "summary": "Verify modal scopeSelector, word-boundary labels, rich contenteditable, and detached file picker suppression.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/modal-composer",
                    "safety": "write_confirmed",
                    "allowsAttachments": True,
                    "subjectProbe": {
                        "cookieName": "viewer_sid",
                        "handleSelector": "#self-profile",
                        "handleAttribute": "href",
                    },
                    "parameters": [
                        {"name": "text", "type": "string", "required": True, "summary": "Composer body"},
                    ],
                    "rung2Steps": [
                        {"kind": "wait_for", "locator": {"role": "button", "name": "Start a post"}, "timeoutMs": 4000},
                        {"kind": "click", "locator": {"role": "button", "name": "Start a post"}, "settleMs": 100},
                        {
                            "kind": "wait_for",
                            "locator": {"role": "textbox", "scopeSelector": "dialog[data-testid='dialog']"},
                            "timeoutMs": 4000,
                        },
                        {
                            "kind": "fill",
                            "locator": {"role": "textbox", "scopeSelector": "dialog[data-testid='dialog']"},
                            "paramName": "text",
                            "settleMs": 100,
                        },
                        {
                            "kind": "click",
                            "locator": {"role": "button", "name": "Save", "scopeSelector": "dialog[data-testid='dialog']"},
                            "settleMs": 80,
                        },
                        {
                            "kind": "click",
                            "locator": {
                                "role": "button",
                                "ariaLabel": "Add media",
                                "scopeSelector": "dialog[data-testid='dialog']",
                            },
                            "onlyWhenAttachmentsPresent": True,
                            "settleMs": 100,
                        },
                        {
                            "kind": "click",
                            "locator": {
                                "role": "button",
                                "name": "Upload from computer",
                                "scopeSelector": "dialog[data-testid='dialog']",
                            },
                            "onlyWhenAttachmentsPresent": True,
                            "suppressFilePicker": True,
                            "settleMs": 100,
                        },
                        {
                            "kind": "attach_files",
                            "locator": {
                                "cssSelector": "input[type='file']",
                                "scopeSelector": "dialog[data-testid='dialog']",
                            },
                            "value": "dialog[data-testid='dialog'] img[src^='blob:']",
                            "onlyWhenAttachmentsPresent": True,
                            "timeoutMs": 5000,
                            "settleMs": 100,
                        },
                        {
                            "kind": "wait_for",
                            "locator": {
                                "role": "button",
                                "name": "Next",
                                "scopeSelector": "dialog[data-testid='dialog']",
                            },
                            "onlyWhenAttachmentsPresent": True,
                            "timeoutMs": 4000,
                        },
                        {
                            "kind": "click",
                            "locator": {
                                "role": "button",
                                "name": "Next",
                                "scopeSelector": "dialog[data-testid='dialog']",
                            },
                            "onlyWhenAttachmentsPresent": True,
                            "settleMs": 100,
                        },
                        {
                            "kind": "click",
                            "locator": {"role": "button", "name": "Post", "scopeSelector": "dialog[data-testid='dialog']"},
                            "settleMs": 150,
                        },
                    ],
                    "writeReadbackDomJS": """
                        const el = document.getElementById('modal-result');
                        const raw = el ? (el.getAttribute('data-payload') || '{}') : '{}';
                        return JSON.parse(raw);
                    """,
                }
            ),
            encoding="utf-8",
        )
        (modal_pkg_dir / "project.js").write_text(
            """
            export function transform(envelope) {
              if (envelope.mode === 'verify_readback') {
                const dom = (envelope.payload && envelope.payload.domReadback) || envelope.payload || {};
                if (dom.submitted === true) {
                  return { status: 'applied', output: dom };
                }
                return { status: 'unknown', output: null, reason: 'modal_not_submitted' };
              }
              return { ok: false, reason: 'unsupported' };
            }
            """,
            encoding="utf-8",
        )
        (modal_pkg_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "modal_applied",
                        "mode": "verify_readback",
                        "params": {"text": "Line one\nLine  two"},
                        "rawPayload": {
                            "domReadback": {
                                "submitted": True,
                                "text": "Line one\nLine  two",
                                "saveClicked": True,
                                "unsaveClicked": False,
                                "decoyTouched": False,
                                "mediaOpened": False,
                                "files": [],
                                "prototypeRestored": True,
                            }
                        },
                        "expectedOutput": {
                            "status": "applied",
                            "output": {
                                "submitted": True,
                                "text": "Line one\nLine  two",
                                "saveClicked": True,
                                "unsaveClicked": False,
                                "decoyTouched": False,
                                "mediaOpened": False,
                                "files": [],
                                "prototypeRestored": True,
                            },
                        },
                    }
                ]
            ),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(modal_pkg_dir))

        # 14a. Text-only run: skips media steps, ignores hidden closed dialog, clicks Save (not Unsave),
        # and preserves multi-line + double-space contenteditable output.
        modal_text_prep = json.loads(
            cli(
                "op",
                "prepare",
                "local.modal.create@1",
                "--profile",
                "ops",
                "--key",
                make_key("modal-text-1"),
                "--params",
                json.dumps({"text": "Line one\nLine  two"}),
            ).stdout
        )
        assert modal_text_prep["state"] == "confirm_required", modal_text_prep
        modal_text_res = json.loads(
            cli("op", "confirm", modal_text_prep["planId"], "--no-prompt").stdout
        )
        assert modal_text_res["state"] == "ok", modal_text_res
        out_a = modal_text_res["output"]
        assert out_a["decoyTouched"] is False, out_a
        assert out_a["saveClicked"] is True and out_a["unsaveClicked"] is False, out_a
        assert out_a["mediaOpened"] is False and out_a["files"] == [], out_a
        assert "Line one" in out_a["text"] and "Line" in out_a["text"] and "two" in out_a["text"], out_a
        assert "\n" in out_a["text"], f"multi-line newline lost in contenteditable: {out_a}"
        assert ("<div" in out_a["innerHTML"] or "<br" in out_a["innerHTML"] or "&nbsp;" in out_a["innerHTML"]), (
            f"contenteditable fill fell back destructively to textContent: {out_a}"
        )

        # 14b. Media-attached run: runs onlyWhenAttachmentsPresent steps, suppresses native file picker,
        # captures detached <input type="file">, attaches sample.png, and restores HTMLInputElement.prototype.
        modal_media_prep = json.loads(
            cli(
                "op",
                "prepare",
                "local.modal.create@1",
                "--profile",
                "ops",
                "--key",
                make_key("modal-media-1"),
                "--params",
                json.dumps({"text": "Photo post\nSecond  line"}),
                "--attach",
                str(sample_png),
            ).stdout
        )
        assert modal_media_prep["state"] == "confirm_required", modal_media_prep
        modal_media_res = json.loads(
            cli("op", "confirm", modal_media_prep["planId"], "--no-prompt").stdout
        )
        assert modal_media_res["state"] == "ok", modal_media_res
        out_b = modal_media_res["output"]
        assert out_b["decoyTouched"] is False, out_b
        assert out_b["mediaOpened"] is True, out_b
        assert out_b["prototypeRestored"] is True, out_b
        assert len(out_b["files"]) == 1 and out_b["files"][0]["name"] == "sample.png", out_b
        assert out_b["files"][0]["size"] == len(sample_png_bytes), out_b

        # 15. Verify open Shadow DOM piercing (scopeSelector + >>>), whenSelectorPresent /
        # whenSelectorAbsent branching, multi-file Shadow DOM attachment scoped away from message history,
        # and preflight summaryDetail + resolved propagation.
        sample_png_2 = Path(home) / "sample-2.png"
        sample_png_2.write_bytes(sample_png_bytes)
        shadow_pkg_dir = Path(home) / "pkg-shadow-chat"
        shadow_pkg_dir.mkdir(parents=True, exist_ok=True)
        (shadow_pkg_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.shadow.send@1",
                    "summary": "Send a message inside an open Shadow DOM composer.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/shadow-chat?mode={{mode}}",
                    "safety": "write_confirmed",
                    "allowsAttachments": True,
                    "subjectProbe": {
                        "cookieName": "viewer_sid",
                        "handleSelector": "#self-profile",
                        "handleAttribute": "href",
                    },
                    "parameters": [
                        {"name": "mode", "type": "string", "required": True, "summary": "enter or button"},
                        {"name": "text", "type": "string", "required": True, "summary": "Message text"},
                    ],
                    "rung2Steps": [
                        {
                            "kind": "wait_for",
                            "locator": {"testId": "dm-composer-textarea", "scopeSelector": "div[data-testid='shadowChatHost']"},
                            "timeoutMs": 4000,
                        },
                        {
                            "kind": "attach_files",
                            "locator": {"testId": "dm-composer-file-input", "scopeSelector": "div[data-testid='shadowChatHost']"},
                            "value": "div[data-testid='shadowChatHost'] >>> [data-testid='dm-composer-container'] img[src^='blob:']",
                            "onlyWhenAttachmentsPresent": True,
                            "timeoutMs": 4000,
                            "settleMs": 100,
                        },
                        {
                            "kind": "fill",
                            "locator": {"testId": "dm-composer-textarea", "scopeSelector": "div[data-testid='shadowChatHost']"},
                            "paramName": "resolvedBody",
                            "settleMs": 100,
                        },
                        {
                            "kind": "click",
                            "locator": {"testId": "dm-composer-send-button", "scopeSelector": "div[data-testid='shadowChatHost']"},
                            "whenSelectorPresent": "div[data-testid='shadowChatHost'] >>> [data-testid='dm-composer-send-button']",
                            "settleMs": 150,
                        },
                        {
                            "kind": "press",
                            "locator": {"testId": "dm-composer-textarea", "scopeSelector": "div[data-testid='shadowChatHost']"},
                            "value": "Enter",
                            "whenSelectorAbsent": "div[data-testid='shadowChatHost'] >>> [data-testid='dm-composer-send-button']",
                            "settleMs": 150,
                        },
                    ],
                    "writePreflightDomJS": """
                        const host = document.querySelector('[data-testid="shadowChatHost"]');
                        const sr = host && host.shadowRoot;
                        const ta = sr && sr.querySelector('[data-testid="dm-composer-textarea"]');
                        return { composerReady: Boolean(ta), mode: String((params && params.mode) || '') };
                    """,
                    "writeReadbackDomJS": """
                        const el = document.getElementById('shadow-result');
                        const host = document.querySelector('[data-testid="shadowChatHost"]');
                        const sr = host && host.shadowRoot;
                        const bubble = sr && sr.querySelector('[data-testid="message-text-shadow-1"]');
                        const parsed = JSON.parse((el && el.getAttribute('data-payload')) || '{}');
                        parsed.bubbleText = bubble ? (bubble.textContent || '') : '';
                        return parsed;
                    """,
                }
            ),
            encoding="utf-8",
        )
        (shadow_pkg_dir / "project.js").write_text(
            """
            export function transform(envelope) {
              if (envelope.mode === 'verify_preflight') {
                const dom = (envelope.payload && envelope.payload.dom) || {};
                if (dom.composerReady !== true) {
                  return { ok: false, reason: 'shadow_composer_missing' };
                }
                const text = String((envelope.params && envelope.params.text) || '').trim();
                return {
                  ok: true,
                  resolved: { resolvedBody: text },
                  summaryDetail: 'Shadow mode ' + String(dom.mode || '')
                };
              }
              if (envelope.mode === 'verify_readback') {
                const dom = (envelope.payload && envelope.payload.domReadback) || envelope.payload || {};
                if (dom.sent === true && dom.bubbleText) {
                  return { status: 'applied', output: dom };
                }
                return { status: 'unknown', output: null, reason: 'shadow_message_not_observed' };
              }
              return { ok: false, reason: 'unsupported' };
            }
            """,
            encoding="utf-8",
        )
        (shadow_pkg_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "shadow_preflight",
                        "mode": "verify_preflight",
                        "params": {"mode": "enter", "text": "Hello shadow"},
                        "rawPayload": {"dom": {"composerReady": True, "mode": "enter"}},
                        "expectedOutput": {
                            "ok": True,
                            "resolved": {"resolvedBody": "Hello shadow"},
                            "summaryDetail": "Shadow mode enter",
                        },
                    },
                    {
                        "name": "shadow_applied",
                        "mode": "verify_readback",
                        "params": {"mode": "enter", "text": "Hello shadow"},
                        "rawPayload": {
                            "domReadback": {
                                "sent": True,
                                "via": "enter",
                                "sentCount": 1,
                                "bubbleText": "Hello shadow",
                            }
                        },
                        "expectedOutput": {
                            "status": "applied",
                            "output": {
                                "sent": True,
                                "via": "enter",
                                "sentCount": 1,
                                "bubbleText": "Hello shadow",
                            },
                        },
                    },
                ]
            ),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(shadow_pkg_dir))

        # 15a. Enter-to-send mode inside open Shadow DOM with 2 media attachments + preflight resolved propagation
        sh_enter_prep = json.loads(
            cli(
                "op",
                "prepare",
                "local.shadow.send@1",
                "--profile",
                "ops",
                "--key",
                make_key("shadow-enter-1"),
                "--params",
                json.dumps({"mode": "enter", "text": "Hello via Enter"}),
                "--attach",
                str(sample_png),
                "--attach",
                str(sample_png_2),
            ).stdout
        )
        assert sh_enter_prep["state"] == "confirm_required", sh_enter_prep
        sh_enter_res = json.loads(cli("op", "confirm", sh_enter_prep["planId"], "--no-prompt").stdout)
        assert sh_enter_res["state"] == "ok", sh_enter_res
        sh_out_a = sh_enter_res["output"]
        assert sh_out_a["via"] == "enter" and sh_out_a["sentCount"] == 1, sh_out_a
        assert sh_out_a["inputEvents"] >= 1 and sh_out_a["bubbleText"] == "Hello via Enter", sh_out_a
        assert len(sh_out_a["files"]) == 2 and {f["name"] for f in sh_out_a["files"]} == {"sample.png", "sample-2.png"}, sh_out_a

        # 15b. Button-to-send mode inside open Shadow DOM (must click button and NOT double-send via Enter)
        sh_btn_prep = json.loads(
            cli(
                "op",
                "prepare",
                "local.shadow.send@1",
                "--profile",
                "ops",
                "--key",
                make_key("shadow-btn-1"),
                "--params",
                json.dumps({"mode": "button", "text": "Hello via Button"}),
            ).stdout
        )
        assert sh_btn_prep["state"] == "confirm_required", sh_btn_prep
        sh_btn_res = json.loads(cli("op", "confirm", sh_btn_prep["planId"], "--no-prompt").stdout)
        assert sh_btn_res["state"] == "ok", sh_btn_res
        sh_out_b = sh_btn_res["output"]
        assert sh_out_b["via"] == "button" and sh_out_b["sentCount"] == 1, sh_out_b
        assert sh_out_b["bubbleText"] == "Hello via Button", sh_out_b

        # 15c. Invalid CSS selector in whenSelectorAbsent must fail closed (never execute the guarded step)
        bad_sel_pkg_dir = Path(home) / "pkg-bad-selector"
        bad_sel_pkg_dir.mkdir(parents=True, exist_ok=True)
        (bad_sel_pkg_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.bad.selector@1",
                    "summary": "Verify invalid selector fails closed.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/shadow-chat?mode=enter",
                    "safety": "read",
                    "rung2Steps": [
                        {
                            "kind": "wait_for",
                            "locator": {"cssSelector": "body"},
                            "whenSelectorAbsent": "#nonexistent >>> div[data-testid=]",
                            "timeoutMs": 2000,
                        }
                    ],
                    "rung2DomExtractorJS": "return { ok: true };",
                }
            ),
            encoding="utf-8",
        )
        (bad_sel_pkg_dir / "project.js").write_text(
            "export function transform(e) { return { ok: true, inspectedCount: 1, output: { ok: true } }; }",
            encoding="utf-8",
        )
        (bad_sel_pkg_dir / "fixtures.json").write_text(
            json.dumps([{"name": "ok", "mode": "project_dom", "rawPayload": {"ok": True}, "expectedOutput": {"ok": True}}]),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(bad_sel_pkg_dir))
        bad_sel_res = json.loads(
            cli(
                "op",
                "run",
                "local.bad.selector@1",
                "--profile",
                "invalid-selector",
                "--key",
                make_key("bad-selector-1"),
            ).stdout
        )
        assert bad_sel_res["state"] == "failed", f"expected invalid whenSelectorAbsent to fail closed: {bad_sel_res}"
        assert bad_sel_res["reason"] == "all_eligible_rungs_failed", bad_sel_res
        assert bad_sel_res["degradedFrom"] == ["ui_macro"], bad_sel_res

        print("PASS: modal and shadow checks", flush=True)

        # 16. Verify application/graphql passive NetworkTap capture and multi-item {{item}} .click expansion.
        gql_tap_dir = Path(home) / "pkg-graphql-tap"
        gql_tap_dir.mkdir(parents=True, exist_ok=True)
        (gql_tap_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.graphql.tap@1",
                    "summary": "Verify application/graphql passive tap capture.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/graphql-multi",
                    "safety": "read",
                    "subjectProbe": {
                        "cookieName": "viewer_sid",
                        "handleSelector": "#self-profile",
                        "handleAttribute": "href",
                    },
                    "rung1": {
                        "tapUrlSubstrings": ["/api/graphql-inbox"],
                        "warmFetchEnabled": False,
                        "tapWaitMs": 3000,
                    },
                }
            ),
            encoding="utf-8",
        )
        (gql_tap_dir / "project.js").write_text(
            """
            export function transform(envelope) {
              if (envelope.mode !== 'project_network') return { ok: false, reason: 'unsupported' };
              const ex = (envelope.payload || []).find((e) => e && e.status === 200 && e.body && e.body.data);
              const elems = ex && ex.body.data.messengerConversationsBySyncToken && ex.body.data.messengerConversationsBySyncToken.elements;
              if (!Array.isArray(elems) || elems.length === 0) return { ok: false, reason: 'missing_graphql_payload' };
              return { ok: true, inspectedCount: elems.length, output: { items: elems } };
            }
            """,
            encoding="utf-8",
        )
        (gql_tap_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "gql_ok",
                        "mode": "project_network",
                        "rawPayload": [
                            {
                                "url": "http://127.0.0.1/api/graphql-inbox",
                                "status": 200,
                                "body": {"data": {"messengerConversationsBySyncToken": {"elements": [{"id": "gql-1"}]}}},
                            }
                        ],
                        "expectedOutput": {"items": [{"id": "gql-1"}]},
                    }
                ]
            ),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(gql_tap_dir))
        multi_click_dir = Path(home) / "pkg-multi-click"
        multi_click_dir.mkdir(parents=True, exist_ok=True)
        (multi_click_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.multi.click@1",
                    "summary": "Verify multi-item {{item}} checkbox click expansion.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/graphql-multi",
                    "safety": "write_confirmed",
                    "subjectProbe": {
                        "cookieName": "viewer_sid",
                        "handleSelector": "#self-profile",
                        "handleAttribute": "href",
                    },
                    "parameters": [
                        {"name": "ids", "type": "string", "required": True, "summary": "Comma-separated IDs"}
                    ],
                    "rung2Steps": [
                        {
                            "kind": "click",
                            "locator": {"elementId": "invitee-item-{{item}}-checkbox", "scopeSelector": "#invite-modal"},
                            "paramName": "ids",
                            "settleMs": 50,
                        },
                        {
                            "kind": "click",
                            "locator": {"elementId": "invite-submit", "scopeSelector": "#invite-modal"},
                            "settleMs": 100,
                        },
                    ],
                    "writeReadbackDomJS": "return JSON.parse(document.getElementById('invite-result').getAttribute('data-payload') || '{}');",
                }
            ),
            encoding="utf-8",
        )
        (multi_click_dir / "project.js").write_text(
            """
            export function transform(envelope) {
              if (envelope.mode === 'verify_readback') {
                const dom = (envelope.payload && envelope.payload.domReadback) || envelope.payload || {};
                if (dom.submitted === true) return { status: 'applied', output: dom };
                return { status: 'unknown', output: null, reason: 'not_submitted' };
              }
              return { ok: false, reason: 'unsupported' };
            }
            """,
            encoding="utf-8",
        )
        (multi_click_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "multi_ok",
                        "mode": "verify_readback",
                        "params": {"ids": "alpha_1,beta_2"},
                        "rawPayload": {"domReadback": {"submitted": True, "checked": ["invitee-item-alpha_1-checkbox"]}},
                        "expectedOutput": {"status": "applied", "output": {"submitted": True, "checked": ["invitee-item-alpha_1-checkbox"]}},
                    }
                ]
            ),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(multi_click_dir))

        # Only this sequence uses the invites profile. Keep both writes
        # behind its tap while the other profiles exercise their own pages.
        def check_invitations():
            gql_res = json.loads(
                cli("op", "run", "local.graphql.tap@1", "--profile", "invites", "--key", make_key("gql-tap-1")).stdout
            )
            assert gql_res["state"] == "ok" and gql_res["rungUsed"] == "network_tap", gql_res
            assert gql_res["output"]["items"][0]["id"] == "gql-thread-1", gql_res

            mc_prep = json.loads(
                cli(
                    "op",
                    "prepare",
                    "local.multi.click@1",
                    "--profile",
                    "invites",
                    "--key",
                    make_key("multi-click-1"),
                    "--params",
                    json.dumps({"ids": "alpha_1, beta_2, alpha_1"}),
                ).stdout
            )
            assert mc_prep["state"] == "confirm_required", mc_prep
            mc_res = json.loads(cli("op", "confirm", mc_prep["planId"], "--no-prompt").stdout)
            assert mc_res["state"] == "ok", mc_res
            assert mc_res["output"]["checked"] == ["invitee-item-alpha_1-checkbox", "invitee-item-beta_2-checkbox"], mc_res

            # A disabled invitation target leaves the write unsettled.
            neg_disabled_prep = json.loads(
                cli(
                    "op",
                    "prepare",
                    "local.multi.click@1",
                    "--profile",
                    "invites",
                    "--key",
                    make_key("multi-click-neg-disabled"),
                    "--params",
                    json.dumps({"ids": "alpha_1,gamma_3"}),
                ).stdout
            )
            assert neg_disabled_prep["state"] == "confirm_required", neg_disabled_prep
            neg_disabled_res = json.loads(cli("op", "confirm", neg_disabled_prep["planId"], "--no-prompt").stdout)
            assert neg_disabled_res["state"] == "unknown" and neg_disabled_res["reason"] == "indeterminate_readback", neg_disabled_res

        invitations = workers.submit(check_invitations)

        # 16b. Missing targets, invalid identifiers, and more than 25 items fail closed.
        neg_multi_dir = Path(home) / "pkg-multi-click-neg"
        neg_multi_dir.mkdir(parents=True, exist_ok=True)
        (neg_multi_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.multi.click.neg@1",
                    "summary": "Verify invalid multi-item click inputs fail closed.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/graphql-multi",
                    "safety": "read",
                    "parameters": [
                        {"name": "ids", "type": "string", "required": True, "summary": "Comma-separated IDs"}
                    ],
                    "rung2Steps": [
                        {
                            "kind": "click",
                            "locator": {"elementId": "invitee-item-{{ item }}-checkbox", "scopeSelector": "#invite-modal"},
                            "paramName": "ids",
                            "settleMs": 30,
                        }
                    ],
                    "rung2DomExtractorJS": "return { ok: true };",
                }
            ),
            encoding="utf-8",
        )
        (neg_multi_dir / "project.js").write_text(
            "export function transform(e) { return { ok: true, inspectedCount: 1, output: { ok: true } }; }",
            encoding="utf-8",
        )
        (neg_multi_dir / "fixtures.json").write_text(
            json.dumps([{"name": "ok", "mode": "project_dom", "params": {"ids": "alpha_1"}, "rawPayload": {"ok": True}, "expectedOutput": {"ok": True}}]),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(neg_multi_dir))
        for label, bad_ids in [
            ("missing", "missing_9"),
            ("invalid-chars", "alpha_1;bad"),
            ("too-many", ",".join(f"id_{i}" for i in range(26))),
        ]:
            neg_res = json.loads(
                cli(
                    "op",
                    "run",
                    "local.multi.click.neg@1",
                    "--profile",
                    f"negative-{label}",
                    "--key",
                    make_key(f"multi-click-neg-{label}"),
                    "--params",
                    json.dumps({"ids": bad_ids}),
                ).stdout
            )
            assert neg_res["state"] == "failed" and neg_res["degradedFrom"] == ["ui_macro"], (label, neg_res)

        # 17. Verify repeat_group, array parameters, allowedValues enum normalization, testId interpolation, and --archetype filtering.
        repeat_dir = Path(home) / "pkg-thread-repeat"
        repeat_dir.mkdir(parents=True, exist_ok=True)
        (repeat_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.thread.repeat@1",
                    "archetype": "social.thread.create",
                    "summary": "Verify repeat_group multi-post thread composition under one confirmation.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/thread-repeat",
                    "safety": "write_confirmed",
                    "subjectProbe": {
                        "cookieName": "viewer_sid",
                        "handleSelector": "#self-profile",
                        "handleAttribute": "href",
                    },
                    "parameters": [
                        {"name": "posts", "type": "array", "required": True, "summary": "Ordered list of post texts."},
                        {
                            "name": "visibility",
                            "type": "string",
                            "required": False,
                            "summary": "Audience scope.",
                            "defaultValue": "public",
                            "allowedValues": ["public", "followers"],
                        },
                    ],
                    "rung2Steps": [
                        {
                            "kind": "repeat_group",
                            "paramName": "posts",
                            "steps": [
                                {
                                    "kind": "click",
                                    "locator": {"testId": "add-slot-btn", "scopeSelector": "#thread-composer"},
                                    "settleMs": 0,
                                    "whenParam": "isFirst",
                                    "whenEquals": "false",
                                },
                                {
                                    "kind": "wait_for",
                                    "locator": {"testId": "slot-{{index}}", "scopeSelector": "#thread-composer"},
                                    "timeoutMs": 3000,
                                },
                                {
                                    "kind": "fill",
                                    "locator": {"testId": "slot-{{index}}", "scopeSelector": "#thread-composer"},
                                    "paramName": "item",
                                    "settleMs": 30,
                                },
                            ],
                        },
                        {
                            "kind": "click",
                            "locator": {"testId": "publish-thread-btn", "scopeSelector": "#thread-composer"},
                            "settleMs": 80,
                        },
                    ],
                    "writeReadbackDomJS": "return JSON.parse(document.getElementById('thread-published').getAttribute('data-payload') || '{}');",
                }
            ),
            encoding="utf-8",
        )
        (repeat_dir / "project.js").write_text(
            """export function transform(e) {
  if (e.mode === 'verify_readback') {
    const dom = (e.payload && e.payload.domReadback) || {};
    const posted = Array.isArray(dom.posted) ? dom.posted : [];
    if (posted.length > 0) {
      return { status: 'applied', output: { posted, visibility: e.params.visibility } };
    }
    return { status: 'absent', output: null, reason: 'nothing posted' };
  }
  return { ok: false, reason: 'unsupported_mode' };
}
""",
            encoding="utf-8",
        )
        (repeat_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "readback_ok",
                        "mode": "verify_readback",
                        "params": {"posts": ["A", "B"], "visibility": "public"},
                        "rawPayload": {"domReadback": {"posted": ["A", "B"]}},
                        "expectedOutput": {"status": "applied", "output": {"posted": ["A", "B"], "visibility": "public"}},
                    }
                ]
            ),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(repeat_dir))

        arch_list = json.loads(cli("op", "list", "--archetype", "social.thread").stdout)
        assert [c["id"] for c in arch_list] == ["bluesky.thread.create@1", "local.thread.repeat@1", "x.thread.create@1"], arch_list
        bsky_domain_list = json.loads(cli("op", "list", "--domain", "bluesky").stdout)
        assert len(bsky_domain_list) == 13, bsky_domain_list
        for domain, confirmed in {
            "reddit": {"post.create", "comment.create", "post.engage", "user.follow", "dm.send"},
            "substack": {"note.create", "note.engage"},
            "hn": {"comment.create", "post.engage", "post.create"},
        }.items():
            ops = json.loads(cli("op", "list", "--domain", domain).stdout)
            assert len(ops) == {"reddit": 13, "substack": 10, "hn": 9}[domain] and all(op["id"].startswith(domain + ".") for op in ops), ops
            write_ids = {f"{domain}.{action}@1" for action in confirmed}
            assert {op["id"] for op in ops if op["safety"] == "write_confirmed"} == write_ids, ops
            assert all(op["safety"] == "read" for op in ops if op["id"] not in write_ids), ops
        for domain in ("instagram", "threads"):
            public_ops = json.loads(cli("op", "list", "--domain", domain).stdout)
            expected_ops = {
                f"{domain}.{resource}.read@1": f"social.{resource}.read" for resource in ("feed", "post", "profile")
            }
            expected_ops.update({
                f"{domain}.post.engage@1": "social.post.engage",
                f"{domain}.comment.create@1": "social.reply.create",
                f"{domain}.user.follow@1": "social.graph.follow",
                f"{domain}.notifications.read@1": "social.notifications.read",
                f"{domain}.search.read@1": "social.search.read",
            })
            writes = {f"{domain}.post.engage@1", f"{domain}.comment.create@1", f"{domain}.user.follow@1"}
            if domain == "instagram":
                expected_ops.update({
                    "instagram.dm.inbox.read@1": "social.dm.inbox.read",
                    "instagram.dm.thread.read@1": "social.dm.thread.read",
                    "instagram.dm.send@1": "social.dm.send",
                    "instagram.saved.read@1": "social.saved.read",
                })
                writes.add("instagram.dm.send@1")
            else:
                expected_ops["threads.post.create@1"] = "social.post.create"
                writes.add("threads.post.create@1")
            assert {op["id"]: op["archetype"] for op in public_ops} == expected_ops, public_ops
            assert all(op["safety"] == ("write_confirmed" if op["id"] in writes else "read")
                       for op in public_ops), public_ops
        tiktok_ops = json.loads(cli("op", "list", "--domain", "tiktok").stdout)
        assert {op["id"]: op["archetype"] for op in tiktok_ops} == {
            f"tiktok.{resource}.read@1": f"social.{resource}.read"
            for resource in ("feed", "post", "profile", "search", "notifications")
        }, tiktok_ops
        assert all(op["safety"] == "read" for op in tiktok_ops), tiktok_ops
        dm_arch_list = json.loads(cli("op", "list", "--archetype", "social.dm").stdout)
        assert len(dm_arch_list) == 22 and all(c["archetype"].startswith("social.dm.") for c in dm_arch_list), dm_arch_list

        bad_enum = cli(
            "op",
            "prepare",
            "local.thread.repeat@1",
            "--profile",
            "ops",
            "--key",
            make_key("repeat-bad-enum"),
            "--params",
            json.dumps({"posts": ["A"], "visibility": "secret"}),
            expect_ok=False,
        )
        assert bad_enum.returncode != 0 and "must be one of" in (bad_enum.stderr + bad_enum.stdout), (bad_enum.returncode, bad_enum.stdout, bad_enum.stderr)

        bad_empty = cli(
            "op",
            "prepare",
            "local.thread.repeat@1",
            "--profile",
            "ops",
            "--key",
            make_key("repeat-bad-empty"),
            "--params",
            json.dumps({"posts": []}),
            expect_ok=False,
        )
        assert bad_empty.returncode != 0 and "repeat_group" in (bad_empty.stderr + bad_empty.stdout), (bad_empty.returncode, bad_empty.stdout, bad_empty.stderr)

        repeat_prep = json.loads(
            cli(
                "op",
                "prepare",
                "local.thread.repeat@1",
                "--profile",
                "ops",
                "--key",
                make_key("repeat-ok"),
                "--params",
                json.dumps({"posts": ["First post, with comma", "Second post", "Third post"], "visibility": "FOLLOWERS"}),
            ).stdout
        )
        assert repeat_prep["state"] == "confirm_required", repeat_prep
        repeat_res = json.loads(cli("op", "confirm", repeat_prep["planId"], "--no-prompt").stdout)
        assert repeat_res["state"] == "ok", repeat_res
        assert repeat_res["output"] == {
            "posted": ["First post, with comma", "Second post", "Third post"],
            "visibility": "followers",
        }, repeat_res

        # 18. Verify SemanticLocator.matchIndex ("{{index}}" and "last"), dotted handle interpolation in quoted scopeSelector, and /profile/<handle> subject normalization.
        bsky_mock_dir = Path(home) / "pkg-bsky-mock"
        bsky_mock_dir.mkdir(parents=True, exist_ok=True)
        (bsky_mock_dir / "manifest.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "id": "local.bsky.primitives@1",
                    "archetype": "social.thread.create",
                    "summary": "Verify matchIndex, dotted handle scopeSelector interpolation, and /profile/<handle> subject normalization.",
                    "allowedOrigins": [site_origin],
                    "entryPathTemplate": "/profile/{{handle}}/post/3ktest001",
                    "safety": "write_confirmed",
                    "subjectProbe": {
                        "handleSelector": "a[aria-label='Profile'][href^='/profile/']",
                        "handleAttribute": "href",
                    },
                    "parameters": [
                        {"name": "handle", "type": "string", "required": True, "summary": "Dotted Bluesky handle."},
                        {"name": "posts", "type": "array", "required": True, "summary": "Ordered thread posts."},
                    ],
                    "rung2Steps": [
                        {
                            "kind": "click",
                            "locator": {
                                "testId": "likeBtn",
                                "scopeSelector": "[data-testid='postThreadScreen'] [data-testid='postThreadItem-by-{{handle}}']:not([role='link']):not([href])",
                            },
                            "settleMs": 30,
                        },
                        {
                            "kind": "repeat_group",
                            "paramName": "posts",
                            "steps": [
                                {
                                    "kind": "wait_for",
                                    "locator": {
                                        "cssSelector": ".ProseMirror[contenteditable='true']",
                                        "scopeSelector": "[data-testid='composePostView']",
                                        "matchIndex": "{{index}}",
                                    },
                                    "timeoutMs": 3000,
                                },
                                {
                                    "kind": "fill",
                                    "locator": {
                                        "cssSelector": ".ProseMirror[contenteditable='true']",
                                        "scopeSelector": "[data-testid='composePostView']",
                                        "matchIndex": "{{index}}",
                                    },
                                    "paramName": "item",
                                    "settleMs": 30,
                                },
                                {
                                    "kind": "click",
                                    "locator": {
                                        "role": "button",
                                        "ariaLabel": "Add another post to thread",
                                        "scopeSelector": "[data-testid='composePostView']",
                                    },
                                    "settleMs": 30,
                                    "whenParam": "isLast",
                                    "whenEquals": "false",
                                },
                            ],
                        },
                        {
                            "kind": "click",
                            "locator": {
                                "testId": "composerPublishBtn",
                                "scopeSelector": "[data-testid='composePostView']",
                                "matchIndex": "last",
                            },
                            "settleMs": 60,
                        },
                    ],
                    "writeReadbackDomJS": "return JSON.parse(document.getElementById('bsky-mock-result').getAttribute('data-payload') || '{}');",
                }
            ),
            encoding="utf-8",
        )
        (bsky_mock_dir / "project.js").write_text(
            """export function transform(e) {
  if (e.mode === 'verify_readback') {
    const dom = (e.payload && e.payload.domReadback) || {};
    if (dom.anchorClicked === true && dom.decoyClicked === false && Array.isArray(dom.posted) && dom.posted.length > 0) {
      return { status: 'applied', output: dom };
    }
    return { status: 'absent', output: null, reason: 'mock readback mismatch' };
  }
  return { ok: false, reason: 'unsupported_mode' };
}
""",
            encoding="utf-8",
        )
        (bsky_mock_dir / "fixtures.json").write_text(
            json.dumps(
                [
                    {
                        "name": "readback_ok",
                        "mode": "verify_readback",
                        "params": {"handle": "ada.bsky.social", "posts": ["One", "Two"]},
                        "rawPayload": {"domReadback": {"anchorClicked": True, "decoyClicked": False, "posted": ["One", "Two"]}},
                        "expectedOutput": {"status": "applied", "output": {"anchorClicked": True, "decoyClicked": False, "posted": ["One", "Two"]}},
                    }
                ]
            ),
            encoding="utf-8",
        )
        cli("op", "install", "--dir", str(bsky_mock_dir))
        bsky_prep = json.loads(
            cli(
                "op",
                "prepare",
                "local.bsky.primitives@1",
                "--profile",
                "ops",
                "--key",
                make_key("bsky-primitives"),
                "--params",
                json.dumps({"handle": "ada.bsky.social", "posts": ["Thread alpha", "Thread beta", "Thread gamma"]}),
            ).stdout
        )
        assert bsky_prep["state"] == "confirm_required", bsky_prep
        assert bsky_prep["handle"] == "@ada.bsky.social", f"Expected /profile/<handle> normalization, got {bsky_prep}"
        bsky_res = json.loads(cli("op", "confirm", bsky_prep["planId"], "--no-prompt").stdout)
        assert bsky_res["state"] == "ok", bsky_res
        assert bsky_res["output"] == {
            "anchorClicked": True,
            "decoyClicked": False,
            "posted": ["Thread alpha", "Thread beta", "Thread gamma"],
        }, bsky_res

        # A scroll step loads a list to the wanted count while the hidden page
        # appears visible, scrolls the box inside the named list, stops at the
        # list's end, and keeps the wanted responses through bursts of others.
        def paged_package(name, extra_rung1):
            pkg = Path(home) / f"pkg-{name}"
            pkg.mkdir(parents=True, exist_ok=True)
            selector = '[role="navigation"][aria-label="Thread list"]'
            rung1 = {
                "tapUrlSubstrings": ["/api/paged"],
                "tapBodySubstrings": ['"pagedMailbox"'],
                "tapWaitMs": 1000,
                "tapPreSteps": [
                    {"kind": "wait_for", "locator": {"cssSelector": ".paged-row"}, "timeoutMs": 4000},
                    {
                        "kind": "scroll", "locator": {"cssSelector": selector}, "paramName": "maxItems",
                        "itemsPerScroll": 5, "itemsOnLoad": 5, "appearVisible": True, "pages": 2, "settleMs": 300,
                    },
                ],
            }
            rung1.update(extra_rung1)
            (pkg / "manifest.json").write_text(json.dumps({
                "schemaVersion": 1, "id": f"local.{name}.read@1", "summary": "Read a list that loads as it scrolls.",
                "allowedOrigins": [site_origin], "entryPathTemplate": "/paged-list", "safety": "read",
                "subjectProbe": {"cookieName": "viewer_sid", "handleSelector": "#viewer-handle"},
                "parameters": [{"name": "maxItems", "type": "integer", "required": False, "defaultValue": 10,
                                "summary": "Rows to read."}],
                "rung1": rung1,
                "rung2DomExtractorJS": "return { items: Array.from(document.querySelectorAll('.paged-row')).map((el) => ({ id: el.textContent })) };",
            }), encoding="utf-8")
            (pkg / "project.js").write_text("""
                export function transform({ mode, params, payload }) {
                  const seen = new Map();
                  if (mode === 'project_network') {
                    for (const exchange of payload) {
                      const page = exchange && exchange.body && exchange.body.pagedMailbox;
                      if (!page) return { ok: false, reason: 'unexpected_response' };
                      for (const item of page.items) seen.set(item.id, item);
                    }
                  } else if (mode === 'project_dom') {
                    for (const item of payload.items || []) seen.set(item.id, item);
                  } else {
                    return { ok: false, reason: 'unsupported_mode' };
                  }
                  if (!seen.size) return { ok: false, reason: 'no_rows' };
                  const items = Array.from(seen.values());
                  return { ok: true, inspectedCount: items.length, output: { count: items.length, items } };
                }
            """, encoding="utf-8")
            (pkg / "fixtures.json").write_text(json.dumps([{
                "name": "pages", "mode": "project_network", "params": {"maxItems": 10},
                "rawPayload": [{"url": f"{site_origin}/api/paged", "status": 200,
                                "body": {"pagedMailbox": {"items": [{"id": "row-0"}], "hasNext": True}}}],
                "expectedInspectedCount": 1, "expectedOutput": {"count": 1, "items": [{"id": "row-0"}]},
            }]), encoding="utf-8")
            cli("op", "install", "--dir", str(pkg))

        paged_package("paged", {})
        paged_requests.clear()
        paged = json.loads(cli(
            "op", "run", "local.paged.read@1", "--profile", "pager", "--key", make_key("paged-30"),
            "--params", json.dumps({"maxItems": 30}),
        ).stdout)
        assert paged["state"] == "ok" and paged["rungUsed"] == "network_tap", paged
        ids = {item["id"] for item in paged["output"]["items"]}
        assert {"row-0", "row-29"} <= ids, paged
        assert set(range(6)) <= set(paged_requests) and len(paged_requests) <= 7, paged_requests
        paged_requests.clear()
        time.sleep(3)  # Reads on one site wait out the previous read's pause.
        paged_all = json.loads(cli(
            "op", "run", "local.paged.read@1", "--profile", "pager-end", "--key", make_key("paged-100"),
            "--params", json.dumps({"maxItems": 100}),
        ).stdout)
        assert paged_all["state"] == "ok" and paged_all["output"]["count"] == 40, paged_all
        assert sorted(paged_requests) == list(range(8)), paged_requests

        # Signed in, a signed-out-only tap is skipped and the page is read.
        paged_package("paged.signedout", {"tapSignedOutOnly": True})
        paged_requests.clear()
        time.sleep(3)  # Reads on one site wait out the previous read's pause.
        skipped = json.loads(cli(
            "op", "run", "local.paged.signedout.read@1", "--profile", "pager-in", "--key", make_key("paged-in"),
            "--params", json.dumps({"maxItems": 30}),
        ).stdout)
        assert skipped["state"] == "ok" and skipped["rungUsed"] == "ui_macro", skipped
        assert skipped["degradedFrom"] == [], skipped
        assert paged_requests == [0], paged_requests
        print("PASS: scroll to a count, visible-only lists, and signed-out-only taps", flush=True)

        invitations.result()
        print("PASS: multi-click and thread composition checks", flush=True)
        interrupted_write.result()
        print("PASS: cooldown, reconciliation, and interrupted write", flush=True)

        print("PASS: site capabilities E2E verified offscreen scroll, Rung 1a/1b sibling APIs, application/graphql tap, quoted CSRF mirror, modal dialog primitives, open Shadow DOM + selector guards, multi-item click expansion, repeat_group + matchIndex + dotted-handle scoping + /profile/<handle> normalization, SSO handoff, capture compiler, media attachments, Rung 2 bailout, and write fencing")
    finally:
        stopping.set()
        workers.shutdown(wait=True, cancel_futures=True)
        server.shutdown()
        api_server.shutdown()
        sso_server.shutdown()
        daemon.terminate()
        try:
            daemon.wait(timeout=10)
        except subprocess.TimeoutExpired:
            daemon.kill()
            daemon.wait()
