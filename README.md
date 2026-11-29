# 📚 Documentation - **disFlip Library & Bot Wrapper**

## Overview

`disFlip` is a Lua library for Garry's Mod that talks to the Discord API v10 over REST (`reqwest`) and the Gateway (`gwsockets`).
It can send and manage messages, channels, threads, members and webhooks, react to Gateway events, register **slash commands** and answer **interactions** (buttons, select menus, modals).
The `dsBot` wrapper makes bot creation and event handling simpler: handlers that receive objects (`msg:Reply("pong")`), slash / context menu commands with autocomplete, a clean `bot:Shutdown()`.

It is a library, not a ready-made bot: you write the bot, disFlip gives you the Discord side.

* [Installation](#-installation)
* [Quick start](#-quick-start)
* [Conventions](#-conventions-callbacks-ids-errors)
* [Library `lib.lua`](#-library-liblua)
* [Bot wrapper `bot.lua`](#-bot-wrapper-botlua)
* [Tests](#-tests)

---

## 📦 Installation

1. Install the binary modules [`gmsv_reqwest`](https://github.com/WilliamVenner/gmsv_reqwest) and [`gmsv_gwsockets`](https://github.com/FredyH/GWSockets) into `garrysmod/lua/bin/`.
2. Put `lib.lua` and `bot.lua` into `garrysmod/lua/autorun/server/`. (Garry's Mod loads `bot.lua` before `lib.lua`; `bot.lua` only uses `disFlip` inside functions, so the order does not matter.)
3. Create your bot in the [Discord Developer Portal](https://discord.com/developers/applications). For message content (`MESSAGE_CONTENT`) and member lists (`GUILD_MEMBERS`) enable the matching **privileged intents** on the *Bot* page.

If `gwsockets` is missing, the REST half of the library still works; Gateway features are disabled with a console message.

---

## 🚀 Quick start

```lua
local bot = dsBot("TOKEN")          -- no guild needed, works in any number of guilds

bot:initWss(disFlip.intents.GUILDS + disFlip.intents.GUILD_MESSAGES + disFlip.intents.MESSAGE_CONTENT,
            { syncCommands = true })   -- register slash commands once the bot is ready

bot:SlashCommand("echo", "Repeat a text", {
    disFlip.option("string", "text", "What to say", { required = true })
}, function(ctx)
    ctx:Reply(ctx:GetOption("text"))
end)

bot:AddHook("MESSAGE_CREATE", function(msg)
    if msg.content == "!ping" then bot:Reply(msg.channel_id, msg.id, "pong") end
end)
```

---

## 🧭 Conventions: callbacks, ids, errors

**Callbacks.** Every REST function takes an *optional* last argument

```lua
callback(success: boolean, data: table, status: number, headers: table)
```

* `success` - `true` for HTTP 2xx.
* `data` - decoded JSON (an empty table for `204 No Content`). On failure it is the error body, e.g. `{ code = 50013, message = "Missing Permissions" }`. If the request could not be sent at all, `status` is `0` and `data.error` holds the reason.
* Calls written for older versions (without callback) work exactly as before.

**IDs are strings.** Lua numbers are doubles and cannot hold a snowflake. Always pass and store IDs as strings (`"175928847299117063"`). The library never converts them.

**Reasons.** Functions that map to audit-log actions accept an optional `reason` before the callback: `disFlip.kickMember(token, guild, user, "spamming", cb)`.

**Tokens.** `"TOKEN"` and `"Bot TOKEN"` are both accepted everywhere.

**Debug output.** `disFlip.debug = false` by default (quiet). Successful calls print nothing (the old versions printed `Message sent! HTTP 200` and the whole response body). Set `disFlip.debug = true` to log every request, response status, rate-limit wait and Gateway event. A failed request is *always* printed if it has no callback that could receive the error; give it a callback and the failure is yours to handle.

**Errors in your code.** Exceptions in your callbacks, hooks and command handlers are caught and reported with `ErrorNoHalt`, so one broken handler cannot stop the Gateway or the request queue.

**Rate limits.** Handled for you, see [Request layer](#request-layer).

**JSON quirks.** `util.TableToJSON` drops `nil` fields, turns `{}` into `[]` and has no `null`. The library encodes request bodies with its own encoder: use `disFlip.null` for JSON `null`, `disFlip.json.object({})` for an empty object and `disFlip.json.array({})` for an empty array.

---

## 📦 Library: `lib.lua`

```lua
_G.disFlip = {}
```

### Request layer

#### `disFlip.request(token, opts, callback)`

The one function all helpers use. Use it for endpoints the library has no helper for.

```lua
disFlip.request(token, {
    method = "POST",
    path = "/channels/123/messages",   -- below /api/v10
    query = { wait = true },           -- optional, becomes ?wait=true
    body = { content = "hi" },         -- table (JSON) or string
    reason = "audit log text",         -- optional X-Audit-Log-Reason
}, function(success, data, status, headers) end)
```

* **Rate limits.** Requests are queued per route and per resource (channel / guild / webhook). The `X-RateLimit-*` headers are used to wait until a bucket resets *before* hitting it. On `429` the request waits `Retry-After` and is repeated (up to `disFlip.maxRetries`, default 5, then the 429 is reported). A global `429` pauses every request. Independently of 429s the queue keeps your bot below 45 requests per second.
* Requests of one bucket are sent in order.
* Buckets and the 45 requests per second limit are kept **per token**: two bots in one server do not slow each other down. Webhook routes (interaction followups and edits) are bucketed per webhook id **and** token, so the followups of one interaction never delay another one.
* `disFlip.queueSize()` returns how many requests are waiting. A bucket holds at most `disFlip.maxQueueSize` (default 1000) requests; a request that does not fit fails at once with `status = 0` and `data.error = "queue_full"`, so a bot under a long rate limit cannot grow memory without bound. `disFlip.cancelQueued(token)` fails the queued (not yet sent) requests of one bot with `data.error = "cancelled"` and returns how many (`bot:Shutdown()` uses it).
* `disFlip.request` raises a readable error for a bad `opts`, a `path` that does not start with `/`, a missing token (except with `noAuth`) and a callback that is not a function.
* `blocking = true` makes `reqwest` block the server thread until the answer is there. It is used internally by the legacy functions that return a value (`dsBot(token)`, `msgRead`, `getGuildMembers`). A blocking request skips the queue and our own 45/s limit and is sent at once. Only if Discord itself announced a limit (a `429` or an empty bucket) does it have to wait; it then completes asynchronously, see the notes at `msgRead` and `dsBot(token)`.
* **Configuration.** `disFlip.apiBase` (default `https://discord.com/api/v10`, e.g. for a proxy or a test server) and `disFlip.userAgent` (default `DiscordBot (https://github.com/Zynarix/disFlip, 1.0)`, the format Discord requires for bots) are read for every request and for the Gateway handshake.
* **Text encoding.** Request bodies are always valid UTF-8: invalid byte sequences (e.g. a player name cut in the middle of a character) are replaced by U+FFFD instead of making Discord answer `400`. `disFlip.sanitizeUtf8(s)` does the same for your own strings.

### Legacy functions

The signatures are unchanged and old code keeps working, but a few behaviours differ from the very first version of the library: successful calls are quiet (no more `Message sent! HTTP 200` and response body printing, see `disFlip.debug`), failures go to your callback or are printed, `getGuildMembers` is paginated and no longer appends `#0`, `msgRead` is limited to 50 messages and `awaitMsg` returns its timer name. Details below.

#### `disFlip.auth(token, callback)`

```lua
disFlip.auth(token, function(success, data, status) end)
```

Fetches `/users/@me`. `data.error` is filled on failure.

#### `disFlip.sendMessage(token, channel, msg, embed, callback)`

```lua
disFlip.sendMessage(token, channelId, "Hello", embedTable)
disFlip.sendMessage(token, channelId, "Hello", { embed1, embed2 })   -- several embeds
```

* **embed** - an embed table, a builder (see below) or an array of up to 10 of them.

#### `disFlip.formatEmbed(title, desc, color, footer)`

Returns a table with `title`, `description`, `color`, `footer` and `timestamp` (now). Unchanged; for more options use the [embed builder](#embeds).

#### `disFlip.createChannel(token, guild, name, category, access, callback)`

Text channel. `category` (optional) is the parent category id, `access` optional permission overwrites (see `disFlip.permissionOverwrite`). Without a category no `parent_id` is sent (older versions sent the string `"nil"`).

#### `disFlip.deleteChannel(token, channel, callback)`

#### `disFlip.msgRead(token, channel, callback)`

```lua
local messages = disFlip.msgRead(token, channelId, function(msgs) end)
```

Up to 50 messages. Returns them and also passes them to `callback(messages)` (the old callback style, not `success, data`). For the new style use `disFlip.getMessages`.

The request is sent at once and blocks until the answer is there, so the returned list is complete. Only if Discord asked the library to wait (HTTP `429`, empty bucket) the answer cannot arrive before the function returns: the returned table is then still empty and is **filled in place** (the very same table, and `callback` is called) when the answer arrives. Code that needs the messages in that case should use the callback.

#### `disFlip.awaitMsg(token, channel, callback)`

> ⚠ **Deprecated.** It polls the REST API once per second. Use the gateway instead: `bot:WaitFor("MESSAGE_CREATE", { channel_id = id }, 30, cb)`. Using it prints a one-time note with this advice (`disFlip.deprecationWarnings = false` hides it). It keeps working, but stops by itself after `disFlip.awaitMaxPolls` polls (default 3600, nil = never) so a forgotten wait cannot poll forever, and the callback must be a function.

Calls `callback(newMessages)` once when new messages appear and stops. It now asks only for messages *after* the newest one (`?after=`) and returns the timer name, so you can cancel it with `timer.Remove(name)`. A failing poll prints `Await messages error: HTTP <status>` (as `msgRead` always did); polling stops for good on `401`, `403` and `404` (bad token, missing access, unknown channel) and continues after transient errors.

#### `disFlip.getGuildMembers(token, guild, callback)`

```lua
disFlip.getGuildMembers(token, guildId, function(members) end)
-- members[userId] = { username = "alice", roles = { "Admin", "Member" } }
```

Now **paginated**: it fetches members 1000 per page (`?limit=1000&after=<last id>`) until the list is complete, so guilds above 1000 members work. Only the first page request blocks the server thread; further pages and the role lookup are normal queued requests (a guild with 50,000 members would otherwise freeze the server for 50 sequential HTTP calls), so for big guilds the callback is called after the function has returned. `username` is `name#1234` only for accounts that still have a discriminator, others are just `name` (the old `#0` suffix is gone). Needs the `GUILD_MEMBERS` privileged intent.

For the raw list: `disFlip.listGuildMembers(token, guild, { limit = 1000, after = id, single = false, blocking = false }, function(success, members, status) end)`.

### Messages

| Function | Purpose |
| --- | --- |
| `sendMessageEx(token, channel, payload, cb)` | Send a string or a payload table (`content`, `embeds` or `embed`, `components`, `allowed_mentions`, `tts`, `flags`, ...) |
| `replyMessage(token, channel, message, payload, cb)` | Reply with `message_reference`. `mention_author = false` stops the reply ping. Works even if the original was deleted. |
| `getMessage(token, channel, message, cb)` | One message |
| `getMessages(token, channel, { limit, before, after, around }, cb)` | Up to 100 messages |
| `editMessage(token, channel, message, payload, cb)` | Edit (only given fields change; `components = {}` removes components; `flags = 4` suppresses embeds) |
| `deleteMessage(token, channel, message, reason?, cb)` | Delete one |
| `bulkDelete(token, channel, ids, reason?, cb)` | Delete many. Removes duplicates, skips messages older than 14 days, splits into batches of 100. `cb(success, { deleted = n, skipped = {ids} }, status)` |
| `crosspostMessage(token, channel, message, cb)` | Publish from an announcement channel |
| `addReaction(token, channel, message, emoji, cb)` | `emoji` is a unicode emoji or `"name:id"` for custom emoji (URL-encoded for you) |
| `removeReaction`, `removeUserReaction(..., emoji, user, cb)`, `removeAllReactions(..., emoji?, cb)`, `getReactions` | |
| `pinMessage`, `unpinMessage`, `getPins(token, channel, { limit, before }, cb)` | Pins (uses the `/messages/pins` endpoints) |
| `triggerTyping(token, channel, cb)` | "Bot is typing..." for ~10 s |

```lua
disFlip.replyMessage(token, channelId, messageId, {
    content = "Got it",
    mention_author = false,
    allowed_mentions = disFlip.allowedMentions({ parse = {} }),   -- nobody gets pinged
})
```

**Allowed mentions.** `disFlip.allowedMentions({ parse = {"users"}, users = {ids}, roles = {ids}, replied_user = bool })` builds the object. `disFlip.noMentions` pings nobody. Set `disFlip.defaultAllowedMentions = disFlip.noMentions` to apply it to every message built through the payload helpers (`sendMessageEx`, `replyMessage`, `editMessage`, interaction responses, webhooks) that has no `allowed_mentions` of its own. Recommended whenever you echo user text.

### Guilds, channels and members

| Function | Purpose |
| --- | --- |
| `getChannel(token, channel, cb)`, `getGuild(token, guild, withCounts?, cb)`, `getGuildChannels`, `getGuildRoles` | Read |
| `getMember(token, guild, user, cb)`, `searchMembers(token, guild, query, limit?, cb)` | Members |
| `editMember(token, guild, user, data, reason?, cb)`, `setNickname(token, guild, user, nick, reason?, cb)` | `nick = nil` resets |
| `addRole`, `removeRole(token, guild, user, role, reason?, cb)` | Roles |
| `kickMember(token, guild, user, reason?, cb)` | Kick |
| `banMember(token, guild, user, { delete_message_seconds = 0..604800, reason = "" }, cb)`, `unbanMember`, `getBans` | Ban |
| `timeoutMember(token, guild, user, seconds, reason?, cb)` | Timeout (max 28 days, `nil`/`0` removes it) |
| `createDM(token, user, cb)`, `sendDM(token, user, payload, cb)` | Direct messages |
| `createChannelEx(token, guild, opts, cb)` | Any type: `{ name, type, parent_id, topic, nsfw, bitrate, user_limit, position, permission_overwrites, ... }` |
| `createVoiceChannel`, `createCategory`, `createForumChannel` | Shortcuts |
| `editChannel(token, channel, data, reason?, cb)` | Modify (`disFlip.null` clears a field such as `parent_id`) |

`disFlip.channelTypes` has `GUILD_TEXT`, `GUILD_VOICE`, `GUILD_CATEGORY`, `GUILD_ANNOUNCEMENT`, `PUBLIC_THREAD`, `PRIVATE_THREAD`, `GUILD_STAGE_VOICE`, `GUILD_FORUM`, `GUILD_MEDIA`, ...

```lua
disFlip.createChannelEx(token, guild, {
    name = "staff", type = disFlip.channelTypes.GUILD_TEXT, parent_id = "123",
    permission_overwrites = {
        disFlip.permissionOverwrite(guild, "role", nil, "VIEW_CHANNEL"),          -- @everyone: deny view
        disFlip.permissionOverwrite("456", "role", { "VIEW_CHANNEL", "SEND_MESSAGES" }),
    }
}, function(ok, channel) print(ok and channel.id) end)
```

### Threads

| Function | Purpose |
| --- | --- |
| `startThread(token, channel, { name, auto_archive_duration, type, invitable }, cb)` | Thread without a message (default public) |
| `startThreadFromMessage(token, channel, message, name or opts, cb)` | Thread from a message |
| `createForumPost(token, channel, { name, message = "text or payload", applied_tags = {...} }, cb)` | Post in a forum / media channel |
| `joinThread`, `leaveThread`, `addThreadMember`, `removeThreadMember`, `getThreadMembers` | Members |
| `getActiveThreads(token, guild, cb)`, `getArchivedThreads(token, channel, "public"/"private", { before, limit }, cb)` | Lists |
| `archiveThread(token, thread, locked?, cb)` | Archive |

### Webhooks

```lua
disFlip.createWebhook(token, channel, "Relay", nil, function(ok, hook)
    -- hook.id and hook.token
    disFlip.executeWebhook(hook.id, hook.token, { content = "Hello", username = "Server" }, { wait = true })
end)
```

`executeWebhook(webhookId, webhookToken, payload, { wait, thread_id }, cb)` needs no bot token. Also `editWebhookMessage`, `deleteWebhookMessage`, `getChannelWebhooks`, `deleteWebhook`.

### Formatting, escaping and limits

Text that comes from players must never be able to ping `@everyone` or break your formatting.

```lua
disFlip.escapeMentions(text)       -- "@everyone", "@here", <@id>, <@&id> no longer ping (a zero width space is inserted)
disFlip.escapeMarkdown(text)       -- * _ ~ ` | > \ [ ] ( ) and "# ", "- ", "1. " at a line start are escaped
disFlip.safeText(text)             -- both
disFlip.sendMessageEx(token, channel, { content = playerText, escape_mentions = true })   -- escapes AND sets allowed_mentions to "nobody"

disFlip.bold(s) italic underline strike spoiler quote inlineCode codeBlock(s, lang) hyperlink(text, url, preview?)
disFlip.timestampTag(os.time(), "R")      --> "<t:1700000000:R>"; styles t T d D f F R or names ("relative", "longDate", ...)
disFlip.parseMentions(text)               --> { users = {..}, roles = {..}, channels = {..}, everyone = bool }
disFlip.parseEmoji("<:party:123>")        --> { name = "party", id = "123", animated = false }
```

The reaction functions accept `"👍"`, `"name:id"` and `"<:name:id>"`; an empty emoji raises an error.

**Discord limits.** Every payload built through the payload helpers (`sendMessage`, `sendMessageEx`, `replyMessage`, `editMessage`, interaction responses, webhooks, forum posts) is checked against Discord's limits: 2000 characters of content, 10 embeds, 6000 characters over all embeds, embed title/description/field limits, 25 fields, 5 action rows (40 with the components-v2 flag), 5 items per row, 3 stickers, webhook username 80. `disFlip.limits` holds the numbers. What happens to a payload that breaks one is decided by `disFlip.limitMode`:

| `limitMode` | |
| --- | --- |
| `"warn"` (default) | a readable warning is printed once per problem, the payload is sent unchanged (Discord answers `400`) |
| `"truncate"` | warning, then content and embed texts are cut to fit and extra embeds are dropped |
| `"error"` | raises an error before anything is sent |
| `"off"` | no checking |

`disFlip.validatePayload(payload)` returns the list of problems without sending anything. `disFlip.splitMessage(text, limit?)` splits a long text at line breaks (then spaces) without cutting UTF-8 characters; `disFlip.sendLong(token, channel, text | payload, cb)` sends the pieces one after another (embeds and components go with the last one; `cb(success, listOfMessages, status)`).

**Argument checks.** A missing or malformed id in a REST path (`nil`, `""`, `"1/../2"`, `"1?x=y"`) raises an error instead of silently calling another endpoint. `disFlip.request` checks `opts`, `opts.path`, the token and the callback; `startGateway`/`initWss` check token and intents; command options, choices, text inputs and selects are validated (see [Interactions](#interactions)). Errors name the problem and the argument.

### More REST

| Function | Purpose |
| --- | --- |
| `getUser(token, user, cb)`, `getBotGuilds(token, { limit, before, after, with_counts }, cb)`, `leaveGuild(token, guild, cb)` | Users and the bot's guilds |
| `createRole(token, guild, { name, permissions = {"KICK_MEMBERS"} \| number, color = "#ff0000", hoist, mentionable, reason }, cb)`, `editRole(token, guild, role, opts, cb)`, `deleteRole(token, guild, role, reason?, cb)` | Roles |
| `createInvite(token, channel, { max_age, max_uses, temporary, unique, reason }, cb)`, `getChannelInvites`, `getGuildInvites`, `deleteInvite(token, code, reason?, cb)` | Invites |
| `getEmojis`, `createEmoji(token, guild, name, dataUri, reason?, cb)`, `deleteEmoji` | Emojis |
| `getAuditLog(token, guild, { user_id, action_type, before, after, limit }, cb)` | Audit log |
| `editGuild(token, guild, data, reason?, cb)`, `moveMember(token, guild, user, voiceChannel \| nil, reason?, cb)` | |
| `getWebhook(id, webhookToken, cb)`, `getWebhookMessage(id, webhookToken, message, cb)` | Webhooks (no bot token) |

**Audit log reasons.** Every function that maps to an audit-log action takes an optional `reason` (sent as `X-Audit-Log-Reason`, URL-encoded and cut to Discord's 512 characters): `kickMember`, `banMember` (in `opts.reason`), `unbanMember`, `addRole`, `removeRole`, `editMember`, `setNickname`, `timeoutMember`, `deleteMessage`, `bulkDelete`, `pinMessage`, `unpinMessage`, `editChannel`, `deleteChannel(token, channel, cb, reason?)`, the role / invite / emoji / guild functions, and `createChannelEx` / `startThread` (in `opts.reason`).

### Errors in your code

Callbacks, hooks, command handlers and `WaitFor` filters are run protected. An error is printed with `ErrorNoHalt` including a traceback and **what was running** (`error in hook MESSAGE_CREATE (bot3:MESSAGE_CREATE): ...`, `error in handler of interaction ban: ...`) and never stops the library or the other handlers. Set `disFlip.onError = function(err, label, traceback) end` to also send those errors somewhere else (a log file, a Discord channel). An error inside `onError` itself is ignored.

### Embeds

```lua
local e = disFlip.embed()
    :setTitle("Server status"):setDescription("All good")
    :setColor(disFlip.color("#43b581")):setUrl("https://example.com")
    :setAuthor("Bot", "https://example.com", "https://example.com/a.png")
    :setThumbnail("https://example.com/t.png"):setImage("https://example.com/i.png")
    :addField("Players", "12/64", true):addField("Map", "gm_construct", true)
    :setFooter("disFlip", "https://example.com/f.png"):setTimestamp()   -- now

disFlip.sendMessage(token, channel, nil, { e, disFlip.formatEmbed("Second", "embed", 0xFF0000, "footer") })
```

The builder *is* the embed table, pass it anywhere an embed is accepted. Texts are cut to Discord's limits (title 256, description 4096, field name 256, field value 1024, footer 2048, author 256; characters, not bytes). More than 25 fields raises an error. `e:length()` returns the character count Discord counts against its 6000 limit (all embeds of one message together), `e:build()` a plain table copy.

### Utilities

```lua
disFlip.mentionUser("1")      --> "<@1>"
disFlip.mentionRole("2")      --> "<@&2>"
disFlip.mentionChannel("3")   --> "<#3>"
disFlip.timestampTag(os.time(), "R")   --> "<t:1700000000:R>"   (t T d D f F R or "relative", "longDate" ...; raises on a bad time)
disFlip.emojiTag("party", "123", false)   --> "<:party:123>"

disFlip.snowflakeToTimestamp("175928847299117063")   --> 1462015105.796 (unix seconds)
disFlip.timestampToSnowflake(os.time() - 3600)       --> "..." (for ?before= / ?after=)
disFlip.compareSnowflakes(a, b)                      --> -1 / 0 / 1 (exact, strings)

disFlip.color(255, 0, 0) / disFlip.color("#ff0000") / disFlip.color(0xFF0000)
```

**Permissions.** `disFlip.permissions` has every flag (`SEND_MESSAGES`, `MANAGE_ROLES`, `MODERATE_MEMBERS`, `PIN_MESSAGES`, ...). Values are below 2^53, so they are exact.

```lua
-- Combine with permissionString, NOT with "+": adding the same flag twice would corrupt the mask.
local mask = disFlip.permissionString("SEND_MESSAGES", "VIEW_CHANNEL")   --> "3072" (string for the API)
disFlip.hasPermission(member.permissions, "BAN_MEMBERS")                 --> true/false (ADMINISTRATOR counts as all)
disFlip.permissionOverwrite(id, "role" | "member", allow, deny)          --> overwrite table
```

### Interactions

Slash commands arrive through the Gateway as `INTERACTION_CREATE`. The convenient way is [`dsBot`](#slash-commands-and-interactions-with-dsbot); everything is also available directly.

**Defining and registering commands**

```lua
local cmd = disFlip.slashCommand("ban", "Ban a member", {
    disFlip.option("string", "reason", "Why"),                                  -- optional
    disFlip.option("user", "target", "Who", { required = true }),               -- required options are sorted first
}, { default_member_permissions = disFlip.permissions.BAN_MEMBERS })

disFlip.registerCommands(token, nil, { cmd }, nil, cb)          -- global (can take up to an hour to show up)
disFlip.registerCommands(token, nil, { cmd }, guildId, cb)      -- one guild (instant, good for testing)
```

* `registerCommands` **replaces all commands** of that scope (bulk overwrite). `registerCommand`, `getCommands`, `deleteCommand` work on single commands.
* The application id (second argument) may be `nil`; it is looked up once with `/applications/@me`.
* `disFlip.option(type, name, description, opts)`: types `string integer number boolean user channel role mentionable attachment subcommand group`; `opts` can hold `required`, `choices` (plain values or `{ name =, value = }`), `min_value`, `max_value`, `min_length`, `max_length`, `channel_types`, `autocomplete`, `options` (for subcommands). Names must be lowercase, at most 32 characters. Mistakes raise a clear error: choices only on string / integer / number options, choice values of the right type (string vs number, at most 100 characters), at most 25 choices / options, `choices` and `autocomplete` together, `autocomplete` on other types.
* `disFlip.userCommand(name, extra?)` / `disFlip.messageCommand(name, extra?)` define right-click **context menu** commands. Their names may contain capitals and spaces (`"Show Profile"`), 1 to 32 characters; there is no description and there are no options. The target is `ctx:GetTarget()` (a user and member, or a message).
* `disFlip.validateCommands(list)` returns the problems Discord would reject (a name defined twice per type, more than 100 slash / 15 user / 15 message commands); `registerCommands` prints them as warnings before sending.

**Autocomplete.** Mark an option with `autocomplete = true`, answer with the choices that match what the user has typed so far:

```lua
bot:SlashCommand("tag", "Show a tag", { disFlip.option("string", "name", "Tag name", { autocomplete = true }) }, function(ctx)
    ctx:Reply(tags[ctx:GetOption("name")] or "unknown tag")
end)
bot:OnAutocomplete("tag", function(ctx)
    ctx:AutocompleteFrom({ "rules", "faq", "ranks", "donate" })          -- filters by ctx.focused.value
end)
```

`disFlip.filterChoices(choices, typed, max?)` does the filtering (names that start with the text first, then names that contain it, case-insensitive, at most 25) and `ctx:Autocomplete(list)` sends any list: more than 25 choices are cut (with a one-time warning), names and values are cut to 100 characters, numbers stay numbers.

**Responding.** Interaction responses need no bot token and are not part of the global rate limit. You have **3 seconds** to respond to an interaction, and 15 minutes for followups after that.

| Function | Callback type |
| --- | --- |
| `interactionReply(interaction, payload, ephemeral?, cb)` | message (4) |
| `interactionDefer(interaction, ephemeral?, cb)` | "thinking..." (5) |
| `interactionDeferUpdate(interaction, cb)` | components: acknowledge silently (6) |
| `interactionUpdate(interaction, payload, cb)` | components: edit the message (7) |
| `interactionAutocomplete(interaction, choices, cb)` | autocomplete choices (8, max 25) |
| `interactionModal(interaction, modal, cb)` | modal (9) |
| `interactionEditOriginal`, `interactionDeleteOriginal`, `interactionGetOriginal` | the first response |
| `interactionFollowup(interaction, payload, ephemeral?, cb)`, `interactionEditFollowup`, `interactionDeleteFollowup` | more messages |

`ephemeral = true` makes the message visible only to the user who triggered the interaction.

Discord decides whether a response is ephemeral when the interaction is *acknowledged* and ignores flags on later edits. That is why `ctx:Reply(payload, true)` after a **public** defer (an explicit `ctx:Defer()` or the router's auto-defer) deletes the public "thinking..." message and sends the answer as an ephemeral followup; after `ctx:Defer(true)` it simply edits the (already ephemeral) message. Edits and followups of a context wait until the request that acknowledged the interaction has been answered, so they can no longer overtake it and fail with `404 Unknown Webhook`.

**Options order.** Discord rejects a command whose required options come after optional ones. `disFlip.slashCommand`, `disFlip.option` (for `options = ...` of subcommands and groups) and `registerCommand(s)` sort required options first at **every** nesting level. Subcommands and groups keep their order.

**Components.**

```lua
local row = disFlip.actionRow(
    disFlip.button("Accept", "SUCCESS", "accept:42"),
    disFlip.button("Decline", "DANGER", "decline:42"),
    disFlip.button("Rules", "LINK", "https://example.com/rules")      -- link buttons take a url, send no interaction
)
local menu = disFlip.actionRow(disFlip.stringSelect("color", {
    disFlip.selectOption("Red", "red", "A warm color"), "Blue"         -- plain strings work too
}, { placeholder = "Pick", max_values = 1 }))

disFlip.sendMessageEx(token, channel, { content = "Choose", components = { row, menu } })
```

Styles: `PRIMARY SECONDARY SUCCESS DANGER LINK`. Also `userSelect`, `roleSelect`, `mentionableSelect`, `channelSelect(id, { channel_types = {0} })`. An action row holds up to 5 buttons **or** one select; the library raises an error otherwise, as it does for custom ids over 100 characters, select `min_values` / `max_values` outside 0-25 (or min above max), text input `style` other than `"short"` / `"paragraph"`, `max_length` outside 1-4000 and an inconsistent `min_length`. Placeholders are cut to 100 (text input) / 150 (select) characters.

**Modals.**

```lua
local modal = disFlip.modal("report", "Bug report", {
    disFlip.textInput("what", "What happened?", "paragraph", { max_length = 500 }),
    disFlip.textInput("where", "Where?", "short", { required = false }),
})
ctx:Modal(modal)                      -- as the first response
-- on submit: ctx.fields = { what = "...", where = "..." }   (disFlip.modalValues(data))
```

Text inputs and selects are wrapped in `Label` components automatically (the text you pass is the label). You can also build `disFlip.label(text, component, description)` yourself. A modal holds 1 to 5 components and can only be the first response.

**Context** (`disFlip.newContext(token, interaction)`, created for you by the router):

| Field / method | |
| --- | --- |
| `ctx.user`, `ctx.member`, `ctx.guild_id`, `ctx.channel_id`, `ctx.locale`, `ctx.interaction` | who and where |
| `ctx.name`, `ctx.subcommand`, `ctx.group`, `ctx:CommandPath()` | `"admin users ban"` |
| `ctx.options` / `ctx:GetOption(name, default)` | option values |
| `ctx:GetResolved(name)` | user (and member) / channel / role / attachment of an option |
| `ctx:GetTarget()` | target of a user / message context menu command |
| `ctx.customId`, `ctx.values`, `ctx.message` | components (`values` = selected options) |
| `ctx.fields`, `ctx.customId` | modal submit |
| `ctx.focused` | autocomplete: `{ name, value, type }` |
| `ctx:GetUser(name)`, `ctx:GetChannel(name)`, `ctx:GetRole(name)`, `ctx:GetAttachment(name)` | shortcuts for `GetResolved` (`GetUser` also returns the member) |
| `ctx:HasPermission(flag)` | permissions of the invoking member in that channel |
| `ctx:IsGuild()`, `ctx:RequireGuild(msg?)`, `ctx:RequirePermission(flag, msg?)` | guards: they answer ephemeral and return `false` when the check fails: `if not ctx:RequireGuild() then return end` |
| `ctx:Reply(payload, ephemeral?, cb)` | first call responds, later calls become followups (after `Defer` the first reply edits the "thinking..." message) |
| `ctx:Defer(ephemeral?)`, `ctx:DeferUpdate()` | acknowledge now, answer later |
| `ctx:Update(payload)` | components: edit the message the component is on |
| `ctx:Edit(payload)`, `ctx:Delete()`, `ctx:Followup(payload, ephemeral?)` | |
| `ctx:Modal(modal)`, `ctx:Autocomplete(choices)`, `ctx:AutocompleteFrom(choices)` | |
| `ctx:Send(payload)` | plain channel message with the bot token |

**Router.** `local r = disFlip.createRouter(token, { autoDefer = 2.5, errorReply = "..." })`, then `r:command("name" | "name sub" | "name group sub", fn)`, `r:component("custom_id" | "prefix*" | matcherFn, fn)`, `r:modal(...)`, `r:autocomplete(command, fn)`, and `r:attach(gateway)`.

* If a handler has not answered after `autoDefer` seconds (default 2.5, `false` disables) the router acknowledges the interaction for it, so the 3 second window is never missed; your later `ctx:Reply` then edits that message (or, with `ephemeral = true`, replaces it with an ephemeral followup, see above).
* `r:userCommand(name, fn)` and `r:messageCommand(name, fn)` register right-click command handlers; they are matched by the command type, so a slash, a user and a message command may share a name.
* `r.onUnhandled = function(ctx) end` is called for an interaction without a handler.
* If a handler throws before answering, the user gets `errorReply` as an ephemeral message and the error is logged with the name of the handler.
* `r:shutdown()` detaches the router from the gateway and removes the auto-defer timers that are still waiting (`bot:Shutdown()` calls it).

### Gateway

#### `disFlip.startGateway(token, intents, opts)`

```lua
local gw = disFlip.startGateway(token, intents, { cache = true, presence = {...}, shard = {0, 1} })
```

* **intents** - bit mask, default `disFlip.intents.ALL`.
* Returns a gateway object that **stays valid across reconnects**. The old usage `con["MESSAGE_CREATE"] = fn` and `con.callback.MESSAGE_CREATE = fn` still receives events.
* `opts.cache = true` enables the [cache](#cache). `opts.presence` is sent when the bot identifies.

What it does for you:

* **Heartbeat** exactly as specified: first beat after `interval * random`, then every interval, `d` is the last sequence number (or `null` before the first event). A heartbeat request from Discord (op 1) is answered at once.
* **ACK control**: if a heartbeat is not acknowledged the connection is considered dead (zombie), dropped and re-established.
* **Resume** (op 6) with `session_id`, `resume_gateway_url` and the last `seq` after op 7 (reconnect), after op 9 with `d = true`, and after disconnects. Op 9 with `d = false` and close codes 4007/4009 start a fresh session (identify) after the 1-5 second pause Discord asks for.
* **Reconnect with exponential backoff**: 1 s, 2 s, 4 s ... up to 60 s (plus up to 20 % jitter); the counter resets once the bot is connected again. Tunable: `disFlip.reconnectBase`, `disFlip.reconnectMax`, `disFlip.reconnectJitter`.
* **Fatal close codes** (4004 bad token, 4010 / 4011 shard problems, 4012 API version, 4013 invalid intents, 4014 disallowed intents) do **not** retry: the reason is printed (4014: "enable the privileged intent in the Developer Portal") and the `GATEWAY_FATAL` event is fired. See the note below for builds of `gwsockets` that do not report close codes.
* No leaked timers: every connection has its own heartbeat timers, all removed when it ends; callbacks of an old socket are ignored.
* A connection that never sends HELLO within 30 s (`disFlip.helloTimeout`) is dropped and retried.
* `opts.url` overrides the gateway URL, `opts.shard = { id, count }` is sent when identifying.

> The `gwsockets` callback `onDisconnected` does not report a close code in the version documented upstream, so the codes above cannot be read. Discord sends them right after `IDENTIFY`, therefore the library also counts connections that were closed **after IDENTIFY and before READY** (not counting Discord's own op 9 pauses). After `disFlip.maxIdentifyFailures` of them in a row (default 5) it gives up exactly like on a fatal code: it prints a message naming the likely causes (wrong token, invalid or not enabled privileged intents), fires `GATEWAY_FATAL` (`{ reason = ... }`, no `code`) and stops. Without this a wrong token would send a fresh IDENTIFY every minute and Discord resets tokens that exceed 1000 IDENTIFYs a day. The counter starts over after every successful READY. If your build of `gwsockets` passes `(code, reason)`, the fatal codes stop the loop at the first attempt.

Pseudo events you can hook: `GATEWAY_DISCONNECT` (`{ code, reason, willReconnect }`) and `GATEWAY_FATAL`.

**Gateway object methods**

| Method | |
| --- | --- |
| `gw:AddHook(event, fn)` / `gw:AddHook(event, id, fn)` | several hooks per event, run in order; same `id` replaces; returns the id. Event `"*"` receives every event as `fn(data, eventName)`. `event` may be a list of names and `fn` a list of functions, see [Hooks by name](#hooks-by-name). |
| `gw:AddHooks({ EVENT = fn \| list })` | register a table of hooks, returns `{ EVENT = id }` |
| `gw:RemoveHook(event, idOrFn)` | the id of a list removes the whole list |
| `gw:OnMessage`, `OnMessageUpdate`, `OnMemberJoin`, `OnMemberLeave`, `OnReaction` | handlers that receive [objects](#event-objects) |
| `gw:WaitFor(event, filter, timeout, callback)` | wait for one matching event: `filter` is `function(data) -> bool`, a table of fields that must be equal, or `nil`. `callback(data)` or `callback(nil, "timeout")`. Inside a coroutine leave the callback out and it returns `data` (or `nil, "timeout"`). Returns a handle with `:cancel()`. |
| `gw:setPresence(status, activity, opts)` | op 3. `status`: `online idle dnd invisible`; `activity`: a string, `disFlip.activity(name, "PLAYING"/"WATCHING"/"LISTENING"/"COMPETING"/"STREAMING"/"CUSTOM")` or a list. Remembered for re-identify. |
| `gw:requestGuildMembers(guild, { query, limit, user_ids, presences, timeout }, cb)` | op 8, `cb(success, members)` after the last chunk. Needs `GUILD_MEMBERS`. |
| `gw:ClearHooks(event?)` | remove the hooks of one event, or all of them |
| `gw:close()` / `gw:Shutdown()` | close for good, the bot goes offline, no reconnect. Removes every timer, pending `WaitFor` callbacks get `(nil, "closed")` and pending `requestGuildMembers` callbacks `(false, members, "closed")`. A `WaitFor` on a closed gateway answers `"closed"` at once. Safe to call twice. |
| `gw.user`, `gw.applicationId`, `gw.latency` | from READY / heartbeat ACK |

Event hooks are called with the event's `d` payload, see [Gateway events](https://discord.com/developers/docs/topics/gateway-events).

```lua
gw:WaitFor("MESSAGE_CREATE", function(m) return m.author.id == userId and m.channel_id == channelId end, 30, function(m, err)
    if err then print("no answer") else print("got: " .. m.content) end
end)

-- or in a coroutine
coroutine.wrap(function()
    local m, err = gw:WaitFor("MESSAGE_CREATE", { channel_id = channelId }, 30)
end)()
```

#### Cache

Off by default. With `{ cache = true }` the gateway keeps guilds, channels (and threads), roles and members up to date from `GUILD_CREATE`, `GUILD_UPDATE`, `GUILD_DELETE`, `CHANNEL_*`, `THREAD_*`, `GUILD_ROLE_*`, `GUILD_MEMBER_*` and `GUILD_MEMBERS_CHUNK`.

```lua
gw.cache:getGuild(id)            gw.cache:getChannel(id)
gw.cache:getRole(guild, role)    gw.cache:getMember(guild, user)
gw.cache:guildCount()
```

* **Size limits.** `disFlip.cacheLimits = { members = 25000, channels = 5000, guilds = 5000 }` bounds the cache (members and channels per guild); when a limit is reached an arbitrary older entry is dropped to make room. `{ cache = { limits = { members = 1000 } } }` sets limits for one gateway and `{ cache = { members = false } }` stores no members at all (guilds, channels and roles are still kept). The cache is a convenience for lookups, never the source of truth: a missing entry just means "ask the REST API".
* Only members that Discord sends are cached (`GUILD_CREATE` members depend on your intents and guild size; use `requestGuildMembers` for the rest).
* Hooks for `*_CREATE` / `*_UPDATE` see the cache *already updated*; hooks for `*_DELETE` / `*_REMOVE` still see the old object and it is dropped afterwards.
* A guild that goes unavailable keeps its data (`guild.unavailable = true`).
* **READY clears the cache.** Every READY starts a new session (first connect, or identifying again after an invalid session / close code 4007, 4009); guilds the bot left, and channels, roles and members deleted in the meantime, would otherwise stay in the cache forever because Discord does not send delete events for them. The cache is refilled by the `GUILD_CREATE` events that follow. A resume (`RESUMED`) keeps the cache. `gw.cache:clear()` empties it by hand and `disFlip.createCache()` builds a standalone cache (`cache:handle(eventName, data)`).

#### Intents

Discord Gateway intents control which events your bot receives. Combine them with `+`, each flag once:

```lua
local intents = disFlip.intents.GUILD_MESSAGES + disFlip.intents.GUILD_MEMBERS
```

| Intent             | Value      |
| ------------------ | ---------- |
| `GUILDS`           | `2^0`      |
| `GUILD_MEMBERS` *(privileged)* | `2^1` |
| `GUILD_MODERATION` | `2^2`      |
| `GUILD_MESSAGES`   | `2^9`      |
| `MESSAGE_CONTENT` *(privileged)* | `2^15` |
| `ALL`              | `56052435` |

The table also has `GUILD_EXPRESSIONS`, `GUILD_INTEGRATIONS`, `GUILD_WEBHOOKS`, `GUILD_INVITES`, `GUILD_VOICE_STATES`, `GUILD_PRESENCES` *(privileged)*, `GUILD_MESSAGE_REACTIONS`, `GUILD_MESSAGE_TYPING`, `DIRECT_MESSAGES`, `DIRECT_MESSAGE_REACTIONS`, `DIRECT_MESSAGE_TYPING`, `GUILD_SCHEDULED_EVENTS`, `AUTO_MODERATION_*` and the poll intents. `ALL` is the legacy constant `56052435`, kept unchanged for compatibility. Despite its name it is not every intent: it contains the privileged `GUILD_MEMBERS` intent (enable it in the Developer Portal or Discord closes the connection with code 4014) but **not** `MESSAGE_CONTENT`, `GUILD_PRESENCES` and several others. To read message text add `disFlip.intents.MESSAGE_CONTENT` yourself: `disFlip.intents.ALL + disFlip.intents.MESSAGE_CONTENT`.

`disFlip.op` holds the opcodes and close codes.

---

## 🤖 Bot Wrapper: `bot.lua`

### Creating a bot

```lua
local bot = dsBot(token)            -- any number of guilds
local bot = dsBot(token, guildId)   -- with a default guild
```

An invalid token (Discord answers 401) raises an error. `bot.user` / `bot.id` hold the bot's own user. If Discord has just told the library to wait (a global `429`) the answer is not there yet when `dsBot(token)` returns: the bot is created anyway and `bot.user` / `bot.id` are filled in a moment later (the error is only raised for a token that was really rejected, not for a delayed answer). `bot:Auth()` returns `true` / `false`, or `nil` while the answer is pending; `bot:Auth(function(ok) end)` gives the final result.

**Several guilds.** Methods that need a guild (`createChannel`, `Kick`, `Ban`, `AddRole`, `GetMember`, `GetGuildMembers`, ...) use the default guild. Without one they raise a clear error. Use a view for another guild:

```lua
bot:Guild("123456"):Kick(userId, "spam")
```

The view shares token, gateway, handlers and cache with the bot. With the cache on, `bot:CachedGuild(id)` etc. cover every guild the bot is in.

### Methods (legacy, unchanged)

| Method | |
| --- | --- |
| `bot:Auth(cb?)` | Authenticate, returns `true`/`false` (`nil` while the answer is delayed) |
| `bot:SendMsg(channel, msg, embed, cb?)` | Send a message |
| `bot:FormatEmbed(title, desc, color, footer)` | Create an embed |
| `bot:createChannel(name, category, access, cb?)` | Text channel in the default guild |
| `bot:deleteChannel(channel, cb?)` | |
| `bot:ReadMessages(channel, callback)` | Returns the list, see `disFlip.msgRead` |
| `bot:AwaitMessage(channel, callback)` | **Deprecated** polling (one-time note), use `WaitFor`. Stopped by `Shutdown()` |
| `bot:GetGuildMembers(callback)` | Roles by name, paginated |
| `bot:initWss(intents, opts?)` | Start the gateway (`opts`: `cache`, `presence`, `syncCommands`) |
| `bot:AddHook(eventName, callback)` | Register an event hook |

`AddHook` may now be called **before** `initWss` and several times for the same event; it returns an id for `bot:RemoveHook(event, id)` (ids of removed hooks are never reused). `bot:AddHook(event, id, fn)` replaces the hook with that id.

The bot remembers every hook given to `bot:AddHook` / `bot:RemoveHook`. Calling `bot:initWss` again closes the old gateway and registers all of them on the new one, also those added after the first `initWss`. Hooks added directly on a gateway object (`bot.con:AddHook`) belong to that connection only and are not carried over.

### New methods

All accept the optional trailing `callback(success, data, status)` of the function they wrap.

* **Messages** `Send(channel, payload)`, `Reply(channel, message, payload)`, `GetMessage`, `GetMessages`, `EditMsg`, `DeleteMsg`, `BulkDelete`, `Crosspost`, `React`, `Unreact`, `GetReactions`, `Pin`, `Unpin`, `GetPins`, `Typing`, `CreateDM`, `SendDM`, `Embed()`
* **Channels** `CreateChannel(opts)`, `CreateVoiceChannel`, `CreateCategory`, `CreateForumChannel`, `EditChannel`, `GetChannel`, `GetGuildChannels`
* **Threads** `StartThread`, `StartThreadFromMessage`, `CreateForumPost`, `JoinThread`, `LeaveThread`, `AddThreadMember`, `RemoveThreadMember`, `GetActiveThreads`, `GetArchivedThreads`, `ArchiveThread`
* **Guild** `GetGuild`, `GetRoles`, `GetMember`, `SearchMembers`, `EditMember`, `SetNickname`, `AddRole`, `RemoveRole`, `Kick`, `Ban`, `Unban`, `GetBans`, `Timeout`, `ListGuildMembers`
* **Webhooks** `CreateWebhook`, `GetChannelWebhooks`, `DeleteWebhook`, `ExecuteWebhook(id, token, payload, opts, cb)`, `EditWebhookMessage`, `DeleteWebhookMessage` (these need no bot token)
* **More** `SendLong(channel, text, cb)`, `RemoveUserReaction`, `RemoveAllReactions`, `GetThreadMembers`, `GetUser`, `GetBotGuilds`, `LeaveGuild`, `CreateRole`, `EditRole`, `DeleteRole`, `GetEmojis`, `CreateEmoji`, `DeleteEmoji`, `GetAuditLog`, `EditGuild`, `MoveMember`, `GetGuildInvites`, `CreateInvite`, `GetChannelInvites`, `DeleteInvite`
* **Handlers** `OnMessage`, `OnMessageUpdate`, `OnMemberJoin`, `OnMemberLeave`, `OnReaction` (objects with methods, see [Event objects](#event-objects)), `AddHook` with lists, `AddHooks`
* **Lifecycle** `Shutdown()`
* **Gateway** `WaitFor(event, filter, timeout, cb)`, `SetPresence(status, activity)`, `RequestGuildMembers(guild, opts, cb)`, `RemoveHook`, `Close()` (gateway only), `Shutdown()` (everything, see below)
* **Cache** `Cache()`, `CachedGuild(id?)`, `CachedChannel(id)`, `CachedRole(guild?, id)`, `CachedMember(guild?, id)`

### Event objects

The raw event is a plain table. The `On...` handlers hand you the same table with methods added (every Discord field is still there), so `msg.content` keeps working:

```lua
bot:OnMessage(function(msg)
    if msg.content == "!ping" then msg:Reply("pong") end          -- a real reply, does not ping the author
end)

bot:OnMessage(function(msg, cmd, args, argString)                 -- prefix: only "!..." messages, parsed for you
    if cmd == "kick" and args[1] then bot:Kick(args[1], argString) end
end, { prefix = "!" })

bot:OnMemberJoin(function(member) member:SendDM("Welcome!"); member:AddRole("123", "autorole") end)
bot:OnReaction(function(reaction, removed) print(reaction:EmojiString()) end, { removals = true })
```

| Handler | Event | Object |
| --- | --- | --- |
| `OnMessage(fn, opts?)`, `OnMessageUpdate(fn, opts?)` | `MESSAGE_CREATE`, `MESSAGE_UPDATE` | Message |
| `OnMemberJoin(fn)`, `OnMemberLeave(fn)` | `GUILD_MEMBER_ADD`, `GUILD_MEMBER_REMOVE` | Member (`guild_id`, `user`, ...) |
| `OnReaction(fn, opts?)` | `MESSAGE_REACTION_ADD` (and `_REMOVE` with `removals = true`) | Reaction; `fn(reaction, removed)` |

`opts`: `ignoreSelf` (default **true**: the bot's own messages / reactions are skipped, so a bot cannot answer itself in a loop), `ignoreBots` (skip all bot accounts), `prefix` (messages must start with it; the handler gets `(msg, command, args, argString)`). The handlers exist on the gateway (`gw:OnMessage`) and on the bot (`bot:OnMessage`, usable before `initWss`).

* **Message**: `Reply(payload)`, `Send(payload)`, `Edit`, `Delete(reason?)`, `React(emoji)`, `Unreact`, `Pin`, `Unpin`, `Crosspost`, `StartThread(name or opts)`, `Typing`, `DMAuthor(payload)`, `IsBot()`, `IsDM()`, `Mentions(userId?)`, `Command(prefix?)`, `CreatedAt()`, `Link()`.
* **Member**: `UserId()`, `Mention()`, `SendDM`, `Kick(reason?)`, `Ban(opts)`, `AddRole(role, reason?)`, `RemoveRole`, `Timeout(seconds, reason?)`, `SetNickname`.
* **Reaction**: `EmojiString()`, `Remove()`, `GetMessage()`, `Reply(payload)`.

Every method takes the optional trailing callback of the function it wraps. Build objects yourself with `disFlip.wrapMessage(token, data)`, `wrapMember`, `wrapReaction`. The bot token is kept out of the object's fields.

### Hooks by name

```lua
bot:AddHook("MESSAGE_CREATE", fn)                                   -- one handler
bot:AddHook({ "GUILD_MEMBER_ADD", "GUILD_MEMBER_REMOVE" }, fn)      -- one handler for several events
bot:AddHook("MESSAGE_CREATE", { logFn, commandFn })                 -- a list of handlers, run in order
bot:AddHooks({ READY = onReady, MESSAGE_CREATE = { a, b } })        -- a table of them
bot:RemoveHook("MESSAGE_CREATE", id)                                -- the id removes a whole list / group
```

Event names are case-insensitive; a name that is not a known Gateway event prints a one-time warning about a typo (the hook is still registered). The same works on a gateway object (`gw:AddHook`, `gw:AddHooks`). `disFlip.knownEvents` lists the names.

### Shutting a bot down

```lua
bot:Shutdown()    -- returns how many queued requests were cancelled
```

Stops everything the bot started, so reloading a script (or unloading an addon) leaves nothing behind: the gateway is closed without reconnecting (pending `WaitFor` / `RequestGuildMembers` callbacks are answered with `"closed"`), the interaction router is detached and its auto-defer timers removed, `AwaitMessage` polls are stopped and requests of this bot that are still waiting in the rate limit queue are failed with `data.error = "cancelled"` (other bots keep their queues). Requests that were already sent finish normally. Hooks and command definitions are kept, so `bot:initWss(...)` starts the bot again. Calling it twice is fine. `bot:Close()` only closes the gateway.

`dsBot(token, guild)` checks its arguments (a token that is not a non-empty string, a guild that is not a string or number) and `bot:initWss(intents)` requires a number for the intents.

### Slash commands and interactions with dsBot

```lua
local bot = dsBot(token)
bot:initWss(disFlip.intents.GUILDS, { syncCommands = "GUILD_ID" })   -- true = global; a guild id = only that guild

bot:SlashCommand("greet", "Say hello", {
    disFlip.option("user", "who", "Who to greet", { required = true }),
}, function(ctx)
    local user = ctx:GetResolved("who")
    ctx:Reply({
        content = "Hello " .. disFlip.mentionUser(user.id) .. "!",
        components = { disFlip.actionRow(disFlip.button("Wave back", "PRIMARY", "wave:" .. user.id)) },
    })
end)

bot:OnComponent("wave:*", function(ctx)
    ctx:Update({ content = "👋 waved back by " .. ctx.user.username, components = {} })
end)

bot:SlashCommand("report", "Report a bug", function(ctx)
    ctx:Modal(disFlip.modal("bugform", "Bug report", {
        disFlip.textInput("what", "What happened?", "paragraph", { max_length = 500 }),
    }))
end)

bot:OnModal("bugform", function(ctx)
    ctx:Defer(true)                       -- ephemeral "thinking..."
    -- ... slow work ...
    ctx:Reply("Thanks, got: " .. ctx.fields.what)   -- edits the deferred message
    ctx:Followup("Ticket #1 created", true)
end)
```

| Method | |
| --- | --- |
| `bot:SlashCommand(name, description, options, handler, extra?)` | Define a command and its handler. `options` may be left out: `bot:SlashCommand(name, description, handler, extra?)` |
| `bot:Command(path, handler)` | Handler for `"name sub"` / `"name group sub"` |
| `bot:UserCommand(name, handler, extra?)`, `bot:MessageCommand(name, handler, extra?)` | Right-click commands. A slash, a user and a message command may share one name (definitions and handlers are kept per type). |
| `bot:OnComponent(customId, handler)`, `bot:OnModal(...)`, `bot:OnAutocomplete(command, handler)` | custom_id: exact, `"prefix*"` or `function(id) -> bool` |
| `bot:SyncCommands(guild?, cb?)` | Send all defined commands to Discord (replaces the existing list of that scope) |
| `bot:GetCommands(guild?, cb)`, `bot:DeleteCommand(id, guild?, cb)` | |
| `bot:Router()` | Router settings, e.g. `bot:Router().autoDefer = false` |

Commands must be registered with Discord to appear: either `initWss(intents, { syncCommands = ... })` (runs once at the first READY) or call `bot:SyncCommands()` yourself. Do not sync on every restart of a busy bot; there is a daily limit for creating commands, and global commands take a while to propagate. During development use a guild id.

---

## 🧪 Tests

The repository has a test stand that runs outside the game. `tests/mock.lua` fakes the Garry's Mod environment (`util`, `timer` with a virtual clock, `reqwest`, `GWSockets`, `CurTime`, ...), so requests, JSON bodies, rate-limit queues, the Gateway state machine, builders and the cache can be checked without a server:

```
luajit tests/run.lua
```

It exits with code 0 only if every check passes and every suite file listed in `tests/run.lua` exists (a missing or misnamed suite is reported as a failure). The tests live in `tests/`, outside `lua/autorun`, so Garry's Mod never loads them.

The suites cover the request layer, JSON, REST helpers, formatting, limits, hooks, the gateway state machine, the cache and its limits, event objects, commands and autocomplete, interactions, `dsBot` (including `Shutdown` and its timer cleanup) and the documented legacy usage (`test_compat`).

The mock replaces the network and the game, so passing tests prove the library's logic, not that it talks to a live Discord or runs inside a real server.

---

## 📑 References

* [Discord API Docs](https://discord.com/developers/docs/intro)
* [Gateway Intents](https://discord.com/developers/docs/topics/gateway#gateway-intents)
* [Gateway Events](https://discord.com/developers/docs/topics/gateway-events)
* [Application Commands](https://discord.com/developers/docs/interactions/application-commands) and [Receiving and Responding](https://discord.com/developers/docs/interactions/receiving-and-responding)
* [Message Components](https://discord.com/developers/docs/components/reference)
* [REST API Reference](https://discord.com/developers/docs/resources/channel)
* [Rate Limits](https://discord.com/developers/docs/topics/rate-limits)

---

✅ **Tip:**
To combine intents, just sum them:

```lua
local intents = disFlip.intents.GUILD_MESSAGES + disFlip.intents.MESSAGE_CONTENT
```

Add each flag only once; for permissions use `disFlip.permissionString`, which also guards against duplicates.
