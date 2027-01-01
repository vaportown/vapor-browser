<p align="center">
  <a href="https://vapor.town/browser">
    <img alt="Vapor Browser" src="https://vapor.town/studio-icons/browser.svg" width="80" height="80" />
  </a>
</p>

<h1 align="center">Vapor Browser</h1>

[![Indexed on TensorBlock MCP Index](https://mcp-index.tensorblock.co/v1/servers/github-vaportown-vapor-browser-19e51cdf/badge.svg)](https://www.tensorblock.co/mcp/servers/github-vaportown-vapor-browser-19e51cdf)

<p align="center">
  Vapor Browser gives your coding agents shared, isolated WebKit profiles on macOS 14+ (Apple silicon, FSL-1.1-MIT). You sign in once in a native window, and each agent on that profile uses your sign-in.
  <br /><br />
  <a href="https://vapor.town/browser#install">Download for Mac</a>
  ·
  <a href="#ask-your-agent-to-try-it">Try it</a>
  ·
  <a href="#commands">Agent tools</a>
  ·
  <a href="https://vapor.town/docs/vapor-browser">Browser automation guide</a>
  ·
  <a href="https://vapor.town/docs">Vapor docs</a>
</p>

<p align="center">
  <img alt="Vapor Browser window on a two-step verification page with a footer prompting you to enter the code and return control." src="docs/images/handoff-two-factor.png" width="860" />
</p>

## Ask your agent to try it

Open the download, move **VaporBrowser** to Applications, and open it. Choose **Connect agents** in the sidebar and review which programs can use your sign-ins and history. Quitting the app ends this connection. A later agent command can start the background service.

Paste this request into Claude Code, Codex, or another agent that can run commands on this Mac.

> Use Vapor Browser in Applications to open example.com in a temporary tab. Show me the page, wait for me to return it, then tell me the heading.

Choose **Return to agent**. Your agent should report **Example Domain**. To try signing in with sample data, [open the demo](https://vapor.town/browser#example).

If you already run the background service, skip **Connect agents**. Closing its window leaves the service running. [Ask your agent to check your setup](#ask-your-agent) before installing a second copy.

## Your browser window

Choose a profile in the sidebar to switch sign-ins. Personal keeps your own site data separate from the profiles agents use. Choose **History** to revisit a page or **Settings** to inspect cookies. Press ⌘T for another tab, ⌘W to close a tab, or ⌥⌘S to show the sidebar in a narrow window.

Check the profile and site before you sign in. Enter passwords and codes on the site. Choose **Cancel** to stop a request. Local programs can use agent sign-ins and search history, including Personal, while connected.

<details>
<summary>How profiles, handoffs, and Chrome differ</summary>

## How it works

- **Share a sign-in across tabs.** Tabs you open with `--profile work` share cookies and site data across agents. Use `--profile staging` for a separate login. Each tab you open with `--ephemeral` gets its own temporary WebKit store.
- **Sign-ins survive subscription switches.** Profiles belong to your Mac rather than an AI vendor account. When [Vapor](https://github.com/vaportown/vapor) rotates a session to another Claude or Codex subscription at a quota limit, your browser profiles remain signed in.
- **Interactive and reconnectable handoffs.** On a password, 2FA code, or CAPTCHA, the agent opens the window (`show --wait`) or queues a polling handoff (`handoff request`). Control returns when you click **Return to agent**.
- **Separate browser data and cookie inspection.** Safari and Chrome keep their own profiles. Vapor Browser isolates desktop browsing from agent profiles, indexes searchable history in local SQLite, and includes a cookie inspector.
- **Misclick-proof page snapshots.** `snapshot` numbers controls (`@e1`, `@e2`) and stamps a page version (`--epoch`). `click` and `type` stop instead of clicking a wrong button if the page changed.

## Why not a Chrome profile

| Capability | Your personal Chrome | A separate Chrome profile | Vapor Browser |
| --- | --- | --- | --- |
| Which sign-ins a tab can use | Those in your personal profile | Those in that Chrome profile | Those in the tab’s named WebKit profile |
| Sign in again per agent | No | Usually: many tools spawn one profile per tool or repo | No, once per named profile |
| Concurrent agents | Share your active tabs | Only if all agents attach to one running Chrome instance | Yes, each agent in its own tab |
| Survives AI subscription rotation | Vendor extensions bind to one vendor | If all agents share the profile | Yes |
| Sign-in and 2FA handoff | Varies by tool | Varies by tool | Native footer message with `Return to agent` waiter |
| Setup | None | Create, launch, and maintain a separate profile | Single install |

Chrome 136 stopped honoring `--remote-debugging-port` on the default profile because malware abused it to steal cookies ([Chrome for Developers](https://developer.chrome.com/blog/remote-debugging-port)). Newer Chrome releases allow attaching to your everyday profile after an approval dialog, and Chrome DevTools MCP notes that an attached agent can access everything in that browser. Playwright MCP documents that a persistent profile locks to one browser process at a time and is not a security boundary.

Limits to know up front: Vapor Browser uses WebKit (macOS Safari's engine), so Chrome-only sites, Chrome extensions, and DevTools performance traces are unavailable. Use Playwright or Chrome DevTools MCP for those jobs. Google restricts sign-in inside embedded web views, so Google OAuth may be refused on some sites. Vapor Browser supports its own passkeys and a phone QR preview in agent tabs. Isolating the browser limits what a hostile page can reach on your Mac, though it cannot stop prompt injection inside page text.

</details>

## Sign-in handoff flow

<table>
  <tr>
    <td width="50%"><img alt="Vapor Browser sign-in page with a footer asking you to sign in once to the work profile." src="docs/images/handoff-sign-in.png" /></td>
    <td width="50%"><img alt="Vapor Browser after Return to agent, showing the Returned badge while keeping the signed-in page open." src="docs/images/handoff-returned.png" /></td>
  </tr>
  <tr>
    <td><strong>1. Agent requests help.</strong> The bottom bar displays the agent's message, profile name, and origin.</td>
    <td><strong>2. Control returns.</strong> Clicking <strong>Return to agent</strong> resolves the waiter with <code>done</code> (or <code>cancelled</code> on cancel) and keeps the signed-in page open.</td>
  </tr>
</table>

## Install

For the app alone, [download Vapor Browser for Mac](https://vapor.town/browser#install). The options below also put the command on your path.

<!-- claim[browser.platform] -->
On an Apple silicon Mac with macOS 14 or later, install the app and CLI with Homebrew, or [ask your agent](#ask-your-agent) to check your setup.

```sh
brew install --cask vaportown/tap/vapor-browser
```

If you use Vapor 0.7, [check which copy is running](#updates) before installing another. Keep the app that owns your open tabs.

### Install without Homebrew

This command leaves your agents’ settings alone.

```bash
(setup=$(curl -fsSL https://raw.githubusercontent.com/vaportown/vapor-browser/main/scripts/install.sh) &&
  sh -c "${setup:?}" sh --from-release --no-agent-rules)
```

This installs the signed and notarized `VaporBrowser.app` in `~/Applications`, verifies its SHA-256 digest, and links `vapor-browser` into `~/.local/bin` (Apple silicon, macOS 14+, no Xcode required). To choose a version, replace `--from-release` with `--version <X.Y.Z>`. To set both paths, add `--app-dir /Applications --prefix <dir>` with your command directory in place of `<dir>`.

The installer adds rules and a skill to the agents it finds unless you pass `--no-agent-rules`. To review those changes after installing, run `vapor-browser setup-agents --dry-run`. Omit `--dry-run` to apply them.

In Finder, open `~/Applications/VaporBrowser.app` to see the session timeline and browse the web. You can also open `http:` and `https:` links with the app.

To build and install from source (Swift 6 toolchain):

```bash
git clone https://github.com/vaportown/vapor-browser.git
cd vapor-browser
./scripts/install.sh --no-agent-rules
```

### Ask your agent

<!-- watch[browser.install,browser.setup] -->
```text
Set up Vapor Browser from https://github.com/vaportown/vapor-browser
on this Mac. Check the CPU, macOS version, and installed copies,
including the helper inside Vapor for Mac. Reuse a working copy.
If the machine is unsupported or a copy needs repair, stop.
For a fresh install, inspect the repository’s scripts/install.sh
and its app and CLI destinations, including any overrides.
Stop before replacing a file, link, or app. Otherwise run it
with --from-release --no-agent-rules. Check the installed binary
with --version and show me its path.
Leave agent settings, login items, profiles, and sign-ins alone.
Show me the next step for trying a public page.
```

## Quickstart

[Ask your agent to try a public page](#ask-your-agent-to-try-it). To try the same handoff from a terminal, open a temporary tab and pass its ID to `show`.

<!-- watch[browser.profiles] -->
```sh
tab=$(vapor-browser open https://example.com --ephemeral |
  plutil -extract tabId raw -o - -) &&
  vapor-browser show "$tab" --wait --message "Check the page"
```

<!-- watch[browser.profiles] -->
Look for **Example Domain** on your Mac. Choose **Return to agent** to finish the command and leave the tab open. Press Esc to cancel instead. To close the tab afterward, run `vapor-browser close "$tab"` in the same shell.

### Reuse a sign-in

To start Vapor Browser each time you log in to your Mac, run `vapor-browser service install` before your first `login`. This step is optional. If you already run a daemon manually, stop it before installing the service.

Sign in to a site inside a named profile. Replace `https://console.example.com` with your site in both examples. On the default local address, `login` starts the daemon if needed and opens a window. Check the profile and site at the bottom before typing. After signing in, choose **Return to agent**. This leaves the sign-in tab open.

```bash
vapor-browser login work https://console.example.com --message "Sign in, then choose Return to agent"
vapor-browser skill
```

Open a second tab in `work` to reuse the sign-in. The snapshot lists the controls in your terminal. Use another profile, such as `staging`, for a second sign-in to the same site.

```bash
tab_id=$(vapor-browser open https://console.example.com --profile work |
  plutil -extract tabId raw -o - -) &&
  vapor-browser snapshot "$tab_id"
```

Choose a control in that snapshot. At the prompt, enter its ref and the snapshot epoch separated by a space, such as `@e7 3`. If the page changes, take another snapshot first.

```bash
printf 'Control ref and epoch > '
read -r ref epoch
vapor-browser click "$tab_id" "$ref" --epoch "$epoch"
```

For a verification step, use `vapor-browser show "$tab_id" --wait --message "Complete verification, then choose Return to agent"`. Check service status with `vapor-browser service status` or remove the LaunchAgent with `vapor-browser service uninstall`.

### Click a chart that needs pointer movement

Some charts choose a point on `pointermove` and open its details on `click`. With Vapor Browser 0.16.0, add `--pointer` to the [click command](#commands) above to send both events without moving your Mac’s cursor.

Check whether a previous click took effect. Stop if the result is uncertain. For a visible control, take a fresh snapshot and use its ref and epoch. For a canvas, take an annotated screenshot and use viewport coordinates. Choose one target.

| Target | Arguments after `click` |
| --- | --- |
| Button in the latest snapshot | `tab_1 @e1 --epoch 3 --pointer` |
| Point on a canvas | `tab_1 --xy 420 260 --pointer` |

Over MCP, set `pointer` to `true` on the click tool. Vapor Browser sends untrusted pointer and mouse events inside the page before one click. It stops if the target moves, another element covers it, or a handler cancels an event.

If the page sends its own click during the sequence, Vapor Browser stops and reports an unknown outcome. Check the page before continuing. For sign-in, verification, CSS `:hover`, or a control that needs trusted input, [hand the page to the person](#sign-in-handoff-flow).

## Passkeys

Save a passkey in one profile to let an agent sign back in from the same page. Vapor Browser answers the page's WebAuthn requests with its own authenticator. It keeps each local P-256 key in your login keychain and uses the Secure Enclave when available.

```sh
vapor-browser login work https://example.com/settings/security --message "Add a passkey, choose where to save it, then choose Return to agent"
vapor-browser passkeys work
vapor-browser passkeys delete work <credentialId>
```

- **Saving needs you.** The site's request, which must follow a click or key press on the page, opens a sheet in the tab window, such as "Save a passkey for example.com?", naming the profile and the user it signs in as. After half a second, choose **Save on this Mac** or **Use phone**. When phone passkeys are unavailable, choose **Save**. With the window hidden, the site receives `NotAllowedError`. After you choose Cancel, the tab refuses further saves for 10 seconds without asking. Saving again for the same user adds a passkey and keeps the old one until you delete it.
- **A regular sign-in needs no click** when one local passkey matches and the main page has the origin that saved it. Related sites need a visible window. Another page of the same site, such as `uploads.example.com` for a passkey `login.example.com` saved, gets a sheet naming both. With several passkeys, the window asks which one to use. With the window hidden, those requests receive `NotAllowedError`.
- **Local passkeys use consent and an unlocked Mac for user verification.** Vapor Browser reports the user as verified (the WebAuthn UV flag) on every sign-in without asking for Touch ID or a password each time. Your approval when the passkey was saved, together with a signed-in, unlocked Mac, stands in for per-use verification, so agents can sign back in on their own. Sites that need a fresh biometric check for each sign-in get the same answer, so keep passkeys for such sites out of agent profiles.
- **Related sites.** A top-level HTTPS page can request another site's passkey when that site lists the page's origin in `/.well-known/webauthn`. Vapor Browser checks [related origins](https://www.w3.org/TR/webauthn-3/#sctn-validating-related-origins) in a visible tab and names both sites on confirmation sheets. It accepts up to five distinct registrable labels and refuses redirects.
- **Embedded sign-in.** Check both sites before you approve. For example, a store can [delegate passkey sign-in](https://www.w3.org/TR/webauthn-3/#sctn-iframe-guidance) to a sign-in service in a direct frame. Both sites must allow it, and the service must ask for a passkey for its own domain. Each request needs your approval, even with one saved passkey. Only the main page can save a passkey.
- **Use passkey** appears in the tab when a site sends a [conditional passkey request](https://www.w3.org/TR/credential-management-1/#dom-credentialmediationrequirement-conditional). Choose it to review the request. Even one matching passkey needs approval here. Choose **Use phone** if offered to sign in with a phone. The **iPhone** button shares the tab. Returning control cancels a pending offer.
- **If no prompt appears**, the site may have checked for support without requesting a passkey. A support check cannot start a QR code. Choose **Back** (`⌘[`) if available to look for another sign-in option. If the site repeats the step, choose **Cancel**. You can also go forward (`⌘]`), reload (`⌘R`), or swipe between pages during a handoff.
- **Passkeys stay on this Mac and in their profile.** They never sync, another profile cannot use them, and an ephemeral tab keeps its passkeys in memory until the tab closes. Deleting one with `passkeys delete` removes it from this Mac only; the site keeps its copy of the public key until you remove it there.
- **Use a phone.** In a visible tab, choose **Use phone** when offered, then scan the QR code with Bluetooth on. The passkey stays on the phone. Device tests cover registration and sign-in with Apple Passwords and 1Password on iPhone. Builds with phone support offer it by default. To turn it off, choose **Disable phone passkeys** in desktop Settings.
- Vapor Browser cannot use a hardware security key or access iCloud Keychain directly on this Mac. **Open externally** opens the page in another browser. Signing in there leaves this profile signed out.

## Browser history, cookies, and handoffs

When a site asks for a file during a handoff, use the site's upload control and select the file in the macOS picker. Then click **Return to agent**.

Choose a profile in the sidebar to switch to its tabs. **Personal** keeps your browsing separate from named agent profiles. Press `⌘T` to open a tab, `Control-Tab` to switch tabs, or `⌘W` to close the selected tab. Show or hide the sidebar with `⌥⌘S`.

Name a new single-site profile after the site or hostname, such as `github` or `docs.example.org`. **Automatic** uses a matching favicon from that profile’s local cache or a bundled logo. Other profiles show a symbol or an initial. Click an icon to choose a symbol or restore **Automatic**. Only **Use site icon** sends the domain you enter to Google.

Open **History** to find a waiting request under **Needs you**. Check the profile and site, finish the step, and choose **Return to agent**. **Cancel** affects that tab. Closing the window cancels all its requests. A process exit marks an unfinished request `interrupted` on recovery.

Press `⌘L` to focus the omnibar and enter a URL or hostname to navigate. Press `Return` from Home to search history, or press `Return` from a webpage to search the web. Use `↑`/`↓` and `Return` to pick a suggestion, `Tab` to autocomplete, `Esc` to dismiss, `⌘Y` for history, and `⌘,` for cookie settings.

Choose **You** or **Agents** to filter sessions and search results. Scroll to read older entries. Open a session to see the pages it visited. Back returns to your place in the list. Use the arrow keys to select an entry and Return to open it. Page Down or Space scrolls forward with some overlap. Page Up scrolls back. Home and End move to the ends of the loaded list.

Browser records a site icon during an eligible visit. It uses an icon embedded in the page, or tries the icons the page declares, best size first, then the site’s `/favicon.ico`. Each is an ordinary HTTPS image request to the site or a host the page names, the same request a browser makes for any favicon. A request to the page’s own origin carries the site’s cookies, like any image on the page. A request to another host tells that host which site you are on through the `Origin` header and carries no cookies, and Browser reads the image only when that host allows it with CORS. Browser skips an icon that a public page places on this Mac or the local network. History and suggestions read the local cache. A tile with the first letter of the site’s domain, such as Y for `news.ycombinator.com`, stands in for a missing icon.

For persistent tabs opened from a linked Vapor session, History can show a verified project name and the session title. These labels stay out of agent searches. Use `--reason` to say why a page matters. Leave `--agent-session` unset to use the invoking session. A different ID adds a searchable tag without attaching the invoking session’s project or title. Each tab keeps its own visit history.

```sh
vapor-browser open https://example.org/garden --profile research --reason "Find the planting guide"
vapor-browser history search "planting guide" --profile research --limit 10
vapor-browser history search "planting guide" --desktop
vapor-browser handoff request tab_1 --message "Verify the planting dates, then choose Return to agent"
vapor-browser handoff status <request-id>
```

Repeating an identical `handoff request` returns the same request ID (`needsYou`, `done`, `cancelled`, or `interrupted`); changing the instruction requires finishing the active request first. History is stored in local SQLite with full-text search over titles, Open Graph fields, and session reasons, plus on-device sentence embeddings when macOS provides a model. Ephemeral tabs, recognized mailbox and authentication routes, URL credentials, query strings, and fragments are excluded from indexing.

In **Settings -> Cookies**, select the desktop store or any named agent profile to inspect cookies by site, vendor summary, attributes, expiry, and first-observed timestamp. Unique visits link back to their matching session, and you can delete individual cookies or full profile stores after confirmation.

## Show a window when the person can see it

`show` and `login` read presence before they put a window in front of you. The readings come from macOS APIs that need no permission: screen lock, display sleep, keyboard idle time, camera, microphone, Screen Sharing, and video playback.

```sh
vapor-browser presence                     # typing: typed 4s ago
wait_token=$(vapor-browser show tab_1 --message "Approve the sign-in on your phone, then choose Return to agent" | plutil -extract waitToken raw -o - -)
vapor-browser handoff wait tab_1 --token "$wait_token" --timeout 540
vapor-browser windows
vapor-browser show --hide                  # hide every agent window
```

| Presence | What `show` does |
| --- | --- |
| Screen locked, display asleep, or lid closed | Keeps the request open and shows the window when you return |
| Fast user switching to another login | Keeps the request open until you switch back |
| Typing in another app | Shows the window after a 1.5-second pause. After 8 seconds without one, shows it and leaves keyboard focus where you type |
| Camera, microphone, or macOS Screen Sharing in use | Opens the window behind other apps and bounces the Dock icon, so a sign-in page stays off a screen a meeting app may be sharing |
| Video playing | Shows the window without taking keyboard focus and bounces the Dock icon |
| Otherwise | Brings the window forward on the screen with the pointer, sized to fit |

When vapord runs on this Mac, Browser asks it for a turn first, so the window waits while another agent has the person's attention. vapord applies the same presence rules, and Browser shows the window the way vapord answers. Without vapord, Browser reads presence itself.

If a request arrives while you use another Browser tab, look for the raised hand in the tab bar. Click the bounced Dock icon to bring that request forward. Pass `--now` to show the window and take focus at once. `show` prints a `waitToken`; pass it to `handoff wait` so a restarted Browser cannot answer for another request. `handoff wait` polls in short requests, so a dropped connection or a long wait does not end it. It prints `needsYou` and exits 3 when `--timeout` passes. It reports an error if the tab closed or Browser quit or restarted, and it never starts Browser again. Browser cannot see screen sharing inside a meeting app, so any call opens the window behind.

## Read a loaded article

Open an article from a local Vapor session and copy its `documentId` from `context`. Check the tab and page before saving.

```sh
vapor-browser context
document_id='<documentId from context>'
vapor-browser article "$document_id"
```

The article command returns the source URL, title, and Markdown as JSON. It reads the loaded HTML without fetching the page again. If the page changes, choose its new document ID. Use a persistent profile and an address without a query or fragment.

With Vapor 0.8, read the result in your terminal. When Browser needs you, open the request from **Needs you** on the Mac running Browser. Browser 0.13.31 can suggest checking a session panel after a tab opens. Vapor 0.8 has no panel or Links, so omit `--save`.

The source build checks `~/.local/bin/vapor --help`. On an older host that lists `vapor panel read` there, opening a persistent tab can pin Browser in the session or Mission panel. If it also lists `vapor links save`, adding `--save` creates a separate entry in Links for review.

## Teach a demonstrated workflow

Start with the [page tools](#commands) or [Direct mode](#direct-mode). Record a demonstration only when you want to save a particular sequence for reuse.

Open a page in a persistent profile and record a reusable sequence of clicks and text inputs:

```bash
vapor-browser teach tab_1 --as catalog.search
vapor-browser capabilities tab_1
vapor-browser run tab_1 catalog.search --json '{"input1":"lamp"}'
```

Select **Start teaching** in the native window and demonstrate up to 32 clicks and text-field edits on one HTTPS or localhost page. Choose **Return to agent** to save, or **Cancel** to discard. The recorder stores control identifiers (`id` or `data-testid`, plus distinct visible labels for buttons and links) and omits typed values so secrets never enter workflow definitions.

`teach` also writes an editable `transform.js` module that maps named string inputs to the demonstrated steps inside an isolated QuickJS worker. The worker enforces CPU, heap, and output caps with zero network or browser APIs. During `run`, you review and approve text fills in the native window and perform clicks on the visible control. If an invocation is interrupted, `run` returns `needsReview` so you can verify the page state before resuming at the first unverified step. All three commands are exposed over MCP as `browser_teach`, `browser_capabilities`, and `browser_run`.

## Read tables from a Mission

Collect matching IDs and integer amounts across up to eight linked, open tabs in a named profile. The `browser_read` MCP tool and `vapor-browser read --json` accept the same pinned `table.sum@1` request. A receipt key retrieves the original result after a restart. [Mission command and invoice example](https://github.com/vaportown/vapor/blob/main/docs/browser-missions.md)

## Direct mode

Vapor Browser works on any site: your agent reads each page, then clicks and types the way you would. The sites below also have Direct mode, a set of built-in site actions. With them, your agent reads feeds, inboxes, search results, and analytics as JSON in one step, without clicking through each page. It can post, reply, like, follow, or send a message once you approve the exact change.

There is nothing to switch on. The Vapor Browser skill tells your agent to look up a site's actions with `vapor-browser op list` and run them. Each site action is a versioned package that runs in the Vapor Browser profile you signed in to. It needs no API key, OAuth app, or third-party server.

<!-- site-actions:start -->
Direct mode covers 13 sites with 136 site actions: 90 reads and 46 writes.

| | Site | Read | Write after you approve |
| --- | --- | --- | --- |
| <img src="docs/images/sites/x.svg" alt="" width="24" height="24"> | [X](docs/site-actions.md#x) | timeline, threads with replies, bookmarks, search, profiles, notifications, message inbox, conversations, followers and following, analytics, lists, list timelines | post, reply, quote, like, repost, bookmark, delete a post, direct message, follow people, mute and block, thread, message requests |
| <img src="docs/images/sites/linkedin.svg" alt="" width="24" height="24"> | [LinkedIn](docs/site-actions.md#linkedin) | feeds, posts and comments, profiles, search, notifications, message inbox, conversations, company pages, page followers, invitable connections, connections, invitations, analytics, page posts, saved items | post, comment, repost with comment, like, repost, save, delete a post, direct message, invite page followers, page post, connect, answer invitations |
| <img src="docs/images/sites/instagram.svg" alt="" width="24" height="24"> | [Instagram](docs/site-actions.md#instagram) | feeds, posts and comments, profiles, message inbox, conversations, notifications, saved items, search | direct message, like, save, comment, follow people |
| <img src="docs/images/sites/threads.svg" alt="" width="24" height="24"> | [Threads](docs/site-actions.md#threads) | feeds, posts and comments, profiles, search, notifications | post, comment, like, follow people |
| <img src="docs/images/sites/tiktok.svg" alt="" width="24" height="24"> | [TikTok](docs/site-actions.md#tiktok) | feeds, posts and comments, profiles, search, notifications | None |
| <img src="docs/images/sites/bluesky.svg" alt="" width="24" height="24"> | [Bluesky](docs/site-actions.md#bluesky) | feeds, posts and comments, profiles, search, notifications, message inbox, conversations | post, thread, like, repost, follow people, delete a post, direct message |
| <img src="docs/images/sites/reddit.svg" alt="" width="24" height="24"> | [Reddit](docs/site-actions.md#reddit) | feeds, posts and comments, profiles, search, notifications, saved items, message inbox, conversations | post, comment, upvote, downvote, save, follow people, direct message |
| <img src="docs/images/sites/hackernews.svg" alt="" width="24" height="24"> | [Hacker News](docs/site-actions.md#hacker-news) | feeds, posts and comments, profiles, search, notifications, saved items | comment, upvote, favorite, post |
| <img src="docs/images/sites/substack.svg" alt="" width="24" height="24"> | [Substack](docs/site-actions.md#substack) | feeds, saved items, posts and comments, profiles, search, notifications, unread count, subscriptions | note, like, save |
| <img src="docs/images/sites/telegram.svg" alt="" width="24" height="24"> | [Telegram](docs/site-actions.md#telegram) | message inbox, conversations | direct message |
| <img src="docs/images/sites/whatsapp.svg" alt="" width="24" height="24"> | [WhatsApp](docs/site-actions.md#whatsapp) | message inbox, conversations | direct message |
| <img src="docs/images/sites/ahrefs.svg" alt="" width="24" height="24"> | [Ahrefs](docs/site-actions.md#ahrefs) | keyword overview, site overview, backlinks, referring domains, organic keywords, top pages, competitors, keyword ideas, SERP overview, Rank Tracker, Site Audit issues | None |
| <img src="docs/images/sites/google-search-console.svg" alt="" width="24" height="24"> | [Google Search Console](docs/site-actions.md#google-search-console) | search queries | None |
<!-- site-actions:end -->

The [site action catalog](docs/site-actions.md) lists every action with what it reads or changes. Run `vapor-browser op list --domain <site>` to see the installed versions, and `op inspect <id>` for an action's parameters.

### Read a page as JSON

Pass the profile that holds the sign-in. A read returns structured items. It never posts, likes, follows, or sends, though opening some pages leaves a trace on the site, listed below.

```bash
vapor-browser op run x.timeline.read@1 --profile x --params '{"feed":"both","maxItems":25}'
vapor-browser op run hn.feed.read@1 --profile hn --params '{"tab":"news","maxItems":30}'
vapor-browser op run telegram.dm.inbox.read@1 --profile telegram --params '{"maxItems":20}'
```

### Write after the person approves

A write takes two commands, so the person sees the change before it happens.

1. `op prepare` opens the site, checks who is signed in, finds the target, and returns a plan that names the signed-in user, the target, and the text. The plan expires after 15 minutes.
2. `op confirm <planId>` shows that plan for review in the Browser window. After the person approves, Browser checks the signed-in user and the site again before it writes, then reads the site back.

```bash
vapor-browser op prepare hn.comment.create@1 --profile hn --params '{"id":"8863","text":"Thanks for the write-up."}'
vapor-browser op confirm <planId>
```

The result is `applied`, `absent`, or `unknown`. Browser never retries a write on its own. For `unknown`, check the site, then record what you found with `op confirm <planId> --reconcile applied` or `--reconcile absent`. If the person approved the plan in your chat instead, pass `--no-prompt` to skip the window.

### What the site sees

Each action works through the site's own pages, the way you would. Opening an Instagram thread marks it seen, and a Telegram or WhatsApp send marks the chat read. A TikTok feed read plays videos, which TikTok counts as views. Reading notifications can clear the badge. [The catalog](docs/site-actions.md#what-the-site-sees) lists the known traces.

Browser runs one action at a time per site and profile, waits at least two seconds between actions, and backs off after errors or rate limits. A read that reaches a sign-in page returns `needs_sign_in`. Hand the tab to the person with `login` or `show` to sign in or pass a security check. Vapor Browser filters sensitive fields from receipts and captured packages. Each site's terms of service apply to automated use of your sign-in.

### Add or repair an action

On a site without Direct mode, your agent works through the page itself. To add a Direct mode read for that site, run `op capture <tabId> --as <id> --out <dir>` on a page you open. Then run `op test` and `op install --dir <dir>`.

Each package directory holds `manifest.json`, `project.js`, and `fixtures.json`. Run `op test` to check the installed packages against their offline fixtures, and `op install --dir <directory>` to add your own. When a site changes its page, [test a local repair](docs/site-capabilities-and-platforms.md#repair-a-read) against the bundled examples and a new case that reproduces the failure. Run `op health --profile <name>` before retrying a failed read, and wait for `retryAfterMs` to reach zero.

For feeds that render rows only while they scroll into view, `vapor-browser scroll <tabId> --count 4 --pages 1.2 --count-selector '<css>'` scrolls a hidden tab until enough rows mount. [How site actions work](docs/site-capabilities-and-platforms.md) covers read paths, write checks, and the rate limits in detail.

Product names and logos belong to their owners and identify the sites these actions work with. Their use does not imply endorsement. [Logo sources](docs/images/sites/LICENSES.txt).

## Connect an agent

Terminal agents with shell access (Claude Code, Codex, OpenCode, and Antigravity) can call `vapor-browser` directly using [`skills/vapor-browser/SKILL.md`](skills/vapor-browser/SKILL.md) (`vapor-browser skill`).

`vapor-browser mcp-config` prints setup instructions without editing your configuration. Omit `--agent` to print all configurations. With `--json`, you get one object with a `snippet` field for a named client or an array of objects for all clients.

| Agent | Config file | Command |
| --- | --- | --- |
| [Claude Code](https://code.claude.com/docs/en/mcp) | Run the printed command for local scope (only you in this project) or merge the JSON snippet into `.mcp.json` to share it with the project | `vapor-browser mcp-config --agent claude` |
| Codex CLI | `~/.codex/config.toml` | `vapor-browser mcp-config --agent codex` |
| [Antigravity](https://antigravity.google/docs/mcp/) | `~/.gemini/config/mcp_config.json` for all projects or `.agents/mcp_config.json` at the root of one workspace | `vapor-browser mcp-config --agent antigravity` |
| OpenCode | `opencode.json` | `vapor-browser mcp-config --agent opencode` |
| Cursor | `.cursor/mcp.json` | `vapor-browser mcp-config --agent cursor` |
| Windsurf | `~/.codeium/windsurf/mcp_config.json` | `vapor-browser mcp-config --agent windsurf` |
| Zed | `~/.config/zed/settings.json` | `vapor-browser mcp-config --agent zed` |
| Goose | `~/.config/goose/config.yaml` | `vapor-browser mcp-config --agent goose` |
| Generic HTTP | `mcp.json` | `vapor-browser mcp-config --agent generic --url http://127.0.0.1:7846` |

For local stdio MCP, set the command to `vapor-browser` and the argument to `mcp`. This connects to the running daemon. Add `--standalone` for an isolated in-process instance.

The Homebrew cask provides `vapor-browser`. If your client accepts only a command, [install without Homebrew](#install-without-homebrew) and use `vapor-browser-mcp` with no arguments. The installer puts this launcher beside `vapor-browser`.

The [Glama MCP directory](https://glama.ai/mcp/servers/vaportown/vapor-browser) lists the server's tools and its quality score.

[![Vapor Browser MCP server on Glama](https://glama.ai/mcp/servers/vaportown/vapor-browser/badges/card.svg)](https://glama.ai/mcp/servers/vaportown/vapor-browser)

`scripts/install.sh` also runs `vapor-browser setup-agents`, which adds Vapor Browser rules and `SKILL.md` to each harness it finds:

- Claude Code uses `CLAUDE.md` and `skills/vapor-browser/SKILL.md` in `$CLAUDE_CONFIG_DIR` (default `~/.claude`).
- Codex uses `AGENTS.md` and `skills/vapor-browser/SKILL.md` in `$CODEX_HOME` (default `~/.codex`).
- Antigravity uses `~/.gemini/config/rules/vapor-browser.md` and `~/.gemini/config/skills/vapor-browser/SKILL.md`.

Pass `--no-agent-rules` to the installer to skip this step. Preview changes with `vapor-browser setup-agents --dry-run`. Run `vapor-browser setup-agents --uninstall` to remove managed rules and skills.

Keep personal instructions outside the Vapor Browser markers. Setup skips Antigravity if its dedicated rule file contains other instructions. It replaces or removes a skill only if its contents match a copy shipped by Vapor Browser. Uninstall leaves linked skill files and linked Antigravity rule files in place.

## Local daemon endpoints and request checks

`vapor-browser serve` listens on `127.0.0.1:7846`:

- `POST /mcp`: MCP over Streamable HTTP (JSON-RPC 2.0)
- `POST /rpc`: JSON-RPC endpoint used by the CLI
- `GET /health`: readiness probe
- `GET /v1/features` reports the running version, protocol range, update mode, pending update, and open tab count (`liveSessions`).
- `GET /profiles`: list of persisted profile names

The daemon protects visible tabs, tabs you minimized, tabs in an active handoff, and tabs running a command. At the default limit of 16 tabs, opening another tab closes the least recently used unprotected tab. If every tab is protected, the new tab won’t open.

Every minute, the daemon closes unprotected tabs idle for at least 30 minutes. A macOS memory warning uses the same timeout. Critical memory pressure can close any unprotected tab, even one you used moments ago.

Change the limits with `--max-tabs` and `--idle-ttl`. Setting `--idle-ttl 0` disables timed cleanup and cleanup on memory warnings. The tab limit and critical memory pressure remain in effect. Set the address for `serve` with `--listen <host:port>` or `VAPOR_BROWSER_URL`.

### Local request checks

Because requests operate signed-in profiles, the HTTP server checks request headers before reading any body:

- **Browser origins are rejected.** Any request carrying an `Origin` header or CORS preflight is refused, and no CORS headers are emitted. A web page open in Safari or Chrome on the same Mac cannot drive your profiles (`--allow-origin http://localhost:6274` allows one explicit origin).
- **DNS rebinding is rejected.** `Host` must match a loopback name, the configured `--listen` address, or an explicit `--allow-host <name>`.
- **Non-loopback listeners require bearer auth.** Binding outside loopback requires `--auth-token-file <path>` (`chmod 600`) or `VAPOR_BROWSER_SERVE_TOKEN` (unless `--allow-unauthenticated` is passed on a trusted network).
- **Main-frame navigation is restricted to `http:` and `https:`.** Web pages cannot redirect or `window.open` a tab to `file:`, `data:`, or `javascript:` URLs.

### Remote access from Linux or cloud VMs

Forward port `7846` over [Rex](https://www.superlogical.com/rex), Superlogical's programmable terminal, or SSH:

```bash
rex forward 7846:127.0.0.1:7846     # or: ssh -N -L 7846:127.0.0.1:7846 you@your-mac
export VAPOR_BROWSER_URL=http://127.0.0.1:7846
```

Over Tailscale, bind to your tailnet address with a `0600` bearer token file:

```bash
mkdir -p ~/.config/vapor-browser
(umask 077; openssl rand -hex 24 > ~/.config/vapor-browser/token)
vapor-browser serve --listen <tailscale-ip>:7846 --auth-token-file ~/.config/vapor-browser/token
```

Configure remote MCP clients with `http://<tailscale-ip>:7846/mcp` and `Authorization: Bearer <token>`, or set `VAPOR_BROWSER_URL` and `VAPOR_BROWSER_TOKEN` for the CLI (add `--allow-host <name>` when using MagicDNS).

## Commands

Every tab, history, and workflow command is available on the CLI and over MCP. Vapor Browser exposes 36 MCP tools across `vapor-browser mcp` stdio and `POST /mcp` Streamable HTTP:

| CLI subcommand | MCP tool | Description | Key flags and parameters |
| --- | --- | --- | --- |
| `profiles` | `browser_profiles` | List named profiles, open tab counts, and icon names. | None |
| `profile-icon github auto` | `browser_profile_icon` | Restore the automatic local icon or choose a symbol from `profiles`. Using `favicon:example.com` sends the domain to Google. | `profile`, `icon` |
| `history sessions` | `browser_sessions` | List recent sessions in one agent profile or read the visits in a session. | `--profile <name>`, `--session <id>`, `--limit N`, `--offset N` |
| `tabs` | `browser_tabs` | List open browser tabs, optionally filtered by profile. | `--profile <name>` |
| `open` | `browser_open` | Open a new tab bound to a persistent profile or a non-persistent store, with optional session and task tags. | `[url]`, `--profile <name>`, `--ephemeral`, `--agent-session <id>`, `--reason <text>` |
| `navigate` | `browser_navigate` | Navigate an open tab, incrementing its snapshot epoch and invalidating prior refs. | `<tabId> <url>` |
| `wait` | `browser_wait` | Wait for a CSS selector or visible text before taking a snapshot. | `<tabId>`, `--selector`, `--text`, `--timeout` |
| `snapshot` | `browser_snapshot` | Capture a compact interactive element tree (`@e1`, `@e2`, ...) and current epoch. | `<tabId>`, `--selector`, `--max-elements`, `--out`, `--json` |
| `click` | `browser_click` | Click a ref at its snapshot epoch or click viewport coordinates. Add pointer events for a visible custom control. | `<tabId> <@eN> --epoch <N>` or `--xy <x> <y>`, optional `--pointer` |
| `type` | `browser_type` | Type text into an input or textbox ref at an exact epoch, optionally submitting. | `<tabId> <@eN> <text> --epoch <N>`, `--submit` |
| `press` | `browser_press` | Dispatch a keyboard key press (`Enter`, `Escape`, `Tab`). | `<tabId> <key>` |
| `scroll` | `browser_scroll` | Scroll a tab or container while pumping animation frames for offscreen virtualized feeds. | `<tabId>`, `--direction`, `--pages`, `--count`, `--selector`, `--count-selector`, `--settle-ms` |
| `back` / `reload` | `browser_back` / `browser_reload` | Navigate back in tab history or reload the current page. | `<tabId>` |
| `logs` | `browser_logs` | Read captured console warnings, errors, and page or network failures. | `<tabId>`, `--clear` |
| `eval` | `browser_eval` | Evaluate a JavaScript expression inside a tab and return its JSON result. | `<tabId> <expression>` |
| `screenshot` | `browser_screenshot` | Capture a PNG screenshot, optionally annotated with `@eN` reference badges. | `<tabId>`, `--annotate`, `--out <file>` |
| `close` | `browser_close` | Close an open tab and release its WebKit view. | `<tabId>` |
| `show` | `browser_show_window` | Show a tab's native window for sign-in, 2FA, or review when presence allows, or hide agent windows. | `<tabId>`, `--wait`, `--timeout <secs>`, `--message <text>`, `--now`, `--hide` |
| `handoff wait` | `browser_await_handoff` | Wait for the person to finish a shown window in short polls. Returns `needsYou` at the timeout. | `<tabId>`, `--timeout <secs>` |
| `presence` | `browser_presence` | Report whether the person is away, idle, typing, watching video, or on a call, with the readings. | `--json` |
| `windows` | `browser_windows` | List agent windows that are visible, minimized, or waiting to be shown. | none |
| `handoff request` / `status` | `browser_request_handoff` / `browser_handoff_status` | Start a reconnectable persistent-profile handoff and poll its durable status. | `<tabId> --message <text>` / `<request-id>` |
| `pick` | `browser_pick` | Ask the person to point to an element on this Mac. Wait for a confirmed selector or cancellation. | `<tabId> --message <question>` |
| `context` | `browser_context` | Find the live tabs for this Vapor session or resolve a reference from a prompt. Use the local CLI or stdio from the session. | `[id]` |
| `history search` | `browser_history_search` | Search local full-text and semantic browsing history for a profile or desktop store. | `<query>`, `--profile <name>`, `--desktop`, `--limit <N>`, `--offset <N>` |
| `read` | `browser_read` | Return matching table rows, a total, and a keyed receipt. | `--json <object>` |
| `teach` | `browser_teach` | Record a demonstrated UI workflow of clicks and text edits in an open tab. | `<tabId> --as <name>` |
| `capabilities` | `browser_capabilities` | List demonstrated workflows matching an open tab and their named string inputs. | `<tabId>` |
| `run` | `browser_run` | Replay a demonstrated workflow with named string inputs and interactive step review. | `<tabId> <name>`, `--json <object>` |
| `op list` | `browser_op_list` | List built-in and user-installed versioned site capabilities. | `--domain <prefix>`, `--archetype <prefix>` |
| `op health` | `browser_op_health` | Read success rates, failures, and cooldowns by operation and revision. | `--profile <name>` |
| `op run` | `browser_op_run` | Execute a read capability across the 4-rung ladder with keyed SQLite receipt replay. | `<id> --profile <name>`, `--tab`, `--key`, `--subject`, `--params`, `--attach`, `--max-rung`, `--recover` |
| `op prepare` | `browser_op_prepare` | Prepare a two-phase confirmed write plan after checking preflight guards, viewer subject parity, and write fences. | `<id> --profile <name>`, `--tab`, `--key`, `--subject`, `--params`, `--attach` |
| `op test` | `browser_op_test` | Grade capability fixtures offline in the isolated QuickJS sandbox. | `[<id>]`, `--dir <path>` |

Additional CLI utilities include `op inspect <id>`, `op export <id> --out <new-directory> [--bundled]`, `op repair <directory> --base <revision>`, `op restore <id> --base <revision>`, `op capture <tabId> --as <id> --out <dir>`, `op install --dir <path>`, `op confirm <planId> [--cancel] [--no-prompt] [--reconcile applied|absent]`, `teach <tabId> --as <id> --capture-network --out <dir>`, `health`, `profiles`, `login <profile> [url] [--message <text>]`, `service install|uninstall|status`, `serve [--listen <host:port>] [--max-tabs N] [--idle-ttl <dur>] [--auth-token-file <path>] [--allow-host <names>] [--allow-origin <origins>]`, `skill`, `mcp-config`, `check-updates`, and `telemetry status|enable|disable|reset`.

## Large snapshots and logs

<!-- claim[browser.output] -->
For snapshots and logs over 256 KiB, the CLI and the two stdio tools (`browser_snapshot` and `browser_logs`) return a preview of up to 16 KiB. They save the complete output in a private temporary file when storage permits. These files can contain page text or console data and can outlive the tab.

<!-- claim[browser.output-json] -->
`snapshot --json` and `logs` return the original object or array through 262,144 bytes of formatted JSON. Above that limit, look for `truncated: true`, `totalBytes`, `preview`, and `spillPath`. Read the file to parse the full result. If saving fails, the CLI exits with status 1 and returns `error` in place of `spillPath`.

<!-- watch[browser.output-json] -->
Use `--out` to choose a file for the entire snapshot. With `--json` the CLI prints its `path` and `totalBytes`. If the text summary would exceed the limit, the CLI prints the path and file size. Read and save logs before using `--clear`. The daemon clears the buffer before the CLI writes the file.

<!-- watch[browser.output-json] -->
```bash
vapor-browser snapshot tab_1 --json --out snapshot.json
vapor-browser logs tab_1
```

## Updates

With automatic updates enabled, Sparkle downloads a signed update for the standalone `VaporBrowser.app` in the background. You can open the app from Finder without installing the service. The app and login service check every 15 seconds for open tabs, requests in flight, and visible or minimized windows. Installation waits for a minute of idle checks. A check that finds activity resets the timer. A tab left open can delay installation indefinitely. If you opened the app from Finder and chose **Connect agents**, quit the app to end that connection and install the download. Sparkle relaunches the app after an idle update. If you installed the service, `launchd` keeps it running. A service started without `launchd` downloads updates and installs them on exit to preserve your launch options.

This example shows the update status from Vapor Browser 0.8.0. Your versions depend on the installed app and the running service.

```console
$ vapor-browser check-updates
vapor-browser v0.8.0 (build 16)
Appcast feed: https://github.com/vaportown/vapor-browser/releases/latest/download/appcast.xml
Automatic updates: enabled via Sparkle 2 in daemon mode (`vapor-browser serve`); downloaded silently and installed when the daemon is idle.
Running service: v0.8.0
Service updates: auto
```

The first line identifies the CLI. **Running service** shows the version at the installed service address. A standalone CLI can reach the helper bundled with Vapor for Mac. Waiting for an idle update won’t switch installations. If the service reports a pending version, look for **Service update waiting to install**. If only the health check succeeds, the CLI shows **update status unavailable**.

When an installer replaces the app on disk, the running service restarts into it under the same rule if `launchd` manages the service. It never restarts while a tab is open or a command is running. `GET /v1/features` reports the waiting version in `updatePending.version`. If no update is pending, `updatePending` is `null`. The `liveSessions` count tells you how many tabs are open.

Turn updates off with any of these:

| Setting | Effect |
| --- | --- |
| `[update] mode = "off"` in `~/.config/vapor/config.toml` | No update checks or installs |
| `[update] mode = "notify"` in the same file | Checks once a day and logs what is available; never downloads or installs |
| `VAPOR_DISABLE_UPDATES=1` | No update checks or installs |
| `VAPOR_DISABLE_AUTOUPDATE=1` | No background checks (the service makes no other kind) |
| `CI` set | No background checks |

Environment variables apply only to the process that has them. The background service is started by `launchd` and does not see variables set in your shell, so use `config.toml` to change the service, then restart it with `vapor-browser service install`. `vapor-browser check-updates` prints the mode the running service uses.

A copy bundled inside another app, such as `Vapor.app/Contents/Helpers/VaporBrowser.app`, never updates itself: the parent app updates it, which keeps its code signature valid.

## Telemetry

Official releases send anonymous usage counts to `https://vapor.town/t/batch`, which strips IP addresses and forwards them to PostHog. They help decide what to fix next. The first time you run `vapor-browser` in a terminal it prints a notice; the app shows the notice under the address field until you dismiss it. Nothing is sent before you have seen it.

What is sent, with an anonymous install ID:

| Event | Properties |
| --- | --- |
| `install_first_run`, `app_daily_active` | None beyond the common ones |
| `command_run` | Subcommand name from a fixed list (`open`, `snapshot`, `click`, and so on), exit class, and a duration bucket such as `1-10s` |
| `feature_used` | One of `login_handoff`, `handoff_started`, `handoff_done`, `handoff_cancelled`, `screenshot`, `snapshot`, `teach_workflow`, `run_workflow`, `history_search`, `mcp_bridge`, and `desktop_browser` |
| `update_checked`, `update_applied` | Result (`current`, `available`, or `error`), versions, and install method |
| `$exception` | Crash type, signal, the exception's constant format string, and module names with offsets, read from macOS crash diagnostics on the next launch |

Vapor Browser counts a handoff when a session requests it, then records whether you returned control or cancelled. Private tabs and workflow reviews skip these three events. Polls and retries do not add counts.

After you see the notice, Vapor Browser checks `https://vapor.town/t/config` for a reporting pause while your settings allow reporting. The request carries no install ID. A failed check keeps the last setting.

Vapor Browser reports `unknown` when it cannot tell how you installed the app. It counts an update when a stable release starts above the highest version seen under the same install ID. A reset starts a new comparison.

Every event also carries the app version, build, channel, macOS major and minor version, CPU architecture, and install method. Vapor Browser never sends URLs, page titles or content, selectors, element refs, profile names, typed text, file paths, or command arguments. Crash reports never include the composed exception message or termination reason; every URL and file path is replaced with `[url]` or `[path]`, email addresses, tokens, keys, and passwords are removed, and the text is cut to 1 KB.

```bash
vapor-browser telemetry status    # effective state and why
vapor-browser telemetry disable   # stop sending and delete unsent events
vapor-browser telemetry enable    # start again with a new install ID
vapor-browser telemetry reset     # new install ID
```

The setting lives in `~/.config/vapor/telemetry.json` and is shared with the `vapor` CLI and Vapor.app, so turning it off in one turns it off in all, including the background service. If that file cannot be read, telemetry stays off until `vapor-browser telemetry enable`. `VAPOR_TELEMETRY_DISABLED=1`, `DO_NOT_TRACK=1`, and `CI` turn it off for the process that has them, not for the service `launchd` runs; `telemetry disable` and the managed preference `defaults write town.vapor DisableTelemetry -bool true` cover every process. `VAPOR_TELEMETRY_DEBUG=1` prints each event to stderr and sends nothing. Builds from source, forks, and debug builds never send.

## Troubleshoot a handoff

Run `vapor-browser check-updates` to compare the CLI and service versions. When you open a request from a remote Rex pane, look on the Mac running Browser. If the request changed, select the current one in Vapor. A step that asks you to pick an element ends with **Send selection** after you review the element.

If the [public example](#quickstart) fails, [open a Browser issue](https://github.com/vaportown/vapor-browser/issues/new) with both versions, your macOS version, and the step that failed. Leave out private URLs, page contents, cookies, and login details.

<a id="verification--architecture"></a>
## Verification & architecture

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/architecture-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/diagrams/architecture-light.svg" />
    <img alt="MCP clients use standard I/O or HTTP for snapshots and sign-in handoffs. WebKit gives work and staging separate persistent stores and each ephemeral tab a temporary store." src="docs/diagrams/architecture-dark.svg" width="100%" />
  </picture>
</p>

`BrowserSessionLedger` is specified in TLA+ ([`specs/BrowserSession.tla`](specs/BrowserSession.tla)) and verified with TLC model checking and deterministic simulation testing (DST):

| Verification layer | Artifact / suite | Guarantee |
| --- | --- | --- |
| **TLA+ safety** | `ProfileIsolation` / `ProfileIsolationStep` | A tab's bound profile never changes once opened; open and closed tab sets stay disjoint. |
| **TLA+ safety** | `MonotonicEpoch` | A tab's snapshot epoch strictly increases on every `Navigate` and `Snapshot` and never regresses. |
| **TLA+ safety** | `NoStaleRefAction` | `ActOnRef` succeeds if and only if the tab is open, `expectedEpoch` equals `tabEpoch`, and the ref exists in the latest snapshot. |
| **TLA+ safety** | `ClosedTabImmutable` | Closed tabs hold no active refs and reject all subsequent navigation, snapshots, and actions. |
| **TLA+ workflow model** | [`specs/EngramExecution.tla`](specs/EngramExecution.tla) | Models demonstrated-workflow replay (`teach` and `run`) across three concurrent plans sharing accounts and capabilities. Verifies approval scope and expiry at dispatch, at-most-once step execution per plan, and readback reconciliation (`needsReview`) after an interrupted run. |
| **100-seed DST** | `Tests/VaporBrowserCoreTests/SimulationTests.swift` | Runs 100 SplitMix64 seeds × 150 steps, asserting invariants after every transition and validating exported JSONL traces with `specs/validate_trace.py`. |

Run the formal checks and trace validator locally:

```bash
bash specs/check.sh
python3 specs/validate_trace.py path/to/trace.jsonl
```

## Documentation

- [`skills/vapor-browser/SKILL.md`](skills/vapor-browser/SKILL.md): agent CLI skill and workflow instructions for Claude Code, Codex, and Antigravity.
- [`docs/site-actions.md`](docs/site-actions.md): every bundled site action by site, with what it reads or changes.
- [`docs/site-capabilities-and-platforms.md`](docs/site-capabilities-and-platforms.md): multi-site capability package scaling, network capture compiler, and cross-platform engine design for macOS, Linux, and Windows.
- [`docs/remote-view-qualification.md`](docs/remote-view-qualification.md): WebKit snapshot capture measurements and H.264 frame budgets on GitHub hosted macOS runners.
- [`docs/diagrams/README.md`](docs/diagrams/README.md): instructions to regenerate light and dark architecture SVGs via `vapor-diagrams`.
- [Connect the CLI or MCP](https://vapor.town/docs/vapor-browser#commands) and [choose a Vapor tool](https://vapor.town/docs).
- [Try a handoff](https://vapor.town/browser#example) and [choose a profile](https://vapor.town/browser#profile).

## FAQ

### How do I give Claude Code a browser without exposing my personal Chrome profile?

Install Vapor Browser and sign in once inside a named profile (`vapor-browser login work https://your-site.example`). Claude Code then drives tabs in that isolated WebKit profile. Your personal Safari and Chrome cookies stay separate.

Use the `vapor-browser` CLI skill or run `vapor-browser mcp-config --agent claude` for MCP instructions. Choose the printed command for your own use in this project or merge the snippet into `.mcp.json` to share the setup.

### What makes Vapor Browser different from a headless AI agent browser or Playwright MCP?

Headless browsers start unauthenticated or lock one persistent Chrome profile to a single process. Vapor Browser keeps persistent macOS WebKit profiles that multiple agents (Claude Code, Codex, Antigravity, Cursor, and Windsurf) share concurrently in separate tabs, with native window handoffs (`show --wait` and `handoff request`) whenever a site requires 2FA, a password, or a CAPTCHA.

### Does Vapor Browser work as a browser automation MCP server?

Yes. Vapor Browser exposes 36 MCP tools over both local stdio (`vapor-browser mcp`) and Streamable HTTP (`POST http://127.0.0.1:7846/mcp`), including `browser_open`, `browser_snapshot`, `browser_click`, `browser_type`, `browser_scroll`, `browser_screenshot`, `browser_op_list`, `browser_op_run`, `browser_teach`, `browser_run`, and `browser_request_handoff`. Run `vapor-browser mcp-config` to generate ready-to-paste client configs.

### How does snapshot-epoch clicking prevent stale agent clicks?

Every `snapshot` assigns numbered refs (`@e1`, `@e2`) and increments the tab's monotonic `--epoch` version. `click` and `type` require that exact `--epoch` and fail closed if the page navigated or re-rendered, forcing the agent to re-snapshot instead of clicking the wrong button.

## Development

```bash
bash scripts/verify-repo.sh
swift build --disable-sandbox -Xswiftc -warnings-as-errors
swift test
bash specs/check.sh
bash scripts/render-marketing.sh   # regenerate docs/images/handoff-*.png from the shipping window code
```

See [`AGENTS.md`](AGENTS.md) for AppKit 120 Hz UI rules, `RequestAdmission` invariants, `vlint` visual journeys, and automated Sparkle release rules.

## License

[FSL-1.1-MIT](LICENSE) (Functional Source License, MIT future license). You may use, modify, and redistribute Vapor Browser for any purpose other than a competing commercial product or service. Each release converts to MIT two years after publication.
