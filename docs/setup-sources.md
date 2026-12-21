# Setting up sources

Each source is added from Settings → Sources → Add. This walks through the exact fields each one asks for and where to get them.

## Linear

**Field:** Personal API Key

1. In Linear, go to **Settings → Security & Access**.
2. Under **Personal API keys**, create a new key (`lin_api_…`).
3. Paste it into the source's **Personal API Key** field.

A "Sign in with Linear" OAuth option existed until 2026-08-19 and was removed: it still required registering your own Linear application and pasting its client ID, so it traded one paste for a longer setup and a token that expires. See PLAN §6.9.

That's the whole setup. Linear is polled every 30–60 seconds and is a true 1:1 mirror of your Linear inbox — mentions, assignments, comments — with full write-through: marking an item done in Inbox & Chill marks it read in Linear, and snoozing is a real remote snooze, not a local approximation.

## GitHub

**Fields:** Classic Personal Access Token

1. In GitHub, go to **Settings → Developer settings → Personal access tokens → Tokens (classic)**.
2. Generate a new token with the **`notifications`** scope.
3. Paste it into the source's **Classic Personal Access Token** field.

**Why classic, not fine-grained:** as of 2026 fine-grained PATs still have no permission at all for the notifications API — there's simply no scope to grant. A classic token with `notifications` is the only way in. Gitify, Trailer, and every other GitHub-notifications tool hits this same wall.

**If any of your notifications come from private repos, add the `repo` scope too.** `notifications` only lets the app list your notifications. Expanding one — to show its labels, state, or the comment that mentioned you — is a separate API call, and on a private repo that call 404s (not 403s) without `repo`. A bare "not found" reads like the issue was deleted; it almost always means the scope is missing.

**SSO note:** if your organization enforces SAML SSO on personal access tokens, a freshly created classic PAT won't be able to see that org's notifications until you authorize it — look for an **"Enable SSO"** / **"Authorize"** link next to the token on the tokens page and click through it once.

**Only where I'm involved** (on by default) adds `participating=true`, which limits the feed to threads you're actually in — mentioned, assigned, review requested, authored, or already commented on. Turn it off and you get every notification from every repo you watch.

That distinction is not a nicety. On one real account the split was **1,187 `subscribed` notifications against 12 that actually involved the user** — 99% monorepo noise. A triage queue full of other people's PR activity is not a triage queue.

Two things follow from it:

- **GitHub caps `/notifications` at 50 per page** — that is both the default *and* the maximum — so the app pages through (up to 1,000). If you ever exceed that, remote-truth archiving is suspended for the cycle rather than archiving the notifications it simply couldn't fetch. Before this was handled, everything past #50 was auto-archived and then resurrected as the window slid, so items could never be dismissed for good.
- **Turning the toggle on retroactively clears the noise.** Items no longer in the feed are absent from the next snapshot and auto-archive themselves — a bulk cleanup for free. Turning it back off brings them back, since they reappear in the feed.

## Slack

**Fields:** User OAuth Token, App-Level Token (optional), Save Emoji

Slack setup has more steps because you're creating your own Slack app rather than pasting in a single key.

1. Go to **https://api.slack.com/apps → Create New App → From an app manifest**, pick your workspace, switch to the **YAML** tab, and paste in the contents of [`docs/slack-app-manifest.yml`](slack-app-manifest.yml).
2. Click **Install to Workspace**. If your workspace has "Require App Approval" turned on, this queues an approval request instead of installing immediately — a workspace admin will need to approve it before the app can be used. (It's a read-only app that only ever acts on your own account, which tends to be an easy approval to ask for.)
3. Once installed, collect your tokens:
   - **User OAuth Token** (`xoxp-…`) — on the app's **OAuth & Permissions** page, under "OAuth Tokens for Your Workspace". **Required.**

     **Not the token at the top of the apps list.** `api.slack.com/apps` also offers **App Configuration Tokens**, which look like `xoxe.xoxp-…`. Those drive the App Manifest API only, expire 12 hours after you generate them, and cannot call the Web API at all — easy to grab by mistake, since "generate a token" is right there. The app checks the prefix and tells you which one you've pasted rather than failing with a Slack error that explains nothing.

     The same `xoxe.` prefix also appears if you enable **token rotation**: those expire every 12 hours and can only be refreshed with your app's client secret, which a native app can't hold. Slack does not allow rotation to be turned off once enabled, so if that happened you need a new app. The manifest in this repo sets `token_rotation_enabled: false` for exactly that reason.
   - **App-Level Token** (`xapp-…`) — on **Basic Information → App-Level Tokens → Generate**, with the `connections:write` scope. **Optional**, and what it buys you is explained below.
4. Paste the user token in; add the app-level token too if you want channel mentions.
5. **Save Emoji** defaults to `pushpin` (📌). This is the emoji you react with to save a message — see below.

**What you get:** mentions and unreads across channels, groups, and DMs, delivered in real time over Socket Mode. Marking an item done in the app marks it read in Slack.

**Why is there no "Sign in with Slack"?** Because a native Mac app can't do Slack's OAuth. Two independent blockers: the token exchange at `oauth.v2.access` requires your app's **client secret** (Slack has no PKCE public-client mode, unlike Linear), and every Redirect URL **must be HTTPS** — `http://localhost` is rejected, so there's no loopback for the browser to come back to. Shipping a client secret inside a distributed app would just leak it. A proper sign-in button would need a hosted relay to hold the secret and do the exchange, which is the deferred Cloudflare relay idea. Your app's install page already *is* the OAuth consent screen; it just hands you the token at the end instead of redirecting.

**If you skip the app-level token,** the source still works — you get DM and group-DM unreads, emoji saves, and read-state auto-clear, all by polling. What you lose is **channel mentions**, and that's not a shortcut we chose: Slack publishes no API for "messages that mention me". Its search API has no mention modifier at all (`from:`, `in:`, `has:`, `with:` — but nothing for mentions), and the Mentions & reactions view in Slack's own client runs on a private endpoint. Socket Mode's event stream is the only supported way to learn that you were mentioned, which is the one thing the second token unlocks.

**Backfilling old saves only reaches your 100 most recent reactions.** On
connect, Inbox & Chill re-reads `reactions.list` so saves made while the app
was closed still show up. Slack refuses to paginate that endpoint past 100
items — it answers `internal_error`, whatever page size you ask for (measured
2026-08-23). So a save buried under 100 newer reactions of any kind will not
be found by reconnecting, and reconnecting again won't help. Re-apply the
emoji to the message: that fires a live `reaction_added` and takes the other
path entirely. Saves made while the app is running are unaffected.

**What you don't get: Slack's "Saved for Later."** There is no API for it — `stars.list` is deprecated and frozen, and Slack has said outright that Later APIs aren't available. The emoji-save feature is the replacement: react to any message with your Save Emoji and it shows up as an item in Inbox & Chill (with a link back to the message); remove the reaction and it clears. It needs no extra setup beyond the emoji field above, since the same Socket Mode connection that watches for mentions also watches for `reaction_added`/`reaction_removed`.

**One thing to expect:** channel mentions only appear for activity happening *after* you set the source up — they arrive as events, and there's no history API to backfill them from (see above). DM unreads and emoji saves *are* backfilled, because both have real polling endpoints (`conversations.info` and `reactions.list`).

## GitLab

GitLab's **To-Do list is this queue** — assigned issues and merge requests,
mentions, approvals you owe, and pipelines that broke. Marking a row done
here marks it done in GitLab, so it stops arriving.

1. In GitLab, open **Preferences → Access tokens**.
2. Create a token with the **`api`** scope. `read_api` looks like enough and
   is not: it can read the queue but not clear it, so `E` would fail at the
   moment it matters.
3. Paste it into the source, and leave **GitLab URL** blank unless you are on
   a self-managed instance.

**GitLab makes you pick an expiry date, up to a year.** When it lapses, GitLab
answers exactly as it does for a wrong token — a bare 401 — so the source says
"missing, wrong, or expired" rather than guessing. No other source here has a
credential that dies on a timer; if GitLab goes quiet after months of working,
check the token's date first.

Rows fold by project, the way GitHub's fold by repository. Pipeline failures
and "can't be merged" arrive quiet rather than high-signal: they matter, but a
machine raised them about your own branch.

**Not tested against a live account.** It was written against GitLab's
published payloads, so treat the first hour with it as the real test.

## Trello

Trello's notification feed is a real inbox — mentions, cards you get added
to, due dates, board invites — and marking a row done here marks it read in
Trello, so it stops arriving. Rows fold by board.

Setup asks for two values, and Trello's route to them is roundabout:

1. Open **trello.com/apps/admin** and create a Power-Up. Trello issues API
   keys through one now, even for personal use.
2. In that Power-Up, open the **API Key** tab and generate a key.
3. Beside the key, click **Token**, allow the access it lists, and copy the
   token from the page you land on.
4. Paste both into the source.

Only the token is a secret — Trello's own documentation calls the key public —
so the token goes to your Keychain and the key is stored with the source's
other settings. If either is wrong, the source says which one: Trello
distinguishes an invalid key from an invalid token, and the app passes that
straight through.

Comments on cards arrive quiet; mentions, assignments and due dates arrive
high-signal.

**Not tested against a live account.** Written against Trello's published
spec, so treat your first hour with it as the real test.

## Buffer

**Not offered in the app yet.** Buffer's Engagements API is still
experimental, so the source is hidden from Settings › Sources until it is
public. To try it anyway:
`defaults write lol.bgreen.inboxandchill showExperimentalSources -bool YES`,
then reopen Settings.

Buffer's Engagements API is the queue: unreplied **comments** on your posts and
**mentions** of your channels, from the last 30 days, for one Buffer
organization. Comments fold under the post they're on; mentions fold by
channel and arrive high-signal.

1. In Buffer, open **Settings → API** and create a key with the
   **engagements** scopes (read and write). A key keeps the scopes it was made
   with, so an older key can't read comments; make a new one.
2. Paste it into the source. The editor lists your organizations, which is
   also the check that the key works. Pick one.

**`E` dismisses the engagement in Buffer.** Buffer's inbox is shared, so a
dismissal is your whole team's, and **⌘Z undismisses it**. A reply sent from
Buffer, or a teammate's dismissal, clears the row here on the next poll.

Two things worth knowing: the API is marked **experimental** by Buffer, and
your key shares one rate-limit allowance with every other app using it. The
source polls every two minutes, about 25 requests per 15 minutes.

**Not yet tested against a live response.** Every query was checked against
Buffer's live schema, but nothing has been read from a real account yet.

## Asana

Asana's Inbox is not in its API, so this source is **the tasks assigned to
you**, not your notifications — a to-do source like Reminders and Todoist.
`E` dismisses a row here and Asana never hears about it; `C` completes the
task in Asana, and ⌘Z reopens it.

1. Open Asana's **developer console** (`app.asana.com/0/developer-console`)
   and create a personal access token. Asana shows it once.
2. Paste it into the source. The project list loads as soon as the token is
   read, which is also how you know the token works.
3. Leave **Due today or overdue** on for the tasks you are late on or due
   today, and tick any projects you want wholesale.

Two things Asana's API does differently from Todoist:

- **A ticked project is everyone's open tasks in it**, not just yours. The
  API can filter a project *or* filter by assignee, never both. Shared team
  projects can be long, which is why undated tasks stay off by default.
- **Repeating tasks are new tasks.** Asana spawns the next occurrence when
  you complete one, so completing with `C` is safe and undo reopens exactly
  the task you completed. The spawned next occurrence stays and shows up as
  its own row.

**Not tested against a live account.** Written against Asana's published
OpenAPI document; the first real token is the real test.

## Custom JSON feed

**Fields:** Feed URL, Authorization Header (optional), Field Mapping

For any internal tool or script that can serve a JSON list, add it as a custom source:

1. **Feed URL** — any URL that returns a JSON array, or an object holding one (see `root=` below).
2. **Authorization Header** — optional; if set, it's sent verbatim as the request's `Authorization` header (e.g. `Bearer sometoken`).
3. **Field Mapping** — a comma-separated list of `ourField=theirField` pairs telling the app how to read your JSON. Supported fields:
   - `id=` — a stable identifier (falls back to `url=` if omitted)
   - `title=` — required
   - `url=` — deep-link target
   - `time=` — an ISO 8601 timestamp
   - `body=` — a snippet/description

   Example mapping: `id=id,title=title,url=html_url,time=created_at,body=description`

This source is polled every two minutes. Example feed JSON that the mapping above would consume:

```json
[
  {
    "id": "42",
    "title": "Deploy failed on staging",
    "html_url": "https://ci.example.com/builds/42",
    "created_at": "2026-08-17T14:32:00Z",
    "description": "Step 'run tests' exited 1"
  }
]
```

An `{ "items": [...] }` wrapper works the same way.

**If the list sits under some other key — and it usually does — name it with
`root=`.** Most real APIs nest: Stripe uses `data`, PagerDuty `incidents`,
Jira `issues`, Vercel `deployments`. So a Stripe events feed is:

```
root=data,id=id,title=type,time=created
```

`root=result.items` walks two levels for the feeds that need it. Get it wrong
and the error names the keys your feed actually sent, so you can fix the
mapping without curling it yourself.

## ntfy

**Fields:** Server, Topics, Access Token (optional)

[ntfy](https://ntfy.sh) is a pub/sub notification service: anything that can make an HTTP request can push you a notification. It's the easiest source here to set up and the easiest to feed from your own scripts.

1. Pick a topic name. Anything you like — but on the public server the name is the **only** thing keeping strangers out, so make it unguessable (`deploys-3f9a2c81`, not `deploys`).
2. Add an **ntfy** source. Leave **Server** as `https://ntfy.sh`, or point it at your own instance.
3. Put your topic in **Topics**. Several are fine, comma-separated: `deploys-3f9a2c81,alerts-77b1`.
4. Credentials are optional — an unprotected topic needs none. For a protected one, fill in **either**:
   - **Access Token** (`tk_…`), from `ntfy token add` on a self-hosted instance or your ntfy.sh account; or
   - **Username** and **Password**, if your server only has accounts.

   Both filled in? The token wins — it's the narrower credential and can be revoked without touching your account password. Half a basic credential (username but no password, or vice versa) is treated as none at all, because sending half would only ever fail.

   **A wrong credential is worse than no credential.** ntfy answers `401` even on a topic that would have worked anonymously, so if a public topic stops arriving after you type a password, clear both fields rather than trying to fix them. The app names that specific case in the source's error rather than sitting in "connecting…" — a typo'd password is a configuration problem, not a flaky network, and it shouldn't look like one.

Publish to it from anything:

```bash
curl -H "Title: Deploy finished" -H "Priority: 4" \
     -H "Click: https://ci.example.com/builds/42" \
     -d "web@a1b2c3 is live" \
     https://ntfy.sh/deploys-3f9a2c81
```

**How ntfy fields map to items:** `title` becomes the item title (with `message` as the snippet); with no `title`, the message body becomes the title. `click` becomes the item's link — so ⏎ on the item opens your build, dashboard, or wherever. `priority` 4 (high) and 5 (max) arrive as **high-signal**, so they count toward the badge and can raise a banner; 1–3 stay quiet. `topic` shows as the item's actor, which is how you tell several topics apart inside one source.

**No OAuth, and none missing:** ntfy has no accounts to sign into on unprotected topics. Publishing to a topic *is* the whole API. The token and password live in your Keychain; the username, being non-secret, sits with the rest of the source's settings.

**What you don't get:** there's no read-state to sync back — ntfy messages are fire-and-forget events, not rows in a remote inbox. So items stay until you mark them done, exactly like terminal and Claude Code items.

**Nothing is lost to a dropped connection.** ntfy caches recent messages server-side, and the app reconnects with `since=<last message id>` — an exclusive cursor, so you get precisely the messages you missed and no duplicates. On a cold start it reaches back 12 hours; replaying an item you've already dealt with is harmless, because items are keyed on the ntfy message id and an already-done item stays done.

---

# Journal export (Obsidian daily notes)

Not a source — an *output*. With this on, Inbox & Chill appends a line to a Markdown file every time something arrives and every time you act on it. Point it at your Obsidian daily note and you get a durable record of what came in and what you did, which is exactly the raw material an agent needs to reflect on your week.

**Settings → General → Journal.**

| Field | What it does |
| --- | --- |
| **File** | Absolute path. `{{YYYY}}`, `{{MM}}` and `{{DD}}` become today's date — the same tokens Obsidian's daily notes use, so the format string you already have there works here. Missing folders are created. |
| **Heading** | Entries go under this heading, so they sit tidily inside a templated note. Created at the end of the file if absent. Defaults to `## Inbox & Chill`. |
| **Log items when they arrive** | One line per new item. |
| **Log what you do with them** | One line per done, snooze, pin, unpin, or restore. |

A typical path:

```
~/Vault/daily-notes/{{YYYY}}-{{MM}}-{{DD}}.md
```

What it writes:

```markdown
## Inbox & Chill

- 09:41 · **arrived** · Linear · [Fix the flaky sync test](https://linear.app/x/ISS-1)
- 09:52 · **done** · Linear · [Fix the flaky sync test](https://linear.app/x/ISS-1) · waited 11m
- 10:03 · **snoozed** · GitHub · [Review requested on #412](https://github.com/x/y/pull/412) · until 8/18/26, 2:00 PM
- 14:00 · **pinned** · Slack · Ship note from Ana
```

**The format is deliberately rigid** so both you and an agent can read it: `- HH:mm · **action** · Source · Title-or-link · optional detail`. The timestamp is always 24-hour and locale-independent — a journal that renders `09:41` for one person and `9:41 AM` for another is a journal nothing can parse reliably. Titles are flattened to one line and `[`/`]` become `(`/`)`, so a pasted multi-line Slack message can't turn into five bullets or break the link around it.

**`waited` is the interesting field.** On every done, the journal records how long the item sat in your queue — `waited 11m`, `waited 3h 12m`, `waited 2d 4h`. Anything under a minute is left off as noise. That's the number worth reflecting on: not what you did, but what you sat on.

**Actions taken through Shortcuts or Siri are logged too**, because the App Intents call the same code path the panel does.

**Two things to know:**

- **Writing into `~/Documents` (or `~/Desktop`) triggers a one-time macOS permission prompt** for Files and Folders access. Because the app is Developer ID signed and lives at a stable `/Applications` path, that grant sticks rather than re-prompting on every rebuild. A path elsewhere in your home folder needs no prompt.
- **An Obsidian vault synced through iCloud needs Full Disk Access.** Those vaults live at `~/Library/Mobile Documents/iCloud~md~obsidian/Documents/<Vault>/`, which is *Obsidian's* iCloud container. macOS won't let one app reach into another's container, and — unlike the Documents folder — **no permission prompt appears**; the write simply fails. Two ways out: grant Inbox & Chill **Full Disk Access** (System Settings → Privacy & Security → Full Disk Access), or keep the vault somewhere outside iCloud. The app tells you which of these you're hitting: the error under Journal settings names the container case explicitly.

  Note the path also contains literal tildes (`iCloud~md~obsidian`). Only a *leading* `~` is expanded, so paste the path as-is — the inner tildes are real directory-name characters.
- **Failures are shown, not swallowed.** If a write fails — permission denied, unusable path — the reason appears in red under the Journal settings, and writing resumes automatically once it's fixed.
