# disFlip

**Discord REST + Gateway library for Garry's Mod.** `disFlip` talks to the Discord API v10: it sends and manages messages, channels, threads, members and webhooks, listens to Gateway events, registers **slash commands** and answers **interactions** (buttons, select menus, modals). `dsBot` is a small wrapper on top of it that keeps a bot, its Gateway connection and its handlers in one object.

It is a **library, not a ready-made bot**: you write the bot, disFlip handles the Discord side (rate limits, reconnects, JSON quirks, Discord limits).

```lua
local bot = dsBot("TOKEN")
bot:OnMessage(function(msg)
    if msg.content == "!ping" then msg:Reply("pong") end
end)
bot:initWss(disFlip.intents.GUILD_MESSAGES + disFlip.intents.MESSAGE_CONTENT)
```

## Table of contents

* [Requirements](#requirements)
* [Installation](#installation)
* [Quick start](#quick-start)
* [Conventions](#conventions)
* [Rate limits](#rate-limits)
* [REST reference](#rest-reference)
  * [Request layer](#request-layer)
  * [Messages](#messages)
  * [Guilds, channels and members](#guilds-channels-and-members)
  * [Threads](#threads)
  * [Webhooks](#webhooks)
  * [More REST](#more-rest)
  * [Embeds](#embeds)
  * [Formatting, escaping and limits](#formatting-escaping-and-limits)
  * [Utilities and permissions](#utilities-and-permissions)
* [Interactions](#interactions)
* [Gateway](#gateway)
  * [Starting the Gateway](#starting-the-gateway)
  * [Gateway object](#gateway-object)
  * [Events](#events)
  * [Reconnect and resume](#reconnect-and-resume)
  * [Caching](#caching)
  * [Intents](#intents)
* [Bot wrapper dsBot](#bot-wrapper-dsbot)
  * [Event objects](#event-objects)
  * [Hooks](#hooks)
  * [Slash commands with dsBot](#slash-commands-with-dsbot)
  * [Shutting a bot down](#shutting-a-bot-down)
* [Migration from the old API](#migration-from-the-old-api)
* [FAQ and troubleshooting](#faq-and-troubleshooting)
* [Tests](#tests)
* [References](#references)

---

## Requirements

| What | Needed for | Notes |
| --- | --- | --- |
| Garry's Mod **dedicated server or listen server** (server realm, LuaJIT) | everything | the files live in `lua/autorun/server/`, nothing runs on clients |
| [`gmsv_reqwest`](https://github.com/WilliamVenner/gmsv_reqwest) | all REST calls | **required**. API used: `reqwest(opts)` with `success(code, body, headers)` and `failed(err, errExt)`. Latest release at the time of writing: **4.0.1** |
| [`gmsv_gwsockets`](https://github.com/FredyH/GWSockets) | the Gateway (events, slash commands, `dsBot:initWss`) | optional: without it REST still works and Gateway functions print a notice. Latest stable release at the time of writing: **1.3.0** |
| A bot token and application from the [Discord Developer Portal](https://discord.com/developers/applications) | everything | enable the privileged intents you need (see [Intents](#intents)) |

Both modules are loaded with `require("reqwest")` / `require("gwsockets")` by the library itself; you do not have to call `require` yourself. The versions above are what the library was written against; it only uses the documented API of both modules, so newer releases are expected to work. The automated tests replace both modules with a mock (see [Tests](#tests)), so they do not prove compatibility with a particular binary: if something does not work on your server, check [FAQ and troubleshooting](#faq-and-troubleshooting).

## Installation

1. Download the build of each module that matches your server's **operating system and branch** from the module's releases page and put it into `garrysmod/lua/bin/` (create the folder if it does not exist). The release files are named per platform:

   | Server | reqwest | gwsockets |
   | --- | --- | --- |
   | Windows, 32-bit | `gmsv_reqwest_win32.dll` | `gmsv_gwsockets_win32.dll` |
   | Windows, 64-bit (x86-64 branch) | `gmsv_reqwest_win64.dll` | `gmsv_gwsockets_win64.dll` |
   | Linux, 32-bit | `gmsv_reqwest_linux.dll` | `gmsv_gwsockets_linux.dll` |
   | Linux, 64-bit (x86-64 branch) | `gmsv_reqwest_linux64.dll` | `gmsv_gwsockets_linux64.dll` |

   On Windows `gwsockets` needs the Microsoft Visual C++ 2017 redistributable.
2. Put `lib.lua` and `bot.lua` into `garrysmod/lua/autorun/server/` (or into `lua/autorun/server/` of an addon in `garrysmod/addons/<name>/`). Garry's Mod loads `bot.lua` before `lib.lua`; that is fine, `bot.lua` only touches `disFlip` inside functions. Your own bot script goes into `lua/autorun/server/` too and runs after both (name it so that it sorts after `lib.lua`, for example `my_bot.lua`).
3. Create the bot in the Developer Portal, copy its token and invite it to your server with the `bot` and `applications.commands` scopes. For message text (`MESSAGE_CONTENT`) and member lists (`GUILD_MEMBERS`) enable the matching **privileged intents** on the *Bot* page.

Keep the token out of the code you publish. Read it from a file in `garrysmod/data/`, a convar or an environment-specific config:

```text
local token = string.Trim(file.Read("disflip_token.txt", "DATA") or "")
```

---

## Quick start

A complete bot with a slash command, a chat command and a button. Put it into a file in `lua/autorun/server/`:

```lua
-- 1. Create the bot. Needs the token only; a guild is optional.
local bot = dsBot("TOKEN")

-- 2. Say what the bot listens to. syncCommands registers the slash commands
--    below at Discord as soon as the bot is ready.
bot:initWss(disFlip.intents.GUILDS + disFlip.intents.GUILD_MESSAGES + disFlip.intents.MESSAGE_CONTENT,
            { syncCommands = true })

-- 3. A slash command.
bot:SlashCommand("echo", "Repeat a text", {
    disFlip.option("string", "text", "What to say", { required = true })
}, function(ctx)
    ctx:Reply(ctx:GetOption("text"))
end)

-- 4. A chat command: !ping -> pong (a real reply to the message).
bot:OnMessage(function(msg)
    if msg.content == "!ping" then msg:Reply("pong") end
end)

-- 5. A button and what happens when it is pressed.
bot:SlashCommand("vote", "Start a vote", function(ctx)
    ctx:Reply({
        content = "Do you like disFlip?",
        components = { disFlip.actionRow(
            disFlip.button("Yes", "SUCCESS", "vote:yes"),
            disFlip.button("No", "DANGER", "vote:no")
        ) }
    })
end)

bot:OnComponent("vote:*", function(ctx)
    ctx:Update({ content = "Thanks for voting (" .. ctx.customId .. ")", components = {} })
end)
```

The bot goes online, `/echo` and `/vote` appear in your servers (global commands can take up to an hour, use `syncCommands = "GUILD_ID"` while developing), and `!ping` works in every channel the bot can read.

**Conventions used in the examples of this document.** `token`, `channelId`, `guildId`, `messageId`, `userId`, `roleId`, `threadId`, `webhookId` and `webhookToken` are strings you got from somewhere (ids are always strings, see below). `bot` is a `dsBot`, `gw` a gateway returned by `disFlip.startGateway` or `bot.con`, `interaction` the data of an `INTERACTION_CREATE` event. Every example of this README is run against the mock environment by the test suite.

---

## Conventions

**Callbacks.** Every REST function takes an *optional* last argument

```text
callback(success, data, status, headers)
```

* `success` - `true` for HTTP 2xx.
* `data` - the decoded JSON (an empty table for `204 No Content`). On failure it is the error body, for example `{ code = 50013, message = "Missing Permissions" }`.
* `status` - the HTTP status. `0` means the request could not be made at all; `data.error` then holds the reason (`"queue_full"`, `"cancelled"` or the transport error of `reqwest`).
* `headers` - the response headers.

```lua
disFlip.sendMessage(token, channelId, "Hello", nil, function(success, data, status)
    if not success then print("could not send: HTTP " .. status .. " " .. tostring(data.message)) end
end)
```

Functions that existed in older versions keep their signature; the callback was added at the end. See [Migration](#migration-from-the-old-api).

**IDs are strings.** Lua numbers are doubles and cannot hold a snowflake. Always store and pass ids as strings (`"175928847299117063"`); the library never converts them. A missing or malformed id in a REST path (`nil`, `""`, `"1/../2"`) raises an error instead of calling another endpoint.

**Reasons.** Functions that create an audit-log entry accept an optional `reason` before the callback (`disFlip.kickMember(token, guildId, userId, "spamming", cb)`). It is sent URL-encoded and cut to Discord's 512 characters.

**Tokens.** `"TOKEN"` and `"Bot TOKEN"` are both accepted everywhere.

**Output.** The library prints with the prefix `[DisFlip]`. By default it is quiet: successful calls print nothing. `disFlip.debug = true` logs every request, response status, rate-limit wait and Gateway event. A failed request that has no callback to receive the error is always printed. Notes about deprecated functions are printed once; `disFlip.deprecationWarnings = false` hides them.

**Errors in your code.** Exceptions in your callbacks, hooks, command handlers and `WaitFor` filters are caught and reported with `ErrorNoHalt` (with a traceback and *what was running*, for example `error in hook MESSAGE_CREATE (bot3:MESSAGE_CREATE): ...`). One broken handler never stops the Gateway or the request queue. To also send those errors somewhere else:

```lua
disFlip.onError = function(err, label, traceback)
    print("handler failed: " .. label .. ": " .. err)
end
```

An error inside `onError` is ignored. Errors raised by the library for wrong *arguments* (a bad token, an invalid option name, a button without id) are ordinary Lua errors with a message that starts with `[DisFlip]` and points at your line.

**JSON.** `util.TableToJSON` drops `nil` fields, writes `{}` as `[]` and has no `null`. The library encodes request bodies with its own encoder: use `disFlip.null` for JSON `null`, `disFlip.json.object({})` for an empty object and `disFlip.json.array({})` for an empty array. Strings that are not valid UTF-8 (a player name cut in the middle of a character) are repaired with U+FFFD instead of making Discord answer `400`; `disFlip.sanitizeUtf8(s)` does the same for your own strings.

```lua
print(disFlip.json.encode({ nick = disFlip.null, tags = disFlip.json.array({}), extra = disFlip.json.object({}) }))
-- {"extra":{},"nick":null,"tags":[]}
```

---

## Rate limits

Discord limits how fast a bot may call its API. disFlip handles this for you, you do not have to sleep or count:

* **Per-route buckets.** Requests are queued per route and per resource (a channel, a guild, a webhook). The `X-RateLimit-*` headers are read and the queue waits for a bucket to reset *before* hitting the limit. Routes that Discord puts into the same bucket are merged. Until the first answer of a route has told the limits, only one request of that route is in flight.
* **Order.** Requests of one bucket are sent in order.
* **429.** If Discord answers `429` anyway, the request waits `Retry-After` and is repeated, at most `disFlip.maxRetries` times (default 5); after that the `429` is handed to your callback. A *global* `429` pauses every request of that bot.
* **Global limit.** Independently of Discord's answers the queue keeps a bot below 45 requests per second (Discord allows 50).
* **Per token.** Buckets and the 45/s limit belong to the bot token: two bots in one server do not slow each other down. Interaction responses and webhook calls need no token and are not part of the global limit. Webhook routes (interaction followups and edits) are bucketed per webhook id **and** token, so the followups of one interaction never delay another interaction.
* **Bounded queue.** One bucket holds at most `disFlip.maxQueueSize` waiting requests (default 1000). A request that does not fit fails at once with `status = 0` and `data.error = "queue_full"`, so a bot under a long limit cannot eat the server's memory.
* **Diagnostics.** `disFlip.queueSize()` is the number of waiting requests; `disFlip.cancelQueued(token)` fails the waiting (not yet sent) requests of one bot with `data.error = "cancelled"` and returns how many (`bot:Shutdown()` uses it).

```lua
disFlip.maxRetries = 3        -- report a 429 after three retries
disFlip.maxQueueSize = 200    -- at most 200 waiting requests per bucket
print("waiting requests: " .. disFlip.queueSize())

-- Sending 100 messages in a loop is fine: they are spread out by the queue.
for i = 1, 100 do
    disFlip.sendMessage(token, channelId, "message " .. i)
end
```

**Blocking requests.** `blocking = true` makes `reqwest` freeze the server thread until the answer is there. The library uses it only for the old functions that *return* a value (`dsBot(token)`, `disFlip.msgRead`, the first page of `disFlip.getGuildMembers`). A blocking request skips the queue and the 45/s limit and is sent at once; only if Discord itself announced a limit (a `429` or an empty bucket) does it wait and complete asynchronously. Everything else is asynchronous.

---

## REST reference

All functions take the bot `token` first (except the ones for webhooks and interactions, which need none) and an optional `callback` last. In every table `cb` is that callback and `reason?` is the optional audit-log reason that goes before it.

### Request layer

#### `disFlip.request(token, opts, callback)`

The function every helper goes through. Use it for an endpoint the library has no helper for.

```lua
disFlip.request(token, {
    method = "POST",
    path = "/channels/" .. channelId .. "/messages",   -- below /api/v10
    query = { wait = true },          -- optional, becomes ?wait=true
    body = { content = "hi" },        -- a table (sent as JSON) or a string
    reason = "audit log text",        -- optional X-Audit-Log-Reason
}, function(success, data, status, headers)
    print(success, status)
end)
```

| `opts` field | |
| --- | --- |
| `method` | HTTP method, default `"GET"` |
| `path` | **required**, must start with `/` |
| `query` | table turned into `?a=b&c=d` (`nil` values are left out) |
| `body`, `contentType` | table (JSON) or string, content type default `application/json` |
| `headers` | extra request headers |
| `reason` | audit log reason |
| `noAuth` | do not send the `Authorization` header (webhooks, interactions) |
| `noGlobal` | exempt from the 45/s global limit |
| `blocking` | see [Rate limits](#rate-limits) |
| `timeout`, `maxRetries` | seconds (default 30) / 429 retries for this request |

`disFlip.apiBase` (default `https://discord.com/api/v10`, change it for a proxy or a test server) and `disFlip.userAgent` (default `DiscordBot (https://github.com/Zynarix/disFlip, 1.0)`, the format Discord requires) are read for every request and for the Gateway handshake. `disFlip.urlEncode(s)` and `disFlip.buildQuery(tbl)` are the helpers it uses.

### Messages

| Function | Purpose |
| --- | --- |
| `disFlip.sendMessage(token, channel, msg, embed, cb)` | Legacy. `msg` string (or `nil`), `embed` an embed table, a builder, or an array of up to 10 |
| `disFlip.sendMessageEx(token, channel, payload, cb)` | Send a string or a payload table (`content`, `embeds` or `embed`, `components`, `allowed_mentions`, `tts`, `flags`, `sticker_ids`, ...) |
| `disFlip.replyMessage(token, channel, message, payload, cb)` | Reply with `message_reference`; works even if the original was deleted. `mention_author = false` stops the reply ping |
| `disFlip.sendLong(token, channel, text \| payload, cb)` | Split a long text and send the pieces in order; embeds and components go with the last one. `cb(success, listOfMessages, status)` |
| `disFlip.getMessage(token, channel, message, cb)` | One message |
| `disFlip.getMessages(token, channel, { limit, before, after, around }, cb)` | Up to 100 messages (default 50) |
| `disFlip.editMessage(token, channel, message, payload, cb)` | Only the given fields change; `components = {}` removes components, `flags = 4` suppresses embeds |
| `disFlip.deleteMessage(token, channel, message, reason?, cb)` | Delete one |
| `disFlip.bulkDelete(token, channel, ids, reason?, cb)` | Delete many: removes duplicates, skips messages older than 14 days, splits into batches of 100. `cb(success, { deleted = n, skipped = { ids } }, status)` |
| `disFlip.crosspostMessage(token, channel, message, cb)` | Publish from an announcement channel |
| `disFlip.addReaction(token, channel, message, emoji, cb)` | `emoji` is `"👍"`, `"name:id"` or `"<:name:id>"` |
| `disFlip.removeReaction(token, channel, message, emoji, cb)` | The bot's own reaction |
| `disFlip.removeUserReaction(token, channel, message, emoji, user, cb)` | One user's reaction |
| `disFlip.removeAllReactions(token, channel, message, emoji?, cb)` | All reactions, or all of one emoji |
| `disFlip.getReactions(token, channel, message, emoji, { limit, after }, cb)` | Users that reacted |
| `disFlip.pinMessage`, `disFlip.unpinMessage(token, channel, message, reason?, cb)` | Pin / unpin |
| `disFlip.getPins(token, channel, { limit, before }, cb)` | Pinned messages |
| `disFlip.triggerTyping(token, channel, cb)` | "Bot is typing..." for about 10 seconds |
| `disFlip.createDM(token, user, cb)`, `disFlip.sendDM(token, user, payload, cb)` | Direct messages |
| `disFlip.msgRead(token, channel, cb)` | Legacy, see [Migration](#migration-from-the-old-api) |

```lua
-- a reply that pings nobody
disFlip.replyMessage(token, channelId, messageId, {
    content = "Got it",
    mention_author = false,
    allowed_mentions = disFlip.allowedMentions({ parse = {} }),
})

-- delete the last 20 messages the bot can see
disFlip.getMessages(token, channelId, { limit = 20 }, function(ok, messages)
    if not ok then return end
    local ids = {}
    for _, m in ipairs(messages) do ids[#ids + 1] = m.id end
    disFlip.bulkDelete(token, channelId, ids, "cleanup", function(ok2, result)
        print("deleted " .. tostring(result.deleted))
    end)
end)
```

**Allowed mentions.** `disFlip.allowedMentions({ parse = { "users" }, users = { ids }, roles = { ids }, replied_user = bool })` builds the object, `disFlip.noMentions` pings nobody. `disFlip.defaultAllowedMentions = disFlip.noMentions` applies it to every message that has no `allowed_mentions` of its own (messages, replies, edits, interaction responses, webhooks). Recommended whenever you echo user text.

### Guilds, channels and members

| Function | Purpose |
| --- | --- |
| `disFlip.getChannel(token, channel, cb)`, `disFlip.getGuild(token, guild, withCounts?, cb)` | Read |
| `disFlip.getGuildChannels(token, guild, cb)`, `disFlip.getGuildRoles(token, guild, cb)` | Read |
| `disFlip.getMember(token, guild, user, cb)`, `disFlip.searchMembers(token, guild, query, limit?, cb)` | Members |
| `disFlip.listGuildMembers(token, guild, { limit, after, single, maxPages, blocking }, cb)` | Every member, 1000 per page. `cb(success, memberList, status)`. Needs the `GUILD_MEMBERS` intent |
| `disFlip.editMember(token, guild, user, data, reason?, cb)` | `nick`, `roles`, `mute`, `deaf`, `channel_id`, `communication_disabled_until` |
| `disFlip.setNickname(token, guild, user, nick, reason?, cb)` | `nick = nil` resets it |
| `disFlip.addRole`, `disFlip.removeRole(token, guild, user, role, reason?, cb)` | Roles |
| `disFlip.kickMember(token, guild, user, reason?, cb)` | Kick |
| `disFlip.banMember(token, guild, user, { delete_message_seconds = 0..604800, reason = "" }, cb)` | Ban (`opts` may be just a reason string) |
| `disFlip.unbanMember(token, guild, user, reason?, cb)`, `disFlip.getBans(token, guild, { limit, before, after }, cb)` | |
| `disFlip.timeoutMember(token, guild, user, seconds, reason?, cb)` | Timeout (at most 28 days, `nil` or `0` removes it) |
| `disFlip.moveMember(token, guild, user, voiceChannel \| nil, reason?, cb)` | Move into a voice channel, `nil` disconnects |
| `disFlip.createChannel(token, guild, name, category, access, cb)` | Legacy text channel |
| `disFlip.createChannelEx(token, guild, opts, cb)` | Any type: `{ name, type, parent_id, topic, nsfw, bitrate, user_limit, position, permission_overwrites, reason, ... }` |
| `disFlip.createVoiceChannel(token, guild, name, category, cb)`, `disFlip.createCategory(token, guild, name, cb)`, `disFlip.createForumChannel(token, guild, name, category, cb)` | Shortcuts |
| `disFlip.editChannel(token, channel, data, reason?, cb)` | Modify; `disFlip.null` clears a field such as `parent_id` |
| `disFlip.deleteChannel(token, channel, cb, reason?)` | Delete |
| `disFlip.editGuild(token, guild, data, reason?, cb)` | `name`, `verification_level`, ... |

`disFlip.channelTypes` has `GUILD_TEXT`, `DM`, `GUILD_VOICE`, `GROUP_DM`, `GUILD_CATEGORY`, `GUILD_ANNOUNCEMENT`, `ANNOUNCEMENT_THREAD`, `PUBLIC_THREAD`, `PRIVATE_THREAD`, `GUILD_STAGE_VOICE`, `GUILD_DIRECTORY`, `GUILD_FORUM` and `GUILD_MEDIA`.

```lua
disFlip.createChannelEx(token, guildId, {
    name = "staff", type = disFlip.channelTypes.GUILD_TEXT, parent_id = "123456789012345678",
    permission_overwrites = {
        disFlip.permissionOverwrite(guildId, "role", nil, "VIEW_CHANNEL"),                      -- @everyone: deny view
        disFlip.permissionOverwrite(roleId, "role", { "VIEW_CHANNEL", "SEND_MESSAGES" }),       -- staff role: allow
    },
    reason = "staff area",
}, function(ok, channel) print(ok and channel.id) end)

disFlip.timeoutMember(token, guildId, userId, 600, "calm down")   -- ten minutes
```

### Threads

| Function | Purpose |
| --- | --- |
| `disFlip.startThread(token, channel, { name, auto_archive_duration, type, invitable, reason }, cb)` | Thread without a message (public by default) |
| `disFlip.startThreadFromMessage(token, channel, message, name \| opts, cb)` | Thread from a message |
| `disFlip.createForumPost(token, channel, { name, message = "text or payload", applied_tags, reason }, cb)` | Post in a forum / media channel |
| `disFlip.joinThread`, `disFlip.leaveThread(token, thread, cb)` | The bot joins / leaves |
| `disFlip.addThreadMember`, `disFlip.removeThreadMember(token, thread, user, cb)`, `disFlip.getThreadMembers(token, thread, cb)` | Members |
| `disFlip.getActiveThreads(token, guild, cb)` | Active threads of a guild |
| `disFlip.getArchivedThreads(token, channel, "public" \| "private", { before, limit }, cb)` | Archived threads |
| `disFlip.archiveThread(token, thread, locked?, cb)` | Archive (and optionally lock) |

### Webhooks

Executing a webhook needs no bot token, only its id and token.

```lua
disFlip.createWebhook(token, channelId, "Relay", nil, function(ok, hook)
    if not ok then return end
    -- hook.id and hook.token
    disFlip.executeWebhook(hook.id, hook.token, { content = "Hello", username = "Server" }, { wait = true })
end)
```

| Function | Purpose |
| --- | --- |
| `disFlip.createWebhook(token, channel, name, avatar?, cb)`, `disFlip.getChannelWebhooks(token, channel, cb)`, `disFlip.deleteWebhook(token, webhook, cb)` | Manage (bot token) |
| `disFlip.executeWebhook(webhook, webhookToken, payload, { wait, thread_id }, cb)` | Post a message. `wait = true` answers with the message instead of `204`. The payload may hold `username`, `avatar_url`, `thread_name` |
| `disFlip.editWebhookMessage(webhook, webhookToken, message, payload, cb)`, `disFlip.deleteWebhookMessage(webhook, webhookToken, message, cb)` | |
| `disFlip.getWebhook(webhook, webhookToken, cb)`, `disFlip.getWebhookMessage(webhook, webhookToken, message, cb)` | Read |

### More REST

| Function | Purpose |
| --- | --- |
| `disFlip.getUser(token, user, cb)` | A user |
| `disFlip.getBotGuilds(token, { limit, before, after, with_counts }, cb)`, `disFlip.leaveGuild(token, guild, cb)` | The bot's guilds |
| `disFlip.createRole(token, guild, { name, permissions, color, hoist, mentionable, icon, reason }, cb)` | `permissions`: a number, a decimal string or a list of names; `color`: number or `"#ff0000"` |
| `disFlip.editRole(token, guild, role, opts, cb)`, `disFlip.deleteRole(token, guild, role, reason?, cb)` | Roles |
| `disFlip.createInvite(token, channel, { max_age, max_uses, temporary, unique, reason }, cb)` | Invite |
| `disFlip.getChannelInvites(token, channel, cb)`, `disFlip.getGuildInvites(token, guild, cb)`, `disFlip.deleteInvite(token, code, reason?, cb)` | |
| `disFlip.getEmojis(token, guild, cb)`, `disFlip.createEmoji(token, guild, name, dataUri, reason?, cb)`, `disFlip.deleteEmoji(token, guild, emoji, reason?, cb)` | Emojis |
| `disFlip.getAuditLog(token, guild, { user_id, action_type, before, after, limit }, cb)` | Audit log |

```lua
disFlip.createRole(token, guildId, {
    name = "Moderator", color = "#43b581", hoist = true,
    permissions = { "KICK_MEMBERS", "MODERATE_MEMBERS" }, reason = "new staff role",
}, function(ok, role) print(ok and role.id) end)
```

### Embeds

```lua
local e = disFlip.embed()
    :setTitle("Server status"):setDescription("All good")
    :setColor(disFlip.color("#43b581")):setUrl("https://example.com")
    :setAuthor("Bot", "https://example.com", "https://example.com/a.png")
    :setThumbnail("https://example.com/t.png"):setImage("https://example.com/i.png")
    :addField("Players", "12/64", true):addField("Map", "gm_construct", true)
    :setFooter("disFlip", "https://example.com/f.png"):setTimestamp()   -- now

disFlip.sendMessage(token, channelId, nil, { e, disFlip.formatEmbed("Second", "embed", 0xFF0000, "footer") })
```

The builder *is* the embed table, pass it anywhere an embed is accepted. Texts are cut to Discord's limits (title 256, description 4096, field name 256, field value 1024, footer 2048, author 256 characters, not bytes); more than 25 fields raises an error. `e:length()` returns the number of characters Discord counts against its 6000-character limit (all embeds of one message together), `e:build()` a plain table copy. `disFlip.formatEmbed(title, desc, color, footer)` is the old one-line way: a table with `title`, `description`, `color`, `footer` and `timestamp` (now). `disFlip.embed(base)` starts from an existing table.

### Formatting, escaping and limits

Text that comes from players must never be able to ping `@everyone` or break your formatting.

```lua
local text = "@everyone **hello** <@123>"
print(disFlip.escapeMentions(text))     -- nobody is pinged (a zero width space is inserted)
print(disFlip.escapeMarkdown(text))     -- * _ ~ ` | > \ [ ] ( ) and "# ", "- ", "1. " at a line start are escaped
print(disFlip.safeText(text))           -- both

disFlip.sendMessageEx(token, channelId, { content = text, escape_mentions = true })   -- escapes AND sets allowed_mentions to nobody

print(disFlip.bold("a"), disFlip.italic("b"), disFlip.underline("c"), disFlip.strike("d"), disFlip.spoiler("e"))
print(disFlip.quote("line"), disFlip.inlineCode("x"), disFlip.codeBlock("print(1)", "lua"))
print(disFlip.hyperlink("docs", "https://example.com"))      -- [docs](<https://example.com>), no preview
print(disFlip.timestampTag(1700000000, "R"))                  -- <t:1700000000:R>
print(disFlip.emojiTag("party", "123"), disFlip.mentionUser("1"), disFlip.mentionRole("2"), disFlip.mentionChannel("3"))
```

`disFlip.timestampTag(unixTime, style)` takes the styles `t T d D f F R` or the names `shortTime`, `longTime`, `shortDate`, `longDate`, `shortDateTime`, `longDateTime`, `relative`, and raises an error for a bad time. `disFlip.parseMentions(text)` returns `{ users, roles, channels, everyone }`, `disFlip.parseEmoji("<:party:123>")` returns `{ name, id, animated }` (or `nil` for a plain emoji). The reaction functions accept `"👍"`, `"name:id"` and `"<:name:id>"`; an empty emoji raises an error.

**Discord limits.** Every payload built through the payload helpers (`sendMessage`, `sendMessageEx`, `replyMessage`, `editMessage`, interaction responses, webhooks, forum posts) is checked against Discord's limits: 2000 characters of content, 10 embeds, 6000 characters over all embeds, embed title / description / field limits, 25 fields, 5 action rows (40 with the components-v2 flag), 5 items per row, 3 stickers, 80 characters of webhook username. `disFlip.limits` holds the numbers. What happens to a payload that breaks one is decided by `disFlip.limitMode`:

| `limitMode` | |
| --- | --- |
| `"warn"` (default) | a readable warning is printed once per problem, the payload is sent unchanged (Discord answers `400`) |
| `"truncate"` | warning, then content and embed texts are cut to fit and extra embeds are dropped |
| `"error"` | raises an error before anything is sent |
| `"off"` | no checking |

```lua
disFlip.limitMode = "truncate"
print(#disFlip.validatePayload({ content = string.rep("x", 3000) }))     -- 1 problem, nothing is sent
for _, piece in ipairs(disFlip.splitMessage(string.rep("word ", 1000))) do   -- pieces of at most 2000 characters
    disFlip.sendMessage(token, channelId, piece)
end
```

`disFlip.validatePayload(payload)` returns the list of problems without sending anything. `disFlip.splitMessage(text, limit?)` splits at line breaks, then spaces, and never cuts a UTF-8 character.

### Utilities and permissions

```lua
disFlip.snowflakeToTimestamp("175928847299117063")   --> 1462015105.796 (unix seconds)
disFlip.timestampToSnowflake(os.time() - 3600)       --> a string, usable for ?before= / ?after=
disFlip.compareSnowflakes("2", "10")                 --> -1 (exact, they are strings)

disFlip.color(255, 0, 0)   disFlip.color("#ff0000")   disFlip.color(0xFF0000)   --> 16711680
disFlip.isoTime(os.time())                           --> "2026-11-29T12:00:00Z"
```

**Permissions.** `disFlip.permissions` has every flag (`SEND_MESSAGES`, `MANAGE_ROLES`, `MODERATE_MEMBERS`, `PIN_MESSAGES`, ...); the values stay below 2^53, so they are exact. Combine flags with `permissionString`, **not** with `+`: adding the same flag twice would corrupt the mask.

```lua
local mask = disFlip.permissionString("SEND_MESSAGES", "VIEW_CHANNEL")   --> "3072" (a string, what the API wants)
print(disFlip.hasPermission("3072", "SEND_MESSAGES"))                     --> true; ADMINISTRATOR counts as every permission
local overwrite = disFlip.permissionOverwrite(roleId, "role", { "VIEW_CHANNEL" }, "SEND_MESSAGES")   --> { id, type, allow, deny }
```

---

## Interactions

Slash commands, context menu commands, buttons, selects and modals arrive through the Gateway as `INTERACTION_CREATE`. The convenient way is [`dsBot`](#slash-commands-with-dsbot); everything is also available directly. The type tables are `disFlip.interactionTypes`, `disFlip.callbackTypes`, `disFlip.commandTypes`, `disFlip.commandOptionTypes`, `disFlip.componentTypes`, `disFlip.buttonStyles` and `disFlip.messageFlags`.

### Defining and registering commands

```lua
local cmd = disFlip.slashCommand("ban", "Ban a member", {
    disFlip.option("string", "reason", "Why"),                              -- optional
    disFlip.option("user", "target", "Who", { required = true }),           -- required options are sorted first
}, { default_member_permissions = disFlip.permissions.BAN_MEMBERS })

disFlip.registerCommands(token, nil, { cmd }, nil, function(ok) print("global:", ok) end)   -- all servers, up to an hour
disFlip.registerCommands(token, nil, { cmd }, guildId, function(ok) print("guild:", ok) end) -- one guild, instant
```

* `disFlip.registerCommands(token, appId, commands, guild, cb)` **replaces all commands** of that scope (bulk overwrite). `registerCommand(token, appId, command, guild, cb)`, `getCommands(token, appId, guild, cb)` and `deleteCommand(token, appId, commandId, guild, cb)` work on single commands. `appId` may be `nil`; it is looked up once with `/applications/@me`.
* `disFlip.option(type, name, description, opts)`: types `string integer number boolean user channel role mentionable attachment subcommand group`; `opts` may hold `required`, `choices` (plain values or `{ name =, value = }`), `min_value`, `max_value`, `min_length`, `max_length`, `channel_types`, `autocomplete`, `options` (for subcommands). Names must be lowercase, at most 32 characters. Mistakes raise a clear error: choices only on string / integer / number options, choice values of the right type and at most 100 characters, at most 25 choices or options, `choices` together with `autocomplete`, `autocomplete` on other types.
* `disFlip.userCommand(name, extra?)` and `disFlip.messageCommand(name, extra?)` define right-click **context menu** commands. Their names may contain capitals and spaces (`"Show Profile"`), 1 to 32 characters; they have no description and no options. The target is `ctx:GetTarget()` (a user and member, or a message).
* `disFlip.validateCommands(list)` returns the problems Discord would reject (a name defined twice per type, more than 100 slash / 15 user / 15 message commands); `registerCommands` prints them as warnings before sending.
* **Option order.** Discord rejects a command whose required options come after optional ones. `slashCommand`, `option` (for the `options` of subcommands and groups) and `registerCommand(s)` sort required options first at **every** nesting level. Subcommands and groups keep their order.

```lua
local admin = disFlip.slashCommand("admin", "Admin tools", {
    disFlip.option("group", "users", "User tools", { options = {
        disFlip.option("subcommand", "ban", "Ban a user", { options = {
            disFlip.option("user", "who", "Who", { required = true }),
        } }),
    } }),
})
-- handled as "admin users ban", see bot:Command and ctx:CommandPath()
```

**Autocomplete.** Mark an option with `autocomplete = true` and answer with the choices that match what the user typed so far:

```lua
bot:SlashCommand("tag", "Show a tag", { disFlip.option("string", "name", "Tag name", { autocomplete = true }) }, function(ctx)
    ctx:Reply(ctx:GetOption("name") .. " is a tag")
end)
bot:OnAutocomplete("tag", function(ctx)
    ctx:AutocompleteFrom({ "rules", "faq", "ranks", "donate" })          -- filters by ctx.focused.value
end)
```

`disFlip.filterChoices(choices, typed, max?)` does the filtering (names that start with the text first, then names that contain it, case-insensitive, at most 25); `ctx:Autocomplete(list)` sends any list: more than 25 choices are cut (with a one-time warning), names and values are cut to 100 characters, numbers stay numbers.

### Responding

You have **3 seconds** to respond to an interaction and 15 minutes for followups after that. Responses need no bot token and are not part of the global rate limit.

| Function | Callback type |
| --- | --- |
| `disFlip.interactionReply(interaction, payload, ephemeral?, cb)` | message (4) |
| `disFlip.interactionDefer(interaction, ephemeral?, cb)` | "thinking..." (5) |
| `disFlip.interactionDeferUpdate(interaction, cb)` | components: acknowledge silently (6) |
| `disFlip.interactionUpdate(interaction, payload, cb)` | components: edit the message (7) |
| `disFlip.interactionAutocomplete(interaction, choices, cb)` | autocomplete choices (8, at most 25) |
| `disFlip.interactionModal(interaction, modal, cb)` | modal (9) |
| `disFlip.interactionCallback(interaction, kind, data, cb)` | any callback type (low level) |
| `disFlip.interactionEditOriginal`, `disFlip.interactionDeleteOriginal`, `disFlip.interactionGetOriginal(interaction, ...)` | the first response |
| `disFlip.interactionFollowup(interaction, payload, ephemeral?, cb)`, `disFlip.interactionEditFollowup(interaction, message, payload, cb)`, `disFlip.interactionDeleteFollowup(interaction, message, cb)` | more messages |

```lua
disFlip.interactionReply(interaction, "Only you can see this", true)   -- ephemeral
```

`ephemeral = true` makes the message visible only to the user who triggered the interaction. Discord decides this when the interaction is *acknowledged* and ignores flags on later edits. That is why `ctx:Reply(payload, true)` after a **public** defer (an explicit `ctx:Defer()` or the router's auto-defer) deletes the public "thinking..." message and sends the answer as an ephemeral followup; after `ctx:Defer(true)` it simply edits the (already ephemeral) message. Edits and followups of a context wait until the request that acknowledged the interaction has been answered, so they can no longer overtake it and fail with `404 Unknown Webhook`.

### Components and modals

```lua
local row = disFlip.actionRow(
    disFlip.button("Accept", "SUCCESS", "accept:42"),
    disFlip.button("Decline", "DANGER", "decline:42"),
    disFlip.button("Rules", "LINK", "https://example.com/rules")      -- link buttons take a url and send no interaction
)
local menu = disFlip.actionRow(disFlip.stringSelect("color", {
    disFlip.selectOption("Red", "red", "A warm color"), "Blue"         -- plain strings work too
}, { placeholder = "Pick", max_values = 1 }))

disFlip.sendMessageEx(token, channelId, { content = "Choose", components = { row, menu } })
```

* Button styles: `PRIMARY SECONDARY SUCCESS DANGER LINK`; `disFlip.button(label, style, customIdOrUrl, { emoji, disabled })`.
* Selects: `stringSelect(customId, options, opts)`, `userSelect`, `roleSelect`, `mentionableSelect`, `channelSelect(id, { channel_types = { 0 } })`; `opts` may hold `placeholder`, `min_values`, `max_values`, `disabled`, `required`, `default_values`.
* An action row holds up to 5 buttons **or** one select. The library raises an error otherwise, as it does for custom ids over 100 characters, `min_values` / `max_values` outside 0-25 (or min above max), a text input `style` other than `"short"` / `"paragraph"`, `max_length` outside 1-4000 and an inconsistent `min_length`. Placeholders are cut to 100 (text input) / 150 (select) characters.
* `disFlip.label(text, component, description?)` wraps a component for modals.

```lua
bot:SlashCommand("report", "Report a bug", function(ctx)
    ctx:Modal(disFlip.modal("report", "Bug report", {
        disFlip.textInput("what", "What happened?", "paragraph", { max_length = 500 }),
        disFlip.textInput("where", "Where?", "short", { required = false }),
    }))
end)

bot:OnModal("report", function(ctx)
    -- ctx.fields = { what = "...", where = "..." }   (disFlip.modalValues(data))
    ctx:Reply("Thanks: " .. ctx.fields.what, true)
end)
```

Text inputs and selects are wrapped in labels automatically (the text you pass becomes the label). A modal holds 1 to 5 components and can only be the first response.

### Context

`disFlip.newContext(token, interaction)` builds the object that handlers receive (the router does this for you).

| Field / method | |
| --- | --- |
| `ctx.user`, `ctx.member`, `ctx.guild_id`, `ctx.channel_id`, `ctx.locale`, `ctx.interaction`, `ctx.permissions` | who and where |
| `ctx.name`, `ctx.subcommand`, `ctx.group`, `ctx:CommandPath()` | the command; the path looks like `"admin users ban"` |
| `ctx.options`, `ctx:GetOption(name, default)` | option values |
| `ctx:GetResolved(name)` | user (and member) / channel / role / attachment of an option |
| `ctx:GetUser(name)`, `ctx:GetChannel(name)`, `ctx:GetRole(name)`, `ctx:GetAttachment(name)` | shortcuts (`GetUser` also returns the member) |
| `ctx:GetTarget()` | target of a user / message context menu command |
| `ctx.customId`, `ctx.values`, `ctx.message` | components (`values` = the selected options) |
| `ctx.fields` | modal submit |
| `ctx.focused` | autocomplete: `{ name, value, type }` |
| `ctx:HasPermission(flag)` | permissions of the invoking member in that channel |
| `ctx:IsGuild()`, `ctx:RequireGuild(msg?)`, `ctx:RequirePermission(flag, msg?)` | guards: they answer ephemeral and return `false` when the check fails: `if not ctx:RequireGuild() then return end` |
| `ctx:Reply(payload, ephemeral?, cb)` | the first call responds, later calls become followups (after `Defer` the first reply edits the "thinking..." message) |
| `ctx:Defer(ephemeral?)`, `ctx:DeferUpdate()` | acknowledge now, answer later |
| `ctx:Update(payload)` | components: edit the message the component is on |
| `ctx:Edit(payload)`, `ctx:Delete()`, `ctx:Followup(payload, ephemeral?)`, `ctx:EditFollowup(message, payload)`, `ctx:DeleteFollowup(message)` | |
| `ctx:Modal(modal)`, `ctx:Autocomplete(choices)`, `ctx:AutocompleteFrom(choices)` | |
| `ctx:Send(payload)` | an ordinary message into the channel, with the bot token |

### Router

`disFlip.createRouter(token, { autoDefer = 2.5, errorReply = "..." })` dispatches `INTERACTION_CREATE` to your handlers (`dsBot` has one; `bot:Router()` returns it).

```lua
local router = disFlip.createRouter(token)
router:command("ping", function(ctx) ctx:Reply("pong") end)               -- "name" | "name sub" | "name group sub"
router:component("accept:*", function(ctx) ctx:Update({ content = "accepted", components = {} }) end)
router:modal("report", function(ctx) ctx:Reply("thanks") end)
router:attach(gw)                                                           -- listens to INTERACTION_CREATE of this gateway
```

* Keys: an exact name or custom id, `"prefix*"`, or a matcher `function(id) -> bool`.
* If a handler has not answered after `autoDefer` seconds (default 2.5, `false` disables) the router acknowledges the interaction for it, so the 3-second window is never missed; your later `ctx:Reply` then edits that message (or, with `ephemeral = true`, replaces it with an ephemeral followup).
* `router:userCommand(name, fn)` and `router:messageCommand(name, fn)` register right-click handlers; they are matched by command type, so a slash, a user and a message command may share a name. `router:autocomplete(command, fn)` handles autocomplete.
* `router.onUnhandled = function(ctx) end` is called for an interaction without a handler.
* If a handler raises an error before answering, the user gets `errorReply` as an ephemeral message and the error is logged with the name of the handler.
* `router:detach()`, `router:clear()` (remove all handlers) and `router:shutdown()` (detach and remove the pending auto-defer timers; `bot:Shutdown()` calls it).

---

## Gateway

### Starting the Gateway

```lua
local gw = disFlip.startGateway(token, disFlip.intents.GUILDS + disFlip.intents.GUILD_MESSAGES, {
    cache = true,                        -- see Caching
    presence = {                         -- optional, sent when the bot identifies
        status = "online", afk = false, since = disFlip.null,
        activities = disFlip.json.array({ disFlip.activity("with Lua", "PLAYING") }),
    },
})

gw:AddHook("READY", function(d) print("online as " .. d.user.username) end)
```

`disFlip.startGateway(token, intents, opts)`:

* `intents` - a bit mask (add up `disFlip.intents.*`, see [Intents](#intents)); default `disFlip.intents.ALL`. A non-number raises an error.
* `opts.cache` - `true` or a table, see [Caching](#caching). `opts.presence` - a presence sent with IDENTIFY (use `gw:setPresence` for the normal case). `opts.shard = { id, count }` - sent with IDENTIFY. `opts.url` - override the Gateway URL.
* Returns a gateway object that **stays valid across reconnects**, or `nil` (with a printed notice) if `gwsockets` is missing. The old styles `con["MESSAGE_CREATE"] = fn` and `con.callback.MESSAGE_CREATE = fn` still receive events.

### Gateway object

| Method | |
| --- | --- |
| `gw:AddHook(event, fn)`, `gw:AddHook(event, id, fn)` | add a hook, see [Hooks](#hooks); returns the id |
| `gw:AddHooks({ EVENT = fn \| list })` | several at once, returns `{ EVENT = id }` |
| `gw:RemoveHook(event, idOrFn)`, `gw:ClearHooks(event?)` | remove one hook (or a whole list), or all hooks of an event, or all hooks |
| `gw:OnMessage(fn, opts?)`, `gw:OnMessageUpdate`, `gw:OnMemberJoin`, `gw:OnMemberLeave`, `gw:OnReaction` | handlers that receive [objects](#event-objects) |
| `gw:WaitFor(event, filter, timeout, callback)` | wait for one matching event, see below |
| `gw:setPresence(status, activity, opts)` | op 3. `status`: `online idle dnd invisible`; `activity`: a string, `disFlip.activity(name, "PLAYING" \| "WATCHING" \| "LISTENING" \| "COMPETING" \| "STREAMING" \| "CUSTOM")` or a list. Remembered for re-identify |
| `gw:requestGuildMembers(guild, { query, limit, user_ids, presences, timeout }, cb)` | op 8, `cb(success, members)` after the last chunk. Needs the `GUILD_MEMBERS` intent |
| `gw:send(op, data)` | send a raw op (see `disFlip.op`); returns `false` when not connected |
| `gw:close()`, `gw:Shutdown()` | close for good, see below |
| `gw:isConnected()`, `gw:IsValid()` | ready / not closed for good |
| `gw.user`, `gw.applicationId`, `gw.latency`, `gw.cache` | filled from READY, the last heartbeat ACK, and the cache option |

```lua
gw:setPresence("dnd", disFlip.activity("with Lua", "PLAYING"))

-- wait for the next message of one user, 30 seconds
gw:WaitFor("MESSAGE_CREATE", function(m) return m.author.id == userId and m.channel_id == channelId end, 30, function(m, err)
    if err then print("no answer: " .. err) else print("got: " .. m.content) end
end)

-- or inside a coroutine: leave the callback out, WaitFor returns the data
coroutine.wrap(function()
    local m, err = gw:WaitFor("MESSAGE_CREATE", { channel_id = channelId }, 30)
    if m then print(m.content) end
end)()
```

`WaitFor`: `filter` is a `function(data) -> bool`, a table of fields that must be equal, or `nil`. The callback gets `(data)` or `(nil, "timeout")`, or `(nil, "closed")` if the gateway is closed meanwhile. The call returns a handle with `:cancel()`. A `WaitFor` survives reconnects.

`gw:close()` stops for good: the bot goes offline, nothing reconnects, every timer of the gateway is removed, pending `WaitFor` callbacks get `(nil, "closed")` and pending `requestGuildMembers` callbacks `(false, members, "closed")`. It is safe to call twice.

### Events

A hook receives the `d` payload of the event, as Discord sends it (see [Gateway events](https://discord.com/developers/docs/topics/gateway-events)), and the event name as a second argument. Names are written as Discord writes them (`MESSAGE_CREATE`); case does not matter. A name the library does not know prints a one-time warning about a typo (the hook is registered anyway); `disFlip.knownEvents` lists the known names. The event `"*"` receives every event.

| Event | Needs intent | Payload (`d`) |
| --- | --- | --- |
| `READY` | - | `user`, `session_id`, `resume_gateway_url`, `application`, `guilds` (unavailable guilds) |
| `RESUMED` | - | the session was resumed, missed events follow |
| `GUILD_CREATE`, `GUILD_UPDATE`, `GUILD_DELETE` | `GUILDS` | the guild (create: with `channels`, `roles`, `members`, `threads`); delete: `id`, `unavailable` |
| `CHANNEL_CREATE`, `CHANNEL_UPDATE`, `CHANNEL_DELETE`, `CHANNEL_PINS_UPDATE` | `GUILDS` | the channel |
| `THREAD_CREATE`, `THREAD_UPDATE`, `THREAD_DELETE`, `THREAD_LIST_SYNC`, `THREAD_MEMBER_UPDATE`, `THREAD_MEMBERS_UPDATE` | `GUILDS` | the thread |
| `GUILD_ROLE_CREATE`, `GUILD_ROLE_UPDATE`, `GUILD_ROLE_DELETE` | `GUILDS` | `guild_id`, `role` / `role_id` |
| `GUILD_MEMBER_ADD`, `GUILD_MEMBER_UPDATE`, `GUILD_MEMBER_REMOVE`, `GUILD_MEMBERS_CHUNK` | `GUILD_MEMBERS` (privileged) | the member with `guild_id`; remove: `guild_id`, `user` |
| `GUILD_BAN_ADD`, `GUILD_BAN_REMOVE`, `GUILD_AUDIT_LOG_ENTRY_CREATE` | `GUILD_MODERATION` | `guild_id`, `user` |
| `GUILD_EMOJIS_UPDATE`, `GUILD_STICKERS_UPDATE` | `GUILD_EXPRESSIONS` | `guild_id`, the list |
| `INVITE_CREATE`, `INVITE_DELETE` | `GUILD_INVITES` | the invite |
| `VOICE_STATE_UPDATE` | `GUILD_VOICE_STATES` | the voice state |
| `PRESENCE_UPDATE` | `GUILD_PRESENCES` (privileged) | the presence |
| `MESSAGE_CREATE`, `MESSAGE_UPDATE`, `MESSAGE_DELETE`, `MESSAGE_DELETE_BULK` | `GUILD_MESSAGES`, `DIRECT_MESSAGES` | the message (`content` needs `MESSAGE_CONTENT`, privileged) |
| `MESSAGE_REACTION_ADD`, `MESSAGE_REACTION_REMOVE`, `MESSAGE_REACTION_REMOVE_ALL`, `MESSAGE_REACTION_REMOVE_EMOJI` | `GUILD_MESSAGE_REACTIONS`, `DIRECT_MESSAGE_REACTIONS` | `user_id`, `channel_id`, `message_id`, `emoji` |
| `TYPING_START` | `GUILD_MESSAGE_TYPING`, `DIRECT_MESSAGE_TYPING` | `user_id`, `channel_id` |
| `WEBHOOKS_UPDATE` | `GUILD_WEBHOOKS` | `guild_id`, `channel_id` |
| `INTERACTION_CREATE` | - | the interaction (handled by the router, see [Interactions](#interactions)) |
| `MESSAGE_POLL_VOTE_ADD`, `MESSAGE_POLL_VOTE_REMOVE` | `GUILD_MESSAGE_POLLS`, `DIRECT_MESSAGE_POLLS` | the vote |
| `GATEWAY_DISCONNECT` | - | **added by disFlip**: `{ code, reason, willReconnect }` whenever the connection ends |
| `GATEWAY_FATAL` | - | **added by disFlip**: `{ code, reason }` once the library gives up |

`disFlip.knownEvents` also lists scheduled events, stage instances, integrations, auto moderation, entitlements, subscriptions, soundboard and the other events of the Discord documentation; hook them in the same way.

```lua
gw:AddHook("GUILD_MEMBER_ADD", function(member)
    disFlip.sendMessage(token, channelId, "Welcome " .. disFlip.mentionUser(member.user.id))
end)

gw:AddHook("GATEWAY_FATAL", function(info)
    print("the gateway gave up: " .. info.reason)    -- wrong token or intents, see Reconnect and resume
end)
```

### Reconnect and resume

The gateway object keeps the connection alive for you:

* **Heartbeat** exactly as specified: the first beat after `interval * random`, then every interval; `d` is the last sequence number (or `null` before the first event). A heartbeat request from Discord (op 1) is answered at once.
* **ACK control.** If a heartbeat is not acknowledged the connection is considered dead (zombie), dropped and re-established. `gw.latency` is the last round trip in seconds.
* **Resume.** After op 7 (reconnect), op 9 with `d = true`, a missed ACK or any disconnect, the bot reconnects to `resume_gateway_url` and sends RESUME with `session_id` and the last `seq`; Discord then replays the events that were missed, you see `RESUMED`. Op 9 with `d = false` and close codes 4007 / 4009 start a **fresh session** (IDENTIFY) after the one to five seconds Discord asks for. Presence set with `gw:setPresence` is sent again.
* **Backoff.** Reconnect delays grow 1 s, 2 s, 4 s ... up to 60 s plus up to 20 % jitter; the counter resets when the bot is connected again. Tunable: `disFlip.reconnectBase`, `disFlip.reconnectMax`, `disFlip.reconnectJitter`.
* **HELLO timeout.** A connection that sends no HELLO within `disFlip.helloTimeout` (30) seconds is dropped and retried.
* **Fatal close codes** (4004 bad token, 4010 / 4011 shard problems, 4012 API version, 4013 invalid intents, 4014 disallowed intents) do **not** retry: the reason is printed (4014: "enable the privileged intent in the Developer Portal"), `GATEWAY_FATAL` fires and the gateway stops.
* **No leaked timers.** Every connection has its own timers, all removed when it ends; callbacks of an old socket are ignored.

> The `onDisconnected` callback of `gwsockets` does not report a close code in the documented version, so the codes above cannot be read. Discord sends them right after IDENTIFY, therefore the library also counts connections that were closed **after IDENTIFY and before READY** (not counting Discord's own op 9 pauses). After `disFlip.maxIdentifyFailures` of them in a row (default 5) it gives up exactly like on a fatal code: it prints a message naming the likely causes (wrong token, invalid or not enabled privileged intents), fires `GATEWAY_FATAL` (`{ reason = ... }`, no `code`) and stops. Without this a wrong token would send a fresh IDENTIFY every minute and Discord resets tokens that exceed 1000 IDENTIFYs a day. The counter starts over after every successful READY. If your build of `gwsockets` passes `(code, reason)`, the fatal codes stop the loop at the first attempt.

```lua
gw:AddHook("GATEWAY_DISCONNECT", function(info)
    print("disconnected: " .. tostring(info.code) .. " " .. tostring(info.reason) ..
          (info.willReconnect and ", reconnecting" or ", not reconnecting"))
end)
```

### Caching

Off by default. With `{ cache = true }` the gateway keeps guilds, channels (and threads), roles and members up to date from `GUILD_CREATE`, `GUILD_UPDATE`, `GUILD_DELETE`, `CHANNEL_*`, `THREAD_*`, `GUILD_ROLE_*`, `GUILD_MEMBER_*` and `GUILD_MEMBERS_CHUNK`.

```lua
local gw = disFlip.startGateway(token, disFlip.intents.GUILDS + disFlip.intents.GUILD_MEMBERS, { cache = true })

gw:AddHook("GUILD_CREATE", function(g)
    local guild = gw.cache:getGuild(g.id)             -- the guild table (with .channels, .roles, .members)
    local channel = gw.cache:getChannel(channelId)    -- any channel of any cached guild
    local role = gw.cache:getRole(g.id, roleId)
    local member = gw.cache:getMember(g.id, userId)
    print(guild.name, gw.cache:guildCount(), channel, role, member)
end)
```

* **Reading.** `cache:getGuild(id)`, `cache:getChannel(id)`, `cache:getRole(guild, role)`, `cache:getMember(guild, user)`, `cache:guildCount()`. With `dsBot` use `bot:CachedGuild(id?)`, `bot:CachedChannel(id)`, `bot:CachedRole(guild?, id)`, `bot:CachedMember(guild?, id)`. Everything returned is the cache's own table: do not change it.
* **Size limits.** `disFlip.cacheLimits = { members = 25000, channels = 5000, guilds = 5000 }` bounds the cache (members and channels per guild); when a limit is reached an arbitrary older entry is dropped to make room. `{ cache = { limits = { members = 1000 } } }` sets limits for one gateway and `{ cache = { members = false } }` stores no members at all (guilds, channels and roles are still kept). The cache is a convenience for lookups, never the source of truth: a missing entry just means "ask the REST API".
* Only members that Discord sends are cached (`GUILD_CREATE` members depend on your intents and the guild size; use `requestGuildMembers` for the rest).
* Hooks for `*_CREATE` / `*_UPDATE` see the cache **already updated**; hooks for `*_DELETE` / `*_REMOVE` still see the old object, which is dropped afterwards.
* A guild that goes unavailable keeps its data (`guild.unavailable = true`).
* **READY clears the cache.** Every READY starts a new session (first connect, or identifying again after an invalid session or close code 4007 / 4009); guilds the bot left, and channels, roles and members deleted in the meantime, would otherwise stay in the cache forever because Discord does not send delete events for them. The cache is refilled by the `GUILD_CREATE` events that follow. A resume (`RESUMED`) keeps the cache. `gw.cache:clear()` empties it by hand, `disFlip.createCache(opts)` builds a standalone cache that you feed with `cache:handle(eventName, data)`.

### Intents

Intents control which events Discord sends. Combine them with `+`, each flag **once**:

```lua
local intents = disFlip.intents.GUILDS + disFlip.intents.GUILD_MESSAGES + disFlip.intents.MESSAGE_CONTENT
```

| Intent | Value | |
| --- | --- | --- |
| `GUILDS` | `2^0` | guilds, channels, threads, roles |
| `GUILD_MEMBERS` | `2^1` | **privileged**: member events and member lists |
| `GUILD_MODERATION` | `2^2` | bans, audit log entries |
| `GUILD_EXPRESSIONS` | `2^3` | emojis, stickers |
| `GUILD_INTEGRATIONS` | `2^4` | |
| `GUILD_WEBHOOKS` | `2^5` | |
| `GUILD_INVITES` | `2^6` | |
| `GUILD_VOICE_STATES` | `2^7` | |
| `GUILD_PRESENCES` | `2^8` | **privileged** |
| `GUILD_MESSAGES` | `2^9` | messages in servers |
| `GUILD_MESSAGE_REACTIONS` | `2^10` | reactions in servers |
| `GUILD_MESSAGE_TYPING` | `2^11` | |
| `DIRECT_MESSAGES` | `2^12` | messages in DMs |
| `DIRECT_MESSAGE_REACTIONS` | `2^13` | |
| `DIRECT_MESSAGE_TYPING` | `2^14` | |
| `MESSAGE_CONTENT` | `2^15` | **privileged**: the text of messages |
| `GUILD_SCHEDULED_EVENTS` | `2^16` | |
| `AUTO_MODERATION_CONFIGURATION`, `AUTO_MODERATION_EXECUTION` | `2^20`, `2^21` | |
| `GUILD_MESSAGE_POLLS`, `DIRECT_MESSAGE_POLLS` | `2^24`, `2^25` | |
| `ALL` | `56052435` | legacy constant, see below |

`ALL` is the constant the first version of the library shipped, kept unchanged for compatibility. Despite its name it is **not** every intent: it contains the privileged `GUILD_MEMBERS` intent (enable it in the Developer Portal or Discord closes the connection with code 4014) but **not** `MESSAGE_CONTENT`, `GUILD_PRESENCES`, `GUILD_MODERATION`, `GUILD_EXPRESSIONS`, `GUILD_WEBHOOKS`, `GUILD_MESSAGE_REACTIONS`, `DIRECT_MESSAGES`, `DIRECT_MESSAGE_REACTIONS` or `AUTO_MODERATION_EXECUTION`. Pick the intents you need instead, for example `disFlip.intents.GUILD_MESSAGES + disFlip.intents.GUILD_MESSAGE_REACTIONS`. `disFlip.op` holds the opcodes and close codes (`disFlip.op.heartbeat`, `disFlip.op.disallowedIntents`, ...).

---

## Bot wrapper dsBot

`dsBot` keeps a token, an optional default guild, a gateway, your hooks and your commands together.

```lua
local bot = dsBot(token)            -- works in any number of guilds
local bot = dsBot(token, guildId)   -- with a default guild
```

* An invalid token (Discord answers 401) raises an error; a token that is not a non-empty string raises an error before any request. `bot.user` / `bot.id` hold the bot's own user. If Discord has just told the library to wait (a global `429`) the answer is not there yet when `dsBot(token)` returns: the bot is created anyway and `bot.user` / `bot.id` are filled in a moment later. `bot:Auth()` returns `true` / `false`, or `nil` while the answer is pending; `bot:Auth(function(ok) end)` gives the final result.
* **Guilds.** Methods that need a guild (`createChannel`, `Kick`, `Ban`, `AddRole`, `GetMember`, `GetGuildMembers`, ...) use the default guild and raise a clear error if there is none. For another guild use a view: `bot:Guild("123456"):Kick(userId, "spam")`. A view shares token, gateway, handlers and cache with the bot.

```lua
bot:Guild(guildId):Kick(userId, "spam")
bot:SendMsg(channelId, "Hello", disFlip.formatEmbed("Title", "Text", 0x43b581, "footer"))
bot:Send(channelId, { content = "Hello", embeds = { bot:Embed():setTitle("Embed builder") } })
```

### Methods of the old API

| Method | |
| --- | --- |
| `bot:Auth(cb?)` | authenticate; `true` / `false`, `nil` while the answer is delayed |
| `bot:SendMsg(channel, msg, embed, cb?)` | send a message |
| `bot:FormatEmbed(title, desc, color, footer)` | create an embed |
| `bot:createChannel(name, category, access, cb?)`, `bot:deleteChannel(channel, cb?)` | text channel in the default guild / delete a channel |
| `bot:ReadMessages(channel, cb)` | the list, see `disFlip.msgRead` |
| `bot:AwaitMessage(channel, cb)` | **deprecated** polling, use `WaitFor`; stopped by `Shutdown()` |
| `bot:GetGuildMembers(cb)` | roles by name, paginated |
| `bot:initWss(intents, opts?)` | start the gateway; `opts`: `cache`, `presence`, `syncCommands` |
| `bot:AddHook(eventName, cb)` | register an event hook |

`bot:initWss(intents, opts)` returns the gateway (also `bot.con`). Calling it again closes the old gateway and registers all hooks of the bot on the new one; hooks added directly on a gateway object (`bot.con:AddHook`) belong to that connection only and are not carried over. `opts.syncCommands` registers the commands defined with `SlashCommand` at the first READY: `true` for global commands, a guild id for that guild only.

### Methods of the new API

Every method accepts the optional trailing `callback(success, data, status)` of the function it wraps (see the [REST reference](#rest-reference) for the arguments, the bot token and the guild are filled in).

* **Messages** `Send(channel, payload)`, `Reply(channel, message, payload)`, `GetMessage`, `GetMessages`, `EditMsg`, `DeleteMsg`, `BulkDelete`, `Crosspost`, `React`, `Unreact`, `RemoveUserReaction`, `RemoveAllReactions`, `GetReactions`, `Pin`, `Unpin`, `GetPins`, `Typing`, `CreateDM`, `SendDM`, `SendLong(channel, text, cb)`, `Embed(base?)`
* **Channels** `CreateChannel(opts)`, `CreateVoiceChannel`, `CreateCategory`, `CreateForumChannel`, `EditChannel`, `GetChannel`, `GetGuildChannels`
* **Threads** `StartThread`, `StartThreadFromMessage`, `CreateForumPost`, `JoinThread`, `LeaveThread`, `AddThreadMember`, `RemoveThreadMember`, `GetThreadMembers`, `GetActiveThreads`, `GetArchivedThreads`, `ArchiveThread`
* **Guild** `GetGuild`, `GetRoles`, `GetMember`, `SearchMembers`, `ListGuildMembers`, `EditMember`, `SetNickname`, `AddRole`, `RemoveRole`, `Kick`, `Ban`, `Unban`, `GetBans`, `Timeout`, `MoveMember`, `EditGuild`, `GetAuditLog`
* **Roles, invites, emojis, users** `CreateRole`, `EditRole`, `DeleteRole`, `CreateInvite`, `GetChannelInvites`, `GetGuildInvites`, `DeleteInvite`, `GetEmojis`, `CreateEmoji`, `DeleteEmoji`, `GetUser`, `GetBotGuilds`, `LeaveGuild`
* **Webhooks** `CreateWebhook`, `GetChannelWebhooks`, `DeleteWebhook`, `ExecuteWebhook(id, token, payload, opts, cb)`, `EditWebhookMessage`, `DeleteWebhookMessage` (the last three need no bot token)
* **Gateway** `WaitFor(event, filter, timeout, cb)`, `SetPresence(status, activity, opts)`, `RequestGuildMembers(guild?, opts, cb)`, `RemoveHook`, `Close()` (gateway only), `Shutdown()` (everything, see below). They raise an error if `initWss` has not been called yet.
* **Cache** `Cache()`, `CachedGuild(id?)`, `CachedChannel(id)`, `CachedRole(guild?, id)`, `CachedMember(guild?, id)`

### Event objects

The raw event is a plain table. The `On...` handlers hand you the same table **with methods added** (every Discord field is still there), so `msg.content` keeps working. They exist on the bot (`bot:OnMessage`, usable before `initWss`) and on the gateway (`gw:OnMessage`).

```lua
bot:OnMessage(function(msg)
    if msg.content == "!ping" then msg:Reply("pong") end         -- a real reply that does not ping the author
end)

bot:OnMessage(function(msg, cmd, args, argString)                -- prefix: only "!..." messages, parsed for you
    -- "!kick 123 spamming": cmd = "kick", args = { "123", "spamming" }, argString = "123 spamming"
    if cmd == "kick" and args[1] then bot:Kick(args[1], table.concat(args, " ", 2)) end
end, { prefix = "!" })

bot:OnMemberJoin(function(member) member:SendDM("Welcome!"); member:AddRole(roleId, "autorole") end)
bot:OnReaction(function(reaction, removed) print(reaction:EmojiString(), removed) end, { removals = true })
```

| Handler | Event | Object |
| --- | --- | --- |
| `OnMessage(fn, opts?)`, `OnMessageUpdate(fn, opts?)` | `MESSAGE_CREATE`, `MESSAGE_UPDATE` | Message |
| `OnMemberJoin(fn)`, `OnMemberLeave(fn)` | `GUILD_MEMBER_ADD`, `GUILD_MEMBER_REMOVE` | Member (`guild_id`, `user`, ...) |
| `OnReaction(fn, opts?)` | `MESSAGE_REACTION_ADD` (and `_REMOVE` with `removals = true`) | Reaction; `fn(reaction, removed)` |

`opts`: `ignoreSelf` (default **true**: the bot's own messages and reactions are skipped, so a bot cannot answer itself in a loop), `ignoreBots` (skip all bot accounts), `prefix` (messages must start with it; the handler gets `(msg, command, args, argString)`), `removals` (reactions).

* **Message** `Reply(payload)`, `Send(payload)`, `Edit(payload)`, `Delete(reason?)`, `React(emoji)`, `Unreact(emoji)`, `Pin(reason?)`, `Unpin(reason?)`, `Crosspost()`, `StartThread(name or opts)`, `Typing()`, `DMAuthor(payload)`, `IsBot()`, `IsDM()`, `Mentions(userId?)`, `Command(prefix?)` (returns the lower-cased command, the argument list and the rest of the text), `CreatedAt()` (unix time), `Link()`. `Reply` never pings the author unless `payload.mention_author = true`.
* **Member** `UserId()`, `Mention()`, `SendDM(payload)`, `Kick(reason?)`, `Ban(opts)`, `AddRole(role, reason?)`, `RemoveRole(role, reason?)`, `Timeout(seconds, reason?)`, `SetNickname(nick, reason?)`.
* **Reaction** `EmojiString()`, `Remove()`, `GetMessage()`, `Reply(payload)`.

Every method takes the optional trailing callback of the function it wraps. Build objects yourself with `disFlip.wrapMessage(token, data)`, `disFlip.wrapMember(token, data)` and `disFlip.wrapReaction(token, data)`. The bot token is kept out of the object's fields.

### Hooks

```lua
bot:AddHook("MESSAGE_CREATE", function(data) print(data.content) end)           -- one handler
bot:AddHook({ "GUILD_MEMBER_ADD", "GUILD_MEMBER_REMOVE" }, function(d) end)     -- one handler for several events
bot:AddHook("MESSAGE_CREATE", { function(d) end, function(d) end })              -- a list of handlers, run in order
bot:AddHooks({ READY = function(d) end, MESSAGE_CREATE = { function(d) end } })  -- a table of them

local id = bot:AddHook("MESSAGE_CREATE", "my-logger", function(d) end)           -- your own id (the same id replaces the hook)
bot:RemoveHook("MESSAGE_CREATE", id)                                              -- the id of a list removes the whole list
```

`AddHook` may be called **before** `initWss`, and any number of times for the same event; handlers run in the order they were added. It returns an id for `RemoveHook` (ids of removed hooks are never reused). The bot remembers every hook, so they survive a second `initWss`. An error inside a handler is logged with its name and never stops the other handlers or the gateway. The same functions exist on a gateway object.

### Slash commands with dsBot

```lua
local bot = dsBot(token)
bot:initWss(disFlip.intents.GUILDS, { syncCommands = guildId })   -- true = global; a guild id = only that guild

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
    ctx:Update({ content = "waved back by " .. ctx.user.username, components = {} })
end)

bot:SlashCommand("report", "Report a bug", function(ctx)
    ctx:Modal(disFlip.modal("bugform", "Bug report", {
        disFlip.textInput("what", "What happened?", "paragraph", { max_length = 500 }),
    }))
end)

bot:OnModal("bugform", function(ctx)
    ctx:Defer(true)                                    -- ephemeral "thinking..."
    -- ... slow work ...
    ctx:Reply("Thanks, got: " .. ctx.fields.what)      -- edits the deferred message
    ctx:Followup("Ticket created", true)
end)

bot:UserCommand("Show Profile", function(ctx)           -- right-click a user
    local user = ctx:GetTarget()
    ctx:Reply("That is " .. user.username, true)
end)
```

| Method | |
| --- | --- |
| `bot:SlashCommand(name, description, options, handler, extra?)` | Define a command and its handler. `options` may be left out: `bot:SlashCommand(name, description, handler, extra?)`. `extra`: `default_member_permissions`, `contexts`, ... |
| `bot:Command(path, handler)` | Handler for `"name sub"` / `"name group sub"` (define the command itself with `SlashCommand` or `disFlip.slashCommand`) |
| `bot:UserCommand(name, handler, extra?)`, `bot:MessageCommand(name, handler, extra?)` | Right-click commands. A slash, a user and a message command may share a name |
| `bot:OnComponent(customId, handler)`, `bot:OnModal(customId, handler)`, `bot:OnAutocomplete(command, handler)` | custom id: exact, `"prefix*"` or `function(id) -> bool` |
| `bot:SyncCommands(guild?, cb?)` | Send all defined commands to Discord (replaces the existing list of that scope) |
| `bot:GetCommands(guild?, cb)`, `bot:DeleteCommand(id, guild?, cb)` | |
| `bot:Router()` | Router settings, e.g. `bot:Router().autoDefer = false` |

Commands have to be registered at Discord to appear: either `initWss(intents, { syncCommands = ... })` (runs once, at the first READY) or call `bot:SyncCommands()` yourself. Do not sync on every restart of a busy bot: there is a daily limit for creating commands and global commands take a while to propagate. During development use a guild id.

### Shutting a bot down

```lua
-- a script that can be reloaded: stop the previous bot first
if _G.MYBOT then _G.MYBOT:Shutdown() end
_G.MYBOT = dsBot(token)
```

`bot:Shutdown()` stops everything the bot started, so reloading a script (or unloading an addon) leaves nothing behind and handlers do not run twice:

* the gateway is closed without reconnecting (pending `WaitFor` / `RequestGuildMembers` callbacks are answered with `"closed"`),
* the interaction router is detached and its auto-defer timers are removed,
* `AwaitMessage` polls are stopped,
* requests of this bot that are still waiting in the rate limit queue are failed with `data.error = "cancelled"` (other bots keep their queues); requests already sent finish normally.

It returns how many queued requests were cancelled. Hooks and command definitions are kept, so `bot:initWss(...)` starts the bot again. Calling it twice is fine. `bot:Close()` only closes the gateway.

---

## Migration from the old API

Everything documented for the first versions keeps working with the same signature: `disFlip.auth`, `sendMessage`, `formatEmbed`, `createChannel`, `deleteChannel`, `msgRead`, `awaitMsg`, `getGuildMembers`, `startGateway`, `intents`, `op`, and `dsBot:Auth/SendMsg/FormatEmbed/createChannel/deleteChannel/ReadMessages/AwaitMessage/GetGuildMembers/initWss/AddHook`. This code is unchanged and runs:

```lua
local myBot = dsBot("TOKEN_HERE", "GUILD_ID")
myBot:initWss(disFlip.intents.GUILD_MESSAGES + disFlip.intents.GUILD_MEMBERS)
myBot:AddHook("MESSAGE_CREATE", function(data)
    print("New message: " .. data.content)
end)
myBot:SendMsg("CHANNEL_ID", "Hello world!")

local con = disFlip.startGateway("TOKEN_HERE", disFlip.intents.GUILD_MESSAGES)
con["MESSAGE_CREATE"] = function(data) print(data.content) end      -- the old hook style
```

What is different from the very first version:

| Old behaviour | Now |
| --- | --- |
| `Message sent! HTTP 200` and the whole response body were printed for every call | quiet; set `disFlip.debug = true` for logs. A failure is printed only when you gave no callback |
| no way to get the result of `sendMessage`, `createChannel`, `deleteChannel` | optional last argument `callback(success, data, status, headers)` |
| no rate limit handling | queue, `Retry-After`, global limit, see [Rate limits](#rate-limits) |
| `createChannel` without a category sent the string `"nil"` as `parent_id` | no `parent_id` is sent |
| `msgRead` returned the list of up to 50 messages and called `callback(messages)` | the same. A failure now prints `msgRead failed: HTTP <status>`. If Discord asked to wait (HTTP 429), the returned table is first empty and is **filled in place** (the same table) when the answer arrives, and the callback is called then; the call also goes through the rate limit logic |
| `awaitMsg` re-read the last 50 messages every second (a blocking request each) and compared counts, returned nothing and could not be cancelled | **deprecated** (one-time note). Asks only for messages after the newest one (not blocking), returns its timer name (`timer.Remove(name)` cancels it), stops by itself after `disFlip.awaitMaxPolls` polls (default 3600, `nil` = never) and for good on HTTP 401 / 403 / 404. Use `gw:WaitFor("MESSAGE_CREATE", { channel_id = id }, 30, cb)` |
| `getGuildMembers` read the first 1000 members only and appended `#0` to every username | **paginated** (1000 per page), so large guilds work; `username` is `name#1234` only for accounts that still have a discriminator. Only the first page blocks the server thread, so for big guilds the callback is called after the function has returned. Needs the `GUILD_MEMBERS` intent |
| `bot:AddHook` before `initWss` failed (there was no connection yet), one hook per event | `AddHook` works before `initWss`, many hooks per event, ids to remove them, a second `initWss` keeps them |
| an invalid session or timed-out session closed the socket and raised an error, nothing resumed, no way to stop the bot cleanly | reconnect / resume / zombie detection, `gw:close()`, `bot:Shutdown()`, see [Reconnect and resume](#reconnect-and-resume) |
| an error in a hook could break the Gateway | caught and reported, see [Conventions](#conventions) |
| `disFlip.intents.ALL` | unchanged, but it is **not** every intent, see [Intents](#intents) |

Old code that passed ids as numbers worked by accident for small ids; always use strings. Code that pressed `+` between permission flags should use `disFlip.permissionString`.

---

## FAQ and troubleshooting

**The console says `reqwest not found` and `disFlip` is `nil`.** `gmsv_reqwest` is not in `garrysmod/lua/bin/`, or it is the wrong build for your server (see [Installation](#installation) for the file names, and make sure the module matches the 32/64-bit branch of the *server*). REST needs it. A missing `gwsockets` only disables the Gateway.

**`bot:initWss` returns `nil` / "gwsockets not found".** The `gmsv_gwsockets` module is missing or does not match the server's platform. On Windows it also needs the Visual C++ 2017 redistributable.

**`dsBot(token)` raises "can't auth()".** Discord answered 401: the token is wrong (copy it again from the *Bot* page, without quotes or spaces). A `[DisFlip] auth failed: ...` line shows Discord's answer.

**The bot is online but `msg.content` is empty or messages do not arrive.** Enable the **Message Content** intent in the Developer Portal *and* pass `disFlip.intents.MESSAGE_CONTENT` (it is not part of `ALL`). Messages arrive only for channels the bot can see (`VIEW_CHANNEL`).

**Reactions never arrive.** Add `disFlip.intents.GUILD_MESSAGE_REACTIONS` (and `DIRECT_MESSAGE_REACTIONS` for DMs); `ALL` does not contain them.

**`Gateway closed (4014)` / "closed N times right after IDENTIFY".** An intent you asked for is privileged and not enabled for the bot (Developer Portal, *Bot* page: Server Members, Message Content, Presence), or the token is wrong. The bot gives up on purpose, so that Discord does not reset the token; fix it and call `bot:initWss(...)` again.

**HTTP 403 / `Missing Permissions` (50013) / `Missing Access` (50001).** The bot's role lacks the permission in that channel, or its role is below the role it tries to manage. Check `data.code` and `data.message` in your callback.

**HTTP 400 / `Invalid Form Body`.** Usually a Discord limit: look for a `[DisFlip] message payload breaks a Discord limit` warning (or set `disFlip.limitMode = "error"` while developing) and use `splitMessage` / `sendLong` for long texts.

**HTTP 429.** Handled automatically (see [Rate limits](#rate-limits)); you only see it when `disFlip.maxRetries` retries were not enough. A `queue_full` error means more than `disFlip.maxQueueSize` requests were waiting for one bucket.

**My slash command does not show up.** It must be registered: `initWss(..., { syncCommands = ... })` or `bot:SyncCommands()`. Global commands take up to an hour, a guild id makes it instant. The bot must be invited with the `applications.commands` scope.

**"The application did not respond".** An interaction has to be answered within 3 seconds. The router answers with a "thinking..." message after 2.5 seconds if your handler is still busy; a handler that errors answers with `errorReply`. Check the console for `error in handler of interaction ...`. `Unknown interaction` (10062) means the 3 seconds had passed.

**The bot answers itself or its own commands.** `OnMessage` ignores the bot's own messages by default (`ignoreSelf`). Raw `AddHook("MESSAGE_CREATE", ...)` handlers see everything: compare `data.author.id` with `bot.id`.

**Handlers run twice after reloading the script.** The old bot is still connected. Call `bot:Shutdown()` of the previous bot before creating a new one (see [Shutting a bot down](#shutting-a-bot-down)).

**The server stutters when a command runs.** Only the legacy functions that *return* a value (`dsBot(token)`, `msgRead`, the first page of `getGuildMembers`) block the server thread for one HTTP call. Use the callback versions (`getMessages`, `listGuildMembers`) in code that runs often.

**IDs look wrong (`1.7592884729912e+17`).** An id was turned into a number somewhere. Keep ids as strings; never do arithmetic on them (`disFlip.compareSnowflakes` compares exactly).

**Emoji and non-English text.** Bodies are UTF-8; invalid sequences are repaired. For reactions pass the emoji itself (`"👍"`) or `"name:id"`.

**How do I see what the library does?** `disFlip.debug = true` logs requests, rate-limit waits and Gateway events with the `[DisFlip]` prefix.

---

## Tests

The repository has a test stand that runs outside the game. `tests/mock.lua` fakes the Garry's Mod environment (`util`, `timer` with a virtual clock, `reqwest`, `GWSockets`, `CurTime`, ...), so requests, JSON bodies, rate-limit queues, the Gateway state machine, builders and the cache can be checked without a server:

```text
luajit tests/run.lua
```

It exits with code 0 only if every check passes and every suite file listed in `tests/run.lua` exists (a missing or misnamed suite is a failure). The tests live in `tests/`, outside `lua/autorun`, so Garry's Mod never loads them. `luajit -bl lua/autorun/server/lib.lua` (and the same for `bot.lua`) checks that a file compiles.

The suites cover the request layer, JSON, REST helpers, formatting, limits, hooks, the Gateway state machine, the cache and its limits, event objects, commands and autocomplete, interactions, `dsBot` (including `Shutdown` and its timer cleanup) and the documented legacy usage (`test_compat`). `test_readme` compiles and **runs every Lua example of this README** against the mock, checks that every function named in it exists and that its links point to real headings.

The mock replaces the network and the game, so passing tests prove the library's logic, not that it talks to a live Discord or runs inside a real server.

---

## References

* [Discord API Docs](https://discord.com/developers/docs/intro)
* [Gateway Intents](https://discord.com/developers/docs/topics/gateway#gateway-intents)
* [Gateway Events](https://discord.com/developers/docs/topics/gateway-events)
* [Application Commands](https://discord.com/developers/docs/interactions/application-commands) and [Receiving and Responding](https://discord.com/developers/docs/interactions/receiving-and-responding)
* [Message Components](https://discord.com/developers/docs/components/reference)
* [REST API Reference](https://discord.com/developers/docs/resources/channel)
* [Rate Limits](https://discord.com/developers/docs/topics/rate-limits)
* [gmsv_reqwest](https://github.com/WilliamVenner/gmsv_reqwest), [GWSockets](https://github.com/FredyH/GWSockets)
