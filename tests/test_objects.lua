local T = ...
local test, eq, ok = T.test, T.eq, T.ok
local mock = T.mock

T.suite("objects")

local BASE = "https://discord.com/api/v10"
local HELLO = { op = 10, d = { heartbeat_interval = 40000 } }

local function start(opts)
    local d = T.fresh()
    d.random = function() return 0.5 end
    mock.autoReply(200, { id = "9" })
    local gw = d.startGateway("TOKEN", 513, opts)
    local ws = mock.ws.last()
    ws:_connect()
    ws:_recv(HELLO)
    ws:_recv({ op = 0, t = "READY", s = 1, d = { session_id = "S", resume_gateway_url = "wss://r", user = { id = "BOT" }, guilds = {} } })
    return d, gw, ws
end

local function msg(content, author)
    return { id = "100", channel_id = "C1", guild_id = "G1", content = content, author = author or { id = "U1", username = "alice" } }
end

local function last() return mock.http.last() end

test("OnMessage hands over an object with the original fields and methods", function()
    local d, gw, ws = start()
    local got
    gw:OnMessage(function(m) got = m end)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = msg("hi") })
    eq(got.content, "hi")
    eq(got.author.username, "alice")
    ok(type(got.Reply) == "function")
end)

test("message:Reply replies without pinging the author by default", function()
    local d, gw, ws = start()
    gw:OnMessage(function(m) m:Reply("pong") end)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = msg("ping") })
    eq(last().url, BASE .. "/channels/C1/messages")
    local b = T.lastBody()
    eq(b.content, "pong")
    eq(b.message_reference.message_id, "100")
    eq(b.allowed_mentions.replied_user, false)
    ok(last().h["authorization"] == "Bot TOKEN")
end)

test("message:Reply with mention_author = true pings", function()
    local d, gw, ws = start()
    gw:OnMessage(function(m) m:Reply({ content = "x", mention_author = true }) end)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = msg("ping") })
    eq(T.lastBody().allowed_mentions, nil)
end)

test("OnMessage ignores the bot's own messages unless asked", function()
    local d, gw, ws = start()
    local n = 0
    gw:OnMessage(function() n = n + 1 end)
    gw:OnMessage(function() n = n + 10 end, { ignoreSelf = false })
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = msg("echo", { id = "BOT", bot = true }) })
    eq(n, 10)
end)

test("OnMessage ignoreBots skips every bot", function()
    local d, gw, ws = start()
    local n = 0
    gw:OnMessage(function() n = n + 1 end, { ignoreBots = true })
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = msg("x", { id = "OTHERBOT", bot = true }) })
    eq(n, 0)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 3, d = msg("x") })
    eq(n, 1)
end)

test("OnMessage with a prefix parses the command", function()
    local d, gw, ws = start()
    local name, args, argString, n = nil, nil, nil, 0
    gw:OnMessage(function(m, n_, a, s) n = n + 1; name, args, argString = n_, a, s end, { prefix = "!" })
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = msg("hello") })
    eq(n, 0)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 3, d = msg("!Ban 123 being rude") })
    eq(name, "ban")
    eq(args, { "123", "being", "rude" })
    eq(argString, "123 being rude")
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 4, d = msg("!") })
    eq(n, 1, "a bare prefix is no command")
end)

test("message helpers: Send Edit Delete React Pin Crosspost StartThread Typing", function()
    local d, gw, ws = start()
    local m = d.wrapMessage("TOKEN", msg("x"))
    m:Send("a")
    eq(last().url, BASE .. "/channels/C1/messages")
    m:Edit("b")
    eq(last().method, "PATCH")
    eq(last().url, BASE .. "/channels/C1/messages/100")
    m:Delete("spam")
    eq(last().method, "DELETE")
    eq(last().h["x-audit-log-reason"], "spam")
    m:React("<:party:55>")
    T.contains(last().url, "/reactions/party%3A55/@me")
    m:Unreact("👍")
    eq(last().method, "DELETE")
    m:Pin("r")
    eq(last().url, BASE .. "/channels/C1/messages/pins/100")
    m:Unpin()
    eq(last().method, "DELETE")
    m:Crosspost()
    eq(last().url, BASE .. "/channels/C1/messages/100/crosspost")
    m:StartThread("talk")
    eq(last().url, BASE .. "/channels/C1/messages/100/threads")
    eq(T.lastBody().name, "talk")
    m:Typing()
    eq(last().url, BASE .. "/channels/C1/typing")
end)

test("message:DMAuthor opens a DM and sends", function()
    local d, gw, ws = start()
    mock.http.handler = function(req)
        if req.url:find("/users/@me/channels", 1, true) then return { code = 200, body = { id = "DM1" } } end
        return { code = 200, body = { id = "m" } }
    end
    local m = d.wrapMessage("TOKEN", msg("x"))
    m:DMAuthor("psst")
    eq(last().url, BASE .. "/channels/DM1/messages")
    local failed
    d.wrapMessage("TOKEN", { id = "1", channel_id = "2" }):DMAuthor("x", function(s) failed = s end)
    eq(failed, false)
end)

test("message predicates, command parsing, link and time", function()
    local d = T.fresh()
    local m = d.wrapMessage("T", { id = "175928847299117063", channel_id = "C", guild_id = "G", content = "!hi a b",
        author = { id = "1", bot = true }, mentions = { { id = "7" } } })
    eq(m:IsBot(), true)
    eq(m:IsDM(), false)
    eq(m:Mentions("7"), true)
    eq(m:Mentions("8"), false)
    eq(m:Mentions(), true)
    eq(m:Link(), "https://discord.com/channels/G/C/175928847299117063")
    T.near(m:CreatedAt(), 1462015105.796, 0.002)
    local name, args = m:Command()
    eq(name, "hi")
    eq(args, { "a", "b" })
    eq(m:Command("?"), nil)
    local dm = d.wrapMessage("T", { id = "1", channel_id = "C", content = "x" })
    eq(dm:IsDM(), true)
    eq(dm:IsBot(), false)
    eq(dm:Link(), "https://discord.com/channels/@me/C/1")
end)

test("an unbound object raises a clear error", function()
    local d = T.fresh()
    T.throws(function() setmetatable({ id = "1", channel_id = "2" }, d.Message):Reply("x") end, "not bound")
end)

test("the token is not stored in the object data", function()
    local d = T.fresh()
    local m = d.wrapMessage("SECRET", { id = "1", channel_id = "2" })
    for k, v in pairs(m) do ok(v ~= "SECRET", "token leaked in field " .. tostring(k)) end
end)

test("OnMemberJoin gives a member object with moderation helpers", function()
    local d, gw, ws = start()
    local m
    gw:OnMemberJoin(function(x) m = x end)
    ws:_recv({ op = 0, t = "GUILD_MEMBER_ADD", s = 2, d = { guild_id = "G1", user = { id = "U5" }, roles = {} } })
    eq(m:UserId(), "U5")
    eq(m:Mention(), "<@U5>")
    m:Kick("raid")
    eq(last().url, BASE .. "/guilds/G1/members/U5")
    eq(last().method, "DELETE")
    m:Ban({ delete_message_seconds = 60, reason = "raid" })
    eq(last().url, BASE .. "/guilds/G1/bans/U5")
    m:AddRole("R1", "welcome")
    eq(last().url, BASE .. "/guilds/G1/members/U5/roles/R1")
    m:RemoveRole("R1")
    eq(last().method, "DELETE")
    m:Timeout(60, "calm down")
    ok(T.lastBody().communication_disabled_until)
    m:SetNickname("Newbie")
    eq(T.lastBody(), { nick = "Newbie" })
    mock.http.handler = function(req)
        if req.url:find("/users/@me/channels", 1, true) then return { code = 200, body = { id = "DM1" } } end
        return { code = 200, body = {} }
    end
    m:SendDM("welcome!")
    eq(last().url, BASE .. "/channels/DM1/messages")
end)

test("OnMemberLeave gets guild_id and user", function()
    local d, gw, ws = start()
    local m
    gw:OnMemberLeave(function(x) m = x end)
    ws:_recv({ op = 0, t = "GUILD_MEMBER_REMOVE", s = 2, d = { guild_id = "G1", user = { id = "U6" } } })
    eq(m:UserId(), "U6")
    eq(m.guild_id, "G1")
end)

test("OnReaction wraps reactions, skips the bot and can report removals", function()
    local d, gw, ws = start()
    local seen = {}
    gw:OnReaction(function(r, removed) seen[#seen + 1] = { r:EmojiString(), removed } end, { removals = true })
    ws:_recv({ op = 0, t = "MESSAGE_REACTION_ADD", s = 2, d = { user_id = "BOT", channel_id = "C1", message_id = "M1", emoji = { name = "👍" } } })
    eq(#seen, 0)
    ws:_recv({ op = 0, t = "MESSAGE_REACTION_ADD", s = 3, d = { user_id = "U1", channel_id = "C1", message_id = "M1", emoji = { name = "👍" } } })
    ws:_recv({ op = 0, t = "MESSAGE_REACTION_REMOVE", s = 4, d = { user_id = "U1", channel_id = "C1", message_id = "M1", emoji = { name = "party", id = "5" } } })
    eq(seen, { { "👍", false }, { "party:5", true } })
end)

test("reaction helpers", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    local r = d.wrapReaction("T", { user_id = "U1", channel_id = "C1", message_id = "M1", emoji = { name = "party", id = "5" } })
    r:Remove()
    eq(last().method, "DELETE")
    T.contains(last().url, "/channels/C1/messages/M1/reactions/party%3A5/U1")
    r:GetMessage()
    eq(last().url, BASE .. "/channels/C1/messages/M1")
    r:Reply("thanks")
    eq(T.lastBody().message_reference.message_id, "M1")
    eq(d.wrapReaction("T", { emoji = { name = "x" } }):EmojiString(), "x")
    eq(d.wrapReaction("T", {}):EmojiString(), nil)
end)

test("handler registration validates its argument", function()
    local d, gw = start()
    T.throws(function() gw:OnMessage("x") end, "needs a function")
    T.throws(function() gw:OnMessageUpdate() end, "needs a function")
    T.throws(function() gw:OnMemberJoin() end, "needs a function")
    T.throws(function() gw:OnMemberLeave() end, "needs a function")
    T.throws(function() gw:OnReaction() end, "needs a function")
end)

test("OnMessageUpdate sees edits", function()
    local d, gw, ws = start()
    local c
    gw:OnMessageUpdate(function(m) c = m.content end)
    ws:_recv({ op = 0, t = "MESSAGE_UPDATE", s = 2, d = msg("edited") })
    eq(c, "edited")
end)

test("escape_mentions in a payload removes pings from the text", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    d.sendMessageEx("T", "5", { content = "hi @everyone <@1>", escape_mentions = true })
    local b = T.lastBody()
    eq(b.escape_mentions, nil)
    ok(not b.content:find("@everyone", 1, true))
    eq(b.allowed_mentions.parse, {})
    -- an explicit allowed_mentions wins
    d.sendMessageEx("T", "5", { content = "x", escape_mentions = true, allowed_mentions = d.allowedMentions({ parse = { "users" } }) })
    eq(T.lastBody().allowed_mentions.parse, { "users" })
end)
