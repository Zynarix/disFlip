local T = ...
local test, eq, ok = T.test, T.eq, T.ok
local mock = T.mock

T.suite("rest")

local BASE = "https://discord.com/api/v10"

local function setup()
    local d = T.fresh()
    mock.autoReply(200, { id = "1" })
    return d
end

local function last() return mock.http.last() end

test("sendMessageEx accepts a string or a payload table", function()
    local d = setup()
    d.sendMessageEx("T", "5", "plain")
    eq(T.lastBody(), { content = "plain" })
    d.sendMessageEx("T", "5", { content = "x", embed = { title = "e" }, components = {} })
    eq(T.lastBody().embeds, { { title = "e" } })
    eq(T.lastBody().embed, nil)
end)

test("sendMessage accepts an array of embeds (several embeds)", function()
    local d = setup()
    d.sendMessage("T", "5", "hi", { { title = "a" }, { title = "b" } })
    eq(#T.lastBody().embeds, 2)
    d.sendMessage("T", "5", "hi", d.embed():setTitle("single"))
    eq(T.lastBody().embeds[1].title, "single")
end)

test("replyMessage builds message_reference", function()
    local d = setup()
    d.replyMessage("T", "5", "99", "answer")
    local b = T.lastBody()
    eq(b.content, "answer")
    eq(b.message_reference, { message_id = "99", channel_id = "5", fail_if_not_exists = false })
    eq(last().url, BASE .. "/channels/5/messages")
end)

test("replyMessage with mention_author=false disables the reply ping", function()
    local d = setup()
    d.replyMessage("T", "5", "99", { content = "x", mention_author = false })
    local b = T.lastBody()
    eq(b.allowed_mentions.replied_user, false)
    eq(b.mention_author, nil)
end)

test("allowed_mentions: empty parse stays an array, defaults are applied", function()
    local d = setup()
    d.defaultAllowedMentions = d.noMentions
    d.sendMessageEx("T", "5", "@everyone hi")
    eq(last().body:find('"allowed_mentions":{"parse":[]}', 1, true) ~= nil, true, last().body)
    -- explicit value wins
    d.sendMessageEx("T", "5", { content = "x", allowed_mentions = d.allowedMentions({ parse = { "users" } }) })
    eq(T.lastBody().allowed_mentions.parse, { "users" })
end)

test("getMessage / getMessages / editMessage / deleteMessage", function()
    local d = setup()
    d.getMessage("T", "5", "7")
    eq(last().method, "GET")
    eq(last().url, BASE .. "/channels/5/messages/7")
    d.getMessages("T", "5", { limit = 25, before = "100" })
    eq(last().url, BASE .. "/channels/5/messages?before=100&limit=25")
    d.getMessages("T", "5", function() end)
    eq(last().url, BASE .. "/channels/5/messages?limit=50")
    d.editMessage("T", "5", "7", "new text")
    eq(last().method, "PATCH")
    eq(T.lastBody(), { content = "new text" })
    d.deleteMessage("T", "5", "7", "cleanup")
    eq(last().method, "DELETE")
    eq(last().h["x-audit-log-reason"], "cleanup")
end)

test("deleteMessage accepts callback in place of reason", function()
    local d = setup()
    local res
    d.deleteMessage("T", "5", "7", function(s, data, st) res = { s, st } end)
    eq(res, { true, 200 })
    eq(last().h["x-audit-log-reason"], nil)
end)

test("bulkDelete: dedupe, skips old messages, splits batches over 100", function()
    local d = setup()
    local ids = {}
    local base = tonumber(d.timestampToSnowflake(os.time() - 3600))
    for i = 1, 150 do ids[#ids + 1] = string.format("%.0f", base + i * 4194304) end
    ids[#ids + 1] = ids[1] -- duplicate
    local old = d.timestampToSnowflake(os.time() - 20 * 86400)
    ids[#ids + 1] = old
    local res
    d.bulkDelete("T", "5", ids, function(s, data, st) res = { s, data } end)
    eq(res[1], true)
    eq(res[2].deleted, 150)
    eq(res[2].skipped, { old })
    eq(mock.http.count(), 2)
    eq(#mock.http.log[1].json.messages, 100)
    eq(#mock.http.log[2].json.messages, 50)
    eq(mock.http.log[1].url, BASE .. "/channels/5/messages/bulk-delete")
end)

test("bulkDelete: a single id falls back to delete message", function()
    local d = setup()
    local id1 = d.timestampToSnowflake(os.time() - 60)
    d.bulkDelete("T", "5", { id1 })
    eq(last().method, "DELETE")
    eq(last().url, BASE .. "/channels/5/messages/" .. id1)
end)

test("bulkDelete: 101 ids never leaves a batch of one", function()
    local d = setup()
    local ids = {}
    local base = tonumber(d.timestampToSnowflake(os.time() - 3600))
    for i = 1, 101 do ids[#ids + 1] = string.format("%.0f", base + i * 4194304) end
    local res
    d.bulkDelete("T", "5", ids, function(s, data) res = data end)
    eq(res.deleted, 101)
    eq(mock.http.log[2].method, "DELETE")
end)

test("reactions encode the emoji in the url", function()
    local d = setup()
    d.addReaction("T", "5", "7", "\240\159\145\141")
    eq(last().method, "PUT")
    eq(last().url, BASE .. "/channels/5/messages/7/reactions/%F0%9F%91%8D/@me")
    d.addReaction("T", "5", "7", "party:123")
    eq(last().url, BASE .. "/channels/5/messages/7/reactions/party%3A123/@me")
    d.removeReaction("T", "5", "7", "party:123")
    eq(last().method, "DELETE")
    d.removeUserReaction("T", "5", "7", "x", "42")
    eq(last().url, BASE .. "/channels/5/messages/7/reactions/x/42")
    d.removeAllReactions("T", "5", "7")
    eq(last().url, BASE .. "/channels/5/messages/7/reactions")
    d.removeAllReactions("T", "5", "7", "x")
    eq(last().url, BASE .. "/channels/5/messages/7/reactions/x")
end)

test("pins use the current /messages/pins endpoints", function()
    local d = setup()
    d.pinMessage("T", "5", "7")
    eq(last().method, "PUT")
    eq(last().url, BASE .. "/channels/5/messages/pins/7")
    d.unpinMessage("T", "5", "7")
    eq(last().method, "DELETE")
    d.getPins("T", "5", { limit = 10 })
    eq(last().url, BASE .. "/channels/5/messages/pins?limit=10")
end)

test("typing", function()
    local d = setup()
    d.triggerTyping("T", "5")
    eq(last().method, "POST")
    eq(last().url, BASE .. "/channels/5/typing")
end)

test("getChannel / getGuild / getMember / roles", function()
    local d = setup()
    d.getChannel("T", "5")
    eq(last().url, BASE .. "/channels/5")
    d.getGuild("T", "9", true)
    eq(last().url, BASE .. "/guilds/9?with_counts=true")
    d.getGuild("T", "9", function() end)
    eq(last().url, BASE .. "/guilds/9")
    d.getMember("T", "9", "3")
    eq(last().url, BASE .. "/guilds/9/members/3")
    d.getGuildRoles("T", "9")
    eq(last().url, BASE .. "/guilds/9/roles")
    d.searchMembers("T", "9", "bob")
    eq(last().url, BASE .. "/guilds/9/members/search?limit=10&query=bob")
end)

test("createDM and sendDM", function()
    local d = T.fresh()
    mock.http.handler = function(req)
        if req.url:find("/users/@me/channels", 1, true) then return { code = 200, body = { id = "dm1" } } end
        return { code = 200, body = { id = "m1" } }
    end
    local res
    d.sendDM("T", "42", "hello", function(s, data) res = { s, data.id } end)
    eq(mock.http.log[1].json, { recipient_id = "42" })
    eq(mock.http.log[2].url, BASE .. "/channels/dm1/messages")
    eq(mock.http.log[2].json.content, "hello")
    eq(res, { true, "m1" })
end)

test("sendDM reports a failed DM creation", function()
    local d = T.fresh()
    mock.autoReply(403, { message = "Cannot send messages to this user", code = 50007 })
    local res
    d.sendDM("T", "42", "hello", function(s, data, st) res = { s, st } end)
    eq(res, { false, 403 })
    eq(mock.http.count(), 1)
end)

test("kick / ban / unban / timeout", function()
    local d = setup()
    d.kickMember("T", "9", "3", "rude")
    eq(last().method, "DELETE")
    eq(last().url, BASE .. "/guilds/9/members/3")
    eq(last().h["x-audit-log-reason"], "rude")

    d.banMember("T", "9", "3", { delete_message_seconds = 3600, reason = "spam" })
    eq(last().method, "PUT")
    eq(last().url, BASE .. "/guilds/9/bans/3")
    eq(T.lastBody(), { delete_message_seconds = 3600 })
    eq(last().h["x-audit-log-reason"], "spam")

    d.banMember("T", "9", "3")
    eq(last().body, "{}", "empty ban body must be {} not []")

    d.unbanMember("T", "9", "3")
    eq(last().method, "DELETE")
    eq(last().url, BASE .. "/guilds/9/bans/3")

    d.timeoutMember("T", "9", "3", 600)
    eq(last().method, "PATCH")
    local t = T.lastBody().communication_disabled_until
    ok(t:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"), t)

    d.timeoutMember("T", "9", "3", nil)
    eq(last().body, '{"communication_disabled_until":null}')
end)

test("timeout is capped at 28 days", function()
    local d = setup()
    d.timeoutMember("T", "9", "3", 100 * 86400)
    local t = T.lastBody().communication_disabled_until
    local y, mo, da = t:match("^(%d+)-(%d+)-(%d+)")
    local ts = os.time({ year = y, month = mo, day = da, hour = 12 })
    ok(ts - os.time() <= 29 * 86400)
end)

test("roles and nickname", function()
    local d = setup()
    d.addRole("T", "9", "3", "77")
    eq(last().method, "PUT")
    eq(last().url, BASE .. "/guilds/9/members/3/roles/77")
    d.removeRole("T", "9", "3", "77")
    eq(last().method, "DELETE")
    d.setNickname("T", "9", "3", "Bob")
    eq(T.lastBody(), { nick = "Bob" })
    d.setNickname("T", "9", "3", nil)
    eq(last().body, '{"nick":null}')
end)

test("channels: extended types, editChannel, categories", function()
    local d = setup()
    d.createVoiceChannel("T", "9", "Lounge", "100")
    eq(T.lastBody(), { name = "Lounge", type = 2, parent_id = "100" })
    d.createCategory("T", "9", "Cat")
    eq(T.lastBody(), { name = "Cat", type = 4 })
    d.createForumChannel("T", "9", "help", nil)
    eq(T.lastBody().type, 15)
    d.createChannelEx("T", "9", { name = "x", type = d.channelTypes.GUILD_ANNOUNCEMENT, topic = "t", reason = "why" })
    eq(T.lastBody(), { name = "x", type = 5, topic = "t" })
    eq(last().h["x-audit-log-reason"], "why")
    d.editChannel("T", "5", { name = "renamed", parent_id = 12345 })
    eq(last().method, "PATCH")
    eq(last().url, BASE .. "/channels/5")
    eq(T.lastBody().parent_id, "12345")
    d.editChannel("T", "5", { parent_id = d.null })
    eq(last().body, '{"parent_id":null}')
end)

test("threads", function()
    local d = setup()
    d.startThread("T", "5", { name = "t", auto_archive_duration = 60 })
    eq(last().url, BASE .. "/channels/5/threads")
    eq(T.lastBody(), { name = "t", auto_archive_duration = 60, type = 11 })
    d.startThreadFromMessage("T", "5", "7", "from msg")
    eq(last().url, BASE .. "/channels/5/messages/7/threads")
    eq(T.lastBody(), { name = "from msg" })
    d.createForumPost("T", "5", { name = "post", message = "body", applied_tags = { "1" } })
    eq(T.lastBody().message, { content = "body" })
    eq(T.lastBody().applied_tags, { "1" })
    d.joinThread("T", "8")
    eq(last().url, BASE .. "/channels/8/thread-members/@me")
    d.addThreadMember("T", "8", "3")
    eq(last().url, BASE .. "/channels/8/thread-members/3")
    d.getActiveThreads("T", "9")
    eq(last().url, BASE .. "/guilds/9/threads/active")
    d.getArchivedThreads("T", "5", "private", { limit = 5 })
    eq(last().url, BASE .. "/channels/5/threads/archived/private?limit=5")
    d.archiveThread("T", "8", true)
    eq(T.lastBody(), { archived = true, locked = true })
end)

test("webhooks: create with the bot token, execute without it", function()
    local d = setup()
    d.createWebhook("T", "5", "hook")
    eq(last().url, BASE .. "/channels/5/webhooks")
    eq(last().h["authorization"], "Bot T")
    d.executeWebhook("11", "tok", { content = "hello", username = "Bot" }, { wait = true, thread_id = "77" })
    eq(last().method, "POST")
    eq(last().url, BASE .. "/webhooks/11/tok?thread_id=77&wait=true")
    eq(last().h["authorization"], nil)
    eq(T.lastBody(), { content = "hello", username = "Bot" })
    d.executeWebhook("11", "tok", "plain")
    eq(last().url, BASE .. "/webhooks/11/tok")
    d.editWebhookMessage("11", "tok", "99", "edited")
    eq(last().url, BASE .. "/webhooks/11/tok/messages/99")
    eq(last().method, "PATCH")
    d.deleteWebhookMessage("11", "tok", "99")
    eq(last().method, "DELETE")
end)

test("every REST call reports (success, data, status) to its callback", function()
    local d = setup()
    local seen = 0
    local function cb(s, data, st)
        if s == true and type(data) == "table" and st == 200 then seen = seen + 1 end
    end
    local calls = {
        function() d.sendMessage("T", "5", "x", nil, cb) end,
        function() d.createChannel("T", "9", "n", nil, nil, cb) end,
        function() d.deleteChannel("T", "5", cb) end,
        function() d.editMessage("T", "5", "7", "x", cb) end,
        function() d.addReaction("T", "5", "7", "a", cb) end,
        function() d.pinMessage("T", "5", "7", cb) end,
        function() d.triggerTyping("T", "5", cb) end,
        function() d.getMessage("T", "5", "7", cb) end,
        function() d.getChannel("T", "5", cb) end,
        function() d.getGuild("T", "9", cb) end,
        function() d.getMember("T", "9", "3", cb) end,
        function() d.createDM("T", "3", cb) end,
        function() d.kickMember("T", "9", "3", cb) end,
        function() d.banMember("T", "9", "3", cb) end,
        function() d.unbanMember("T", "9", "3", cb) end,
        function() d.timeoutMember("T", "9", "3", 5, cb) end,
        function() d.addRole("T", "9", "3", "1", cb) end,
        function() d.removeRole("T", "9", "3", "1", cb) end,
        function() d.editChannel("T", "5", { name = "x" }, cb) end,
        function() d.createWebhook("T", "5", "n", cb) end,
        function() d.executeWebhook("1", "t", "x", cb) end,
    }
    for _, fn in ipairs(calls) do fn() end
    eq(seen, #calls)
end)

----------------------------------------------------------------------
-- utils
----------------------------------------------------------------------

test("permission constants and helpers", function()
    local d = T.fresh()
    eq(d.permissions.ADMINISTRATOR, 8)
    eq(d.permissions.SEND_MESSAGES, 2048)
    eq(d.permissions.VIEW_CHANNEL, 1024)
    eq(d.permissions.MODERATE_MEMBERS, 2 ^ 40)
    eq(d.permissions.PIN_MESSAGES, 2 ^ 51)
    eq(d.permissionString("SEND_MESSAGES", "VIEW_CHANNEL"), "3072")
    eq(d.permissionString("SEND_MESSAGES", 2048), "2048", "duplicates counted once")
    eq(d.permissionString(d.permissions.BAN_MEMBERS), "4")
    ok(d.hasPermission("3072", "SEND_MESSAGES"))
    ok(not d.hasPermission("1024", "SEND_MESSAGES"))
    ok(d.hasPermission(8, "BAN_MEMBERS"), "administrator has everything")
    ok(d.hasPermission(tostring(2 ^ 40), "MODERATE_MEMBERS"))
end)

test("permissionOverwrite", function()
    local d = T.fresh()
    eq(d.permissionOverwrite("123", "role", { "VIEW_CHANNEL", "SEND_MESSAGES" }, "ADD_REACTIONS"),
        { id = "123", type = 0, allow = "3072", deny = "64" })
    eq(d.permissionOverwrite("9", "member", nil, "VIEW_CHANNEL"), { id = "9", type = 1, allow = "0", deny = "1024" })
end)

test("mentions and tags", function()
    local d = T.fresh()
    eq(d.mentionUser("1"), "<@1>")
    eq(d.mentionRole("2"), "<@&2>")
    eq(d.mentionChannel("3"), "<#3>")
    eq(d.timestampTag(1700000000, "R"), "<t:1700000000:R>")
    eq(d.emojiTag("party", "5"), "<:party:5>")
    eq(d.emojiTag("party", "5", true), "<a:party:5>")
end)

test("color helper", function()
    local d = T.fresh()
    eq(d.color(255, 0, 0), 0xFF0000)
    eq(d.color("#00ff00"), 0x00FF00)
    eq(d.color("0x0000ff"), 0x0000FF)
    eq(d.color(123), 123)
end)

test("embed builder produces a Discord embed", function()
    local d = T.fresh()
    local e = d.embed()
        :setTitle("T"):setDescription("D"):setUrl("https://x"):setColor(255, 0, 0)
        :setFooter("F", "https://i"):setAuthor("A", "https://a", "https://ai")
        :setThumbnail("https://t"):setImage("https://im"):setTimestamp(0)
        :addField("n1", "v1", true):addField("n2", "v2")
    local b = e:build()
    eq(b.title, "T")
    eq(b.description, "D")
    eq(b.url, "https://x")
    eq(b.color, 0xFF0000)
    eq(b.footer, { text = "F", icon_url = "https://i" })
    eq(b.author, { name = "A", url = "https://a", icon_url = "https://ai" })
    eq(b.thumbnail, { url = "https://t" })
    eq(b.image, { url = "https://im" })
    eq(b.timestamp, "1970-01-01T00:00:00Z")
    eq(b.fields, { { name = "n1", value = "v1", inline = true }, { name = "n2", value = "v2", inline = false } })
    -- the builder itself encodes the same as its build()
    eq(d.json.encode(e), d.json.encode(b))
end)

test("embed builder truncates and limits fields", function()
    local d = T.fresh()
    local e = d.embed():setTitle(string.rep("a", 300)):setDescription(string.rep("b", 5000))
    eq(#e.title, 256)
    eq(#e.description, 4096)
    -- multi-byte characters are not cut in half
    local e2 = d.embed():setTitle(string.rep("\195\164", 300))
    eq(#e2.title, 512)
    for i = 1, 25 do e2:addField("n", "v") end
    T.throws(function() e2:addField("n", "v") end, "25 fields")
    eq(d.embed():length(), 0)
    eq(d.embed():setTitle("abc"):length(), 3)
end)

test("an empty embed builder encodes as an object", function()
    local d = T.fresh()
    eq(d.json.encode(d.embed()), "{}")
end)

test("formatEmbed still returns the legacy table (not a builder)", function()
    local d = T.fresh()
    local e = d.formatEmbed("t", nil, nil, nil)
    eq(e.title, "t")
    eq(getmetatable(e), nil)
end)

----------------------------------------------------------------------
-- additional REST endpoints
----------------------------------------------------------------------

test("users, bot guilds and leaving a guild", function()
    local d = setup()
    d.getUser("T", "5")
    eq(last().url, BASE .. "/users/5")
    d.getBotGuilds("T", { limit = 10, after = "9", with_counts = true })
    eq(last().url, BASE .. "/users/@me/guilds?after=9&limit=10&with_counts=true")
    d.getBotGuilds("T")
    eq(last().url, BASE .. "/users/@me/guilds")
    d.leaveGuild("T", "7")
    eq(last().method, "DELETE")
    eq(last().url, BASE .. "/users/@me/guilds/7")
end)

test("role endpoints build permission strings and colors", function()
    local d = setup()
    d.createRole("T", "1", { name = "Mod", permissions = { "KICK_MEMBERS", "BAN_MEMBERS" }, color = "#ff0000", hoist = true, reason = "why" })
    eq(last().method, "POST")
    eq(last().url, BASE .. "/guilds/1/roles")
    eq(T.lastBody(), { name = "Mod", permissions = "6", color = 16711680, hoist = true })
    eq(last().h["x-audit-log-reason"], "why")
    d.editRole("T", "1", "2", { permissions = 8, name = "Admin" })
    eq(last().method, "PATCH")
    eq(last().url, BASE .. "/guilds/1/roles/2")
    eq(T.lastBody().permissions, "8")
    d.deleteRole("T", "1", "2", "cleanup")
    eq(last().method, "DELETE")
    eq(last().h["x-audit-log-reason"], "cleanup")
    d.deleteRole("T", "1", "2", function() end)
    eq(last().h["x-audit-log-reason"], nil)
end)

test("invites, emojis, audit log, guild edit, move member", function()
    local d = setup()
    d.createInvite("T", "5", { max_age = 0, reason = "r" })
    eq(last().url, BASE .. "/channels/5/invites")
    eq(T.lastBody(), { max_age = 0 })
    d.createInvite("T", "5")
    eq(last().body, "{}", "an empty invite body is {} and not []")
    d.getChannelInvites("T", "5")
    eq(last().url, BASE .. "/channels/5/invites")
    d.getGuildInvites("T", "1")
    eq(last().url, BASE .. "/guilds/1/invites")
    d.deleteInvite("T", "abc123", "r")
    eq(last().url, BASE .. "/invites/abc123")
    d.getEmojis("T", "1")
    eq(last().url, BASE .. "/guilds/1/emojis")
    d.createEmoji("T", "1", "party", "data:image/png;base64,AAAA", "r")
    eq(T.lastBody().name, "party")
    eq(T.lastBody().image, "data:image/png;base64,AAAA")
    d.deleteEmoji("T", "1", "9")
    eq(last().url, BASE .. "/guilds/1/emojis/9")
    d.getAuditLog("T", "1", { user_id = "2", action_type = 20, limit = 5 })
    eq(last().url, BASE .. "/guilds/1/audit-logs?action_type=20&limit=5&user_id=2")
    d.editGuild("T", "1", { name = "New" }, "r")
    eq(last().method, "PATCH")
    eq(T.lastBody(), { name = "New" })
    d.moveMember("T", "1", "2", "3")
    eq(T.lastBody(), { channel_id = "3" })
    d.moveMember("T", "1", "2", nil)
    ok(last().body:find('"channel_id":null', 1, true), last().body)
end)

test("webhook getters need no token", function()
    local d = setup()
    d.getWebhook("1", "tok")
    eq(last().url, BASE .. "/webhooks/1/tok")
    eq(last().h["authorization"], nil)
    d.getWebhookMessage("1", "tok", "9")
    eq(last().url, BASE .. "/webhooks/1/tok/messages/9")
end)

test("deleteChannel takes an optional audit log reason", function()
    local d = setup()
    d.deleteChannel("T", "5", function() end, "cleanup")
    eq(last().h["x-audit-log-reason"], "cleanup")
    d.deleteChannel("T", "5", "other reason")
    eq(last().h["x-audit-log-reason"], "other%20reason")
    d.deleteChannel("T", "5")
    eq(last().h["x-audit-log-reason"], nil)
end)

test("sendLong sends the pieces in order, extras with the last one", function()
    local d = setup()
    local text = string.rep("line\n", 900) -- 4500 characters
    local res, status
    d.sendLong("T", "5", { content = text, embeds = { { title = "e" } } }, function(success, list) res = list; status = success end)
    eq(status, true)
    eq(#res, 3)
    local reqs = mock.http.log
    eq(#reqs, 3)
    eq(reqs[1].json.embeds, nil)
    eq(reqs[3].json.embeds, { { title = "e" } })
    for _, r in ipairs(reqs) do ok(#r.json.content <= 2000) end
    local total = 0
    for _, r in ipairs(reqs) do total = total + #r.json.content end
    ok(total >= 4400, "nothing was lost")
end)

test("sendLong stops at the first failure", function()
    local d = T.fresh()
    local n = 0
    mock.http.handler = function() n = n + 1; return { code = n == 1 and 200 or 500, body = { id = "1" } } end
    local success, status
    d.sendLong("T", "5", string.rep("a", 5000), function(s, data, st) success, status = s, st end)
    eq(success, false)
    eq(status, 500)
    eq(mock.http.count(), 2)
end)

test("sendLong with a short string sends one message", function()
    local d = setup()
    d.sendLong("T", "5", "hi")
    eq(mock.http.count(), 1)
    eq(T.lastBody(), { content = "hi" })
end)
