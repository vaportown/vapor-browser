# Changelog

All notable changes to Vapor Browser are documented in this file.

## 0.18.2

- If a request starts between a site check and a scroll, Browser waits for the response within the same five-second limit. A successful response lets the scroll proceed once. A rate limit stops the scroll and preserves the site's wait time.
- A read that stops because a request is pending reports `pending_site_request`. Check the wait time with `vapor-browser op health --profile <name>`. Add `--recover` to the original read command with its key to retrieve the outcome without repeating the read.

## 0.18.1

- With `type --submit` and `browser_type`, Browser can stop a form submission when the page changes the typed value before WebKit sends it. If Browser cannot confirm what happened, check the page before retrying.
- Before a site operation or capture scrolls, Browser waits up to five seconds for pending requests it detected on the site. A rate limit or an unfinished request stops the scroll.

## 0.18.0

- **System profiles** and `vapor-browser profiles` show a Vapor login after you first use its browser profile.
- When you remove a login, its profile disappears after the last tab closes. Adding the same login ID again brings back the profile with its site data.
- If Browser can’t read Vapor’s local login list, you can see all saved profiles.

## 0.17.0

- Find site profiles by their favicons in the sidebar. **Automatic** uses that profile’s local cache, bundled logos, and meaningful symbols or initials. It keeps your manual choices.
- Name a new profile after its site or hostname. The agent instructions use this convention and leave the icon on **Automatic**.
- Look for the stars and curved horizon from vapor.town on the Vapor Browser app icon.

## 0.16.8

- Pass an empty string to `browser_type` to clear a text field. Submit only when you mean to send the empty value.
- With `type --submit` or `browser_type`, Browser sends Enter and leaves submission to the page when a form has another text field and no submit button.
- Browser stops before Enter if the field drops a line break or a page cuts text short. Text areas keep line breaks.
- If the page changes the entry as it sends the form or the reply goes missing, check the page before retrying. It may have sent the data.

## 0.16.7

- If a page handles a form event before `type --submit` or `browser_type` can confirm it, Browser stops. Check the page before you retry. The page may have sent the data.
- Browser stops before Enter if an input handler changes a number, slider position, color, date, or time. Equivalent numbers such as `2.50` and `2.5` work.

## 0.16.6

- `type --submit` and `browser_type` can press Send when typing enables the form’s original button. If the page adds or replaces the default button, changes its destination, or leaves it disabled at the next check, Browser stops. Check the page before trying again.

## 0.16.5

- `type --submit` and `browser_type` use the form’s default button. If that button opens a preview, Browser sends the form to the preview with the button’s name and value. A click handler can cancel the submission.
- Browser stops if a page builds data for another form while you type or press Enter. A page can do this to read the data or to send it. Check the page before trying again.

## 0.16.4

- `type --submit` and `browser_type` stop before a second submission when the page builds form data. A page can also build that data to read a field. Check the page before trying again.
- If the page clears or replaces a field after Enter, the reply tells you that Browser sent the key. A page that cancels the key press can handle its release on the same field.

## 0.16.3

- `type --submit` and `browser_type` skip the fallback when the page cancels Enter or fires a submit event during typing. Check the page for confirmation after a submit event.
- Rejected numbers, ranges, colors, and option values leave the previous value in place. If the page replaces the field, take another snapshot before typing.
- An unnamed field can handle Enter. Vapor Browser skips the automatic submission that would omit its value.

## 0.16.2

- Site operations fail less often with “The transform exceeded its resource budget” when your Mac is busy. The limit of 200 ms, or 500 ms for an input over 256 KB, counts the processor time a transform uses. A transform still stops after two seconds.

## 0.16.1

- Resume a paused workflow in the original tab. If you switch tabs or reload the page, Vapor Browser asks before ending the run. Starting again requires separate confirmation.

## 0.16.0

- Use `click --pointer` or set `pointer` to `true` over MCP for charts and custom controls that respond to pointer movement. Events stay inside the page. Check the result before taking another action.

## 0.15.6

- Search large browsing histories faster. When your Mac can match pages by meaning, Vapor Browser looks up nearby matches directly in the index.

## 0.15.5

- Leave out `--submit` to type without sending a form. The CLI rejects `--submit false` and other ambiguous arguments before typing. The MCP tool accepts only a Boolean for `submit`.

## 0.15.4

- With usage reporting on, Vapor Browser counts when a session requests a handoff and whether you return control or cancel. These counts exclude private tabs and workflow reviews.
- Vapor Browser retries usage reports after a service outage with the same event IDs. Run `vapor-browser telemetry disable` to stop reporting and delete unsent events.
- Vapor Browser checks the reporting switch at vapor.town only after the notice appears and local settings permit reporting.
- Update counts exclude rollbacks and comparisons across install IDs. Copies without an installer record report an unknown install method.

## 0.15.3

- Open Vapor Browser from Finder to get automatic updates without installing a login item. Updates wait for windows, tabs, and temporary agent connections to close. A service started without `launchd` installs the download on exit.
- Run `vapor-browser check-updates` through the installed command to see the app’s Sparkle feed and the running service’s update status.

## 0.15.2

- A misspelled tab option or invalid profile name returns an error before Vapor Browser lists or opens tabs. Omit the profile filter to list all visible tabs.

## 0.15.1

- When another handoff starts in the same tab, the CLI and MCP tell the earlier waiter that its request ended. The replacement keeps its own result, page title, and URL.

## 0.15.0

- Choose a profile icon in the sidebar, with `profile-icon work chart`, or with `browser_profile_icon`. Choose a site icon to send that domain to Google once.
- Find Claude, Codex, and Antigravity profiles under System profiles. Tabs show site icons. A raised hand marks a request for you.
- Read the site address above the page. After you return control, choose Hide to put the page away.

## 0.14.1

- The CLI and MCP reject clicks that mix a snapshot reference or epoch with viewport coordinates. Use `click tab_1 @e1 --epoch 3` or `click tab_1 --xy 120 240`.

## 0.14.0

- Switch between profiles, handoffs, history, and settings in one window. Use ⌘T for a new tab, ⌘W to close it, and ⌥⌘S to toggle the sidebar.
- Open the downloaded app and choose **Connect agents** to start a local connection. Quitting ends that connection. Agent commands can start the background service separately. You can use the app without installing a login item or changing agent instructions.
- Agents can list named profiles with `browser_profiles` and browse one profile’s sessions with `browser_sessions` or `vapor-browser history sessions --profile work`. The agent guide uses the installed action catalog in place of a list of examples.

## 0.13.31

- `ahrefs.keywords.serp@1` reads a results page that shows ads. Ahrefs lists the top and bottom ad blocks at position 0, and the page table adds rows such as "2 Top ads" and "3 Sitelinks". The read skips those rows and returns the ranked results. Any other unranked row still fails the read.
- Before a read or a write preparation asks the person to sign in, Browser waits 1.5 seconds and probes the page again. Reads and write preparations go ahead only when that second probe finds a signed-in page on an allowed origin. A sign-in form seen for a moment during loading no longer pauses reads on that site. A page that stays signed out, or moves to another origin, hands off as before.

## 0.13.30

- The agent skill calls the built-in site actions Direct mode and lists all 13 sites, including TikTok, Telegram, and WhatsApp. On any other site it points the agent to `snapshot`, `click`, and `type`.

## 0.13.29

- Read TikTok with `tiktok.feed.read@1`, `tiktok.post.read@1`, `tiktok.profile.read@1`, `tiktok.search.read@1`, and `tiktok.notifications.read@1`. Feeds, search, and profile videos come from the responses the page requests. A post and a profile header come from the data TikTok embeds in the page, and comments from the opened comment panel.
- A read manifest can name same-origin path prefixes of at least two whole segments in `ignoredRefusalPaths`, outside its tapped endpoints and entry paths. A 401 or 403 from those paths no longer stops the read, so TikTok's web messaging service, which refuses every request in Browser, cannot fail a signed-in TikTok read. A 429, a `Retry-After`, or a refusal from the read's own endpoints still stops it.
- Opening TikTok Activity shows the All tab first and may mark every notification read. Opening a feed or a post likely counts as a view, and a search may be added to TikTok search history. TikTok messages do not load in Browser, so there are no TikTok message reads.

## 0.13.28

- `telegram.dm.send@1` and `whatsapp.dm.send@1` send a direct message after preflight checks and the person's confirmation. Sending opens the chat, which marks its messages read. Preparation refuses a WhatsApp title that two chats share, a Telegram forum or community, and a chat with an unsent draft. Each step checks that the open chat is the confirmed one, and the read-back returns `unknown` for a pending clock or a second copy of the text. If a check stops the send after the text is typed, the read-back returns `absent` and says the text stays in that chat as a draft. The read-back returns `unknown` when a different person is signed in.
- A capability's `subjectProbe` can read the signed-in person's ID from page storage with `viewerIdStorageKey` and a one-group `viewerIdStoragePattern`.
- A `checked_click` step with `value: "press"` sends pointer and mouse down and up events before the click, for lists that open a row on mouse down.

## 0.13.27

- Act on Instagram with `instagram.post.engage@1` (like, unlike, save, unsave), `instagram.comment.create@1`, and `instagram.user.follow@1` (follow, unfollow). Read Instagram with `instagram.notifications.read@1`, `instagram.saved.read@1`, and `instagram.search.read@1`, which lists posts and reels for words or a hashtag.
- Act on Threads with `threads.post.create@1`, `threads.comment.create@1`, `threads.post.engage@1` (like, unlike), and `threads.user.follow@1`. Read Threads with `threads.search.read@1` (Top, Recent, or Profiles) and `threads.notifications.read@1`.
- Each new write names the signed-in viewer and the target in the confirmation, re-checks both before each click or fill, and reads the result back as applied, absent, or unknown.
- `instagram.dm.thread.read@1` no longer fails a thread with a participant whose name stands in place of an Instagram username. It keeps that participant by name, as the inbox read does.
- `instagram.dm.send@1` reports `absent` when Return did not send: the text stays in the composer and no new bubble appears after about six seconds.

## 0.13.26

- Write to Hacker News with `hn.comment.create@1`, `hn.post.engage@1`, and `hn.post.create@1`, and read favorites and upvoted items with `hn.saved.read@1`. Each write names the signed-in username and the target item in the confirmation, fills and clicks only inside the reply or submit form it checked, and reads the result back once.
- A comment reply is read back from the person's comments page, and a submitted story from their submissions page. Votes and favorites are read back from the item page.
- A reply checks up to five pages of the discussion for the same comment, and refuses a longer discussion. A story is refused when the person's recent submissions already hold one with the same title and link, or the same title as a text post.
- A "posting too fast" page, an expired form, or a closed item returns `absent` with a `reason`. A confirmation page, a page Browser does not recognize, or a result it cannot find returns `unknown`. A link submitted recently returns `absent` with reason `duplicate` and the existing story.
- Checked fills accept `input[type=url]` fields as well as text fields and text areas.

## 0.13.25

- `instagram.dm.send@1` reports a sent message as sent. Instagram renders each bubble as a `div[dir=auto]` inside a `span[dir=auto]`, and the read-back counted both as two matching messages, which returned `unknown`. It now counts only the outermost match.

## 0.13.24

- With vapord on this Mac, handoff windows and write reviews take a turn from vapord's attention line, so only one agent interrupts the person at a time.
- Browser asks `POST /v2/attention` on vapord's loopback listener with the local token. It shows the window the way vapord answers: `front`, `no_focus`, or `behind`.
- A write review takes an `approval` turn, and other windows take a `window` turn. A window waiting behind another agent reports `waitingForTurn`.
- Browser renews a turn every minute for at most 10 minutes, and releases it when the handoff ends or the window closes.
- `show --now` shows the window at once and takes the next turn, so other agents wait until it is done.
- Without vapord, with a vapord that has no attention line, or for 30 seconds after vapord fails to answer, Browser keeps its own presence rules.

## 0.13.23

- Read WhatsApp Web chats and conversations with `whatsapp.dm.inbox.read@1` and `whatsapp.dm.thread.read@1`. The inbox reads the chat list, the Unread filter, or the Archived list without opening a chat. The thread read opens only a chat that shows nothing unread, so it marks nothing read, closes the chat afterwards, and refuses a chat with unread messages. Both reads wait while the WhatsApp tab is visible or focused, and report QR sign-in, the app lock, and another WhatsApp Web window instead of reading.

## 0.13.22

- `instagram.dm.inbox.read@1` reads past the first 15 threads. It scrolls the thread list in steps of about five threads until it has `maxItems` threads or the list ends, then reads every page it loaded. While it scrolls, the hidden tab reports itself visible, because Instagram loads more threads only for a visible page. `hasMore` is false once the last page says the list ended. A participant whose name stands in place of an Instagram username, with spaces, no longer fails the whole read. The page fallback returns the list to its top before it reads the visible rows.
- Bluesky feed, post, and profile reads skip the network tap when signed in and read the page right away. A signed-in Bluesky page calls the person's PDS, which the tap does not read, so these reads used to wait six seconds for nothing. Signed out, they still read `public.api.bsky.app` and `api.bsky.app`. The search and notifications reads now always read the page: signed in they call the PDS, and signed out the page makes no such call. The `mentions` filter reads the Replies tab.
- Packages can describe these reads. A `scroll` step with `itemsPerScroll` (and `itemsOnLoad`) takes its wanted item count from `paramName` and stops early when the list stops growing at its end. `appearVisible` presents a hidden page as visible during a scroll. A scroll selector that names a list scrolls the first scrolling box inside it. `rung1.tapBodySubstrings` keeps only responses whose body contains one of the strings, and holds them between steps so other responses cannot push them out. `rung1.tapSignedOutOnly` skips the tap when the subject probe finds a signed-in viewer.

## 0.13.21

- Send direct messages on Bluesky, Instagram, and Reddit with `bluesky.dm.send@1`, `instagram.dm.send@1`, and `reddit.dm.send@1`. Each send asks the person to confirm the named recipient, then reads the message back. Bluesky sends to a conversation or to a handle, starting a conversation from the profile when none exists. Instagram sends to a thread or from a profile. Reddit sends in an existing direct chat, by threadId or by username.
- Bluesky and Reddit fill and click only inside the one visible conversation, with checked steps that recheck the signed-in person and the conversation at the moment of each action. Reddit reaches its composer through open shadow roots.
- Bluesky and Reddit refuse a message you sent to the same conversation in the last 10 minutes. An Instagram send counts as sent only when exactly one matching message is visible and none was visible before the fill.
- A failure marker alone never reports a send as absent, since it can belong to an earlier message. Instagram reports absent only when the text is still in the composer.

## 0.13.20

- Run `vapor-browser checkout openrouter` from a personal terminal to add credits on OpenRouter. The private window uses temporary website storage and stays outside the Browser daemon. From Vapor, choose **Use another browser** if your sign-in or bank needs a different browser.

## 0.13.19

- A `checked_click` or `checked_fill` scope can cross open shadow roots with `>>>`, for example `rs-app >>> rs-room >>> rs-message-composer`. Each part before the last must match a host with an open shadow root, and the selector must resolve to exactly one displayed scope before the target check runs. Unlike `wait_for` and `click`, a checked lookup never falls back to a host's light DOM. A package fails validation if a wait, click, fill, press, attach, or checked step's locator `cssSelector` contains `>>>`, which never matched, even beside a `testId` that did. A `>>>` in `scopeSelector` also needs a compound selector on each side.

## 0.13.18

- `presence` classifies video with the same rule as vapord. Assertions from the Vapor app, and any assertion labelled "Vapor Keep ..." or "... while Vapor is open", are keep-awake, whichever process holds them. vapord, the vapor CLI, and agy count as agents, so assertions from them and their children are not video. A browser's "Video Wake Lock" still counts.

## 0.13.17

- `op confirm` no longer counts a review the person never saw as a decline. While the person is away or typing, the write review waits up to five minutes for its window, following the same presence rules as `show`. During video or a call the window opens without focus or behind, with the review sheet attached. If the window never appears, `op confirm` fails with `approval_not_shown`, writes nothing, and leaves the plan prepared so it can be confirmed again before it expires. A caller that stops waiting gets the same result. Confirm write accepts clicks after the sheet has been on screen for half a second.
- `presence` no longer reports video while Vapor's Keep awake or Keep unlocked switch is on. Those power assertions are recognized by name, so media playback in other apps, and in Vapor itself, still counts.

## 0.13.16

- Type into Lexical editors, such as Instagram's message box, in hidden tabs. `type` and `fill` insert text with the browser's editing command, so an editor that renders the text itself keeps it. A `checked_fill` step waits about 1.5 seconds for the editor to render the text, then compares it.

## 0.13.15

- Read Telegram Web chats and conversations with `telegram.dm.inbox.read@1` and `telegram.dm.thread.read@1`. Reads use Quick Preview, so chats stay unread. A read waits while the Telegram tab is visible or focused, and reports a locked passcode screen instead of reading.

## 0.13.14

- Read Hacker News lists, items with their comment trees, user profiles, Algolia search, and replies to the signed-in person with `hn.feed.read@1`, `hn.post.read@1`, `hn.profile.read@1`, `hn.search.read@1`, and `hn.notifications.read@1`.
- Read Ahrefs site overviews, backlinks, referring domains, organic keywords, top pages, organic competitors, keyword ideas, SERP overviews, Rank Tracker positions, and Site Audit issues with ten new `ahrefs.*` operations.

## 0.13.13

- Read direct messages on Bluesky, Instagram, and Reddit with `bluesky.dm.inbox.read@1`, `bluesky.dm.thread.read@1`, `instagram.dm.inbox.read@1`, `instagram.dm.thread.read@1`, `reddit.dm.inbox.read@1`, and `reddit.dm.thread.read@1`. Inbox reads filter by tab and unread state. Bluesky and Reddit reads leave conversations unread. Reading an Instagram conversation marks it seen.

## 0.13.12

- History and address suggestions show real site icons for more sites, including Hacker News, Stripe, and WeChat. Browser tries each icon a site declares, then `/favicon.ico`, and loads them as ordinary images.
- Site icons share one tile size and sit centered on the title and address lines. Sites without an icon show a letter from their domain on a color chosen from it.

## 0.13.11

- `show` and `login` now check whether you are at your Mac before they put a window in front of you. While the screen is locked or asleep, or someone switched to another login, the request waits and the window appears when you return. While you type, in another app or another Browser window, it waits for a short pause. During a call or screen share, the window opens behind other apps and the Dock icon bounces, so a sign-in page stays off a screen a meeting app may be sharing. During video, it appears without taking keyboard focus. Pass `--now` to bring it forward at once.
- Handoff windows open on the screen with the pointer, sized to fit, and come back from the Dock if minimized. A window you can already see keeps its place.
- `show --wait` and `login` no longer stop after an hour or a dropped connection while the window stays open. They wait in short requests, never start Browser again while waiting, and report an error if the tab closed or Browser quit or restarted.
- New commands: `vapor-browser presence` reports whether you are away, idle, typing, watching video, or on a call. `vapor-browser windows` lists agent windows. `vapor-browser handoff wait <tabId> [--token <waitToken>] [--timeout <secs>]` waits for a shown window in bounded steps and exits 3 at the timeout. `show` prints the `waitToken`. MCP adds `browser_presence`, `browser_windows`, and `browser_await_handoff`, and `browser_show_window` returns the `waitToken`.
- `vapor-browser <command> --help` prints that command's usage and runs nothing. Help in an option value or in typed text runs the command as written. `show` requires a tab ID unless it hides windows, and rejects unknown options.
- A command that the running Browser is too old for asks you to update Vapor Browser.

## 0.13.10

- `op test` grades a package's fixtures in fewer worker processes, up to eight fixtures to a process. Each fixture still runs in a fresh QuickJS runtime with the same time, memory, and output limits.

## 0.13.9

- The command line reads long lists of snapshot elements and log entries faster, including JSON output saved to a file.

## 0.13.8

- Agents that save a large screenshot through MCP get the image and save confirmation sooner.

## 0.13.7

- Browser identifies itself as the installed Safari release, so sites that check the browser version, such as WhatsApp Web, load instead of asking you to update Safari.

## 0.13.6

- Browser returns large screenshots to automation tools faster and uses less memory to send them.

## 0.13.5

- When Vapor confirms that an active Mission opened a Browser tab, you can find it in the Mission panel. Browser keeps your other tabs in order and respects a manual unpin.
- Opening a handoff from Vapor brings forward only the window that made the request. If the request changed or closed, Browser leaves the other windows alone.
- Setting up agent instructions takes less time when Browser checks folders for symbolic links.

## 0.13.4

- Browser assembles large automation requests faster as packets arrive. Other requests spend less time waiting for the same connection queue.
- This update also includes faster History results and faster checks of saved actions from 0.13.2 and 0.13.3.

## 0.13.3

- Confirming an action takes less time when the browser has saved many previous actions. Browser rechecks the saved journal and rejects damaged records before acting.

## 0.13.2

- History can show the first page of matching visits without waiting for the local sentence model. When title, URL, and session matches fall short, Browser also looks for related pages.

## 0.13.1

- Browser waits for same-site fetch and XHR requests it sees during a site operation’s page action. If the site replies with a rate limit, Browser honors the pause and leaves the next button alone.

## 0.13.0

- Run one site operation at a time per profile and site. Instagram and Threads share a limit when you use the same profile. Browser spaces calls, pauses after errors, and honors longer waits from the site.
- Run `vapor-browser op health --profile <name>` to see recent success rates, failed reads, and retry times for each operation and revision.
- Repair a bundled read with `op export`, `op test`, and `op repair`. Keep the bundled request rules and tests, add an example that reproduces the failure, and use `op restore` to roll back. Reinstall personal packages saved as three editable files with `op install --dir <directory>`.
- Read tappable Threads profile headings and Instagram post captions that match the visible author and permalink. Site operations reject unrelated results and ambiguous write confirmations.

## 0.12.18

- Browser cancels stalled requests in the built-in X and LinkedIn scripts. A timed-out check stops a write before confirmation. If the site may already have accepted it, Browser reports the outcome as unknown and leaves the write alone.

## 0.12.17

- Browser asks WebKit to cancel an in-tab request after 15 seconds, freeing queued commands when a site stops responding. If the site may have accepted a write, Browser reports the outcome as unknown without submitting it again.

## 0.12.16

- Return to a long History search faster. Going Back restores your position without repeating the same search for each page of results.

## 0.12.15

- Keep **Use passkey** available when a site changes the address and immediately asks for a passkey on the new step. Leaving that step cancels the request.

## 0.12.14

- Release the temporary pixel and compression buffers after each large opaque screenshot. Repeated captures of text and controls leave less memory in use.

## 0.12.13

- Capture and save full-resolution screenshots faster in the CLI and MCP. Large, opaque sRGB captures compress in parallel and keep their original pixels and display scale.

## 0.12.12

- Back brings the session or page you opened in History into view and selects it, even when a new visit moves it up the list.
- Refreshing a long list of search results reuses the local model’s scores across pages until history changes.

## 0.12.11

- Release page data sooner when an automated load finishes, fails, or gives way to a new page. This reduces memory use during repeated loads of large inline pages.

## 0.12.10

- Back and Forward keep your filter, selection, and scroll position for each visit to History, even when you open the same list twice.

## 0.12.9

- Open the address field while the installed Browser service starts or recovers. Automatic updates still restart in the background.

## 0.12.8

- Annotated screenshots of hidden tabs appear sooner. Browser captures the updated page even when the tab has paused its animations.

## 0.12.7

- Run `vapor-browser check-updates` to see which Browser version serves agent tabs. When the CLI and service versions differ, the command reports whether the service has an update waiting to install.

## 0.12.6

- History suggestions appear sooner as you type. Changing the search stops the previous lookup, even when a short prefix matches thousands of visits.

## 0.12.5

- Choose **Use passkey** in an agent tab when a site offers a passkey alongside other sign-in methods. Review the site, then approve a saved passkey or choose **Use phone** when offered. Returning control cancels the pending request.

## 0.12.4

- When an agent waits for a page in one tab, it can take a snapshot or read logs in another tab immediately. The MCP bridge keeps requests to the same tab in order and finishes earlier reads before any action changes a page.

## 0.12.3

- Scrolling through History reuses each row’s hover area and skips extra work when there are no saved site icons.
- Browser groups retry updates for older visits when local history search cannot index them yet.

## 0.12.2

- Site actions continue as soon as the next control or uploaded preview is ready. Browser watches for page changes, including updates inside open web components.

## 0.12.1

- Open and search your history without starting a WebKit page. The first address you visit opens in your usual profile.
- Press Page Down or Space in History to see the next entries immediately. Page Up returns to the same place even when some visits have an extra line of detail.

## 0.12.0

- Approve a passkey sign-in when a page gives its embedded sign-in service permission to ask. Check both sites on the sheet before you use a profile passkey or choose **Use phone**.
- Embedded sign-ins always need your approval. If either page changes or the site withdraws permission, start again from the site.

## 0.11.1

- Read controls on large forms and tables faster with `vapor-browser snapshot` and `browser_snapshot`. Browser looks up the labels once per snapshot.
- Keep using other tabs while Browser compresses a screenshot. Saved PNGs keep the full pixel dimensions and display scale.

## 0.11.0

- The address field and navigation buttons share a single row with the Mac window controls.
- Filter history by your visits or agent visits. Scroll through sessions, search results, pages and cookies. Back returns to the place you left.
- Recognize sites by their icons. History uses a local copy or a site initial, so browsing past visits works offline.
- See why an agent opened a page. When the invoking Vapor session provides a verified project or session title, Browser shows it in local history. Agent searches exclude those labels.

## 0.10.8

- If a sign-in page embeds a passkey step and shows no controls, the handoff window explains how to go back or reload. The advice disappears when the page offers another choice.

## 0.10.7

- Read Reddit feeds, posts, profiles, search results, notifications, and saved items. Review a post, comment, vote, save, or follow change before it runs.
- Read Substack feeds, posts, profiles, search results, saved items, subscriptions, notifications, and the unread count. Review a note, like, or save before it runs.
- Read visible Instagram and Threads profiles, feeds, and posts. A sign-in screen or unavailable page returns its status without the content behind it.
- Find Bluesky search results without relying on test IDs. Read the visible notification list, including the Replies tab, without mixing in a hidden tab.
- When a passkey fails, the sign-in window directs you to the options on the page.

## 0.10.6

- Opening a persistent tab from a local Vapor session pins Browser in that session’s panel when the host supports panels.
- Export the loaded article with `vapor-browser article <documentId>`. Add `--save` to put the Markdown in Links for review.

## 0.10.5

- Find matching pages as you type in the address bar. Related pages appear after a pause, and the keyboard selection stays on the same row.
- `vapor-browser wait` and MCP `browser_wait` respond to page changes as they happen. They also check for changes such as a checkbox toggled by a script.

## 0.10.4

- Choose **Use phone** in a visible tab and scan the QR code to use a nearby phone's passkey. Builds with phone support enable it by default and keep your Settings choice.
- Use a passkey on a related HTTPS site when the issuing site lists it in `/.well-known/webauthn`. Approval sheets name both sites.
- See recovery options when an embedded sign-in checks for delegated passkey support. Passkeys remain available to the main page only.
- Use Back (`⌘[`), Forward (`⌘]`), Reload (`⌘R`), or trackpad swipes while you control the handoff. Moving to a new page dismisses the previous passkey notice.

## 0.10.3

- Add a 10-capability Bluesky (`bsky.app`) social suite following the shared 7-surface archetype catalog (59 bundled capabilities total): `bluesky.feed.read@1` (home timeline and author feeds via passive ATProto XRPC tap with DID-actor resolution and DOM fallback), `bluesky.post.read@1` (post threads across both `getPostThreadV2` and `getPostThread` with record-key parity and DOM fallback), `bluesky.profile.read@1`, `bluesky.search.read@1` (`top`, `latest`, and `people` tabs), `bluesky.notifications.read@1` (`all` and `mentions`), `bluesky.post.create@1` (300-character preflight and toast/feed readback), `bluesky.thread.create@1` (2 to 25 posts under a single confirmation using `repeat_group` and ordinal `matchIndex`), `bluesky.post.engage@1` (`like`, `unlike`, `repost`, and `unrepost` scoped to the non-link thread anchor item), `bluesky.user.follow@1` (`follow` and `unfollow` with self-profile guard), and `bluesky.post.delete@1` (author-ownership guard and modal confirmation readback).
- Extend `SemanticLocator` and `WebKitCapabilities` with validated `matchIndex` (`"0"`..`"99"`, `"last"`, or `"{{index}}"` / `"{{index1}}"` inside `repeat_group`), safe dotted-handle interpolation for `testId` and quoted `scopeSelector` / `cssSelector` templates, and `/profile/<handle>` viewer handle normalization.

## 0.10.2

- Add X threads, analytics, lists, and DM request capabilities: `x.thread.create@1` (multi-post threads of 2 to 25 posts under a single confirmation via `repeat_group`), `x.analytics.read@1` (overview metrics, daily time series, and follower counts for `7d`, `2w`, `4w`, `3m`, and `1y` via passive GraphQL tap with odometer-cleaned DOM fallback), `x.lists.read@1` (owned and subscribed lists via same-origin Lists REST with DOM fallback), `x.list.timeline.read@1` (posts from a specific X List via GraphQL tap and DOM fallback), and `x.dm.request.respond@1` (`accept` or `delete` a pending XChat message request after PIN and prompt verification).
- Fix `x.dm.inbox.read@1` with `tab: "requests"` to scope XChat Shadow DOM extraction strictly to `dm-message-requests` (`dm-message-request-item-*`) and emit `/i/chat/requests/<id>` URLs instead of reading trusted inbox items.
- Pump `requestAnimationFrame` on hidden offscreen tabs during site capability UI macro execution in `WebKitCapabilities` so animated route modals hydrate reliably without showing a window.

## 0.10.1

- Add LinkedIn analytics, company posts, and saved-items capabilities: `linkedin.analytics.read@1` (personal creator overview, content, and audience analytics plus administered company page content, visitor, and follower analytics via `companyId`), `linkedin.company.posts.read@1` (published organic company page posts and engagement metrics, excluding in-app promo banners), and `linkedin.saved.read@1` (saved posts and articles from `/my-items/saved-posts/`).
- Extend `linkedin.notifications.read@1` with optional `companyId` and `tab` (`all`, `comments`, `mentions`, and `reactions`) for administered company page notifications, extend `linkedin.dm.send@1` with optional `recipientProfileId` to initiate new personal direct messages via `/messaging/compose/?recipient=<profileId>` after recipient-pill verification, and expose `profileId` in `linkedin.profile.read@1`.

## 0.10.0

- Point to an element when your agent asks which one you mean. Review the selection before you share it. Picking a button leaves it unpressed.
- With a compatible Vapor app, open a tab from a session and add a page or selection to your draft. The next agent can find the same tab after a switch with `vapor-browser context`.

## 0.9.11

- Add X social-graph and moderation capabilities: `x.profile.relations.read@1` (`followers`, `following`, `verified_followers`, and `followers_you_follow` via passive GraphQL tap with cursor output and DOM fallback), `x.user.follow@1` (`follow` and `unfollow` scoped to the primary profile header with self-target and duplicate-state guards), and `x.user.moderate@1` (`mute`, `unmute`, `block`, and `unblock` with `friendships/show` and header state preflight checks).
- Add LinkedIn network and invitation capabilities: `linkedin.network.connections.read@1` (1st-degree connections via same-origin Voyager REST with keyword filtering, sort order, and resumable cursor pagination), `linkedin.network.invitations.read@1` (pending `received` and `sent` invitations), `linkedin.network.connect@1` (`connect` with optional 300-character note, `follow`, and `unfollow` scoped strictly to the member profile top card), and `linkedin.network.invitation.respond@1` (`accept` or `ignore` a specific received invitation bound by `urn:li:invitation:<id>`).

## 0.9.10

- Migrate all 34 starter site capabilities from inline Swift strings to bundled 3-file capability packages (`manifest.json`, `project.js`, and `fixtures.json`) indexed by `BuiltInCapabilities/catalog.json`, packaged into `VaporBrowser.app/Contents/Resources/BuiltInCapabilities` by `scripts/bundle-app.sh`.
- Extend `SiteCapabilityContracts` and `SiteCapabilityStore` with cross-platform capability `archetype` tags (`vapor-browser op list --archetype <prefix>` and `browser_op_list`), `CapabilityParamType.array` string-array parameters, and declarative `allowedValues` enum validation with canonical case normalization.
- Add bounded `repeat_group` UI macro steps (`item`, `index`, `index1`, `isFirst`, and `isLast` loop variables) and `testId` placeholder interpolation in `WebKitCapabilities` for multi-step workflows such as multi-post thread publishing under a single confirmation.
- Document the 7-surface social platform matrix, multi-identity actor-scope rule, canonical output envelope, and site onboarding checklist in `docs/site-capabilities-and-platforms.md`.

## 0.9.9

- Choose iPhone in a handoff window to pair your phone and share one HTTPS tab. You can tap a button, scroll, and return the tab to your agent. Use your Mac for typing, sign-in forms, and embedded pages.
- Sharing lasts up to 10 minutes and stops when you take over on the Mac. It requires a saved profile, macOS 26 or later, iOS 26 or later, Vapor Pro, and compatible versions of the Vapor service and iPhone test app.

## 0.9.8

- Add LinkedIn direct message capabilities (`linkedin.dm.inbox.read@1`, `linkedin.dm.thread.read@1`, and `linkedin.dm.send@1` with optional `--attach` local media upload) supporting both personal messaging and administered company page inboxes via an optional `companyId` parameter.
- Add LinkedIn Company Page administration capabilities (`linkedin.company.list@1`, `linkedin.company.followers.read@1`, `linkedin.company.invitable.read@1`, `linkedin.company.invite_followers@1` for batch-inviting 1 to 25 connections after monthly credit and target verification, and `linkedin.company.post.create@1` with optional `--attach` media upload).
- Extend `WebKitNetworkTap` to capture `application/graphql` responses passively alongside JSON and JavaScript responses, and extend `WebKitCapabilities` with safe `{{item}}` multi-item `.click` expansion and `elementId` interpolation.

## 0.9.7

- Add X direct message capabilities (`x.dm.inbox.read@1`, `x.dm.thread.read@1`, and `x.dm.send@1` with optional `--attach` local image and video upload). Read capabilities combine v1.1 DM REST endpoints (working even when X Chat is PIN-locked) with open Shadow DOM inspection of X Chat for encrypted group threads, while `x.dm.send@1` verifies DM permissions, resolves `@handle` recipients before confirmation, and fails closed if X Chat is PIN-locked.
- Extend `SiteCapabilityContracts`, `SiteCapabilityStore`, and `WebKitCapabilities` with open Shadow DOM traversal (`scopeSelector` and `>>>` combinators), `CapabilityUIStep.whenSelectorPresent` / `whenSelectorAbsent`, preflight `summaryDetail` and `resolved` target propagation with post-prompt TOCTOU verification, and Shadow DOM `composed: true` input event dispatch.

## 0.9.6

- Add LinkedIn read capabilities (`linkedin.feed.read@1`, `linkedin.post.read@1`, `linkedin.profile.read@1` for profile overview and recent activity posts, `linkedin.search.read@1` for posts and people, and `linkedin.notifications.read@1`) combining Rung 1b same-origin Voyager REST endpoints (with RFC 6265 quote-stripped `JSESSIONID` -> `csrf-token` mirroring) and Rung 2 Flagship Web DOM extraction, while excluding private member email and birth-date fields from profile output.
- Add confirmed LinkedIn write capabilities (`linkedin.post.create@1` with `--attach` local image and video upload, `linkedin.comment.create@1`, `linkedin.post.repost@1`, `linkedin.post.engage@1` for like, unlike, repost, save, and unsave, and `linkedin.post.delete@1` with authoritative viewer-ownership and explicit-tab URN verification).
- Extend `SiteCapabilityContracts` and `WebKitCapabilities` with `Rung1CookieMirror.stripQuotes`, `SemanticLocator.scopeSelector` (topmost visible modal scoping), `CapabilityUIStep.onlyWhenAttachmentsPresent`, `CapabilityUIStep.suppressFilePicker`, ProseMirror-compatible `contenteditable` filling via `insertText`, `/in/<handle>` viewer handle normalization, and LinkedIn Flagship boilerplate down-ranking in `SiteCapabilityCompiler`.

## 0.9.5

- Expand X read capabilities with `x.search.read@1` (`top`, `latest`, `people`, and `media`), `x.profile.read@1` (`posts`, `replies`, `media`, and `likes`, supporting X's updated `core` and `profile_bio` GraphQL profile schema), and `x.notifications.read@1` (`all`, `verified`, and `mentions`).
- Enrich post extraction across all X read capabilities with `mediaKind`, `media` (URLs, alt text, and dimensions), `quotedPost`, `article` previews, `conversationId`, `inReplyToId`, and `inReplyToHandle`.
- Add confirmed X write capabilities (`x.reply.create@1`, `x.post.quote@1`, `x.post.engage@1` for like, unlike, repost, unrepost, bookmark, and unbookmark, and `x.post.delete@1` with preflight own-post ownership verification).
- Support local image and video attachments (`--attach <file>`, up to 4 files / 15 MiB total) on `x.post.create@1`, `x.reply.create@1`, and `x.post.quote@1`. Files are validated and SHA-256 hashed on the CLI side, bound into the write plan digest and confirmation prompt, staged privately per plan, and injected into WebKit via `DataTransfer` without the daemon opening caller paths.
- Add `whenParamEquals` entry path routing rules, `verify_preflight` write guards, safe `{{param}}` locator interpolation, and boilerplate endpoint down-ranking in `SiteCapabilityCompiler`.

## 0.9.4

- Run versioned site capabilities (`x.timeline.read@1`, `x.thread.read@1`, `x.bookmarks.read@1`, `x.post.create@1`, `ahrefs.keywords.overview@1`, and `gsc.performance.queries@1`) across passive same-site JSON responses, allowlisted sibling API origins, and isolated DOM slices, with keyed SQLite receipt replay and two-phase write fences (`vapor-browser op list|inspect|test|install|run|prepare|confirm`).
- Scroll offscreen virtualized feeds reliably with `vapor-browser scroll`, pumping animation frames for feeds that pause layout when hidden.
- Scaffold custom site capability packages from live captured same-site JSON traffic with `vapor-browser op capture <tabId> --as <id> --out <dir>` and `vapor-browser teach <tabId> --as <id> --capture-network --out <dir>`. Tokens, cookies, JWTs, and query secrets are scrubbed before writing `manifest.json`, `project.js`, and offline `fixtures.json`.
- Escalate cross-origin SSO redirects declared in `signedOutOrigins` to a human sign-in handoff (`handoff_required`) instead of failing with `origin_mismatch`.
- Close the QuickJS worker input socket before reading stdout so large transforms deliver EOF without hanging on macOS, and expand capability projection input budgets to 4 MiB while keeping output capped at 256 KiB.

## 0.9.3

- Read a preview when a CLI snapshot or log exceeds 256 KiB. The CLI and the stdio tools save the full output in a private temporary file. JSON replies include the file path or a write error.
- `vapor-browser mcp-config --agent claude` explains who can use each setup. The printed command registers the server for you in this project. The JSON snippet shares it with the project through `.mcp.json`.

## 0.9.2

- `vapor-browser mcp-config --agent antigravity` prints the global configuration path and the path for one workspace. The command prints a snippet and leaves both files untouched.
- `vapor-browser setup-agents` preserves edited skills and custom Antigravity rules. It keeps the previous installation if either destination blocks an update.
- `--uninstall` leaves linked skills, linked Antigravity rules, and ambiguous rule markers in place. Preview removal with `vapor-browser setup-agents --uninstall --dry-run`.

## 0.9.1

- Start a visit from empty history with **Enter a web address** or ⌘L. History searches stay on your Mac unless you choose a web search.
- Use the arrow keys to reach suggestions in a narrow window. The address field tells you whether it searches history or the web.
- During a handoff, **Open link** keeps the agent’s instruction visible. Escape closes the link editor and leaves the handoff open.
- Filter cookies by site, provider, or name. **Reset filter** restores the list, and the removal prompt names the affected store.

## 0.9.0

- Read a table across linked tabs in one named profile with `vapor-browser read` or the `browser_read` MCP tool. A keyed receipt stores matching IDs, integer amounts, and their total for Mission recovery.

## 0.8.1

- Added an opt-in phone passkey preview for agent tabs. Use your phone to create a passkey or sign in by scanning a QR code.

## 0.8.0

- `vapor-browser setup-agents` installs Antigravity rules as a dedicated always-on rule file, `~/.gemini/config/rules/vapor-browser.md`, and the skill in `~/.gemini/config/skills/`, where both the Antigravity app and CLI load it. Earlier versions wrote the rules to `~/AGENTS.md`, which agents read only when working in your home folder.
- Updating removes the Vapor Browser block from `~/AGENTS.md` (and the file, if nothing else is left) and the old `~/.gemini/antigravity-cli/skills/vapor-browser/SKILL.md`. The rest of `~/AGENTS.md` stays as it was. `--uninstall` cleans both the new and the old locations.
- Claude Code rules and skills go to `$CLAUDE_CONFIG_DIR` and Codex rules and skills go to `$CODEX_HOME` when those variables are set.
- `setup-agents` leaves alone any instructions or skill file it cannot read as UTF-8 text, and reports that harness as skipped. It writes through symlinked files, so a `CLAUDE.md` or `AGENTS.md` kept in a dotfiles repository stays a link. It overwrites or removes a `SKILL.md` only when its frontmatter names `vapor-browser`, and installs the rules either way.
- The installed rules and skill are rewritten for any person who installs Vapor Browser, and they say when Playwright or Chrome is the better tool.
- **Anonymous usage reporting in official releases.** Vapor Browser sends subcommand names, feature use, update results, and scrubbed crash reports to `vapor.town`, after a one-time notice in the terminal or a notice in the desktop window that stays until you dismiss it. It never sends URLs, page content, selectors, profile names, or typed text. Run `vapor-browser telemetry disable`, or set `VAPOR_TELEMETRY_DISABLED=1` or `DO_NOT_TRACK=1`, to turn it off. The setting in `~/.config/vapor/telemetry.json` is shared with the `vapor` CLI. Source builds, forks, and debug builds never send.
- **The service restarts into a newer installed copy.** A service that was running before `scripts/install.sh` or the parent app replaced the bundle used to keep the old version until `vapor-browser service install` or the next login. It now restarts into the copy on disk after a minute with no open tab and no request, and never mid-command. Sparkle installs follow the same rule.
- **Update opt-outs.** `[update] mode = "off"` in `~/.config/vapor/config.toml` stops the service's Sparkle checks, and `mode = "notify"` checks without installing. `VAPOR_DISABLE_UPDATES=1`, `VAPOR_DISABLE_AUTOUPDATE=1`, and `CI` do the same for the process that has them. `vapor-browser check-updates` shows the mode and version the running service reports.
- **`GET /v1/features`** reports the running version, update mode, a downloaded update waiting to install, and the open tab count, so Vapor.app can show version skew.
- The handoff footer shows the agent's whole instruction, wrapping to more lines and growing as needed. In a narrow window the actions move below the text instead of cutting it off.
- Choose **Open link** (`⌘L`) in the handoff footer to paste a link, such as a sign-in link from an email, and open it in the same tab and profile.
- When a site asks for a passkey or security key, the notice appears under the agent's instruction instead of replacing it, and suggests a code or an emailed link.
- Vapor Browser is now its own passkey provider. Sites that offer passkey sign-in can save a passkey in a profile after you choose **Save** on a sheet in the tab window, and agents using that profile then sign in with it without a click from the page that saved it. Another page of the same site, or a choice among several passkeys, asks in the window. Sign-ins report the user as verified: approval at saving plus an unlocked Mac stands in for a check at each sign-in. Saving needs a click or key press on the page, its **Save** button arms after half a second, and a cancel pauses saves from the tab for 10 seconds. Frames get no passkeys. Passkeys are device-bound P-256 keys in the login keychain (in the Secure Enclave when the Mac has one), scoped to one profile, and kept in memory only for ephemeral tabs. `vapor-browser passkeys <profile>` lists them and `vapor-browser passkeys delete <profile> <credentialId>` removes one. Passkeys in iCloud Keychain, phone QR codes, and hardware security keys do not work yet; the footer notice names those cases.

## 0.7.1

- Websites can open the macOS file picker in the desktop browser and in visible agent handoffs. The picker names the requesting site and shares the files you choose.

## 0.7.0

- The desktop app opens to a session timeline with pending handoffs, a searchable omnibar, and a cookie inspector for the desktop store and named profiles.
- Persistent visits record their source, optional agent conversation ID and reason, and Open Graph metadata, with local full-text and on-device semantic search over the CLI and MCP.
- Agents can request a persistent-profile handoff, disconnect, and poll its durable result. Cookie details distinguish first observation from creation and link to a matching browsing session when available.

## 0.6.0

- Open Vapor Browser from Finder to browse in a window with an address field. Vapor Browser can open HTTP and HTTPS links from macOS and keeps its browsing data separate from agent profiles.
- When Vapor Browser is your default browser, the sign-in handoff can open the page in another registered browser.

## 0.5.0

- Teach a workflow by demonstrating clicks and text fields in one browser tab. The CLI and MCP can list it and replay it with fresh input values. You approve text fills in the native window and perform clicks directly on the visible page.
- Edit the generated local JavaScript to transform inputs or skip demonstrated steps. A bounded QuickJS worker runs the module offline. An interrupted action stays pending until you verify its outcome.

## 0.4.4

- **Web pages can no longer send a tab to local files.** A page could use `window.open`, a `target="_blank"` link, a standard link, or `location` to move its tab to a `file:`, `data:`, or `javascript:` URL, and the agent would then read that content through `eval` or `snapshot`. Pages may now navigate only to `http:` and `https:`; blocked attempts appear in `logs`. URLs you open directly with `open` or `navigate` continue to work.
- **`⌘Q` no longer stops the daemon.** Quitting from a sign-in or `show` window hid the windows and stopped the daemon because the LaunchAgent restarted it only after a crash. `⌘Q` now hides the windows while the daemon keeps running, and the LaunchAgent restarts the daemon after any exit. Run `vapor-browser service install` to update an installed LaunchAgent.
- **Updates install while idle.** The standalone app downloads updates in the background and installs them once no sign-in or `show` window is open or minimized and no tab has been used for 5 minutes. A copy bundled inside another app (such as `Vapor.app`) disables its own updater so the parent app's code signature remains valid. Opening the app from Finder starts the installed service and writes startup errors to `~/Library/Logs/vapor-browser.log`.
- **Active windows are excluded from memory eviction.** The idle reaper and memory-pressure cleanup leave visible, minimized, and handoff tabs open. Under a memory warning, only hidden tabs idle longer than `--idle-ttl` close.
- **Failed `open` closes uncommitted tabs.** When an initial page load fails or times out before committing, the tab closes; if the page committed before timing out on subresources, the tab stays open and returns a `warning`.
- **Screenshots save on the client.** The daemon returns PNG bytes without writing caller-named file paths; `vapor-browser screenshot --out` and the `vapor-browser mcp` bridge write the file on the client machine.
- **HTTP request hardening.** Chunked request bodies decode incrementally with strict CRLF validation, unsupported `Transfer-Encoding` headers are rejected, open connections cap at 64 (`503`), header reads time out after 5 seconds, and stalled response readers disconnect after 60 seconds.
- **MCP fixes.** `GET /mcp` returns `405` instead of `404`, and JSON-RPC parse errors include `"id": null`.

## 0.4.3

- **Web pages can no longer drive the daemon.** Earlier versions answered requests with `Access-Control-Allow-Origin: *`, allowing a web page in another local browser to call `http://127.0.0.1:7846`. The daemon now rejects any request carrying an `Origin` header, rejects preflights, emits no CORS headers, and rejects unrecognized `Host` headers before reading any request body.
- **Non-loopback listeners require a bearer token.** `vapor-browser serve --listen <non-loopback>` refuses to start without `--auth-token-file <path>` (`chmod 600`) or `VAPOR_BROWSER_SERVE_TOKEN` (unless `--allow-unauthenticated` is passed). Clients authenticate via `VAPOR_BROWSER_TOKEN`.
- **`--allow-host` and `--allow-origin`.** Admit explicit `Host` names (such as MagicDNS) or explicit web origins; both default to none, and `null` and `*` are rejected.
- **Strict HTTP header parsing.** Requests with missing, malformed, or duplicate `Host`, `Origin`, or `Authorization` headers, bare line breaks, or headers exceeding 64 KB are rejected (`408` after 30 seconds).
- **`vapor-browser profiles` exits non-zero on daemon refusal.**
- **Rejected uploads receive `401` or `403` responses** rather than connection resets, and `Expect: 100-continue` is answered after header admission.

## 0.4.2

- **Fix `profiles` crash on cold start**: Listing profiles before opening a tab read WebKit's persisted stores prior to WebKit initialization; initializing WebKit first prevents the startup crash loop.

## 0.4.1

- **Keep handoff pages open on return**: Choosing **Return to agent** (`⌘↩`) resolves pending handoff waiters while keeping the authenticated page window open, transitioning the footer to an inactive **Returned** badge with a **Hide** (`Esc`) button.
- **Persistent-daemon `login` handoff**: `vapor-browser login` runs handoffs inside the persistent `vapor-browser` daemon so authenticated pages stay visible after the CLI command returns.

## 0.4.0

- **License: FSL-1.1-MIT**: Vapor Browser is licensed under the Functional Source License with an MIT future license. Each release converts to MIT two years after publication.

## 0.3.0

- Added macOS app icon (`Resources/AppIcon.icns`) generated by `scripts/generate-icon.sh` and bundled into `VaporBrowser.app` (`CFBundleIconFile = AppIcon`).
- Added native handoff action footer below `WKWebView` for `login` and `show` windows (`#1e1f22` background, `#e85d2a` status dot, instruction text, profile and host metadata, and `Cancel` (`Esc`) and `Done` (`⌘↩`) buttons).
- Added `--message "..."` to `vapor-browser login` and `--message "..."` + `--wait` to `vapor-browser show` (plus `DaemonCommand.showWindow` and MCP `browser_show_window`), returning `{ "status": "done" | "cancelled", "tabId", "url", "title" }`.
- Updated `skills/vapor-browser/SKILL.md` and `vapor-browser skill` with handoff examples.

## 0.2.1

- Added Sparkle 2 automatic updates (`SPUStandardUpdaterController`) for `VaporBrowser.app` in daemon mode (`vapor-browser serve`), with embedded `Sparkle.framework`, inside-out code signing, and signed `appcast.xml` feed.
- Added `vapor-browser check-updates` CLI subcommand to inspect version and Sparkle appcast feed status.
- Migrated macOS release pipeline to the shared `vaportown/.github/.github/workflows/macos-swiftpm-release.yml` workflow with Xcode 16.3+ selection, Developer ID signing, notarization, and stapling.
- Kept `VaporBrowserCore` and `VaporBrowserCoreTests` zero-dependency and Linux-compatible by scoping Sparkle and the macOS executable target under `#if os(macOS)`.
