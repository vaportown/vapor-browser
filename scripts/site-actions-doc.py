#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Write the site action tables in README.md and docs/site-actions.md from the bundled packages.

Run with no arguments to rewrite both files. Run with --check to fail when either file
differs from the packages, so the tables cannot drift from catalog.json.
"""

import json
import re
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PACKAGES = ROOT / "Sources" / "VaporBrowserCore" / "BuiltInCapabilities"
README = ROOT / "README.md"
CATALOG_DOC = ROOT / "docs" / "site-actions.md"

# Display order, name, and mark file for each package prefix.
SITES = [
    ("x", "X", "x"),
    ("linkedin", "LinkedIn", "linkedin"),
    ("instagram", "Instagram", "instagram"),
    ("threads", "Threads", "threads"),
    ("tiktok", "TikTok", "tiktok"),
    ("bluesky", "Bluesky", "bluesky"),
    ("reddit", "Reddit", "reddit"),
    ("hn", "Hacker News", "hackernews"),
    ("substack", "Substack", "substack"),
    ("telegram", "Telegram", "telegram"),
    ("whatsapp", "WhatsApp", "whatsapp"),
    ("ahrefs", "Ahrefs", "ahrefs"),
    ("gsc", "Google Search Console", "google-search-console"),
]

# Short labels for the README summary, keyed by the action name without the site prefix.
LABELS = {
    "timeline.read": "timeline", "feed.read": "feeds", "thread.read": "threads with replies", "post.read": "posts and comments",
    "profile.read": "profiles", "profile.relations.read": "followers and following", "search.read": "search",
    "notifications.read": "notifications", "notifications.unread": "unread count", "bookmarks.read": "bookmarks",
    "saved.read": "saved items", "lists.read": "lists", "list.timeline.read": "list timelines",
    "analytics.read": "analytics", "subscriptions.read": "subscriptions",
    "dm.inbox.read": "message inbox", "dm.thread.read": "conversations",
    "company.list": "company pages", "company.followers.read": "page followers",
    "company.invitable.read": "invitable connections", "company.posts.read": "page posts",
    "network.connections.read": "connections", "network.invitations.read": "invitations",
    "site.overview": "site overview", "site.backlinks": "backlinks", "site.refdomains": "referring domains",
    "site.organic_keywords": "organic keywords", "site.top_pages": "top pages", "site.competitors": "competitors",
    "keywords.overview": "keyword overview", "keywords.ideas": "keyword ideas", "keywords.serp": "SERP overview",
    "rank_tracker.read": "Rank Tracker", "site_audit.issues": "Site Audit issues",
    "performance.queries": "search queries",
    "post.create": "post", "note.create": "note", "thread.create": "thread", "reply.create": "reply",
    "comment.create": "comment", "post.quote": "quote", "post.repost": "repost with comment", "post.delete": "delete a post",
    "dm.send": "direct message", "dm.request.respond": "message requests", "user.follow": "follow people",
    "user.moderate": "mute and block", "company.post.create": "page post",
    "company.invite_followers": "invite page followers", "network.connect": "connect",
    "network.invitation.respond": "answer invitations",
}
UNDO = ("un",)


def load():
    ids = json.loads((PACKAGES / "catalog.json").read_text(encoding="utf-8"))["capabilities"]
    actions = {}
    for cap in ids:
        prefix = cap.split(".", 1)[0]
        manifest = json.loads((PACKAGES / prefix / cap / "manifest.json").read_text(encoding="utf-8"))
        actions.setdefault(prefix, []).append(manifest)
    unknown = sorted(set(actions) - {s[0] for s in SITES})
    if unknown:
        sys.exit(f"site-actions-doc: add a display name for {', '.join(unknown)}")
    empty = [s[0] for s in SITES if s[0] not in actions]
    if empty:
        sys.exit(f"site-actions-doc: remove {', '.join(empty)} from SITES or bundle its packages")
    return actions


def mark(file, size):
    base = "docs/images/sites/" + file
    return (f'<picture><source media="(prefers-color-scheme: dark)" srcset="{base}-dark.svg">'
            f'<img src="{base}-light.svg" alt="" width="{size}" height="{size}"></picture>')


def anchor(title):
    # GitHub's heading slug: lowercase, drop punctuation, spaces to hyphens.
    return re.sub(r"[^a-z0-9 _-]", "", title.lower()).replace(" ", "-")


def label(name, manifest):
    if name not in LABELS:
        sys.exit(f"site-actions-doc: add a README label for {manifest['id']} to LABELS")
    return LABELS[name]


def name_of(manifest):
    return manifest["id"].split("@", 1)[0].split(".", 1)[1]


def write_label(manifest):
    name = name_of(manifest)
    if name.endswith(".engage"):
        values = next(p["allowedValues"] for p in manifest["parameters"] if p.get("name") == "action")
        return ", ".join(v for v in values if not v.startswith(UNDO))
    return label(name, manifest)


def readme_table(actions):
    rows = ["| | Site | Read | Write after you approve |", "| --- | --- | --- | --- |"]
    for prefix, title, file in SITES:
        reads = [label(name_of(m), m) for m in actions[prefix] if m["safety"] == "read"]
        writes = []
        for m in actions[prefix]:
            if m["safety"] != "read":
                writes += [w for w in write_label(m).split(", ") if w not in writes]
        rows.append(f"| {mark(file, 20)} | [{title}](docs/site-actions.md#{anchor(title)}) | {', '.join(reads)} | {', '.join(writes) or 'None'} |")
    total = sum(len(v) for v in actions.values())
    writes = sum(1 for v in actions.values() for m in v if m["safety"] != "read")
    lead = f"Vapor Browser bundles {total} site actions on {len(SITES)} sites: {total - writes} reads and {writes} writes."
    return lead + "\n\n" + "\n".join(rows)


def catalog_tables(actions):
    out = []
    for prefix, title, file in SITES:
        out.append(f"### {title}\n")
        out.append("| Action | Kind | What it does |")
        out.append("| --- | --- | --- |")
        for m in actions[prefix]:
            kind = "Read" if m["safety"] == "read" else "Write, confirmed"
            summary = " ".join(m.get("summary", "").split()).replace("|", "\\|")
            out.append(f"| `{m['id']}` | {kind} | {summary} |")
        out.append("")
    return "\n".join(out).rstrip()


def replace(text, tag, body, path):
    start, end = f"<!-- {tag}:start -->", f"<!-- {tag}:end -->"
    if text.count(start) != 1 or text.count(end) != 1:
        sys.exit(f"site-actions-doc: {path.name} needs one {start} and one {end}")
    head, rest = text.split(start, 1)
    _, tail = rest.split(end, 1)
    return f"{head}{start}\n{body}\n{end}{tail}"


def main():
    if sys.argv[1:] not in ([], ["--check"]):
        sys.exit("usage: site-actions-doc.py [--check]")
    check = sys.argv[1:] == ["--check"]
    actions = load()
    stale = []
    for path, tag, body in (
        (README, "site-actions", readme_table(actions)),
        (CATALOG_DOC, "site-actions-catalog", catalog_tables(actions)),
    ):
        text = path.read_text(encoding="utf-8")
        updated = replace(text, tag, body, path)
        if updated != text:
            if check:
                stale.append(str(path.relative_to(ROOT)))
            else:
                path.write_text(updated, encoding="utf-8")
    if stale:
        sys.exit("site-actions-doc: run python3 scripts/site-actions-doc.py to update " + ", ".join(stale))


if __name__ == "__main__":
    main()
