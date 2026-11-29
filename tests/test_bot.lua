local T = ...
local test, eq, ok = T.test, T.eq, T.ok
local mock = T.mock

T.suite("bot")

local BASE = "https://discord.com/api/v10"
local HELLO = { op = 10, d = { heartbeat_interval = 40000 } }

local function last() return mock.http.last() end

local function newBot(guild)
    local d = T.fresh()
    mock.http.handler = function(req)
        if req.url == BASE .. "/users/@me" then return { code = 200, body = { id = "BOT1", username = "bot" } } end
        if req.url == BASE .. "/applications/@me" then return { code = 200, body = { id = "APP1" } } end
        return { code = 200, body = { id = "1" } }
    end
    local bot = dsBot("TOKEN", guild)
    mock.http.clear()
    return d, bot
end

local function slashInteraction(name, options)
    return {
        id = "I1", token = "ITOKEN", application_id = "APP1", type = 2, guild_id = "G1", channel_id = "C1",
        member = { user = { id = "U1", username = "alice" } },
        data = { id = "CMD", name = name, type = 1, options = options }
    }
end

test("dsBot loads before lib.lua (alphabetical autorun order)", function()
    mock.reset()
    dofile(mock.root .. "/lua/autorun/server/bot.lua")
    ok(dsBot)
    eq(disFlip, nil, "bot.lua must not need disFlip while loading")
    dofile(mock.root .. "/lua/autorun/server/lib.lua")
    ok(disFlip)
end)

test("dsBot(token, guild) authenticates and keeps the guild", function()
    local d, bot = newBot("G1")
    eq(bot.guild, "G1")
    eq(bot.user.username, "bot")
    eq(bot.id, "BOT1")
end)

test("dsBot(token) works without a guild (multi guild)", function()
    local d, bot = newBot(nil)
    eq(bot.guild, nil)
    bot:SendMsg("5", "hi")
    eq(last().url, BASE .. "/channels/5/messages")
    T.throws(function() bot:createChannel("x") end, "no default guild")
    T.throws(function() bot:Kick("1") end, "no default guild")
end)

test("dsBot raises on a bad token", function()
    local d = T.fresh()
    mock.autoReply(401, { message = "401: Unauthorized" })
    T.throws(function() dsBot("BAD", "G") end, "can't auth")
end)

test("protected p__ keys cannot be overwritten, normal fields can", function()
    local d, bot = newBot("G1")
    T.throws(function() bot.p__token = "x" end, "protected")
    T.throws(function() bot.p__router = {} end, "protected")
    eq(bot.p__token, "TOKEN")
    bot.custom = 5
    eq(bot.custom, 5)
    eq(bot.doesNotExist, nil, "unknown keys are nil, not an infinite recursion")
end)

test("two bots keep separate tokens", function()
    local d, a = newBot("G1")
    local b = dsBot("OTHER", "G2")
    eq(a.p__token, "TOKEN")
    eq(b.p__token, "OTHER")
end)

test("Guild(id) view uses another guild and shares the token", function()
    local d, bot = newBot("G1")
    bot:Guild("G2"):Kick("U5", "bye")
    eq(last().url, BASE .. "/guilds/G2/members/U5")
    eq(last().h["authorization"], "Bot TOKEN")
    bot:Kick("U5")
    eq(last().url, BASE .. "/guilds/G1/members/U5")
end)

test("legacy methods keep working: SendMsg, FormatEmbed, createChannel, deleteChannel", function()
    local d, bot = newBot("G1")
    bot:SendMsg("5", "hello", bot:FormatEmbed("t", "d", 1, "f"))
    eq(T.lastBody().content, "hello")
    eq(T.lastBody().embeds[1].title, "t")
    bot:createChannel("room", "77", nil)
    eq(last().url, BASE .. "/guilds/G1/channels")
    eq(T.lastBody().parent_id, "77")
    bot:deleteChannel("9")
    eq(last().method, "DELETE")
end)

test("legacy ReadMessages / GetGuildMembers", function()
    local d, bot = newBot("G1")
    mock.http.handler = function(req)
        if req.url:find("/roles", 1, true) then return { code = 200, body = {} } end
        if req.url:find("/members", 1, true) then return { code = 200, body = { { user = { id = "1", username = "u", discriminator = "0" }, roles = {} } } } end
        return { code = 200, body = { { id = "1" } } }
    end
    local msgs = bot:ReadMessages("5")
    eq(#msgs, 1)
    local members
    bot:GetGuildMembers(function(m) members = m end)
    eq(members["1"].username, "u")
end)

test("SendMsg accepts the new callback", function()
    local d, bot = newBot("G1")
    local res
    bot:SendMsg("5", "x", nil, function(s, data, st) res = { s, st } end)
    eq(res, { true, 200 })
end)

test("wrappers forward with the bot token", function()
    local d, bot = newBot("G1")
    bot:EditMsg("5", "7", "new")
    eq(last().method, "PATCH")
    bot:React("5", "7", "x")
    eq(last().method, "PUT")
    bot:Ban("U1", { delete_message_seconds = 60, reason = "r" })
    eq(last().url, BASE .. "/guilds/G1/bans/U1")
    bot:Timeout("U1", 60)
    eq(last().url, BASE .. "/guilds/G1/members/U1")
    bot:AddRole("U1", "R1")
    eq(last().url, BASE .. "/guilds/G1/members/U1/roles/R1")
    bot:Typing("5")
    eq(last().url, BASE .. "/channels/5/typing")
    bot:Reply("5", "7", "answer")
    eq(T.lastBody().message_reference.message_id, "7")
    bot:CreateVoiceChannel("v")
    eq(T.lastBody().type, 2)
    bot:SendDM("U1", "psst")
    eq(last().url, BASE .. "/channels/1/messages")
end)

test("ListGuildMembers paginates", function()
    local d, bot = newBot("G1")
    local res
    bot:ListGuildMembers(nil, function(s, members) res = { s, #members } end)
    eq(res[1], true)
end)

----------------------------------------------------------------------
-- gateway through the bot
----------------------------------------------------------------------

test("initWss connects and AddHook delivers events (several per event)", function()
    local d, bot = newBot("G1")
    local con = bot:initWss(d.intents.GUILD_MESSAGES + d.intents.MESSAGE_CONTENT)
    ok(con)
    local ws = mock.ws.last()
    eq(ws.url, "wss://gateway.discord.gg/?v=10&encoding=json")
    local got = {}
    bot:AddHook("MESSAGE_CREATE", function(m) got[#got + 1] = "a" .. m.content end)
    bot:AddHook("MESSAGE_CREATE", function(m) got[#got + 1] = "b" .. m.content end)
    ws:_connect(); ws:_recv(HELLO)
    ws:_recv({ op = 0, t = "MESSAGE_CREATE", s = 1, d = { content = "x" } })
    eq(got, { "ax", "bx" })
    eq(ws:sentOp(2)[1].d.intents, 512 + 32768)
end)

test("AddHook before initWss is applied when the gateway starts", function()
    local d, bot = newBot("G1")
    local seen
    local id = bot:AddHook("MESSAGE_CREATE", function(m) seen = m.content end)
    ok(id)
    bot:initWss(512)
    mock.ws.last():_recv({ op = 0, t = "MESSAGE_CREATE", s = 1, d = { content = "early" } })
    eq(seen, "early")
end)

test("RemoveHook", function()
    local d, bot = newBot("G1")
    bot:initWss(512)
    local n = 0
    local id = bot:AddHook("E", function() n = n + 1 end)
    mock.ws.last():_recv({ op = 0, t = "E", s = 1, d = {} })
    ok(bot:RemoveHook("E", id))
    mock.ws.last():_recv({ op = 0, t = "E", s = 2, d = {} })
    eq(n, 1)
end)

test("WaitFor replaces AwaitMessage", function()
    local d, bot = newBot("G1")
    bot:initWss(512)
    local got
    bot:WaitFor("MESSAGE_CREATE", function(m) return m.channel_id == "5" end, 10, function(m) got = m end)
    mock.ws.last():_recv({ op = 0, t = "MESSAGE_CREATE", s = 1, d = { channel_id = "6" } })
    eq(got, nil)
    mock.ws.last():_recv({ op = 0, t = "MESSAGE_CREATE", s = 2, d = { channel_id = "5", content = "yes" } })
    eq(got.content, "yes")
end)

test("WaitFor and SetPresence need initWss", function()
    local d, bot = newBot("G1")
    T.throws(function() bot:WaitFor("X", nil, 1, function() end) end, "initWss")
    T.throws(function() bot:SetPresence("online") end, "initWss")
end)

test("SetPresence and RequestGuildMembers", function()
    local d, bot = newBot("G1")
    bot:initWss(2)
    local ws = mock.ws.last()
    bot:SetPresence("idle", "with Lua")
    eq(ws:sentOp(3)[1].d.status, "idle")
    bot:RequestGuildMembers(nil, { query = "" })
    eq(ws:sentOp(8)[1].d.guild_id, "G1")
end)

test("AwaitMessage (legacy polling) still works", function()
    local d, bot = newBot("G1")
    local n = 0
    mock.http.handler = function(req)
        n = n + 1
        if req.url:find("after=", 1, true) and n >= 3 then return { code = 200, body = { { id = "11" } } } end
        if req.url:find("after=", 1, true) then return { code = 200, body = {} } end
        return { code = 200, body = { { id = "10" } } }
    end
    local got
    bot:AwaitMessage("5", function(m) got = m end)
    mock.advance(5)
    eq(got[1].id, "11")
end)

test("cache through initWss options", function()
    local d, bot = newBot("G1")
    bot:initWss(1, { cache = true })
    mock.ws.last():_recv({ op = 0, t = "GUILD_CREATE", s = 1, d = { id = "G1", name = "Guild",
        channels = { { id = "C1", name = "general" } }, roles = { { id = "R1", name = "Admin" } },
        members = { { user = { id = "U1", username = "alice" }, roles = {} } } } })
    eq(bot:CachedGuild().name, "Guild")
    eq(bot:CachedChannel("C1").name, "general")
    eq(bot:CachedRole("R1").name, "Admin")
    eq(bot:CachedMember("U1").user.username, "alice")
    eq(bot:CachedMember("G1", "U1").user.username, "alice")
end)

test("cache accessors return nil without cache", function()
    local d, bot = newBot("G1")
    bot:initWss(1)
    eq(bot:CachedGuild("G1"), nil)
end)

test("multi guild: events of several guilds are cached side by side", function()
    local d, bot = newBot(nil)
    bot:initWss(1, { cache = true })
    local ws = mock.ws.last()
    ws:_recv({ op = 0, t = "GUILD_CREATE", s = 1, d = { id = "A", name = "A", channels = {}, roles = {}, members = {} } })
    ws:_recv({ op = 0, t = "GUILD_CREATE", s = 2, d = { id = "B", name = "B", channels = {}, roles = {}, members = {} } })
    eq(bot:Cache():guildCount(), 2)
    eq(bot:CachedGuild("B").name, "B")
end)

test("Close stops the gateway for good", function()
    local d, bot = newBot("G1")
    bot:initWss(1)
    bot:Close()
    mock.advance(1000)
    eq(#mock.ws.list, 1)
end)

test("calling initWss twice closes the first gateway", function()
    local d, bot = newBot("G1")
    bot:initWss(1)
    local first = mock.ws.last()
    bot:initWss(1)
    eq(first.closed, true)
    eq(#mock.ws.list, 2)
end)

----------------------------------------------------------------------
-- slash commands through the bot
----------------------------------------------------------------------

test("SlashCommand defines and routes", function()
    local d, bot = newBot("G1")
    local def = bot:SlashCommand("echo", "Repeat text", {
        d.option("string", "text", "What", { required = true })
    }, function(ctx) ctx:Reply(ctx:GetOption("text")) end)
    eq(def.name, "echo")
    bot:initWss(1)
    local ws = mock.ws.last()
    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 1, d = slashInteraction("echo", { { type = 3, name = "text", value = "hello" } }) })
    eq(last().url, BASE .. "/interactions/I1/ITOKEN/callback")
    eq(T.lastBody(), { type = 4, data = { content = "hello" } })
end)

test("SlashCommand without options", function()
    local d, bot = newBot("G1")
    bot:SlashCommand("ping", "Pong", function(ctx) ctx:Reply("pong") end)
    bot:initWss(1)
    mock.ws.last():_recv({ op = 0, t = "INTERACTION_CREATE", s = 1, d = slashInteraction("ping") })
    eq(T.lastBody().data.content, "pong")
end)

test("handlers defined before initWss and after both work", function()
    local d, bot = newBot("G1")
    bot:SlashCommand("a", "A", function(ctx) ctx:Reply("a") end)
    bot:initWss(1)
    bot:SlashCommand("b", "B", function(ctx) ctx:Reply("b") end)
    mock.ws.last():_recv({ op = 0, t = "INTERACTION_CREATE", s = 1, d = slashInteraction("b") })
    eq(T.lastBody().data.content, "b")
end)

test("SyncCommands sends every defined command (global or guild)", function()
    local d, bot = newBot("G1")
    bot:SlashCommand("b", "B", function() end)
    bot:SlashCommand("a", "A", function() end)
    bot:UserCommand("Get info", function() end)
    local res
    bot:SyncCommands(function(s, data, st) res = { s, st } end)
    -- application id is looked up first
    eq(mock.http.log[1].url, BASE .. "/applications/@me")
    local put = mock.http.log[2]
    eq(put.method, "PUT")
    eq(put.url, BASE .. "/applications/APP1/commands")
    eq(#put.json, 3)
    eq(put.json[1].name, "Get info")
    eq(put.json[2].name, "a")
    eq(put.json[3].name, "b")
    eq(res, { true, 200 })
    bot:SyncCommands("G7")
    eq(last().url, BASE .. "/applications/APP1/guilds/G7/commands")
end)

test("initWss syncCommands registers once the bot is READY", function()
    local d, bot = newBot("G1")
    bot:SlashCommand("ping", "Pong", function() end)
    bot:initWss(1, { syncCommands = "G1" })
    local ws = mock.ws.last()
    eq(mock.http.count(), 0)
    ws:_recv({ op = 0, t = "READY", s = 1, d = { session_id = "S", resume_gateway_url = "wss://x", user = { id = "BOT1" }, guilds = {} } })
    local put = last()
    eq(put.method, "PUT")
    eq(put.url, BASE .. "/applications/APP1/guilds/G1/commands")
    mock.http.clear()
    ws:_recv({ op = 0, t = "READY", s = 2, d = { session_id = "S", user = { id = "BOT1" }, guilds = {} } })
    eq(mock.http.count(), 0, "only the first READY syncs")
end)

test("components, modals and autocomplete through the bot", function()
    local d, bot = newBot("G1")
    local seen = {}
    bot:OnComponent("vote:*", function(ctx) seen[#seen + 1] = "c:" .. ctx.customId; ctx:Update("voted") end)
    bot:OnModal("form", function(ctx) seen[#seen + 1] = "m:" .. ctx.fields.a; ctx:Reply("thx", true) end)
    bot:OnAutocomplete("find", function(ctx) seen[#seen + 1] = "a:" .. ctx.focused.value; ctx:Autocomplete({ "x" }) end)
    bot:initWss(1)
    local ws = mock.ws.last()
    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 1, d = { id = "I", token = "T", application_id = "APP1", type = 3, data = { custom_id = "vote:yes", component_type = 2 } } })
    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 2, d = { id = "I", token = "T", application_id = "APP1", type = 5, data = { custom_id = "form", components = { { type = 18, component = { type = 4, custom_id = "a", value = "v" } } } } } })
    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 3, d = { id = "I", token = "T", application_id = "APP1", type = 4, data = { name = "find", options = { { type = 3, name = "q", value = "ab", focused = true } } } } })
    eq(seen, { "c:vote:yes", "m:v", "a:ab" })
end)

test("full flow: slash command -> button -> modal", function()
    local d, bot = newBot("G1")
    bot:SlashCommand("feedback", "Send feedback", function(ctx)
        ctx:Reply({
            content = "Ready?",
            components = { d.actionRow(d.button("Open form", "PRIMARY", "open_form")) }
        }, true)
    end)
    bot:OnComponent("open_form", function(ctx)
        ctx:Modal(d.modal("form", "Feedback", { d.textInput("text", "Your feedback", "paragraph") }))
    end)
    bot:OnModal("form", function(ctx)
        ctx:Reply("Thanks: " .. ctx.fields.text)
    end)
    bot:initWss(1)
    local ws = mock.ws.last()

    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 1, d = slashInteraction("feedback") })
    eq(T.lastBody().data.components[1].components[1].custom_id, "open_form")
    eq(T.lastBody().data.flags, 64)

    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 2, d = { id = "I2", token = "T2", application_id = "APP1", type = 3, data = { custom_id = "open_form", component_type = 2 } } })
    eq(T.lastBody().type, 9)
    eq(T.lastBody().data.components[1].component.custom_id, "text")

    ws:_recv({ op = 0, t = "INTERACTION_CREATE", s = 3, d = { id = "I3", token = "T3", application_id = "APP1", type = 5, data = { custom_id = "form", components = { { type = 18, component = { type = 4, custom_id = "text", value = "great" } } } } } })
    eq(T.lastBody().data.content, "Thanks: great")
end)

test("bot:Router() exposes router settings", function()
    local d, bot = newBot("G1")
    bot:Router().autoDefer = false
    bot:SlashCommand("slow", "Slow", function() end)
    bot:initWss(1)
    mock.ws.last():_recv({ op = 0, t = "INTERACTION_CREATE", s = 1, d = slashInteraction("slow") })
    mock.advance(10)
    eq(mock.http.count(), 0)
end)

test("Guild view shares the router and gateway", function()
    local d, bot = newBot("G1")
    bot:initWss(1)
    local view = bot:Guild("G2")
    view:SlashCommand("v", "V", function(ctx) ctx:Reply("view") end)
    mock.ws.last():_recv({ op = 0, t = "INTERACTION_CREATE", s = 1, d = slashInteraction("v") })
    eq(T.lastBody().data.content, "view")
    eq(view.con, bot.con)
end)

----------------------------------------------------------------------
-- review fixes: hook ids, initWss twice, command namespaces, SlashCommand extra
----------------------------------------------------------------------

local function fire(ws, name, data, seq)
    ws:_recv({ op = 0, t = name, s = seq or 1, d = data or {} })
end

test("AddHook ids stay unique after RemoveHook (before initWss)", function()
    local d, bot = newBot("G1")
    local hits = {}
    local a = bot:AddHook("MESSAGE_CREATE", function() hits[#hits + 1] = "A" end)
    local b = bot:AddHook("MESSAGE_CREATE", function() hits[#hits + 1] = "B" end)
    ok(bot:RemoveHook("MESSAGE_CREATE", a))
    local c = bot:AddHook("MESSAGE_CREATE", function() hits[#hits + 1] = "C" end)
    ok(a ~= b and b ~= c and a ~= c, "three different ids")
    bot:initWss(1)
    fire(mock.ws.last(), "MESSAGE_CREATE")
    eq(hits, { "B", "C" })
end)

test("a second initWss keeps every hook, also those added after the first", function()
    local d, bot = newBot("G1")
    local early, late = 0, 0
    bot:AddHook("E", function() early = early + 1 end)
    bot:initWss(1)
    bot:AddHook("E", function() late = late + 1 end)
    fire(mock.ws.last(), "E")
    eq({ early, late }, { 1, 1 })
    bot:initWss(1)
    fire(mock.ws.last(), "E")
    eq({ early, late }, { 2, 2 }, "both hooks moved to the new gateway")
end)

test("RemoveHook after initWss also survives a second initWss", function()
    local d, bot = newBot("G1")
    bot:initWss(1)
    local n = 0
    local id = bot:AddHook("E", function() n = n + 1 end)
    ok(bot:RemoveHook("E", id))
    bot:initWss(1)
    fire(mock.ws.last(), "E")
    eq(n, 0)
end)

test("AddHook with an explicit id replaces the hook with that id", function()
    local d, bot = newBot("G1")
    local seen = {}
    bot:AddHook("E", "mine", function() seen[#seen + 1] = 1 end)
    bot:AddHook("E", "mine", function() seen[#seen + 1] = 2 end)
    bot:initWss(1)
    fire(mock.ws.last(), "E")
    eq(seen, { 2 })
end)

test("a failed second initWss does not leave a dead gateway behind", function()
    local d, bot = newBot("G1")
    bot:initWss(1)
    -- simulate "gateway cannot start": startGateway returns nil
    local orig = disFlip.startGateway
    disFlip.startGateway = function() return nil end
    eq(bot:initWss(1), nil)
    disFlip.startGateway = orig
    eq(bot.con, nil)
    T.throws(function() bot:WaitFor("X", nil, 1, function() end) end, "initWss")
end)

test("slash, user and message commands with one name coexist", function()
    local d, bot = newBot("G1")
    local ran = {}
    bot:SlashCommand("info", "Info", function() ran[#ran + 1] = "slash" end)
    bot:UserCommand("info", function() ran[#ran + 1] = "user" end)
    bot:MessageCommand("info", function() ran[#ran + 1] = "message" end)
    bot:SyncCommands()
    local put = mock.http.log[#mock.http.log]
    eq(#put.json, 3, "all three definitions are synced")
    eq({ put.json[1].type, put.json[2].type, put.json[3].type }, { 1, 2, 3 })
    bot:initWss(1)
    local ws = mock.ws.last()
    local function interaction(kind)
        return { id = "I" .. kind, token = "T", application_id = "APP1", type = 2,
            data = { id = "C", name = "info", type = kind, target_id = "1" } }
    end
    for kind = 1, 3 do fire(ws, "INTERACTION_CREATE", interaction(kind), kind) end
    eq(ran, { "slash", "user", "message" })
end)

test("UserCommand and MessageCommand with the same name do not share a handler", function()
    local d, bot = newBot("G1")
    local ran = {}
    bot:UserCommand("Info", function() ran[#ran + 1] = "user" end)
    bot:MessageCommand("Info", function() ran[#ran + 1] = "message" end)
    bot:initWss(1)
    local ws = mock.ws.last()
    fire(ws, "INTERACTION_CREATE", { id = "1", token = "T", application_id = "APP1", type = 2, data = { name = "Info", type = 3 } }, 1)
    fire(ws, "INTERACTION_CREATE", { id = "2", token = "T", application_id = "APP1", type = 2, data = { name = "Info", type = 2 } }, 2)
    eq(ran, { "message", "user" })
end)

test("a slash command is not run by a user command of the same name without handler", function()
    local d, bot = newBot("G1")
    local ran = 0
    bot:SlashCommand("info", "Info", function() ran = ran + 1 end)
    bot:initWss(1)
    fire(mock.ws.last(), "INTERACTION_CREATE", { id = "1", token = "T", application_id = "APP1", type = 2, data = { name = "info", type = 2 } })
    eq(ran, 0)
end)

test("SlashCommand without options but with extra applies the extra", function()
    local d, bot = newBot("G1")
    local def = bot:SlashCommand("ban", "Ban", function() end, { default_member_permissions = d.permissions.BAN_MEMBERS, nsfw = true })
    eq(def.default_member_permissions, "4")
    eq(def.nsfw, true)
    eq(def.options, nil)
    local def2 = bot:SlashCommand("kick", "Kick", { d.option("user", "who", "Who", { required = true }) }, function() end, { nsfw = true })
    eq(def2.nsfw, true)
    eq(#def2.options, 1)
end)

test("SyncCommands orders definitions by name then type", function()
    local d, bot = newBot("G1")
    bot:SlashCommand("b", "B", function() end)
    bot:UserCommand("a", function() end)
    bot:SlashCommand("a", "A", function() end)
    bot:SyncCommands()
    local put = mock.http.log[#mock.http.log]
    eq({ put.json[1].name, put.json[1].type, put.json[2].name, put.json[2].type, put.json[3].name }, { "a", 1, "a", 2, "b" })
end)

test("dsBot Auth callback gets the final result", function()
    local d, bot = newBot("G1")
    local res
    eq(bot:Auth(function(ok) res = ok end), true)
    eq(res, true)
end)

test("remaining bot wrappers hit the right endpoints with the bot token", function()
    local d, bot = newBot("G1")
    local function check(method, url)
        eq(last().method, method)
        eq(last().url, url)
        eq(last().h["authorization"], "Bot TOKEN")
    end
    bot:GetBans({ limit = 5 });                 check("GET", BASE .. "/guilds/G1/bans?limit=5")
    bot:Unban("U1", "appeal");                  check("DELETE", BASE .. "/guilds/G1/bans/U1")
    eq(last().h["x-audit-log-reason"], "appeal")
    bot:SearchMembers("al", 3);                 check("GET", BASE .. "/guilds/G1/members/search?limit=3&query=al")
    bot:SetNickname("U1", "Nick");              check("PATCH", BASE .. "/guilds/G1/members/U1")
    eq(T.lastBody().nick, "Nick")
    bot:StartThread("5", { name = "t" });       check("POST", BASE .. "/channels/5/threads")
    eq(T.lastBody().type, 11)
    bot:StartThreadFromMessage("5", "7", { name = "t" })
    eq(last().url, BASE .. "/channels/5/messages/7/threads")
    bot:ArchiveThread("9", true);               check("PATCH", BASE .. "/channels/9")
    eq(T.lastBody().archived, true)
    bot:GetArchivedThreads("5", "public");      check("GET", BASE .. "/channels/5/threads/archived/public")
    bot:CreateWebhook("5", "hook");             check("POST", BASE .. "/channels/5/webhooks")
    bot:GetChannelWebhooks("5");                check("GET", BASE .. "/channels/5/webhooks")
    bot:DeleteWebhook("W1");                    check("DELETE", BASE .. "/webhooks/W1")
    bot:GetGuildChannels();                     check("GET", BASE .. "/guilds/G1/channels")
    bot:GetRoles();                             check("GET", BASE .. "/guilds/G1/roles")
    bot:GetMember("U1");                        check("GET", BASE .. "/guilds/G1/members/U1")
    bot:Kick("U1", "bye");                      check("DELETE", BASE .. "/guilds/G1/members/U1")
    bot:Unreact("5", "7", "x")
    eq(last().method, "DELETE")
    bot:Pin("5", "7");                          eq(last().method, "PUT")
    bot:Unpin("5", "7");                        eq(last().method, "DELETE")
    bot:GetPins("5");                           eq(last().method, "GET")
    bot:Crosspost("5", "7");                    check("POST", BASE .. "/channels/5/messages/7/crosspost")
end)

test("command management: GetCommands / DeleteCommand", function()
    local d, bot = newBot("G1")
    bot:GetCommands()
    eq(last().url, BASE .. "/applications/APP1/commands")
    bot:DeleteCommand("C9", "G7")
    eq(last().method, "DELETE")
    eq(last().url, BASE .. "/applications/APP1/guilds/G7/commands/C9")
end)

test("MessageCommand and UserCommand definitions have the right types", function()
    local d, bot = newBot("G1")
    bot:MessageCommand("Quote", function() end)
    bot:UserCommand("Profile", function() end, { contexts = { 0 } })
    eq(bot.commandDefs["3:Quote"].type, 3)
    eq(bot.commandDefs["2:Profile"].type, 2)
    eq(bot.commandDefs["2:Profile"].contexts, { 0 })
end)
