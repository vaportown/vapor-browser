# Site guides

What to run first on each Direct mode site, and when the site's own API serves you better. The [site action catalog](site-actions.md) lists every action, what a confirmed write checks, and [what each site sees](site-actions.md#what-the-site-sees).

Sign in yourself in the Browser window that `login` opens. A read runs with `op run`. A write runs with `op prepare`, which returns a plan, then `vapor-browser op confirm <planId>`, which shows you the plan before it writes. The values in the examples are placeholders.

The notes about each site's API describe it as of December 2026.

## X

```bash
vapor-browser login x https://x.com/
vapor-browser op run x.search.read@1 --profile x --params '{"query":"vapor browser","tab":"latest"}'
vapor-browser op prepare x.reply.create@1 --profile x --params '{"tweetId":"1234567890","text":"Thanks, fixed in the next release."}'
```

X runs an official MCP server that calls the X API. It signs in through X's OAuth and follows the X API's access rules. Use it when you want the X API's endpoints in your agent. Use Vapor Browser when your agent should work in your own signed-in profile and ask you before each post.

[X MCP documentation](https://docs.x.com/tools/mcp)

## LinkedIn

```bash
vapor-browser login linkedin https://www.linkedin.com/
vapor-browser op run linkedin.dm.inbox.read@1 --profile linkedin --params '{"unreadOnly":true,"maxItems":20}'
vapor-browser op prepare linkedin.post.create@1 --profile linkedin --params '{"text":"The new release is out."}'
```

LinkedIn publishes no MCP server of its own. Its open API permissions cover sign-in and posting, and none of them reads your feed or messages. Other LinkedIn MCP servers either wrap that API or drive a signed-in browser. Vapor Browser reads and writes in your own profile, and each write waits for your approval.

[LinkedIn API documentation](https://learn.microsoft.com/en-us/linkedin/)

## Instagram

```bash
vapor-browser login instagram https://www.instagram.com/
vapor-browser op run instagram.dm.inbox.read@1 --profile instagram --params '{"tab":"primary","unreadOnly":true}'
vapor-browser op prepare instagram.dm.send@1 --profile instagram --params '{"recipientHandle":"a.friend","text":"Running late, see you at 7."}'
```

Meta's Instagram API works only with business and creator profiles, through an app you register. It does not serve a personal profile. Vapor Browser works with whichever profile you sign in to, and asks you before it sends or comments.

[Instagram Platform documentation](https://developers.facebook.com/docs/instagram-platform)

## Threads

```bash
vapor-browser login instagram https://www.threads.com/
vapor-browser op run threads.feed.read@1 --profile instagram --params '{"handle":"threads","maxItems":10}'
vapor-browser op prepare threads.post.create@1 --profile instagram --params '{"text":"Release notes are up."}'
```

Meta's Threads API publishes and reads posts for the person who authorizes your registered app. Use it for a product that many people sign in to. Use Vapor Browser when your agent should read and reply as you, without a developer app, and ask you before each post.

[Threads API documentation](https://developers.facebook.com/docs/threads)

## TikTok

```bash
vapor-browser login tiktok https://www.tiktok.com/
vapor-browser op run tiktok.search.read@1 --profile tiktok --params '{"query":"coding agents","maxItems":10}'
```

TikTok's developer APIs need a registered app, and TikTok reviews each permission. Vapor Browser reads TikTok as you see it in your own profile. Direct mode has no TikTok writes, so it never posts, likes, or follows.

[TikTok for Developers](https://developers.tiktok.com/)

## Bluesky

```bash
vapor-browser login bluesky https://bsky.app/
vapor-browser op run bluesky.notifications.read@1 --profile bluesky --params '{"filter":"mentions"}'
vapor-browser op prepare bluesky.post.create@1 --profile bluesky --params '{"text":"Release notes are up."}'
```

Bluesky's AT Protocol API is open, and an app password lets a script act as you. Choose it for a bot or a feed generator. Choose Vapor Browser when you want the same review step and the same commands across Bluesky and other sites.

[Bluesky API documentation](https://bsky.network/docs/bluesky-api/)

## Reddit

```bash
vapor-browser login reddit https://www.reddit.com/
vapor-browser op run reddit.feed.read@1 --profile reddit --params '{"subreddit":"rust","sort":"new","maxItems":10}'
vapor-browser op prepare reddit.comment.create@1 --profile reddit --params '{"subreddit":"rust","postId":"abc123","text":"This fixed it for me, thanks."}'
```

Reddit stopped taking new requests for its public Data API on October 31, 2026, and plans to end public access in March 2027. Apps move to its Developer Platform or need a written agreement. Vapor Browser reads the pages you can already see when signed in, and asks you before it posts, comments, or votes.

[Reddit's post about moving Data API apps](https://www.reddit.com/r/redditdev/comments/1wubcvf/moving_data_api_apps_to_the_developer_platform/)

## Hacker News

```bash
vapor-browser login hn https://news.ycombinator.com/login
vapor-browser op run hn.feed.read@1 --profile hn --params '{"tab":"news","maxItems":30}'
vapor-browser op prepare hn.comment.create@1 --profile hn --params '{"id":"8863","text":"Thanks for the write-up."}'
```

The official Hacker News API is read-only and needs no sign-in, so it suits public stories and comments. It cannot read your notifications or saved items, and it cannot comment, vote, or submit. Vapor Browser does those as you, after you approve.

[Hacker News API](https://github.com/HackerNews/API)

## Substack

```bash
vapor-browser login substack https://substack.com/
vapor-browser op run substack.feed.read@1 --profile substack --params '{"tab":"for-you","maxItems":10}'
vapor-browser op prepare substack.note.create@1 --profile substack --params '{"text":"New post is up."}'
```

Substack offers no general API for reading your inbox or posting Notes. Vapor Browser reads the pages you see when signed in, and posts a Note, a like, or a save after you approve.

## Telegram

```bash
vapor-browser login telegram https://web.telegram.org/
vapor-browser op run telegram.dm.inbox.read@1 --profile telegram --params '{"unreadOnly":true,"maxItems":20}'
vapor-browser op prepare telegram.dm.send@1 --profile telegram --params '{"threadId":"777000001","text":"On my way."}'
```

The Telegram Bot API acts as a bot, not as you. Acting as yourself takes an api_id from my.telegram.org and an MTProto client that holds your session. Vapor Browser uses Telegram Web in your own profile and asks you before it sends.

[Telegram APIs](https://core.telegram.org/api)

## WhatsApp

```bash
vapor-browser login whatsapp https://web.whatsapp.com/
vapor-browser op run whatsapp.dm.inbox.read@1 --profile whatsapp --params '{"unreadOnly":true,"maxItems":20}'
vapor-browser op prepare whatsapp.dm.send@1 --profile whatsapp --params '{"threadId":"Ada Lovelace","text":"Landed, heading home."}'
```

The WhatsApp Business Platform sends from business numbers that you register with Meta. It offers no developer API for a personal number. Vapor Browser uses WhatsApp Web with your own number and asks you before it sends.

[WhatsApp Cloud API](https://developers.facebook.com/docs/whatsapp/cloud-api)

## Ahrefs

```bash
vapor-browser login ahrefs https://app.ahrefs.com/
vapor-browser op run ahrefs.keywords.overview@1 --profile ahrefs --params '{"keyword":"linkedin mcp","country":"us"}'
```

Ahrefs runs an official MCP server on paid plans from Lite. Its calls use the API units in your plan, which it shares with the Ahrefs API. Vapor Browser reads the reports your Ahrefs plan already shows in the web app you sign in to, so you need a plan that includes them. Direct mode has no Ahrefs writes.

[Ahrefs MCP documentation](https://docs.ahrefs.com/mcp/docs/introduction)

## Google Search Console

```bash
vapor-browser login seo https://search.google.com/search-console
vapor-browser op run gsc.performance.queries@1 --profile seo --params '{"site":"sc-domain:example.com","maxRows":25}'
```

Google's Search Console API needs a Google Cloud project and an OAuth client, and Google publishes no MCP server for it. Vapor Browser reads the Performance report for the properties you can open when signed in. Direct mode has no Search Console writes.

[Search Console API](https://developers.google.com/webmaster-tools)
