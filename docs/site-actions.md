# Site action catalog

Vapor Browser works on any site through the page itself. On the sites below, Direct mode adds site actions: versioned packages that read a signed-in site as JSON or make one approved change to it. Each runs in the Vapor Browser profile you choose, with that profile's cookies, so you need no API key or OAuth app. The tables below come from the packages in this release. `python3 scripts/site-actions-doc.py` regenerates them, and `scripts/verify-repo.sh` fails when they differ.

- **Read** actions open the page, collect items from the site's own responses or the rendered page, and return JSON. They never post, like, follow, or send. Opening some pages leaves a trace, listed in [What the site sees](#what-the-site-sees).
- **Write, confirmed** actions run in two steps. `op prepare` checks the signed-in user and the target and returns a plan. `op confirm <planId>` shows the plan in the Browser window. After the person approves it, Browser checks the signed-in user and the site again before it writes. Some packages, such as the Instagram and Threads writes, also recheck the target before each click. Browser then reads the result back as `applied`, `absent`, or `unknown`. It never retries a write on its own.

Read [how site actions work](site-capabilities-and-platforms.md) for read paths, rate limits, health reports, and local repairs. The [site guides](site-guides.md) give each site's first commands and say when its own API serves you better.

## Before you start

Sign in once per profile with `vapor-browser login <profile> <url>`. Use one profile name per sign-in. Instagram and Threads can share a profile and one rate limit, and each site asks you to sign in separately. A read that reaches a sign-in page returns `needs_sign_in`, and a page that hides the content returns `unavailable`. An Instagram or Threads profile grid can supply only links and image descriptions.

```bash
vapor-browser login instagram https://www.instagram.com/
vapor-browser op list --domain instagram
vapor-browser op inspect instagram.dm.send@1
```

## Examples

```bash
vapor-browser op run reddit.feed.read@1 --profile reddit --params '{"subreddit":"rust","sort":"new","maxItems":10}'
vapor-browser op run substack.feed.read@1 --profile substack --params '{"tab":"for-you","maxItems":10}'
vapor-browser op run instagram.profile.read@1 --profile instagram --params '{"handle":"instagram"}'
vapor-browser op run instagram.dm.inbox.read@1 --profile instagram --params '{"tab":"primary","unreadOnly":true}'
vapor-browser op run threads.feed.read@1 --profile instagram --params '{"handle":"threads","maxItems":10}'
vapor-browser op run x.search.read@1 --profile x --params '{"query":"vapor browser","tab":"latest"}'
vapor-browser op run x.dm.inbox.read@1 --profile x --params '{"maxItems":20}'
vapor-browser op run linkedin.feed.read@1 --profile linkedin --params '{"maxItems":20}'
vapor-browser op run linkedin.company.followers.read@1 --profile linkedin --params '{"companyId":"1000001","maxItems":20}'
vapor-browser op run bluesky.notifications.read@1 --profile bluesky --params '{"filter":"mentions"}'
vapor-browser op prepare reddit.post.create@1 --profile reddit --params '{"subreddit":"test","title":"Release notes","body":"The build passed."}'
vapor-browser op prepare substack.note.create@1 --profile substack --params '{"text":"The build passed."}'
vapor-browser op prepare x.post.create@1 --profile x --params '{"text":"Release notes"}' --attach ./demo.png
vapor-browser op prepare linkedin.company.invite_followers@1 --profile linkedin --params '{"companyId":"1000001","profileIds":"ACoAA0000000002"}'
vapor-browser op prepare bluesky.thread.create@1 --profile bluesky --params '{"posts":["Part one","Part two"]}'
```

The CLI reads `--attach` files and checks their SHA-256 digests before staging them. Browser records each write before it clicks. If a confirmation returns `unknown`, look at the site before you try again.

## What the site sees

Actions use the site's own pages, so the site sees the same activity as a person browsing. These are the known traces:

- Opening an Instagram thread marks it seen. A Telegram or WhatsApp send opens the chat, which marks its messages read. The Telegram thread read uses Quick Preview, and the WhatsApp thread read opens only chats with no unread messages, so neither marks anything read.
- A TikTok feed read plays videos, which TikTok counts as views. A post page can autoplay its video, which may count as a view. Opening TikTok Activity can mark every notification read.
- Opening notifications on Instagram, Threads, and TikTok can clear the badge.
- Loading Telegram Web can show you online for a moment.

Browser runs one action at a time per site and profile. It waits at least two seconds between actions and five after a confirmed write, and backs off after errors or a rate limit. A read that reaches a sign-in page returns `needs_sign_in`. Hand the tab to the person with `login` or `show` to sign in or pass a security check. Vapor Browser filters sensitive fields from receipts and captured packages. Each site's terms of service apply to automated use of your sign-in.

## Actions by site

<!-- site-actions-catalog:start -->
### X

| Action | Kind | What it does |
| --- | --- | --- |
| `x.timeline.read@1` | Read | Read home timeline posts from X with author metadata, expanded external links, and engagement counts. |
| `x.thread.read@1` | Read | Read an X thread with its root post, contiguous author replies, top discussion replies, and shared external links. |
| `x.bookmarks.read@1` | Read | General utility for reading saved X bookmarks on demand with author metadata, expanded external links, and engagement counts. |
| `x.search.read@1` | Read | Search X posts or people across Top, Latest, People, or Media tabs with expanded links, media, and metrics. |
| `x.profile.read@1` | Read | Read an X user profile's bio, counts, and posts, replies, media, or likes timeline. |
| `x.notifications.read@1` | Read | Read X notifications across All, Verified, or Mentions filters with actor handles, messages, and linked posts. |
| `x.post.create@1` | Write, confirmed | Compose and publish a post on X with text and optional local media attachments after human confirmation, then verify publication via readback. |
| `x.reply.create@1` | Write, confirmed | Reply to an X post with text and optional local media attachments after human confirmation, then verify via readback. |
| `x.post.quote@1` | Write, confirmed | Quote-post an X status with commentary and optional local media attachments after human confirmation, then verify via readback. |
| `x.post.engage@1` | Write, confirmed | Like, unlike, repost, unrepost, bookmark, or unbookmark an X post after human confirmation, then verify state via readback. |
| `x.post.delete@1` | Write, confirmed | Delete one of the signed-in viewer's own X posts after ownership verification and human confirmation. |
| `x.dm.inbox.read@1` | Read | Read X direct message conversations (inbox or message requests) using v1.1 DM REST with XChat Shadow DOM support for encrypted group threads. |
| `x.dm.thread.read@1` | Read | Read messages from an X direct message conversation using v1.1 DM REST with automatic XChat Shadow DOM fallback for encrypted threads. |
| `x.dm.send@1` | Write, confirmed | Send an X direct message to an existing conversation or 1:1 recipient after preflight recipient verification and human confirmation. |
| `x.profile.relations.read@1` | Read | Read followers, following, verified followers, or mutual followers for an X profile. |
| `x.user.follow@1` | Write, confirmed | Follow or unfollow an X user after verifying the profile header and current relationship state. |
| `x.user.moderate@1` | Write, confirmed | Mute, unmute, block, or unblock an X user after verifying the profile header and current moderation state. |
| `x.thread.create@1` | Write, confirmed | Compose and publish a multi-post thread (2 to 25 posts) on X under a single human confirmation, then verify publication via readback. |
| `x.analytics.read@1` | Read | Read X analytics overview metrics, daily time series, and follower counts for 7d, 2w, 4w, 3m, or 1y windows via GraphQL tap with DOM fallback. |
| `x.lists.read@1` | Read | Read owned and subscribed X Lists for the signed-in user or a specified handle via same-origin X Lists REST with DOM fallback. |
| `x.list.timeline.read@1` | Read | Read the latest posts from a specific X List via ListLatestTweetsTimeline GraphQL tap with DOM fallback. |
| `x.dm.request.respond@1` | Write, confirmed | Accept or delete a pending X direct message request after verifying XChat unlock state and request prompt parity, with human confirmation. |

### LinkedIn

| Action | Kind | What it does |
| --- | --- | --- |
| `linkedin.feed.read@1` | Read | Read LinkedIn home feed posts with author metadata, media, reshared posts, and engagement counts. |
| `linkedin.post.read@1` | Read | Read a single LinkedIn post and its comments by activity, ugcPost, or share URN. |
| `linkedin.profile.read@1` | Read | Read a LinkedIn member profile overview or recent activity posts by public handle. |
| `linkedin.search.read@1` | Read | Search LinkedIn posts or people by keyword across Flagship Web search results. |
| `linkedin.notifications.read@1` | Read | Read personal or administered company page LinkedIn notifications including comments, mentions, and reactions. |
| `linkedin.post.create@1` | Write, confirmed | Publish a new post on LinkedIn with optional local image or video attachments after explicit confirmation. |
| `linkedin.comment.create@1` | Write, confirmed | Post a comment on a LinkedIn update after explicit confirmation. |
| `linkedin.post.repost@1` | Write, confirmed | Repost a LinkedIn post with your own commentary after explicit confirmation. |
| `linkedin.post.engage@1` | Write, confirmed | Like, unlike, instantly repost, save, or unsave a LinkedIn post after explicit confirmation. |
| `linkedin.post.delete@1` | Write, confirmed | Delete one of your own LinkedIn posts after verifying ownership and receiving explicit confirmation. |
| `linkedin.dm.inbox.read@1` | Read | Read LinkedIn direct message conversations from the personal messaging inbox or an administered company page inbox. |
| `linkedin.dm.thread.read@1` | Read | Read messages from a LinkedIn direct message thread in either the personal inbox or an administered company page inbox. |
| `linkedin.dm.send@1` | Write, confirmed | Send a LinkedIn direct message in an existing personal or company thread, or start a new personal message by recipientProfileId after preflight verification. |
| `linkedin.company.list@1` | Read | List LinkedIn Company Pages administered by the signed-in viewer (or resolve a company slug to its numeric companyId). |
| `linkedin.company.followers.read@1` | Read | Read follower highlights, demographics, and follower profiles (people or pages) for an administered LinkedIn Company Page. |
| `linkedin.company.invitable.read@1` | Read | List 1st-degree connections eligible to be invited to follow an administered LinkedIn Company Page along with monthly invite credit balance. |
| `linkedin.company.invite_followers@1` | Write, confirmed | Invite 1 to 25 eligible 1st-degree connections to follow an administered LinkedIn Company Page after credit balance and target verification. |
| `linkedin.company.post.create@1` | Write, confirmed | Publish a new post as an administered LinkedIn Company Page (with optional local image or video attachments) after human confirmation. |
| `linkedin.network.connections.read@1` | Read | List 1st-degree LinkedIn connections with optional keyword search, sort order, and cursor pagination. |
| `linkedin.network.invitations.read@1` | Read | Read pending received or sent LinkedIn connection invitations. |
| `linkedin.network.connect@1` | Write, confirmed | Send a LinkedIn connection request (with an optional note), follow, or unfollow a member profile after preflight verification. |
| `linkedin.network.invitation.respond@1` | Write, confirmed | Accept or ignore a specific incoming LinkedIn connection invitation after preflight sender verification. |
| `linkedin.analytics.read@1` | Read | Read personal LinkedIn creator analytics or administered company page analytics (content, visitors, and followers). |
| `linkedin.company.posts.read@1` | Read | List published organic posts and engagement metrics for an administered LinkedIn company page. |
| `linkedin.saved.read@1` | Read | Read your saved LinkedIn posts and articles from My items. |

### Instagram

| Action | Kind | What it does |
| --- | --- | --- |
| `instagram.feed.read@1` | Read | List visible posts and reels on a public Instagram profile. |
| `instagram.post.read@1` | Read | Read a public Instagram post or reel by shortcode. |
| `instagram.profile.read@1` | Read | Read the name and profile summary visible on a public Instagram page. |
| `instagram.dm.inbox.read@1` | Read | List Instagram direct message threads in the primary, general, or requests tab with the latest message and unread state. |
| `instagram.dm.thread.read@1` | Read | Read recent messages in one Instagram direct message thread. Opening the thread marks it as seen. |
| `instagram.dm.send@1` | Write, confirmed | Send an Instagram direct message in an existing thread or to a person's profile after preflight recipient verification and human confirmation. |
| `instagram.post.engage@1` | Write, confirmed | Like, unlike, save, or unsave an Instagram post after preflight author and account checks and human confirmation, then read the new state back. |
| `instagram.comment.create@1` | Write, confirmed | Comment on an Instagram post after preflight author and account checks and human confirmation, then read the comment back. |
| `instagram.user.follow@1` | Write, confirmed | Follow or unfollow an Instagram account after preflight profile and account checks and human confirmation, then read the button state back. |
| `instagram.notifications.read@1` | Read | Read recent Instagram notifications: follows, likes, comments, and mentions, as the page shows them. |
| `instagram.saved.read@1` | Read | List the posts and reels in your Instagram saved posts. |
| `instagram.search.read@1` | Read | Search Instagram posts and reels by words or hashtag. Instagram may add the search to your recent searches (unverified). |

### Threads

| Action | Kind | What it does |
| --- | --- | --- |
| `threads.feed.read@1` | Read | List visible posts from the Threads home page or one profile. |
| `threads.post.read@1` | Read | Read a public Threads post by username and shortcode. |
| `threads.profile.read@1` | Read | Read the name and profile summary visible on a public Threads page. |
| `threads.post.create@1` | Write, confirmed | Publish a public Threads post after human confirmation, then read it back in the home feed. |
| `threads.comment.create@1` | Write, confirmed | Reply to a Threads post after human confirmation, then read the reply back on the post page. |
| `threads.post.engage@1` | Write, confirmed | Like or unlike a Threads post after human confirmation, then read the like state back. |
| `threads.user.follow@1` | Write, confirmed | Follow or unfollow a Threads profile after human confirmation, then read the profile's button back. |
| `threads.search.read@1` | Read | Search Threads and list the visible posts or profiles for one query and tab. |
| `threads.notifications.read@1` | Read | Read the visible items on the Threads Activity page: follows, replies, and activity on your posts. |

### TikTok

| Action | Kind | What it does |
| --- | --- | --- |
| `tiktok.feed.read@1` | Read | Read the TikTok For You or Following feed through a passive tap of the feed responses, with the preloaded page data as a fallback. Opening the feed plays videos, which TikTok counts as views. |
| `tiktok.post.read@1` | Read | Read one TikTok video or photo post from the page data: author, caption, metrics, sound, and time, plus the top-level comments the page shows after opening the comment panel. |
| `tiktok.profile.read@1` | Read | Read a TikTok profile header and its recent videos. Videos come from a passive tap of the profile video list. The fallback reads the header from the page data and any videos the grid shows. |
| `tiktok.search.read@1` | Read | Search TikTok for videos or users through a passive tap of the search responses, with a fallback that reads the result cards. |
| `tiktok.notifications.read@1` | Read | Read one tab of TikTok Activity. Opening a tab marks its notifications read, because the web app asks for them with is_mark_read. Followers come from a passive tap of the notice response, and other tabs from the drawn list. |

### Bluesky

| Action | Kind | What it does |
| --- | --- | --- |
| `bluesky.feed.read@1` | Read | Read posts from the Bluesky home timeline or a specific profile feed via passive ATProto XRPC tap with DOM fallback. |
| `bluesky.post.read@1` | Read | Read a Bluesky post, its parent context, and replies via passive ATProto thread XRPC tap (getPostThreadV2 or getPostThread) with DOM fallback. |
| `bluesky.profile.read@1` | Read | Read a Bluesky profile header, bio, follower counts, and relationship metadata via passive ATProto getProfile tap with DOM fallback. |
| `bluesky.search.read@1` | Read | Search Bluesky posts (top or latest) or people from the search page. |
| `bluesky.notifications.read@1` | Read | Read Bluesky notifications (all or mentions, replies, and quotes) from the notifications page. |
| `bluesky.post.create@1` | Write, confirmed | Compose and publish a single Bluesky post under human confirmation, then verify publication via readback. |
| `bluesky.thread.create@1` | Write, confirmed | Compose and publish a multi-post Bluesky thread (2 to 25 posts) under a single human confirmation, then verify publication via readback. |
| `bluesky.post.engage@1` | Write, confirmed | Like, unlike, repost, or undo repost on a Bluesky post under human confirmation, then verify the state change via readback. |
| `bluesky.user.follow@1` | Write, confirmed | Follow or unfollow a Bluesky profile under human confirmation, then verify the state flip via readback. |
| `bluesky.post.delete@1` | Write, confirmed | Delete one of the signed-in author's Bluesky posts under human confirmation, enforcing author ownership before dispatch. |
| `bluesky.dm.inbox.read@1` | Read | Read Bluesky chat conversations (accepted chats or incoming requests) through chat.bsky.convo.listConvos XRPC on the signed-in person's PDS, with a chat list DOM fallback. |
| `bluesky.dm.thread.read@1` | Read | Read messages in one Bluesky chat conversation through chat.bsky.convo.getConvo and getMessages XRPC on the signed-in person's PDS, without opening the conversation or marking it read. |
| `bluesky.dm.send@1` | Write, confirmed | Send a Bluesky chat message to an existing conversation or to a handle after resolving the recipient DID and chat availability, under human confirmation, then read the message back from the conversation. |

### Reddit

| Action | Kind | What it does |
| --- | --- | --- |
| `reddit.feed.read@1` | Read | Read posts from your Reddit home feed or a subreddit. |
| `reddit.post.read@1` | Read | Read a Reddit post and the comments loaded in its thread. |
| `reddit.profile.read@1` | Read | Read a Reddit profile and karma totals. |
| `reddit.search.read@1` | Read | Search Reddit posts, communities, or people. |
| `reddit.notifications.read@1` | Read | Read notifications from the Reddit notifications page. |
| `reddit.saved.read@1` | Read | Read the signed-in Reddit profile’s saved posts and comments. |
| `reddit.post.create@1` | Write, confirmed | Publish a text post to the selected subreddit after confirmation. |
| `reddit.comment.create@1` | Write, confirmed | Post a top-level comment on a Reddit thread after confirmation. |
| `reddit.post.engage@1` | Write, confirmed | Vote on a Reddit post, remove your vote, save the post, or remove it from saved items after confirmation. |
| `reddit.user.follow@1` | Write, confirmed | Follow or unfollow a Reddit user after confirmation. |
| `reddit.dm.inbox.read@1` | Read | List Reddit Chat conversations from matrix.redditspace.com and archived private messages, with the latest message in each, without marking anything read. |
| `reddit.dm.thread.read@1` | Read | Read the messages in one Reddit Chat conversation from matrix.redditspace.com or one archived private message thread, without opening it or marking it read. |
| `reddit.dm.send@1` | Write, confirmed | Send a Reddit chat message in an existing direct conversation after confirmation. |

### Hacker News

| Action | Kind | What it does |
| --- | --- | --- |
| `hn.feed.read@1` | Read | Read stories from a Hacker News list: the front page, newest, best, Ask HN, Show HN, or jobs. |
| `hn.post.read@1` | Read | Read a Hacker News story or comment and its discussion, flattened with depth and parent IDs. |
| `hn.profile.read@1` | Read | Read a Hacker News user's karma, creation date, and about text, with optional recent submissions or comments. |
| `hn.search.read@1` | Read | Search Hacker News stories or comments through the public HN Search API on hn.algolia.com, by relevance or date. |
| `hn.notifications.read@1` | Read | Read replies to the signed-in person's most recent Hacker News comments from one page of their threads, newest reply first. |
| `hn.saved.read@1` | Read | Read the signed-in person’s Hacker News favorites or upvoted items, as stories or comments. |
| `hn.comment.create@1` | Write, confirmed | Reply to a Hacker News story or comment after confirmation, then find the reply on the person’s comments page. |
| `hn.post.engage@1` | Write, confirmed | Upvote, unvote, favorite, or unfavorite a Hacker News story or comment after confirmation, then read the item page again to check the change. |
| `hn.post.create@1` | Write, confirmed | Submit a link or text story to Hacker News after confirmation, then find it on the person’s submissions page. |

### Substack

| Action | Kind | What it does |
| --- | --- | --- |
| `substack.feed.read@1` | Read | Read Substack notes and posts from For you or Following. |
| `substack.saved.read@1` | Read | Read saved posts or newsletters in your Substack inbox. |
| `substack.post.read@1` | Read | Read a Substack note and the parent notes returned with it. |
| `substack.profile.read@1` | Read | Read a Substack profile, bio, and publications. |
| `substack.search.read@1` | Read | Search Substack for notes, posts, or publications. |
| `substack.notifications.read@1` | Read | Read Substack activity, replies, and restacks. |
| `substack.notifications.unread@1` | Read | Check your unread Substack activity count without opening Activity or retrieving individual notifications. |
| `substack.subscriptions.read@1` | Read | List your Substack memberships or look up a publication by subdomain. |
| `substack.note.create@1` | Write, confirmed | Publish one text note from your Substack profile after confirmation. |
| `substack.note.engage@1` | Write, confirmed | Like or save a note, or undo either action, after confirmation. The note must show the matching control. |

### Telegram

| Action | Kind | What it does |
| --- | --- | --- |
| `telegram.dm.inbox.read@1` | Read | List Telegram Web chats in the All chats list with the latest message preview, unread count, and mute state, without opening a chat or marking anything read. It stops when the Telegram tab is in front of the person. |
| `telegram.dm.thread.read@1` | Read | Read recent messages in one Telegram Web chat through Telegram's Quick Preview, which does not mark messages read or send read receipts. It refuses forum and community chats, which open only as a normal chat, and stops when the Telegram tab is in front of the person. |
| `telegram.dm.send@1` | Write, confirmed | Send a Telegram Web message from All chats after preflight checks and confirmation. Opening the chat marks it read. Refuses forums, communities, and chats with a draft. If a check stops the send after typing, the text stays as a draft that syncs to other devices. |

### WhatsApp

| Action | Kind | What it does |
| --- | --- | --- |
| `whatsapp.dm.inbox.read@1` | Read | List WhatsApp Web chats at the top of the chat list, the Unread filter, or the Archived list, with the latest message preview, unread count, and mute state, without opening a chat or marking anything read. It stops when the WhatsApp tab is in front of the person. |
| `whatsapp.dm.thread.read@1` | Read | Read recent messages in one WhatsApp Web chat that shows nothing unread, so opening it marks nothing read, then close it. It refuses unread chats and stops when the WhatsApp tab is in front of the person. |
| `whatsapp.dm.send@1` | Write, confirmed | Send a WhatsApp Web message to a chat at the top of the list after preflight checks and confirmation. Opening the chat marks it read and sends read receipts. Refuses a title two drawn chats share and a draft. If a check stops the send after typing, the text stays as a draft. |

### Ahrefs

| Action | Kind | What it does |
| --- | --- | --- |
| `ahrefs.keywords.overview@1` | Read | Read keyword search volume, difficulty, CPC, click volume, and parent topic metrics from Ahrefs Keywords Explorer. |
| `ahrefs.site.overview@1` | Read | Read Domain Rating, URL Rating, backlinks, referring domains, organic keywords, and organic traffic for a target from Ahrefs Site Explorer. |
| `ahrefs.site.backlinks@1` | Read | Read backlinks to a target from Ahrefs Site Explorer: referring page, target URL, anchor, Domain Rating, URL Rating, link type, and first seen date. |
| `ahrefs.site.refdomains@1` | Read | Read referring domains for a target from Ahrefs Site Explorer: domain, Domain Rating, links to target, traffic, and first seen date. |
| `ahrefs.site.organic_keywords@1` | Read | Read the organic keywords a target ranks for in Ahrefs Site Explorer: keyword, position, volume, difficulty, traffic, and ranking URL. |
| `ahrefs.site.top_pages@1` | Read | Read a target's top pages by organic traffic from Ahrefs Site Explorer: URL, traffic, traffic value, keywords, and top keyword. |
| `ahrefs.site.competitors@1` | Read | Read a target's organic search competitors from Ahrefs Site Explorer: domain, common keywords, keyword share, Domain Rating, and traffic. |
| `ahrefs.keywords.ideas@1` | Read | Read matching-term or related-term keyword ideas for a seed keyword from Ahrefs Keywords Explorer: volume, difficulty, CPC, traffic potential, and parent topic. |
| `ahrefs.keywords.serp@1` | Read | Read the SERP overview for a keyword from Ahrefs Keywords Explorer: position, result type, title, URL, Domain Rating, URL Rating, backlinks, and traffic. |
| `ahrefs.rank_tracker.read@1` | Read | Read tracked keywords for an Ahrefs Rank Tracker project: keyword, position, change, volume, difficulty, ranking URL, and location. |
| `ahrefs.site_audit.issues@1` | Read | Read issues from the latest Ahrefs Site Audit crawl of a project: issue, importance, affected URLs, and change since the previous crawl. |

### Google Search Console

| Action | Kind | What it does |
| --- | --- | --- |
| `gsc.performance.queries@1` | Read | Read search query clicks, impressions, click-through rate, and average position from Google Search Console. |
<!-- site-actions-catalog:end -->

## Missing actions

- TikTok answers its messaging service with HTTP 403 in Browser, so there are no TikTok message actions, and a profile read can return the header without videos.
- Threads repost opens a menu, so Threads has no repost action.
- Telegram forums and communities, and a chat with an unsent draft, refuse a send.

Product names and logos belong to their owners and identify the sites these actions work with. Their use does not imply endorsement. See [logo sources](images/sites/LICENSES.txt).
