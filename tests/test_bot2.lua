local T = ...
local test, eq, ok = T.test, T.eq, T.ok
local mock = T.mock

T.suite("bot2")

local BASE = "https://discord.com/api/v10"
local HELLO = { op = 10, d = { heartbeat_interval = 40000 } }

local function last() return mock.http.last() end

local function newBot(guild)
    local d = T.fresh()
    d.random = function() return 0.5 end
    mock.http.handler = function(req)
        if req.url == BASE .. "/users/@me" then return { code = 200, body = { id = "BOT1", username = "bot" } } end
        if req.url == BASE .. "/applications/@me" then return { code = 200, body = { id = "APP1" } } end
        return { code = 200, body = { id = "1" } }
    end
    local bot = dsBot("TOKEN", guild)
    mock.http.clear()
    return d, bot
end

local function connect(bot, intents, opts)
    local con = bot:initWss(intents or 513, opts)
    local ws = mock.ws.last()
    ws:_connect()
    ws:_recv(HELLO)
    ws:_recv({ op = 0, t = "READY", s = 1, d = { session_id = "S", resume_gateway_url = "wss://r", user = { id = "BOT1" }, guilds = {} } })
    return con, ws
end

----------------------------------------------------------------------
-- constructor and argument validation
----------------------------------------------------------------------

test("dsBot validates token, guild and intents", function()
    local d = T.fresh()
    mock.autoReply(200, { id = "1" })
    T.throws(function() dsBot(nil) end, "bot token")
    T.throws(function() dsBot("") end, "bot token")
    T.throws(function() dsBot("Bot   ") end, "bot token")
    T.throws(function() dsBot(123) end, "bot token")
    T.throws(function() dsBot("T", {}) end, "guild id")
    local bot = dsBot("T", 12345)
    eq(bot.guild, "12345", "a numeric guild id is turned into a string")
    T.throws(function() bot:initWss("all") end, "intents must be a number")
    T.throws(function() d.startGateway("T", "all") end, "intents must be a number")
    T.throws(function() d.startGateway(nil, 1) end, "token")
end)

----------------------------------------------------------------------
-- hooks
----------------------------------------------------------------------

test("bot:AddHook: several events, handler lists, case-insensitive names, validation", function()
    local d, bot = newBot("G1")
    local con, ws = connect(bot)
    local seen = {}
    local id = bot:AddHook({ "guild_member_add", "GUILD_MEMBER_REMOVE" }, function(_, name) seen[#seen + 1] = name end)
    bot:AddHook("MESSAGE_CREATE", { function() seen[#seen + 1] = "a" end, function() seen[#seen + 1] = "b" end })
    ws:_recv({ op = 0, t = "GUILD_MEMBER_ADD", s = 2, d = {} })
    ws:_recv({ op = 0, t = "GUILD_MEMBER_REMOVE", s = 3, d = {} })
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 4, d = {} })
    eq(seen, { "GUILD_MEMBER_ADD", "GUILD_MEMBER_REMOVE", "a", "b" })
    ok(bot:RemoveHook({ "GUILD_MEMBER_ADD", "GUILD_MEMBER_REMOVE" }, id))
    ws:_recv({ op = 0, t = "GUILD_MEMBER_ADD", s = 5, d = {} })
    eq(#seen, 4)
    T.throws(function() bot:AddHook(nil, function() end) end, "event name")
    T.throws(function() bot:AddHook("X", 5) end, "needs a function")
    T.throws(function() bot:AddHook("X", {}) end, "empty list")
    T.throws(function() bot:AddHook("X", { 1 }) end, "not a function")
end)

test("bot hooks added before initWss, as a list or multi event, survive a second initWss", function()
    local d, bot = newBot("G1")
    local n = 0
    bot:AddHook("MESSAGE_CREATE", { function() n = n + 1 end, function() n = n + 10 end })
    bot:AddHook({ "READY", "RESUMED" }, function() n = n + 100 end)
    local con, ws = connect(bot)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = {} })
    eq(n, 111, "two message handlers and READY")
    local con2, ws2 = connect(bot)
    ws2:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = {} })
    eq(n, 222)
end)

test("bot:AddHooks registers a table of handlers", function()
    local d, bot = newBot("G1")
    local got = {}
    local ids = bot:AddHooks({ MESSAGE_CREATE = function() got[#got + 1] = "m" end, TYPING_START = { function() got[#got + 1] = "t1" end } })
    ok(ids.MESSAGE_CREATE and ids.TYPING_START)
    local con, ws = connect(bot)
    ws:_recv({ op = 0, t = "TYPING_START", s = 2, d = {} })
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 3, d = {} })
    eq(got, { "t1", "m" })
    T.throws(function() bot:AddHooks(5) end, "needs a table")
end)

test("bot:OnMessage works before initWss, skips itself and replies", function()
    local d, bot = newBot("G1")
    local replies = 0
    bot:OnMessage(function(msg)
        replies = replies + 1
        msg:Reply("pong")
    end)
    local con, ws = connect(bot)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = { id = "5", channel_id = "C1", content = "ping", author = { id = "BOT1" } } })
    eq(replies, 0, "the bot's own message is ignored")
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 3, d = { id = "6", channel_id = "C1", content = "ping", author = { id = "U1" } } })
    eq(replies, 1)
    eq(last().url, BASE .. "/channels/C1/messages")
    eq(last().json.message_reference.message_id, "6")
    eq(last().h["authorization"], "Bot TOKEN")
end)

test("bot:OnMessage with a prefix, OnMemberJoin, OnMemberLeave, OnReaction, OnMessageUpdate", function()
    local d, bot = newBot("G1")
    local log = {}
    bot:OnMessage(function(m, cmd, args) log[#log + 1] = "cmd:" .. cmd .. ":" .. #args end, { prefix = "!" })
    bot:OnMemberJoin(function(m) log[#log + 1] = "join:" .. m:UserId() end)
    bot:OnMemberLeave(function(m) log[#log + 1] = "leave:" .. m:UserId() end)
    bot:OnReaction(function(r, removed) log[#log + 1] = "react:" .. r:EmojiString() .. tostring(removed) end, { removals = true })
    bot:OnMessageUpdate(function(m) log[#log + 1] = "edit:" .. m.content end)
    local con, ws = connect(bot)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = { id = "1", channel_id = "C", content = "!kick a b", author = { id = "U" } } })
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 3, d = { id = "2", channel_id = "C", content = "chat", author = { id = "U" } } })
    ws:_recv({ op = 0, t = "GUILD_MEMBER_ADD", s = 4, d = { guild_id = "G", user = { id = "U7" } } })
    ws:_recv({ op = 0, t = "GUILD_MEMBER_REMOVE", s = 5, d = { guild_id = "G", user = { id = "U7" } } })
    ws:_recv({ op = 0, t = "MESSAGE_REACTION_ADD", s = 6, d = { user_id = "U", channel_id = "C", message_id = "1", emoji = { name = "x" } } })
    ws:_recv({ op = 0, t = "MESSAGE_REACTION_REMOVE", s = 7, d = { user_id = "U", channel_id = "C", message_id = "1", emoji = { name = "x" } } })
    ws:_recv({ op = 0, t = "MESSAGE_UPDATE", s = 8, d = { id = "1", channel_id = "C", content = "new", author = { id = "U" } } })
    eq(log, { "cmd:kick:2", "join:U7", "leave:U7", "react:xfalse", "react:xtrue", "edit:new" })
    T.throws(function() bot:OnMessage(5) end, "needs a function")
end)

test("bot:OnMessage handler can be removed again", function()
    local d, bot = newBot("G1")
    local n = 0
    local id = bot:OnMessage(function() n = n + 1 end)
    local con, ws = connect(bot)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = { id = "1", channel_id = "C", content = "x", author = { id = "U" } } })
    ok(bot:RemoveHook("MESSAGE_CREATE", id))
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 3, d = { id = "2", channel_id = "C", content = "x", author = { id = "U" } } })
    eq(n, 1)
end)

----------------------------------------------------------------------
-- new wrappers
----------------------------------------------------------------------

test("new bot wrappers hit the right endpoints with the bot token", function()
    local d, bot = newBot("G1")
    local function check(method, url)
        eq(last().method, method)
        eq(last().url, BASE .. url)
        eq(last().h["authorization"], "Bot TOKEN")
    end
    bot:GetUser("5"); check("GET", "/users/5")
    bot:GetBotGuilds({ limit = 5 }); check("GET", "/users/@me/guilds?limit=5")
    bot:LeaveGuild("9"); check("DELETE", "/users/@me/guilds/9")
    bot:CreateRole({ name = "Mod", permissions = { "KICK_MEMBERS" } }); check("POST", "/guilds/G1/roles")
    eq(T.lastBody().permissions, "2")
    bot:EditRole("R", { name = "x" }); check("PATCH", "/guilds/G1/roles/R")
    bot:DeleteRole("R", "why"); check("DELETE", "/guilds/G1/roles/R")
    bot:GetEmojis(); check("GET", "/guilds/G1/emojis")
    bot:CreateEmoji("e", "data:image/png;base64,AA"); check("POST", "/guilds/G1/emojis")
    bot:DeleteEmoji("E"); check("DELETE", "/guilds/G1/emojis/E")
    bot:GetAuditLog({ limit = 3 }); check("GET", "/guilds/G1/audit-logs?limit=3")
    bot:EditGuild({ name = "n" }); check("PATCH", "/guilds/G1")
    bot:MoveMember("U", "V1"); check("PATCH", "/guilds/G1/members/U")
    bot:GetGuildInvites(); check("GET", "/guilds/G1/invites")
    bot:CreateInvite("C", { max_age = 60 }); check("POST", "/channels/C/invites")
    bot:GetChannelInvites("C"); check("GET", "/channels/C/invites")
    bot:DeleteInvite("abc"); check("DELETE", "/invites/abc")
    bot:RemoveUserReaction("C", "M", "👍", "U"); eq(last().method, "DELETE")
    bot:RemoveAllReactions("C", "M"); check("DELETE", "/channels/C/messages/M/reactions")
    bot:GetThreadMembers("T1"); check("GET", "/channels/T1/thread-members")
    bot:SendLong("C", "hello"); check("POST", "/channels/C/messages")
end)

test("webhook wrappers need no bot token", function()
    local d, bot = newBot("G1")
    bot:ExecuteWebhook("W", "WT", "hi", { wait = true })
    eq(last().url, BASE .. "/webhooks/W/WT?wait=true")
    eq(last().h["authorization"], nil)
    bot:EditWebhookMessage("W", "WT", "M", "edit")
    eq(last().method, "PATCH")
    bot:DeleteWebhookMessage("W", "WT", "M")
    eq(last().method, "DELETE")
end)

test("guild wrappers without a default guild raise the clear error", function()
    local d, bot = newBot(nil)
    T.throws(function() bot:CreateRole({}) end, "no default guild")
    T.throws(function() bot:GetAuditLog() end, "no default guild")
    bot:Guild("G7"):GetEmojis()
    eq(last().url, BASE .. "/guilds/G7/emojis")
end)

----------------------------------------------------------------------
-- Shutdown
----------------------------------------------------------------------

test("bot:Shutdown closes the gateway and leaves no timers behind", function()
    local d, bot = newBot("G1")
    bot:SlashCommand("ping", "x", function(ctx) ctx:Reply("pong") end)
    local con, ws = connect(bot)
    local waited
    bot:WaitFor("MESSAGE_CREATE", nil, 60, function(data, err) waited = err end)
    bot:AwaitMessage("C1", function() end)
    -- an interaction whose handler never answers keeps its auto-defer timer
    local router = bot:Router()
    router:command("slow", function() end)
    router:handle({ id = "I9", token = "IT", application_id = "APP1", type = 2, data = { name = "slow", type = 1 } })
    ok(mock.hasTimerLike("DisFlipAD_"))
    ok(mock.hasTimerLike("disFlipMsgAwait"))
    bot:Shutdown()
    eq(waited, "closed")
    eq(mock.timerCount(), 0, "timers left: " .. mock.timerCount())
    eq(bot.con, nil)
    eq(ws.closed, true)
    mock.advance(1000)
    eq(#mock.ws.list, 1, "no reconnect")
    bot:Shutdown() -- twice is fine
end)

test("bot:Shutdown cancels queued requests of this bot only", function()
    local d, bot = newBot("G1")
    local other = dsBot("OTHER")
    mock.http.clear()
    mock.http.handler = function() return nil end -- nothing is answered, so requests stay in the queue
    local errs = {}
    for i = 1, 3 do bot:Send("C1", "m" .. i, function(s, data) errs[#errs + 1] = data.error end) end
    for i = 1, 3 do other:Send("C1", "m" .. i) end
    eq(bot:Shutdown(), 2)
    eq(errs, { "cancelled", "cancelled" })
    eq(d.queueSize(), 2, "the other bot keeps its queue")
end)

test("a bot can be started again after Shutdown, hooks and commands are kept", function()
    local d, bot = newBot("G1")
    local n = 0
    bot:AddHook("MESSAGE_CREATE", function() n = n + 1 end)
    bot:SlashCommand("ping", "x", function(ctx) ctx:Reply("pong") end)
    local con, ws = connect(bot)
    bot:Shutdown()
    local con2, ws2 = connect(bot)
    ws2:_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = {} })
    eq(n, 1)
    mock.http.clear()
    ws2:_recv({ op = 0, t = "INTERACTION_CREATE", s = 3, d = { id = "I", token = "T", application_id = "APP1", type = 2,
        data = { name = "ping", type = 1 } } })
    eq(last().json.data.content, "pong")
    bot:Shutdown()
end)

test("router:shutdown removes auto-defer timers and detaches", function()
    local d = T.fresh()
    mock.autoReply(200, {})
    local r = d.createRouter("T")
    r:command("slow", function() end)
    r:handle({ id = "I1", token = "T", application_id = "A", type = 2, data = { name = "slow", type = 1 } })
    ok(mock.hasTimerLike("DisFlipAD_"))
    r:shutdown()
    eq(mock.timerCount(), 0)
    -- answering before the timer fires also clears the bookkeeping
    r:handle({ id = "I2", token = "T", application_id = "A", type = 2, data = { name = "slow", type = 1 } })
    r:command("fast", function(ctx) ctx:Reply("x") end)
    r:handle({ id = "I3", token = "T", application_id = "A", type = 2, data = { name = "fast", type = 1 } })
    mock.advance(5)
    eq(next(r.timers), nil, "no timer name is left behind")
end)
